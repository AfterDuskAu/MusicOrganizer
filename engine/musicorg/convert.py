"""Making a kept film one that phones and tablets play (the owner, 2026-10-08).

A film from a torrent arrives as whatever its maker chose: often MKV, sometimes AVI,
with sound in AC-3 or DTS. An iPhone, an iPad and most Android phones and tablets all
play one thing for certain: **an MP4 file with H.264 (or H.265) picture and AAC sound**.
With Settings → Downloads → "Convert kept films for phones and tablets" on, a film is
made into that before it's put in the Movies folder.

As little as possible is changed, because changing a picture costs time and quality:

- **Already that kind of file:** nothing is done.
- **Right picture, wrong box or sound** (most MKVs, and an MP4 whose H.265 goes by the name
  Apple's players don't know): the picture is copied exactly as it is, into an MP4. Sound
  that's already AAC is copied too; other sound is made AAC. This takes a minute or two and
  the picture loses nothing.
- **A picture those devices can't play** (an old AVI's Xvid, VP9, AV1, 10-bit H.264): it
  is made again as H.264. This is slow (it can take as long as the film) and loses a
  little quality, which can't be helped.
- **Subtitles** that are text come along. Ones that are pictures (from a Blu-ray or DVD)
  can't be put in an MP4 and are left out.

ffmpeg does the work and writes one file, the one this module names, in the films'
cache folder; `fileops.keep_media` then copies it to the Movies folder like any kept
film. Nothing here touches a library.

**A film that's already kept** (2026-10-08) can be converted too, from the app's lists
(`Converter`): the copy is made the same way and put beside the film as an MP4, under a
name that isn't taken. The film itself is only read, and is left where it is: the owner
deletes it when they've seen the copy plays. One film is converted at a time and the rest
wait their turn, and any of them can be stopped (2026-12-23).

ffmpeg runs at a low priority (2026-12-23): making a picture again takes all the processor
there is, for an hour or more, so it takes what's left over from the film being watched.
"""

from __future__ import annotations

import hashlib
import json
import logging
import os
import subprocess
import sys
import threading
import unicodedata
from collections import deque
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from musicorg import tools
from musicorg.errors import UserError

log = logging.getLogger(__name__)

DEVICE_BOXES = frozenset({".mp4", ".m4v", ".mov"})
DEVICE_PICTURES = frozenset({"h264", "hevc"})
DEVICE_PIXELS = frozenset({"yuv420p", "yuvj420p"})  # 8-bit; 10-bit H.264 plays on almost nothing
DEVICE_SOUND = frozenset({"aac"})
TEXT_SUBTITLES = frozenset({"subrip", "srt", "ass", "ssa", "mov_text", "webvtt", "text"})
PROBE_TIMEOUT_S = 60
ENDING = ".mp4"
LEAST_OF_IT = 0.9  # what's made must be this much of the film's length (as `fetch`'s)
# The kinds of file that say in themselves how long they are (ffprobe's names for them). Of the
# rest, a TV recording among them, ffprobe reckons it from the first time in it to the last: one
# with its adverts cut out counts those too, and was read to its end long before (2026-12-29).
SAYS_ITS_LENGTH = frozenset({"mov", "mp4", "matroska", "webm", "avi", "asf"})
# Said of a film converted without subtitles it had (2026-12-29: they went without a word,
# and the film as it came is let go of).
LEFT_OUT = (
    "Its subtitles are pictures, which phones and tablets can't show, so they were left out. "
    "To keep films just as they come, switch the conversion off in Settings → Plugins → Downloads."
)
NICE = "/usr/bin/nice"  # macOS and Linux: runs a program at a lower priority


class ConvertError(UserError):
    """A film couldn't be converted. The message is for the owner."""


@dataclass(frozen=True)
class Plan:
    """What has to be done to one film, as ffmpeg is told it."""

    arguments: tuple[str, ...]  # between the input and the output
    remakes_picture: bool  # the slow kind
    duration_s: float | None
    leaves_out_subtitles: bool = False  # ones that are pictures (`LEFT_OUT`)
    says_its_length: bool = True  # and `duration_s` isn't a reckoning (`SAYS_ITS_LENGTH`)

    @property
    def about(self) -> str:
        return "making the picture again as H.264" if self.remakes_picture else "repacking"


