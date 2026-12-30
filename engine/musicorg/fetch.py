"""fetch (2026-10-17): a film fetched from a web address a plugin gave, to keep it.

The owner, 2026-10-17: "add a way to download from the porn finder. it only offers play."
A way to play from a plugin is most often a torrent, which `torrents` keeps. The owner's
plugins for adults give a plain web address instead (a Stream of kind `url`), and until
now nothing could keep one. This module does, from any Finder: the whole film is fetched
from its address into the app's own cache folder, checked, made into one phones and
tablets play if Settings → Downloads says so (`convert`), and copied into its folder in
the Movies folder by `fileops.keep_media`, never over a file that's there. A film from the
Finder for adults goes in the Movies folder's `18+` folder (`naming.kept_place`); one from
the Movie Finder loose in the Movies folder, as a torrent's does.

What this module holds to:

- **Only from the owner's click** (`stream.keep`, or the app carrying on a download it
  had asked for when it was last open), and only an `http` or `https` address. A YouTube
  or SoundCloud address is refused: those go only through `youtube` (CLAUDE.md rule 8).
- **What arrives is kept in the app's cache folder, `fetched/`**, never in a library:
  `fileops.write_fetched_part` writes the film's bytes and `fileops.write_fetched_note` a
  note of how many have come. A file is asked for from where it got to (`Range: bytes=
  <have>-`), so one that's cut off carries on from there: at once, a few times, and when
  the app is opened again and asks once more. An address that doesn't take ranges, or
  whose file has changed since (`If-Range`), starts again from the beginning. A playlist
  of parts (HLS, `.m3u8`) is joined by ffmpeg into one file there, copying the picture
  and sound and changing neither; one that's cut off is fetched again from its start.
  What's left in `fetched/` is deleted once the film is kept, or two days after it was
  last touched (`fileops.sweep_cached`, when the engine starts and while it fetches).
- **It's checked before it's kept:** there must be room for it on the disks, with a
  gigabyte to spare on each (`tools.room_for`); what arrived must be a video (ffprobe
  finds a picture in it); and a live stream, which never ends, is refused.
- Nothing else is fetched or told to anyone: the address is the plugin's own, asked as
  the film player would ask it.

**A video from a web page** (2026-10-17, the owner: "add in a "URL" which would get the
video from the page from any website ... use yt-dlp engine to download"): the URL page
names a page, a video on it and a quality (`youtube.page_videos`), and `keep_page` has
yt-dlp download that video (`youtube.download_page_video`, the one gate's) into a folder
of its own in `fetched/`, `<id>.page/`, which yt-dlp writes and nothing else does. It's
then checked, converted and kept exactly as a film from an address is, into the folder
the owner chose: the Movies folder, one of its folders, or (`to_videos`) the videos
folder. Never a YouTube or SoundCloud video: those go through the queue.

**A video from Bear Media's browser window** (2026-10-18, the owner: "if the link hits
this error. It offers a open in browser option, and then if you click yes, it pulls the
info needed once it opens"): a page that turns yt-dlp away is opened in a real browser
(the app's window, Apple's WebKit), and that browser fetches the video it plays, in its
own requests. The engine fetches nothing of it: `browser_start` makes the download,
`browser_part` takes each piece the window fetched (the picture's, and the sound's when
it comes apart) and writes it into `fetched/` with `fileops.write_fetched_part`, and
`browser_done` joins a picture and its sound with ffmpeg (copying, changing neither),
then checks, converts and keeps it as every film here is kept. A whole file the window
downloads itself goes in the one place the engine names for it, `fetched/<id>.file`.
Nothing is taken from a page that's YouTube's or SoundCloud's.

In replay mode (`MUSICORG_REPLAY_DIR`, every test) only an address on this computer is
ever fetched: any other raises `ReplayMissError`.
"""

from __future__ import annotations

import hashlib
import io
import ipaddress
import json
import logging
import os
import re
import subprocess
import threading
import time
from collections import deque
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path, PurePath
from typing import Any

from musicorg import convert, fileops, tools, youtube
from musicorg.errors import FileOperationError, MusicOrgError, ReplayMissError, UserError
from musicorg.outside import split_url, whole_number

log = logging.getLogger(__name__)

REPLAY_ENV = "MUSICORG_REPLAY_DIR"
USER_AGENT = "musicorg"  # as the add-ons are asked (`addons`)
# Fetch state (docs/ENGINE_API.md → Enums).
FINDING, FETCHING, COMPLETE = "finding", "fetching", "complete"
KEEP_S = 2 * 24 * 3600  # what arrived waits this long after it was last touched
WAITS_KEEP_S = 30 * 24 * 3600  # one that's all here, and whose folder couldn't take it: a month
SWEEP_EVERY_S = 600
CONNECT_S = 15  # how long an address is given to answer at all...
READ_S = 30  # ...and to send the next of the film, before it counts as cut off
# What has arrived is counted in the note after each part, once it is on the disk: the app
# closed part way, or a cut, loses at most the part it was on.
PART_BYTES = 8 * 1024 * 1024
TRY_WAITS_S = (2, 5, 15, 30, 60)  # a cut-off fetch is asked again after these, then given up
# With this computer's internet away nothing is counted against the address, once some of the film
# has come from it: it's asked again every minute, for as long as an outage can last (2026-12-29:
# two minutes without the internet ended a download left overnight, and the address was blamed).
OFFLINE_WAIT_S = 60
OFFLINE_FOR_S = 12 * 3600
PROBE_S = 60  # how long ffprobe is given to read a playlist's length
# A playlist's film (2026-12-24, `_Parts`): each of its parts is asked for this many times more
# than ffmpeg asks of itself (five) when it doesn't come; ffmpeg is stopped when nothing at all
# has come of it for this long; and what was joined must be this much of the playlist's length
# (not nearer: some playlists give their parts' lengths in whole seconds).
PART_TRIES = 5
PLAYLIST_QUIET_S = 180.0
LEAST_OF_IT = 0.9
NO_DETAILS = "no details"  # ffmpeg ended badly and didn't say why
COPYING_STOP_S = 4.0  # how long a copy into the Movies folder is given to stop, and clear up
RATE_S = 5.0  # how fast it's arriving is reckoned over this long
FINISHED_KEPT = 50  # fetches that ended are remembered this many, for the app to ask about
# Addresses that go only through `youtube` and its one gate (rule 8): never fetched here.
GATED_DOMAINS = (
    "youtube.com", "youtu.be", "youtube-nocookie.com", "googlevideo.com", "ytimg.com",
    "soundcloud.com", "sndcdn.com",
)  # fmt: skip
PLAYLIST_TYPES = frozenset(
    {"application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl", "audio/x-mpegurl"}
)
PLAYLIST_MARK = b"#EXTM3U"  # how a playlist of parts begins, whatever it's called
# A web page, not a film. (Anything else is fetched, and what it is ffprobe says.)
PAGE_TYPES = frozenset({"text/html", "application/xhtml+xml"})
VIDEO_ENDINGS = frozenset(
    {"mkv", "mp4", "m4v", "mov", "avi", "webm", "wmv", "flv", "mpg", "mpeg", "ts", "m2ts"}
)
# What ffprobe calls a kind of file → the ending it's kept with.
FORMAT_ENDINGS = (
    ("matroska", ".mkv"), ("mp4", ".mp4"), ("mov", ".mp4"), ("avi", ".avi"),
    ("mpegts", ".ts"), ("flv", ".flv"), ("asf", ".wmv"), ("mpeg", ".mpg"),
)  # fmt: skip
PLAYLIST_PROTOCOLS = "http,https,tcp,tls,crypto"  # all ffmpeg may open for a playlist
# What a fetch keeps in `fetched/`, each named `<id><ending>`: what arrived, its note, a
# playlist's joined film, and a converted copy; and a page's video's own folder.
ENDINGS = (
    ".part", ".json", ".hls.mp4", ".converting.mp4",
    # From the browser window (2026-10-18): a whole file it downloaded itself, the
    # pieces of a stream's picture and of its sound, and the two joined in Matroska when
    # MP4 can't hold them.
    ".file", ".video.part", ".audio.part", ".joined.mkv",
)  # fmt: skip
PAGE_ENDING = ".page"
BROWSER_TRACKS = ("video", "audio")
BROWSER_QUIET_S = 15 * 60  # a window that sends nothing for this long has stopped sending
BROWSER_PIECE_MOST = 64 * 1024 * 1024  # the largest piece the window may send at once


