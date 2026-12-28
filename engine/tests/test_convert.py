"""Making a kept film one that phones and tablets play: what's decided for each kind of
file, and ffmpeg really doing it on small films made here."""

from __future__ import annotations

import dataclasses
import shutil
import subprocess
import sys
import threading
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pytest
from conftest import FakeTrash
from test_rpc import Capture, code, opened, out, result, root, server  # noqa: F401  (fixtures)

from musicorg import config, convert, fileops, rpc, tools, torrents
from musicorg.errors import UserError


def stream(kind: str, codec: str, index: int, **more: Any) -> dict[str, Any]:
    return {"codec_type": kind, "codec_name": codec, "index": index, **more}


def found(*streams: dict[str, Any], duration: str = "100.0") -> dict[str, Any]:
    return {"streams": list(streams), "format": {"duration": duration}}


def test_a_film_devices_already_play_is_left_alone() -> None:
    fine = found(stream("video", "h264", 0, pix_fmt="yuv420p"), stream("audio", "aac", 1))
    assert convert.plan("Film.mp4", fine) is None
    assert convert.plan("Film.MOV", fine) is None
    assert convert.plan("Film.m4v", found(stream("video", "hevc", 0), stream("audio", "aac", 1),
                                          stream("subtitle", "mov_text", 2))) is None  # fmt: skip


def test_the_right_picture_in_the_wrong_box_is_repacked_not_remade() -> None:
    wanted = convert.plan("Film.mkv", found(
        stream("video", "mjpeg", 0, disposition={"attached_pic": 1}),  # a cover, not the film
        stream("video", "h264", 1, pix_fmt="yuv420p"),
        stream("audio", "aac", 2, channels=2),
        stream("audio", "ac3", 3, channels=6),
        stream("audio", "dts", 4, channels=8),
        stream("subtitle", "subrip", 5),
        stream("subtitle", "hdmv_pgs_subtitle", 6),  # pictures: can't go in an MP4
    ))  # fmt: skip
    assert wanted is not None and not wanted.remakes_picture and wanted.duration_s == 100.0
    assert wanted.arguments == (
        "-map", "0:1", "-c:v", "copy",
        "-map", "0:2", "-c:a:0", "copy",
        "-map", "0:3", "-c:a:1", "aac", "-b:a:1", "384k",
        "-map", "0:4", "-c:a:2", "aac", "-b:a:2", "384k", "-ac:a:2", "6",
        "-map", "0:5", "-c:s", "mov_text",
        "-movflags", "+faststart",
    )  # fmt: skip
    h265 = convert.plan("Film.mkv", found(stream("video", "hevc", 0), stream("audio", "aac", 1)))
    assert h265 is not None and h265.arguments[:6] == (
        "-map",
        "0:0",
        "-c:v",
        "copy",
        "-tag:v",
        "hvc1",
    )
    # An MP4 whose sound isn't AAC is repacked too.
    assert convert.plan("Film.mp4", found(stream("video", "h264", 0), stream("audio", "ac3", 1)))


@pytest.mark.parametrize(
    "picture",
    [stream("video", "mpeg4", 0), stream("video", "vp9", 0), stream("video", "av1", 0),
     stream("video", "h264", 0, pix_fmt="yuv420p10le")],
)  # fmt: skip
def test_a_picture_devices_cant_play_is_made_again(picture: dict[str, Any]) -> None:
    wanted = convert.plan("Film.avi", found(picture, stream("audio", "mp3", 1, channels=2)))
    assert wanted is not None and wanted.remakes_picture
    assert wanted.arguments[:4] == ("-map", "0:0", "-c:v", "libx264")
    assert "192k" in wanted.arguments and wanted.about.startswith("making the picture again")


def test_h265_under_a_name_apples_players_dont_know_is_repacked() -> None:
    """2026-12-23: an MP4 whose H.265 calls itself `hev1` was said to play already."""

    def film(tag: str) -> dict[str, Any]:
        return found(stream("video", "hevc", 0, codec_tag_string=tag), stream("audio", "aac", 1))

    for name in ("Film.mp4", "Film.mov"):
        wanted = convert.plan(name, film("hev1"))
        assert wanted is not None and not wanted.remakes_picture
        assert wanted.arguments[:6] == ("-map", "0:0", "-c:v", "copy", "-tag:v", "hvc1")
        assert convert.plan(name, film("hvc1")) is None
    # Another kind of picture has no such name to put right.
    fine = found(stream("video", "h264", 0, codec_tag_string="avc3"), stream("audio", "aac", 1))
    assert convert.plan("Film.mp4", fine) is None


