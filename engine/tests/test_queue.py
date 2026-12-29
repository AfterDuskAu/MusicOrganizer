"""The throttled queue, with a fake clock and a stand-in for yt-dlp: the pace and the daily
cap (surviving a restart), a YouTube block pausing everything (surviving a restart), one
video's problem staying that job's, format 140 missing, retries, a pause from another
process, a real crash mid-job, undo cancelling queued jobs, and status/pause/resume
without the lock."""

from __future__ import annotations

import contextlib
import errno
import json
import os
import sqlite3
import subprocess
import sys
import textwrap
import threading
import time
from collections.abc import Iterable, Iterator
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from itertools import pairwise
from pathlib import Path
from typing import Any

import pytest
import yt_dlp

from musicorg import config, fileops, index, library, pipeline, queue, tools, youtube
from musicorg.config import Config, save_account
from musicorg.errors import (
    ConfigError,
    DailyLimitError,
    FileOperationError,
    MusicOrgError,
    OfflineError,
    SignInError,
    UserError,
    YouTubeRefusedError,
)
from musicorg.index import QueueStore, open_queue
from musicorg.library import Library
from musicorg.queue import Kind, Outcome
from musicorg.youtube import RateLimiter

# Far in the future: `queue.resume()` and `queue.pause()` read the real clock, and a pause
# "until 8 am on 1 October 2026" stopped being a pause when that morning came.
START = datetime(2100, 1, 1, 2, 0, tzinfo=UTC)
ENGINE = Path(__file__).resolve().parents[1]


@dataclass
class FakeClock:
    t: datetime = START
    slept: float = 0.0

    def now(self) -> datetime:
        return self.t

    def sleep(self, seconds: float) -> None:
        self.slept += seconds
        self.t += timedelta(seconds=seconds)

    def clock(self) -> queue.Clock:
        # uniform() gives the low end of each range, so the pace is exact.
        return queue.Clock(now=self.now, sleep=self.sleep, uniform=lambda a, b: a)


@dataclass
class FakeYouTube:
    """yt-dlp stand-in: `errors[video_id]` is a list of messages to fail with, in turn."""

    clock: FakeClock
    errors: dict[str, list[str]] = field(default_factory=dict)
    downloads: list[tuple[str, datetime]] = field(default_factory=list)
    formats: list[str] = field(default_factory=list)
    signed_in: list[str | None] = field(default_factory=list)  # the browser of each request
    asked: list[str] = field(default_factory=list)  # each request's song, come or not

    def make(self, opts: dict[str, Any]) -> Any:
        fake = self

        class Ydl:
            def __enter__(self) -> Ydl:
                return self

            def __exit__(self, *exc: object) -> None:
                return None

            def extract_info(self, url: str, download: bool = True) -> dict[str, Any]:
                number = url.removeprefix("https://api.soundcloud.com/tracks/")
                video_id = f"sc:{number}" if number != url else url.rsplit("v=", 1)[1]
                fake.asked.append(video_id)
                fake.formats.append(opts["format"])
                fake.signed_in.append(*opts.get("cookiesfrombrowser", (None,)))
                pending = fake.errors.get(video_id)
                if pending:
                    raise yt_dlp.utils.DownloadError(pending.pop(0))
                if not download:
                    return {"id": video_id, "formats": []}
                fake.downloads.append((video_id, fake.clock.t))
                path = Path(opts["paths"]["home"]) / f"{video_id.removeprefix('sc:')}.m4a"
                path.write_bytes(b"\0" * 100)
                return {"id": video_id, "format_id": "140", "requested_downloads": [
                    {"filepath": str(path)}]}  # fmt: skip

        return Ydl()


@pytest.fixture
def clock() -> FakeClock:
    return FakeClock()