class FetchError(UserError):
    """A film couldn't be fetched or kept. The message is for the owner."""


class _Stopped(Exception):
    """The owner pressed Stop, or the engine is stopping."""


def fetch_id(url: str) -> str:
    """The id a fetch goes by: made from its address, so asking for the same one again
    (after the app was closed) finds what has arrived of it."""
    return "s-" + hashlib.sha256(url.encode("utf-8", "surrogatepass")).hexdigest()[:24]


def page_id(url: str, item: int | None, quality: str) -> str:
    """The id a video's download from a page goes by: made from its page's address, its
    place there and its quality, so the same one asked for again finds what has arrived."""
    made = f"{url.strip()}\n{item or 0}\n{quality}"
    return "p-" + hashlib.sha256(made.encode("utf-8", "surrogatepass")).hexdigest()[:24]


def check_address(url: str) -> str:
    """`url`, if it's one this module may fetch: a web address, not YouTube's or
    SoundCloud's. FetchError otherwise; ReplayMissError in replay mode for anything not
    on this computer."""
    found = split_url(url.strip())
    host = (found.hostname or "").lower().rstrip(".")
    if found.scheme not in ("http", "https") or not host:
        raise FetchError("Only a web address (http or https) can be downloaded.")
    if _gated(host):
        raise FetchError(
            "That's a YouTube or SoundCloud address: those are downloaded through Music "
            "Finder and Video Finder, not here."
        )
    if os.environ.get(REPLAY_ENV) and not _on_this_computer(host):
        raise ReplayMissError("Replay mode: only an address on this computer is fetched.")
    return url.strip()


def _gated(host: str) -> bool:
    return any(host == domain or host.endswith("." + domain) for domain in GATED_DOMAINS)


def _on_this_computer(host: str) -> bool:
    if host == "localhost":
        return True
    try:
        return ipaddress.ip_address(host.strip("[]")).is_loopback
    except ValueError:
        return False


def sweep(cache: Path, skip: list[str] | tuple[str, ...] = ()) -> int:
    """Delete what has sat in `fetched/` unused for two days (`fileops` does it, and only
    inside the app's cache): when the engine starts, and while it fetches."""
    folder = cache / fileops.FETCHED_DIR
    if not folder.is_dir():
        return 0
    try:
        return fileops.sweep_cached(
            folder, cache=cache, older_than_s=KEEP_S, skip=[*skip, *_waiting(folder)]
        )
    except (MusicOrgError, OSError) as exc:
        log.warning("fetch: films that stopped arriving couldn't be cleared: %s", exc)
        return 0


def _waiting(folder: Path) -> list[str]:
    """The files of the films that are all here and only couldn't be put in their folder (its disk
    away, or full), by their notes: they stay a month (2026-12-29: all of one was deleted two days
    later). Its ✕ in Downloads lets go of one sooner (`Fetcher.stop`)."""
    names: list[str] = []
    for path in folder.glob("*.json"):
        try:
            note = json.loads(path.read_text(encoding="utf-8"))
            old = time.time() - path.stat().st_mtime
        except (OSError, ValueError):
            continue
        if isinstance(note, dict) and note.get("waits") is True and old < WAITS_KEEP_S:
            names += [f"{path.stem}{ending}" for ending in (*ENDINGS, PAGE_ENDING)]
    return names


@dataclass
class _Fetch:
    """One film being fetched, and how it's going."""

    id: str
    url: str
    name: str  # its name in the Movies folder, without an ending
    folder: tuple[str, ...]  # its folders there (`naming.kept_place`)
    convert: bool
    size_hint: int | None  # the plugin's figure, if it gave one
    state: str = FINDING
    have: int = 0
    size: int | None = None
    length_s: float | None = None  # a playlist's: progress is time then
    done_s: float = 0.0
    kept_path: str | None = None
    keep_error: str | None = None
    keep_waits: bool = False  # all here, and its folder couldn't take it (`torrents`)
    unreached: bool = False  # its address can't be reached just now, and it's waited for
    keep_note: str | None = None
    converting: float | None = None
    # A video from a web page (`keep_page`): its place on the page and its quality.
    page: tuple[int | None, str] | None = None
    mark: str | None = None  # which video it was when it was chosen (`youtube.page_mark`)
    to_videos: bool = False  # kept in the videos folder, not the Movies folder
    # From the browser window (2026-10-18): what has arrived of each track, how far the
    # window says it has got, and when it last sent anything.
    browser: bool = False
    tracks: dict[str, int] = field(default_factory=dict)
    told: float | None = None
    sent_at: float = field(default_factory=time.monotonic)
    received: bool = False
    expected_s: float | None = None  # how long the stream it's sending says it is
    no_room: bool = False
    copying: bool = False  # it's going into its folder now: Stop lets it finish
    ended: bool = False
    stop: threading.Event = field(default_factory=threading.Event)
    process: subprocess.Popen[str] | None = None
    samples: deque[tuple[float, int]] = field(default_factory=lambda: deque(maxlen=64))

    def status(self) -> dict[str, Any]:
        if self.length_s:
            progress = min(self.done_s / self.length_s, 1.0)
        elif self.browser and self.told is not None and self.state == FETCHING:
            progress = min(max(self.told, 0.0), 1.0)
        elif self.size:
            progress = min(self.have / self.size, 1.0)
        else:
            progress = 0.0
        return {
            "id": self.id,
            "state": self.state,
            "bytes": self.have,
            "size": self.size,
            "bytes_per_second": self.rate(),
            "progress": round(progress, 4),
            "keeping": not self.ended,
            "kept_path": self.kept_path,
            "keep_error": self.keep_error,
            "keep_waits": self.keep_waits,
            "unreached": self.unreached and not self.ended,
            "keep_note": self.keep_note,
            "converting": self.converting,
        }

    def heard(self, have: int) -> None:
        self.have = have
        self.samples.append((time.monotonic(), have))

    def rate(self) -> int:
        """Bytes a second, over the last few seconds."""
        now = time.monotonic()
        # (Copied whole first: the fetch's own thread adds to it meanwhile.)
        recent = [(t, n) for t, n in list(self.samples) if now - t <= RATE_S]
        if self.state != FETCHING or len(recent) < 2 or recent[-1][0] <= recent[0][0]:
            return 0
        return max(int((recent[-1][1] - recent[0][1]) / (recent[-1][0] - recent[0][0])), 0)


class _Reading:
    """An address's answer as `fileops.write_fetched_part` reads it: `head` (its first
    bytes, already read to see what it is) and then the rest. Any way the connection
    fails (requests' and urllib3's own errors among them) is an OSError there, which
    ends the part with what did arrive."""

    def __init__(self, raw: Any, head: bytes = b"") -> None:
        self.raw = raw
        self.head = head
        self.failed = False

    def read(self, n: int) -> bytes:
        if self.head:
            given, self.head = self.head[:n], self.head[n:]
            return given
        try:
            return bytes(self.raw.read(n))
        except Exception as exc:  # urllib3 and requests have errors of their own
            self.failed = True
            raise OSError(f"the connection was cut off ({type(exc).__name__})") from None