def test_subtitles_that_are_pictures_are_never_the_only_reason_and_are_told_of() -> None:
    """2026-12-29: a film that played everywhere was repacked only to lose them, and a film
    converted for another reason lost them with nothing said."""
    picture = stream("video", "h264", 0, pix_fmt="yuv420p")
    sound = stream("audio", "aac", 1)
    drawn = stream("subtitle", "hdmv_pgs_subtitle", 2)
    assert convert.plan("Film.mp4", found(picture, sound, drawn)) is None
    wanted = convert.plan("Film.mkv", found(picture, sound, drawn))
    assert wanted is not None and wanted.leaves_out_subtitles
    words = stream("subtitle", "subrip", 2)
    wanted = convert.plan("Film.mkv", found(picture, sound, words))
    assert wanted is not None and not wanted.leaves_out_subtitles


def test_a_picture_with_an_odd_side_is_made_an_even_one() -> None:
    """2026-12-29: ffmpeg refused it, in its own words, and it was never converted."""
    odd = convert.plan("A.webm", found(stream("video", "vp9", 0, width=853, height=480)))
    even = convert.plan("A.webm", found(stream("video", "vp9", 0, width=854, height=480)))
    assert odd is not None and even is not None
    assert "scale=trunc(iw/2)*2:trunc(ih/2)*2" in odd.arguments and "-vf" not in even.arguments


def test_a_copy_well_short_of_its_film_is_said_to_be() -> None:
    assert convert.stops_short(80, 100) and not convert.stops_short(91, 100)
    assert not convert.stops_short(0.5, 2)  # a clip of a moment
    assert not convert.stops_short(None, 100) and not convert.stops_short(5, None)


def test_a_file_with_no_picture_isnt_converted() -> None:
    with pytest.raises(convert.ConvertError):
        convert.plan("Sound.mka", found(stream("audio", "aac", 0)))