def streams_of(path: Path) -> dict[str, Any]:
    """What's in a video file, from ffprobe: its `streams` and `format`."""
    command = [
        str(tools.require("ffprobe")), "-v", "error", "-show_format", "-show_streams",
        "-of", "json", str(path),
    ]  # fmt: skip
    try:
        result = subprocess.run(
            command, capture_output=True, text=True, encoding="utf-8", errors="replace",
            stdin=subprocess.DEVNULL, timeout=PROBE_TIMEOUT_S, check=False,
        )  # fmt: skip
        found = json.loads(result.stdout) if result.returncode == 0 else None
    except (OSError, subprocess.TimeoutExpired, ValueError) as exc:
        raise ConvertError(f"{path.name} couldn't be read to convert it: {exc}") from exc
    if not isinstance(found, dict):
        raise ConvertError(f"{path.name} couldn't be read to convert it.")
    return found


def plan(name: str, found: dict[str, Any]) -> Plan | None:
    """What a film needs, from its name (for its ending) and what ffprobe found in it.
    None: phones and tablets play it as it is."""
    streams = [s for s in found.get("streams") or [] if isinstance(s, dict)]
    pictures = [
        s
        for s in streams
        if s.get("codec_type") == "video"
        and not (s.get("disposition") or {}).get("attached_pic")  # a cover isn't the film
    ]
    if not pictures:
        raise ConvertError(f"{name} has no picture in it, so it wasn't converted.")
    picture = pictures[0]
    sounds = [s for s in streams if s.get("codec_type") == "audio"]
    subtitles = [s for s in streams if s.get("codec_type") == "subtitle"]
    text_subtitles = [s for s in subtitles if s.get("codec_name") in TEXT_SUBTITLES]

    codec = str(picture.get("codec_name") or "")
    picture_fine = codec in DEVICE_PICTURES and (
        codec != "h264" or str(picture.get("pix_fmt") or "yuv420p") in DEVICE_PIXELS
    )
    sound_fine = all(s.get("codec_name") in DEVICE_SOUND for s in sounds)
    # H.265 that calls itself `hev1` in an MP4 is the same picture, but Apple's own players
    # know it only as `hvc1`: it's repacked under that name (2026-12-23).
    box_fine = Path(name).suffix.lower() in DEVICE_BOXES and not (
        codec == "hevc" and picture.get("codec_tag_string") == "hev1"
    )
    if picture_fine and sound_fine and box_fine:
        return None  # (subtitles that are pictures in it too: 2026-12-29, never only to lose them)

    arguments = ["-map", f"0:{picture['index']}"]
    if picture_fine:
        arguments += ["-c:v", "copy"]
        if codec == "hevc":
            arguments += ["-tag:v", "hvc1"]  # the name Apple's players know H.265 by
    else:
        arguments += ["-c:v", "libx264", "-preset", "fast", "-crf", "20", "-pix_fmt", "yuv420p"]
        sides = (picture.get("width"), picture.get("height"))
        if any(isinstance(side, int) and side % 2 for side in sides):
            # H.264 like this is only ever an even number of dots each way (2026-12-29).
            arguments += ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2"]
    for number, sound in enumerate(sounds):
        arguments += ["-map", f"0:{sound['index']}"]
        if sound.get("codec_name") in DEVICE_SOUND:
            arguments += [f"-c:a:{number}", "copy"]
        else:
            many = isinstance(sound.get("channels"), int) and sound["channels"] > 2
            arguments += [f"-c:a:{number}", "aac", f"-b:a:{number}", "384k" if many else "192k"]
            if many and sound["channels"] > 6:
                arguments += [f"-ac:a:{number}", "6"]
    for subtitle in text_subtitles:
        arguments += ["-map", f"0:{subtitle['index']}"]
    if text_subtitles:
        arguments += ["-c:s", "mov_text"]
    arguments += ["-movflags", "+faststart"]  # it starts at once when played over a network
    length = (found.get("format") or {}).get("duration")
    try:
        duration = float(length) if length is not None else None
    except (TypeError, ValueError):
        duration = None
    kinds = str((found.get("format") or {}).get("format_name") or "").split(",")
    return Plan(
        tuple(arguments), not picture_fine, duration,
        leaves_out_subtitles=len(text_subtitles) < len(subtitles),
        says_its_length=not SAYS_ITS_LENGTH.isdisjoint(kinds),
    )  # fmt: skip