class _Parts:
    """What ffmpeg says as it joins a playlist's parts, heard as it says it (2026-12-24).

    A part that doesn't come, or is cut short, ffmpeg leaves out: it says so, goes on to the
    next, and ends as if all were well. So a film was kept with a hole in it, or without its
    end, and called done. Its progress can't tell: with a part of the middle missing it still
    reaches the film's whole length (tried that day with ffmpeg 9.0).

    A playlist of several sizes has a playlist for each, and ffmpeg reads a little of every one
    before it chooses: a part missing from one it doesn't use is no matter. (A part whose
    connection breaks off with an error, not an end, isn't said at all, and can't be told.)"""

    _LOST = re.compile(r"Segment \d+ of playlist (\d+) failed too many times, skipping")
    _ASKED = re.compile(r"HLS request for url .*, playlist (\d+)$")
    _PROBLEM = re.compile(r"\[(?:error|fatal)\] (.+)$")

    def __init__(self) -> None:
        self.alive_at = time.monotonic()  # when it last said or wrote anything
        self.finishing = False  # it has them all, and is putting the file's index first
        self.stalled = False  # it was stopped for getting nothing (`Fetcher._watch`)
        self.problem = NO_DETAILS
        self._chosen = False  # it has chosen its picture and sound
        self._cut = False
        self._lost: set[str] = set()  # the playlists with a part missing
        self._used: set[str] = set()  # the playlists read from once it had chosen

    def hear(self, line: str) -> None:
        self.alive_at = time.monotonic()
        lost, asked = self._LOST.search(line), self._ASKED.search(line)
        if lost is not None:
            self._lost.add(lost[1])
        elif asked is not None and self._chosen:
            self._used.add(asked[1])
        elif "Stream mapping:" in line:
            self._chosen = True
        elif "Stream ends prematurely" in line:
            self._cut = True
        elif "Starting second pass" in line:
            self.finishing = True
        problem = self._PROBLEM.search(line)
        if problem is not None:
            self.problem = _without_addresses(problem[1])

    def missing(self, *, ended: bool = False) -> bool:
        """Whether a part of the film never came, or not all of it. `ended`: ffmpeg has
        finished, so a film short enough to be read whole before it chose is judged too."""
        return self._cut or bool(
            self._lost & self._used or (ended and not self._used and self._lost)
        )

    def left_out(self) -> bool:
        """Whether a part it left out is all it ended badly for: ffmpeg 9.1 does without the
        film's last one, where 9.0 ends well, and says nothing else of it (2026-12-29)."""
        return self.problem == NO_DETAILS and self.missing(ended=True)


@dataclass
class _Answer:
    """What one answer from the address turned out to be (`Fetcher._answered`)."""

    playlist: bool = False  # a playlist of parts: ffmpeg fetches it
    done: bool = False  # nothing more to come: all of the film is here
    reading: _Reading | None = None  # the film's bytes, from where it had got to
    validator: str | None = None  # what to ask with next time, to carry on
    # None of those: nothing worth reading, asked again after a moment.


