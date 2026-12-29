"""The 256 swap (the owner, 2026-12-07): songs at 256 kbps with a YouTube Music Premium
sign-in read from a browser, the 128/256 setting, and Swap Songs to 256 kbps, a plan that
downloads each song again as format 141 and puts it in its song's place (keeping real
high-quality MP3s), journaled and undoable. yt-dlp is a stand-in throughout."""

from __future__ import annotations

import io
import shutil
import subprocess
from collections.abc import Iterator
from dataclasses import dataclass, field, replace
from datetime import UTC, datetime, timedelta
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest
import yt_dlp
from conftest import require_tool
from index_support import add_candidates, add_item, add_source, candidate

from musicorg import config, fileops, lyrics, pipeline, queue, rpc, state, tags, tools, youtube
from musicorg.config import Config
from musicorg.errors import FileOperationError, FormatUnavailableError, SignInError, UserError
from musicorg.index import Index, open_index, open_queue
from musicorg.library import Library
from musicorg.youtube import RateLimiter

VIDEO = "melodyAAAAA"
SECONDS = 3  # the samples


# ---- the download, with a stand-in for yt-dlp ------------------------------------------


@dataclass
class FakeExtractor:
    """yt-dlp's YouTube extractor, as far as the sign-in goes."""

    signed_in: bool = True
    premium: bool = True
    unreadable: str | None = None

    @property
    def is_authenticated(self) -> bool:
        if self.unreadable:
            raise PermissionError(self.unreadable)
        return self.signed_in

    def _is_premium_subscriber(self, initial_data: Any) -> bool:
        return self.premium


@dataclass
class FakePremiumYDL:
    """Writes `<id>.m4a` in the staging folder as format 141 when it's offered."""

    opts: dict[str, Any]
    extractor: FakeExtractor
    offered: tuple[str, ...]
    calls: list[tuple[str, dict[str, Any]]]

    def __enter__(self) -> FakePremiumYDL:
        return self

    def __exit__(self, *exc: object) -> None:
        return None

    def get_info_extractor(self, key: str) -> FakeExtractor:
        assert key == "Youtube"
        return self.extractor

    def extract_info(self, url: str, download: bool = True, process: bool = True) -> Any:
        self.calls.append((url, self.opts))
        self.extractor._is_premium_subscriber({})  # yt-dlp asks while it reads the page
        offered = [f for f in self.offered if f != "141" or self.extractor.premium]
        if not download:
            return {"id": url[-11:], "formats": [{"format_id": f} for f in offered]}
        wanted = [f for f in str(self.opts["format"]).split("/") if f in offered]
        if not wanted:
            raise yt_dlp.utils.DownloadError(
                "ERROR: [youtube] x: Requested format is not available"
            )
        final = Path(self.opts["paths"]["home"]) / f"{url[-11:]}.m4a"
        final.write_bytes(b"\0" * 4000)
        return {"id": url[-11:], "format_id": wanted[0],
                "requested_downloads": [{"filepath": str(final)}]}  # fmt: skip


@dataclass
class Stand:
    """The stand-in for yt-dlp: `use(...)` says what its sign-in is and what it offers;
    `asked` is every (address, options) it was given."""

    monkeypatch: pytest.MonkeyPatch
    asked: list[tuple[str, dict[str, Any]]] = field(default_factory=list)

    def use(self, offered: tuple[str, ...] = ("140", "141"), **sign_in: Any) -> None:
        extractor = FakeExtractor(**sign_in)

        def make(opts: dict[str, Any]) -> FakePremiumYDL:
            return FakePremiumYDL(opts, extractor, offered, self.asked)

        self.monkeypatch.setattr(youtube, "_make_ydl", make)


