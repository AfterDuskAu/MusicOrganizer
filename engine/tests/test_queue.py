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
import subprocess
import sys
import textwrap
import threading
import time
from collections.abc import Iterator
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

import pytest
import yt_dlp

from musicorg import config, fileops, library, queue, tools, youtube
from musicorg.config import Config
from musicorg.errors import (
    ConfigError,
    DailyLimitError,
    MusicOrgError,
    OfflineError,
    YouTubeRefusedError,
)
from musicorg.index import open_queue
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

    def make(self, opts: dict[str, Any]) -> Any:
        fake = self

        class Ydl:
            def __enter__(self) -> Ydl:
                return self

            def __exit__(self, *exc: object) -> None:
                return None

            def extract_info(self, url: str, download: bool = True) -> dict[str, Any]:
                video_id = url.rsplit("v=", 1)[1]
                fake.formats.append(opts["format"])
                pending = fake.errors.get(video_id)
                if pending:
                    raise yt_dlp.utils.DownloadError(pending.pop(0))
                fake.downloads.append((video_id, fake.clock.t))
                path = Path(opts["paths"]["home"]) / f"{video_id}.m4a"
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
    assert resume_at is not None and resume_at - clock.t == timedelta(hours=6)
    assert "YouTube is slowing us down" in result.message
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
    assert [v for v, _ in yt.downloads] == [vid(1), vid(2), vid(3)]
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
    monkeypatch.setattr(youtube, "_recent", {vid(1): (time.monotonic(), {"formats": []})})
    youtube._refused_now()
    enqueue(lib, 2)
    yt.errors[vid(2)] = [said]
    result = run(lib, clock, kinds=kinds)
    assert result.counts == {"done": 1} and result.stopped == "paused_by_youtube"
    assert yt.errors[vid(2)] == []  # asked, whatever the click was told
    status = queue.status(lib.paths, now=clock.t)
    assert status["reason"] == youtube.DOWNLOADS_REFUSED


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
    assert result.resume_at == START + timedelta(hours=6)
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
    assert result.resume_at == clock.t + timedelta(hours=6)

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