class Fetcher:
    """The films being fetched from web addresses to keep. One for the engine, made the
    first time one is asked for."""

    def __init__(
        self,
        cache: Path,
        movies: Path | None,
        *,
        videos: Path | None = None,
        forbidden: Callable[[], list[Path]] = list,
    ) -> None:
        self.cache = cache  # the app's cache folder
        self.folder = cache / fileops.FETCHED_DIR
        self.movies = movies  # where a kept film goes; None: none can be kept
        self.videos = videos  # where a video from a page may go instead (`keep_page`)
        self._forbidden = forbidden  # inside these nothing is ever kept: the open library
        self._jobs: dict[str, _Fetch] = {}
        self._let_be: dict[str, _Fetch] = {}  # stopped by the owner, by id (`_run`)
        self._lock = threading.Lock()
        self._stopping = threading.Event()
        self._swept = 0.0

    # -- what the app asks for --

    def keep(
        self,
        url: str,
        name: str,
        *,
        folder: tuple[str, ...] = (),
        convert: bool = False,
        size: int | None = None,
    ) -> dict[str, Any]:
        """Fetch the film at `url` and keep it in the Movies folder as `name` (its own
        ending is added), in `folder` inside it. Returns at once, with its status; it
        carries on by itself for as long as the engine runs. Asked again for the same
        address while it's under way, it's the same fetch. One kept within the last two
        days in the same folder, whose file is still there, is said to be kept and isn't
        fetched again."""
        url = check_address(url)
        if self.movies is None:
            raise FetchError("There's nowhere set to download films to on this computer.")
        if not name.strip():
            raise FetchError("A film needs a name to be saved under.")
        job_id = fetch_id(url)
        with self._lock:
            job = self._jobs.get(job_id)
            if job is not None and not job.ended:
                return job.status()
            job = _Fetch(job_id, url, name.strip(), tuple(folder), convert, size)
            kept = self._kept_before(job)
            if kept is not None:
                job.kept_path, job.ended, job.state = kept, True, COMPLETE
                self._remember(job)
                return job.status()
            self._remember(job)
        threading.Thread(target=self._run, args=(job,), name="fetch", daemon=True).start()
        return job.status()

    def keep_page(
        self,
        url: str,
        item: int | None,
        quality: str,
        name: str,
        *,
        folder: tuple[str, ...] = (),
        to_videos: bool = False,
        convert: bool = False,
        mark: str | None = None,
    ) -> dict[str, Any]:
        """Download one video from a web page (its `item` there, in `quality`: as
        `youtube.page_videos` gave them) and keep it as `name`, in `folder` inside the
        Movies folder, or in the videos folder (`to_videos`). `mark` is that video's, as the
        page's reading gave it: what came before of another video at the same address isn't
        this one, and another that's there by now isn't downloaded for it. Returns at once,
        with its status, as `keep` does, and the same is true of asking again."""
        url = youtube.page_address(url)
        if youtube._is_service(None, url):
            raise FetchError("That's a YouTube or SoundCloud address: those are downloaded "
                             "through Video Finder and Music Finder, not here.")  # fmt: skip
        quality = youtube.check_page_quality(quality)
        root = self.videos if to_videos else self.movies
        if root is None:
            raise FetchError("There's nowhere set to download videos to on this computer.")
        if not name.strip():
            raise FetchError("A video needs a name to be saved under.")
        job_id = page_id(url, item, quality)
        with self._lock:
            job = self._jobs.get(job_id)
            if job is not None and not job.ended:
                return job.status()
            job = _Fetch(job_id, url, name.strip(), tuple(folder), convert, None,
                         page=(item, quality), to_videos=to_videos, mark=mark)  # fmt: skip
            kept = self._kept_before(job)
            if kept is not None:
                job.kept_path, job.ended, job.state = kept, True, COMPLETE
                self._remember(job)
                return job.status()
            self._remember(job)
        threading.Thread(target=self._run, args=(job,), name="fetch", daemon=True).start()
        return job.status()

    def status(self, which: str) -> dict[str, Any]:
        job = self._find(which)
        if job is None:
            raise FetchError("That film isn't being downloaded any more.")
        if (
            job.browser and not job.received and not job.ended
            and time.monotonic() - job.sent_at > BROWSER_QUIET_S
        ):  # fmt: skip
            # The window was shut, or stopped, without saying: what came is let go.
            job.keep_error = "The browser window stopped sending it. Open the page and try again."
            job.ended = True
            self._let_go(job)
        return job.status()

    # -- a video from the browser window (2026-10-18) --

    def browser_start(
        self,
        page_url: str,
        media_url: str,
        name: str,
        *,
        folder: tuple[str, ...] = (),
        to_videos: bool = False,
        convert: bool = False,
        size: int | None = None,
    ) -> dict[str, Any]:
        """A video the browser window is about to fetch from `media_url`, which the page
        at `page_url` plays: kept as `name`, in `folder` inside the Movies folder, or in
        the videos folder (`to_videos`). Returns its status, and `file_path`: where the
        window saves the video if it downloads it whole itself (nowhere else). Asked
        again while it's under way, it's the same download; one that ended starts afresh,
        with nothing of the last one."""
        for address in (page_url, media_url):
            found = split_url(address.strip())
            host = (found.hostname or "").lower().rstrip(".")
            if found.scheme not in ("http", "https") or not host:
                raise FetchError("Only a video from a web page (http or https) can be saved.")
            if _gated(host):
                raise FetchError(
                    "That's YouTube's or SoundCloud's: those are downloaded through Video "
                    "Finder and Music Finder, not from the browser window."
                )
        root = self.videos if to_videos else self.movies
        if root is None:
            raise FetchError("There's nowhere set to download videos to on this computer.")
        if not name.strip():
            raise FetchError("A video needs a name to be saved under.")
        made = f"{page_url.strip()}\n{media_url.strip()}\n{name.strip()}"
        job_id = "b-" + hashlib.sha256(made.encode("utf-8", "surrogatepass")).hexdigest()[:24]
        with self._lock:
            job = self._jobs.get(job_id)
            if job is not None and not job.ended:
                return {**job.status(), "file_path": str(self._files(job)[".file"])}
            job = _Fetch(job_id, media_url.strip(), name.strip(), tuple(folder), convert, size,
                         to_videos=to_videos, browser=True, state=FETCHING)  # fmt: skip
            self._remember(job)
        fileops.make_cached_folder(self.folder, cache=self.cache)
        self._let_go(job)  # nothing of an earlier try is carried on: the window starts afresh
        if size and not tools.room_for(size, size, self.cache, root):
            with self._lock:
                self._jobs.pop(job.id, None)
            raise FetchError(
                "There isn't room on this Mac for that video. Make some room, then try again."
            )
        log.info("fetch: a video is coming from the browser window")
        return {**job.status(), "file_path": str(self._files(job)[".file"])}

    def browser_part(self, which: str, track: str, at: int, data: bytes) -> dict[str, Any]:
        """One piece the browser window fetched of a track (`video`, or `audio` when the
        sound comes apart), to go at `at` in it: written into the cache as it arrives.
        A piece sent again goes over what it was; one past the end of what has come is
        refused, since something before it is missing."""
        job = self._receiving(which)
        if track not in BROWSER_TRACKS:
            raise FetchError("A piece is of the picture (video) or of the sound (audio).")
        have = job.tracks.get(track, 0)
        if at < 0 or at > have:
            raise FetchError("A piece of the video went missing on the way. Try again.")
        if len(data) > BROWSER_PIECE_MOST:
            raise FetchError("That piece of the video is too big to take at once.")
        path = self._files(job)[f".{track}.part"]
        written = fileops.write_fetched_part(
            path, at, io.BytesIO(data), len(data), cache=self.cache
        )
        job.tracks[track] = at + written
        job.sent_at = time.monotonic()
        job.heard(sum(job.tracks.values()))
        if time.monotonic() - self._swept > SWEEP_EVERY_S:
            self.sweep()
        return {"bytes": job.tracks[track]}

    def browser_progress(self, which: str, progress: float, size: int | None = None) -> None:
        """How far the window says it has got (0 to 1), and how big it thinks the whole is."""
        job = self._receiving(which)
        job.told = min(max(float(progress), 0.0), 1.0)
        job.sent_at = time.monotonic()
        if size and size > 0:
            job.size = size

    def browser_done(self, which: str, *, seconds: float | None = None) -> dict[str, Any]:
        """The window has sent all of it: it's put together, checked, converted if that was
        asked for, and kept, in a thread of its own. `seconds`: how long the stream says it
        is, which what's made of its pieces must be too. Returns at once with its status."""
        job = self._receiving(which)
        job.expected_s = seconds if seconds and seconds > 0 else None
        job.received = True
        job.told = 1.0
        threading.Thread(target=self._run_browser, args=(job,), name="fetch", daemon=True).start()
        return job.status()

    def _look_at_length(self, job: _Fetch, came: float | None) -> None:
        """What was made of a stream's pieces, against how long the stream says it is
        (2026-12-29: a list read wrongly, and a few seconds were kept as the film, with
        nothing said). Less than half of it isn't kept; a part missing is said."""
        whole = job.expected_s
        if came is None or whole is None or not convert.stops_short(came, whole):
            return
        if came < whole / 2:
            raise FetchError(
                "Only a small part of that video came from the page, so it wasn't kept. Play it "
                "there for a moment, then try again."
            )
        job.keep_note = (
            f"It may not be all of it: {_minutes(came)} came, and the page says it's "
            f"{_minutes(whole)} long."
        )

    def _receiving(self, which: str) -> _Fetch:
        job = self._find(which)
        if job is None or not job.browser or job.ended or job.received:
            raise FetchError("That video isn't being downloaded any more.")
        return job

    def _run_browser(self, job: _Fetch) -> None:
        try:
            source = self._browser_source(job)
            job.state = COMPLETE
            self._keep(job, source)
        except _Stopped:
            log.info("fetch: a video from the browser window was stopped")
            if not self._stopping.is_set():
                self._let_go(job)  # it can't be carried on without the window (`stop`)
        except MusicOrgError as exc:
            job.keep_error = exc.message
            log.warning("fetch: a video from the browser window couldn't be kept: %s", exc.message)
        except Exception as exc:
            job.keep_error = "Something went wrong while saving it. Try again later."
            log.warning("fetch: a video from the browser window failed (%s: %s)",
                        type(exc).__name__, _without_addresses(str(exc)))  # fmt: skip
        finally:
            if job.keep_error:
                self._let_go(job)
            job.ended = True
            job.process = None

    def _browser_source(self, job: _Fetch) -> Path:
        """What the window sent, as one file: the whole file it downloaded, or its
        picture's pieces (with its sound's, when they came apart) joined into one."""
        files = self._files(job)
        whole = files[".file"]
        if whole.is_file() and whole.stat().st_size > 0:
            job.heard(whole.stat().st_size)
            return whole
        picture, sound = files[".video.part"], files[".audio.part"]
        if not picture.is_file() or picture.stat().st_size == 0:
            raise FetchError("Nothing of the video arrived from the browser window.")
        has_sound = sound.is_file() and sound.stat().st_size > 0
        inputs = ["-i", str(picture)] + (["-i", str(sound)] if has_sound else [])
        maps = ["-map", "0:v?", "-map", "1:a?"] if has_sound else ["-map", "0:v?", "-map", "0:a?"]
        # ffmpeg writes this one file, in the cache's `fetched/` folder (CLAUDE.md rule 3):
        # the pieces joined by copying, the picture and the sound changed in no way.
        for target, kind in ((files[".hls.mp4"], ["-movflags", "+faststart", "-f", "mp4"]),
                             (files[".joined.mkv"], ["-f", "matroska"])):  # fmt: skip
            command = [str(tools.require("ffmpeg")), "-nostdin", "-y", "-v", "error",
                       *inputs, *maps, "-c", "copy", *kind, str(target)]  # fmt: skip
            said = self._run_ffmpeg(job, command)
            if said is None and target.is_file() and target.stat().st_size > 0:
                self._look_at_length(job, _length_of(target))
                return target
            fileops.forget_cached(target, cache=self.cache)
            log.info("fetch: joining a video as %s didn't work: %s", kind[-1], said)
        raise FetchError("The pieces the browser window sent couldn't be put together as a video.")

    def _run_ffmpeg(self, job: _Fetch, command: list[str]) -> str | None:
        """Run ffmpeg for a job; None when it worked, else its last words."""
        if not self._going_on(job):
            raise _Stopped
        try:
            process = subprocess.Popen(
                command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE, text=True, encoding="utf-8", errors="replace",
            )  # fmt: skip
        except OSError as exc:
            raise FetchError(f"ffmpeg couldn't be started: {exc}") from exc
        job.process = process
        try:
            _, said = process.communicate()
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
        if not self._going_on(job):
            raise _Stopped
        if process.returncode == 0:
            return None
        return _without_addresses((said.strip().splitlines() or ["no details"])[-1])

    def stop(self, which: str) -> bool:
        """The owner has changed their mind. What arrived stays in the cache for two
        days, so Download pressed again carries on from there; nothing in the Movies
        folder is touched. One that's being converted is stopped too (2026-12-24: that can
        take an hour, and the film turned up at the end of it); one that's being written
        there just now is finished, and true is given back to say so (2026-12-28)."""
        job = self._find(which)
        if job is None:
            return False
        if job.ended and job.keep_waits:  # it isn't waited with any more: two days, as any other
            job.keep_waits = False
            self._add_to_note(job, waits=False)
        with self._lock:
            if job.ended or job.copying:
                return job.copying and not job.ended
            job.stop.set()
            self._jobs.pop(job.id, None)
            self._let_be[job.id] = job
        if job.process is not None and job.process.poll() is None:
            job.process.kill()
        if job.browser and not job.received:
            # The window's pieces can't be carried on without the window: let go of them.
            job.ended = True
            self._let_go(job)
        return False

    def busy(self) -> bool | None:
        """Whether anything is being fetched, joined or kept, for keeping the computer awake
        (`tools.AwakeWhile`). One that gets nothing gives up by itself within minutes, but
        for one waiting for the internet, which the computer may sleep through (False); one
        from a browser window that has gone quiet doesn't count."""
        now = time.monotonic()
        at_work = [
            job for job in list(self._jobs.values())
            if not job.ended
            and (not job.browser or job.received or now - job.sent_at < BROWSER_QUIET_S)
        ]  # fmt: skip
        return any(not job.unreached for job in at_work) if at_work else None

    def stop_all(self) -> None:
        """The engine is stopping: every fetch stops at once, and what arrived of each is
        noted, so it carries on when the app asks again. One being copied into its folder
        stops there, and takes what it had copied away with it (2026-12-24: quit in the
        middle, a hidden file as big as the film stayed)."""
        self._stopping.set()
        jobs = list(self._jobs.values())
        for job in jobs:
            job.stop.set()
            if job.process is not None and job.process.poll() is None:
                job.process.kill()
        until = time.monotonic() + COPYING_STOP_S
        while any(job.copying and not job.ended for job in jobs) and time.monotonic() < until:
            time.sleep(0.05)

    def sweep(self) -> int:
        """Delete what has sat unused in `fetched/` for two days; what's in use stays."""
        self._swept = time.monotonic()
        skip = [f"{job.id}{ending}" for job in list(self._jobs.values()) if not job.ended
                for ending in (*ENDINGS, PAGE_ENDING)]  # fmt: skip
        return sweep(self.cache, skip)

    # -- the workings --

    def _find(self, which: str) -> _Fetch | None:
        with self._lock:
            return self._jobs.get(which) or self._jobs.get(fetch_id(which.strip()))

    def _remember(self, job: _Fetch) -> None:
        """(Holding `_lock`.) The newest fetches that ended are kept for the app to ask
        about; older ones are forgotten."""
        self._jobs[job.id] = job
        ended = [one for one in self._jobs.values() if one.ended and not one.keep_waits]
        for old in ended[: max(len(ended) - FINISHED_KEPT, 0)]:
            self._jobs.pop(old.id, None)

    def _files(self, job: _Fetch) -> dict[str, Path]:
        return {ending: self.folder / f"{job.id}{ending}" for ending in ENDINGS}

    def _note(self, job: _Fetch) -> dict[str, Any] | None:
        """The note beside a fetch, if it's there, whole, and for this address."""
        try:
            note = json.loads(self._files(job)[".json"].read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return None
        if not isinstance(note, dict) or note.get("url") != job.url:
            return None
        if None not in (note.get("mark"), job.mark) and note["mark"] != job.mark:
            return None  # another video was there then (2026-12-29: it was said to be this one)
        return note

    def _write_note(self, job: _Fetch, **more: Any) -> None:
        note = {"url": job.url, "have": job.have, "size": job.size, "at": time.time(), **more}
        if job.mark is not None:
            note["mark"] = job.mark
        fileops.write_fetched_note(self._files(job)[".json"], json.dumps(note), cache=self.cache)

    def _add_to_note(self, job: _Fetch, **more: Any) -> None:
        """More said in a fetch's note, whatever else it says left as it is. Not being able to
        write it stops nothing."""
        note = self._note(job) or {"url": job.url, "have": job.have, "size": job.size}
        try:
            fileops.write_fetched_note(
                self._files(job)[".json"], json.dumps({**note, "at": time.time(), **more}),
                cache=self.cache,
            )  # fmt: skip
        except (MusicOrgError, OSError) as exc:
            log.warning("fetch: a film's note couldn't be written: %s", exc)

    def _all_here(self, job: _Fetch) -> Path | None:
        """Where the film is when all of it came before, and it only couldn't be put in its
        folder: its address isn't asked again (2026-12-29: one that had run out since, or no
        internet, lost a film that was all here, and a playlist's was joined all over again)."""
        note = self._note(job)
        whole = note.get("whole") if note else None
        if not isinstance(whole, dict) or not isinstance(whole.get("file"), str):
            return None
        source = self.folder / whole["file"]
        mine = {path.name for path in self._files(job).values()} | {f"{job.id}{PAGE_ENDING}"}
        if PurePath(whole["file"]).parts[:1] == () or PurePath(whole["file"]).parts[0] not in mine:
            return None
        try:
            if not source.is_file() or source.stat().st_size != whole.get("size"):
                return None
        except OSError:
            return None
        job.size = whole["size"]
        job.heard(job.size)
        return source

    def _kept_before(self, job: _Fetch) -> str | None:
        """Where this address's film was kept within its two days, if it's still there, and
        there is the folder it's asked for in now: asked for in another, it's downloaded
        for that one (2026-12-23: it was said to be kept, and nothing was done)."""
        note = self._note(job)
        kept = note.get("kept") if note else None
        root = self.videos if job.to_videos else self.movies
        if not isinstance(kept, str) or root is None or not Path(kept).is_file():
            return None
        return kept if _same_folder(Path(kept).parent, root.joinpath(*job.folder)) else None

    def _run(self, job: _Fetch) -> None:
        host = split_url(job.url).hostname or "the plugin"
        # The same one, stopped a moment ago, may still be putting its files down.
        with self._lock:
            before = self._let_be.pop(job.id, None)
        while before is not None and not before.ended and self._going_on(job):
            time.sleep(0.05)
        try:
            fileops.make_cached_folder(self.folder, cache=self.cache)
            self.sweep()
            source = self._all_here(job)
            if source is not None:
                log.info("fetch: a film that was all here is put in its folder")
            elif job.page is not None:
                log.info("fetch: downloading a video from a web page")
                source = self._fetch_page(job)
            else:
                log.info("fetch: downloading a film from a plugin's address")
                source = self._fetch(job, host)
            job.state = COMPLETE
            self._add_to_note(
                job, whole={"file": source.relative_to(self.folder).as_posix(),
                            "size": source.stat().st_size},
            )  # fmt: skip
            self._keep(job, source)
        except _Stopped:
            log.info("fetch: a film's download was stopped; what arrived stays its two days")
        except FetchError as exc:
            job.keep_error = exc.message
            log.warning("fetch: a film couldn't be downloaded: %s", exc.message)
        except MusicOrgError as exc:
            job.keep_waits = job.state == COMPLETE
            if job.keep_waits:
                self._add_to_note(job, waits=True)
            job.keep_error = exc.message
            log.warning("fetch: a film couldn't be kept: %s", exc.message)
        except Exception as exc:
            job.keep_error = "Something went wrong while downloading it. Try again later."
            # Its words without any address: a plugin's address may carry its own key.
            log.warning("fetch: a film's download failed (%s: %s)", type(exc).__name__,
                        _without_addresses(str(exc)))  # fmt: skip
        finally:
            job.ended = True
            job.process = None

    def _going_on(self, job: _Fetch) -> bool:
        return not (job.stop.is_set() or self._stopping.is_set())

    def _wait(self, job: _Fetch, seconds: float) -> None:
        if job.stop.wait(seconds) or self._stopping.is_set():
            raise _Stopped

    def _fetch(self, job: _Fetch, host: str) -> Path:
        """All of the film, into the cache: where it is there."""
        import requests

        part = self._files(job)[".part"]
        note = self._note(job)
        validator = None
        if note is not None and isinstance(note.get("have"), int) and part.is_file():
            # What arrived before (the app was closed, or the owner pressed Stop): carried
            # on from there, if the address's file is still the same one.
            job.heard(min(note["have"], part.stat().st_size))
            job.size = note.get("size") if isinstance(note.get("size"), int) else None
            validator = note.get("validator") if isinstance(note.get("validator"), str) else None
        tries, roomy = 0, False
        offline_since: float | None = None
        got_out = 0  # what else had been reached when it first couldn't be (`youtube.limiter`)
        session = requests.Session()
        try:
            while True:
                if not self._going_on(job):
                    raise _Stopped
                headers = {"User-Agent": USER_AGENT, "Accept-Encoding": "identity"}
                if job.have > 0:
                    headers["Range"] = f"bytes={job.have}-"
                    if validator:
                        headers["If-Range"] = validator
                before, offline = job.have, False
                try:
                    response = session.get(
                        job.url, headers=headers, stream=True, timeout=(CONNECT_S, READ_S)
                    )
                except requests.RequestException as exc:
                    response, offline = None, youtube.is_offline(exc)
                answer = _Answer()
                if response is not None:
                    job.unreached = False
                    with response:
                        answer = self._answered(job, response, host, roomy)
                        if answer.reading is not None:
                            validator, roomy = answer.validator, True
                            answer.done = self._take(job, answer.reading, part, validator)
                if answer.playlist:  # (its answer closed first: ffmpeg asks for it itself)
                    return self._fetch_playlist(job, host)
                if answer.done:
                    return part
                if not self._going_on(job):
                    raise _Stopped
                if job.have > before:
                    # Cut off after more came: carried on at once from there.
                    tries, offline_since = 0, None
                    continue
                if offline and job.have > 0:
                    if offline_since is None:
                        offline_since, got_out = time.monotonic(), youtube.limiter().reached
                    # Something else answered since: it's this address that can't be reached.
                    if (time.monotonic() - offline_since < OFFLINE_FOR_S
                            and youtube.limiter().reached == got_out):  # fmt: skip
                        job.unreached = True
                        self._wait(job, OFFLINE_WAIT_S)
                        continue
                job.unreached = False
                tries += 1  # nothing came: asked again after a while, a few times
                if tries > len(TRY_WAITS_S):
                    raise FetchError(
                        f"{host} isn't sending the film. Press Download again to try once "
                        "more: it carries on from where it got to."
                    )
                self._wait(job, TRY_WAITS_S[tries - 1])
        finally:
            session.close()

    def _fetch_page(self, job: _Fetch) -> Path:
        """A video from a web page, downloaded by yt-dlp into its own folder in the
        cache (`<id>.page/`), carried on from what arrived there before. The file."""
        assert job.page is not None
        item, quality = job.page
        work = self.folder / f"{job.id}{PAGE_ENDING}"
        if self._note(job) is None:
            if work.is_dir() and self._files(job)[".json"].is_file():
                # What's in it came of another video at this address: not carried on from.
                fileops.forget_cached_folder(work, cache=self.cache)
            self._write_note(job, page=[item, quality])
        work = fileops.make_cached_folder(work, cache=self.cache)
        fileops.touch_cached(work, cache=self.cache)
        root = self.videos if job.to_videos else self.movies
        roomy = False

        def heard(have: int, whole: int | None) -> None:
            nonlocal roomy
            job.state = FETCHING
            job.size = whole
            job.heard(have)
            if not roomy and whole and root is not None:
                roomy = True
                if not tools.room_for(max(whole - have, 0), whole, self.cache, root):
                    job.no_room = True
            if time.monotonic() - self._swept > SWEEP_EVERY_S:
                self.sweep()

        try:
            made = youtube.download_page_video(
                job.url, item, quality, work, progress=heard, mark=job.mark,
                should_stop=lambda: job.no_room or not self._going_on(job),
            )  # fmt: skip
        except Exception:
            if job.no_room:
                raise FetchError(
                    "There isn't room on this Mac for that video. Make some room, then press "
                    "Download again."
                ) from None
            if not self._going_on(job):
                raise _Stopped from None
            raise
        job.state = COMPLETE
        job.size = made.stat().st_size
        job.heard(job.size)
        return made

    def _answered(self, job: _Fetch, response: Any, host: str, roomy: bool) -> _Answer:
        """What an answer from the address is (`_Answer`). FetchError when it's no film
        at all, or there's no room for it (`roomy`: that has been looked at already)."""
        final = (split_url(response.url).hostname or "").lower()
        if final and _gated(final):
            raise FetchError(
                "That address leads to YouTube or SoundCloud, which aren't downloaded here."
            )
        status = response.status_code
        if status == 416 and job.have > 0:
            # Nothing is left after where it got to: all of it is here, if the address's
            # file is that long. Otherwise it's started again.
            got = _content_range(response.headers.get("Content-Range"))
            if (got[1] if got is not None else job.size) == job.have:
                job.size = job.have
                return _Answer(done=True)
            job.heard(0)
            job.size = None
            return _Answer()
        if status == 429 or status >= 500:
            return _Answer()  # busy, or a fault at its end: asked again after a moment
        if status not in (200, 206):
            raise FetchError(f"{host} answered with an error (HTTP {status}).")
        kind = (response.headers.get("Content-Type") or "").split(";")[0].strip().lower()
        if kind in PLAYLIST_TYPES or split_url(job.url).path.lower().endswith(".m3u8"):
            return _Answer(playlist=True)
        if kind in PAGE_TYPES:
            raise FetchError(f"{host} gave a web page, not a film: nothing was downloaded.")
        coded = (response.headers.get("Content-Encoding") or "identity").strip().lower()
        if coded != "identity":
            response.raw.decode_content = True  # it's the film's bytes that are kept
        if status == 206:
            got = _content_range(response.headers.get("Content-Range"))
            # (Of another length than before, it's another file by now: half of each was kept as
            # the film, where the address says no version of its own: 2026-12-30.)
            another = got is not None and None not in (got[1], job.size) and got[1] != job.size
            if got is None or got[0] != job.have or another:
                job.heard(0)  # an answer that doesn't follow on: started again
                job.size = None
                return _Answer()
            size = got[1]
        else:
            if job.have > 0:
                log.info("fetch: the address sent the whole film again; starting afresh")
            job.heard(0)
            length = response.headers.get("Content-Length") or ""
            size = whole_number(length) if coded == "identity" else None
        head = b""
        if job.have == 0:
            # A playlist of parts that doesn't say so: its first line says it.
            try:
                head = bytes(response.raw.read(len(PLAYLIST_MARK)))
            except Exception:
                return _Answer()
            if head.startswith(PLAYLIST_MARK):
                return _Answer(playlist=True)
        job.size = size
        job.state = FETCHING
        whole = size if size is not None else job.size_hint
        if not roomy and whole is not None and self.movies is not None:
            if not tools.room_for(max(whole - job.have, 0), whole, self.cache, self.movies):
                raise FetchError(
                    "There isn't room on this Mac for that film. Make some room, then press "
                    "Download again."
                )
        tag = response.headers.get("ETag") or ""
        validator = (
            tag if tag and not tag.startswith("W/") else response.headers.get("Last-Modified")
        ) or None
        if coded != "identity":
            validator = None  # a film sent packed can't be carried on part way
        self._write_note(job, validator=validator)
        return _Answer(reading=_Reading(response.raw, head), validator=validator)

    def _take(self, job: _Fetch, reading: _Reading, part: Path, validator: str | None) -> bool:
        """Read the film's bytes from an answer into its file in the cache, a part at a
        time, noting after each how much has arrived. True when all of it has."""
        start = job.have
        while True:
            if job.size is not None and job.have >= job.size:
                return True
            wanted = PART_BYTES if job.size is None else min(PART_BYTES, job.size - job.have)
            at = job.have
            written = fileops.write_fetched_part(
                part, at, reading, wanted, cache=self.cache,
                going_on=lambda n, at=at: self._ticked(job, at + n),
            )  # fmt: skip
            job.heard(at + written)
            self._write_note(job, validator=validator)
            if not self._going_on(job):
                raise _Stopped
            if written < wanted:
                if reading.failed:
                    log.info("fetch: a film's download was cut off after %d MB; carrying on",
                             (job.have - start) // 1_000_000)  # fmt: skip
                    return False
                # The answer ended. With no length said, that's the whole film; with one,
                # the rest is asked for again.
                return job.size is None or job.have >= job.size

    def _ticked(self, job: _Fetch, have: int) -> bool:
        job.heard(have)
        if time.monotonic() - self._swept > SWEEP_EVERY_S:
            self.sweep()
        return self._going_on(job)

    def _fetch_playlist(self, job: _Fetch, host: str) -> Path:
        """A playlist of parts (HLS): its length read first (a live stream has none, and
        is refused), then ffmpeg joins its picture and sound into one file in the cache,
        copying them and changing neither. Where that file is. FetchError, with nothing
        kept, when a part of it never came (`_Parts`), or nothing more of it does."""
        job.state, job.size = FINDING, None
        length = _playlist_length(job.url)
        if length is None:
            raise FetchError(
                "That address is a live stream, which goes on without end: it can't be downloaded."
            )
        job.length_s = length
        if (
            job.size_hint
            and self.movies is not None
            and not tools.room_for(job.size_hint, job.size_hint, self.cache, self.movies)
        ):
            raise FetchError(
                "There isn't room on this Mac for that film. Make some room, then press "
                "Download again."
            )
        target = self._files(job)[".hls.mp4"]
        # ffmpeg writes this one file, in the cache's `fetched/` folder (CLAUDE.md rule 3).
        # It's told to say all it does (`verbose`), which is how a part it left out is heard.
        # No time limit on its reading (`-rw_timeout`): it leaves out the rest of a part that
        # ran into one, and doesn't say so. `_watch` stops it instead.
        command = [
            str(tools.require("ffmpeg")), "-nostdin", "-y", "-hide_banner", "-v", "level+verbose",
            "-protocol_whitelist", PLAYLIST_PROTOCOLS, "-user_agent", USER_AGENT,
            "-f", "hls", "-seg_max_retry", str(PART_TRIES), "-i", job.url,
            "-c", "copy", "-movflags", "+faststart",
            "-progress", "pipe:1", "-nostats", "-f", "mp4", str(target),
        ]  # fmt: skip
        if not self._going_on(job):
            raise _Stopped
        try:
            process = subprocess.Popen(
                command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                stderr=subprocess.PIPE, text=True, encoding="utf-8", errors="replace",
            )  # fmt: skip
        except OSError as exc:
            raise FetchError(f"The downloader couldn't be started: {exc}") from exc
        job.process = process
        job.state = FETCHING
        assert process.stdout is not None
        parts, over = _Parts(), threading.Event()
        said = convert.Said(process, parts.hear)
        threading.Thread(target=self._watch, args=(process, parts, over), daemon=True).start()
        given_up = missing = False
        try:
            for line in process.stdout:
                key, _, value = line.strip().partition("=")
                if key == "out_time_us" and value.isdigit():
                    job.done_s = int(value) / 1_000_000
                if key == "total_size" and value.isdigit():
                    if int(value) > job.have:
                        parts.alive_at = time.monotonic()
                    job.heard(int(value))
                if key == "progress":  # the last line of what it says twice a second
                    # A part never came: the rest isn't fetched for nothing. (Heard at two
                    # looks: its words and its progress come by different ways.)
                    given_up, missing = missing and parts.missing(), parts.missing()
                if given_up or not self._going_on(job):
                    process.kill()
                    break
            code = process.wait()
        finally:
            over.set()
            if process.poll() is None:
                process.kill()
                process.wait()
        said.last()  # (all of its words heard)
        if not self._going_on(job):
            raise _Stopped
        problem = None
        if parts.stalled:
            problem = f"{host} stopped sending the film. Press Download to try again."
        elif code != 0 and not (given_up or parts.left_out()):
            problem = f"{host}'s film couldn't be downloaded: {parts.problem}"
        elif code != 0 or parts.missing(ended=True) or 0 < job.done_s < length * LEAST_OF_IT:
            problem = (
                f"Not all of the film came from {host}, so it wasn't kept. Press Download to "
                "try again."
            )
        if problem is not None:
            fileops.forget_cached(target, cache=self.cache)  # it starts again from the beginning
            raise FetchError(problem)
        job.done_s = length
        job.heard(target.stat().st_size)
        return target

    def _watch(self, process: subprocess.Popen[str], parts: _Parts, over: threading.Event) -> None:
        """Stop ffmpeg when nothing has come of a playlist's film for `PLAYLIST_QUIET_S`
        (2026-12-24): it waits without end for a part that has stopped coming (the Wi-Fi
        changed, the computer slept), and the computer was kept awake for it."""
        while not over.wait(min(PLAYLIST_QUIET_S / 4, 5.0)):
            if parts.finishing:
                return  # (putting the index first says nothing for minutes, on a slow disk)
            if time.monotonic() - parts.alive_at > PLAYLIST_QUIET_S:
                parts.stalled = True
                process.kill()
                return

    def _keep(self, job: _Fetch, source: Path) -> None:
        """A film that has all arrived: checked, converted if that was asked for and it
        needs it, then copied into the Movies folder by `fileops.keep_media` (never over a
        file that's there), and what's left in the cache let go of."""
        root = self.videos if job.to_videos else self.movies
        assert root is not None and self.movies is not None
        try:
            found = convert.streams_of(source)
        except convert.ConvertError:
            found = {}
        pictures = [
            s for s in found.get("streams") or []
            if isinstance(s, dict) and s.get("codec_type") == "video"
            and not (s.get("disposition") or {}).get("attached_pic")
        ]  # fmt: skip
        if not pictures:
            self._let_go(job)
            raise FetchError("What that address gave isn't a film: nothing was kept.")
        full = tools.no_place_for(root.joinpath(*job.folder), source.stat().st_size)
        if full is not None:  # (before it's converted: that can take an hour)
            raise FileOperationError(full)
        # A playlist's parts were joined into an MP4; a file keeps the kind it is.
        if source == self._files(job)[".hls.mp4"]:
            ending = ".mp4"
        elif source == self._files(job)[".joined.mkv"]:
            ending = ".mkv"
        else:
            ending = _ending(found, source.name if job.page is not None else job.url)
        made: Path | None = None
        kept_from = source
        if job.convert:
            try:
                wanted = convert.plan(f"{job.name}{ending}", found)
                if wanted is not None:
                    convert.look_at_room(
                        source.stat().st_size, wanted, cache=self.folder,
                        folder=root.joinpath(*job.folder),
                    )  # fmt: skip
                    made = self._files(job)[".converting.mp4"]
                    job.converting = 0.0
                    log.info("fetch: converting a downloaded film (%s)", wanted.about)

                    def heard(done: float) -> None:
                        job.converting = done

                    # ffmpeg writes this one file, in the cache's `fetched/` folder.
                    convert.run(
                        source, made, wanted, progress=heard,
                        should_stop=lambda: not self._going_on(job),
                    )  # fmt: skip
                    kept_from, ending = made, convert.ENDING
                    if wanted.leaves_out_subtitles:
                        job.keep_note = f"{job.keep_note or ''} {convert.LEFT_OUT}".strip()
            except MusicOrgError as exc:
                if not self._going_on(job):
                    self._half_made(made)
                    raise _Stopped from None
                job.keep_note = f"It was left as it arrived: {exc.message}"
                log.warning("fetch: a downloaded film wasn't converted: %s", exc.message)
                kept_from = source
            job.converting = None
        with self._lock:  # (from here on it's finished: `stop`)
            job.copying = self._going_on(job)
        if not job.copying:
            self._half_made(made)
            raise _Stopped
        try:
            saved = fileops.keep_media(
                kept_from,
                root.joinpath(*job.folder),
                f"{job.name}{ending}",
                cache=self.folder,
                allowed=[r for r in (self.movies, self.videos) if r is not None],
                forbidden=self._forbidden(),
                should_stop=self._stopping.is_set,
            )
        except MusicOrgError:
            if self._stopping.is_set():
                self._half_made(made)
                raise _Stopped from None
            raise
        job.kept_path = str(saved)
        log.info("fetch: a downloaded %s was kept in the %s folder",
                 "video" if job.page is not None else "film",
                 "videos" if job.to_videos else "Movies")  # fmt: skip
        self._let_go(job)
        if job.browser:
            return  # never carried on, and the window keeps nothing of where it has been
        try:
            # Remembered for its two days, so the same film asked for again (the app
            # carrying on a download it didn't hear the end of) isn't fetched twice.
            self._write_note(job, kept=str(saved))
        except MusicOrgError:
            pass

    def _half_made(self, made: Path | None) -> None:
        """A converted copy that isn't wanted any more: what arrived stays, it doesn't."""
        if made is not None:
            fileops.forget_cached(made, cache=self.cache)

    def _let_go(self, job: _Fetch) -> None:
        """What arrived of a film, out of the cache: it's kept, or it's no film. Not once the
        same one has been asked for again (2026-12-25: stopped while it was being joined and
        downloaded again at once, the new one's pieces, by the same names, went with it)."""
        with self._lock:
            if self._jobs.get(job.id) not in (None, job):
                return
            for ending, path in self._files(job).items():
                if ending != ".json":
                    fileops.forget_cached(path, cache=self.cache)
            work = self.folder / f"{job.id}{PAGE_ENDING}"
            if work.is_dir():
                fileops.forget_cached_folder(work, cache=self.cache)
            fileops.forget_cached(self._files(job)[".json"], cache=self.cache)


def _minutes(seconds: float) -> str:
    whole = round(seconds)
    if whole < 60:
        return f"{whole} seconds"
    return "1 minute" if whole < 90 else f"{round(whole / 60)} minutes"


def _length_of(path: Path) -> float | None:
    """How long a video is, in seconds, or None when it can't be told."""
    try:
        said = (convert.streams_of(path).get("format") or {}).get("duration")
        return float(said) if said is not None else None
    except (MusicOrgError, TypeError, ValueError):
        return None


def _same_folder(one: Path, other: Path) -> bool:
    real = [os.path.normcase(os.path.realpath(folder)) for folder in (one, other)]
    return real[0] == real[1]


def _content_range(header: str | None) -> tuple[int, int | None] | None:
    """`bytes <first>-<last>/<size>` → (first, size); the size None when it's `*`."""
    if not header or not header.startswith("bytes "):
        return None
    span, _, whole = header[len("bytes ") :].partition("/")
    first, _, _ = span.partition("-")
    start = whole_number(first)
    return None if start is None else (start, whole_number(whole))


def _ending(found: dict[str, Any], url: str) -> str:
    """The ending a fetched film is kept with: from what ffprobe says it is, else its
    address's, else `.mp4`."""
    named = split_url(url).path.rsplit(".", 1)
    asked = "." + named[1].lower() if len(named) == 2 and named[1].lower() in VIDEO_ENDINGS else ""
    kind = str((found.get("format") or {}).get("format_name") or "")
    for word, ending in FORMAT_ENDINGS:
        if word in kind.split(","):
            if ending == ".mkv" and asked == ".webm":
                return asked
            if ending == ".mp4" and asked in (".mov", ".m4v"):
                return asked
            return ending
    return asked or ".mp4"


def _playlist_length(url: str) -> float | None:
    """How long a playlist of parts is, in seconds, by ffprobe; None for a live one (or
    one whose length can't be read). FetchError when it can't be read at all."""
    command = [
        str(tools.require("ffprobe")), "-v", "error", "-protocol_whitelist", PLAYLIST_PROTOCOLS,
        # Said to be a playlist: ffmpeg reads one only by its ending or its kind otherwise.
        "-user_agent", USER_AGENT, "-f", "hls", "-show_format", "-of", "json", url,
    ]  # fmt: skip
    try:
        result = subprocess.run(
            command, capture_output=True, text=True, encoding="utf-8", errors="replace",
            stdin=subprocess.DEVNULL, timeout=PROBE_S, check=False,
        )  # fmt: skip
        found = json.loads(result.stdout) if result.returncode == 0 else None
    except subprocess.TimeoutExpired:
        raise FetchError("That address's playlist took too long to read.") from None
    except (OSError, ValueError):
        raise FetchError("That address's playlist couldn't be read.") from None
    if not isinstance(found, dict):
        raise FetchError("That address's playlist couldn't be read.")
    length = (found.get("format") or {}).get("duration")
    try:
        seconds = float(length) if length is not None else None
    except (TypeError, ValueError):
        seconds = None
    return seconds if seconds and seconds > 0 else None


_ADDRESS = re.compile(r"\b[a-z][a-z0-9+.-]*://\S+", re.IGNORECASE)


def _without_addresses(text: str) -> str:
    """ffmpeg's words, without any address in them: one may carry the plugin's own key,
    and errors are shown and logged."""
    return _ADDRESS.sub("the address", text).strip() or "no details"