@pytest.fixture
def ydl(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> Stand:
    monkeypatch.setattr(tools, "require", lambda name, config=None: tmp_path / name)
    monkeypatch.setattr(youtube, "_LIMITER", RateLimiter(0, 0, sleep=lambda s: None))
    stand = Stand(monkeypatch)
    stand.use()
    return stand


@pytest.fixture
def dest(lib: Library) -> Path:
    return fileops.stage_dir(fileops.open_batch(lib, "swap"), "job-1")


def test_a_premium_download_asks_youtube_music_with_the_browsers_sign_in(
    ydl: Stand, dest: Path
) -> None:
    seen = ydl.asked
    path, info = youtube.download_audio("abcdefghijk", dest, premium=youtube.Premium("safari"))
    assert info["format_id"] == "141" and path.parent == dest.resolve()
    url, opts = seen[0]
    assert url == "https://music.youtube.com/watch?v=abcdefghijk"
    assert opts["format"] == "141/140" and opts["cookiesfrombrowser"] == ("safari",)
    assert "cookiefile" not in opts  # nothing of the sign-in is ever written back

    youtube.download_audio("abcdefghijk", dest, premium=youtube.Premium("firefox", only=True))
    assert seen[1][1]["format"] == "141"
    youtube.download_audio("abcdefghijk", dest)  # 128, as ever: no sign-in, no music address
    assert seen[2][0] == "https://www.youtube.com/watch?v=abcdefghijk"
    assert seen[2][1]["format"] == "140" and "cookiesfrombrowser" not in seen[2][1]


def test_without_premium_a_new_song_still_comes_at_128(ydl: Stand, dest: Path) -> None:
    ydl.use(premium=False)
    _, info = youtube.download_audio("abcdefghijk", dest, premium=youtube.Premium("safari"))
    assert info["format_id"] == "140"


def test_a_missing_256_is_the_songs_problem_and_a_lost_sign_in_the_accounts(
    ydl: Stand, dest: Path, caplog: pytest.LogCaptureFixture
) -> None:
    swap = youtube.Premium("chrome", only=True)
    ydl.use(offered=("140",))  # Premium, but this song isn't offered at 256
    with pytest.raises(FormatUnavailableError) as missing:
        youtube.download_audio("abcdefghijk", dest, premium=swap)
    assert missing.value.reason == "format_256_unavailable"
    # yt-dlp's own reading of Premium looks for YouTube Premium's logo, which YouTube
    # Music Premium alone hasn't: it's said, never taken for the account's problem.
    ydl.use(premium=False)
    with pytest.raises(FormatUnavailableError, match="didn't show Premium") as missing:
        youtube.download_audio("abcdefghijk", dest, premium=swap)
    assert missing.value.reason == "format_256_unavailable"
    ydl.use(signed_in=False)  # a Chromium browser: macOS's Keychain question may be why
    with pytest.raises(SignInError, match="Google Chrome isn't signed in to YouTube.*Always"):
        youtube.download_audio("abcdefghijk", dest, premium=swap)
    ydl.use(unreadable="Operation not permitted")
    with pytest.raises(SignInError, match="Full Disk Access"):
        youtube.download_audio("abcdefghijk", dest, premium=youtube.Premium("safari", True))
    ydl.use(unreadable=f"can't open {Path.home()}/Library/Cookies/Cookies.binarycookies")
    with pytest.raises(SignInError) as hidden:
        youtube.download_audio("abcdefghijk", dest, premium=youtube.Premium("safari", True))
    # yt-dlp's words name the browser's own folders: never shown (2026-12-24).
    assert str(Path.home()) not in hidden.value.message and "Library" not in hidden.value.message
    gone = f'could not find brave cookies database in "{Path.home()}/Library/BraveSoftware"'
    ydl.use(unreadable=gone)
    with (
        caplog.at_level("WARNING"),
        pytest.raises(SignInError, match="no sign-in of Brave's saved") as missing,
    ):
        youtube.download_audio("abcdefghijk", dest, premium=youtube.Premium("brave", True))
    assert "BraveSoftware" not in missing.value.message
    said = [r.getMessage() for r in caplog.records if "sign-in from Brave" in r.getMessage()]
    assert said and all("could not find" in line for line in said)  # the reason, in the log
    assert not any("BraveSoftware" in line or "Library" in line for line in said)  # no path


def test_a_new_song_comes_at_128_when_the_sign_in_cant_be_read(
    ydl: Stand, dest: Path, caplog: pytest.LogCaptureFixture
) -> None:
    ydl.use(signed_in=False)
    with caplog.at_level("WARNING"):
        _, info = youtube.download_audio("abcdefghijk", dest, premium=youtube.Premium("brave"))
    assert info["format_id"] == "140"
    url, opts = ydl.asked[-1]
    assert url == "https://www.youtube.com/watch?v=abcdefghijk"
    assert "cookiesfrombrowser" not in opts and "at 128 kbps" in caplog.text


def test_youtube_holding_an_account_back_pauses_downloads() -> None:
    said = (
        "ERROR: [youtube] x: This content isn't available, try again later. Your account "
        "has been rate-limited by YouTube for up to an hour."
    )
    assert isinstance(youtube.download_problem("abcdefghijk", Exception(said)),
                      youtube.YouTubeRefusedError)  # fmt: skip


def test_the_sign_in_check_looks_at_one_song_and_downloads_nothing(
    ydl: Stand, lib: Library
) -> None:
    assert youtube.premium_check("safari", "abcdefghijk") == {
        "premium": True, "offers_256": True, "offers_128": True}  # fmt: skip
    ydl.use(premium=False)
    assert youtube.premium_check("safari", "abcdefghijk") == {
        "premium": False, "offers_256": False, "offers_128": True}  # fmt: skip
    with pytest.raises(SignInError, match="isn't a browser"):
        youtube.premium_check("netscape", "abcdefghijk")
    assert not list(lib.paths.staging.rglob("*.m4a"))


# ---- the setting and the sign-in, kept --------------------------------------------------


def test_the_song_quality_is_128_until_256_is_chosen() -> None:
    assert config.song_quality() == "128"
    config.save_song_quality("256")
    assert config.song_quality() == "256"
    with pytest.raises(UserError):
        config.save_song_quality("320")


def test_new_songs_come_at_256_only_with_the_setting_and_a_sign_in() -> None:
    assert pipeline._song_premium() is None
    config.save_song_quality("256")
    assert pipeline._song_premium() is None  # no sign-in: 128, as ever
    config.save_account("youtube", {"browser": "safari", "premium": True})
    assert pipeline._song_premium() == youtube.Premium("safari")
    config.save_account("youtube", {"browser": "safari", "premium": False})
    assert pipeline._song_premium() is None  # Premium wasn't found at the last check
    config.save_account("youtube", {"browser": "safari", "premium": True})
    config.save_song_quality("128")
    assert pipeline._song_premium() is None


def test_a_download_at_256_is_accepted_as_format_141(samples: dict[str, Path]) -> None:
    cand = candidate(VIDEO, "Melody", ("Band",), SECONDS, album="Tunes")
    info = {"format_id": "141"}
    assert pipeline._check_download(samples["m4a"], info, cand, premium=True) is None
    refused = pipeline._check_download(samples["m4a"], info, cand)
    assert refused is not None and refused[0] == "format_140_unavailable"


# ---- the swap ---------------------------------------------------------------------------


@pytest.fixture
def rips(tmp_path: Path) -> Path:
    folder = tmp_path / "rips"
    folder.mkdir()
    return folder


@pytest.fixture
def index(lib: Library, rips: Path) -> Iterator[Index]:
    with open_index(lib.paths, write=True) as opened:
        add_source(opened, rips)
        yield opened


@dataclass
class Downloads:
    """youtube.download_audio's stand-in for the queue: a copy of `file` as format 141."""

    file: Path
    format_id: str = "141"
    calls: list[tuple[str, youtube.Premium | None]] = field(default_factory=list)

    def __call__(
        self, video_id: str, dest: Path, *, progress: Any = None, premium: Any = None
    ) -> tuple[Path, dict[str, Any]]:
        self.calls.append((video_id, premium))
        target = Path(dest) / f"{video_id}.m4a"
        shutil.copyfile(self.file, target)
        return target, {"id": video_id, "format_id": self.format_id}


@pytest.fixture
def swapped_in(
    monkeypatch: pytest.MonkeyPatch, samples: dict[str, Path], ffmpeg_path: Path
) -> Downloads:
    """Downloads of the sample as format 141; the fingerprint gate says `match`."""
    fake = Downloads(samples["m4a"])
    monkeypatch.setattr(youtube, "download_audio", fake)
    monkeypatch.setattr(pipeline, "SWAP_MIN_KBPS", 0)  # the sample is a small file
    matched = pipeline.GateResult("match", 0.01, "The same recording.")
    monkeypatch.setattr(pipeline, "_gate", lambda *a, **k: matched)
    return fake


@pytest.fixture
def signed_in() -> None:
    config.save_account("youtube", {"browser": "safari", "premium": True})


@pytest.fixture
def copy_of_a_rip(
    lib: Library,
    index: Index,
    rips: Path,
    samples: dict[str, Path],
    monkeypatch: pytest.MonkeyPatch,
) -> Path:
    """The owner's MP3 rip, matched and copied into the library with its official details
    (as `plan adopt --matched` does), with lyrics and a cover of its own."""
    return adopted(lib, index, rips, samples, monkeypatch, ".mp3")


@pytest.fixture
def copy_of_an_m4a_rip(
    lib: Library,
    index: Index,
    rips: Path,
    samples: dict[str, Path],
    monkeypatch: pytest.MonkeyPatch,
) -> Path:
    """The same, of an M4A rip: swapped, its new file has the song's own name."""
    return adopted(lib, index, rips, samples, monkeypatch, ".m4a")


def adopted(
    lib: Library,
    index: Index,
    rips: Path,
    samples: dict[str, Path],
    monkeypatch: pytest.MonkeyPatch,
    ext: str,
) -> Path:
    monkeypatch.setattr(pipeline, "EXTRAS", [])
    album = {
        "title": "Tunes", "artists": [{"name": "Band", "id": "UC1"}], "year": "2020",
        "trackCount": 9, "isExplicit": False, "thumbnails": [],
        "tracks": [{"videoId": VIDEO, "title": "Melody", "trackNumber": 3,
                    "duration_seconds": SECONDS}],
    }  # fmt: skip
    monkeypatch.setattr(youtube, "_fetch", lambda kind, key, live: album)
    shutil.copyfile(samples[ext[1:]], rips / f"Band - Melody{ext}")
    iid = add_item(index, "Band - Melody", state="matched_auto", seconds=SECONDS, ext=ext)
    add_candidates(index, iid, [candidate(VIDEO, "Melody", ("Band",), SECONDS, album="Tunes")])
    plan = pipeline.plan_adopt(lib, index, matched=True)
    pipeline.apply(lib, index, plan.plan_id)
    run_queue(lib)
    song = lib.paths.music / "Band" / "Tunes (2020)" / f"03 Melody{ext}"
    b = fileops.open_batch(lib, "lyrics")  # found by a lyrics plan, not typed by the owner
    fileops.write_tags(b, song, tags.TrackTags(lyrics="la la la", genre="Rock"))
    fileops.write_sidecar(b, song, ".lrc", b"[00:01.00]la la la\n")
    fileops.close_batch(lib, b.batch_id)
    return song


def settings() -> Config:
    cfg = Config(None, Path("unused-config.json"))
    cfg.data["throttle"] = {"pause_min_s": 0, "pause_max_s": 0, "quiet_start_min_s": 0,
                            "quiet_start_max_s": 0}  # fmt: skip
    return cfg


def run_queue(lib: Library) -> queue.RunResult:
    now = [datetime.now(UTC)]

    def sleep(seconds: float) -> None:
        now[0] += timedelta(seconds=seconds)

    clock = queue.Clock(now=lambda: now[0], sleep=sleep, uniform=lambda a, b: a)
    return queue.run(lib, clock=clock, config=settings())


def jobs(lib: Library) -> list[dict[str, Any]]:
    with open_queue(lib.paths, write=False) as store:
        return store.jobs()


def swap(lib: Library, index: Index) -> tuple[fileops.Plan, str]:
    plan = pipeline.plan_swap(lib, index)
    applied = pipeline.apply(lib, index, plan.plan_id)
    run_queue(lib)
    return plan, applied.batch_id


def test_the_swap_puts_the_256_track_in_the_songs_place_and_undo_puts_it_back(
    lib: Library, index: Index, rips: Path, copy_of_a_rip: Path, swapped_in: Downloads,
    signed_in: None,
) -> None:  # fmt: skip
    before = tags.read_tags(copy_of_a_rip)
    plan, batch_id = swap(lib, index)
    assert (plan.summary["operations"], plan.summary["to_check"]) == (1, 1)
    swaps = [j for j in jobs(lib) if j["kind"] == "swap"]
    assert [j["state"] for j in swaps] == ["done"], swaps[0]["last_error"]
    assert swapped_in.calls == [(VIDEO, youtube.Premium("safari", only=True))]

    new = copy_of_a_rip.with_suffix(".m4a")
    assert not copy_of_a_rip.exists() and new.is_file()
    after = tags.read_tags(new)
    # The song's own: its id (so its hearts, plays and playlists), names, lyrics, cover.
    assert after.musicorg_id == before.musicorg_id
    assert (after.title, after.artist, after.album, after.track, after.year) == (
        before.title, before.artist, before.album, before.track, before.year)  # fmt: skip
    assert (after.lyrics, after.genre) == ("la la la", "Rock")
    assert after.acquired == before.acquired  # a swap doesn't add a song: Recently Added
    assert new.with_suffix(".lrc").read_bytes() == b"[00:01.00]la la la\n"
    # Where it now comes from.
    assert (after.source, after.source_id, after.source_format) == ("youtube_music", VIDEO, "141")
    assert after.match == "auto_exact" and after.origin_path == before.origin_path
    # The old file is kept in _Replaced/, and the rip is linked to the new one.
    assert (lib.paths.replaced / copy_of_a_rip.relative_to(lib.paths.music)).is_file()
    links = state.superseded(lib.load_state().data)
    assert links[state.normalise_path(rips / "Band - Melody.mp3")] == before.musicorg_id
    assert {t["rel_path"] for t in index.library_tracks()} == {
        new.relative_to(lib.root).as_posix()}  # fmt: skip

    # Done already: a second swap has nothing to do.
    again = pipeline.plan_swap(lib, index)
    assert (again.summary["operations"], again.summary["already"]) == (0, 1)

    pipeline.undo(lib, batch_id)
    assert copy_of_a_rip.is_file() and not new.exists()
    assert tags.read_tags(copy_of_a_rip).musicorg_id == before.musicorg_id
    assert state.normalise_path(rips / "Band - Melody.mp3") not in state.superseded(
        lib.load_state().data
    )
    item = index.items()[0]
    assert item["state"] == "adopted"


def test_a_swap_undone_says_so(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None
) -> None:
    said: list[bool] = []

    def tally() -> dict[str, Any]:
        server = rpc.Server(io.BytesIO(), rpc.Writer(io.BytesIO()))
        server.lib = lib
        try:
            return server.queue_tally({"kind": "swap"})
        finally:
            server.lib = None

    said.append(tally()["undone"])  # there has been none
    _, batch_id = swap(lib, index)
    said.append(tally()["undone"])
    pipeline.undo(lib, batch_id)
    said.append(tally()["undone"])
    # Another swap, after it: that one hasn't been undone.
    _, second = swap(lib, index)
    said.append(tally()["undone"])
    assert said == [False, False, True, False]
    pipeline.undo(lib, second)
    assert (tally()["undone"], tally()["earlier"]) == (True, None)  # nor can the first be again


def test_the_swap_before_the_one_undone_can_be_undone_too(lib: Library, signed_in: None) -> None:
    """2026-12-29: a swap stopped and started again is two, and only the second could be."""

    def tally() -> dict[str, Any]:
        server = rpc.Server(io.BytesIO(), rpc.Writer(io.BytesIO()))
        server.lib = lib
        try:
            return server.queue_tally({"kind": "swap"})
        finally:
            server.lib = None

    with open_queue(lib.paths, write=True) as store:
        for batch, states in (("one", ("done", "cancelled")), ("empty", ("cancelled",)),
                              ("two", ("done", "done"))):  # fmt: skip
            swapped(store, batch, states)
    assert (tally()["batch_id"], tally()["undone"], tally()["earlier"]) == ("two", False, None)
    with open_queue(lib.paths, write=True) as store:
        queue.note_swap_undone(store, "two")
    said = tally()
    assert (said["batch_id"], said["undone"], said["earlier"]) == ("one", False, "undone")
    assert (said["total"], said["states"]) == (2, {"done": 1, "cancelled": 1})
    with open_queue(lib.paths, write=True) as store:
        queue.note_swap_undone(store, "one")
        assert queue.undone_swaps(store) == ["two", "one"]
    assert (tally()["batch_id"], tally()["undone"], tally()["earlier"]) == ("two", True, None)

    # The newest stopped before it had swapped one, or none was offered: the one before it is told.
    with open_queue(lib.paths, write=True) as store:
        swapped(store, "three", ("done",))
        swapped(store, "four", ("queued", "cancelled"))
    assert (tally()["batch_id"], tally()["earlier"]) == ("four", None)  # it's still going
    with open_queue(lib.paths, write=True) as store:
        swapped(store, "five", ("cancelled", "needs_review"))
    assert (tally()["batch_id"], tally()["earlier"]) == ("three", "nothing")
    with open_queue(lib.paths, write=True) as store:
        queue.note_swap_undone(store, "three")
    assert (tally()["batch_id"], tally()["undone"], tally()["earlier"]) == ("five", False, None)


def swapped(store: Any, batch: str, states: tuple[str, ...]) -> None:
    """A swap with a song in each of these states."""
    store.add_jobs([{"batch_id": batch, "kind": "swap"} for _ in states], "2026-12-29")
    for job, now in zip(store.jobs(batch_id=batch), states, strict=True):
        store.update_job(job["id"], "2026-12-29", state=now)


def test_a_swap_can_be_stopped(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None
) -> None:
    assert queue.stop_swap(lib) == 0  # there's none
    batch_id = pipeline.apply(lib, index, pipeline.plan_swap(lib, index).plan_id).batch_id
    with open_queue(lib.paths, write=True) as store:  # what's still to do for a song that has gone
        store.add_jobs([{"batch_id": batch_id, "kind": "lyrics"}], "2026-12-28T00:00:00Z")
    assert queue.stop_swap(lib) == 1
    states = {job["kind"]: job["state"] for job in jobs(lib)}
    assert (states["swap"], states["lyrics"]) == ("cancelled", "queued")
    assert copy_of_a_rip.is_file() and swapped_in.calls == []
    # The song can be swapped after all.
    assert pipeline.plan_swap(lib, index).summary["operations"] == 1


def test_a_real_high_quality_mp3_is_kept_with_nothing_downloaded(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None,
    monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    monkeypatch.setattr(
        pipeline, "_better_than_256", lambda path, origin=None: "a real 320 kbps MP3"
    )
    swap(lib, index)
    (job,) = [j for j in jobs(lib) if j["kind"] == "swap"]
    assert job["state"] == "done" and "is kept: a real 320 kbps MP3" in job["last_error"]
    assert swapped_in.calls == [] and copy_of_a_rip.is_file()


def test_what_is_better_than_256(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    song = tmp_path / "song.mp3"
    song.write_bytes(b"x")
    reaches = {"khz": 21}
    monkeypatch.setattr(tags, "sound_reaches_khz", lambda path: reaches["khz"])

    def heard(codec: str, kbps: int) -> str | None:
        monkeypatch.setattr(tags, "probe", lambda p: tags.Probe(codec, 200.0, kbps, 44100, 2))
        return pipeline._better_than_256(song)

    assert heard("flac", 900) == "it's lossless, better than 256 kbps"
    assert heard("mp3", 320) is not None and "past 20 kHz" in str(heard("mp3", 320))
    assert heard("mp3", 256) is None  # 256 MP3s are swapped
    assert heard("aac", 128) is None  # a 128 kbps download is swapped
    # An AAC file of 256 kbps reaching 19 kHz is kept: the owner's iTunes rips (8 Dec).
    assert "as good as 256 kbps" in str(heard("aac", 262))
    reaches["khz"] = 19
    assert heard("aac", 256) is not None
    assert heard("mp3", 320) is None  # an MP3 must go past 20 kHz
    reaches["khz"] = 18  # an AAC made from a lesser copy
    assert heard("aac", 262) is None
    reaches["khz"] = 16  # a "320" converted up from YouTube's 128
    assert heard("mp3", 320) is None
    # Past 20 kHz, but a converter site's copy of a YouTube video (two of the owner's 39).
    reaches["khz"] = 21
    assert pipeline._better_than_256(song, "Y2meta.app - Melody (320 kbps).mp3") is None
    assert pipeline._better_than_256(song, "Band - Melody.mp3") is not None
    monkeypatch.setattr(tags, "probe", lambda p: tags.Probe("aac", 200.0, 256, 44100, 2))
    assert pipeline._better_than_256(song, "Y2meta.app - Melody (256 kbps).m4a") is None
    assert pipeline._better_than_256(song, "Band - Melody.m4a") is not None


def test_the_plan_counts_the_owners_own_m4a_files_among_those_checked_first() -> None:
    def op(path: str, **params: str) -> Any:
        return SimpleNamespace(source=SimpleNamespace(path=path), params=params)

    assert pipeline._may_be_kept(op("Music/Band/Song.mp3"))
    assert pipeline._may_be_kept(op("Music/Band/Song.m4a", rip="/Music/iTunes/Song.m4a"))
    assert not pipeline._may_be_kept(op("Music/Band/Song.m4a"))  # a download of ours


def test_a_converter_sites_copy_is_told_by_its_tags(
    samples: dict[str, Path], tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The same signs the scan reads (`scan.youtube_converted`): ffmpeg's encoder tag, or
    a converter's name in the file's name or its name before it was copied in."""
    monkeypatch.setattr(tags, "probe", lambda p: tags.Probe("mp3", 200.0, 320, 44100, 2))
    monkeypatch.setattr(tags, "sound_reaches_khz", lambda path: 21)
    made_by_ffmpeg = samples["mp3"]  # the samples are made with ffmpeg, as converters' are
    assert pipeline._better_than_256(made_by_ffmpeg) is None
    ripped = tmp_path / "ripped.mp3"
    shutil.copyfile(made_by_ffmpeg, ripped)
    from mutagen.id3 import ID3, TSSE

    frames = ID3(ripped)
    frames.delall("TSSE")
    frames.add(TSSE(encoding=3, text=["LAME 3.100"]))
    frames.save(ripped)
    assert pipeline._better_than_256(ripped) is not None
    assert pipeline._better_than_256(ripped, "C:\\Music\\y2meta.app - Song (320 kbps).mp3") is None
    assert pipeline._better_than_256(ripped, "/Music/Band - Song.mp3") is not None


def test_another_recording_stays_as_it_is(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None,
    monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    different = pipeline.GateResult("different", 0.4, "Not the same audio.")
    monkeypatch.setattr(pipeline, "_gate", lambda *a, **k: different)
    swap(lib, index)
    (job,) = [j for j in jobs(lib) if j["kind"] == "swap"]
    assert (job["state"], job["reason"]) == ("needs_review", "fingerprint_mismatch")
    assert copy_of_a_rip.is_file() and not copy_of_a_rip.with_suffix(".m4a").exists()


def no_track_lyrics(monkeypatch: pytest.MonkeyPatch, synced: str | None = None) -> list[Any]:
    """lyrics.find's stand-in: the official track's timed lyrics are `synced`."""
    asked: list[Any] = []

    def find(query: lyrics.Query, *, cache: Any = None) -> Any:
        asked.append(query)
        return SimpleNamespace(synced=synced)

    monkeypatch.setattr(lyrics, "find", find)
    return asked


@pytest.mark.parametrize("another_cut", [True, False])
def test_lyrics_lined_up_with_another_cut_follow_the_new_sound(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None,
    monkeypatch: pytest.MonkeyPatch, another_cut: bool,
) -> None:  # fmt: skip
    """The rip's sound started half a second later than the track's, and the track has
    no timed lyrics to be found. Lyrics lined up with a rip of another length are moved
    to fit the new file; a rip of the track's own length had the track's own timing,
    which is the new file's, and it stays."""
    asked = no_track_lyrics(monkeypatch)
    if another_cut:
        monkeypatch.setattr(lyrics, "DURATION_TOLERANCE_S", -1)
    later = pipeline.GateResult("match", 0.01, "The same recording.", offset_s=0.5)
    monkeypatch.setattr(pipeline, "_gate", lambda *a, **k: later)
    _, batch_id = swap(lib, index)
    (job,) = [j for j in jobs(lib) if j["kind"] == "swap"]
    assert job["state"] == "done"
    timed = copy_of_a_rip.with_suffix(".lrc")
    assert timed.read_bytes() == (
        b"[00:00.50]la la la\n" if another_cut else b"[00:01.00]la la la\n"
    )
    assert ("moved 0.5 s sooner" in job["last_error"]) is another_cut
    assert len(asked) == (1 if another_cut else 0)
    pipeline.undo(lib, batch_id)
    assert copy_of_a_rip.is_file() and timed.read_bytes() == b"[00:01.00]la la la\n"


@pytest.mark.parametrize("owners", [False, True])
def test_another_cut_gets_the_tracks_own_timed_lyrics(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None,
    monkeypatch: pytest.MonkeyPatch, owners: bool,
) -> None:  # fmt: skip
    """The new file is the track itself: its own timed lyrics are looked up for it, as a
    download's are, whatever the old ones were timed to. The owner's own (typed in Edit
    Details) are never looked up over: they're moved with the sound."""
    timed = copy_of_a_rip.with_suffix(".lrc")
    if owners:
        b = fileops.open_batch(lib, "edit")  # as Edit Details writes them
        fileops.write_tags(b, copy_of_a_rip, tags.TrackTags(lyrics="my la la la"))
        fileops.write_sidecar(b, copy_of_a_rip, ".lrc", b"[00:01.00]my la la la\n")
        fileops.close_batch(lib, b.batch_id)
    asked = no_track_lyrics(monkeypatch, "[00:02.00]la la la\n")
    monkeypatch.setattr(lyrics, "DURATION_TOLERANCE_S", -1)
    later = pipeline.GateResult("match", 0.01, "The same recording.", offset_s=0.5)
    monkeypatch.setattr(pipeline, "_gate", lambda *a, **k: later)
    swap(lib, index)
    (job,) = [j for j in jobs(lib) if j["kind"] == "swap"]
    if owners:
        assert timed.read_bytes() == b"[00:00.50]my la la la\n" and asked == []
        return
    assert timed.read_bytes() == b"[00:02.00]la la la\n"
    assert "timed lyrics are now the track's own" in job["last_error"]
    (query,) = asked
    assert (query.title, query.video_id) == ("Melody", VIDEO)
    assert query.duration_s == query.official_s  # the file is the official track


def test_timed_lyrics_bear_media_didnt_write_are_left_as_they_are(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None,
    monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    timed = copy_of_a_rip.with_suffix(".lrc")
    b = fileops.open_batch(lib, "edit")
    fileops.write_sidecar(b, copy_of_a_rip, ".lrc", "[00:01.00]caf\u00e9\n".encode("latin-1"))
    fileops.close_batch(lib, b.batch_id)
    asked = no_track_lyrics(monkeypatch, "[00:02.00]la la la\n")
    monkeypatch.setattr(lyrics, "DURATION_TOLERANCE_S", -1)
    later = pipeline.GateResult("match", 0.01, "The same recording.", offset_s=0.5)
    monkeypatch.setattr(pipeline, "_gate", lambda *a, **k: later)
    swap(lib, index)
    assert timed.read_bytes() == "[00:01.00]caf\u00e9\n".encode("latin-1") and asked == []


def test_timed_lyrics_shifted() -> None:
    # A line sung twice carries both times: each moves.
    assert lyrics.shifted("[00:12.00][00:45.50]Chorus\n", 2.0) == "[00:10.00][00:43.50]Chorus\n"
    text = "[ti:Melody]\n[00:00.20]one\n[00:01.5]two\n[01:02.345]three\n"
    assert (
        lyrics.shifted(text, 0.5) == "[ti:Melody]\n[00:00.00]one\n[00:01.00]two\n[01:01.84]three\n"
    )
    assert (
        lyrics.shifted(text, -1.0) == "[ti:Melody]\n[00:01.20]one\n[00:02.50]two\n[01:03.34]three\n"
    )
    assert lyrics.shifted("not lyrics", 1.0) is None


def test_a_song_not_offered_at_256_stays(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None
) -> None:
    swapped_in.format_id = "140"
    swap(lib, index)
    (job,) = [j for j in jobs(lib) if j["kind"] == "swap"]
    assert (job["state"], job["reason"]) == ("needs_review", "format_256_unavailable")
    assert copy_of_a_rip.is_file()


def test_the_plan_needs_the_sign_in_and_leaves_out_what_it_cant_swap(
    lib: Library, index: Index, copy_of_a_rip: Path
) -> None:
    with pytest.raises(UserError, match="Sign in to YouTube Music Premium first"):
        pipeline.plan_swap(lib, index)
    config.save_account("youtube", {"browser": "safari", "premium": False})
    with pytest.raises(UserError, match="Premium wasn't found"):
        pipeline.plan_swap(lib, index)
    config.save_account("youtube", {"browser": "safari", "premium": True})
    rows = []
    for name, source_id, match in (("Other", None, None), ("Wait", VIDEO, "unconfirmed")):
        song = copy_of_a_rip.parent.parent / f"{name}.mp3"
        shutil.copyfile(copy_of_a_rip, song)
        rows.append({"rel_path": f"Music/Band/{name}.mp3", "musicorg_id": name, "size": 1,
                     "mtime_ns": 1, "title": name, "artist": "Band", "album": None,
                     "duration_s": 3.0, "source": "rip_copy", "source_id": source_id,
                     "only_copy": 0, "origin_path": None, "match": match})  # fmt: skip
    index.put_library_tracks(rows)
    plan = pipeline.plan_swap(lib, index)
    assert plan.summary["operations"] == 1
    assert (plan.summary["no_track"], plan.summary["unconfirmed"]) == (1, 1)
    # A swap still in the queue: a second one leaves its songs to it.
    pipeline.apply(lib, index, plan.plan_id)
    again = pipeline.plan_swap(lib, index)
    assert (again.summary["operations"], again.summary["in_queue"]) == (0, 1)


def test_a_song_changed_after_the_plan_doesnt_stop_the_swap(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None
) -> None:
    """A lyrics job or Edit Details changes a song's bytes while the owner reads what the
    swap will do: the job checks the song by its id, so the plan is applied all the same."""
    plan = pipeline.plan_swap(lib, index)
    b = fileops.open_batch(lib, "edit")
    fileops.write_tags(b, copy_of_a_rip, tags.TrackTags(genre="Pop"))
    fileops.close_batch(lib, b.batch_id)
    pipeline.apply(lib, index, plan.plan_id)
    run_queue(lib)
    (job,) = [j for j in jobs(lib) if j["kind"] == "swap"]
    assert job["state"] == "done", job["last_error"]
    assert tags.read_tags(copy_of_a_rip.with_suffix(".m4a")).genre == "Pop"


def test_a_song_whose_track_changed_since_the_plan_stays(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None
) -> None:
    plan = pipeline.plan_swap(lib, index)
    b = fileops.open_batch(lib, "edit")
    fileops.write_tags(b, copy_of_a_rip, tags.TrackTags(source_id="otherAAAAAA"))
    fileops.close_batch(lib, b.batch_id)
    pipeline.apply(lib, index, plan.plan_id)
    run_queue(lib)
    (job,) = [j for j in jobs(lib) if j["kind"] == "swap"]
    assert (job["state"], job["reason"]) == ("needs_review", "file_changed")
    assert swapped_in.calls == [] and copy_of_a_rip.is_file()


def test_a_name_another_file_has_isnt_taken(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None,
    samples: dict[str, Path],
) -> None:  # fmt: skip
    """ "03 Melody.mp3" would become "03 Melody.m4a", which another file is called: the
    song stays, with nothing downloaded, rather than land as "03 Melody (2).m4a" and leave
    its lyrics to the other."""
    other = copy_of_a_rip.with_suffix(".m4a")
    shutil.copyfile(samples["m4a"], other)
    swap(lib, index)
    (job,) = [j for j in jobs(lib) if j["kind"] == "swap"]
    assert (job["state"], job["reason"]) == ("needs_review", "file_changed")
    assert swapped_in.calls == [] and copy_of_a_rip.is_file()
    assert not other.with_name("03 Melody (2).m4a").exists()


@pytest.mark.parametrize("stops_in", ["supersede", "_record_swap"])
def test_a_swap_the_engine_stopped_part_way_through_is_finished_once(
    lib: Library, index: Index, rips: Path, copy_of_a_rip: Path, swapped_in: Downloads,
    signed_in: None, monkeypatch: pytest.MonkeyPatch, stops_in: str,
) -> None:  # fmt: skip
    """The new file is in, and the engine stops before the job ends (before the MP3 is
    set aside, or before the index and the rip are told). The job runs again: it finishes
    what was left, with nothing downloaded again and no second copy."""
    where = fileops if stops_in == "supersede" else pipeline
    real = getattr(where, stops_in)
    stopped: list[bool] = []

    def once(*args: Any, **kwargs: Any) -> Any:
        if not stopped:
            stopped.append(True)
            raise RuntimeError("the engine stopped")
        return real(*args, **kwargs)

    monkeypatch.setattr(where, stops_in, once)
    _, batch_id = swap(lib, index)
    (job,) = [j for j in jobs(lib) if j["kind"] == "swap"]
    assert (job["state"], job["attempts"]) == ("done", 2), job["last_error"]
    assert len(swapped_in.calls) == 1
    new = copy_of_a_rip.with_suffix(".m4a")
    assert new.is_file() and not copy_of_a_rip.exists()
    assert sorted(p.name for p in new.parent.iterdir()) == ["03 Melody.lrc", "03 Melody.m4a"]
    assert {t["rel_path"] for t in index.library_tracks()} == {
        new.relative_to(lib.root).as_posix()}  # fmt: skip
    links = state.superseded(lib.load_state().data)
    assert (
        links[state.normalise_path(rips / "Band - Melody.mp3")] == tags.read_tags(new).musicorg_id
    )
    pipeline.undo(lib, batch_id)
    assert copy_of_a_rip.is_file() and not new.exists()


def test_a_swap_whose_new_file_cant_go_in_puts_the_song_back(
    lib: Library, index: Index, copy_of_an_m4a_rip: Path, swapped_in: Downloads,
    signed_in: None, monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    """2026-12-23 (the audit): a song that's an M4A already makes way for its 256 kbps file
    of the same name. When that couldn't go in (the disk full, at every try), the song was
    left only in _Replaced/, and only a failed job said so. Now it's put back at once."""
    song = copy_of_an_m4a_rip
    before = tags.read_tags(song)
    real = fileops.commit

    def full(b: Any, staged: Any, rel: Any) -> Path:
        raise FileOperationError("Couldn't move Melody.m4a into the library: No space left.")

    monkeypatch.setattr(fileops, "commit", full)
    _, batch_id = swap(lib, index)
    (job,) = [j for j in jobs(lib) if j["kind"] == "swap"]
    assert job["state"] in ("queued", "failed") and "No space left" in job["last_error"]
    assert song.is_file() and tags.read_tags(song).musicorg_id == before.musicorg_id
    assert not list(lib.paths.replaced.rglob("*.m4a"))  # nothing of it left set aside
    assert {t["rel_path"] for t in index.library_tracks()} == {
        song.relative_to(lib.root).as_posix()}  # fmt: skip
    # Room again: the swap goes through at its next try, and undo still puts the song back.
    monkeypatch.setattr(fileops, "commit", real)
    with open_queue(lib.paths, write=True) as store:
        store.update_job(job["id"], queue._iso(datetime.now(UTC)), state="queued",
                         next_attempt_at=None)  # fmt: skip
    run_queue(lib)
    assert tags.read_tags(song).source_format == "141"
    pipeline.undo(lib, batch_id)
    assert song.is_file() and tags.read_tags(song).source_format != "141"


def test_a_swap_stopped_after_the_song_made_way_puts_it_back_whatever_comes_next(
    lib: Library, index: Index, copy_of_an_m4a_rip: Path, swapped_in: Downloads,
    signed_in: None, monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    """2026-12-23 (a second reading): the engine stopped after the song went to _Replaced/
    and before its new file was in. The next try carried on from _Replaced/, and when it
    ended any way but in the new file (not offered at 256 by then, the sign-in, the
    fingerprints) nothing put the song back. Now that try puts it back first."""
    song = copy_of_an_m4a_rip
    real = fileops.commit

    def stopped(b: Any, staged: Any, rel: Any) -> Path:
        raise KeyboardInterrupt  # the engine stopping, between the two

    monkeypatch.setattr(fileops, "commit", stopped)
    with pytest.raises(KeyboardInterrupt):
        swap(lib, index)
    assert not song.exists() and list(lib.paths.replaced.rglob("*.m4a"))  # made way, then
    monkeypatch.setattr(fileops, "commit", real)
    with open_queue(lib.paths, write=True) as store:  # as the queue finds it at its next start
        for job in store.jobs(state="running"):
            store.update_job(job["id"], queue._iso(datetime.now(UTC)), state="queued")
    swapped_in.format_id = "140"  # and by then it isn't offered at 256
    run_queue(lib)
    (job,) = [j for j in jobs(lib) if j["kind"] == "swap"]
    assert (job["state"], job["reason"]) == ("needs_review", "format_256_unavailable")
    assert song.is_file() and tags.read_tags(song).source_format != "141"
    assert not list(lib.paths.replaced.rglob("*.m4a"))


def test_a_new_file_in_whose_record_failed_isnt_joined_by_the_old_one(
    lib: Library, index: Index, copy_of_an_m4a_rip: Path, swapped_in: Downloads,
    signed_in: None, monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    """The new file went in, and only then did its commit fail (its journal's last line,
    on a full disk): the song set aside stays set aside, never put beside it as "(2)"."""
    song = copy_of_an_m4a_rip
    real = fileops.commit

    def in_then_failed(b: Any, staged: Any, rel: Any) -> Path:
        real(b, staged, rel)
        raise FileOperationError("Couldn't note that Melody.m4a went in: No space left.")

    monkeypatch.setattr(fileops, "commit", in_then_failed)
    swap(lib, index)  # its next try finds the new file in, and ends the job
    (job,) = [j for j in jobs(lib) if j["kind"] == "swap"]
    assert job["state"] == "done", job["last_error"]
    assert [p.name for p in song.parent.iterdir() if p.suffix == ".m4a"] == [song.name]
    assert tags.read_tags(song).source_format == "141"
    assert len(list(lib.paths.replaced.rglob("*.m4a"))) == 1  # the song, set aside


def test_a_rip_no_scan_has_is_linked_and_undo_unlinks_it(
    lib: Library, index: Index, rips: Path, copy_of_a_rip: Path, swapped_in: Downloads,
    signed_in: None,
) -> None:  # fmt: skip
    """Its library copy is swapped, so it stops being a "rip_copy": only the link keeps
    a later scan from taking the rip for a new song."""
    (item,) = index.items()
    index.set_state(str(item["id"]), "new", [])
    rip = state.normalise_path(rips / "Band - Melody.mp3")
    _, batch_id = swap(lib, index)
    assert rip in state.superseded(lib.load_state().data)
    pipeline.undo(lib, batch_id)
    assert rip not in state.superseded(lib.load_state().data)


def test_the_new_file_keeps_when_the_song_came_and_its_cover_whatever_its_label() -> None:
    jpeg = b"\xff\xd8\xff" + b"\0" * 32
    current = tags.TrackTags(
        acquired="2020-01-02T03:04:05Z", cover=jpeg, cover_mime="image/png", source="rip_copy"
    )
    probe = tags.Probe("aac", 3.0, 256, 44100, 2)
    new = pipeline._swap_tags(current, VIDEO, {"format_id": "141"}, probe)
    assert (new.acquired, new.cover, new.cover_mime) == ("2020-01-02T03:04:05Z", jpeg, None)
    assert tags.prepare(new).cover_mime == tags.JPEG  # worked out from the picture
    gif = replace(current, cover=b"GIF89a" + b"\0" * 32)
    assert pipeline._swap_tags(gif, VIDEO, {"format_id": "141"}, probe).cover is None


def test_a_lost_sign_in_holds_the_swap_and_the_rest_of_the_queue_goes_on(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None,
    monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    def refused(*a: Any, **k: Any) -> Any:
        raise SignInError("Safari isn't signed in to YouTube.")

    monkeypatch.setattr(youtube, "download_audio", refused)
    pipeline.apply(lib, index, pipeline.plan_swap(lib, index).plan_id)
    rel = copy_of_a_rip.relative_to(lib.root).as_posix()
    edit = pipeline.plan_edit(lib, index, rel, changes={"genre": "Pop"})
    pipeline.apply(lib, index, edit.plan_id)
    ran = run_queue(lib)
    assert ran.stopped == "held" and "Safari isn't signed in" in ran.message
    by_kind = {j["kind"]: j for j in jobs(lib)}
    assert (by_kind["swap"]["state"], by_kind["swap"]["attempts"]) == ("queued", 0)
    assert by_kind["edit"]["state"] == "done"  # the rest of the queue went on
    assert tags.read_tags(copy_of_a_rip).genre == "Pop"
    status = queue.status(lib.paths)
    assert (status["state"], status["reason"]) == ("idle", None)
    assert status["sign_in_problem"] == "Safari isn't signed in to YouTube."
    assert status["daily_count"] == 0  # nothing was fetched: no download spent

    # The sign-in checks out again (`account.connect`): the swap carries on.
    assert queue.lift_sign_in_hold(lib.paths) is True
    monkeypatch.setattr(youtube, "download_audio", swapped_in)
    assert run_queue(lib).stopped == "empty"
    assert [j["state"] for j in jobs(lib) if j["kind"] == "swap"] == ["done"]
    assert queue.status(lib.paths)["sign_in_problem"] is None


def test_songs_in_a_row_not_offered_at_256_hold_the_swap(lib: Library) -> None:
    """yt-dlp can't say for sure whether YouTube sees Premium; a sign-in that has lost it
    shows as one song after another not offered at 256. At five in a row the swap waits
    for the owner to check the sign-in, instead of the whole library going to review."""
    ended: list[tuple[int, str]] = []

    def not_offered(ctx: queue.JobContext) -> queue.Outcome:
        raise FormatUnavailableError("not at 256", reason="format_256_unavailable")

    b = fileops.open_batch(lib, "swap")
    queue.add_jobs(lib, [
        {"batch_id": b.batch_id, "plan_id": "p_swap", "kind": "swap", "item_id": None,
         "payload": {"n": n}} for n in range(8)
    ])  # fmt: skip
    now = [datetime.now(UTC)]

    def sleep(seconds: float) -> None:
        now[0] += timedelta(seconds=seconds)

    clock = queue.Clock(now=lambda: now[0], sleep=sleep, uniform=lambda a, b: a)
    # A network kind, as the real one is (2026-12-23, a second reading: registered here as
    # not, the third miss was never seen to hold every download for an hour as songs
    # failing alike, before the swap's own rule of five).
    ran = queue.run(lib, clock=clock, config=settings(),
                    kinds={"swap": queue.Kind(not_offered, network=True)},
                    ended=lambda job, job_state: ended.append((job["id"], job_state)))  # fmt: skip
    assert ran.stopped == "held" and "5 songs in a row" in ran.message
    with open_queue(lib.paths, write=False) as store:
        assert store.meta(queue.HELD_UNTIL) is None  # the downloads aren't held: only the swap
    states = [j["state"] for j in jobs(lib)]
    assert states.count("queued") == 8 - len(ended)  # the fifth miss went back to wait
    assert queue.status(lib.paths)["sign_in_problem"] == queue.NOT_AT_256
    assert queue.resume(lib.paths)["sign_in_problem"] is None


# ---- how high a file's sound goes ------------------------------------------------------


def noise(ffmpeg: Path, target: Path, rate: int) -> Path:
    """10 s of white noise recorded at `rate`: it has nothing above rate / 2."""
    subprocess.run(
        [str(ffmpeg), "-v", "error", "-f", "lavfi", "-i",
         f"anoisesrc=d=10:c=white:r={rate}:a=0.3", "-c:a", "pcm_s16le", str(target)],
        check=True,
    )  # fmt: skip
    return target


def test_where_the_sound_stops(ffmpeg_path: Path, tmp_path: Path) -> None:
    require_tool("ffprobe")
    assert tags.sound_reaches_khz(noise(ffmpeg_path, tmp_path / "full.wav", 44100)) == 21
    assert tags.sound_reaches_khz(noise(ffmpeg_path, tmp_path / "cut.wav", 32000)) == 16


# ---- over RPC ---------------------------------------------------------------------------


def test_the_setting_and_the_sign_in_over_rpc(
    lib: Library, index: Index, copy_of_a_rip: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import io

    srv = rpc.Server(io.BytesIO(), rpc.Writer(io.BytesIO()))  # type: ignore[arg-type]
    srv.lib = lib
    try:
        got = srv.settings_get({})
        assert (got["song_quality"], got["song_qualities"]) == ("128", ["128", "256"])
        assert srv.settings_set({"song_quality": "256"})["song_quality"] == "256"
        status = srv.account_status({})["youtube"]
        assert (status["signed_in"], status["browser"]) == (False, None)
        assert {"id": "safari", "name": "Safari"} in status["browsers"]

        asked: list[tuple[str, str]] = []

        def check(browser: str, video_id: str) -> dict[str, Any]:
            asked.append((browser, video_id))
            return {"premium": browser == "safari", "offers_256": browser == "safari",
                    "offers_128": browser == "safari"}  # fmt: skip

        monkeypatch.setattr(youtube, "premium_check", check)
        with pytest.raises(rpc.RpcError, match="was offered to that account"):
            srv.account_connect({"service": "youtube", "browser": "chrome"})
        assert srv.account_status({})["youtube"]["signed_in"] is False  # chrome isn't kept
        connected = srv.account_connect({"service": "youtube", "browser": "safari"})["youtube"]
        assert (connected["signed_in"], connected["browser"], connected["premium"]) == (
            True, "safari", True)  # fmt: skip
        assert asked[-1] == ("safari", VIDEO)  # one of the library's own songs

        # An ordinary account (2026-12-26): kept for downloads, and new songs come at 128.
        monkeypatch.setattr(youtube, "premium_check", lambda b, v: {
            "premium": None, "offers_256": False, "offers_128": True})  # fmt: skip
        again = srv.account_connect({"service": "youtube", "browser": "safari"})["youtube"]
        assert (again["signed_in"], again["premium"], again["works"]) == (True, False, True)
        assert again["checked_at"] is not None and pipeline._song_premium() is None
        assert queue.sign_in_browser() == "safari"

        # Checked again, the browser is signed out: said, and kept as not working.
        def signed_out(browser: str, video_id: str) -> dict[str, Any]:
            raise SignInError("Safari isn't signed in to YouTube.")

        monkeypatch.setattr(youtube, "premium_check", signed_out)
        with pytest.raises(SignInError, match="isn't signed in"):
            srv.account_connect({"service": "youtube", "browser": "safari"})
        # The owner's to put right, and not the service holding everything up.
        assert rpc.error_for(SignInError("x")).code == rpc.USER_ERROR
        lost = srv.account_status({})["youtube"]
        assert (lost["signed_in"], lost["works"], lost["premium"]) == (True, False, False)
        assert srv.account_sign_out({"service": "youtube"})["youtube"]["signed_in"] is False
    finally:
        srv.shutdown()


def test_settings_can_say_how_far_the_swap_has_got(
    lib: Library, index: Index, copy_of_a_rip: Path, swapped_in: Downloads, signed_in: None
) -> None:
    import io

    srv = rpc.Server(io.BytesIO(), rpc.Writer(io.BytesIO()))  # type: ignore[arg-type]
    srv.lib = lib
    try:
        assert srv.queue_tally({"kind": "swap"}) == {
            "batch_id": None, "total": 0, "states": {}, "held": None,
            "undone": False, "earlier": None}  # fmt: skip
        _, batch_id = swap(lib, index)
        assert srv.queue_tally({"kind": "swap"}) == {
            "batch_id": batch_id, "total": 1, "states": {"done": 1}, "held": None,
            "undone": False, "earlier": None}  # fmt: skip
    finally:
        srv.shutdown()


def test_the_sign_in_check_looks_at_up_to_three_songs_downloads_first(
    lib: Library, index: Index, monkeypatch: pytest.MonkeyPatch
) -> None:
    import io

    rows = [
        {"rel_path": f"Music/Band/{n}.m4a", "musicorg_id": f"id{n}", "size": 1, "mtime_ns": 1,
         "title": str(n), "artist": "Band", "album": None, "duration_s": 3.0,
         "source": source, "source_id": f"song{n:07d}", "only_copy": 0, "origin_path": None,
         "match": None}
        for n, source in enumerate(["rip_copy", "rip_copy", "youtube_music", "youtube_music",
                                    "rip_copy"])
    ]  # fmt: skip
    index.put_library_tracks(rows)
    asked: list[str] = []

    def check(browser: str, video_id: str) -> dict[str, Any]:
        asked.append(video_id)
        if video_id == "song0000002":
            raise youtube.VideoUnavailableError("gone")
        return {"premium": None, "offers_256": False, "offers_128": False}

    monkeypatch.setattr(youtube, "premium_check", check)
    srv = rpc.Server(io.BytesIO(), rpc.Writer(io.BytesIO()))  # type: ignore[arg-type]
    srv.lib = lib
    started: list[bool] = []
    monkeypatch.setattr(srv, "start_queue", lambda: started.append(True))
    try:
        with pytest.raises(rpc.RpcError, match="none of the 3 songs"):
            srv.account_connect({"service": "youtube", "browser": "brave"})
        # The downloads first; one that can't be had is passed over; three looked at.
        assert asked == ["song0000002", "song0000003", "song0000000", "song0000001"]
        asked.clear()
        monkeypatch.setattr(
            youtube,
            "premium_check",
            lambda b, v: (
                asked.append(v) or {"premium": True, "offers_256": False, "offers_128": True}
            ),
        )
        # A swap waiting for the sign-in carries on once it's found.
        with open_queue(lib.paths, write=True) as store:
            store.set_meta(queue.SIGN_IN_PROBLEM, "Brave isn't signed in.")
        b = fileops.open_batch(lib, "swap")
        queue.add_jobs(lib, [{"batch_id": b.batch_id, "plan_id": "p", "kind": "swap",
                              "item_id": None, "payload": {}}])  # fmt: skip
        assert srv.queue_tally({"kind": "swap"})["held"] == "Brave isn't signed in."
        assert srv.account_connect({"service": "youtube", "browser": "brave"})["youtube"][
            "premium"] is True  # fmt: skip
        assert len(asked) == 1 and started == [True]
        assert srv.queue_tally({"kind": "swap"})["held"] is None
        # Pause Downloads holds the swap too, and its line in Settings says so (2026-12-25).
        queue.pause(lib.paths)
        assert "Downloads are paused" in srv.queue_tally({"kind": "swap"})["held"]
    finally:
        srv.shutdown()


def test_an_ordinary_sign_in_ends_the_pause_that_asked_for_one(
    lib: Library, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """2026-12-26, a new library whose first songs are waiting: they're what's looked at.
    And the log says which browser was tried and how it went (2026-12-27)."""
    import io

    caplog.set_level("INFO", logger="musicorg")

    b = fileops.open_batch(lib, "download")
    waiting = {"action": "download", "params": {"video_id": VIDEO}}
    queue.add_jobs(lib, [{"batch_id": b.batch_id, "plan_id": "p", "kind": "download",
                          "item_id": None, "payload": {"ops": [waiting]}}])  # fmt: skip
    ends = (datetime.now(UTC) + timedelta(hours=3)).isoformat()
    with open_queue(lib.paths, write=True) as store:
        store.set_meta(queue.YOUTUBE_PAUSED_UNTIL, ends)
        store.set_meta(queue.YOUTUBE_PAUSE_REASON, youtube.DOWNLOADS_REFUSED)
    asked: list[str] = []
    answers: list[Any] = [
        youtube.YouTubeRefusedError("YouTube turned the sign-in from Safari away just now."),
        SignInError("Safari isn't signed in to YouTube."),
        {"premium": None, "offers_256": False, "offers_128": True},
    ]

    def check(browser: str, video_id: str) -> dict[str, Any]:
        asked.append(video_id)
        answer = answers.pop(0) if len(answers) > 1 else answers[0]
        if isinstance(answer, Exception):
            raise answer
        return answer

    monkeypatch.setattr(youtube, "premium_check", check)
    srv = rpc.Server(io.BytesIO(), rpc.Writer(io.BytesIO()))  # type: ignore[arg-type]
    srv.lib = lib
    started: list[bool] = []
    monkeypatch.setattr(srv, "start_queue", lambda: started.append(True))
    try:
        with pytest.raises(youtube.YouTubeRefusedError):
            srv.account_connect({"service": "youtube", "browser": "safari"})
        assert srv.account_status({})["youtube"]["signed_in"] is False and started == []
        with pytest.raises(SignInError):
            srv.account_connect({"service": "youtube", "browser": "safari"})
        assert queue.status(lib.paths)["state"] == "paused_by_youtube"
        found = srv.account_connect({"service": "youtube", "browser": "safari"})["youtube"]
        said = [r.getMessage() for r in caplog.records]
        assert [line for line in said if line.startswith("account:")] == [
            "account: the sign-in from Safari was turned away",
            "account: no sign-in to use was found in Safari",
            "account: the sign-in from Safari gets songs, and is used from now on",
        ]
        assert (found["premium"], found["works"]) == (False, True)
        assert set(asked) == {VIDEO} and started == [True]
        assert queue.status(lib.paths)["state"] == "idle"
        with open_queue(lib.paths, write=False) as store:
            assert store.meta(queue.SIGNED_IN_UNTIL) is not None
    finally:
        srv.shutdown()


def test_the_swaps_plan_is_made_aside_from_the_apps_other_requests() -> None:
    assert rpc._answered_aside({"method": "plan.create", "params": {"kind": "swap"}})
    assert not rpc._answered_aside({"method": "plan.create", "params": {"kind": "edit"}})
    assert rpc._answered_aside({"method": "lyrics.find", "params": {}})