def test_what_ffmpeg_says_is_read_as_it_says_it(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-24: it was read once ffmpeg had finished. A film with many faults filled the
    pipe between the two, and each waited for the other, for good."""
    talks = (
        "import sys\n"
        "for n in range(20000): print('a fault in the film', n, file=sys.stderr)\n"
        "print('out_time_us=1000000', flush=True)\n"
        "sys.exit(int(sys.argv[1]))\n"
    )
    real, code = subprocess.Popen, "0"

    def popen(command: list[str], **more: Any) -> Any:
        return real([sys.executable, "-c", talks, code], **more)

    monkeypatch.setattr(convert.tools, "require", lambda name: Path(name))
    monkeypatch.setattr(convert.subprocess, "Popen", popen)
    wanted = convert.Plan((), True, 2.0)

    def run(heard: list[float]) -> None:
        # (Stopped after a while, so that a fault here fails and doesn't hang.)
        until = time.monotonic() + 30
        convert.run(tmp_path / "Film.mkv", tmp_path / "out.mp4", wanted, progress=heard.append,
                    should_stop=lambda: time.monotonic() > until)  # fmt: skip

    heard: list[float] = []
    thread = threading.Thread(target=run, args=(heard,), daemon=True)
    thread.start()
    thread.join(20)
    assert not thread.is_alive() and heard == [0.5, 1.0]
    code = "1"
    with pytest.raises(convert.ConvertError, match="a fault in the film 19999"):
        run([])


# ---- for real: small films made here by ffmpeg -------------------------------------------


def make(target: Path, picture: list[str], sound: list[str], subtitles: bool = False) -> Path:
    ffmpeg = str(tools.require("ffmpeg"))
    command = [ffmpeg, "-nostdin", "-y", "-v", "error",
               "-f", "lavfi", "-i", "testsrc=duration=2:size=160x120:rate=10",
               "-f", "lavfi", "-i", "sine=frequency=440:duration=2"]  # fmt: skip
    if subtitles:
        words = target.with_suffix(".srt")
        words.write_text("1\n00:00:00,000 --> 00:00:02,000\nHello\n", encoding="utf-8")
        command += ["-i", str(words)]
    command += ["-map", "0", "-map", "1", *(["-map", "2", "-c:s", "srt"] if subtitles else []),
                *picture, *sound, str(target)]  # fmt: skip
    subprocess.run(command, check=True, stdin=subprocess.DEVNULL)
    return target


def kinds(path: Path) -> list[tuple[str, str]]:
    return [(s["codec_type"], s["codec_name"]) for s in convert.streams_of(path)["streams"]]


def test_an_mkv_is_repacked_with_its_picture_untouched(tmp_path: Path) -> None:
    film = make(tmp_path / "film.mkv", ["-c:v", "libx264", "-pix_fmt", "yuv420p"],
                ["-c:a", "libmp3lame"], subtitles=True)  # fmt: skip
    wanted = convert.plan(film.name, convert.streams_of(film))
    assert wanted is not None and not wanted.remakes_picture
    heard: list[float] = []
    made = tmp_path / "made.mp4"
    convert.run(film, made, wanted, progress=heard.append)
    assert kinds(made) == [("video", "h264"), ("audio", "aac"), ("subtitle", "mov_text")]
    assert heard[-1] == 1.0 and all(0 <= step <= 1 for step in heard)
    # What was made needs nothing more.
    assert convert.plan(made.name, convert.streams_of(made)) is None

    def packets(path: Path) -> str:
        return subprocess.run(
            [str(tools.require("ffmpeg")), "-nostdin", "-v", "error", "-i", str(path),
             "-map", "0:v:0", "-c", "copy", "-f", "md5", "-"],
            capture_output=True, text=True, check=True,
        ).stdout  # fmt: skip

    assert packets(made) == packets(film)  # the very same picture, bit for bit


def test_hev1_becomes_hvc1_with_its_picture_untouched(tmp_path: Path) -> None:
    listed = subprocess.run([str(tools.require("ffmpeg")), "-hide_banner", "-encoders"],
                            capture_output=True, text=True, check=True).stdout  # fmt: skip
    if "libx265" not in listed:
        pytest.skip("this ffmpeg can't make H.265")
    film = make(tmp_path / "film.mp4", ["-c:v", "libx265", "-x265-params", "log-level=none",
                                        "-pix_fmt", "yuv420p", "-tag:v", "hev1"],
                ["-c:a", "aac"])  # fmt: skip
    wanted = convert.plan(film.name, convert.streams_of(film))
    assert wanted is not None and not wanted.remakes_picture
    made = tmp_path / "made.mp4"
    convert.run(film, made, wanted)
    pictures = [convert.streams_of(path)["streams"][0] for path in (film, made)]
    assert [p["codec_tag_string"] for p in pictures] == ["hev1", "hvc1"]
    assert pictures[0]["nb_frames"] == pictures[1]["nb_frames"]
    assert convert.plan(made.name, convert.streams_of(made)) is None

    def shown(path: Path) -> str:
        return subprocess.run(
            [str(tools.require("ffmpeg")), "-nostdin", "-v", "error", "-i", str(path),
             "-map", "0:v:0", "-f", "md5", "-"],
            capture_output=True, text=True, check=True,
        ).stdout  # fmt: skip

    assert shown(film) == shown(made)


def test_an_old_avi_is_made_again_as_h264(tmp_path: Path) -> None:
    film = make(tmp_path / "film.avi", ["-c:v", "mpeg4"], ["-c:a", "libmp3lame"])
    wanted = convert.plan(film.name, convert.streams_of(film))
    assert wanted is not None and wanted.remakes_picture
    made = tmp_path / "made.mp4"
    convert.run(film, made, wanted)
    assert kinds(made) == [("video", "h264"), ("audio", "aac")]


def test_a_stopped_or_failed_conversion_says_so(tmp_path: Path) -> None:
    film = make(tmp_path / "film.mkv", ["-c:v", "libx264", "-pix_fmt", "yuv420p"],
                ["-c:a", "libmp3lame"])  # fmt: skip
    wanted = convert.plan(film.name, convert.streams_of(film))
    assert wanted is not None
    with pytest.raises(convert.ConvertError, match="stopped"):
        convert.run(film, tmp_path / "made.mp4", wanted, should_stop=lambda: True)
    broken = tmp_path / "broken.mkv"
    broken.write_bytes(b"not a film")
    with pytest.raises(convert.ConvertError):
        convert.streams_of(broken)
    with pytest.raises(convert.ConvertError, match="couldn't be converted"):
        convert.run(broken, tmp_path / "made2.mp4", wanted)


class Handle:
    def __init__(self, size: int) -> None:
        self.size = size

    def is_valid(self) -> bool:
        return True

    def file_progress(self) -> list[int]:
        return [self.size]


def kept(tmp_path: Path, film: Path, *, convert_it: bool) -> Any:
    movies = tmp_path / "Movies"
    movies.mkdir(exist_ok=True)
    player = torrents.Player(film.parent.parent, movies=movies)
    joined = torrents._Joined(Handle(film.stat().st_size), "ab" * 20, 0, film.parent)
    joined.size, joined.path, joined.name = film.stat().st_size, film, film.name
    joined.keep_name, joined.convert, joined.playing = "The Film (1921)", convert_it, False
    player._joined[joined.info_hash] = joined
    player._save_kept(joined)
    return joined


def test_a_kept_film_is_converted_when_settings_say_so(tmp_path: Path) -> None:
    cache = tmp_path / "cache" / "torrents"
    cache.mkdir(parents=True)
    film = make(cache / "film.mkv", ["-c:v", "libx264", "-pix_fmt", "yuv420p"],
                ["-c:a", "libmp3lame"])  # fmt: skip
    joined = kept(tmp_path, film, convert_it=True)
    saved = tmp_path / "Movies" / "The Film (1921).mp4"
    assert joined.kept_path == str(saved) and joined.keep_note is None
    assert kinds(saved) == [("video", "h264"), ("audio", "aac")]
    # The converted copy is gone from the cache; the film as it arrived stays its day.
    assert sorted(p.name for p in cache.iterdir()) == ["film.mkv"]
    assert joined.converting is None and joined.saving is False

    # Not asked for: it's kept exactly as it arrived.
    as_it_was = kept(tmp_path, film, convert_it=False)
    assert as_it_was.kept_path == str(tmp_path / "Movies" / "The Film (1921).mkv")


def test_a_film_that_cant_be_converted_is_kept_as_it_arrived(tmp_path: Path) -> None:
    cache = tmp_path / "cache" / "torrents"
    cache.mkdir(parents=True)
    film = cache / "film.mkv"
    film.write_bytes(b"not really a film")
    joined = kept(tmp_path, film, convert_it=True)
    assert joined.kept_path == str(tmp_path / "Movies" / "The Film (1921).mkv")
    assert joined.keep_error is None and "left as it arrived" in (joined.keep_note or "")


def test_a_film_that_cant_be_read_to_its_end_isnt_called_converted(tmp_path: Path) -> None:
    """2026-12-29: ffmpeg wrote what it had read and said all was well."""
    film = make(tmp_path / "film.mkv", ["-c:v", "libx264", "-pix_fmt", "yuv420p"],
                ["-c:a", "ac3"])  # fmt: skip
    wanted = convert.plan(film.name, convert.streams_of(film))
    assert wanted is not None
    longer = dataclasses.replace(wanted, duration_s=60.0)  # what the whole of it was
    with pytest.raises(convert.ConvertError, match="couldn't be read to its end"):
        convert.run(film, tmp_path / "made.mp4", longer)


def test_a_recording_with_its_adverts_cut_out_is_converted(tmp_path: Path) -> None:
    """Its times jump where they were, and ffprobe counts the jump as part of its length."""
    parts = []
    for number, starts in enumerate(("0", "100")):
        part = tmp_path / f"{number}.ts"
        make(part, ["-c:v", "mpeg2video"], ["-c:a", "mp2", "-output_ts_offset", starts])
        parts.append(part.read_bytes())
    film = tmp_path / "A Recording.ts"
    film.write_bytes(b"".join(parts))
    wanted = convert.plan(film.name, convert.streams_of(film))
    assert wanted is not None and not wanted.says_its_length
    assert wanted.duration_s is not None and wanted.duration_s > 90
    convert.run(film, tmp_path / "made.mp4", wanted)
    assert (tmp_path / "made.mp4").stat().st_size > 0


# ---- a film that's already kept (2026-10-08) ------------------------------------------------


def until(done: Callable[[], Any], most: float = 120) -> None:
    ends = time.monotonic() + most
    while not done():
        assert time.monotonic() < ends, "it didn't happen"
        time.sleep(0.02)


def converted(converter: convert.Converter, film: Path, folders: list[Path], **more: Any) -> Any:
    """Start a conversion and wait for it to end: (what start said, how it ended)."""
    ended: list[dict[str, Any]] = []
    said = converter.start(
        film, folders, forbidden=more.get("forbidden", []), finished=ended.append
    )
    if said["needed"]:
        until(lambda: ended)
        assert converter.status()["converting"] is None
    return said, (ended[0] if ended else None)


def test_a_film_already_kept_gets_a_copy_beside_it(tmp_path: Path) -> None:
    movies, cache = tmp_path / "Movies", tmp_path / "cache"
    (movies / "Old Films").mkdir(parents=True)
    film = make(movies / "Old Films" / "The Film.mkv",
                ["-c:v", "libx264", "-pix_fmt", "yuv420p"], ["-c:a", "ac3"])  # fmt: skip
    before = film.read_bytes()
    converter = convert.Converter(cache)

    said, ended = converted(converter, film, [movies])
    assert said == {"needed": True, "remakes_picture": False}
    copy = movies / "Old Films" / "The Film.mp4"
    assert ended == {"path": str(film), "saved": str(copy)}
    assert converter.status()["last"] == ended
    assert kinds(copy) == [("video", "h264"), ("audio", "aac")]
    assert film.read_bytes() == before  # the film itself is only read
    assert list((cache / "torrents").iterdir()) == []  # nothing left in the cache

    # The copy plays everywhere: there's nothing to do to it, and nothing is done.
    assert converted(converter, copy, [movies]) == ({"needed": False, "remakes_picture": False},
                                                    None)  # fmt: skip
    # Again: the name is taken, so the next copy gets a number. Nothing is overwritten.
    _, again = converted(converter, film, [movies])
    assert again["saved"] == str(movies / "Old Films" / "The Film (2).mp4")


def test_the_room_is_looked_at_before_a_film_is_converted(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    movies = tmp_path / "Movies"
    movies.mkdir()
    film = make(movies / "The Film.mkv", ["-c:v", "libx264", "-pix_fmt", "yuv420p"],
                ["-c:a", "ac3"])  # fmt: skip
    usage = shutil.disk_usage(tmp_path)
    monkeypatch.setattr(tools.shutil, "disk_usage", lambda path: usage._replace(free=3))
    ran: list[Any] = []
    monkeypatch.setattr(convert, "run", lambda *args, **more: ran.append(args))
    _, ended = converted(convert.Converter(tmp_path / "cache"), film, [movies])
    assert "isn't room" in ended["error"] and ran == []
    assert [p.name for p in movies.iterdir()] == ["The Film.mkv"]


def test_a_film_repacked_on_its_own_disk_needs_room_for_two(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-29: one was looked for, and the second ran out of room an hour later."""
    cache, movies = tmp_path / "cache", tmp_path / "Movies"
    usage = shutil.disk_usage(tmp_path)
    monkeypatch.setattr(tools.shutil, "disk_usage", lambda path: usage._replace(free=15 * 10**9))
    repack = convert.Plan((), False, None)
    remake = convert.Plan((), True, None)
    with pytest.raises(convert.ConvertError, match="about 24.0 GB while it's done"):
        convert.look_at_room(12 * 10**9, repack, cache=cache, folder=movies)
    convert.look_at_room(7 * 10**9, repack, cache=cache, folder=movies)
    convert.look_at_room(12 * 10**9, remake, cache=cache, folder=movies)  # it may be far smaller
    with pytest.raises(convert.ConvertError):
        convert.look_at_room(16 * 10**9, remake, cache=cache, folder=movies)
    monkeypatch.setattr(tools, "disk_of", lambda folder: folder.name)  # each on a disk of its own
    convert.look_at_room(12 * 10**9, repack, cache=cache, folder=movies)


def test_only_a_film_in_the_kept_folders_is_converted(tmp_path: Path) -> None:
    movies, elsewhere = tmp_path / "Movies", tmp_path / "Elsewhere"
    movies.mkdir()
    elsewhere.mkdir()
    outside = make(elsewhere / "film.mkv", ["-c:v", "libx264", "-pix_fmt", "yuv420p"],
                   ["-c:a", "ac3"])  # fmt: skip
    converter = convert.Converter(tmp_path / "cache")
    for film in (outside, movies / "missing.mkv", movies):
        with pytest.raises(convert.ConvertError):
            converter.start(film, [movies], forbidden=[])
    try:
        (movies / "link.mkv").symlink_to(outside)
    except OSError:
        return  # Windows without the right to make links
    with pytest.raises(convert.ConvertError):
        converter.start(movies / "link.mkv", [movies], forbidden=[])
    assert sorted(p.name for p in elsewhere.iterdir()) == ["film.mkv"]


def test_a_film_that_cant_be_converted_says_why_and_leaves_nothing(tmp_path: Path) -> None:
    movies = tmp_path / "Movies"
    movies.mkdir()
    film = make(movies / "film.mkv", ["-c:v", "libx264", "-pix_fmt", "yuv420p"], ["-c:a", "ac3"])
    converter = convert.Converter(tmp_path / "cache")
    # Never inside a library, even if a folder there were chosen by mistake.
    said, ended = converted(converter, film, [movies], forbidden=[movies])
    assert said["needed"] and "saved" not in ended and ended["error"]
    assert sorted(p.name for p in movies.iterdir()) == ["film.mkv"]
    assert list((tmp_path / "cache" / "torrents").iterdir()) == []


# ---- one at a time, the rest in turn (2026-12-23) -------------------------------------------

MKV = {"streams": [stream("video", "vp9", 0), stream("audio", "aac", 1)],
       "format": {"duration": "100.0"}}  # fmt: skip


class Ffmpeg:
    """Stands in for `convert.run`: each film is "converted" when the test says so."""

    def __init__(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self.started: list[str] = []
        self.go = threading.Semaphore(0)
        monkeypatch.setattr(convert, "run", self.run)
        monkeypatch.setattr(convert, "streams_of", lambda path: MKV)

    def run(self, source: Path, target: Path, wanted: convert.Plan, *,
            progress: Any, should_stop: Callable[[], bool]) -> None:  # fmt: skip
        self.started.append(source.name)
        progress(0.25)
        while not self.go.acquire(timeout=0.02):
            if should_stop():
                raise convert.ConvertError("Converting was stopped.")
        target.write_bytes(b"converted")


@pytest.fixture
def films(monkeypatch: pytest.MonkeyPatch) -> list[Path]:
    folder = config.media_folders()["movies"]
    folder.mkdir(parents=True, exist_ok=True)
    made = [folder / f"Film {n}.mkv" for n in range(1, 5)]
    for film in made:
        film.write_bytes(b"a made-up film")
    return made


def test_films_are_converted_in_the_order_they_were_asked_for(
    films: list[Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    """A second film was refused until the first had ended: five films were five visits."""
    ffmpeg, ended = Ffmpeg(monkeypatch), []
    converter = convert.Converter(config.app_dirs().cache)

    def ask(film: Path) -> dict[str, Any]:
        return converter.start(film, [film.parent], forbidden=[], finished=ended.append)

    first, second, third, _ = films
    assert not converter.busy()
    assert ask(first) == {"needed": True, "remakes_picture": True}
    until(lambda: ffmpeg.started == [first.name])
    assert ask(second) == {"needed": True, "remakes_picture": True, "waiting": True}
    assert ask(third)["waiting"] is True
    # Asked for again: the same one, not a second.
    assert ask(first) == {"needed": True, "remakes_picture": True}
    assert ask(second)["waiting"] is True
    until(lambda: converter.status()["converting"]["progress"] == 0.25)
    assert converter.status() == {
        "converting": {"path": str(first), "progress": 0.25, "remakes_picture": True},
        "waiting": [str(second), str(third)], "last": None,
    }  # fmt: skip
    assert converter.busy()

    second.unlink()  # gone by its turn: said, and the next one goes on
    ffmpeg.go.release()
    until(lambda: ffmpeg.started == [first.name, third.name])
    assert [(Path(one["path"]).name, one.get("error")) for one in ended] == [
        (first.name, None), (second.name, "It isn't there any more, so it wasn't converted."),
    ]  # fmt: skip
    assert converter.status()["last"] == ended[-1]
    ffmpeg.go.release()
    until(lambda: len(ended) == 3)
    assert ended[-1] == {"path": str(third), "saved": str(third.with_suffix(".mp4"))}
    assert converter.status() == {"converting": None, "waiting": [], "last": ended[-1]}
    assert not converter.busy()
    # And once it's all done, another begins at once.
    assert "waiting" not in ask(films[3])
    ffmpeg.go.release()
    until(lambda: len(ended) == 4)


def test_a_conversion_can_be_stopped(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
    films: list[Path],
    fake_trash: FakeTrash,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    ffmpeg = Ffmpeg(monkeypatch)
    folder = films[0].parent

    def told() -> list[dict[str, Any]]:
        return out.notes("media.converted")

    nothing = {"converting": None, "waiting": [], "last": None}
    assert result(opened, "media.stop_converting", path=str(films[0])) == nothing
    for film in films:
        result(opened, "media.convert", path=str(film))
    until(lambda: ffmpeg.started == [films[0].name])
    # One that's waiting leaves the list, and the one under way goes on.
    said = result(opened, "media.stop_converting", path=str(films[1]))
    assert said["waiting"] == [str(films[2]), str(films[3])]
    assert said["converting"]["path"] == str(films[0])
    assert told() == [{"path": str(films[1]), "stopped": True}]
    # The one under way: stopped, nothing half-made kept, and the next one's turn.
    result(opened, "media.stop_converting", path=str(films[0]))
    until(lambda: ffmpeg.started == [films[0].name, films[2].name])
    assert told()[1:] == [{"path": str(films[0]), "stopped": True}]
    assert sorted(p.name for p in folder.iterdir()) == [film.name for film in films]
    assert result(opened, "media.converting")["last"] == told()[-1]

    # Under way, a film can't be moved or put in the Trash; waiting, it can, and isn't
    # converted any more.
    for method, more in (("media.trash", {}), ("media.move", {"to": "series"})):
        assert code(opened, method, path=str(films[2]), **more) == rpc.USER_ERROR
    result(opened, "media.trash", path=str(films[3]))
    assert result(opened, "media.converting")["waiting"] == []
    assert told()[-1] == {"path": str(films[3]), "stopped": True}
    # One that's neither: nothing happens.
    result(opened, "media.stop_converting", path=str(films[3]))
    ffmpeg.go.release()
    until(lambda: len(told()) == 4)
    assert told()[-1] == {"path": str(films[2]), "saved": str(films[2].with_suffix(".mp4"))}
    assert code(opened, "media.stop_converting") == rpc.INVALID_PARAMS


def test_a_refused_move_or_trash_changes_nothing(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
    films: list[Path],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """2026-12-24: the film lost its turn, and was noted as gone, before the move was tried."""
    ffmpeg = Ffmpeg(monkeypatch)
    for film in films[:2]:
        result(opened, "media.convert", path=str(film))
    until(lambda: ffmpeg.started == [films[0].name])

    def refused(*_: Any, **__: Any) -> Path:
        raise UserError("The Trash can't be used just now.")

    monkeypatch.setattr(fileops, "trash_media", refused)
    monkeypatch.setattr(fileops, "move_media", refused)
    for method, more in (("media.trash", {}), ("media.move", {"to": "series"})):
        for film in (films[1], films[0].with_name("Never Was (1999).mkv")):
            assert code(opened, method, path=str(film), **more) == rpc.USER_ERROR
    assert result(opened, "media.converting")["waiting"] == [str(films[1])]
    assert out.notes("media.converted") == [] and config.load_film_places() == []
    ffmpeg.go.release(2)
    until(lambda: len(out.notes("media.converted")) == 2)


def test_a_film_whose_turn_comes_as_it_is_moved_isnt_converted(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
    films: list[Path],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    ffmpeg, real = Ffmpeg(monkeypatch), fileops.move_media
    for film in films[:2]:
        result(opened, "media.convert", path=str(film))
    until(lambda: ffmpeg.started == [films[0].name])

    def slowly(*given: Any, **more: Any) -> Path:
        ffmpeg.go.release()  # the one before it ends while this one's on its way
        until(lambda: ffmpeg.started == [films[0].name, films[1].name])
        return real(*given, **more)

    monkeypatch.setattr(fileops, "move_media", slowly)
    result(opened, "media.move", path=str(films[1]), to="series")
    until(lambda: len(out.notes("media.converted")) == 2)
    assert out.notes("media.converted")[-1] == {"path": str(films[1]), "stopped": True}
    assert not films[1].with_suffix(".mp4").exists()


def test_a_conversion_stopped_as_its_copy_is_kept_leaves_nothing(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
    films: list[Path],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """2026-12-24: the last step, a big film copied into the Movies folder for minutes, went on
    to its end though the owner had stopped it."""
    ffmpeg, real = Ffmpeg(monkeypatch), fileops.keep_media
    folder = films[0].parent

    def stopped_at_the_start(*given: Any, **more: Any) -> Path:
        result(opened, "media.stop_converting", path=str(films[0]))
        return real(*given, **more)

    monkeypatch.setattr(fileops, "keep_media", stopped_at_the_start)
    result(opened, "media.convert", path=str(films[0]))
    ffmpeg.go.release()
    until(lambda: len(out.notes("media.converted")) == 1)
    assert out.notes("media.converted") == [{"path": str(films[0]), "stopped": True}]
    assert sorted(p.name for p in folder.iterdir()) == [film.name for film in films]


def test_the_engine_stopping_lets_the_waiting_go_and_says_nothing(
    films: list[Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    ffmpeg, ended = Ffmpeg(monkeypatch), []
    converter = convert.Converter(config.app_dirs().cache)
    for film in films[:2]:
        converter.start(film, [film.parent], forbidden=[], finished=ended.append)
    until(lambda: ffmpeg.started == [films[0].name])
    converter.stop()
    assert ffmpeg.started == [films[0].name] and ended == [] and not converter.busy()
    with pytest.raises(convert.ConvertError):
        converter.start(films[2], [films[2].parent], forbidden=[])


def test_the_real_converter_stops_when_asked(tmp_path: Path) -> None:
    movies = tmp_path / "Movies"
    movies.mkdir()
    # Two minutes of picture to make again: far longer than the test waits.
    film = movies / "long.avi"
    subprocess.run([str(tools.require("ffmpeg")), "-nostdin", "-y", "-v", "error", "-f", "lavfi",
                    "-i", "testsrc=duration=120:size=640x480:rate=25", "-c:v", "mpeg4",
                    "-q:v", "9", str(film)], check=True, stdin=subprocess.DEVNULL)  # fmt: skip
    converter, ended = convert.Converter(tmp_path / "cache"), []
    assert converter.start(film, [movies], forbidden=[], finished=ended.append)["remakes_picture"]
    until(lambda: (converter.status()["converting"] or {}).get("progress", 0) > 0)
    assert converter.stop_converting(film)
    until(lambda: ended, most=30)
    assert ended == [{"path": str(film), "stopped": True}]
    assert [p.name for p in movies.iterdir()] == [film.name]
    assert list((tmp_path / "cache" / "torrents").iterdir()) == []


def test_ffmpeg_runs_at_a_low_priority(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """2026-12-23: making a picture again took the whole processor from the film being
    watched."""
    started: list[tuple[list[str], dict[str, Any]]] = []
    real = subprocess.Popen

    def popen(command: list[str], **more: Any) -> Any:
        started.append((command, more))
        return real(command, **more)

    film = make(tmp_path / "film.mkv", ["-c:v", "libx264", "-pix_fmt", "yuv420p"], ["-c:a", "ac3"])
    wanted = convert.plan(film.name, convert.streams_of(film))
    assert wanted is not None
    monkeypatch.setattr(convert.subprocess, "Popen", popen)
    convert.run(film, tmp_path / "made.mp4", wanted)
    ((command, more),) = started
    if sys.platform == "win32":
        assert more["creationflags"] == subprocess.BELOW_NORMAL_PRIORITY_CLASS
    else:
        assert command[:3] == [convert.NICE, "-n", "10"] and "ffmpeg" in Path(command[3]).name
        # One without it still converts.
        monkeypatch.setattr(convert, "NICE", str(tmp_path / "no-such-program"))
        convert.run(film, tmp_path / "again.mp4", wanted)
        assert "ffmpeg" in Path(started[1][0][0]).name
    assert kinds(tmp_path / "made.mp4") == [("video", "h264"), ("audio", "aac")]
