"""youtube.download_audio with a stand-in for yt-dlp: the options (format 140 only, no
postprocessors, everything inside the staging folder), progress, what each of yt-dlp's
error messages becomes, and the guards. The real download is the `live` test at the end."""

from __future__ import annotations

import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pytest
import yt_dlp

from musicorg import fileops, tools, youtube
from musicorg.errors import (
    DownloadError,
    FormatUnavailableError,
    ReplayMissError,
    VideoUnavailableError,
    YouTubeError,
    YouTubeRefusedError,
)
from musicorg.library import Library
from musicorg.youtube import RateLimiter

VIDEO = "dQw4w9WgXcQ"
# Alessia Cara, "Here": official audio (MUSIC_VIDEO_TYPE_ATV) in the recorded searches.
LIVE_VIDEO = "dI5JaT6gjvw"


class FakeYoutubeDL:
    """Writes `<id>.m4a.part`, reports progress, renames it to `<id>.m4a`, like yt-dlp."""

    calls: list[dict[str, Any]] = []

    def __init__(self, opts: dict[str, Any], error: str | None = None) -> None:
        self.opts = opts
        self.error = error

    def __enter__(self) -> FakeYoutubeDL:
        return self

    def __exit__(self, *exc: object) -> None:
        return None

    def extract_info(self, url: str, download: bool = True) -> dict[str, Any]:
        FakeYoutubeDL.calls.append(self.opts)
        if self.error:
            raise yt_dlp.utils.DownloadError(self.error)
        video_id = url.rsplit("v=", 1)[1]
        home = Path(self.opts["paths"]["home"])
        name = self.opts["outtmpl"]["default"] % {"id": video_id, "ext": "m4a"}
        part = home / f"{name}.part"
        part.write_bytes(b"\0" * 4000)
        for hook in self.opts["progress_hooks"]:
            hook({"status": "downloading", "downloaded_bytes": 2000, "total_bytes": 4000})
        final = home / name
        part.rename(final)
        for hook in self.opts["progress_hooks"]:
            hook({"status": "finished", "downloaded_bytes": 4000, "total_bytes": 4000})
        return {
            "id": video_id,
            "format_id": "140",
            "ext": "m4a",
            "acodec": "mp4a.40.2",
            "requested_downloads": [{"filepath": str(final)}],
        }