@pytest.fixture
def yt(clock: FakeClock, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> FakeYouTube:
    fake = FakeYouTube(clock)
    monkeypatch.setattr(youtube, "_make_ydl", fake.make)
    monkeypatch.setattr(youtube, "_LIMITER", RateLimiter(0, 0, sleep=lambda s: None))
    monkeypatch.setattr(tools, "require", lambda name, config=None: tmp_path / "bin" / name)
    return fake


def download_job(ctx: queue.JobContext) -> Outcome:
    path, info = ctx.download(ctx.payload["video_id"])
    assert path.parent == ctx.lib.paths.staging / ctx.job["batch_id"] / f"job-{ctx.job['id']}"
    return Outcome.done(f"format {info['format_id']}")


KINDS = {"replace": Kind(download_job, network=True)}


def settings(**throttle: int) -> Config:
    cfg = Config(None, Path("unused-config.json"))
    cfg.data["throttle"] = throttle
    return cfg


def vid(n: int) -> str:
    return f"video{n:06d}"


def enqueue(
    lib: Library, count: int, kind: str = "replace", first: int = 1
) -> tuple[str, list[int]]:
    b = fileops.open_batch(lib, "replace")
    jobs = [
        {"batch_id": b.batch_id, "plan_id": "p_test", "kind": kind, "item_id": f"i_{n}",
         "payload": {"video_id": vid(n)}}
        for n in range(first, first + count)
    ]  # fmt: skip
    return b.batch_id, queue.add_jobs(lib, jobs)


def run(lib: Library, clock: FakeClock, cfg: Config | None = None, **kw: Any) -> queue.RunResult:
    return queue.run(lib, clock=clock.clock(), kinds=kw.pop("kinds", KINDS),
                     config=cfg or settings(), **kw)  # fmt: skip


def jobs(lib: Library) -> dict[int, dict[str, Any]]:
    with open_queue(lib.paths, write=False) as store:
        return {j["id"]: j for j in store.jobs()}


def batch_ended(lib: Library, batch_id: str) -> bool:
    return fileops.read_journal(lib)[batch_id].end is not None


# ---- the happy path, the pace, the cap -------------------------------------------------


def _read_by(lib: Library, sql: str, params: tuple[Any, ...]) -> str:
    """How SQLite says it answers: by an index, or by reading every job."""
    with open_queue(lib.paths, write=False) as store:
        return " ".join(
            str(row["detail"]) for row in store._rows(f"EXPLAIN QUERY PLAN {sql}", params)
        )


def test_how_a_kind_stands_isnt_read_out_of_every_job(lib: Library) -> None:
    """2026-12-29: `queue.tally`, asked as the app opens, took 25 s: every job there ever
    was, its plan and all, came off the busy disk, and the Downloads page waited behind it."""
    batch, _ = enqueue(lib, 3)
    with sqlite3.connect(lib.paths.queue_file) as conn:  # a queue from before the indexes
        conn.execute("DROP INDEX jobs_kind")
        conn.execute("DROP INDEX jobs_batch_kind")
        conn.execute("DROP INDEX jobs_plan")
    conn.close()
    asked: list[tuple[str, tuple[str, ...]]] = []
    with open_queue(lib.paths, write=False) as store:  # one only read stays as it is
        before = store.tally("replace")
        rows = store._rows

        def noted(sql: str, params: Iterable[Any] = ()) -> list[sqlite3.Row]:
            asked.append((sql, tuple(params)))
            return rows(sql, params)

        store._rows = noted  # type: ignore[method-assign]
        store.tally("replace")
    assert before == (batch, {"queued": 3}) and len(asked) == 2
    assert "SCAN" in _read_by(lib, *asked[0])
    with open_queue(lib.paths, write=True) as store:
        assert store.tally("replace") == before and store.tally("swap") == (None, {})
    assert "USING INDEX jobs_kind" in _read_by(lib, *asked[0])
    assert "COVERING INDEX jobs_batch_kind" in _read_by(lib, *asked[1])


def test_the_few_downloads_waiting_arent_found_by_reading_every_one(lib: Library) -> None:
    """2026-12-29, the same day: given an index of their kinds, SQLite took it for every question
    that names a kind, and what's waiting was looked for among every download ever made, each
    second while one was under way. And a plan's jobs were looked for among every job there is."""
    enqueue(lib, 3)
    asked: list[tuple[str, tuple[Any, ...]]] = []
    with open_queue(lib.paths, write=True) as store:
        rows = store._rows

        def noted(sql: str, params: Iterable[Any] = ()) -> list[sqlite3.Row]:
            asked.append((sql, tuple(params)))
            return rows(sql, params)

        store._rows = noted  # type: ignore[method-assign]
        waiting = [
            store.jobs(kind="replace", state="queued"),
            store.jobs(kind="replace", states=["queued", "running"]),
            store.standing("replace", ["queued", "running"]),
        ]
        assert [len(found) for found in waiting] == [3, 3, 3]
        assert store.count_queued(["replace", "swap"]) == 3
        assert store.first_try_at("replace") is None
        assert store.last_words("replace", state="queued", naming="x") == []
        assert store.last_said_by("replace", "x", state="queued", naming="x") is False
        by_state, asked = asked, []
        assert store.jobs(plan_id="none") == [] and len(store.jobs(kind="replace")) == 3
    assert len(by_state) == 7
    for sql, params in by_state:
        assert "INDEX jobs_state" in _read_by(lib, sql, params), sql
    assert "INDEX jobs_plan" in _read_by(lib, *asked[0])
    assert "INDEX jobs_kind" in _read_by(lib, *asked[1])


def test_a_queue_that_cant_have_its_indexes_yet_still_opens(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    """They only make it quicker: a full disk or another writer isn't a damaged queue."""
    batch, _ = enqueue(lib, 2)
    monkeypatch.setitem(index._QUEUE_INDEXES, "jobs_none", "CREATE INDEX jobs_none ON nothing (x)")
    with open_queue(lib.paths, write=True) as store:
        assert store.tally("replace") == (batch, {"queued": 2})
        store.set_meta("a", "b")
        assert store.meta("a") == "b"


def test_empty_queue(lib: Library, clock: FakeClock) -> None:
    result = run(lib, clock)
    assert result.stopped == "empty"
    assert result.message == "The queue is empty."


def test_works_through_jobs_and_closes_the_batch(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    batch_id, ids = enqueue(lib, 3)
    result = run(lib, clock)
    assert result.stopped == "empty"
    assert result.counts == {"done": 3}
    assert [v for v, _ in yt.downloads] == [vid(1), vid(2), vid(3)]
    assert {j["state"] for j in jobs(lib).values()} == {"done"}
    assert all(j["attempts"] == 1 for j in jobs(lib).values())
    assert batch_ended(lib, batch_id)
    # Each job's staging folder is gone once it has ended.
    assert not any((lib.paths.staging / batch_id).glob("job-*"))


def test_the_pace_between_downloads(lib: Library, clock: FakeClock, yt: FakeYouTube) -> None:
    enqueue(lib, 5)
    cfg = settings(quiet_start_downloads=2, quiet_start_min_s=20, pause_min_s=8)
    run(lib, clock, cfg)
    times = [t for _, t in yt.downloads]
    gaps = [(b - a).total_seconds() for a, b in zip(times, times[1:], strict=False)]
    assert times[0] == START  # no wait before the first
    assert gaps == [20, 8, 8, 8]  # quiet start for the first two, then the usual pace


def test_the_pause_counts_from_the_last_download_across_a_restart(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """Closing the app and opening it again isn't a way round the pause."""
    cfg = settings(quiet_start_downloads=9, quiet_start_min_s=20, pause_min_s=8)
    enqueue(lib, 1)
    run(lib, clock, cfg)
    clock.t = START + timedelta(seconds=5)  # reopened five seconds later
    enqueue(lib, 2)
    run(lib, clock, cfg)
    times = [t for _, t in yt.downloads]
    assert times[0] == START
    assert [(b - a).total_seconds() for a, b in zip(times, times[1:], strict=False)] == [20, 20]
    # Reopened long after the last download: nothing to wait for.
    clock.t = times[-1] + timedelta(hours=1)
    began = clock.t
    enqueue(lib, 1)
    run(lib, clock, cfg)
    assert yt.downloads[-1][1] == began


def test_default_pace() -> None:
    t = Config(None, Path("x")).throttle()
    assert (t["pause_min_s"], t["pause_max_s"], t["daily_cap"]) == (8, 25, 250)
    assert (t["quiet_start_downloads"], t["quiet_start_min_s"], t["quiet_start_max_s"]) == (
        20,
        20,
        40,
    )
    assert t["youtube_pause_hours"] == 6


def test_daily_cap_survives_a_restart(lib: Library, clock: FakeClock, yt: FakeYouTube) -> None:
    enqueue(lib, 5)
    cfg = settings(daily_cap=3)
    first = run(lib, clock, cfg)
    assert first.stopped == "daily_cap"
    assert len(yt.downloads) == 3
    assert first.resume_at == START + timedelta(hours=24)
    assert "daily limit" in first.message

    again = run(lib, clock, cfg)  # a new run: the count comes from queue.sqlite
    assert again.stopped == "daily_cap"
    assert len(yt.downloads) == 3

    clock.t = START + timedelta(hours=24)  # the first download is now 24 hours old
    later = run(lib, clock, cfg)
    assert later.stopped == "daily_cap"
    assert len(yt.downloads) == 4
    status = queue.status(lib.paths, now=clock.t, config=cfg)
    assert status["daily_count"] == 3
    # The status says when the next may start: when the oldest of the three is a day old.
    assert status["daily_resume_at"] == queue._iso(later.resume_at)
    assert later.resume_at is not None and later.resume_at > clock.t
    under = queue.status(lib.paths, now=clock.t, config=settings(daily_cap=4))
    assert under["daily_resume_at"] is None


def test_a_daily_limit_changed_while_the_queue_runs_is_obeyed(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """2026-12-28: the limit was read once, as a run began, and a run can last for days."""
    enqueue(lib, 5)
    config.save_daily_cap(2)

    def ended(job: dict[str, Any], state: str) -> None:
        if len(yt.downloads) == 1:
            config.save_daily_cap(3)

    result = queue.run(lib, clock=clock.clock(), kinds=KINDS, ended=ended)
    assert (result.stopped, len(yt.downloads)) == ("daily_cap", 3)
    assert "3 downloads in 24 hours" in result.message


def test_something_that_costs_youtube_a_download_counts_as_one(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    # Karaoke fetching a video's whole sound: counted with the queue's own downloads.
    cfg = settings(daily_cap=3)
    queue.spend_download(lib.paths, "Karaoke", now=clock.t, config=cfg)
    assert queue.status(lib.paths, now=clock.t, config=cfg)["daily_count"] == 1
    enqueue(lib, 5)
    first = run(lib, clock, cfg)
    assert first.stopped == "daily_cap" and len(yt.downloads) == 2  # the third was spent
    # With the limit used up it's refused, with when there's room again, and not counted.
    with pytest.raises(DailyLimitError, match="limit is used up .3 in 24 hours.*Karaoke") as no:
        queue.spend_download(lib.paths, "Karaoke", now=clock.t, config=cfg)
    assert no.value.resume_at == START + timedelta(hours=24)
    assert queue.status(lib.paths, now=clock.t, config=cfg)["daily_count"] == 3
    # A day on, the three are a day old and there's room again.
    later = clock.t + timedelta(hours=24)
    queue.spend_download(lib.paths, "Karaoke", now=later, config=cfg)
    assert queue.status(lib.paths, now=later, config=cfg)["daily_count"] == 1


def test_what_the_app_does_by_itself_leaves_a_fifth_of_the_days_downloads(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    cfg = settings(daily_cap=5)
    for _ in range(4):
        queue.spend_download(lib.paths, "timing", by_itself=True, now=clock.t, config=cfg)
    with pytest.raises(DailyLimitError):
        queue.spend_download(lib.paths, "timing", by_itself=True, now=clock.t, config=cfg)
    queue.spend_download(lib.paths, "Karaoke", now=clock.t, config=cfg)  # the last is the owner's
    assert queue.status(lib.paths, now=clock.t, config=cfg)["daily_count"] == 5
    # A limit of one download is one for this too.
    later = clock.t + timedelta(hours=25)
    queue.spend_download(
        lib.paths, "timing", by_itself=True, now=later, config=settings(daily_cap=1)
    )


def test_the_daily_limit_is_one_count_for_every_library_on_the_computer(
    lib: Library, clock: FakeClock, yt: FakeYouTube, tmp_path: Path
) -> None:
    """Two profiles are two libraries. YouTube counts the computer, so what one downloads
    comes off what the other may."""
    cfg = settings(daily_cap=3)
    enqueue(lib, 2)
    assert run(lib, clock, cfg).stopped == "empty"
    assert queue.status(lib.paths, now=clock.t, config=cfg)["daily_count"] == 2

    other_root = tmp_path / "Someone Else's Library"
    library.init(other_root)
    other = library.open(other_root, write=True, command="pytest")
    try:
        status = queue.status(other.paths, now=clock.t, config=cfg)
        assert status["daily_count"] == 2 and status["queued"] == 0
        enqueue(other, 3)
        stopped = run(other, clock, cfg)
        assert stopped.stopped == "daily_cap" and len(yt.downloads) == 3  # one more, not three
        assert queue.status(other.paths, now=clock.t, config=cfg)["daily_count"] == 3
    finally:
        other.close()
    # And the first library sees the other's download too.
    assert queue.status(lib.paths, now=clock.t, config=cfg)["daily_count"] == 3
    # A count that can't be read (the file is damaged) falls back to this library's own.
    config.download_times_path().write_text("not json", encoding="utf-8")
    assert queue.status(lib.paths, now=clock.t, config=cfg)["daily_count"] == 2


def test_a_count_of_the_day_that_cant_be_read_doesnt_start_again_at_none(
    lib: Library, clock: FakeClock, yt: FakeYouTube, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-25: it counted as no downloads at all, and the next one was written over it."""
    cfg = settings(daily_cap=3)
    others = [(clock.t - timedelta(hours=n)).isoformat() for n in (3, 2, 1)]
    config.save_download_times(others)  # another profile's: the day's three
    path, real = config.download_times_path(), Path.read_text

    def refused(self: Path, *args: Any, **more: Any) -> str:
        if self == path:
            raise OSError(errno.EMFILE, "Too many open files")
        return real(self, *args, **more)

    enqueue(lib, 1)
    with monkeypatch.context() as patched:
        patched.setattr(Path, "read_text", refused)
        with pytest.raises(ConfigError, match="couldn't read its own file"):
            run(lib, clock, cfg)
        with pytest.raises(ConfigError, match="couldn't read its own file"):
            queue.spend_download(lib.paths, "Karaoke", now=clock.t, config=cfg)
        # What's only shown goes by this library's own.
        shown = queue.status(lib.paths, now=clock.t, config=cfg)
        assert (shown["daily_count"], shown["queued"]) == (0, 1)
    assert yt.downloads == [] and config.load_download_times() == others
    assert run(lib, clock, cfg).stopped == "daily_cap"


def test_a_download_that_never_began_stays_counted_when_the_count_cant_be_read(
    lib: Library, clock: FakeClock, monkeypatch: pytest.MonkeyPatch
) -> None:
    """What went wrong with the download itself (no internet, say) is still what's said."""
    with queue.open_queue(lib.paths, write=True) as store:
        runner = queue._Runner(lib, store, settings().throttle(), clock, KINDS, None)
        when = runner.count_download()

        def refused() -> list[str]:
            raise ConfigError("Bear Media couldn't read its own file just now.")

        with monkeypatch.context() as patched:
            patched.setattr(queue, "load_download_times", refused)
            runner.uncount_download(when)
        assert len(queue.recent_downloads(store, clock.t)) == 1 and runner.session_downloads == 0


def test_what_the_owner_asked_for_by_hand_runs_before_a_long_batch(
    lib: Library, clock: FakeClock
) -> None:
    """Saving one video queued behind a thousand lyrics look-ups waited for all of them."""
    _, lyrics_ids = enqueue(lib, 3, kind="lyrics")
    _, download_ids = enqueue(lib, 1, kind="download")
    _, more_lyrics = enqueue(lib, 1, kind="lyrics")
    _, edit_ids = enqueue(lib, 1, kind="edit")
    order: list[int] = []

    def note(ctx: Any) -> Outcome:
        order.append(ctx.job["id"])
        return Outcome.done()

    kinds = {kind: Kind(note, network=False) for kind in ("lyrics", "download", "edit")}
    result = run(lib, clock, kinds=kinds)
    assert result.counts == {"done": 6}
    # Work on files here first, then the owner's downloads, then the long batches.
    assert order == [*edit_ids, *download_ids, *lyrics_ids, *more_lyrics]


def test_local_work_runs_at_the_daily_limit_and_while_youtube_rests(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """A Delete or an Edit Details never waits hours behind downloads that can't go yet."""
    cfg = settings(daily_cap=1)
    enqueue(lib, 3)  # three downloads; the limit lets one through
    _, removes = enqueue(lib, 1, kind="remove")
    done: list[int] = []

    def note(ctx: Any) -> Outcome:
        done.append(ctx.job["id"])
        return Outcome.done()

    kinds = {**KINDS, "remove": Kind(note, network=False), "share": Kind(note, network=False)}
    first = run(lib, clock, cfg, kinds=kinds)
    assert first.stopped == "daily_cap" and done == removes and len(yt.downloads) == 1

    # At the limit still: a new one runs, and the queue stops at the limit again.
    _, shares = enqueue(lib, 1, kind="share")
    assert run(lib, clock, cfg, kinds=kinds).stopped == "daily_cap"
    assert done == removes + shares and len(yt.downloads) == 1

    # While YouTube has paused us, too.
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.YOUTUBE_PAUSED_UNTIL, queue._iso(clock.t + timedelta(hours=6)))
    _, later = enqueue(lib, 1, kind="remove")
    assert run(lib, clock, cfg, kinds=kinds).stopped == "paused_by_youtube"
    assert done == removes + shares + later


def test_work_that_comes_while_the_queue_waits_is_taken_at_once(
    lib: Library, clock: FakeClock
) -> None:
    """2026-12-23 (the audit): with only a retry left the worker slept until it, up to half an
    hour, and an Edit Details or a Delete asked for meanwhile waited as long: nothing told it.
    Now new work wakes it, and it chooses again."""
    wake = threading.Event()
    _, (waiting,) = enqueue(lib, 1, kind="lyrics")
    ran: dict[int, datetime] = {}
    added: list[int] = []

    def flaky(ctx: Any) -> Outcome:
        if ctx.job["attempts"] == 0:  # (the tries before this one)
            raise MusicOrgError("Not just now.")  # tried again in a minute
        ran[ctx.job["id"]] = clock.t
        return Outcome.done()

    def note(ctx: Any) -> Outcome:
        ran[ctx.job["id"]] = clock.t
        return Outcome.done()

    def sleep(seconds: float) -> None:
        clock.sleep(seconds)
        if not added and clock.t >= START + timedelta(seconds=3):
            added.extend(enqueue(lib, 1, kind="edit")[1])
            wake.set()  # as the engine does when it's given work and the worker is there

    timed = queue.Clock(now=clock.now, sleep=sleep, uniform=lambda a, b: a)
    kinds = {"lyrics": Kind(flaky, network=False), "edit": Kind(note, network=False)}
    result = queue.run(lib, clock=timed, kinds=kinds, config=settings(), wake=wake)
    assert result.counts == {"retrying": 1, "done": 2}
    (edit,) = added
    assert ran[edit] == START + timedelta(seconds=3)  # not at the retry, a minute on
    assert ran[waiting] == START + timedelta(minutes=1)  # and the retry when it was due


def test_a_wake_never_brings_a_download_forward(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """Woken while it waits between two downloads, the worker does the edit at once and the
    next download still waits for its time: the pace doesn't change."""
    wake = threading.Event()
    enqueue(lib, 2)
    edited: list[datetime] = []

    def sleep(seconds: float) -> None:
        clock.sleep(seconds)
        if len(yt.downloads) == 1 and not edited and clock.t >= START + timedelta(seconds=30):
            enqueue(lib, 1, kind="edit")
            enqueue(lib, 1, first=3)  # and one more download
            wake.set()
            edited.append(START)  # (a mark: added)

    def note(ctx: Any) -> Outcome:
        edited.append(clock.t)
        return Outcome.done()

    timed = queue.Clock(now=clock.now, sleep=sleep, uniform=lambda a, b: a)
    cfg = settings(quiet_start_downloads=0, pause_min_s=100, pause_max_s=100)
    queue.run(lib, clock=timed, kinds={**KINDS, "edit": Kind(note, network=False)}, config=cfg,
              wake=wake)  # fmt: skip
    times = [t for _, t in yt.downloads]
    assert [(b - a).total_seconds() for a, b in zip(times, times[1:], strict=False)] == [100, 100]
    assert edited == [START, START + timedelta(seconds=30)]  # at once, not after the download


NO_INTERNET = (
    "ERROR: [youtube] abcdefghijk: Unable to download API page: HTTPSConnection(host="
    "'www.youtube.com', port=443): Failed to resolve 'www.youtube.com' ([Errno 8] nodename nor "
    "servname provided, or not known)"
)  # what yt-dlp said with name look-ups failing, as with the Wi-Fi off (2026-12-23)


def test_no_internet_holds_a_download_a_minute_and_pauses_nothing(
    lib: Library, clock: FakeClock, yt: FakeYouTube, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23 (the audit): a download that met no internet was taken for the service
    refusing us: a second such song rested the queue half an hour, and a third paused it for
    six hours. Now it waits a minute, its attempt not counted, and nothing is paused."""
    monkeypatch.setattr(youtube, "_LIMITER", RateLimiter(0, 0, sleep=lambda s: None, now=clock.now))
    enqueue(lib, 2)
    # Each download is tried three times by the limiter before it says the internet's away.
    yt.errors = {vid(1): [NO_INTERNET] * 3, vid(2): [NO_INTERNET] * 3}
    result = run(lib, clock)
    assert result.counts == {"done": 2}
    assert [j["attempts"] for j in jobs(lib).values()] == [1, 1]  # the waits weren't tries
    first = yt.downloads[0][1]
    assert START + queue.OFFLINE_WAIT * 2 <= first < START + timedelta(minutes=3)
    with open_queue(lib.paths, write=False) as store:
        assert store.meta(queue.YOUTUBE_PAUSED_UNTIL) is None
        assert store.meta(queue.NETWORK_FAILURES) is None
    # Nothing was fetched by a try that met no internet: only the two that came count
    # (2026-12-23, a second reading: offline for hours, every minute's try was counted, and
    # the day's limit was gone in five and a half hours).
    assert queue.status(lib.paths, now=clock.t)["daily_count"] == 2


def test_a_song_whose_own_address_cant_be_reached_ends_while_the_rest_come(
    lib: Library, clock: FakeClock, yt: FakeYouTube, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A song whose own address never resolves, while others come: it was tried every
    minute for ever. Once something has got through since it first met no internet, it's
    the song's own trouble, and its tries count: it ends after five, pausing nothing."""
    monkeypatch.setattr(youtube, "_LIMITER", RateLimiter(0, 0, sleep=lambda s: None, now=clock.now))
    enqueue(lib, 3)
    yt.errors = {vid(1): [NO_INTERNET] * 300}  # (it would come after a hundred minutes)
    result = run(lib, clock)
    while result.stopped == "waiting":  # its later tries are hours apart, as any job's
        assert result.resume_at is not None
        clock.t = result.resume_at
        result = run(lib, clock)
    assert result.stopped == "empty"
    state = jobs(lib)
    assert [state[n]["state"] for n in (2, 3)] == ["done", "done"]
    assert (state[1]["state"], state[1]["attempts"]) == ("failed", queue.MAX_ATTEMPTS)
    assert "internet" in state[1]["last_error"]
    assert queue.status(lib.paths, now=clock.t)["daily_count"] == 2
    with open_queue(lib.paths, write=False) as store:
        assert store.meta(queue.YOUTUBE_PAUSED_UNTIL) is None


def test_jobs_without_downloads_skip_the_pace(lib: Library, clock: FakeClock) -> None:
    enqueue(lib, 3, kind="adopt")
    kinds = {"adopt": Kind(lambda ctx: Outcome.done(), network=False)}
    result = run(lib, clock, kinds=kinds)
    assert result.counts == {"done": 3}
    assert clock.slept == 0


# ---- YouTube refusing us ---------------------------------------------------------------


def test_not_a_bot_pauses_the_whole_queue_and_survives_a_restart(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 3)
    yt.errors[vid(2)] = ["ERROR: [youtube] x: Sign in to confirm you’re not a bot."]
    result = run(lib, clock)
    assert result.stopped == "paused_by_youtube"
    resume_at = result.resume_at
    assert resume_at is not None and resume_at - clock.t == timedelta(hours=1)
    assert "YouTube is slowing us down" in result.message
    assert "With a sign-in set up in Settings → Plugins → Downloads" in result.message
    state = jobs(lib)
    assert state[2]["state"] == "queued" and state[2]["attempts"] == 0  # not the job's fault
    assert state[3]["state"] == "queued"

    status = queue.status(lib.paths, now=clock.t)
    assert status["state"] == "paused_by_youtube"
    queue.resume(lib.paths)  # (it answers at the real clock, and this test's is in 2100)
    assert queue.status(lib.paths, now=clock.t)["state"] == "paused_by_youtube"  # not lifted

    again = run(lib, clock)
    assert again.stopped == "paused_by_youtube"
    assert len(yt.downloads) == 1

    clock.t = resume_at
    done = run(lib, clock)
    assert done.stopped == "empty"
    assert [v for v, _ in yt.downloads] == [vid(1), vid(3), vid(2)]  # another one first
    # After a pause the pace starts gently again (quiet start).
    times = [t for _, t in yt.downloads[1:]]
    assert (times[1] - times[0]).total_seconds() == 20


def test_a_click_that_was_refused_doesnt_pause_the_queue(
    lib: Library, clock: FakeClock, yt: FakeYouTube, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23: a refused look-up is remembered for the owner's next clicks. The queue goes
    by what its own requests are told, and its pause has its own words."""

    def times_a_song(ctx: queue.JobContext) -> Outcome:
        youtube.sources(ctx.payload["video_id"])
        return Outcome.done("timed")

    kinds = {"replace": Kind(times_a_song, network=True)}
    said = "ERROR: [youtube] x: Sign in to confirm you're not a bot."
    monkeypatch.setattr(youtube, "_recent", {
        (vid(1), None): (time.monotonic(), {"formats": []})})  # fmt: skip
    youtube._refused_now()
    enqueue(lib, 2)
    yt.errors[vid(2)] = [said]
    result = run(lib, clock, kinds=kinds)
    assert result.counts == {"done": 1} and result.stopped == "paused_by_youtube"
    assert yt.errors[vid(2)] == []  # asked, whatever the click was told
    status = queue.status(lib.paths, now=clock.t)
    assert status["reason"] == f"{youtube.DOWNLOADS_REFUSED} {queue.SIGN_IN_WOULD_HELP}"
    assert status["sign_in_note"] == queue.SIGN_IN_WOULD_HELP
    with open_queue(lib.paths, write=True) as store:  # one from before 2026-12-26
        store.set_meta(queue.YOUTUBE_PAUSE_REASON, youtube.DOWNLOADS_REFUSED)
    status = queue.status(lib.paths, now=clock.t)
    assert status["sign_in_note"] == queue.SIGN_IN_WOULD_HELP
    clock.t += timedelta(hours=6)
    assert queue.status(lib.paths, now=clock.t)["sign_in_note"] is None  # over


# ---- the owner's sign-in, when YouTube asks for one (2026-12-26) -----------------------

BOT = "ERROR: [youtube] x: Sign in to confirm you’re not a bot."


@pytest.fixture
def signs_in(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """A sign-in read from Safari is set up; the list is each time it was looked for."""
    save_account("youtube", {"browser": "safari", "premium": False, "works": True})
    looked: list[str] = []
    monkeypatch.setattr(youtube, "_require_sign_in", lambda ydl, browser: looked.append(browser))
    return looked


def test_turned_away_the_waits_grow_and_a_song_that_comes_starts_them_again(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 2)
    yt.errors[vid(1)] = [BOT] * 3
    yt.errors[vid(2)] = [BOT] * 2
    waits = []
    for _ in range(5):
        result = run(lib, clock)
        assert result.stopped == "paused_by_youtube" and result.resume_at is not None
        waits.append((result.resume_at - clock.t) // timedelta(hours=1))
        asked = len(yt.formats)
        assert run(lib, clock).stopped == "paused_by_youtube" and len(yt.formats) == asked
        clock.t = result.resume_at
        if len(waits) == 4:  # one that comes, before the fifth
            enqueue(lib, 1, first=3)
    assert waits == [1, 3, 6, 6, 1]
    assert run(lib, clock).stopped == "empty"
    assert [v for v, _ in yt.downloads] == [vid(3), vid(2), vid(1)]


def test_the_song_turned_away_goes_behind_the_others(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """27 Dec 2026: one song was asked for at the end of every pause, on three days running,
    and turned away each time, with four behind it that were never asked for."""
    _, (one, two, *_) = enqueue(lib, 4)
    yt.errors[vid(1)] = [BOT] * 2
    yt.errors[vid(2)] = [BOT]
    first = run(lib, clock).resume_at
    assert first is not None and jobs(lib)[one]["last_error"] == queue.ASKED_AFTER_THE_OTHERS
    clock.t = first
    second = run(lib, clock).resume_at  # the second song, turned away as well
    assert second is not None and second - first == timedelta(hours=3)
    assert jobs(lib)[two]["state"] == "queued" and yt.downloads == []
    clock.t = second
    # The two that were never asked for, then the one turned away longest ago.
    third = run(lib, clock).resume_at
    assert third is not None and yt.errors[vid(1)] == []
    assert [v for v, _ in yt.downloads] == [vid(3), vid(4)]
    assert jobs(lib)[one]["attempts"] == 1  # others had come since: counted now
    assert jobs(lib)[two]["attempts"] == 0
    # One the owner adds meanwhile is before both of them.
    enqueue(lib, 1, first=5)
    clock.t = third
    assert run(lib, clock).stopped == "empty"
    assert [v for v, _ in yt.downloads][2:] == [vid(5), vid(2), vid(1)]


def test_a_song_turned_away_isnt_put_behind_the_whole_library(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """The library's own replacements go after what the owner asked for. One of those turned
    away waits for one of them to come, not for all."""
    kinds = {**KINDS, "download": Kind(download_job, network=True)}
    enqueue(lib, 1, kind="download")
    enqueue(lib, 5, first=11)
    yt.errors[vid(1)] = [BOT]
    first = run(lib, clock, kinds=kinds).resume_at
    assert first is not None and yt.downloads == []
    clock.t = first
    assert run(lib, clock, kinds=kinds).stopped == "empty"
    assert [v for v, _ in yt.downloads][:3] == [vid(11), vid(1), vid(12)]


def test_songs_never_given_dont_hold_up_the_librarys_own_work(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """Of three always turned away one is asked for after each that comes, not all three."""
    kinds = {**KINDS, "download": Kind(download_job, network=True)}
    enqueue(lib, 3, kind="download")
    enqueue(lib, 30, first=11)
    for n in (1, 2, 3):
        yt.errors[vid(n)] = [BOT] * 50
    rests = 0
    while (result := run(lib, clock, kinds=kinds)).stopped != "empty":
        assert result.resume_at is not None
        rests, clock.t = rests + 1, result.resume_at
        came = len(yt.downloads)
        assert came == 30 or came >= rests - 3, "something else is asked for after a rest"
    assert rests == 3 + 3 * queue.MAX_ATTEMPTS and len(yt.downloads) == 30
    assert [jobs(lib)[n]["state"] for n in (1, 2, 3)] == ["failed"] * 3


def test_a_song_refused_two_ways_isnt_the_next_asked_for(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """Of the ones turned away, the queue asks for one that wasn't also refused just now."""
    enqueue(lib, 2)
    yt.errors[vid(1)] = [BOT, REFUSED]
    yt.errors[vid(2)] = [BOT]
    for _ in range(2):  # 1, then 2
        until = run(lib, clock).resume_at
        assert until is not None
        clock.t = until
    enqueue(lib, 1, first=3)
    yt.errors[vid(3)] = [REFUSED]
    # 3 is refused, then 1: the queue rests half an hour, and 2 is next, both the others ready.
    until = run(lib, clock).resume_at
    assert until is not None and yt.errors[vid(1)] == yt.errors[vid(3)] == []
    clock.t = until
    assert run(lib, clock).stopped == "empty"
    assert next(v for v, _ in yt.downloads) == vid(2)


def test_a_songs_own_arrival_isnt_another_coming(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """Turned away, then here but failing on something else, then turned away again: nothing
    else has come, so that isn't counted against it."""
    fails = [True]

    def falls_over(ctx: queue.JobContext) -> Outcome:
        ctx.download(ctx.payload["video_id"])
        if fails:
            fails.clear()
            yt.errors[vid(1)] = [BOT]
            raise MusicOrgError("The tags couldn't be written.")
        return Outcome.done()

    kinds = {"replace": Kind(falls_over, network=True)}
    enqueue(lib, 1)
    yt.errors[vid(1)] = [BOT]
    first = run(lib, clock, kinds=kinds).resume_at
    assert first is not None
    clock.t = first
    second = run(lib, clock, kinds=kinds).resume_at
    assert second is not None and second - clock.t == timedelta(hours=1)
    assert jobs(lib)[1]["attempts"] == 1  # the tags' failure, and no more


def test_refused_with_the_sign_in_given_a_song_goes_behind_too(
    lib: Library, clock: FakeClock, yt: FakeYouTube, signs_in: list[str]
) -> None:
    enqueue(lib, 2)
    yt.errors[vid(1)] = [BOT] * 20
    until = run(lib, clock).resume_at
    assert until is not None and yt.signed_in == [None, "safari"]
    for n in range(queue.MAX_ATTEMPTS):
        clock.t = until
        until = run(lib, clock).resume_at  # another comes, and this one is turned away again
        assert until is not None and len(yt.downloads) == n + 1
        enqueue(lib, 1, first=3 + n)
    assert jobs(lib)[1]["state"] == "failed"
    assert jobs(lib)[1]["last_error"] == queue.ONLY_THIS_ONE_SIGNED_IN


def test_a_sign_in_that_cant_be_read_doesnt_ask_for_the_same_song_again(
    lib: Library, clock: FakeClock, yt: FakeYouTube, signs_in: list[str],
    monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    def lost(ydl: Any, browser: str) -> None:
        raise SignInError("Safari isn't signed in to YouTube.")

    monkeypatch.setattr(youtube, "_require_sign_in", lost)
    enqueue(lib, 3)
    yt.errors[vid(1)] = [BOT] * 20
    first = run(lib, clock).resume_at
    assert first is not None and yt.downloads == []
    clock.t = first
    again = run(lib, clock).resume_at
    assert [v for v, _ in yt.downloads] == [vid(2), vid(3)]
    # It's counted as any refusal is, others having come: it isn't asked for for ever.
    for n in range(1, queue.MAX_ATTEMPTS):
        assert again is not None and jobs(lib)[1]["attempts"] == n
        clock.t = again
        enqueue(lib, 1, first=3 + n)
        again = run(lib, clock).resume_at
    assert jobs(lib)[1]["state"] == "failed"


def test_a_sign_in_checked_gives_the_song_turned_away_its_place_back(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 3)
    yt.errors[vid(1)] = [BOT]
    assert run(lib, clock).stopped == "paused_by_youtube"
    assert queue.answer_with_sign_in(lib.paths, "safari") is True
    assert run(lib, clock).stopped == "empty"
    assert [v for v, _ in yt.downloads] == [vid(1), vid(2), vid(3)]


def test_only_one_song_turned_away_while_others_come_is_set_aside(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """One the service never gives without a sign-in would be asked for ever, and pause every
    song added after it."""
    _, (one,) = enqueue(lib, 1)
    yt.errors[vid(1)] = [BOT] * 20
    for _ in range(4):  # nothing else comes: it may be this computer, so it isn't counted
        result = run(lib, clock)
        assert result.stopped == "paused_by_youtube" and result.resume_at is not None
        clock.t = result.resume_at
    assert jobs(lib)[one]["attempts"] == 0
    for n in range(queue.MAX_ATTEMPTS):
        assert jobs(lib)[one]["state"] == "queued" and jobs(lib)[one]["attempts"] == n
        enqueue(lib, 1, first=2 + n)
        result = run(lib, clock)
        assert result.stopped == "paused_by_youtube" and result.resume_at is not None
        assert result.resume_at - clock.t == timedelta(hours=1)
        clock.t = result.resume_at
    assert jobs(lib)[one]["state"] == "failed"
    assert jobs(lib)[one]["last_error"] == queue.ONLY_THIS_ONE_TURNED_AWAY
    assert run(lib, clock).stopped == "empty"


def test_a_wait_is_never_longer_than_the_setting(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 1)
    yt.errors[vid(1)] = [BOT] * 2
    first = run(lib, clock, settings(youtube_pause_hours=2)).resume_at
    assert first is not None and first - clock.t == timedelta(hours=1)
    clock.t = first
    second = run(lib, clock, settings(youtube_pause_hours=2)).resume_at
    assert second is not None and second - clock.t == timedelta(hours=2)


def test_asked_for_a_sign_in_the_queue_goes_on_with_the_owners(
    lib: Library, clock: FakeClock, yt: FakeYouTube, signs_in: list[str]
) -> None:
    enqueue(lib, 4)
    yt.errors[vid(2)] = [BOT]
    result = run(lib, clock)
    assert result.stopped == "empty" and result.counts == {"done": 4}
    # Asked for without it until YouTube wanted one, then every one with it, at the same pace.
    assert yt.signed_in == [None, None, "safari", "safari", "safari"]
    assert signs_in == ["safari"] * 3
    assert [v for v, _ in yt.downloads] == [vid(1), vid(2), vid(3), vid(4)]
    assert all(b - a >= timedelta(seconds=20) for (_, a), (_, b) in pairwise(yt.downloads))
    assert jobs(lib)[2]["attempts"] == 1  # the one that was turned away isn't counted
    assert queue.status(lib.paths, now=clock.t)["daily_count"] == 4  # nor in the day's

    # Six hours on, one asks without it again: the account is used only while it's wanted.
    clock.t += timedelta(hours=6)
    enqueue(lib, 1, first=5)
    assert run(lib, clock).stopped == "empty"
    assert yt.signed_in[-1] is None


def test_turned_away_signed_in_as_well_the_queue_pauses(
    lib: Library, clock: FakeClock, yt: FakeYouTube, signs_in: list[str]
) -> None:
    enqueue(lib, 2)
    yt.errors[vid(1)] = [BOT, BOT]
    result = run(lib, clock)
    assert result.stopped == "paused_by_youtube" and yt.signed_in == [None, "safari"]
    status = queue.status(lib.paths, now=clock.t)
    assert status["reason"] == youtube.DOWNLOADS_REFUSED_SIGNED_IN
    assert status["sign_in_note"] == queue.SIGN_IN_WASNT_ENOUGH  # only waiting is left
    assert status["daily_count"] == 0  # it only asked who's asking, both times
    # Checking the sign-in again doesn't end that one, forgotten in between or not: it was
    # given. Another browser's does.
    assert queue.answer_with_sign_in(lib.paths, "safari") is False
    assert queue.answer_with_sign_in(lib.paths, "firefox") is True
    assert queue.status(lib.paths, now=clock.t)["state"] == "idle"


def test_too_many_requests_isnt_answered_with_a_sign_in(
    lib: Library, clock: FakeClock, yt: FakeYouTube, signs_in: list[str]
) -> None:
    enqueue(lib, 2)
    yt.errors[vid(1)] = ["ERROR: [youtube] x: HTTP Error 429: Too Many Requests"]
    assert run(lib, clock).stopped == "paused_by_youtube"
    assert yt.signed_in == [None] and signs_in == []
    reason = queue.status(lib.paths, now=clock.t)["reason"]
    assert reason == youtube.DOWNLOADS_SLOWED and queue.SIGN_IN_WOULD_HELP not in reason
    # Nor is it this song's own trouble: it keeps its place, and says what the pause says.
    assert jobs(lib)[1]["last_error"] == reason
    clock.t += timedelta(hours=1)
    assert run(lib, clock).stopped == "empty"
    assert [v for v, _ in yt.downloads] == [vid(1), vid(2)]


def test_a_sign_in_that_cant_be_read_pauses_and_says_why(
    lib: Library, clock: FakeClock, yt: FakeYouTube, signs_in: list[str],
    monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    def lost(ydl: Any, browser: str) -> None:
        raise SignInError("Safari isn't signed in to YouTube.")

    monkeypatch.setattr(youtube, "_require_sign_in", lost)
    enqueue(lib, 2)
    yt.errors[vid(1)] = [BOT]
    result = run(lib, clock)
    assert result.stopped == "paused_by_youtube" and yt.signed_in == [None]
    status = queue.status(lib.paths, now=clock.t)
    assert status["reason"] == f"{youtube.DOWNLOADS_REFUSED} Safari isn't signed in to YouTube."
    assert status["sign_in_note"] == "Safari isn't signed in to YouTube."
    assert [job["attempts"] for job in jobs(lib).values()] == [0, 0]
    assert status["daily_count"] == 0  # nothing was fetched
    # Put right and checked in Settings: the pause is over, and they go on signed in.
    monkeypatch.setattr(youtube, "_require_sign_in", lambda ydl, browser: None)
    assert queue.answer_with_sign_in(lib.paths, "safari") is True
    with open_queue(lib.paths, write=True) as store:  # (this test's clock is in 2100)
        store.set_meta(queue.SIGNED_IN_UNTIL, queue._iso(clock.t + timedelta(hours=1)))
    assert run(lib, clock).stopped == "empty"
    assert yt.signed_in == [None, "safari", "safari"]


def test_a_pause_for_anything_else_isnt_ended_by_a_sign_in(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    assert queue.answer_with_sign_in(lib.paths, "safari") is False
    enqueue(lib, 2)
    yt.errors[vid(1)], yt.errors[vid(2)] = [REFUSED], [REFUSED]
    assert run(lib, clock).stopped == "paused_by_youtube"  # the rest after two refusals
    assert queue.answer_with_sign_in(lib.paths, "safari") is False
    assert queue.status(lib.paths, now=clock.t)["state"] == "paused_by_youtube"


def test_a_look_up_in_a_job_is_signed_in_too_and_a_click_never_is(
    lib: Library, clock: FakeClock, yt: FakeYouTube, signs_in: list[str],
    monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    monkeypatch.setattr(youtube, "_recent", {})
    seen: list[str | None] = []

    def times_a_song(ctx: queue.JobContext) -> Outcome:
        seen.append(youtube._sign_in_for(ctx.payload["video_id"]))
        assert youtube._sign_in_for("sc:123") is None  # SoundCloud isn't who asked
        youtube.sources(ctx.payload["video_id"])
        return Outcome.done("timed")

    enqueue(lib, 2)
    yt.errors[vid(1)] = [BOT]
    result = run(lib, clock, kinds={"replace": Kind(times_a_song, network=True)})
    assert result.counts == {"done": 2} and seen == [None, "safari", "safari"]
    assert yt.signed_in == [None, "safari", "safari"]
    # The owner's own click a moment later isn't given what the account was: it asks itself.
    assert youtube._sign_in_for(vid(1)) is None
    monkeypatch.setattr(youtube, "_refused_at", None)  # (past the ten minutes a click waits)
    youtube.sources(vid(2))
    assert yt.signed_in[-1] is None and len(yt.signed_in) == 4


def test_a_job_that_goes_without_what_it_looks_up_still_tells_of_a_lost_sign_in(
    lib: Library, clock: FakeClock, yt: FakeYouTube, signs_in: list[str],
    monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    """A song that's here is kept without its cover; the sign-in that couldn't be read for it is
    the next song's trouble too, and one asked for a moment ago is what's wanted."""

    def without(ctx: queue.JobContext) -> Outcome:
        ctx.went_without(SignInError("Safari isn't signed in to YouTube."))
        return Outcome.done("kept")

    enqueue(lib, 2)
    result = run(lib, clock, kinds={"replace": Kind(without, network=True)})
    assert result.counts == {"done": 1} and result.stopped == "paused_by_youtube"
    status = queue.status(lib.paths, now=clock.t)
    assert status["sign_in_note"] == "Safari isn't signed in to YouTube."


def test_a_sign_in_the_last_check_couldnt_use_isnt_used(
    lib: Library, clock: FakeClock, yt: FakeYouTube, signs_in: list[str]
) -> None:
    save_account("youtube", {"browser": "safari", "premium": False, "works": False})
    enqueue(lib, 1)
    yt.errors[vid(1)] = [BOT]
    assert run(lib, clock).stopped == "paused_by_youtube"
    assert yt.signed_in == [None] and signs_in == []
    assert queue.status(lib.paths, now=clock.t)["sign_in_note"] == queue.SIGN_IN_NEEDS_CHECKING
    # One checked before 26 December, which said nothing of it, is.
    save_account("youtube", {"browser": "safari", "premium": True})
    assert queue.sign_in_browser() == "safari"


def test_only_a_song_from_youtube_starts_its_waits_again(
    lib: Library, clock: FakeClock, yt: FakeYouTube, monkeypatch: pytest.MonkeyPatch
) -> None:
    asked, real = [], youtube.download_audio

    def download(video_id: str, dest: Path, **how: Any) -> tuple[Path, dict[str, Any]]:
        asked.append(video_id)
        if youtube.is_soundcloud(video_id):
            return dest / "a.m4a", {"format_id": "http_mp3_1_0"}
        return real(video_id, dest, **how)

    monkeypatch.setattr(youtube, "download_audio", download)
    b = fileops.open_batch(lib, "download")
    queue.add_jobs(lib, [{"batch_id": b.batch_id, "plan_id": "p", "kind": "replace",
                          "item_id": None, "payload": {"video_id": "sc:123"}}])  # fmt: skip
    enqueue(lib, 1)
    yt.errors[vid(1)] = [BOT]
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.YOUTUBE_REFUSALS, "1")  # an hour's wait, and nothing since
    result = run(lib, clock)
    assert asked == ["sc:123", vid(1)] and result.counts == {"done": 1}
    assert result.resume_at is not None and result.resume_at - clock.t == timedelta(hours=3)


def test_try_now_makes_one_try_in_a_pause_and_goes_back_to_it(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """The owner's Try Now: turned away again, the pause ends when it would have, and isn't
    counted; a song that comes brings the rest."""
    enqueue(lib, 2)
    assert queue.try_now(lib.paths, now=clock.t) is False  # nothing to try: no pause
    yt.errors[vid(1)] = [BOT]
    yt.errors[vid(2)] = [BOT]  # what the try asks for: another song than the one refused
    until = run(lib, clock).resume_at
    assert until is not None and until - clock.t == timedelta(hours=1)
    clock.t += timedelta(minutes=4)
    with pytest.raises(UserError, match="Try again in 6 minutes"):
        queue.try_now(lib.paths, now=clock.t)
    assert queue.status(lib.paths, now=clock.t)["state"] == "paused_by_youtube"
    clock.t += timedelta(minutes=7)
    assert queue.try_now(lib.paths, now=clock.t) is True
    assert queue.status(lib.paths, now=clock.t)["state"] == "idle"
    assert run(lib, clock).resume_at == until and len(yt.signed_in) == 2
    with pytest.raises(UserError, match="less than ten minutes"):
        queue.try_now(lib.paths, now=clock.t)
    clock.t += timedelta(minutes=15)
    assert queue.try_now(lib.paths, now=clock.t) is True
    assert run(lib, clock).counts == {"done": 2}
    # The next refusal is the first in a row, and none of that is left over for it.
    enqueue(lib, 1, first=5)
    yt.errors[vid(5)] = [BOT]
    began = run(lib, clock).resume_at
    assert began is not None and began - clock.t == timedelta(hours=1)


def test_try_now_isnt_for_a_pause_a_sign_in_wouldnt_end(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 1)
    yt.errors[vid(1)] = ["ERROR: [youtube] x: HTTP Error 429: Too Many Requests"]
    run(lib, clock)
    clock.t += timedelta(minutes=30)
    assert queue.try_now(lib.paths, now=clock.t) is False
    assert queue.status(lib.paths, now=clock.t)["state"] == "paused_by_youtube"


def test_how_long_what_waits_takes(lib: Library, clock: FakeClock) -> None:
    cfg = settings(pause_min_s=60, pause_max_s=120, quiet_start_min_s=60,
                   quiet_start_max_s=120, daily_cap=250)  # fmt: skip
    pace, now = cfg.throttle(), clock.t
    assert queue._time_left(5, [], pace, now, now) == 8 * 60  # 90 s and the work, five times
    # A thousand: 250 in seven hours, the last of them three days after.
    assert queue._time_left(1000, [], pace, now, now) == 3 * 86400 + 7 * 3600
    # Today's are counted: with 249 of them an hour old, one goes now and the next in 23 hours.
    today = [now - timedelta(hours=1)] * 249
    assert queue._time_left(1, today, pace, now, now) == 120
    assert queue._time_left(2, today, pace, now, now) == 23 * 3600
    # As much as the app said when they were asked for, at any pace.
    standard = settings()
    for many in (1, 20, 100):
        left_s = queue._time_left(many, [], standard.throttle(), now, now)
        assert abs(left_s / 60 - pipeline.estimate_minutes(many, 0, standard)) <= 1

    def left() -> int | None:
        return queue.status(lib.paths, now=now, config=cfg)["time_left_s"]

    enqueue(lib, 40, kind="swap")  # the library's own work goes after, and isn't what's asked
    assert left() is None
    _, (one, other) = enqueue(lib, 2, kind="download")
    assert left() == 180
    # Both waiting for their next try: from when the first of them may be.
    with open_queue(lib.paths, write=True) as store:
        for job, minutes in ((one, 30), (other, 15)):
            when = queue._iso(now + timedelta(minutes=minutes))
            store.update_job(job, queue._iso(now), next_attempt_at=when)
    assert left() == 15 * 60 + 180
    queue.pause(lib.paths)
    assert left() is None


def test_told_to_slow_down_a_shared_look_up_isnt_taken_for_a_bot_check() -> None:
    with youtube.own_requests():
        assert youtube._refusal(False).message == youtube.DOWNLOADS_SLOWED
        assert youtube._refusal(True).message == youtube.DOWNLOADS_REFUSED
    assert youtube._refusal(True).message == youtube.PLAYING_REFUSED


def test_the_queue_asks_for_itself_when_a_click_it_waited_for_was_held_back(
    yt: FakeYouTube, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A click held back for a refusal of a moment ago asked nothing, so it's no answer for a
    job that waited for the same video."""
    monkeypatch.setattr(youtube, "_recent", {})
    click = youtube._Asking()
    click.error = youtube.YouTubeRefusedError(youtube.PLAYING_REFUSED, sent=False)
    monkeypatch.setattr(youtube, "_under_way", {(vid(1), None): click})
    monkeypatch.setattr(click.done, "wait", lambda: youtube._under_way.pop((vid(1), None)))
    with youtube.own_requests():
        assert youtube.sources(vid(1)) is not None
    assert yt.signed_in == [None]
    # One that was sent and refused is the job's refusal too.
    click.error = youtube.YouTubeRefusedError(youtube.PLAYING_REFUSED, wants_sign_in=True)
    youtube._under_way[vid(2), None] = click
    monkeypatch.setattr(click.done, "wait", lambda: None)
    with youtube.own_requests(), pytest.raises(youtube.YouTubeRefusedError) as told:
        youtube.sources(vid(2))
    assert told.value.wants_sign_in and len(yt.signed_in) == 1


def test_the_log_never_has_the_owners_home_folder(caplog: pytest.LogCaptureFixture) -> None:
    said = f'could not find firefox cookies database in "{Path.home()}/Library/Mozilla"'
    with caplog.at_level("DEBUG"):
        for tell in (youtube._YtDlpLog().error, youtube._YtDlpLog().warning,
                     youtube._YtDlpLog().info, youtube._YtDlpLog().debug):  # fmt: skip
            tell(said)
    assert caplog.text.count("~/Library/Mozilla") == 4 and str(Path.home()) not in caplog.text


REFUSED = "ERROR: unable to download video data: HTTP Error 403: Forbidden"


def test_a_refused_download_waits_15_minutes_and_the_next_goes_a_minute_later(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    # The owner's rule of 2026-10-10: the song refused is left alone for 15 minutes, and
    # the queue moves on to another a minute after the refusal.
    enqueue(lib, 2)
    yt.errors[vid(1)] = [REFUSED]
    assert run(lib, clock).stopped == "empty"
    assert [v for v, _ in yt.downloads] == [vid(2), vid(1)]
    second, first_again = (t for _, t in yt.downloads)
    assert second - START == timedelta(minutes=1)
    assert first_again - START == timedelta(minutes=15)


def test_two_refused_in_a_row_rest_the_queue_and_a_third_pauses_it(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 4)
    for n in (1, 2, 3):
        yt.errors[vid(n)] = [REFUSED]
    rest = run(lib, clock)
    assert rest.stopped == "paused_by_youtube"
    assert "2 different downloads in a row failed on the network" in rest.message
    assert rest.resume_at is not None and rest.resume_at - clock.t == timedelta(minutes=30)
    assert clock.t - START == timedelta(minutes=1)  # the second was tried a minute on
    assert queue.status(lib.paths, now=clock.t)["state"] == "paused_by_youtube"
    assert run(lib, clock).stopped == "paused_by_youtube"  # nothing is tried meanwhile
    assert [jobs(lib)[n]["attempts"] for n in (1, 2, 3, 4)] == [1, 1, 0, 0]

    # After the rest a third song is tried, not one of the two again, though both of
    # those have waited out their 15 minutes. Refused too: that's the six hours.
    clock.t = rest.resume_at
    pause = run(lib, clock)
    assert pause.stopped == "paused_by_youtube"
    assert "3 different downloads in a row failed on the network" in pause.message
    assert pause.resume_at is not None and pause.resume_at - clock.t == timedelta(hours=6)
    state = jobs(lib)
    assert [state[n]["state"] for n in (1, 2, 3, 4)] == ["queued"] * 4
    assert [state[n]["attempts"] for n in (1, 2, 3, 4)] == [1, 1, 1, 0]
    assert yt.downloads == []

    # The pause over, the count starts again, and everything arrives.
    clock.t = pause.resume_at
    assert run(lib, clock).stopped == "empty"
    assert sorted(v for v, _ in yt.downloads) == [vid(n) for n in (1, 2, 3, 4)]


def test_the_third_arriving_after_a_rest_starts_the_count_again(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 5)
    for n in (1, 2, 4, 5):  # two refused, one that works, two more refused
        yt.errors[vid(n)] = [REFUSED]
    rest = run(lib, clock)
    assert rest.stopped == "paused_by_youtube" and rest.resume_at is not None
    clock.t = rest.resume_at
    # 3 arrives, then 1 and 2 at their second try; 4 and 5 are refused: two in a row
    # again, and another rest, not the six hours.
    again = run(lib, clock)
    assert [v for v, _ in yt.downloads] == [vid(3), vid(1), vid(2)]
    assert again.stopped == "paused_by_youtube" and again.resume_at is not None
    assert again.resume_at - clock.t == timedelta(minutes=30)
    clock.t = again.resume_at
    done = run(lib, clock)
    assert done.stopped == "empty"
    assert {j["state"] for j in jobs(lib).values()} == {"done"}


def test_a_dropped_connection_counts_as_a_refusal_does(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 3)
    for n in (1, 2):
        yt.errors[vid(n)] = ["ERROR: [youtube] x: Read timed out."]
    rest = run(lib, clock)
    assert rest.stopped == "paused_by_youtube" and rest.resume_at is not None
    assert rest.resume_at - clock.t == timedelta(minutes=30)
    clock.t = rest.resume_at
    done = run(lib, clock)
    assert done.stopped == "empty"
    assert done.counts == {"done": 3}


def test_one_song_refused_again_and_again_doesnt_pause_the_queue(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    # The owner's evening of 2026-10-08: one song refused, its retry refused, refused
    # again in the next run, and every download stopped for six hours.
    enqueue(lib, 1)
    yt.errors[vid(1)] = [REFUSED] * 10  # it's never handed over
    result = run(lib, clock)
    # Tried five times, 15 minutes apart, and counted once: no rest and no pause.
    assert result.stopped == "empty"
    job = jobs(lib)[1]
    assert job["state"] == "failed" and job["attempts"] == 5
    assert clock.t - START == timedelta(minutes=60)
    assert queue.status(lib.paths, now=clock.t)["state"] != "paused_by_youtube"

    # Two more songs refused as well, nothing having arrived since: with the second
    # different one the queue rests, and with the third that's YouTube refusing us.
    enqueue(lib, 2, first=2)
    yt.errors[vid(2)] = [REFUSED]
    yt.errors[vid(3)] = [REFUSED]
    clock.t += timedelta(hours=3)
    rest = run(lib, clock)
    assert rest.stopped == "paused_by_youtube" and rest.resume_at is not None
    assert rest.resume_at - clock.t == timedelta(minutes=30)
    clock.t = rest.resume_at
    pause = run(lib, clock)
    assert pause.stopped == "paused_by_youtube"
    assert "3 different downloads in a row" in pause.message


def test_two_songs_refused_again_after_their_rest_dont_rest_or_pause_again(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    # No third song to try: the two are tried again as their waits end, a minute apart.
    # Each is still one song's trouble, so the queue neither rests again nor pauses.
    enqueue(lib, 2)
    yt.errors[vid(1)] = [REFUSED] * 2
    yt.errors[vid(2)] = [REFUSED] * 2
    rest = run(lib, clock)
    assert rest.stopped == "paused_by_youtube" and rest.resume_at is not None
    clock.t = rest.resume_at
    done = run(lib, clock)
    assert done.stopped == "empty"
    assert [j["attempts"] for j in jobs(lib).values()] == [3, 3]
    first, second = (t for _, t in yt.downloads)
    assert first - rest.resume_at == timedelta(minutes=15)
    assert second - first == timedelta(minutes=1)


def test_a_count_kept_from_before_the_rule_is_still_read(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    # Until 2026-10-10 the count was a list of the downloads alone, with no jobs.
    enqueue(lib, 2)
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.NETWORK_FAILURES, '["job:90", "job:91"]')
    yt.errors[vid(1)] = [REFUSED]
    pause = run(lib, clock)
    assert pause.stopped == "paused_by_youtube"
    assert "3 different downloads in a row" in pause.message


# ---- one video's problems --------------------------------------------------------------


def test_age_restricted_video_is_only_that_job(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    batch_id, _ = enqueue(lib, 3)
    yt.errors[vid(2)] = [
        "ERROR: [youtube] x: Sign in to confirm your age. This video may be inappropriate "
        "for some users."
    ]
    result = run(lib, clock)
    assert result.stopped == "empty"
    state = jobs(lib)
    assert state[2]["state"] == "needs_review"
    assert state[2]["reason"] == "video_unavailable"
    assert "age" in state[2]["last_error"]
    assert state[1]["state"] == state[3]["state"] == "done"
    assert queue.status(lib.paths, now=clock.t)["state"] == "idle"
    assert batch_ended(lib, batch_id)


def test_format_140_missing_goes_to_review_after_one_retry(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 2)
    missing = "ERROR: [youtube] x: Requested format is not available. Use --list-formats"
    yt.errors[vid(1)] = [missing, missing]
    result = run(lib, clock)
    assert result.stopped == "empty"
    state = jobs(lib)
    assert state[1]["state"] == "needs_review"
    assert state[1]["reason"] == "format_140_unavailable"
    assert state[1]["attempts"] == 2
    assert state[2]["state"] == "done"
    assert yt.formats == ["140"] * 3  # never another format
    assert [v for v, _ in yt.downloads] == [vid(2)]


def test_format_140_back_on_the_retry(lib: Library, clock: FakeClock, yt: FakeYouTube) -> None:
    """The research saw "format not available" for a video that had it minutes later."""
    enqueue(lib, 1)
    yt.errors[vid(1)] = ["ERROR: [youtube] x: Requested format is not available."]
    run(lib, clock)
    assert jobs(lib)[1]["state"] == "done"
    assert [v for v, _ in yt.downloads] == [vid(1)]


def test_retries_then_failed(lib: Library, clock: FakeClock, yt: FakeYouTube) -> None:
    enqueue(lib, 1)
    yt.errors[vid(1)] = ["ERROR: something odd"] * 5
    first = run(lib, clock)
    # Retries after 1, 5 and 30 minutes are waited for; the 2-hour one isn't.
    assert first.stopped == "waiting"
    assert jobs(lib)[1]["attempts"] == 4
    assert first.resume_at is not None
    assert first.resume_at - clock.t == timedelta(hours=2)

    clock.t = first.resume_at
    second = run(lib, clock)
    assert second.stopped == "empty"
    job = jobs(lib)[1]
    assert job["state"] == "failed"
    assert job["attempts"] == 5
    assert "something odd" in job["last_error"]


def test_one_somebody_is_waiting_for_is_over_in_seconds(lib: Library, clock: FakeClock) -> None:
    """2026-12-28: an edit of a locked file was tried for two and a half hours, with the reason
    said only then; and tried late, it could go over a newer edit."""
    tried: list[datetime] = []

    def locked(ctx: queue.JobContext) -> queue.Outcome:
        tried.append(clock.t)
        raise FileOperationError("The file is locked.")

    enqueue(lib, 1, kind="edit")
    result = run(lib, clock, kinds={"edit": queue.Kind(locked, False, waited_for=True)})
    assert result.counts == {"retrying": 1, "failed": 1} and len(tried) == 2
    assert tried[1] - tried[0] <= timedelta(seconds=10)
    job = jobs(lib)[1]
    assert (job["state"], job["last_error"]) == ("failed", "The file is locked.")


def test_unknown_kind_fails_at_once(lib: Library, clock: FakeClock) -> None:
    enqueue(lib, 1, kind="lyrics")
    result = run(lib, clock, kinds={})
    assert result.counts == {"failed": 1}
    assert "No handler" in jobs(lib)[1]["last_error"]


def test_a_job_whose_batch_ended_is_cancelled(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    batch_id, _ = enqueue(lib, 1)
    fileops.close_batch(lib, batch_id)
    run(lib, clock)
    assert jobs(lib)[1]["state"] == "cancelled"
    assert yt.downloads == []


# ---- pausing, stopping, crashing -------------------------------------------------------


def test_pause_from_another_process_stops_after_the_current_job(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 3)

    def pause_meanwhile(ctx: queue.JobContext) -> Outcome:
        # A second process, without the lock (this one holds it).
        done = subprocess.run(
            [sys.executable, "-m", "musicorg", "--library", str(lib.root), "queue", "pause"],
            capture_output=True, text=True, encoding="utf-8", timeout=120,
        )  # fmt: skip
        assert done.returncode == 0, done.stderr
        return download_job(ctx)

    result = run(lib, clock, kinds={"replace": Kind(pause_meanwhile, network=True)})
    assert result.stopped == "paused"
    assert [j["state"] for j in jobs(lib).values()] == ["done", "queued", "queued"]
    assert queue.status(lib.paths)["state"] == "paused"

    queue.resume(lib.paths)
    assert run(lib, clock).stopped == "empty"


def test_should_stop_is_checked_between_jobs(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 3)
    asked = []

    def stop_after_first(ctx: queue.JobContext) -> Outcome:
        asked.append(1)
        return download_job(ctx)

    result = run(lib, clock, kinds={"replace": Kind(stop_after_first, network=True)},
                 should_stop=lambda: bool(asked))  # fmt: skip
    assert result.stopped == "stopped"
    assert [j["state"] for j in jobs(lib).values()] == ["done", "queued", "queued"]


def test_a_crash_mid_job_requeues_it_and_discards_its_staging(tmp_path: Path) -> None:
    root = tmp_path / "Library"
    library.init(root)
    with library.open(root, write=True, command="test") as lib:
        batch_id, _ = enqueue(lib, 2)
    crash = tmp_path / "crash.py"
    crash.write_text(
        textwrap.dedent(
            """
            import os, sys
            from pathlib import Path
            from musicorg import library, queue

            def crash(ctx):
                folder = ctx.staging()
                (folder / "abc.m4a.part").write_bytes(b"half a download")
                os._exit(9)

            queue.register("replace", crash, network=True)
            with library.open(Path(sys.argv[1]), write=True, command="crash") as lib:
                queue.run(lib)
            """
        ),
        encoding="utf-8",
    )
    child = subprocess.run(
        [sys.executable, str(crash), str(root)], capture_output=True, text=True, timeout=120,
        env={**os.environ, "PYTHONPATH": str(ENGINE)},
    )  # fmt: skip
    assert child.returncode == 9, child.stderr
    leftover = root / "_Staging" / batch_id / "job-1" / "abc.m4a.part"
    assert leftover.exists()

    seen: list[list[Path]] = []

    def check(ctx: queue.JobContext) -> Outcome:
        seen.append(list(ctx.staging().iterdir()))
        return Outcome.done()

    reports: list[str] = []
    with library.open(root, write=True, command="test") as lib:
        assert jobs(lib)[1]["state"] == "running"
        result = queue.run(
            lib,
            clock=FakeClock().clock(),
            config=settings(),
            kinds={"replace": Kind(check, network=True)},
            report=reports.append,
        )
        assert result.counts == {"done": 2}
        assert jobs(lib)[1]["attempts"] == 2  # the crashed attempt counts
    assert not leftover.exists()
    assert seen == [[], []]
    assert any("interrupted" in r for r in reports)


# ---- undo, status, the CLI -------------------------------------------------------------


def test_undo_cancels_the_batch_s_queued_jobs(lib: Library) -> None:
    batch_id, _ = enqueue(lib, 2)
    result = fileops.undo(lib, batch_id, jobs=queue.BatchJobs(lib))
    assert result.cancelled_jobs == 2
    assert {j["state"] for j in jobs(lib).values()} == {"cancelled"}
    assert batch_ended(lib, batch_id)


def test_status_of_a_library_with_no_queue_yet(lib: Library) -> None:
    status = queue.status(lib.paths)
    assert status["state"] == "idle"
    assert status["queued"] == 0 and status["daily_count"] == 0
    assert status["daily_resume_at"] is None
    assert set(status) >= {"state", "reason", "resume_at", "queued", "running", "done",
                           "failed", "needs_review", "daily_count", "daily_cap"}  # fmt: skip


def test_cli_queue_commands(lib: Library, capsys: pytest.CaptureFixture[str]) -> None:
    from musicorg import cli

    enqueue(lib, 2)
    root = str(lib.root)
    assert cli.main(["--library", root, "queue", "status"]) == 0
    out = capsys.readouterr().out
    assert "Queue: idle." in out and "2 queued" in out and "0 of 250" in out

    assert cli.main(["--library", root, "queue", "pause"]) == 0
    assert "Queue: paused (by you)." in capsys.readouterr().out
    assert cli.main(["--library", root, "queue", "resume", "--json"]) == 0
    assert '"state": "idle"' in capsys.readouterr().out

    lib.close()
    with open_queue(lib.paths, write=True) as store:
        later = queue._iso(datetime.now(UTC) + timedelta(hours=5))
        store.set_meta(queue.YOUTUBE_PAUSED_UNTIL, later)
    assert cli.main(["--library", root, "queue", "run"]) == 4
    captured = capsys.readouterr()
    assert "YouTube is slowing us down" in captured.out


# ---- the computer's clock put right (2026-12-23, the audit) -------------------------------


def test_a_pause_dated_by_a_clock_that_was_ahead_is_lifted(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """A pause written while the computer's clock was a year ahead, then put right, held the
    downloads for a year. No pause is ever longer than the setting's six hours: one further
    ahead than that is the clock having been wrong, and it's lifted. A real one stays."""
    enqueue(lib, 1)
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.YOUTUBE_PAUSED_UNTIL, queue._iso(clock.t + timedelta(days=365)))
        store.set_meta(queue.YOUTUBE_PAUSE_REASON, "YouTube refused three downloads.")
    assert queue.status(lib.paths, now=clock.t, config=settings())["state"] == "idle"
    assert run(lib, clock).counts == {"done": 1}
    with open_queue(lib.paths, write=False) as store:
        assert store.meta(queue.YOUTUBE_PAUSED_UNTIL) is None
    enqueue(lib, 1, first=2)
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.YOUTUBE_PAUSED_UNTIL, queue._iso(clock.t + timedelta(hours=6)))
    assert queue.status(lib.paths, now=clock.t, config=settings())["state"] == "paused_by_youtube"
    assert run(lib, clock).stopped == "paused_by_youtube"


def test_a_download_dated_ahead_of_the_clock_isnt_counted(lib: Library, clock: FakeClock) -> None:
    """Counted downloads dated a year ahead held the daily limit for a year."""
    ahead = [queue._iso(clock.t + timedelta(days=365, seconds=n)) for n in range(3)]
    just = queue._iso(clock.t + timedelta(seconds=20))  # a moment's difference still counts
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.DOWNLOADS, json.dumps([*ahead, just]))
    said = queue.status(lib.paths, now=clock.t, config=settings())
    assert said["daily_count"] == 1


def test_a_retry_dated_by_a_clock_that_was_ahead_is_tried_now(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """No job waits more than two hours to retry: one dated a year ahead is tried now."""
    _, (job,) = enqueue(lib, 1)
    with open_queue(lib.paths, write=True) as store:
        store.update_job(job, queue._iso(clock.t),
                         next_attempt_at=queue._iso(clock.t + timedelta(days=365)))  # fmt: skip
    assert run(lib, clock).counts == {"done": 1}
    assert yt.downloads[0][1] < START + timedelta(minutes=5)


def test_a_clock_put_back_during_the_pace_doesnt_lengthen_it(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """2026-12-23 (a second reading): the wait between downloads was a date, looked at
    against the clock: put back three hours while the engine waited, it waited three hours
    and more. Now the time slept is counted too."""
    enqueue(lib, 2)
    real = clock.sleep
    put_back = [False]

    def sleep(seconds: float) -> None:
        if yt.downloads and not put_back[0]:
            put_back[0] = True
            clock.t -= timedelta(hours=3)  # the computer's clock put right, mid-wait
        real(seconds)

    clock.sleep = sleep  # type: ignore[method-assign]
    assert run(lib, clock).counts == {"done": 2}
    assert clock.slept < 5 * 60  # the pace between two downloads, not three hours of it


# ---- downloads held by the queue itself (2026-12-23, the audit) ---------------------------

BROKEN = "ERROR: [youtube] {}: Unable to extract player response; please report this issue"


def test_three_songs_failing_the_same_way_hold_downloads_an_hour(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """A change at the service failed every song the same way, and a long list burnt down to
    `failed` song by song. Now the third different song in a row holds the downloads for an
    hour, saying why; then one song tries again, and holds them again if it fails alike."""
    enqueue(lib, 5)
    yt.errors = {vid(n): [BROKEN.format(vid(n))] * 9 for n in range(1, 6)}
    result = run(lib, clock)
    assert result.stopped == "held" and result.resume_at == clock.t + timedelta(hours=1)
    assert [j["attempts"] for j in jobs(lib).values()] == [1, 1, 1, 0, 0]
    said = queue.status(lib.paths, now=clock.t, config=settings())
    assert said["state"] == "held" and said["resume_at"] == queue._iso(result.resume_at)
    assert "3 songs in a row couldn't be downloaded" in said["reason"]
    assert "Unable to extract player response" in said["reason"]
    assert said["reason"].count(youtube.MAY_NEED_UPDATING) == 1  # Update the Downloader's cue

    clock.t = result.resume_at  # an hour on: one song tries, and fails the same way
    again = run(lib, clock)
    assert again.stopped == "held" and again.resume_at == clock.t + timedelta(hours=1)
    assert sum(j["attempts"] for j in jobs(lib).values()) == 4

    yt.errors = {}  # the service mended (yt-dlp brought up to date): they all come
    clock.t = again.resume_at
    assert run(lib, clock).counts == {"done": 5}
    with open_queue(lib.paths, write=False) as store:
        assert store.meta(queue.SAME_FAILURES) is None


def test_songs_failing_different_ways_dont_hold(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 3)
    yt.errors = {
        vid(1): [BROKEN.format(vid(1))],
        vid(2): [f"ERROR: [youtube] {vid(2)}: Requested format is not available"],
        vid(3): [BROKEN.format(vid(3))],
    }
    result = run(lib, clock)
    assert result.stopped == "empty" and result.counts["done"] == 3  # each came at its retry


def test_a_full_drive_holds_downloads_before_one_starts(
    lib: Library, clock: FakeClock, yt: FakeYouTube, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Under 1 GB free, no download starts (its attempt not counted, nothing counted in the
    day's limit): it says so, and looks again every ten minutes."""
    free = {"bytes": 300 * 1000**2}
    monkeypatch.setattr(queue, "_free_bytes", lambda root: free["bytes"])
    enqueue(lib, 2)
    result = run(lib, clock)
    assert result.stopped == "held" and result.resume_at == clock.t + queue.NO_ROOM_WAIT
    assert yt.downloads == [] and [j["attempts"] for j in jobs(lib).values()] == [0, 0]
    said = queue.status(lib.paths, now=clock.t, config=settings())
    assert said["state"] == "held" and "0.3 GB free" in said["reason"]
    assert said["daily_count"] == 0
    free["bytes"] = 50 * 1000**3
    clock.t = result.resume_at
    assert run(lib, clock).counts == {"done": 2}


def test_resume_lifts_the_queues_own_hold(lib: Library, clock: FakeClock) -> None:
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.HELD_UNTIL, queue._iso(datetime.now(UTC) + timedelta(minutes=50)))
        store.set_meta(queue.HELD_REASON, "3 songs in a row couldn't be downloaded.")
    assert queue.status(lib.paths, config=settings())["state"] == "held"
    assert queue.resume(lib.paths)["state"] == "idle"


# ---- what can go goes on while downloads can't (2026-12-24) --------------------------------


def noting(done: list[tuple[str, datetime]], clock: FakeClock) -> dict[str, Kind]:
    """Kinds of work that only note when each was done, beside the downloads."""

    def note(ctx: Any) -> Outcome:
        done.append((ctx.job["kind"], clock.t))
        return Outcome.done()

    here = {kind: Kind(note, network=False) for kind in ("adopt", "tidy", "lyrics", "artwork")}
    return {**KINDS, **here}


def with_details(lib: Library) -> int:
    """A rip to copy in with its match's official details, which asks the music service."""
    b = fileops.open_batch(lib, "adopt")
    payload = {"ops": [{"action": "adopt_details"}]}
    (job,) = queue.add_jobs(lib, [{"batch_id": b.batch_id, "kind": "adopt", "payload": payload}])
    return job


def test_a_folder_copied_in_and_lyrics_dont_wait_for_the_days_limit(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """A folder copied in after a playlist longer than the day's limit waited days for the
    last download, and so did Find Missing Lyrics."""
    cfg = settings(daily_cap=1)
    enqueue(lib, 3)
    enqueue(lib, 2, kind="adopt")
    enqueue(lib, 1, kind="lyrics")
    details = with_details(lib)
    done: list[tuple[str, datetime]] = []
    result = run(lib, clock, cfg, kinds=noting(done, clock))
    assert result.stopped == "daily_cap" and result.resume_at == START + timedelta(hours=24)
    assert len(yt.downloads) == 1
    assert sorted(kind for kind, _ in done) == ["adopt", "adopt", "adopt", "lyrics"]
    assert jobs(lib)[details]["state"] == "done"  # the limit is on downloads, not look-ups


def test_in_a_pause_a_rest_or_a_hold_only_what_asks_nothing_goes_on(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    enqueue(lib, 1)
    enqueue(lib, 1, kind="lyrics")
    enqueue(lib, 1, kind="artwork")
    details = with_details(lib)
    done: list[tuple[str, datetime]] = []
    kinds = noting(done, clock)
    for until, stopped in (
        (queue.YOUTUBE_PAUSED_UNTIL, "paused_by_youtube"),
        (queue.HELD_UNTIL, "held"),
    ):
        with open_queue(lib.paths, write=True) as store:
            store.set_meta(until, queue._iso(clock.t + timedelta(minutes=50)))
        enqueue(lib, 1, kind="adopt")
        enqueue(lib, 1, kind="tidy")
        done.clear()
        result = run(lib, clock, kinds=kinds)
        assert result.stopped == stopped
        assert result.resume_at == clock.t + timedelta(minutes=50)
        assert [kind for kind, _ in done] == ["adopt", "tidy"]
        assert yt.downloads == [] and jobs(lib)[details]["state"] == "queued"
        with open_queue(lib.paths, write=True) as store:
            store.set_meta(until, None)
    assert run(lib, clock, kinds=kinds).stopped == "empty"
    assert jobs(lib)[details]["state"] == "done" and len(yt.downloads) == 1


def test_the_app_is_told_only_what_changed_of_a_long_list(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-26: a thousand songs take days, and all of their list went to the app every
    second of them."""
    enqueue(lib, 3, kind="download")
    first = queue.downloads_since(lib.paths, None)
    assert first["downloads"] == queue.downloads(lib.paths) and len(first["downloads"]) == 3
    mark = first["mark"]
    same = {"downloads": None, "mark": mark, "under_way": []}
    assert queue.downloads_since(lib.paths, mark) == same
    assert queue.downloads_since(lib.paths, "another list's")["downloads"] == first["downloads"]

    # Whatever changes of a job makes it another list, in the same second too.
    ids = sorted(d["job_id"] for d in first["downloads"])
    now = "2026-12-26T00:00:00Z"  # the same second for every change

    def changed() -> str:
        nonlocal mark
        found = queue.downloads_since(lib.paths, mark)
        assert found["downloads"] == queue.downloads(lib.paths) and found["mark"] != mark
        mark = found["mark"]
        return mark

    with open_queue(lib.paths, write=True) as store:
        store.update_job(ids[0], now, state="running")
    changed()
    # How far the one under way has got is said, and doesn't make it another.
    monkeypatch.setattr(queue, "progress_of", lambda job_id: 0.42)
    assert queue.downloads_since(lib.paths, mark) == {
        "downloads": None, "mark": mark, "under_way": [{"job_id": ids[0], "progress": 0.42}],
    }  # fmt: skip
    with open_queue(lib.paths, write=True) as store:
        store.update_job(ids[0], now, state="failed", last_error="It didn't come.")
    changed()
    with open_queue(lib.paths, write=True) as store:
        store.update_job(ids[0], now, state="failed", last_error="It still didn't.")
    changed()
    enqueue(lib, 1, kind="download")
    changed()
    enqueue(lib, 1, kind="lyrics")  # not one of the owner's downloads
    assert queue.downloads_since(lib.paths, mark)["downloads"] is None
    queue.dismiss_waiting(lib)
    changed()

    # One that starts between the look at the list and the list itself: the mark is of what
    # was given, so it isn't taken for the list as it was once the song is queued again.
    enqueue(lib, 1, kind="download")
    was = queue.downloads_since(lib.paths, None)
    (job,) = (d["job_id"] for d in was["downloads"] if d["state"] == "queued")
    look = QueueStore.standing

    def starts_after_the_look(store: QueueStore, *args: Any) -> Any:
        found = look(store, *args)
        with open_queue(lib.paths, write=True) as other:
            other.update_job(job, now, state="running")
        return found

    with monkeypatch.context() as m:
        m.setattr(QueueStore, "standing", starts_after_the_look)
        found = queue.downloads_since(lib.paths, None)
    assert [d["state"] for d in found["downloads"] if d["job_id"] == job] == ["running"]
    assert found["mark"] != was["mark"]


def test_what_the_computer_is_kept_awake_for_through_a_wait(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-26: for what goes on by itself after it. Not through the queue's own holds: one
    for a full drive follows another every ten minutes, and the computer never slept again."""
    assert not queue.goes_on_after_a_wait(lib.paths)
    enqueue(lib, 1, kind="swap")
    assert queue.goes_on_after_a_wait(lib.paths)
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.SIGN_IN_PROBLEM, "Brave isn't signed in.")
    assert not queue.goes_on_after_a_wait(lib.paths)
    enqueue(lib, 1)
    assert queue.goes_on_after_a_wait(lib.paths)
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.YOUTUBE_PAUSED_UNTIL, _iso_in(hours=1))
    assert queue.goes_on_after_a_wait(lib.paths)
    queue.pause(lib.paths)
    assert not queue.goes_on_after_a_wait(lib.paths)
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.PAUSED, None)
        store.set_meta(queue.YOUTUBE_PAUSED_UNTIL, None)
        store.set_meta(queue.HELD_UNTIL, _iso_in(minutes=10))
    assert not queue.goes_on_after_a_wait(lib.paths)


def _iso_in(**how: int) -> str:
    return (datetime.now(UTC) + timedelta(**how)).isoformat()


def test_downloads_paused_by_the_owner_hold_up_nothing_else(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """2026-12-25: the app has a button for it now, and until Resume an Edit Details, a Delete
    or a folder being copied in would have waited with the downloads."""
    enqueue(lib, 2)
    enqueue(lib, 1, kind="lyrics")
    enqueue(lib, 1, kind="adopt")
    details = with_details(lib)
    done: list[tuple[str, datetime]] = []
    kinds = noting(done, clock)
    queue.pause(lib.paths)
    result = run(lib, clock, kinds=kinds)
    assert (result.stopped, result.resume_at) == ("paused", None)
    assert sorted(kind for kind, _ in done) == ["adopt", "adopt", "lyrics"]
    assert yt.downloads == [] and jobs(lib)[details]["state"] == "done"

    # Something else that's to be tried again: the queue is started again for it.
    def not_yet(ctx: Any) -> Outcome:
        raise MusicOrgError("Not just now.")

    enqueue(lib, 1, kind="lyrics")
    result = run(lib, clock, kinds={**kinds, "lyrics": Kind(not_yet, network=False)})
    assert (result.stopped, result.resume_at) == ("paused", clock.t + timedelta(minutes=1))

    clock.t += timedelta(minutes=1)
    queue.resume(lib.paths)
    assert run(lib, clock, kinds=kinds).stopped == "empty" and len(yt.downloads) == 2


def test_the_owners_pause_is_said_before_any_other(lib: Library, clock: FakeClock) -> None:
    """2026-12-25: the others end by themselves and say so, and with this on nothing would."""
    enqueue(lib, 1)
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.YOUTUBE_PAUSED_UNTIL, queue._iso(clock.t + timedelta(hours=6)))
    assert queue.status(lib.paths, now=clock.t)["state"] == "paused_by_youtube"
    queue.pause(lib.paths)
    found = queue.status(lib.paths, now=clock.t)
    assert (found["state"], found["reason"], found["resume_at"]) == (
        "paused",
        "paused by you",
        None,
    )
    queue.resume(lib.paths)
    assert queue.status(lib.paths, now=clock.t)["state"] == "paused_by_youtube"


def test_a_refusal_lets_nothing_that_asks_the_service_ahead_of_it(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """The job that's refused pauses the queue as it did; a song from a folder is still
    copied in, and the lyrics wait with the downloads."""
    enqueue(lib, 2)
    enqueue(lib, 2, kind="adopt")
    enqueue(lib, 1, kind="lyrics")
    yt.errors[vid(1)] = ["ERROR: [youtube] x: Sign in to confirm you’re not a bot."]
    done: list[tuple[str, datetime]] = []
    result = run(lib, clock, kinds=noting(done, clock))
    assert result.stopped == "paused_by_youtube"
    assert result.resume_at == START + timedelta(hours=1)
    assert [kind for kind, _ in done] == ["adopt", "adopt"] and yt.downloads == []


def test_songs_are_copied_in_between_two_downloads(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """The pause between downloads is used for the folder; neither waits for the other, and
    the pace is as it was. What asks the service something waits for the downloads."""
    enqueue(lib, 3)
    enqueue(lib, 2, kind="adopt")
    enqueue(lib, 1, kind="lyrics")
    details = with_details(lib)
    done: list[tuple[str, datetime]] = []
    cfg = settings(quiet_start_downloads=0, pause_min_s=100, pause_max_s=100)
    assert run(lib, clock, cfg, kinds=noting(done, clock)).stopped == "empty"
    assert [t - START for _, t in yt.downloads] == [timedelta(seconds=s) for s in (0, 100, 200)]
    copies = [t for kind, t in done if kind == "adopt"][:2]
    assert copies == [START, START]  # right after the first download, not after the last
    assert [t for kind, t in done if kind == "lyrics"] == [START + timedelta(seconds=200)]
    assert jobs(lib)[details]["state"] == "done"
    assert done[-1][1] == START + timedelta(seconds=200)


def test_a_retry_that_can_go_sooner_is_when_the_queue_starts_again(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """At the day's limit the queue is asked for again when the first of what waits can go."""
    cfg = settings(daily_cap=1)
    enqueue(lib, 2)
    enqueue(lib, 1, kind="adopt")

    def busy(ctx: Any) -> Outcome:
        raise MusicOrgError("The drive is away.")

    kinds = {**KINDS, "adopt": Kind(busy, network=False)}
    result = run(lib, clock, cfg, kinds=kinds)
    assert result.stopped == "daily_cap"
    assert result.resume_at == clock.t + timedelta(minutes=1)  # the copy's next try


def test_a_job_that_needs_a_download_at_the_limit_steps_aside(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """One song's lyrics that needed a download to listen to were chosen first again and
    again, and held up the hundreds behind them that needed none."""
    cfg = settings(daily_cap=1)
    enqueue(lib, 1)
    _, (first, second) = enqueue(lib, 2, kind="lyrics")

    def look_up(ctx: Any) -> Outcome:
        if ctx.job["id"] == first:
            ctx.spend_download()
        return Outcome.done()

    kinds = {**KINDS, "lyrics": Kind(look_up, network=False)}
    result = run(lib, clock, cfg, kinds=kinds)
    room = START + timedelta(hours=24)
    assert (result.stopped, result.resume_at) == ("daily_cap", room)
    assert jobs(lib)[second]["state"] == "done"
    waiting = jobs(lib)[first]
    assert (waiting["state"], waiting["attempts"]) == ("queued", 0)
    assert waiting["next_attempt_at"] == queue._iso(room)
    clock.t = room
    assert run(lib, clock, cfg, kinds=kinds).counts == {"done": 1}


def test_a_full_drive_stops_copying_in_too(
    lib: Library, clock: FakeClock, yt: FakeYouTube, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A folder bigger than the free space was copied until the drive was full, and then each
    song left was tried five times and failed. Now copying waits for room, as downloads do."""
    free = {"bytes": 900 * 1000**2}
    monkeypatch.setattr(queue, "_free_bytes", lambda root: free["bytes"])
    enqueue(lib, 2, kind="adopt")
    enqueue(lib, 1, kind="tidy")
    done: list[tuple[str, datetime]] = []
    kinds = noting(done, clock)
    result = run(lib, clock, kinds=kinds)
    assert result.stopped == "held" and result.resume_at == clock.t + queue.NO_ROOM_WAIT
    assert "0.9 GB free" in result.message
    assert [kind for kind, _ in done] == ["tidy"]
    # A pause by YouTube meanwhile: the room is still looked at every ten minutes.
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.YOUTUBE_PAUSED_UNTIL, queue._iso(clock.t + timedelta(hours=6)))
    paused = run(lib, clock, kinds=kinds)
    assert paused.stopped == "paused_by_youtube"
    assert paused.resume_at == clock.t + queue.NO_ROOM_WAIT
    free["bytes"] = 50 * 1000**3
    clock.t += queue.NO_ROOM_WAIT
    assert run(lib, clock, kinds=kinds).counts == {"done": 2}


def test_a_song_kept_without_its_lyrics_still_pauses_the_queue_for_a_refusal(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """A finished download whose lyrics were refused is kept; the refusal is still one."""

    def refused_after(ctx: queue.JobContext) -> Outcome:
        ctx.download(ctx.payload["video_id"])
        ctx.went_without(YouTubeRefusedError("The service asked us to slow down."))
        return Outcome.done("kept")

    enqueue(lib, 2)
    result = run(lib, clock, kinds={"replace": Kind(refused_after, network=True)})
    assert result.stopped == "paused_by_youtube" and result.counts == {"done": 1}
    assert result.resume_at == clock.t + timedelta(hours=1)

    def offline_after(ctx: queue.JobContext) -> Outcome:
        ctx.went_without(OfflineError())
        return Outcome.done("kept")

    clock.t = result.resume_at
    after = run(lib, clock, kinds={"replace": Kind(offline_after, network=True)})
    assert after.stopped == "empty" and after.counts == {"done": 1}  # nobody refused anything


def test_a_cut_of_the_internet_is_forgotten_once_the_job_meets_something_else(
    lib: Library, clock: FakeClock, yt: FakeYouTube, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A song that had met no internet once was held to it for good: every later cut counted
    as its own address not being reached, and five ended it."""
    monkeypatch.setattr(youtube, "_LIMITER", RateLimiter(0, 0, sleep=lambda s: None, now=clock.now))
    says: list[Exception | None] = [
        OfflineError(), MusicOrgError("Something else."), OfflineError(), None
    ]  # fmt: skip

    def one_after_another(ctx: queue.JobContext) -> Outcome:
        said = says.pop(0)
        youtube.limiter().reached += 1  # something else gets through between its tries
        if said is not None:
            raise said
        return Outcome.done()

    enqueue(lib, 1)
    run(lib, clock, kinds={"replace": Kind(one_after_another, network=True)})
    assert jobs(lib)[1]["state"] == "done"
    assert jobs(lib)[1]["attempts"] == 2  # the odd failure and the last: no cut counted


def test_a_download_with_no_batch_in_the_journal_says_so(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """It ended `cancelled`, which the app's list of downloads leaves out."""
    jobs_of = [{"batch_id": "b_20991231-000000-abcdef", "kind": kind, "payload": {}}
               for kind in ("download", "lyrics")]  # fmt: skip
    queue.add_jobs(lib, jobs_of)
    run(lib, clock, kinds={kind: Kind(download_job, network=False) for kind in
                           ("download", "lyrics")})  # fmt: skip
    assert [job["state"] for job in jobs(lib).values()] == ["failed", "cancelled"]
    (row,) = queue.downloads(lib.paths)
    assert "Try it again" in row["message"]
    assert len(queue.retry_downloads(lib, job_id=row["job_id"])) == 1


def test_try_all_again_asks_for_every_download_that_ended(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """2026-12-28: only those ended `failed` were asked for: one that went to review (another
    length, say) stayed on the app's list, which had counted it."""
    ends = {1: "failed", 2: "needs_review", 3: "done"}
    _, ids = enqueue(lib, 4, kind="download")
    with open_queue(lib.paths, write=True) as store:
        for job_id, state in zip(ids, ends.values(), strict=False):
            store.update_job(job_id, queue._iso(clock.now()), state=state)
    assert len(queue.retry_downloads(lib)) == 2
    states = [job["state"] for job in jobs(lib).values()]
    assert states == ["cancelled", "cancelled", "done", "queued", "queued", "queued"]


# ---- SoundCloud's songs in YouTube's pause (2026-12-27) ------------------------------------


def a_song(ctx: queue.JobContext) -> Outcome:
    """Download the song a job is for, wherever it's from."""
    video_id = queue._job_video_id(ctx.job)
    assert video_id is not None
    ctx.download(video_id)
    return Outcome.done()


SONGS = {**KINDS, "download": Kind(a_song, network=True)}


def sc(n: int) -> str:
    return f"sc:{900000000 + n}"


def ask_soundcloud(lib: Library, *numbers: int) -> list[int]:
    """Songs from SoundCloud asked for, as `pipeline.plan_download` writes them down."""
    b = fileops.open_batch(lib, "download")
    ops = [
        {"action": "download", "params": {"video_id": sc(n), "candidate": {"video_id": sc(n)}}}
        for n in numbers
    ]
    return queue.add_jobs(
        lib, [{"batch_id": b.batch_id, "kind": "download", "payload": {"ops": [op]}} for op in ops]
    )


def ask_youtube(lib: Library, count: int, first: int = 1) -> list[int]:
    return enqueue(lib, count, kind="download", first=first)[1]


def noted(lib: Library, *names: str) -> dict[str, str | None]:
    """What the queue has noted of YouTube: its pause, its refusals and the songs they met."""
    names = names or (
        queue.YOUTUBE_PAUSED_UNTIL, queue.YOUTUBE_PAUSE_REASON, queue.YOUTUBE_REFUSALS,
        queue.YOUTUBE_REFUSED_AT, queue.TRIED_IN_PAUSE_UNTIL, queue.TURNED_AWAY,
        queue.NETWORK_FAILURES, queue.SAME_FAILURES,
    )  # fmt: skip
    with open_queue(lib.paths, write=False) as store:
        return {name: store.meta(name) for name in names}


def pause_youtube(lib: Library, clock: FakeClock, **how: int) -> datetime:
    until = clock.t + timedelta(**how)
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.YOUTUBE_PAUSED_UNTIL, queue._iso(until))
    return until


def test_soundclouds_songs_go_on_in_youtubes_pause(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """Every download waited for hours when YouTube turned this computer away, SoundCloud's
    songs too, though SoundCloud was never asked. They go on now, at the usual pace, and
    YouTube's songs, its pause and what's counted for the next are as they were."""
    ask_youtube(lib, 3)
    yt.errors[vid(1)] = [BOT]
    until = run(lib, clock, kinds=SONGS).resume_at
    assert until is not None and until - clock.t == timedelta(hours=1)
    before = noted(lib)
    assert before[queue.TURNED_AWAY] is not None and before[queue.YOUTUBE_REFUSALS] == "1"
    assert queue.status(lib.paths, now=clock.t)["soundcloud_goes_on"] is False  # none asked for

    ask_soundcloud(lib, 1, 2, 3)
    said = queue.status(lib.paths, now=clock.t)
    assert (said["state"], said["soundcloud_goes_on"]) == ("paused_by_youtube", True)
    result = run(lib, clock, kinds=SONGS)
    assert (result.stopped, result.resume_at) == ("paused_by_youtube", until)
    assert result.counts == {"done": 3}
    assert yt.asked == [vid(1), sc(1), sc(2), sc(3)]
    assert [(b - a).total_seconds() for (_, a), (_, b) in pairwise(yt.downloads)] == [20, 20]
    assert noted(lib) == before
    said = queue.status(lib.paths, now=clock.t)
    assert (said["state"], said["soundcloud_goes_on"]) == ("paused_by_youtube", False)

    # Only YouTube's songs are left: nothing at all is asked for until the pause is over.
    clock.t = until - timedelta(seconds=1)
    result = run(lib, clock, kinds=SONGS)
    assert (result.resume_at, result.counts, len(yt.asked)) == (until, {}, 4)
    clock.t = until
    assert run(lib, clock, kinds=SONGS).counts == {"done": 3}


def test_soundclouds_songs_go_on_in_the_short_rest(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """Two of YouTube's refused in a row rest it for half an hour. A song from SoundCloud
    coming meanwhile isn't one of YouTube's coming: one more refused is still the third."""
    ask_youtube(lib, 3)
    ask_soundcloud(lib, 1, 2)
    yt.errors = {vid(n): [REFUSED] for n in (1, 2, 3)}
    result = run(lib, clock, kinds=SONGS)
    assert result.counts == {"retrying": 2, "done": 2}
    assert yt.asked == [vid(1), vid(2), sc(1), sc(2)]
    # The second was refused a minute after the first, and the next goes a minute after that.
    rested = START + queue.AFTER_REFUSAL
    assert [when for _, when in yt.downloads] == [
        rested + queue.AFTER_REFUSAL,
        rested + queue.AFTER_REFUSAL + timedelta(seconds=20),
    ]
    found = noted(lib)
    until = rested + queue.REST
    assert found[queue.YOUTUBE_PAUSED_UNTIL] == queue._iso(until)
    assert len(json.loads(found[queue.NETWORK_FAILURES] or "")) == 2
    assert result.resume_at == until
    clock.t = until
    result = run(lib, clock, kinds=SONGS)
    assert result.stopped == "paused_by_youtube" and yt.asked[-1] == vid(3)
    assert result.resume_at == clock.t + timedelta(hours=6)


def test_whatever_else_holds_downloads_holds_soundclouds_in_youtubes_pause(
    lib: Library, clock: FakeClock, yt: FakeYouTube, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The owner's pause, the queue's own hold and a full drive: each waited out for itself,
    not until YouTube's pause is over."""
    until = pause_youtube(lib, clock, hours=5)

    def waits(resume_at: datetime | None) -> None:
        asked = len(yt.asked)
        result = run(lib, clock, kinds=SONGS)
        assert (result.stopped, result.resume_at) == ("paused_by_youtube", resume_at)
        assert len(yt.asked) == asked
        assert queue.status(lib.paths, now=clock.t)["soundcloud_goes_on"] is False

    def goes_on(n: int) -> None:
        assert run(lib, clock, kinds=SONGS).counts == {"done": 1} and yt.asked[-1] == sc(n)
        assert clock.t < until

    ask_soundcloud(lib, 1)
    queue.pause(lib.paths)
    waits(until)
    queue.resume(lib.paths)
    goes_on(1)

    ask_soundcloud(lib, 2)
    held = clock.t + timedelta(minutes=40)
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.HELD_UNTIL, queue._iso(held))
    waits(held)
    clock.t = held
    goes_on(2)

    ask_soundcloud(lib, 3)
    with monkeypatch.context() as full:
        full.setattr(queue, "_free_bytes", lambda root: 300 * 1000**2)
        waits(clock.t + queue.NO_ROOM_WAIT)
    goes_on(3)


def test_the_days_limit_holds_soundclouds_songs_in_youtubes_pause(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    cfg = settings(daily_cap=2)
    ask_soundcloud(lib, 1, 2, 3)
    enqueue(lib, 1, kind="adopt")
    done: list[tuple[str, datetime]] = []
    kinds = {**noting(done, clock), **SONGS}
    pause_youtube(lib, clock, hours=6)
    result = run(lib, clock, cfg, kinds=kinds)
    assert result.stopped == "paused_by_youtube" and yt.asked == [sc(1), sc(2)]
    assert [kind for kind, _ in done] == ["adopt"]
    assert queue.status(lib.paths, now=clock.t, config=cfg)["soundcloud_goes_on"] is False
    # There's room again before a later pause is over: that's when the third goes.
    clock.t = START + timedelta(hours=23)
    until = pause_youtube(lib, clock, hours=6)
    result = run(lib, clock, cfg, kinds=kinds)
    assert result.resume_at == START + timedelta(hours=24) < until and len(yt.asked) == 2
    clock.t = result.resume_at
    assert run(lib, clock, cfg, kinds=kinds).counts == {"done": 1} and yt.asked[-1] == sc(3)


def test_the_gap_between_downloads_is_soundclouds_too_in_youtubes_pause(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """Asked for just after another download, it waits out the gap, as after a restart; and a
    song is copied in meanwhile, not another download."""
    ask_youtube(lib, 2)
    assert run(lib, clock, kinds=SONGS).counts == {"done": 2}  # the second at 20 s
    pause_youtube(lib, clock, hours=1)
    clock.t += timedelta(seconds=5)
    ask_soundcloud(lib, 1, 2)
    enqueue(lib, 1, kind="adopt")
    done: list[tuple[str, datetime]] = []
    run(lib, clock, kinds={**noting(done, clock), **SONGS})
    assert done == [("adopt", START + timedelta(seconds=25))]
    assert yt.downloads[2:] == [
        (sc(1), START + timedelta(seconds=40)),
        (sc(2), START + timedelta(seconds=60)),
    ]


def test_a_song_youtube_turned_away_keeps_its_place_whatever_comes_from_soundcloud(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """Each wait is as long as it would have been, another song is asked for at the end of it,
    and a refusal isn't the song's own trouble until another of YouTube's has come."""
    ids = ask_youtube(lib, 2)
    yt.errors = {vid(1): [BOT] * 9, vid(2): [BOT] * 9}
    waits = []
    for n in range(1, 5):
        result = run(lib, clock, kinds=SONGS)
        assert result.resume_at is not None
        waits.append((result.resume_at - clock.t).total_seconds() / 3600)
        ask_soundcloud(lib, n)
        assert run(lib, clock, kinds=SONGS).counts == {"done": 1}
        clock.t = result.resume_at
    assert waits == [1, 3, 6, 6]
    assert yt.asked == [vid(1), sc(1), vid(2), sc(2), vid(1), sc(3), vid(2), sc(4)]
    assert [jobs(lib)[n]["attempts"] for n in ids] == [0, 0]


def test_a_song_from_soundcloud_is_tried_again_at_its_own_time_in_youtubes_pause(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    until = pause_youtube(lib, clock, hours=6)
    before = noted(lib)
    (song,) = ask_soundcloud(lib, 1)
    ask_youtube(lib, 1)
    yt.errors[sc(1)] = ["ERROR: [soundcloud] 1: Something of its own", REFUSED]
    for wait in (queue.BACKOFF[0], queue.REFUSED_RETRY):  # a failure's, and a refusal's
        result = run(lib, clock, kinds=SONGS)
        assert result.stopped == "paused_by_youtube"
        assert result.resume_at == clock.t + wait < until
        clock.t = result.resume_at
    assert run(lib, clock, kinds=SONGS).resume_at == until
    assert jobs(lib)[song]["state"] == "done" and yt.asked == [sc(1)] * 3
    assert noted(lib) == before


def test_soundcloud_refusing_leaves_youtube_and_its_pause_alone(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """Three songs refused by SoundCloud were three of YouTube's: they'd have made its pause
    half an hour long, then six. They wait an hour as songs failing alike do, and that's over
    when YouTube's pause is."""
    ask_youtube(lib, 1)
    ask_soundcloud(lib, 1, 2, 3, 4)
    yt.errors = {sc(n): [REFUSED] * 9 for n in (1, 2, 3, 4)}
    until = pause_youtube(lib, clock, minutes=90)
    before = noted(lib)
    result = run(lib, clock, kinds=SONGS)
    assert yt.asked == [sc(1), sc(2), sc(3)] and noted(lib) == before
    assert result.resume_at == clock.t + queue.SAME_FAILURE_HOLD < until
    clock.t = result.resume_at  # one tries again, and the hold isn't past the pause's end
    result = run(lib, clock, kinds=SONGS)
    assert len(yt.asked) == 4 and noted(lib) == before
    assert noted(lib, queue.HELD_UNTIL) == {queue.HELD_UNTIL: queue._iso(until)}
    clock.t = until
    run(lib, clock, kinds=SONGS)
    assert yt.asked[4] == vid(1)


def test_songs_soundcloud_refuses_dont_rest_youtubes(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """With no pause on: two refused in a row rested everything for half an hour, as YouTube's
    do. Each is tried again after a quarter of an hour, and YouTube's songs go on."""
    ask_soundcloud(lib, 1, 2)
    ask_youtube(lib, 2)
    yt.errors = {sc(n): [REFUSED] for n in (1, 2)}
    result = run(lib, clock, kinds=SONGS)
    assert result.stopped == "empty"
    assert yt.asked == [sc(1), sc(2), vid(1), vid(2), sc(1), sc(2)]
    minute = queue.AFTER_REFUSAL
    assert [when for _, when in yt.downloads] == [
        START + 2 * minute,
        START + 2 * minute + timedelta(seconds=20),
        START + queue.REFUSED_RETRY,
        START + queue.REFUSED_RETRY + minute,
    ]
    assert set(noted(lib).values()) == {None}


def test_songs_failing_alike_are_counted_apart_for_each_service(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    """Two of YouTube's failing alike before its pause, and one after it, are three in a row,
    whatever came from SoundCloud between."""
    ask_youtube(lib, 3)
    yt.errors = {vid(n): [BROKEN.format(vid(n))] * 9 for n in (1, 2)}
    yt.errors[vid(3)] = [BOT, *[BROKEN.format(vid(3))] * 9]
    until = run(lib, clock, kinds=SONGS).resume_at
    assert until is not None and yt.asked == [vid(1), vid(2), vid(3)]
    before = noted(lib)
    ask_soundcloud(lib, 1, 2)
    yt.errors[sc(2)] = ["ERROR: [soundcloud] 2: Something of its own"]
    assert run(lib, clock, kinds=SONGS).counts == {"done": 1, "retrying": 1}
    assert noted(lib) == before
    queue.dismiss_waiting(lib)
    ask_youtube(lib, 1, first=4)
    yt.errors[vid(4)] = [BROKEN.format(vid(4))]
    clock.t = until
    result = run(lib, clock, kinds=SONGS)
    assert result.stopped == "held" and yt.asked[-1] == vid(4)


def test_look_ups_that_have_to_wait_arent_a_refusal_of_a_song_from_soundcloud(
    lib: Library, clock: FakeClock, yt: FakeYouTube, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The gate has a pause of its own, for look-ups (`youtube.RateLimiter`), and everything
    waits for it. A song from SoundCloud met it as YouTube turning this computer away: the
    pause began again, longer."""
    limiter = RateLimiter(0, 0, sleep=lambda s: None, now=clock.now)
    monkeypatch.setattr(youtube, "_LIMITER", limiter)
    until = pause_youtube(lib, clock, hours=1)
    before = noted(lib)
    limiter.paused_until = clock.t + timedelta(minutes=20)
    (song,) = ask_soundcloud(lib, 1)
    result = run(lib, clock, kinds=SONGS)
    assert result.resume_at == limiter.paused_until and noted(lib) == before
    assert yt.asked == [] and jobs(lib)[song]["attempts"] == 0
    assert queue.status(lib.paths, now=clock.t)["daily_count"] == 0  # nothing was asked for

    def without_its_picture(ctx: queue.JobContext) -> Outcome:
        a_song(ctx)
        ctx.went_without(youtube.paused_error(clock.t + timedelta(minutes=30)))
        return Outcome.done()

    clock.t = limiter.paused_until
    kinds = {"download": Kind(without_its_picture, network=True)}
    result = run(lib, clock, kinds=kinds)
    assert (result.counts, result.resume_at) == ({"done": 1}, until) and noted(lib) == before


def test_which_jobs_are_soundclouds_songs(lib: Library) -> None:
    """The store finds them by what each job is made of; the same three places as
    `_job_video_id` looks in, and only a song asked for."""
    b = fileops.open_batch(lib, "download")

    def add(kind: str, payload: dict[str, Any]) -> int:
        return queue.add_jobs(
            lib, [{"batch_id": b.batch_id, "kind": kind, "payload": payload}]
        )[0]  # fmt: skip

    def op(**params: Any) -> dict[str, Any]:
        return {"ops": [{"action": "download", "params": params}]}

    add("download", op(video_id=vid(1), candidate={"video_id": sc(1)}))
    add("download", {"video_id": vid(2)})
    add("download", {"ops": []})
    add("swap", op(video_id=sc(2)))
    add("lyrics", op(video_id=sc(3)))
    theirs = [
        add("download", op(video_id=sc(4), candidate={"video_id": vid(4)})),
        add("download", op(candidate={"video_id": sc(5)})),
        add("download", {"video_id": sc(6)}),
    ]
    now = queue._iso(START)
    with open_queue(lib.paths, write=True) as store:
        assert store.soundcloud_songs() == 3
        found = []
        while (job := store.next_ready(now, here=True, soundcloud=True)) is not None:
            assert queue._from_soundcloud(job)
            found.append(job["id"])
            later = queue._iso(START + timedelta(minutes=job["id"]))
            store.update_job(job["id"], now, state="queued", next_attempt_at=later)
        assert found == theirs
        first = queue._iso(START + timedelta(minutes=theirs[0]))
        assert store.next_retry_at(here=True, soundcloud=True) == first
        assert store.next_ready(now, here=True) is None and store.next_retry_at(here=True) is None
        store.update_job(theirs[0], now, state="running")
        store.update_job(theirs[1], now, state="done")
        assert store.soundcloud_songs() == 2  # one downloading, one waiting


# ---- the crash-loop guard and keeping awake (ideas from the Photonizer project) ---------


def test_a_job_that_keeps_stopping_the_engine_is_set_aside(
    lib: Library, clock: FakeClock, yt: FakeYouTube
) -> None:
    batch_id, (first, second) = enqueue(lib, 2)
    now = queue._iso(clock.t)
    with open_queue(lib.paths, write=True) as store:
        # The engine died during job 1 on every one of its tries, and once during job 2.
        store.update_job(first, now, state="running", attempts=queue.MAX_ATTEMPTS)
        store.update_job(second, now, state="running", attempts=1)

    run(lib, clock)

    found = jobs(lib)
    assert found[first]["state"] == "failed"
    assert "stopped in the middle of this job 5 times" in found[first]["last_error"]
    assert found[second]["state"] == "done"
    assert [v for v, _ in yt.downloads] == [vid(2)]


def test_the_queue_keeps_the_computer_awake(
    lib: Library, clock: FakeClock, yt: FakeYouTube, monkeypatch: pytest.MonkeyPatch
) -> None:
    events: list[str] = []

    @contextlib.contextmanager
    def awake() -> Iterator[None]:
        events.append("awake")
        yield
        events.append("may sleep")

    monkeypatch.setattr(tools, "keep_awake", awake)
    enqueue(lib, 1)
    run(lib, clock)
    assert events == ["awake", "may sleep"]


def test_the_downloads_under_way_are_found_by_their_state(lib: Library) -> None:
    """2026-12-23: `queue.downloads` read every job (8,559 for the owner) to keep the few
    still under way; SQLite finds those by the jobs' index now, oldest last as before."""
    with fileops.batch(lib, "download") as b:
        pass
    jobs = [{"batch_id": b.batch_id, "kind": kind, "payload": {"video_id": f"v{n}"}}
            for n, kind in enumerate(["download"] * 5 + ["lyrics"])]  # fmt: skip
    ids = queue.add_jobs(lib, jobs)
    now = datetime.now(UTC).isoformat()
    with open_queue(lib.paths, write=True) as store:
        states = ["done", "failed", "cancelled", "needs_review", "running"]
        for job_id, state in zip(ids[:5], states, strict=True):
            store.update_job(job_id, now, state=state)
        unfinished = store.jobs(kind="download", states=queue.UNFINISHED)
        assert [job["id"] for job in unfinished] == [ids[1], ids[3], ids[4]]
        assert unfinished == [
            job for job in store.jobs(kind="download") if job["state"] in queue.UNFINISHED
        ]
    assert [row["state"] for row in queue.downloads(lib.paths)] == [
        "running", "needs_review", "failed"
    ]  # fmt: skip