def _at_low_priority(command: list[str]) -> tuple[list[str], dict[str, Any]]:
    """`command` as it's started so that everything else goes first: what to run, and what
    else `Popen` is told. A computer with no way to do it runs it as it is."""
    if sys.platform == "win32":
        return command, {"creationflags": subprocess.BELOW_NORMAL_PRIORITY_CLASS}
    return ([NICE, "-n", "10", *command] if os.access(NICE, os.X_OK) else command), {}


class Said:
    """What ffmpeg says of its work (its stderr), read on a thread of its own as it says it
    (2026-12-24). It was read only once ffmpeg had finished: a film with many faults in it
    filled the pipe between the two with words, ffmpeg waited for somebody to read them, and
    the engine for ffmpeg to go on, for good. `heard` is given each line."""

    def __init__(
        self, process: subprocess.Popen[str], heard: Callable[[str], None] | None = None
    ) -> None:
        self._last: deque[str] = deque(maxlen=1)
        self._heard = heard
        self._thread = threading.Thread(target=self._read, args=(process.stderr,), daemon=True)
        self._thread.start()

    def _read(self, stream: Any) -> None:
        try:
            for line in stream:
                line = line.strip()
                if line:
                    self._last.append(line)
                    if self._heard is not None:
                        self._heard(line)
        except (OSError, ValueError):
            pass  # it was stopped, and the pipe closed

    def last(self) -> str:
        """Its last words, once it has finished."""
        self._thread.join(5)
        return self._last[0] if self._last else "no details"


def run(
    source: Path,
    target: Path,
    wanted: Plan,
    *,
    progress: Callable[[float], None] | None = None,
    should_stop: Callable[[], bool] | None = None,
) -> None:
    """Have ffmpeg write `target` (in the films' cache folder) from `source`. `progress`
    hears how far along it is, 0 to 1. If `should_stop` turns true, ffmpeg is stopped.
    On any failure the half-written file is left for the cache's sweep, and ConvertError
    says why."""
    command = [
        str(tools.require("ffmpeg")), "-nostdin", "-y", "-v", "error", "-i", str(source),
        *wanted.arguments, "-progress", "pipe:1", "-nostats", "-f", "mp4", str(target),
    ]  # fmt: skip
    command, more = _at_low_priority(command)
    try:
        process = subprocess.Popen(
            command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, encoding="utf-8", errors="replace", **more,
        )  # fmt: skip
    except OSError as exc:
        raise ConvertError(f"The converter couldn't be started: {exc}") from exc
    assert process.stdout is not None
    said = Said(process)
    reached: float | None = None
    try:
        for line in process.stdout:
            if should_stop is not None and should_stop():
                process.kill()
                raise ConvertError("Converting was stopped.")
            key, _, value = line.strip().partition("=")
            if key == "out_time_us":
                try:
                    reached = int(value) / 1_000_000
                except ValueError:
                    continue
                if progress is not None and wanted.duration_s:
                    progress(min(max(reached / wanted.duration_s, 0.0), 1.0))
        code = process.wait()
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
    if code != 0:
        raise ConvertError(f"{source.name} couldn't be converted: {said.last()}")
    if wanted.says_its_length and stops_short(reached, wanted.duration_s):
        # A film that can't be read past some point ends there, and ffmpeg says all went well
        # (2026-12-29: half a film was called converted, and the whole one let go of).
        raise ConvertError(f"{source.name} couldn't be read to its end, so it wasn't converted.")
    if progress is not None:
        progress(1.0)


def look_at_room(size: int, wanted: Plan, *, cache: Path, folder: Path) -> None:
    """ConvertError when there isn't room to convert a film of `size` bytes (2026-12-29),
    looked at before an hour's work on it: what's made of it is in `cache` first, and there
    still as it's copied into `folder`, so on one disk it's there twice. A picture that's made
    again may come out far smaller: that's only refused when the film itself wouldn't fit."""
    try:
        both = tools.disk_of(cache) == tools.disk_of(folder)
    except OSError:
        both = False
    twice = both and not wanted.remakes_picture
    for there in (cache, folder):
        full = tools.no_place_for(there, size * 2 if twice else size, converting=True)
        if full is not None:
            raise ConvertError(full)