@pytest.fixture
def fake_ydl(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> Callable[[str | None], None]:
    """Stand in for yt-dlp; call it with an error message to make downloads fail."""
    FakeYoutubeDL.calls = []
    monkeypatch.setattr(tools, "require", lambda name, config=None: tmp_path / "bin" / name)
    monkeypatch.setattr(youtube, "_LIMITER", RateLimiter(0, 0, sleep=lambda s: None))

    def use(error: str | None = None) -> None:
        monkeypatch.setattr(youtube, "_make_ydl", lambda opts: FakeYoutubeDL(opts, error))

    use()
    return use


@pytest.fixture
def dest(lib: Library) -> Path:
    b = fileops.open_batch(lib, "replace")
    return fileops.stage_dir(b, "job-1")


def test_downloads_format_140_into_the_staging_folder_only(
    fake_ydl: Callable[..., None], dest: Path, lib: Library
) -> None:
    progress: list[tuple[int, int | None]] = []
    path, info = youtube.download_audio(VIDEO, dest, progress=lambda d, t: progress.append((d, t)))
    assert path == (dest / f"{VIDEO}.m4a").resolve()
    assert info["format_id"] == "140"
    assert progress == [(2000, 4000), (4000, 4000)]
    # Nothing anywhere else in the library, and no .part left.
    everything = [p for p in lib.root.rglob("*") if p.is_file()]
    written = [p for p in everything if lib.paths.staging in p.parents]
    assert written == [path]

    opts = FakeYoutubeDL.calls[0]
    assert opts["format"] == "140"
    assert opts["postprocessors"] == []
    assert opts["paths"] == {"home": str(dest), "temp": str(dest)}
    assert opts["outtmpl"] == {"default": "%(id)s.%(ext)s"}
    assert opts["noplaylist"] is True and opts["quiet"] is True and opts["noprogress"] is True
    assert opts["js_runtimes"]["deno"]["path"].endswith("deno")
    assert opts["ffmpeg_location"].endswith("ffmpeg")
    assert Path(opts["cachedir"]).name == "yt-dlp"
    assert opts["logger"] is not None


def test_goes_through_the_rate_limiter(fake_ydl: Callable[..., None], dest: Path) -> None:
    before = youtube.limiter().requests
    youtube.download_audio(VIDEO, dest)
    assert youtube.limiter().requests == before + 1


# What yt-dlp says → what the queue gets. The research's lesson: "Sign in to confirm your
# age" is one video, not a block.
@pytest.mark.parametrize(
    ("message", "expected", "network"),
    [
        ("ERROR: [youtube] x: Sign in to confirm you’re not a bot. Use --cookies",
         YouTubeRefusedError, None),
        ("ERROR: [youtube] x: Sign in to confirm you're not a bot", YouTubeRefusedError, None),
        ("ERROR: unable to download video data: HTTP Error 429: Too Many Requests",
         YouTubeRefusedError, None),
        ("ERROR: [youtube] x: Sign in to confirm your age. This video may be inappropriate "
         "for some users.", VideoUnavailableError, False),
        ("ERROR: [youtube] x: Private video. Sign in if you've been granted access",
         VideoUnavailableError, False),
        ("ERROR: [youtube] x: Video unavailable. The uploader has not made this video "
         "available in your country", VideoUnavailableError, False),
        ("ERROR: [youtube] x: Join this channel to get access to members-only content",
         VideoUnavailableError, False),
        ("ERROR: [youtube] x: Requested format is not available. Use --list-formats",
         FormatUnavailableError, False),
        ("ERROR: unable to download video data: HTTP Error 403: Forbidden", DownloadError, True),
        ("ERROR: [youtube] x: Read timed out.", DownloadError, True),
        ("ERROR: The downloaded file is empty", DownloadError, False),
        ("ERROR: something nobody has seen before", DownloadError, False),
    ],
)  # fmt: skip
def test_error_messages(
    fake_ydl: Callable[..., None],
    dest: Path,
    message: str,
    expected: type[Exception],
    network: bool | None,
) -> None:
    fake_ydl(message)
    with pytest.raises(expected) as err:
        youtube.download_audio(VIDEO, dest)
    assert type(err.value) is expected
    if network is not None:
        assert isinstance(err.value, DownloadError)
        assert err.value.network is network
    assert "ERROR:" not in str(err.value)  # plain English, not yt-dlp's raw line
    assert not any(dest.iterdir())


def test_refuses_a_folder_outside_staging(fake_ydl: Callable[..., None], tmp_path: Path) -> None:
    with pytest.raises(ValueError, match="_Staging"):
        youtube.download_audio(VIDEO, tmp_path)
    assert FakeYoutubeDL.calls == []


def test_refuses_a_bad_video_id(fake_ydl: Callable[..., None], dest: Path) -> None:
    with pytest.raises(YouTubeError):
        youtube.download_audio("../../etc", dest)


def test_a_download_that_left_no_file(
    fake_ydl: Callable[..., None], dest: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    class Nothing(FakeYoutubeDL):
        def extract_info(self, url: str, download: bool = True) -> dict[str, Any]:
            return {"id": VIDEO, "format_id": "140"}

    monkeypatch.setattr(youtube, "_make_ydl", lambda opts: Nothing(opts))
    with pytest.raises(DownloadError, match="empty"):
        youtube.download_audio(VIDEO, dest)


def test_replay_mode_never_downloads(
    dest: Path, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    # Stand-ins for deno and ffmpeg, as the other download tests have: until 2026-11-17
    # this test started the real ones before replay mode refused, and on a busy Mac the
    # first start of deno took 40 seconds, past the twenty then allowed, and it failed.
    monkeypatch.setattr(tools, "require", lambda name, config=None: tmp_path / "bin" / name)
    monkeypatch.setattr(youtube, "_LIMITER", RateLimiter(0, 0, sleep=lambda s: None))
    with pytest.raises(ReplayMissError):
        youtube.download_audio(VIDEO, dest)


@pytest.mark.live
def test_live_download(lib: Library) -> None:
    """Run by hand once (MUSICORG_LIVE=1): one real song into a scratch library's staging."""
    from musicorg import tags

    b = fileops.open_batch(lib, "replace")
    folder = fileops.stage_dir(b, "job-live")
    path, info = youtube.download_audio(LIVE_VIDEO, folder)
    assert info["format_id"] == "140"
    probe = tags.probe(path)
    assert probe.codec == "aac"
    assert probe.bitrate_kbps is not None and 100 <= probe.bitrate_kbps <= 160
    outside = [p for p in lib.root.rglob("*") if p.is_file() and lib.paths.staging not in p.parents]
    assert all(lib.paths.engine in p.parents for p in outside)
    assert [p for p in folder.iterdir()] == [path]


# ---- stream: where the app plays a song from (v0.2) ------------------------------------


class StreamYDL:
    info: Any = {}
    calls: list[tuple[str, bool]] = []

    def __init__(self, opts: dict[str, Any]) -> None:
        self.opts = opts

    def __enter__(self) -> StreamYDL:
        return self

    def __exit__(self, *exc: object) -> None:
        return None

    def extract_info(self, url: str, download: bool = True) -> Any:
        StreamYDL.calls.append((url, download))
        if isinstance(StreamYDL.info, Exception):
            raise StreamYDL.info
        return StreamYDL.info


def test_stream_gives_an_address_and_downloads_nothing(
    fake_ydl: Callable[[str | None], None], monkeypatch: pytest.MonkeyPatch
) -> None:
    StreamYDL.calls = []
    StreamYDL.info = {"url": "https://example.invalid/audio", "format_id": "140",
                      "duration": 187, "http_headers": {"User-Agent": "x"}}  # fmt: skip
    monkeypatch.setattr(youtube, "_make_ydl", StreamYDL)
    monkeypatch.setattr(youtube, "_recent", {})
    found = youtube.stream("abcdefghijk")
    assert found == youtube.Stream("https://example.invalid/audio", {"User-Agent": "x"}, 187.0)
    assert StreamYDL.calls == [("https://www.youtube.com/watch?v=abcdefghijk", False)]
    # The thumbs-up count comes with the same answer; one that isn't a count is left out.
    StreamYDL.info = {**StreamYDL.info, "like_count": 899796}
    assert youtube.stream("abcdefghijk", fresh=True).likes == 899796
    for hidden in (None, "many", -1, True):
        StreamYDL.info = {**StreamYDL.info, "like_count": hidden}
        assert youtube.stream("abcdefghijk", fresh=True).likes is None

    with pytest.raises(YouTubeError):
        youtube.stream("not an id")
    StreamYDL.info = {"url": "https://example.invalid/audio", "format_id": "251"}
    with pytest.raises(FormatUnavailableError):
        youtube.stream("abcdefghijk", fresh=True)
    StreamYDL.info = {"format_id": "140"}
    with pytest.raises(DownloadError):
        youtube.stream("abcdefghijk", fresh=True)
    StreamYDL.info = yt_dlp.utils.DownloadError("Video unavailable")
    with pytest.raises(VideoUnavailableError):
        youtube.stream("abcdefghijk", fresh=True)


def test_playing_takes_the_next_turn_and_timing_lyrics_waits_its_own(
    fake_ydl: Callable[[str | None], None], monkeypatch: pytest.MonkeyPatch
) -> None:
    """A song or video about to be played is looked up ahead of the line; the look-up
    that times its lyrics afterwards is in no hurry."""
    turns: list[bool] = []

    class Noting(RateLimiter):
        def wait(self, *, first: bool = False) -> None:
            turns.append(first)
            super().wait(first=first)

    StreamYDL.calls = []
    StreamYDL.info = {"url": "https://example.invalid/audio", "format_id": "140", "duration": 187}
    monkeypatch.setattr(youtube, "_make_ydl", StreamYDL)
    monkeypatch.setattr(youtube, "_LIMITER", Noting(0, 0, sleep=lambda s: None))
    monkeypatch.setattr(youtube, "_recent", {})
    youtube.stream("abcdefghijk")
    youtube.video("lmnopqrstuv")
    assert turns == [True, True]
    monkeypatch.setattr(youtube, "_recent", {})
    youtube.sources("abcdefghijk")
    assert turns == [True, True, False]


def test_a_video_is_asked_about_once_for_its_sound_and_its_picture(
    fake_ydl: Callable[[str | None], None], monkeypatch: pytest.MonkeyPatch
) -> None:
    """The app wants a video's sound and its picture at the same moment: one request."""
    import threading

    StreamYDL.calls = []
    StreamYDL.info = {
        "url": "https://example.invalid/audio", "format_id": "140", "duration": 187,
        "formats": [{"vcodec": "avc1.640028", "acodec": "none", "ext": "mp4",
                     "protocol": "https", "height": 720, "fps": 30, "tbr": 900,
                     "url": "https://example.invalid/720"}],
    }  # fmt: skip
    monkeypatch.setattr(youtube, "_make_ydl", StreamYDL)
    monkeypatch.setattr(youtube, "_recent", {})
    # One after the other: the second is answered from the first's look-up.
    assert youtube.stream("abcdefghijk").url == "https://example.invalid/audio"
    assert [q.height for q in youtube.video("abcdefghijk").qualities] == [720]
    assert len(StreamYDL.calls) == 1
    # An address that stopped working is asked for again.
    youtube.video("abcdefghijk", fresh=True)
    assert len(StreamYDL.calls) == 2
    # Another video is another request.
    youtube.stream("lmnopqrstuv")
    assert len(StreamYDL.calls) == 3

    # Both at once: the one that comes second waits for the first's answer.
    monkeypatch.setattr(youtube, "_recent", {})
    StreamYDL.calls = []
    started, go_on = threading.Event(), threading.Event()
    asked: list[str] = []

    def slow(video_id: str, *, first: bool = False) -> dict[str, Any]:
        asked.append(video_id)
        started.set()
        assert go_on.wait(10)
        return dict(StreamYDL.info)  # type: ignore[arg-type]

    monkeypatch.setattr(youtube, "_look_up", slow)
    answers: list[Any] = []
    first = threading.Thread(target=lambda: answers.append(youtube.stream("abcdefghijk")))
    first.start()
    assert started.wait(10)
    second = threading.Thread(target=lambda: answers.append(youtube.video("abcdefghijk")))
    second.start()
    go_on.set()
    first.join(10)
    second.join(10)
    assert asked == ["abcdefghijk"] and len(answers) == 2

    # A look-up that fails, fails for both, and the next one asks again.
    def refused(video_id: str, *, first: bool = False) -> dict[str, Any]:
        asked.append(video_id)
        raise DownloadError("no")

    monkeypatch.setattr(youtube, "_look_up", refused)
    with pytest.raises(DownloadError):
        youtube.stream("lmnopqrstuv")
    with pytest.raises(DownloadError):
        youtube.stream("lmnopqrstuv")
    assert asked == ["abcdefghijk", "lmnopqrstuv", "lmnopqrstuv"]


# What yt-dlp says when YouTube refuses this internet connection.
NOT_A_BOT = "ERROR: [youtube] abcdefghijk: Sign in to confirm you're not a bot. Use --cookies"
ANSWER = {"url": "https://example.invalid/audio", "format_id": "140", "duration": 187}


@pytest.fixture
def asked(
    fake_ydl: Callable[[str | None], None], monkeypatch: pytest.MonkeyPatch
) -> list[tuple[str, bool]]:
    """The requests made to play something, with yt-dlp stood in for."""
    StreamYDL.calls = []
    monkeypatch.setattr(youtube, "_make_ydl", StreamYDL)
    monkeypatch.setattr(youtube, "_recent", {})
    return StreamYDL.calls


def later(monkeypatch: pytest.MonkeyPatch, seconds: float) -> None:
    now = time.monotonic() + seconds
    monkeypatch.setattr(youtube.time, "monotonic", lambda: now)


def test_a_refused_play_is_remembered_for_ten_minutes(
    asked: list[tuple[str, bool]], monkeypatch: pytest.MonkeyPatch
) -> None:
    """The owner, 2026-12-23: four songs clicked, each refused, each a fresh request."""
    StreamYDL.info = yt_dlp.utils.DownloadError(NOT_A_BOT)
    with pytest.raises(YouTubeRefusedError) as first:
        youtube.stream("abcdefghijk")
    assert len(asked) == 1
    # It's about playing, and says it isn't the song: the queue's words are its own.
    assert "isn't giving out songs to play" in first.value.message
    assert "not this song" in first.value.message and "downloads" not in first.value.message
    StreamYDL.info = dict(ANSWER)  # (what it would say is never heard)
    for again in (
        lambda: youtube.stream("abcdefghijk"),
        lambda: youtube.stream("lmnopqrstuv"),
        lambda: youtube.stream("lmnopqrstuv", fresh=True),
        lambda: youtube.video("lmnopqrstuv"),
        lambda: youtube.sources("lmnopqrstuv"),
    ):
        with pytest.raises(YouTubeRefusedError) as told:
            again()
        assert told.value.message == first.value.message
    assert len(asked) == 1
    later(monkeypatch, 599)
    with pytest.raises(YouTubeRefusedError):
        youtube.stream("lmnopqrstuv")
    later(monkeypatch, 601)
    assert youtube.stream("lmnopqrstuv").url == ANSWER["url"]
    assert len(asked) == 2


def test_an_answer_that_comes_through_ends_the_refusal(
    asked: list[tuple[str, bool]], dest: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def refuse() -> None:
        StreamYDL.info = yt_dlp.utils.DownloadError(NOT_A_BOT)
        with pytest.raises(YouTubeRefusedError):
            youtube.stream("abcdefghijk", fresh=True)

    refuse()
    later(monkeypatch, 601)
    StreamYDL.info = dict(ANSWER)
    youtube.stream("abcdefghijk")
    assert youtube._refused_at is None
    # "It's a private video" is an answer too: the connection isn't refused.
    refuse()
    with youtube.own_requests():
        StreamYDL.info = yt_dlp.utils.DownloadError("Private video")
        with pytest.raises(VideoUnavailableError):
            youtube.sources("lmnopqrstuv")
    StreamYDL.info = dict(ANSWER)
    youtube.stream("lmnopqrstuv")
    # And so is a song the queue has downloaded meanwhile.
    refuse()
    monkeypatch.setattr(youtube, "_make_ydl", lambda opts: FakeYoutubeDL(opts, None))
    youtube.download_audio(VIDEO, dest)
    monkeypatch.setattr(youtube, "_make_ydl", StreamYDL)
    StreamYDL.info = dict(ANSWER)
    youtube.stream("abcdefghijk", fresh=True)


def test_a_song_already_looked_up_plays_on_and_soundcloud_isnt_touched(
    asked: list[tuple[str, bool]],
) -> None:
    StreamYDL.info = dict(ANSWER)
    youtube.stream("abcdefghijk")
    StreamYDL.info = yt_dlp.utils.DownloadError(NOT_A_BOT)
    with pytest.raises(YouTubeRefusedError):
        youtube.stream("lmnopqrstuv")
    assert youtube.stream("abcdefghijk").url == ANSWER["url"]  # its answer is still good
    assert len(asked) == 2
    StreamYDL.info = {"url": "https://example.invalid/track.mp3", "duration": 60}
    assert youtube.stream("sc:123456").url == "https://example.invalid/track.mp3"
    assert len(asked) == 3
    with pytest.raises(YouTubeRefusedError):  # SoundCloud's answer isn't YouTube's
        youtube.stream("lmnopqrstuv")
    assert len(asked) == 3


def test_a_play_waiting_its_turn_as_another_is_refused_isnt_sent(
    asked: list[tuple[str, bool]],
) -> None:
    StreamYDL.info = dict(ANSWER)

    class Refused(RateLimiter):
        def wait(self, *, first: bool = False) -> None:
            super().wait(first=first)
            youtube._refused_now()  # the one before it in the line, just now

    youtube._LIMITER = Refused(0, 0, sleep=lambda s: None)
    with pytest.raises(YouTubeRefusedError, match="songs to play"):
        youtube.stream("abcdefghijk")
    assert asked == []


def test_the_queue_makes_its_own_requests_and_keeps_its_words(
    asked: list[tuple[str, bool]], dest: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    StreamYDL.info = yt_dlp.utils.DownloadError(NOT_A_BOT)
    with pytest.raises(YouTubeRefusedError):
        youtube.stream("abcdefghijk")
    paused = "so downloads are paused. They carry on by themselves later; nothing is lost."
    with youtube.own_requests(), pytest.raises(YouTubeRefusedError, match=paused):
        youtube.sources("lmnopqrstuv")
    assert len(asked) == 2
    monkeypatch.setattr(youtube, "_make_ydl", lambda opts: FakeYoutubeDL(opts, NOT_A_BOT))
    with pytest.raises(YouTubeRefusedError, match=paused):
        youtube.download_audio(VIDEO, dest)
    assert len(FakeYoutubeDL.calls) == 1


def test_video_lists_the_pictures_the_app_can_show(
    fake_ydl: Callable[[str | None], None], monkeypatch: pytest.MonkeyPatch
) -> None:
    def picture(format_id: str, height: int, **more: Any) -> dict[str, Any]:
        return {"format_id": format_id, "ext": "mp4", "protocol": "https", "acodec": "none",
                "vcodec": "avc1.640028", "height": height, "fps": 24, "tbr": 1000.0,
                "url": f"https://example.invalid/{format_id}", **more}  # fmt: skip

    StreamYDL.calls = []
    StreamYDL.info = {
        "url": "https://example.invalid/audio", "format_id": "140", "duration": 245,
        "http_headers": {"User-Agent": "x"},
        "formats": [
            {"format_id": "140", "ext": "m4a", "protocol": "https", "vcodec": "none",
             "acodec": "mp4a.40.2", "url": "https://example.invalid/audio"},
            picture("160", 144),
            picture("137", 1080),
            picture("137-low", 1080, tbr=500.0),  # the same size, a thinner copy
            picture("299", 1080, fps=60),
            picture("136", 720),
            picture("18", 360, acodec="mp4a.40.2"),  # picture and sound in one: not used
            picture("270", 1080, protocol="m3u8_native"),
            picture("248", 1080, ext="webm", vcodec="vp9"),
            picture("399", 1080, vcodec="av01.0.08M.0"),
            picture("313", 2160, ext="webm", vcodec="vp9"),  # 4K is never H.264
            picture("bad", 480, url=None),
        ],
    }  # fmt: skip
    monkeypatch.setattr(youtube, "_make_ydl", StreamYDL)
    monkeypatch.setattr(youtube, "_recent", {})
    found = youtube.video("abcdefghijk")
    assert found.video_id == "abcdefghijk"
    assert found.audio == youtube.Stream(
        "https://example.invalid/audio", {"User-Agent": "x"}, 245.0
    )
    assert [(q.label, q.url.rsplit("/", 1)[1]) for q in found.qualities] == [
        ("1080p60", "299"), ("1080p", "137"), ("720p", "136"), ("144p", "160"),
    ]  # fmt: skip
    assert StreamYDL.calls == [("https://www.youtube.com/watch?v=abcdefghijk", False)]

    # A size goes by both its sides: a wide film's 1080p is 1920 across, an upright one's is
    # 1920 down, and an old video's H.264 1440p isn't listed however few lines it has.
    def heights(*pictures: dict[str, Any], **more: Any) -> list[int]:
        StreamYDL.info = {"url": "https://example.invalid/audio", "format_id": "140",
                          "duration": 245, "formats": list(pictures), **more}  # fmt: skip
        return [q.height for q in youtube.video("abcdefghijk", fresh=True).qualities]

    wide = (picture("264", 1066, width=2560), picture("137", 800, width=1920),
            picture("136", 534, width=1280))  # fmt: skip
    assert heights(*wide) == [800, 534]
    upright = (picture("264", 2560, width=1440), picture("137", 1920, width=1080),
               picture("136", 1280, width=720))  # fmt: skip
    assert heights(*upright) == [1920, 1280]
    # A long video's, which come as segments, the same.
    long = [dict(p, protocol="m3u8_native", ext="mp4") for p in wide]
    sound = {"format_id": "234", "protocol": "m3u8_native", "vcodec": "none",
             "acodec": "mp4a.40.2", "url": "https://example.invalid/234"}  # fmt: skip
    assert heights(*long, sound, duration=900) == [800, 534]

    StreamYDL.info = {"url": "https://example.invalid/audio", "format_id": "140"}
    assert youtube.video("abcdefghijk", fresh=True).qualities == ()
    with pytest.raises(YouTubeError):
        youtube.video("not an id")
    StreamYDL.info = None
    with pytest.raises(DownloadError):
        youtube.video("abcdefghijk", fresh=True)


# ---- download_video: a video saved whole (v0.2) ----------------------------------------


class VideoYDL(FakeYoutubeDL):
    """yt-dlp fetching a picture and a sound and leaving one joined `<id>.mp4`."""

    def extract_info(self, url: str, download: bool = True) -> dict[str, Any]:
        FakeYoutubeDL.calls.append(self.opts)
        if self.error:
            raise yt_dlp.utils.DownloadError(self.error)
        video_id = url.rsplit("v=", 1)[1]
        final = Path(self.opts["paths"]["home"]) / f"{video_id}.mp4"
        final.write_bytes(b"\0" * 9000)
        for hook in self.opts["progress_hooks"]:
            hook({"status": "finished", "downloaded_bytes": 9000, "total_bytes": 9000})
        return {"id": video_id, "format_id": "136+140", "ext": "mp4",
                "requested_downloads": [{"filepath": str(final)}]}  # fmt: skip


def test_download_video_asks_for_one_picture_size_joined_to_format_140(
    fake_ydl: Callable[..., None], dest: Path, lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(youtube, "_make_ydl", lambda opts: VideoYDL(opts))
    before = youtube.limiter().requests
    path, info = youtube.download_video(VIDEO, dest, height=720)
    assert path == (dest / f"{VIDEO}.mp4").resolve()
    assert info["format_id"] == "136+140"
    assert youtube.limiter().requests == before + 1
    written = [p for p in lib.root.rglob("*") if p.is_file() and lib.paths.staging in p.parents]
    assert written == [path]  # nowhere but the staging folder

    opts = FakeYoutubeDL.calls[0]
    # H.264 in MP4, served whole, at exactly this height; never a "best available".
    assert opts["format"] == (
        "bestvideo[vcodec^=avc1][ext=mp4][protocol=https][height=720][fps<=?30]+140"
    )
    assert opts["merge_output_format"] == "mp4"
    assert opts["postprocessors"] == []  # joined by yt-dlp's own merger: no converting
    assert opts["paths"] == {"home": str(dest), "temp": str(dest)}
    assert opts["ffmpeg_location"].endswith("ffmpeg")

    youtube.download_video(VIDEO, dest, height=1080, fps=60)
    assert "[height=1080][fps>30]+140" in FakeYoutubeDL.calls[1]["format"]

    # A video kept outside the library: the largest H.264 picture up to that height.
    youtube.download_video(VIDEO, dest, height=1080, at_most=True)
    # With a dubbed video's original-language sound as the other way it may be named.
    picture = "bestvideo[vcodec^=avc1][ext=mp4][protocol=https][height<=1080][fps<=?30]"
    assert FakeYoutubeDL.calls[2]["format"] == (
        f"{picture}+140/{picture}+bestaudio[format_id^=140-][format_id!*=drc]"
    )
    # A wide picture by its own number of lines, exactly; above 1080 only an upright one.
    youtube.download_video(VIDEO, dest, height=804)
    assert "[protocol=https][height=804][fps<=?30]+140" in FakeYoutubeDL.calls[-1]["format"]
    youtube.download_video(VIDEO, dest, height=1920)
    assert "[height=1920][width<=?1080][fps<=?30]+140" in FakeYoutubeDL.calls[-1]["format"]


def test_download_video_refuses_what_it_cant_do(
    fake_ydl: Callable[..., None], dest: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    for height in (0, 49, True, "720", 1921):
        with pytest.raises(YouTubeError, match="picture height"):
            youtube.download_video(VIDEO, dest, height=height)  # type: ignore[arg-type]
    with pytest.raises(YouTubeError):
        youtube.download_video("not an id", dest, height=720)
    with pytest.raises(ValueError, match="_Staging"):
        youtube.download_video(VIDEO, tmp_path, height=720)
    monkeypatch.setattr(
        youtube, "_make_ydl",
        lambda opts: VideoYDL(opts, "ERROR: [youtube] x: Requested format is not available"),
    )  # fmt: skip
    with pytest.raises(FormatUnavailableError, match="720p picture"):
        youtube.download_video(VIDEO, dest, height=720)
    assert len(FakeYoutubeDL.calls) == 1  # asked once: nothing else is tried in its place


# ---- a video's captions and sound, for timing lyrics to it (v0.2) ------------------------


def captioned() -> dict[str, Any]:
    def formats(name: str) -> list[dict[str, str]]:
        return [{"ext": "vtt", "url": f"https://example.invalid/{name}.vtt"},
                {"ext": "json3", "url": f"https://example.invalid/{name}.json3"}]  # fmt: skip

    return {
        "url": "https://example.invalid/audio?clen=20000000&x=1", "format_id": "140",
        "duration": 187, "http_headers": {"User-Agent": "x"},
        "subtitles": {
            "fr": formats("fr"), "en-nP7-2PuUl7o": formats("en"), "es-419": formats("es"),
            "pt-BR": formats("pt"), "live_chat": formats("chat"),
            "de": [{"ext": "vtt", "url": "https://example.invalid/de.vtt"}],  # no json3
        },
        "automatic_captions": {
            "en-orig": formats("auto"), "en": formats("auto-en"), "fr": formats("auto-fr"),
            "ja": [{"ext": "vtt", "protocol": "m3u8_native", "url": "https://example.invalid/x"}],
        },
    }  # fmt: skip


def test_sources_lists_the_sound_and_the_captions_worth_trying(
    fake_ydl: Callable[[str | None], None], monkeypatch: pytest.MonkeyPatch
) -> None:
    StreamYDL.calls = []
    StreamYDL.info = captioned()
    monkeypatch.setattr(youtube, "_make_ydl", StreamYDL)
    monkeypatch.setattr(youtube, "_recent", {})
    found = youtube.sources("abcdefghijk")
    assert found.audio is not None and found.audio.duration_s == 187.0
    # The uploader's own first, English before the rest, three at most; then YouTube's
    # speech recognition (the "-orig" track, not its translations).
    assert [(t.kind, t.language) for t in found.captions] == [
        ("manual", "en-nP7-2PuUl7o"), ("manual", "fr"), ("manual", "es-419"),
        ("automatic", "en-orig"),
    ]  # fmt: skip
    assert found.captions[0].url == "https://example.invalid/en.json3"
    # Asked about a moment ago (the app is playing it): YouTube isn't asked again…
    assert youtube.sources("abcdefghijk") == found and len(StreamYDL.calls) == 1
    # … nor for an address to play from, unless the one given has stopped working.
    youtube.stream("abcdefghijk")
    assert len(StreamYDL.calls) == 1
    youtube.stream("abcdefghijk", fresh=True)
    assert len(StreamYDL.calls) == 2

    StreamYDL.info = {"format_id": "251", "url": "https://example.invalid/opus"}
    bare = youtube.sources("lmnopqrstuv")
    assert bare.audio is None and bare.captions == ()


class FakeResponse:
    def __init__(self, status: int, content: bytes = b"") -> None:
        self.status_code, self.content = status, content

    def json(self) -> Any:
        import json

        return json.loads(self.content)

    def raise_for_status(self) -> None:
        import requests

        raise requests.exceptions.HTTPError(f"HTTP {self.status_code}")


def test_fetch_audio_asks_in_ranges_and_keeps_nothing(
    fake_ydl: Callable[[str | None], None], monkeypatch: pytest.MonkeyPatch, lib: Library
) -> None:
    import requests

    asked: list[str] = []

    def get(url: str, **kw: Any) -> FakeResponse:
        asked.append(url)
        low, high = map(int, url.rsplit("&range=", 1)[1].split("-"))
        return FakeResponse(200, bytes(high - low + 1))

    monkeypatch.setattr(requests, "get", get)
    stream = youtube.Stream("https://example.invalid/a?clen=20000000&x=1", {"User-Agent": "x"}, 1.0)
    before = [p for p in lib.root.rglob("*") if p.is_file()]
    assert len(youtube.fetch_audio(stream)) == 20_000_000
    # Three pieces of at most 8 MB: one range of 13 MB was slowed to a crawl.
    assert [a.rsplit("&range=", 1)[1] for a in asked] == [
        "0-8388607", "8388608-16777215", "16777216-19999999",
    ]  # fmt: skip
    assert [p for p in lib.root.rglob("*") if p.is_file()] == before  # nothing written

    for bad in ("https://example.invalid/a?x=1", "https://example.invalid/a?clen=90000000"):
        with pytest.raises(DownloadError):
            youtube.fetch_audio(youtube.Stream(bad, {}, 1.0))
    monkeypatch.setattr(requests, "get", lambda url, **kw: FakeResponse(403))
    with pytest.raises(DownloadError, match="HTTP 403"):
        youtube.fetch_audio(stream)
    monkeypatch.setattr(requests, "get", lambda url, **kw: FakeResponse(200, b"short"))
    with pytest.raises(DownloadError):
        youtube.fetch_audio(stream)


def test_fetch_captions(
    fake_ydl: Callable[[str | None], None], monkeypatch: pytest.MonkeyPatch
) -> None:
    import requests

    track = youtube.CaptionTrack("manual", "en", "https://example.invalid/en.json3")
    monkeypatch.setattr(requests, "get", lambda url, **kw: FakeResponse(200, b'{"events": []}'))
    assert youtube.fetch_captions(track) == {"events": []}
    monkeypatch.setattr(requests, "get", lambda url, **kw: FakeResponse(200, b"<html>"))
    with pytest.raises(YouTubeError, match="couldn't be read"):
        youtube.fetch_captions(track)
    monkeypatch.setattr(requests, "get", lambda url, **kw: FakeResponse(404))
    with pytest.raises(YouTubeError, match="HTTP 404"):
        youtube.fetch_captions(track)
    big = b" " * (youtube.CAPTION_MAX_BYTES + 1)
    monkeypatch.setattr(requests, "get", lambda url, **kw: FakeResponse(200, big))
    with pytest.raises(YouTubeError, match="too large"):
        youtube.fetch_captions(track)


@pytest.mark.parametrize(
    ("said", "told"),
    [
        ("ERROR: [youtube:tab] x: This channel does not have a videos tab", "only short videos"),
        (
            "ERROR: The channel/playlist does not exist and the URL redirected",
            "isn't there any more",
        ),
        ("ERROR: Unable to download webpage", "Check the internet connection"),
    ],
)
def test_a_channel_with_nothing_to_list_says_why(
    monkeypatch: pytest.MonkeyPatch, said: str, told: str
) -> None:
    class Refuses:
        def __enter__(self) -> Refuses:
            return self

        def __exit__(self, *_: object) -> None: ...

        def extract_info(self, *_: object, **__: object) -> None:
            raise yt_dlp.utils.DownloadError(said)

        def sanitize_info(self, info: object) -> object:
            return info

    monkeypatch.delenv("MUSICORG_REPLAY_DIR", raising=False)
    monkeypatch.setattr(youtube, "_make_ydl", lambda opts: Refuses())
    monkeypatch.setattr(youtube, "_base_options", lambda **_: {"format": "140"})
    with pytest.raises(youtube.YouTubeError, match=told):
        youtube.channel_videos("UC" + "a" * 22)