def stops_short(made: float | None, whole: float | None) -> bool:
    """Whether what was made, in seconds, is well short of the film's length. One that isn't
    known is never said to be."""
    if made is None or whole is None:
        return False
    return made < whole * LEAST_OF_IT and whole - made > 2


@dataclass(frozen=True)
class _Film:
    """A film the owner asked to have converted, waiting its turn or having it."""

    path: Path
    folders: tuple[Path, ...]  # where kept films and videos go
    forbidden: tuple[Path, ...]
    finished: Callable[[dict[str, Any]], None] | None
    remakes_picture: bool

    def is_at(self, path: Path) -> bool:
        return _as_compared(self.path) == _as_compared(path)


class Converter:
    """Films already in the Movies folder or the videos folder, each made into a copy phones
    and tablets play. One at a time, since it can take as long as the film; the others wait
    their turn, in the order they were asked for (2026-12-23: a second was refused)."""

    def __init__(self, cache: Path) -> None:
        self.cache = cache  # the app's own cache folder
        self._lock = threading.Lock()
        self._thread: threading.Thread | None = None
        self._stopping = threading.Event()  # the engine is
        self._stop_this = threading.Event()  # the owner stopped the one under way
        self._waiting: list[_Film] = []
        self._film: _Film | None = None  # the film being converted
        self._now: dict[str, Any] | None = None  # and what's said of it
        self._last: dict[str, Any] | None = None  # how the one before it ended

    def start(
        self,
        film: Path,
        folders: list[Path],
        *,
        forbidden: list[Path],
        finished: Callable[[dict[str, Any]], None] | None = None,
    ) -> dict[str, Any]:
        """Convert `film`, which must be a real file inside one of `folders` (where kept
        films and videos go). Returns `{needed, remakes_picture}` at once; `needed` false
        means phones and tablets play it as it is, and nothing is done. With another under
        way it waits its turn, and the answer says `waiting` too. One asked for again while
        it's under way or waiting is the same one. `finished` hears how it ended."""
        film = Path(film)
        if _folder_of(film, folders) is None:
            raise ConvertError(
                "Only a movie or video in your Movies or Videos folder can be converted here."
            )
        wanted = plan(film.name, streams_of(film))  # (a moment, on a busy disk: no lock held)
        if wanted is None:
            return {"needed": False, "remakes_picture": False}
        said: dict[str, Any] = {"needed": True, "remakes_picture": wanted.remakes_picture}
        with self._lock:
            if self._stopping.is_set():
                raise ConvertError("The app is closing, so the film wasn't converted.")
            if self._film is not None and self._film.is_at(film):
                return said
            if self._film is not None or self._waiting:
                said["waiting"] = True
            if not any(one.is_at(film) for one in self._waiting):
                self._waiting.append(
                    _Film(film, tuple(folders), tuple(forbidden), finished, wanted.remakes_picture)
                )
            if self._thread is None:
                self._last = None
                self._next_turn()
                self._thread = threading.Thread(target=self._work, name="convert", daemon=True)
                self._thread.start()
        return said

    def status(self) -> dict[str, Any]:
        """`converting`: the film being converted (`path`, `progress` 0 to 1,
        `remakes_picture`) or None. `waiting`: those waiting their turn, by path, the next
        one first. `last`: how the one before ended (`path`, and `saved`, `error` or
        `stopped`) or None."""
        with self._lock:
            return {"converting": dict(self._now) if self._now else None,
                    "waiting": [str(film.path) for film in self._waiting],
                    "last": dict(self._last) if self._last else None}  # fmt: skip

    def stop_converting(self, film: Path) -> bool:
        """The owner doesn't want this one converted after all: one that's waiting leaves the
        list, and one under way is stopped, with nothing half-made kept. `finished` hears
        `{path, stopped}`. False when it was neither."""
        with self._lock:
            under_way = self._film is not None and self._film.is_at(film)
            if under_way:
                self._stop_this.set()
        return under_way or self.not_waiting(film)

    def is_converting(self, film: Path) -> bool:
        """Whether this is the film being converted just now."""
        with self._lock:
            return self._film is not None and self._film.is_at(film)

    def not_waiting(self, film: Path) -> bool:
        """Take a film off the list of those waiting. Whether it was on it."""
        with self._lock:
            waiting = [one for one in self._waiting if one.is_at(film)]
            self._waiting = [one for one in self._waiting if not one.is_at(film)]
        for one in waiting:
            if one.finished is not None:
                one.finished({"path": str(one.path), "stopped": True})
        return bool(waiting)

    def busy(self) -> bool:
        """Whether a film is being converted, or waits to be."""
        with self._lock:
            return self._film is not None or bool(self._waiting)

    def stop(self) -> None:
        """The engine is stopping: ffmpeg is stopped, nothing half-made is kept, and those
        waiting are let go."""
        self._stopping.set()
        with self._lock:
            self._waiting = []
            thread = self._thread
        if thread is not None and thread.is_alive():
            thread.join(5)

    def _next_turn(self) -> _Film | None:
        """The next film's turn, or None when none is waiting. Called holding `_lock`."""
        film = self._waiting.pop(0) if self._waiting and not self._stopping.is_set() else None
        self._film, self._now = film, None
        if film is not None:
            self._stop_this.clear()
            self._now = {"path": str(film.path), "progress": 0.0,
                         "remakes_picture": film.remakes_picture}  # fmt: skip
        return film

    def _work(self) -> None:
        with self._lock:
            film = self._film
        while film is not None:
            ended = self._convert(film)
            with self._lock:
                self._last = ended
                after = self._next_turn()
                if after is None:
                    self._thread = None
            if film.finished is not None and not self._stopping.is_set():
                film.finished(ended)
            film = after

    def _should_stop(self) -> bool:
        return self._stopping.is_set() or self._stop_this.is_set()

    def _convert(self, film: _Film) -> dict[str, Any]:
        """One film, from start to end: how it ended."""
        from musicorg import fileops
        from musicorg.errors import MusicOrgError

        path = film.path
        ended: dict[str, Any] = {"path": str(path)}
        made: Path | None = None
        folder = self.cache / "torrents"  # the films' cache folder
        try:
            # Looked at again now it's its turn: it may have waited for hours.
            top = _folder_of(path, list(film.folders))
            if top is None:
                raise ConvertError("It isn't there any more, so it wasn't converted.")
            wanted = plan(path.name, streams_of(path))
            if wanted is None:
                raise ConvertError("Phones and tablets play it as it is now.")
            fileops.make_cached_folder(folder, cache=self.cache)
            look_at_room(path.stat().st_size, wanted, cache=folder, folder=path.parent)
            name = hashlib.sha256(str(path).encode("utf-8", "surrogatepass")).hexdigest()[:16]
            made = folder / f".converting-{name}{ENDING}"
            log.info("Converting a kept film (%s).", wanted.about)

            def heard(done: float) -> None:
                with self._lock:
                    if self._now is not None:
                        self._now["progress"] = round(done, 3)

            run(path, made, wanted, progress=heard, should_stop=self._should_stop)
            # (Stopped as it's copied, minutes of it for a big film, it still isn't kept.)
            saved = fileops.keep_media(
                made, path.parent, f"{path.stem}{ENDING}", cache=folder,
                allowed=[top], forbidden=list(film.forbidden), should_stop=self._should_stop,
            )  # fmt: skip
            ended["saved"] = str(saved)
            if wanted.leaves_out_subtitles:
                ended["left_out_subtitles"] = True
        except (MusicOrgError, ValueError, OSError) as exc:
            if self._stop_this.is_set():
                ended["stopped"] = True
                log.info("Converting a kept film was stopped.")
            else:
                ended["error"] = getattr(exc, "message", None) or str(exc)
                log.warning("A kept film wasn't converted: %s", ended["error"])
        except Exception as exc:  # noqa: BLE001 - those waiting still get their turn
            ended["error"] = str(exc) or type(exc).__name__
            log.exception("A kept film wasn't converted")
        finally:
            if made is not None:
                fileops.forget_cached(made, cache=self.cache)
        return ended


def _as_compared(path: Path) -> str:
    return unicodedata.normalize("NFC", os.path.normcase(os.path.abspath(path)))


def _folder_of(film: Path, folders: list[Path]) -> Path | None:
    """The one of `folders` a film is really inside, or None. A link isn't a film here:
    what it points at may be anywhere."""
    try:
        if film.is_symlink() or not film.is_file():
            return None
        real = Path(os.path.realpath(film))
    except OSError:
        return None
    for folder in folders:
        try:
            if Path(os.path.realpath(folder)) in real.parents:
                return folder
        except OSError:
            continue
    return None
