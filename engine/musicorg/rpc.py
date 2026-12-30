"""`musicorg serve`: the JSON-RPC 2.0 server the Mac app (v0.2) talks to (step 11).

docs/ENGINE_API.md section 2 is the contract. The app starts the engine as a child
process and owns its lifetime:

- **One JSON object per line** on stdin and stdout, UTF-8, `\\n` endings, flushed at once.
  Nothing else ever reaches stdout: at start, file descriptor 1 is duplicated for the
  protocol and then pointed at stderr, so even ffmpeg, fpcalc or deno, which write to
  the real descriptor 1, can't corrupt the stream (`protect_stdout`).
- **One writer lock**, so notifications from worker threads never interleave with
  responses.
- `engine.hello` must come first. `library.open` takes the library's lock and holds it
  until shutdown; a CLI `queue pause` still works through the flag.
- **Workers:** the queue runs on its own thread exactly like `queue run`, from
  `library.open` (and after `plan.apply` or `queue.resume`) until it's empty, paused, or
  the engine stops. A queue that stopped until a known time (the daily limit, a pause by
  YouTube) is started again at that time. One further long operation at a time
  (`sources.scan`, `match.run`, `journal.undo`) returns `{job_id}` at once and reports
  `job.progress` (at most 4 a second) and `job.finished`. A second one while busy gets
  -32007.
- **Shutdown:** stdin closing is the signal on both platforms (SIGTERM on macOS does the
  same). No new work is taken; the queue's current job gets 10 seconds to finish
  (otherwise it's queued again when the engine next starts); the lock is released; the
  process exits 0. Whatever is left undone 20 seconds after stopping began, the process
  exits then (0), and the lock goes with it.

Errors carry plain English in `message`, suitable to show the user directly.
"""

from __future__ import annotations

import base64
import binascii
import json
import logging
import os
import signal
import sqlite3
import sys
import threading
import time
from collections.abc import Callable, Iterable, Iterator
from contextlib import contextmanager, nullcontext
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from importlib.metadata import PackageNotFoundError, version
from pathlib import Path
from queue import SimpleQueue
from typing import IO, Any

from musicorg import (
    __version__,
    addons,
    artist,
    browse,
    convert,
    costs,
    discover,
    doctor,
    fetch,
    fileops,
    heard,
    imports,
    kids,
    lastfm,
    library,
    listening,
    logging_setup,
    lyrics,
    match,
    naming,
    pipeline,
    playlistfile,
    queue,
    relay,
    review,
    scan,
    sharing,
    spotify,
    state,
    status,
    tags,
    tmdb,
    tools,
    torrents,
    transfer,
    videolyrics,
    youtube,
)
from musicorg.config import (
    MAX_DAILY_CAP,
    SONG_QUALITIES,
    THROTTLE_DEFAULTS,
    TORRENT_UPLOADS,
    Config,
    app_dirs,
    copy_records,
    default_media_folders,
    is_profile_id,
    media_folders,
    read_records,
    record_copies,
    save_account,
    save_daily_cap,
    save_media_folder,
    save_song_quality,
    save_torrent_upload,
    song_quality,
    torrent_upload,
    when_put_aside,
    youtube_sign_in,
)
from musicorg.errors import (
    LibraryIndexError,
    LibraryLockedError,
    MusicOrgError,
    NotFoundError,
    OfflineError,
    OutsideLibraryError,
    PlanOutOfDateError,
    SignInError,
    ToolMissingError,
    VideoUnavailableError,
    YouTubeBlockedError,
)
from musicorg.index import GaveWay, open_for_rebuild, open_index, open_queue
from musicorg.outside import as_json

log = logging.getLogger(__name__)

PROTOCOL = "2.0"
SHUTDOWN_GRACE_S = 10.0
# However stopping goes, the engine is gone this long after it began (the owner, 2026-10-17:
# an engine took nearly five minutes to stop after the app had quit, and the app opened
# again found the library still taken). The lock is the operating system's, so it goes
# with the process; the journal and the index are made to survive a stop at any moment.
SHUTDOWN_LIMIT_S = 20.0
PROGRESS_INTERVAL_S = 0.25  # at most 4 job.progress a second per job
# A queue that stopped until a known time is started again then: the clock is looked at
# this often, and never sooner than the least wait after it stopped.
RESUME_CHECK_S = 30.0
RESUME_LEAST_S = 60.0
# The longest such wait the computer is kept awake through (2026-12-26): the service's first
# two rests and a retry, not its six hours nor most of a day at the daily limit. How often it's
# looked whether anything still waits; and the longest a run and a wait both have the computer.
AWAKE_THROUGH = timedelta(hours=3, minutes=1)
AWAKE_LOOK_S = 300.0
AWAKE_OVERLAP_S = 5.0


def _wall_now() -> datetime:
    """The computer's clock (a test puts it back)."""
    return datetime.now(UTC)


# A queue worker that stops on a problem (a full disk, a locked database: 2026-12-23) is
# started again after a minute, five times in a row at most, and says so in `queue.state`.
WORKER_RESTART_S = 60.0
WORKER_RESTARTS = 5
SWAP_TELL_EVERY_S = 30.0  # library.changed for songs swapped or copied in, at most this often
PREMIUM_CHECK_SONGS = 3  # songs looked at for Premium before it's taken as not there
SWEEP_EVERY_S = 3600.0  # the app's cache cleared of what's sat unused too long (`sweep_caches`)
REVIEW_STATES = ("review", "not_found", "matched_auto")
SLOW_METHODS = frozenset(
    {"youtube.stream", "youtube.video", "search.ytmusic", "search.soundcloud",
     "search.uploads", "lyrics.find", "lyrics.for_video", "lyrics.time",
     "discover.suggest", "discover.remixes", "discover.playlists",
     "import.playlist", "import.playlists", "import.find",
     "account.connect", "artist.info", "artist.songs", "artist.album", "artist.search",
     # Add-ons and video lookups wait on the network too (an add-on for up to 8 seconds).
     # Answered on the main line they held up every other request the app made
     # meanwhile, a favourite or a list of songs included (found 2026-10-07).
     "addon.list", "addon.add", "addon.restore", "addon.read_again",
     "addon.catalog", "addon.details", "addon.streams",
     "addon.search", "addon.subtitles", "addon.subtitle_text",
     "video.search", "channel.videos", "channel.search",
     "torrent.scrape",  # asks trackers, for up to three seconds (2026-11-12)
     "media.convert",  # reads the film with ffprobe first
     "page.videos",  # reads a web page (2026-10-17)
     "media.move",  # to another drive, a film is copied
     "profile.contents", "profile.import",  # walk the library; a dry run reads every tag
     "library.set_aside",  # walks `_Replaced/` (2026-12-25)
     "library.removed",  # reads the whole journal, each time Settings is shown (2026-12-29)
     # TMDB (2026-11-05): a question for each title asked about, four at a time.
     "tmdb.connect", "tmdb.facts", "tmdb.catalog", "tmdb.details", "tmdb.person", "tmdb.imdb",
     "tmdb.calendar",
     # TMDB, the standard plugin (2026-11-11): its genres, a series' seasons, a search.
     "tmdb.genres", "tmdb.episodes", "tmdb.search",
     "tmdb.recommendations"}  # a title's Recommended row (2026-11-26)
)  # fmt: skip
SLOW_CALL_LOG_S = 1.0  # a request that takes this long is logged (`_note_if_slow`)
# A profile's watching, given by the app and taken from paired devices (2026-12-17): answered
# in turn on a lane of their own, never on the main line. Each reads and writes watching.json
# (a megabyte, for the owner), and while a film plays the app gives it every ten seconds; on
# the busy disk each took from ten seconds to over a minute, and the film's own requests
# waited behind them: a black screen, the film showing two minutes and more later.
# A profile's removal is answered in turn with them (2026-12-24): after a watching that's on
# its way, never before it, and the library's requests don't wait behind what it writes.
WATCHING_LANE = frozenset(
    {"watching.set", "watching.sent", "watching.done", "sharing.forget_profile"}
)
# The film player's and its downloads' own requests, in the order they came, on a lane of their
# own too (2026-12-21): Play, and how the film is doing, waited behind whatever the main line
# was at. In the four days before, `queue.status` had held it for 1 to 20 s sixty-six times,
# and that day `queue.downloads` had for 28 s and `library.tracks` for 43: with the busy disk,
# a film's start stood behind the list of songs, and the app's clock for giving it up ran on.
FILM_LANE = frozenset(
    {"torrent.play", "torrent.status", "torrent.keep", "torrent.keeping", "torrent.stop",
     "torrent.stop_keeping"}
)  # fmt: skip
# How the queue stands (2026-12-23): the app asks every minute, and on the busy disk
# `queue.status` held up the main line 228 times in a fortnight, 563 s in all, 20 s at worst.
# Taking a download off the list is answered in turn with them, so a list asked for before it
# never arrives after it, putting the row back for a moment.
QUEUE_LANE = frozenset(
    {"queue.status", "queue.downloads", "queue.tally", "queue.copied", "queue.dismiss",
     "queue.retry"}
)  # fmt: skip
# The day's copy of the app's own records (2026-12-23): some megabytes flushed right to the disk
# as the app opens, when everything else is being asked for, what devices sent included.
RECORDS_LANE = frozenset({"records.copy", "records.copies", "records.read"})
# What the app's browser window sends (2026-12-24): up to 64 MB a piece, each flushed right to
# the disk, and everything else the app asked waited behind each one.
BROWSER_LANE = frozenset({"browser.start", "browser.part", "browser.progress", "browser.done"})

# A plan put in the queue (2026-12-24): Find Missing Lyrics' checks every song it names again,
# and hearts, plays and the next song's lyrics waited behind it. One after another, so a plan
# asked for twice is still taken once.
PLANS_LANE = frozenset({"plan.apply"})
# The plans answered on a thread of their own (`_answered_aside`): they look songs up, or read
# the library's own files, for seconds or minutes.
PLANS_ASIDE = ("download", "lyrics", "artwork", "swap")
LANE_OF = {
    **dict.fromkeys(WATCHING_LANE, "watching"),
    **dict.fromkeys(FILM_LANE, "film"),
    **dict.fromkeys(QUEUE_LANE, "queue"),
    **dict.fromkeys(RECORDS_LANE, "records"),
    **dict.fromkeys(BROWSER_LANE, "browser"),
    **dict.fromkeys(PLANS_LANE, "plans"),
}
# The library's songs looked at on the disk, behind the list the app was given (2026-12-23,
# `_look_again`): once the app has had a few seconds of the disk for itself; never within a
# minute of the last look's end, nor before twenty times as long as that one took (after each
# of a night's downloads the list is asked for again), so it's at most a twentieth of the time.
LOOK_AFTER_S = 5.0
LOOK_EVERY_S = 60.0
LOOK_REST = 20.0
# After a look-up of new songs, which only wants to know what's gone: once an hour.
LOOK_FOR_LOOK_UPS_S = 3600.0
# After a look that missed songs (`browse.Look.missing`): these long after it, the missed ones
# are looked for again, since their folder may only have been away for a moment.
LOOK_FOR_MISSED_S = (30.0, 120.0)
KNOWS_THE_OWNERS = frozenset({
    "discover.suggest", "discover.remixes", "discover.playlists",
    "artist.info", "artist.songs", "artist.album", "import.find",
})  # fmt: skip
# The library's index tidied (2026-12-23, `_care_for_index`): never in the engine's first ten
# minutes, nor until no request has been answered for half a minute and no job is running;
# a handful of answers at a time, a second apart; what's past its time let go every hour.
CARE_START_S = 600.0
CARE_QUIET_S = 30.0
CARE_PAUSE_S = 1.0
CARE_EVERY_S = 3600.0
CARE_BATCH = 25  # answers changed in one go
IMPORT_STOP_S = 4.0  # an import's film being copied as the engine stops has this to clear up
FILM_DRAIN_S = 2.0  # a film's request under way as the engine stops is given this long
# How many files, connections included, the engine may have open at once (`_allow_more_files`).
# Under 1,024, what still asks macOS by `select` works with every one of them.
FILES_OPEN = 1024
_DRAINED = "musicorg.drained"  # (not a request: put in a lane by `_drain`)
MAX_EXCLUDE = 5000  # songs already on screen that Show More leaves out
MAX_HEARTS = 50_000  # songs hearted at once
MAX_ARRIVING = 10_000  # songs on their way put in a playlist at once (an import's)
RPC_DECISIONS = ("accept", "candidate", "url", "only_copy", "skip", "reject")

# Error codes (docs/ENGINE_API.md → Errors).
PARSE_ERROR, INVALID_REQUEST, METHOD_NOT_FOUND, INVALID_PARAMS, INTERNAL = (
    -32700, -32600, -32601, -32602, -32603,
)  # fmt: skip
USER_ERROR = -32000  # the request couldn't be done; `message` says why
LOCKED, OUTSIDE, TOOL_MISSING, YOUTUBE_PAUSED, PLAN_OUT_OF_DATE, NOT_FOUND, BUSY = (
    -32001, -32002, -32003, -32004, -32005, -32006, -32007,
)  # fmt: skip


def _settings(config: Config) -> dict[str, Any]:
    """The settings the app shows (v0.2): the engine's own, kept in config.json."""
    return {
        "daily_cap": config.throttle()["daily_cap"],
        "daily_cap_default": THROTTLE_DEFAULTS["daily_cap"],
        "daily_cap_max": MAX_DAILY_CAP,
        # Where kept films and videos go (outside the library), and the usual places.
        # How fast a torrent sends on what it has fetched: one of **Torrent upload**.
        "torrent_upload": torrent_upload(),
        "movies_folder": str(media_folders()["movies"]),
        "videos_folder": str(media_folders()["media"]),
        "movies_folder_default": str(default_media_folders()["movies"]),
        "videos_folder_default": str(default_media_folders()["media"]),
        # The quality new songs come at (2026-12-07): "128", or "256" with a YouTube Music
        # Premium sign-in (`account.connect` service youtube).
        "song_quality": song_quality(),
        "song_qualities": list(SONG_QUALITIES),
    }


def _youtube_account() -> dict[str, Any]:
    """This profile's YouTube sign-in, for `account.status` (2026-12-07, for Premium; any
    account's since 2026-12-26): the browser it's read from and what the last check found.
    Nothing of the sign-in itself is kept, so there's nothing more to give."""
    found = youtube_sign_in() or {}
    return {
        "signed_in": bool(found),
        "browser": found.get("browser"),
        "premium": found.get("premium") if isinstance(found.get("premium"), bool) else None,
        "works": found.get("works") if isinstance(found.get("works"), bool) else None,
        "checked_at": found.get("checked_at"),
        "browsers": [{"id": b, "name": youtube.browser_name(b)} for b in youtube.PREMIUM_BROWSERS],
    }


def _answered_aside(message: dict[str, Any]) -> bool:
    """A request answered on a thread of its own, so the app's others don't wait behind
    it: a lookup (`SLOW_METHODS`), a plan that takes a while (`PLANS_ASIDE`: the 256 swap's
    reads every download's tags, 2026-12-07; a download's may look its song up, and Find
    Missing Lyrics' reads every song, and the playing song's lyrics waited behind them,
    2026-12-24), the app's Refresh, which looks at every song on the disk before it answers,
    or the library's warnings, for which macOS is asked."""
    method, params = message.get("method"), message.get("params")
    if method in SLOW_METHODS:
        return True
    if not isinstance(params, dict):
        return False
    return (method == "plan.create" and params.get("kind") in PLANS_ASIDE) or (
        (method == "library.tracks" and params.get("look") is True)
        or (method == "library.status" and params.get("warnings") is True)
    )


def _is_waited_on(method: str, params: dict[str, Any]) -> bool:
    """Whether someone is looking at the screen waiting for this one (`WAITED_ON`, and a
    Download they pressed)."""
    return method in WAITED_ON or (method == "plan.create" and params.get("kind") == "download")


def _note_if_slow(method: str, seconds: float) -> None:
    """A request that took a second or more is logged, by its method's name alone (2026-12-09:
    the owner's openings took from 13 s to over 3 minutes, and nothing said which request
    the time went on). Never its params: they may name a song, a file or an address."""
    if seconds >= SLOW_CALL_LOG_S:
        log.info("rpc: %s took %.1f s", method, seconds)


def _now() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


class Stop(BaseException):
    """SIGTERM: leave the read loop and shut down. A BaseException, so no request
    handler's `except Exception` swallows it."""


class RpcError(Exception):
    def __init__(self, code: int, message: str, data: dict[str, Any] | None = None) -> None:
        super().__init__(message)
        self.code, self.message, self.data = code, message, data


def error_for(exc: BaseException) -> RpcError:
    """The engine's exceptions as JSON-RPC errors."""
    if isinstance(exc, RpcError):
        return exc
    if isinstance(exc, LibraryLockedError):
        return RpcError(LOCKED, exc.message)
    if isinstance(exc, OutsideLibraryError):
        return RpcError(OUTSIDE, exc.message)
    if isinstance(exc, ToolMissingError):
        return RpcError(TOOL_MISSING, exc.message, {"tool": getattr(exc, "tool", None)})
    if isinstance(exc, OfflineError):
        return RpcError(USER_ERROR, exc.message)  # the internet, not the service: no pause
    if isinstance(exc, YouTubeBlockedError) and not isinstance(exc, SignInError):
        resume = getattr(exc, "resume_at", None)
        return RpcError(YOUTUBE_PAUSED, exc.message,
                        {"resume_at": resume.isoformat() if resume else None})  # fmt: skip
    if isinstance(exc, PlanOutOfDateError):
        return RpcError(PLAN_OUT_OF_DATE, exc.message)
    if isinstance(exc, NotFoundError):
        return RpcError(NOT_FOUND, exc.message)
    if isinstance(exc, addons.AddonError) and exc.has_none:
        return RpcError(USER_ERROR, exc.message, {"has_none": True})
    if isinstance(exc, MusicOrgError):
        return RpcError(USER_ERROR, exc.message)
    log.error("Unexpected error in an RPC request", exc_info=exc)
    path = logging_setup.log_file()
    return RpcError(
        INTERNAL,
        f"Something unexpected went wrong ({type(exc).__name__}: {exc}).",
        {"log": str(path) if path else None},
    )


# ---- the transport ---------------------------------------------------------------------


class ProtocolOut:
    """The protocol's own copy of stdout: a duplicated file descriptor, written with
    os.write. (Not a file on disk, so it needs no fileops; it's opened with no `open()`.)"""

    def __init__(self, fd: int) -> None:
        self.fd = fd

    def write(self, data: bytes) -> int:
        view = memoryview(data)
        while view:
            view = view[os.write(self.fd, view) :]
        return len(data)

    def flush(self) -> None:
        pass  # os.write doesn't buffer


def protect_stdout() -> ProtocolOut:
    """The protocol's own copy of stdout. File descriptor 1 then points at stderr, so
    nothing else (not even a child process) can write into the protocol stream."""
    sys.stdout.flush()
    proto = ProtocolOut(os.dup(1))
    os.dup2(2, 1)
    sys.stdout = sys.stderr
    return proto


class Writer:
    """Writes whole JSON lines, one at a time."""

    def __init__(self, stream: IO[bytes] | ProtocolOut) -> None:
        self._stream = stream
        self._lock = threading.Lock()

    def send(self, message: dict[str, Any]) -> None:
        # (One that couldn't be written ended the thread that was answering, and the app waited for
        # that answer for good: 2026-12-24.)
        line = as_json(message, default=str) + b"\n"
        with self._lock:
            try:
                self._stream.write(line)
                self._stream.flush()
            except (BrokenPipeError, ValueError, OSError):
                pass  # the app has gone; shutdown follows from stdin closing

    def notify(self, method: str, params: dict[str, Any]) -> None:
        self.send({"jsonrpc": PROTOCOL, "method": method, "params": params})


# ---- params ----------------------------------------------------------------------------


def need(params: dict[str, Any], name: str, kind: type | tuple[type, ...]) -> Any:
    if name not in params:
        raise RpcError(INVALID_PARAMS, f"The parameter {name!r} is missing.")
    return want(params, name, kind)


def _profile_of(params: dict[str, Any]) -> str:
    profile = need(params, "profile", str)
    if not is_profile_id(profile):
        raise RpcError(INVALID_PARAMS, "profile should be one of the app's profile ids.")
    return profile


def want(
    params: dict[str, Any], name: str, kind: type | tuple[type, ...], default: Any = None
) -> Any:
    value = params.get(name, default)
    if value is None:
        return default
    kinds = kind if isinstance(kind, tuple) else (kind,)
    if isinstance(value, bool) and bool not in kinds:
        raise RpcError(INVALID_PARAMS, f"The parameter {name!r} has the wrong type.")
    if not isinstance(value, kinds):
        names = " or ".join(k.__name__ for k in kinds)
        raise RpcError(INVALID_PARAMS, f"The parameter {name!r} should be a {names}.")
    return value


def _addons(listed: list[dict[str, Any]]) -> dict[str, Any]:
    """The owner's add-ons, as every method that reads or changes the list answers, with what the
    app's own that couldn't be read yet have lists of (`addons.unread`)."""
    return {"addons": listed, "unread": addons.unread()}


def _genre_reading(value: Any) -> dict[str, Any] | None:
    """`addon.catalog`'s `reading` (2026-11-11), as the last page's answer gave it: which
    genre's list a list by two genres is being read through (or none yet) and how many
    titles a page. Anything else is taken as no reading at all, so the list is read from
    each genre's side again, which is never wrong, only slower."""
    if not isinstance(value, dict):
        return None
    genre, step = value.get("genre"), value.get("step")
    if genre is not None and not (isinstance(genre, str) and genre.strip()):
        return None
    if isinstance(step, bool) or not isinstance(step, int) or step < 1:
        return None
    return {"genre": genre.strip() if genre else None, "step": step}


# ---- the server ------------------------------------------------------------------------


class _Telling:
    """Tells the app of something at most every so often, and never not at all: one held back is
    told when its time comes (2026-12-30: a swap that ended within half a minute of the one before
    was told with a later one, and until then that song, under its new name, was passed over or
    wouldn't play)."""

    def __init__(self, every: float, tell: Callable[[], None]) -> None:
        self._every, self._tell = every, tell
        self._told: float | None = None
        self._later: threading.Timer | None = None
        self._lock = threading.Lock()

    def __call__(self) -> None:
        with self._lock:
            if self._later is not None:
                return  # it will be told, and what's told then is how things are by then
            waits = 0.0
            if self._told is not None:
                waits = self._every - (time.monotonic() - self._told)
            if waits > 0:
                self._later = threading.Timer(waits, self._say)
                self._later.daemon = True
                self._later.start()
                return
        self._say()

    def _say(self) -> None:
        with self._lock:
            self._told, self._later = time.monotonic(), None
        self._tell()

    def settle(self) -> None:
        """All of it is about to be told another way: nothing more is said later."""
        with self._lock:
            if self._later is not None:
                self._later.cancel()
                self._later = None


@dataclass
class _Job:
    job_id: str
    kind: str
    thread: threading.Thread


# What someone is looking at the screen waiting for: a search they typed, a page they
# opened. Its look-ups take the rate limiter's next turn, ahead of a batch already in
# line (`youtube.waited_on`). Playing a song or video does the same, in `youtube` itself.
WAITED_ON = frozenset({
    "search.ytmusic", "video.search", "channel.search", "channel.videos",
    "artist.search", "artist.info", "artist.songs", "artist.album",
})  # fmt: skip

# What begins (or goes on with) downloading or converting a film: the computer is kept awake
# from then until it's done (2026-12-23), as it is while the queue downloads songs.
AWAKE_AFTER = frozenset({
    "torrent.keep", "stream.keep", "page.keep", "browser.start", "browser.part",
    "browser.done", "media.convert",
})  # fmt: skip


class Server:
    """Handles requests; `run()` reads them until stdin closes."""

    def __init__(self, reader: IO[bytes], writer: Writer) -> None:
        self.reader, self.writer = reader, writer
        self.lib: library.Library | None = None
        self.greeted = False
        self.stopping = threading.Event()
        # Told to stop, or the read loop is over: a SIGTERM changes nothing now (`_heed_sigterm`).
        self.leaving = False
        self._shut = False  # `shutdown` has begun: once is enough
        # Called as stopping begins: `serve` makes sure the engine is gone in the end.
        self.on_stopping: Callable[[], None] | None = None
        self._busy_lock = threading.Lock()
        self._job: _Job | None = None
        self._job_counter = 0
        self._queue_thread: threading.Thread | None = None
        # Set when the queue is given work while its worker runs (`start_queue`, `queue.run`).
        self._queue_wake = threading.Event()
        self._rebuilding = threading.Event()  # the index is being made again: the queue waits
        # The worker's stops on a problem in a row, and what `queue.state` says of the last.
        self._worker_stops = 0
        self._worker_problem: tuple[str, datetime | None] | None = None
        # The songs looked at on the disk (`_look`): held by the one look there is at a time,
        # and by the index being made again.
        self._looking = threading.Lock()
        self._look_first = threading.Event()  # a Refresh is waiting: a look behind gives way
        self._look_lock = threading.Lock()
        self._look_thread: threading.Thread | None = None
        self._missed_thread: threading.Thread | None = None  # looking again for songs missed
        self._looked: tuple[float, float] | None = None  # when the last ended; how long it took
        self._queue_lock = threading.Lock()
        self._resume_wait = 0  # counts the waits to start the queue again; the newest wins
        self._share: sharing.Share | None = None  # the library shared at home, while it's on
        # A child's profile: only clean songs are looked up. The app says so each time it
        # opens (`kids.set`); the engine keeps no "on" of its own.
        self._kids = {"on": False, "allow_explicit": False, "videos": False}
        # Whether the app has said yet (2026-10-17): until it has, a film for adults is
        # never named to a device, in case this is a child's profile.
        self._kids_said = False
        self._films: torrents.Player | None = None  # films playing from torrents, if any
        # The torrents of the downloads under way on this Mac, every profile's, as the app
        # says (`torrent.keeping`): what's arrived of them is never cleared from the cache.
        # Until it has said, the films' cache isn't cleared at all.
        self._keeping: tuple[str, ...] = ()
        self._keeping_said = threading.Event()
        # Films being downloaded from a plugin's web address (2026-10-17), if any.
        self._fetcher: fetch.Fetcher | None = None
        self._fetcher_lock = threading.Lock()  # asked for from two lines: made once
        self._converter: convert.Converter | None = None  # a kept film being converted
        self._converter_lock = threading.Lock()  # two asked for at once: made once
        self._day = costs.Day()  # since the last line about what the engine costs
        self._awake = tools.AwakeWhile(
            self._films_at_work, "A film is being downloaded or converted"
        )
        self._transfer = transfer.Runner()  # a profile's export or import under way
        self._moving: set[str] = set()  # films on their way to another folder (`media.move`)
        self._moved = threading.Condition()  # one of them has got there, or hasn't
        self._relay: relay.Relay | None = None  # long videos' playlists, if any were asked for
        # The watching's and the films' own lanes (`LANE_OF`), by name: each one's requests,
        # answered in the order they came by one thread, made when the first arrives.
        self._lanes: dict[str, SimpleQueue[dict[str, Any]]] = {}
        self._lanes_lock = threading.Lock()
        # Requests being answered now, and when the last one was (`_quiet_for`).
        self._answering = 0
        self._answered_at = time.monotonic()
        self._answering_lock = threading.Lock()
        self.methods: dict[str, Callable[[dict[str, Any]], Any]] = {
            "engine.hello": self.engine_hello,
            "library.init": self.library_init,
            "library.open": self.library_open,
            "library.status": self.library_status,
            "library.removed": self.library_removed,
            "library.set_aside": self.library_set_aside,
            "library.put_back": self.library_put_back,
            "library.tracks": self.library_tracks,
            "library.rebuild": self.library_rebuild,
            "library.lyrics": self.library_lyrics,
            "listening.get": self.listening_get,
            "listening.favourite": self.listening_favourite,
            "listening.played": self.listening_played,
            "listening.listened": self.listening_listened,
            "listening.heard": self.listening_heard,
            "listening.move": self.listening_move,
            "playlist.create": self.playlist_create,
            "playlist.rename": self.playlist_rename,
            "playlist.delete": self.playlist_delete,
            "playlist.restore": self.playlist_restore,
            "playlist.set_tracks": self.playlist_set_tracks,
            "playlist.export": self.playlist_export,
            "playlist.add_arriving": self.playlist_add_arriving,
            "sources.add": self.sources_add,
            "sources.list": self.sources_list,
            "sources.scan": self.sources_scan,
            "match.run": self.match_run,
            "review.list": self.review_list,
            "review.decide": self.review_decide,
            "plan.create": self.plan_create,
            "plan.get": self.plan_get,
            "plan.apply": self.plan_apply,
            "queue.status": self.queue_status,
            "queue.pause": self.queue_pause,
            "queue.resume": self.queue_resume,
            "queue.try_now": self.queue_try_now,
            "journal.batches": self.journal_batches,
            "journal.undo": self.journal_undo,
            "search.ytmusic": self.search_ytmusic,
            "youtube.stream": self.youtube_stream,
            "search.soundcloud": self.search_soundcloud,
            "search.uploads": self.search_uploads,
            "youtube.video": self.youtube_video,
            "lyrics.find": self.lyrics_find,
            "lyrics.for_video": self.lyrics_for_video,
            "lyrics.time": self.lyrics_time,
            "discover.suggest": self.discover_suggest,
            "discover.remixes": self.discover_remixes,
            "discover.playlists": self.discover_playlists,
            "import.playlist": self.import_playlist,
            "import.playlists": self.import_playlists,
            "account.status": self.account_status,
            "account.sign_in": self.account_sign_in,
            "account.connect": self.account_connect,
            "account.sign_out": self.account_sign_out,
            "import.find": self.import_find,
            "import.folder": self.import_folder,
            "artist.search": self.artist_search,
            "artist.info": self.artist_info,
            "artist.songs": self.artist_songs,
            "artist.album": self.artist_album,
            "queue.jobs": self.queue_jobs,
            "queue.tally": self.queue_tally,
            "queue.copied": self.queue_copied,
            "queue.downloads": self.queue_downloads,
            "queue.dismiss": self.queue_dismiss,
            "queue.retry": self.queue_retry,
            "settings.get": self.settings_get,
            "settings.set": self.settings_set,
            "kids.set": self.kids_set,
            "addon.list": self.addon_list,
            "addon.add": self.addon_add,
            "addon.remove": self.addon_remove,
            "addon.order": self.addon_order,
            "addon.mark": self.addon_mark,
            "addon.restore": self.addon_restore,
            "addon.read_again": self.addon_read_again,
            "addon.catalog": self.addon_catalog,
            "addon.search": self.addon_search,
            "addon.details": self.addon_details,
            "addon.streams": self.addon_streams,
            "addon.subtitles": self.addon_subtitles,
            "addon.subtitle_text": self.addon_subtitle_text,
            "video.search": self.video_search,
            "channel.videos": self.channel_videos,
            "channel.search": self.channel_search,
            "channel.follow": self.channel_follow,
            "channel.followed": self.channel_followed,
            "torrent.play": self.torrent_play,
            "torrent.status": self.torrent_status,
            "torrent.scrape": self.torrent_scrape,
            "torrent.keep": self.torrent_keep,
            "torrent.stop_keeping": self.torrent_stop_keeping,
            "torrent.keeping": self.torrent_keeping,
            "stream.keep": self.stream_keep,
            "stream.status": self.stream_status,
            "stream.stop": self.stream_stop,
            "page.videos": self.page_videos,
            "page.keep": self.page_keep,
            "browser.start": self.browser_start,
            "browser.part": self.browser_part,
            "browser.progress": self.browser_progress,
            "browser.done": self.browser_done,
            "profile.contents": self.profile_contents,
            "profile.export": self.profile_export,
            "profile.import": self.profile_import,
            "profile.transfer": self.profile_transfer,
            "media.convert": self.media_convert,
            "media.converting": self.media_converting,
            "media.stop_converting": self.media_stop_converting,
            "media.trash": self.media_trash,
            "media.move": self.media_move,
            "torrent.stop": self.torrent_stop,
            "sharing.status": self.sharing_status,
            "sharing.set": self.sharing_set,
            "sharing.pair": self.sharing_pair,
            "sharing.setup": self.sharing_setup,
            "sharing.profiles": self.sharing_profiles,
            "sharing.stop_pairing": self.sharing_stop_pairing,
            "sharing.forget": self.sharing_forget,
            "sharing.forget_profile": self.sharing_forget_profile,
            "sharing.device_films": self.sharing_device_films,
            "sharing.film_titles": self.sharing_film_titles,
            "sharing.want": self.sharing_want,
            "watching.set": self.watching_set,
            "watching.sent": self.watching_sent,
            "watching.done": self.watching_done,
            "records.copy": self.records_copy,
            "records.copies": self.records_copies,
            "records.read": self.records_read,
            "tmdb.status": self.tmdb_status,
            "tmdb.connect": self.tmdb_connect,
            "tmdb.forget": self.tmdb_forget,
            "tmdb.facts": self.tmdb_facts,
            "tmdb.catalog": self.tmdb_catalog,
            "tmdb.details": self.tmdb_details,
            "tmdb.genres": self.tmdb_genres,
            "tmdb.episodes": self.tmdb_episodes,
            "tmdb.search": self.tmdb_search,
            "tmdb.recommendations": self.tmdb_recommendations,
            "tmdb.person": self.tmdb_person,
            "tmdb.imdb": self.tmdb_imdb,
            "tmdb.calendar": self.tmdb_calendar,
        }

    # -- the loop --

    def run(self) -> int:
        # What arrived of a film last played over a day ago goes; and of a film a device was
        # sending and had no part for two days; and of a film downloaded from a plugin's
        # address, untouched for two days. Each time the engine starts, and every hour after
        # (`sweep_caches`).
        threading.Thread(target=self._sweep_every_hour, daemon=True, name="caches").start()
        threading.Thread(target=self._care_for_index, daemon=True, name="index-care").start()
        try:
            # Looked at before each wait too: Python throws away a Stop raised while it's
            # tidying an object away.
            while not self.stopping.is_set():
                raw = self.reader.readline()
                if not raw or self.stopping.is_set():
                    break
                self.handle_line(raw)
            self.leaving = True
        except Stop:
            log.info("serve: stopping (SIGTERM)")
        finally:
            self.leaving = True
            self.shutdown()
        return 0

    def handle_line(self, raw: bytes) -> None:
        text = raw.decode("utf-8", errors="replace").strip()
        if not text:
            return
        try:
            message = json.loads(text)
        except ValueError:
            self._error(None, RpcError(PARSE_ERROR, "That line isn't JSON."))
            return
        if isinstance(message, list):
            self._error(None, RpcError(INVALID_REQUEST, "Batch requests (arrays) aren't accepted."))
            return
        if isinstance(message, dict) and self.greeted:
            method = message.get("method")
            lane = LANE_OF.get(method) if isinstance(method, str) else None
            if lane is not None:
                self._in_lane(lane, message)
                return
        if isinstance(message, dict) and _answered_aside(message) and self.greeted:
            # A YouTube lookup takes seconds: answer it from its own thread, so the app's
            # other requests (lyrics, a favourite) aren't kept waiting behind it.
            threading.Thread(target=self._answer, args=(message,), daemon=True).start()
            return
        self._answer(message)

    def _answer(self, message: Any) -> None:
        reply = self.handle(message)
        if reply is not None:
            self.writer.send(reply)

    def _in_lane(self, name: str, message: dict[str, Any]) -> None:
        """A request of the watching's or the films', answered after the ones before it on
        that lane's own thread (`LANE_OF`): the app's other requests never wait behind it,
        nor it behind them."""
        with self._lanes_lock:
            lane = self._lanes.get(name)
            if lane is None:
                lane = self._lanes[name] = SimpleQueue()
                threading.Thread(
                    target=self._answer_lane, args=(lane,), name=name, daemon=True
                ).start()
            lane.put(message)

    def _answer_lane(self, lane: SimpleQueue[dict[str, Any]]) -> None:
        while not self.stopping.is_set():
            message = lane.get()
            drained = message.get(_DRAINED)
            if isinstance(drained, threading.Event):
                drained.set()  # everything before it has been answered (`_drain`)
                continue
            self._answer(message)

    def _drain(self, lanes: dict[str, float]) -> None:
        """What the app sent on these lanes before it closed the engine is answered (the
        watching: written) before the engine stops, as the main line's requests are: each for
        up to its seconds, all counted from now (2026-12-25: they were waited for one after
        another, sixteen seconds in all)."""
        began, waiting = time.monotonic(), []
        for name, wait_s in lanes.items():
            with self._lanes_lock:
                lane = self._lanes.get(name)
            if lane is not None:
                drained = threading.Event()
                lane.put({_DRAINED: drained})
                waiting.append((name, wait_s, drained))
        for name, wait_s, drained in waiting:
            if not drained.wait(max(0.0, began + wait_s - time.monotonic())):
                log.warning(
                    "serve: the %s requests sent last weren't all done in %.0f s", name, wait_s
                )

    def handle(self, message: Any) -> dict[str, Any] | None:
        """One request → its response (None for a notification from the app)."""
        request_id = message.get("id") if isinstance(message, dict) else None
        try:
            if not isinstance(message, dict) or message.get("jsonrpc") != PROTOCOL or not (
                isinstance(message.get("method"), str)
            ):  # fmt: skip
                raise RpcError(INVALID_REQUEST, "That isn't a JSON-RPC 2.0 request.")
            method = message["method"]
            params = message.get("params", {})
            if params is None:
                params = {}
            if not isinstance(params, dict):
                raise RpcError(INVALID_PARAMS, "Params must be an object.")
            handler = self.methods.get(method)
            if handler is None:
                raise RpcError(METHOD_NOT_FOUND, f"There's no method called {method!r}.")
            if not self.greeted and method != "engine.hello":
                raise RpcError(INVALID_REQUEST, "Send engine.hello first.")
            if self.stopping.is_set():
                raise RpcError(USER_ERROR, "The engine is shutting down.")
            began = time.monotonic()
            with self._answering_lock:
                self._answering += 1
            try:
                if _is_waited_on(method, params):
                    with youtube.waited_on():
                        result = handler(params)
                else:
                    result = handler(params)
                if method in AWAKE_AFTER:
                    self._awake.look()
                if method in KNOWS_THE_OWNERS:
                    self._look_again(LOOK_FOR_LOOK_UPS_S)
            finally:
                ended = time.monotonic()
                _note_if_slow(method, ended - began)
                with self._answering_lock:
                    self._answering -= 1
                    self._answered_at = ended
        except Exception as exc:  # every error becomes a reply, never a crash
            if "id" not in (message if isinstance(message, dict) else {}):
                return None
            return self._error_reply(request_id, error_for(exc))
        if isinstance(message, dict) and "id" not in message:
            return None
        return {"jsonrpc": PROTOCOL, "id": request_id, "result": result}

    def _error_reply(self, request_id: Any, err: RpcError) -> dict[str, Any]:
        body: dict[str, Any] = {"code": err.code, "message": err.message}
        if err.data is not None:
            body["data"] = err.data
        return {"jsonrpc": PROTOCOL, "id": request_id, "error": body}

    def _error(self, request_id: Any, err: RpcError) -> None:
        self.writer.send(self._error_reply(request_id, err))

    def shutdown(self) -> None:
        """Stop taking work, give the queue's job 10 s, release the lock."""
        if self._shut:
            return
        self._shut = True
        if self.on_stopping is not None:
            self.on_stopping()  # `SHUTDOWN_LIMIT_S` is counted from here, for all of it
        if not self.stopping.is_set():
            # (Once stopping, a request is refused.)
            self._drain({"film": FILM_DRAIN_S, "plans": FILM_DRAIN_S, "records": FILM_DRAIN_S,
                         "watching": SHUTDOWN_GRACE_S})  # fmt: skip
        self.stopping.set()
        when_put_aside(None)
        spotify.cancel_sign_in()  # stop listening for a sign-in nobody finished
        self._stop_sharing()  # first of all: nothing is shared once the app has gone
        # The sync's watching and last syncs, kept only in memory till now: before the films,
        # which on a slow disk can take longer to end than the engine has (2026-12-25).
        sharing.flush()
        self._awake.stop()
        self._stop_films()  # and no torrent is left joined (what arrived stays its day)
        if self._fetcher is not None:
            self._fetcher.stop_all()  # nor any download from an address (what came is noted)
        if self._converter is not None:
            self._converter.stop()  # nor a film half converted
        with self._moved:  # nor one half moved to another drive
            self._moved.wait_for(lambda: not self._moving, timeout=IMPORT_STOP_S)
        if ((self._transfer.status()["working"]) or {}).get("kind") == "import":
            self._transfer.wait(IMPORT_STOP_S)  # nor one an import had half copied
        if self._relay is not None:
            self._relay.stop()  # nor any long video's playlist left to be read
            self._relay = None
        tmdb.flush()  # what TMDB said in the last moments, kept
        sharing.flush()  # and what has changed of the watching since, if anything has
        deadline = time.monotonic() + SHUTDOWN_GRACE_S
        for thread in (self._queue_thread, self._job.thread if self._job else None):
            if thread is not None and thread.is_alive():
                thread.join(max(0.0, deadline - time.monotonic()))
        self._say_costs()
        # A look at the songs ends at its next song, with nothing kept (`_look`).
        if self._looking.acquire(timeout=max(0.1, deadline - time.monotonic())):
            self._looking.release()
        if self.lib is not None:
            self.lib.close()
            self.lib = None
        log.info("serve: shut down")

    # -- helpers --

    def _library(self) -> library.Library:
        if self.lib is None:
            raise RpcError(USER_ERROR, "No library is open yet. Call library.open first.")
        return self.lib

    @contextmanager
    def _index(self, write: bool = False) -> Iterator[Any]:
        with open_index(self._library().paths, write=write) as index:
            yield index

    def _start_job(
        self, kind: str, work: Callable[[Callable[..., None]], dict[str, Any]]
    ) -> dict[str, Any]:
        """Run `work(progress)` on a thread; one at a time. Returns {job_id} at once."""
        with self._busy_lock:
            if self._job is not None and self._job.thread.is_alive():
                raise RpcError(BUSY, f"The engine is busy with {self._job.kind}; try again when "
                               "it has finished.")  # fmt: skip
            self._job_counter += 1
            job_id = f"j_{self._job_counter}"
            last = [0.0]

            def progress(done: int, total: int, message: str = "") -> None:
                now = time.monotonic()
                if done < total and now - last[0] < PROGRESS_INTERVAL_S:
                    return
                last[0] = now
                note = {"job_id": job_id, "done": done, "total": total, "message": message}
                self.writer.notify("job.progress", note)

            def target() -> None:
                try:
                    with tools.keep_awake():  # a folder of thousands is hours (2026-12-30)
                        summary = work(progress)
                except Exception as exc:
                    err = error_for(exc)
                    note = {"job_id": job_id, "ok": False, "summary": None, "error": err.message}
                    self.writer.notify("job.finished", note)
                else:
                    self.writer.notify("job.finished", {"job_id": job_id, "ok": True,
                                                        "summary": summary})  # fmt: skip

            thread = threading.Thread(target=target, name=f"job-{kind}", daemon=True)
            self._job = _Job(job_id, kind, thread)
            thread.start()
        return {"job_id": job_id}

    def start_queue(self) -> None:
        """Run the queue on its thread, if it isn't running already; if it is, tell it there's
        new work (2026-12-23: waiting for a retry or the pause between downloads, or just
        finding the queue empty, it didn't hear of it, and an Edit Details or a Delete waited
        up to half an hour, or until something else started the queue)."""
        lib = self._library()
        with self._queue_lock:
            if self._queue_thread is not None and self._queue_thread.is_alive():
                self._queue_wake.set()
                return
            if self.stopping.is_set() or self._rebuilding.is_set():
                return  # (a rebuild starts the queue again when it's done)

            swapped = _Telling(
                SWAP_TELL_EVERY_S,
                lambda: self.writer.notify(
                    "library.changed", {"tracks_added": 0, "tracks_changed": 1}
                ),
            )

            def ended(job: dict[str, Any], job_state: str) -> None:
                # A swapped song has a new file, and often a new name: the app reads the
                # library again as the swap goes, not only when the run stops, hours on. And
                # a song copied in is there to be played (2026-12-24).
                if job["kind"] in ("swap", "adopt") and job_state == "done":
                    swapped()

            def target() -> None:
                # Awake until a wait that follows the run has the computer itself: let go of
                # between the two, one idle past its time could fall asleep there (2026-12-26).
                with tools.keep_awake():
                    while True:
                        self._queue_wake.clear()  # whatever's come so far, this run will see
                        self._worker_problem = None  # running again (its stops still counted)
                        try:
                            # Inside: a queue file that can't be read stops the worker as any
                            # problem does, saying so (2026-12-23: it ended the thread unsaid).
                            self._queue_state()
                            result = queue.run(lib, should_stop=self._queue_should_stop,
                                               ended=ended, wake=self._queue_wake)  # fmt: skip
                        except Exception as exc:
                            log.error("The queue worker stopped: %s", exc, exc_info=exc)
                            self._worker_stopped(exc)
                        else:
                            self._worker_stops, self._worker_problem = 0, None
                            done = result.counts.get("done", 0)
                            if done:
                                swapped.settle()
                                changed = {"tracks_added": 0, "tracks_changed": done}
                                self.writer.notify("library.changed", changed)
                            if result.resume_at is not None:
                                self._resume_queue_at(result.resume_at)
                        try:
                            self._queue_state()
                        except Exception as exc:  # said at the next start: never ends the thread
                            log.error("Couldn't say how the queue stands: %s", exc)
                        with self._queue_lock:
                            # Work given since the run looked last: round again. Else this
                            # thread takes no more (a `start_queue` from now on makes another).
                            if not self._queue_wake.is_set() or self.stopping.is_set():
                                if self._queue_thread is threading.current_thread():
                                    self._queue_thread = None
                                return

            self._queue_thread = threading.Thread(target=target, name="queue", daemon=True)
            self._queue_thread.start()

    def _worker_stopped(self, exc: Exception) -> None:
        """Say that the worker stopped, and start it again in a minute (2026-12-23: it was
        only in the log, and a download stayed "Downloading…" until the app was reopened).
        Five in a row and it's left stopped, saying so."""
        self._worker_stops += 1
        said = (getattr(exc, "message", None) or str(exc) or type(exc).__name__).strip()
        if not said.endswith((".", "!", "?")):
            said += "."
        if self._worker_stops > WORKER_RESTARTS:
            self._worker_problem = (
                f"Downloads stopped on a problem {self._worker_stops} times in a row, and are "
                f"left stopped: {said} Resume them, or close Bear Media and open it again; the "
                "engine's log says more.", None,
            )  # fmt: skip
            return
        at = datetime.now(UTC) + timedelta(seconds=WORKER_RESTART_S)
        self._worker_problem = (
            f"Downloads stopped on a problem: {said} They start again by themselves in a minute.",
            at,
        )
        self._resume_queue_at(at)

    def _with_worker_problem(self, found: dict[str, Any]) -> dict[str, Any]:
        """`queue.status` as the worker's last stop leaves it: held, saying why."""
        problem = self._worker_problem
        if problem is None:
            return found
        reason, at = problem
        return {**found, "state": "held", "reason": reason,
                "resume_at": queue._iso(at) if at is not None else None,
                "time_left_s": None}  # fmt: skip

    def _resume_queue_at(self, when: datetime) -> None:
        """The queue stopped until a known time (the daily limit, a pause by YouTube, a
        retry that isn't due yet): start it again then, by itself, so downloads asked
        for at night carry on without anyone clicking. Only the newest wait counts. The
        clock is looked at every little while rather than slept through, so a computer
        that was asleep at the time starts the queue when it wakes. Through a wait of up to
        three hours it's kept awake, as while the queue downloads (2026-12-26: a Mac that
        sleeps when it's left idle slept through a rest of an hour, and the list stood
        still until somebody came back): for as long as something waits."""
        with self._queue_lock:
            self._resume_wait += 1
            mine = self._resume_wait
        # The time to wait is measured too (2026-12-23: a clock put back meanwhile held the
        # queue that much longer), capped at the longest the queue ever stops for, and
        # whichever comes first starts it. The clock still counts: a computer that was
        # asleep (which the measure doesn't count) starts the queue when it wakes.
        try:
            longest = queue.longest_wait().total_seconds()
        except Exception:  # the settings can't be read: a day, at most
            longest = (queue.DAY + queue.CLOCK_SLACK).total_seconds()
        until = time.monotonic() + min(max(0.0, (when - _wall_now()).total_seconds()), longest)

        short = when - _wall_now() <= AWAKE_THROUGH

        def came(still: Callable[[], bool] | None = None) -> bool | None:
            """Wait for the time: True when it has come, False when this wait is over for
            another reason, and None when `still`, asked now and then, says no."""
            looked = time.monotonic()
            while not self.stopping.is_set() and self._resume_wait == mine:
                left = min((when - _wall_now()).total_seconds(), until - time.monotonic())
                if left <= 0:
                    return True
                if still is not None and time.monotonic() - looked >= AWAKE_LOOK_S:
                    looked = time.monotonic()
                    if not still():
                        return None
                self.stopping.wait(min(left, RESUME_CHECK_S))
            return False

        taken = threading.Event()  # the computer is this wait's now, or may sleep

        def wait() -> None:
            over = None
            keep = short and self._work_waits()
            with tools.keep_awake() if keep else nullcontext():
                taken.set()
                self.stopping.wait(RESUME_LEAST_S)  # never straight round again
                if keep:
                    over = came(self._work_waits)
                    if over:
                        self.start_queue()
                        self.stopping.wait(AWAKE_OVERLAP_S)  # until the run has the computer
            if over is None and came():
                self.start_queue()

        threading.Thread(target=wait, name="queue-resume", daemon=True).start()
        taken.wait(AWAKE_OVERLAP_S)

    def _work_waits(self) -> bool:
        """Whether anything is queued that will go on by itself (`goes_on_after_a_wait`)."""
        lib = self.lib
        if lib is None:
            return False
        try:
            return queue.goes_on_after_a_wait(lib.paths)
        except Exception as exc:  # said by whatever else reads it
            log.info("Whether anything waits in the queue wasn't found out: %s", exc)
            return False

    def _queue_state(self) -> None:
        if self.lib is None:
            return
        try:
            found = queue.status(self.lib.paths)
        except Exception:
            if self._worker_problem is None:
                raise
            found = {"state": "held", "reason": None, "resume_at": None}  # said below
        found = self._with_worker_problem(found)
        self.writer.notify("queue.state", {"state": found["state"], "reason": found["reason"],
                                           "resume_at": found["resume_at"]})  # fmt: skip

    def _review_changed(self) -> None:
        with self._index() as index:
            counts = index.counts_by_state()
        self.writer.notify("review.changed", {"review": counts.get("review", 0),
                                              "not_found": counts.get("not_found", 0)})  # fmt: skip

    # -- methods: engine and library --

    def engine_hello(self, params: dict[str, Any]) -> dict[str, Any]:
        client = need(params, "client", str)
        client_version = want(params, "client_version", str, "")
        self.greeted = True
        when_put_aside(lambda said: self.writer.notify("settings.put_aside", said))
        log.info("serve: hello from %s %s", client, client_version)
        return {
            "engine_version": __version__,
            "schema_version": tags.SCHEMA_VERSION,
            "ytdlp_version": _version("yt-dlp"),
            # The one Go Back to the One Before goes to, once it's been updated (2026-12-24).
            "ytdlp_before": doctor.version_before(),
            "ytmusicapi_version": _version("ytmusicapi"),
            "capabilities": sorted(self.methods),
        }

    def library_init(self, params: dict[str, Any]) -> dict[str, Any]:
        root = Path(need(params, "root", str)).expanduser()
        if self.lib is not None:
            raise RpcError(USER_ERROR, "A library is already open; this engine serves one.")
        result = library.init(root, command="serve")
        return {"status": "exists" if result.already_library else "created",
                "warnings": result.warnings}  # fmt: skip

    def library_open(self, params: dict[str, Any]) -> dict[str, Any]:
        root = Path(need(params, "root", str)).expanduser()
        if self.lib is not None:
            if library.root_path(root) == self.lib.root:
                return {"status": "open"}
            raise RpcError(USER_ERROR, "Another library is already open; restart the engine to "
                           "change libraries.")  # fmt: skip
        self.lib = library.open(root, write=True, command="musicorg serve")
        self._join_arrived(self.lib)
        self.start_queue()
        return {"status": "open"}

    def _join_arrived(self, lib: library.Library) -> None:
        """Songs waiting to join a playlist that arrived with nobody to say so (2026-12-24:
        the engine stopped as one was put in place, or an older version downloaded it) join
        it as the library opens. It never stops the library opening."""
        try:
            waiting = listening.all_waiting(lib)
            if waiting:
                listening.arrived_all(lib, self._songs_here(waiting))
        except MusicOrgError as exc:
            log.warning("Songs waiting to join a playlist weren't looked for: %s", exc.message)
        except Exception:  # (2026-12-25: the library was open, and its queue never started)
            log.exception("Songs waiting to join a playlist weren't looked for")

    def _songs_here(self, video_ids: Iterable[str]) -> dict[str, str]:
        """The track ids of the songs among these video ids that are in the library."""
        with self._index() as index:
            rows = browse.not_gone(self._library(), index.library_tracks_of_videos(video_ids))
        here: dict[str, str] = {}
        for row in rows:
            if isinstance(row.get("musicorg_id"), str) and not naming.is_video_path(
                row["rel_path"]
            ):
                here.setdefault(row["source_id"], row["musicorg_id"])
        return here

    def library_removed(self, params: dict[str, Any]) -> dict[str, Any]:
        """The downloads deleted from the library whose files were kept: a log."""
        return {"removed": pipeline.removed(self._library())}

    def library_set_aside(self, params: dict[str, Any]) -> dict[str, Any]:
        """How much room the files in `_Replaced/` take: asked for when Settings is opened."""
        return status.set_aside(self._library().paths)

    def library_put_back(self, params: dict[str, Any]) -> dict[str, Any]:
        """One of them put back in the library: that batch undone, here and now (it's a
        file or three), so what went wrong is said in the answer."""
        batch_id = need(params, "batch_id", str)
        lib = self._library()
        with self._busy_lock:
            if self._job is not None and self._job.thread.is_alive():
                raise RpcError(BUSY, f"The engine is busy with {self._job.kind}; try again when "
                               "it has finished.")  # fmt: skip
        result = pipeline.put_back(lib, batch_id).to_dict()
        back = sum(op["status"] == "done" for op in result["operations"])
        note = {"batch_id": batch_id, "tracks_added": back, "tracks_changed": 0}
        self.writer.notify("library.changed", note)
        self.writer.notify("listening.changed", {})  # its heart, plays and playlists are back
        return {"removed": pipeline.removed(lib)}

    def library_status(self, params: dict[str, Any]) -> dict[str, Any]:
        """How the library stands. Its warnings are looked for only when they're asked for
        (`warnings`, 2026-12-23): the app reads this after every change, and showed none."""
        lib = self._library()
        warnings = want(params, "warnings", bool) or False
        found = status.get_status(lib.root, brief=True, warnings=warnings)
        return {"items_by_state": found["items_by_state"], "tracks": found["tracks"],
                "only_copy": found.get("only_copy", 0), "queue": found["queue"],
                "warnings": found["warnings"]}  # fmt: skip

    def library_rebuild(self, params: dict[str, Any]) -> dict[str, Any]:
        """The index made again, as `musicorg index rebuild` does (2026-12-23: the app had no
        way to mend an index that can't be read). The queue waits meanwhile: the download
        under way, if one is, finishes first."""
        lib = self._library()

        def work(progress: Callable[..., None]) -> dict[str, Any]:
            self._rebuilding.set()
            try:
                worker = self._queue_thread
                if worker is not None and worker.is_alive():
                    progress(0, 1, "Waiting for the download under way to finish…")
                    while worker.is_alive() and not self.stopping.is_set():
                        worker.join(1)
                # The songs are read before the index is touched: stopped meanwhile, it's
                # as it was (2026-12-23).
                stopping = "The engine is stopping, so the index wasn't rebuilt."
                if self.stopping.is_set():
                    raise MusicOrgError(stopping)
                songs = scan.read_library(lib, progress=progress)
                if self.stopping.is_set():
                    raise MusicOrgError(stopping)
                # (A look at the songs under way ends at its next one.)
                with self._looking, open_for_rebuild(lib.paths) as index:
                    done = scan.rebuild(lib, index, progress=progress, songs=songs)
            finally:
                self._rebuilding.clear()
                self.start_queue()  # whether it worked or not
            changed = {"tracks_added": 0, "tracks_changed": done.library_tracks}
            self.writer.notify("library.changed", changed)
            return done.to_dict()

        return self._start_job("library.rebuild", work)

    def _queue_should_stop(self) -> bool:
        return self.stopping.is_set() or self._rebuilding.is_set()

    def library_tracks(self, params: dict[str, Any]) -> dict[str, Any]:
        """The list of songs, from the index; the disk is looked at behind it, and what that
        finds is said with `library.changed` (2026-12-23). With `look` (the app's Refresh)
        it's looked at first."""
        lib = self._library()
        look = want(params, "look", bool) or False
        if look:
            self._look_for_missed(lib, self._look(lib, first=True))
            if self.stopping.is_set():
                raise RpcError(USER_ERROR, "The engine is shutting down.")
        with self._index(write=True) as index:
            found = {"root": str(lib.root), "tracks": browse.tracks(lib, index)}
        if not look:
            self._look_again(LOOK_EVERY_S)
        return found

    def _look_again(self, every_s: float) -> None:
        """Look at the library's songs on the disk soon, on a thread of its own, unless a
        look is under way or the last ended less than `every_s` ago (or twenty times as long
        as it took). The app is told only of a difference in what it was given."""
        with self._look_lock:
            if self.stopping.is_set() or self._rebuilding.is_set() or self.lib is None:
                return
            if self._look_thread is not None and self._look_thread.is_alive():
                return
            if self._looked is not None:
                ended, took = self._looked
                if time.monotonic() - ended < max(every_s, LOOK_REST * took):
                    return
            lib = self.lib

            def target() -> None:
                if self.stopping.wait(LOOK_AFTER_S):
                    return
                found = self._look(lib)
                self._say_look(found)
                self._look_for_missed(lib, found)

            self._look_thread = threading.Thread(target=target, name="look", daemon=True)
            self._look_thread.start()

    def _say_look(self, found: browse.Look | None) -> None:
        if found is not None and found.changed and not self.stopping.is_set():
            log.info("library: %d songs aren't as they were last seen", found.changed)
            note = {"tracks_added": 0, "tracks_changed": found.changed}
            self.writer.notify("library.changed", note)

    def _look_for_missed(self, lib: library.Library, found: browse.Look | None) -> None:
        """After a look that missed songs, look for those alone again soon, twice, and tell
        the app of any difference: a folder that was only away for a moment is back in the
        list by itself, and one that's really gone leaves it (`browse.check`)."""
        if found is None or not found.missing:
            return
        with self._look_lock:
            if self.stopping.is_set():
                return
            if self._missed_thread is not None and self._missed_thread.is_alive():
                return

            def target() -> None:
                for pause in LOOK_FOR_MISSED_S:
                    if self.stopping.wait(pause):
                        return
                    self._say_look(self._look(lib, only_missing=True))

            self._missed_thread = threading.Thread(target=target, name="missed", daemon=True)
            self._missed_thread.start()

    def _look(
        self, lib: library.Library, *, first: bool = False, only_missing: bool = False
    ) -> browse.Look | None:
        """One look at every song on the disk (`browse.check`), on this thread, with an index
        connection of its own, or only at those an earlier one missed. None if it was ended
        part way (the engine stopping, the index being made again, or a look the owner asked
        for, `first`, which takes its place) or the index couldn't be read, which is said when
        the list is asked for."""

        def stop() -> bool:
            return self._queue_should_stop() or (not first and self._look_first.is_set())

        if first:
            self._look_first.set()
        try:
            while not self._looking.acquire(timeout=0.2):
                if stop():
                    return None
            try:
                if first:
                    self._look_first.clear()
                if stop():
                    return None
                began = time.monotonic()
                with open_index(lib.paths, write=True) as index:
                    found = browse.check(lib, index, stop, only_missing=only_missing)
                    index.write_back()  # so that closing it holds nobody up
                if found is not None and not only_missing:
                    ended = time.monotonic()
                    self._looked = (ended, ended - began)
                return found
            finally:
                self._looking.release()
        except (MusicOrgError, sqlite3.Error, OSError) as exc:
            log.warning("library: the songs couldn't be looked at just now: %s", exc)
            return None
        finally:
            if first:
                self._look_first.clear()

    def library_lyrics(self, params: dict[str, Any]) -> dict[str, Any]:
        """A song's lyrics. One with no timed lyrics of its own is given the timing worked
        out for it before by what's heard (`lyrics.time`), with how it was timed."""
        lib, path = self._library(), need(params, "path", str)
        found: dict[str, Any] = browse.lyrics(lib, path)
        if found["synced"] is None:
            timed = None
            try:
                with self._index() as index:
                    timed = heard.kept(lib, index, path, found["plain"])
            except (LibraryIndexError, sqlite3.Error) as exc:  # its own words are shown still
                log.warning("lyrics: no kept timing could be looked for: %s", exc)
            if timed is not None:
                found |= {"synced": timed.synced, "how": timed.how, "source": timed.source,
                          "note": timed.note}  # fmt: skip
        return found

    # -- listening: favourites, play counts, playlists (v0.2) --

    def listening_get(self, params: dict[str, Any]) -> dict[str, Any]:
        return listening.get(self._library())

    def listening_favourite(self, params: dict[str, Any]) -> dict[str, Any]:
        """A heart put on a song or taken off, or on many at once (`track_ids`)."""
        on = need(params, "on", bool)
        ids = want(params, "track_ids", list)
        if ids is None:
            ids = [need(params, "track_id", str)]
        elif len(ids) > MAX_HEARTS or not all(isinstance(one, str) for one in ids):
            raise RpcError(INVALID_PARAMS, f"track_ids should be at most {MAX_HEARTS} ids.")
        return {"favourites": listening.set_favourites(self._library(), ids, on)}

    def listening_played(self, params: dict[str, Any]) -> dict[str, Any]:
        return listening.played(self._library(), need(params, "track_id", str))

    def listening_listened(self, params: dict[str, Any]) -> dict[str, Any]:
        """Time the app's own player spent playing a song, added to the song's total."""
        track_id, seconds = need(params, "track_id", str), need(params, "seconds", (int, float))
        return {"seconds": listening.listened(self._library(), track_id, seconds)}

    def listening_heard(self, params: dict[str, Any]) -> dict[str, Any]:
        return listening.heard(self._library(), need(params, "video_id", str))

    def listening_move(self, params: dict[str, Any]) -> dict[str, Any]:
        ids, to = need(params, "track_ids", list), need(params, "to", str)
        if to not in ("library", "downloads"):
            raise RpcError(INVALID_PARAMS, "to should be library or downloads.")
        moved = listening.move(self._library(), ids, to_library=to == "library")
        return {"library": moved}

    def playlist_create(self, params: dict[str, Any]) -> dict[str, Any]:
        name = need(params, "name", str)
        return {"playlists": listening.create_playlist(self._library(), name)}

    def playlist_rename(self, params: dict[str, Any]) -> dict[str, Any]:
        playlist_id, name = need(params, "playlist_id", str), need(params, "name", str)
        return {"playlists": listening.rename_playlist(self._library(), playlist_id, name)}

    def playlist_delete(self, params: dict[str, Any]) -> dict[str, Any]:
        playlist_id = need(params, "playlist_id", str)
        return listening.delete_playlist(self._library(), playlist_id)

    def playlist_restore(self, params: dict[str, Any]) -> dict[str, Any]:
        playlist_id = need(params, "playlist_id", str)
        return listening.restore_playlist(self._library(), playlist_id)

    def playlist_set_tracks(self, params: dict[str, Any]) -> dict[str, Any]:
        playlist_id, ids = need(params, "playlist_id", str), need(params, "track_ids", list)
        was = want(params, "was", list)
        if not all(isinstance(i, str) for i in [*ids, *(was or [])]):
            raise RpcError(INVALID_PARAMS, "track_ids and was should be lists of track ids.")
        lib = self._library()
        return {"playlists": listening.set_playlist_tracks(lib, playlist_id, ids, was=was)}

    def playlist_add_arriving(self, params: dict[str, Any]) -> dict[str, Any]:
        """Songs on their way (already in the download queue) put in a playlist: one
        that's arrived meanwhile goes in now, the rest when each arrives (2026-12-23)."""
        playlist_id = need(params, "playlist_id", str)
        video_ids = need(params, "video_ids", list)
        if not all(isinstance(v, str) for v in video_ids) or len(video_ids) > MAX_ARRIVING:
            raise RpcError(
                INVALID_PARAMS, f"video_ids should be a list of at most {MAX_ARRIVING} ids."
            )
        lib = self._library()
        # The waits first, then what's here already: a song that arrives in between is
        # then either taken by the queue's own `arrived` or found here, never missed.
        listening.wait_for(lib, playlist_id, video_ids)  # checks the ids and the playlist
        here = self._songs_here(video_ids)
        listening.arrived_all(lib, here)  # one save, however many
        waiting = listening.waiting_for(lib, playlist_id)
        return {
            "added": len(here),
            "waiting": waiting,
            "playlists": listening.get(lib)["playlists"],
        }

    def playlist_export(self, params: dict[str, Any]) -> dict[str, Any]:
        playlist_id, path = need(params, "playlist_id", str), need(params, "path", str)
        return playlistfile.export(self._library(), playlist_id, Path(path))

    # -- sources, scan, match --

    def sources_add(self, params: dict[str, Any]) -> dict[str, Any]:
        path = Path(need(params, "path", str))
        with self._index(write=True) as index:
            return {"source": scan.add_source(self._library(), index, path)}

    def sources_list(self, params: dict[str, Any]) -> dict[str, Any]:
        lib = self._library()
        with self._index() as index:
            scanned = index.sources()
        found = []
        for source_id, source in sorted(state.sources(lib.load_state().data).items()):
            found.append({"id": source_id, "path": source.get("path"),
                          "added_at": source.get("added_at"),
                          "scanned_at": scanned.get(source_id, {}).get("scanned_at")})  # fmt: skip
        return {"sources": found}

    def sources_scan(self, params: dict[str, Any]) -> dict[str, Any]:
        ids = want(params, "source_ids", list)
        if ids is not None and not all(isinstance(i, str) for i in ids):
            raise RpcError(INVALID_PARAMS, "source_ids should be a list of source ids.")
        lib = self._library()

        def work(progress: Callable[..., None]) -> dict[str, Any]:
            with open_index(lib.paths, write=True) as index:
                result = scan.scan(lib, index, source_ids=ids, progress=progress)
            self._review_changed()
            return result.to_dict()

        return self._start_job("sources.scan", work)

    def match_run(self, params: dict[str, Any]) -> dict[str, Any]:
        limit = want(params, "limit", int)
        rescan = bool(want(params, "rescan", bool, False))
        if limit is not None and limit < 1:
            raise RpcError(INVALID_PARAMS, "limit must be 1 or more.")
        lib = self._library()

        def work(progress: Callable[..., None]) -> dict[str, Any]:
            def seen(done: int, total: int, seconds_left: float) -> None:
                left = f"about {max(1, round(seconds_left / 60))} min left" if done < total else ""
                progress(done, total, left)

            with open_index(lib.paths, write=True) as index:
                result = match.run(lib, index, limit=limit, rescan=rescan, progress=seen)
            self._review_changed()
            return result.to_dict()

        return self._start_job("match.run", work)

    # -- review --

    def review_list(self, params: dict[str, Any]) -> dict[str, Any]:
        wanted = want(params, "state", str, "review")
        if wanted not in REVIEW_STATES:
            raise RpcError(INVALID_PARAMS, f"state should be one of {', '.join(REVIEW_STATES)}.")
        offset = want(params, "offset", int, 0)
        limit = want(params, "limit", int, 50)
        if offset < 0 or not 1 <= limit <= 500:
            raise RpcError(INVALID_PARAMS, "offset must be 0 or more, and limit 1 to 500.")
        lib = self._library()
        gate = state.gate(lib.load_state().data)
        with self._index() as index:
            folders = scan.source_folders(lib, index)
            items = index.items_in_states([wanted])
            page = [review_item(index, folders, gate, item)
                    for item in items[offset : offset + limit]]  # fmt: skip
        return {"items": page, "total": len(items)}

    def review_decide(self, params: dict[str, Any]) -> dict[str, Any]:
        item_id = need(params, "item_id", str)
        decision = need(params, "decision", str)
        if decision not in RPC_DECISIONS:
            raise RpcError(INVALID_PARAMS, f"decision should be one of {', '.join(RPC_DECISIONS)}.")
        candidate_id = want(params, "candidate_id", str)
        url = want(params, "url", str)
        metadata = want(params, "metadata", dict, {})
        lib = self._library()
        with self._index(write=True) as index:
            video_id = None
            if decision in ("accept", "candidate", "reject"):
                options = index.candidates(item_id)
                if decision == "accept" and candidate_id is None:
                    if not options:
                        raise RpcError(USER_ERROR, "This item has no candidates to accept.")
                    video_id = options[0]["video_id"]
                else:
                    if candidate_id is None:
                        raise RpcError(INVALID_PARAMS, f"{decision} needs a candidate_id.")
                    chosen = next((c for c in options if c["id"] == candidate_id), None)
                    if chosen is None:
                        raise RpcError(NOT_FOUND, f"{candidate_id!r} isn't one of this item's "
                                       "candidates.")  # fmt: skip
                    video_id = chosen["video_id"]
            if decision == "url" and not url:
                raise RpcError(INVALID_PARAMS, "url needs the url parameter.")
            page = {"accept": "use", "candidate": "use"}.get(decision, decision)
            fixes = {k: str(v) for k, v in metadata.items() if isinstance(v, str)}
            review.decide_one(lib, index, item_id, page, video_id=video_id, link=url,
                              fixes=fixes)  # fmt: skip
            item = index.item(item_id)
            assert item is not None
            folders = scan.source_folders(lib, index)
            shown = review_item(index, folders, state.gate(lib.load_state().data), item)
        self._review_changed()
        return {"item": shown}

    # -- plans and the queue --

    def plan_create(self, params: dict[str, Any]) -> dict[str, Any]:
        kind = need(params, "kind", str)
        options = want(params, "options", dict, {})
        lib = self._library()
        with self._index() as index:
            if kind == "replace":
                plan = pipeline.plan_replace(
                    lib, index, only=str(options.get("only", "all-eligible")),
                    limit=want(options, "limit", int), stage_only=bool(options.get("stage_only")),
                )  # fmt: skip
            elif kind == "adopt":
                plan = pipeline.plan_adopt(
                    lib, index, include_not_found=bool(options.get("include_not_found")),
                    matched=bool(options.get("matched")),
                    unconfirmed=bool(options.get("unconfirmed")),
                )  # fmt: skip
            elif kind == "lyrics":
                plan = pipeline.plan_lyrics(lib, index, missing=bool(options.get("missing")),
                                            recheck=bool(options.get("recheck")),
                                            line_up=bool(options.get("line_up")),
                                            untimed=bool(options.get("untimed")))  # fmt: skip
            elif kind == "artwork":
                plan = pipeline.plan_artwork(lib, index, missing=bool(options.get("missing")))
            elif kind == "tidy":
                plan = pipeline.plan_tidy(lib, index)
            elif kind == "download":
                ids = want(options, "video_ids", list, [])
                videos = want(options, "videos", list, [])
                media = want(options, "media", list, [])
                if not ids and not videos and not media:
                    raise RpcError(INVALID_PARAMS, "Give video_ids, videos or media.")
                if media:  # videos that aren't music: Video Finder's
                    self._no_videos_for_a_child()
                known = want(options, "candidates", list, [])
                plan = pipeline.plan_download(
                    lib, index, ids, videos, known=known,
                    playlist_id=want(options, "playlist_id", str), media=media,
                )  # fmt: skip
            elif kind == "edit":
                cover = want(options, "cover_file", str)
                plan = pipeline.plan_edit(
                    lib, index, need(options, "path", str),
                    changes=want(options, "changes", dict, {}),
                    lyrics_text=want(options, "lyrics", str),
                    cover_file=Path(cover).expanduser() if cover else None,
                )  # fmt: skip
            elif kind == "remove":
                plan = pipeline.plan_remove(
                    lib, index, need(options, "paths", list),
                    keep=want(options, "keep", bool, False),
                )  # fmt: skip
            elif kind == "share":
                plan = pipeline.plan_share(
                    lib, index, Path(need(options, "source_root", str)),
                    need(options, "paths", list), playlist_id=want(options, "playlist_id", str),
                )  # fmt: skip
            elif kind == "swap":
                plan = pipeline.plan_swap(lib, index)
            else:
                raise RpcError(
                    INVALID_PARAMS,
                    "kind should be replace, adopt, lyrics, artwork, tidy, download, edit, "
                    "remove, share or swap.",
                )
        summary = dict(plan.summary)
        for key in ("operations", "downloads", "est_minutes", "low_confidence_adopts"):
            summary.setdefault(key, 0)
        return {"plan_id": plan.plan_id, "summary": summary}

    def plan_get(self, params: dict[str, Any]) -> dict[str, Any]:
        return {"plan": fileops.load_plan(self._library(), need(params, "plan_id", str)).to_dict()}

    def plan_apply(self, params: dict[str, Any]) -> dict[str, Any]:
        with self._index() as index:
            applied = pipeline.apply(self._library(), index, need(params, "plan_id", str))
        self.start_queue()
        return {"batch_id": applied.batch_id}

    def queue_status(self, params: dict[str, Any]) -> dict[str, Any]:
        return self._with_worker_problem(queue.status(self._library().paths))

    def queue_pause(self, params: dict[str, Any]) -> dict[str, Any]:
        found = queue.pause(self._library().paths)
        self._queue_state()
        return {"state": found["state"]}

    def queue_resume(self, params: dict[str, Any]) -> dict[str, Any]:
        found = queue.resume(self._library().paths)
        self._worker_stops = 0  # the owner's word: five more tries if it stops again
        self.start_queue()
        return {"state": found["state"]}

    def queue_try_now(self, params: dict[str, Any]) -> dict[str, Any]:
        """Ask for the next download in the middle of YouTube's pause (`queue.try_now`)."""
        paths = self._library().paths
        if queue.try_now(paths):
            self.start_queue()
        return {"state": queue.status(paths)["state"]}

    # -- the journal --

    def journal_batches(self, params: dict[str, Any]) -> dict[str, Any]:
        limit = want(params, "limit", int, 20)
        return {"batches": [b.to_dict() for b in fileops.list_batches(self._library(), limit)]}

    def journal_undo(self, params: dict[str, Any]) -> dict[str, Any]:
        batch_id = need(params, "batch_id", str)
        dry_run = bool(want(params, "dry_run", bool, True))
        lib = self._library()
        if dry_run:
            return {
                "operations": pipeline.undo(lib, batch_id, dry_run=True).to_dict()["operations"]
            }

        def work(progress: Callable[..., None]) -> dict[str, Any]:
            result = pipeline.undo(lib, batch_id).to_dict()
            changed = sum(op["status"] == "done" for op in result["operations"])
            note = {"batch_id": batch_id, "tracks_added": 0, "tracks_changed": changed}
            self.writer.notify("library.changed", note)
            return result

        return self._start_job("journal.undo", work)

    # -- search --

    def settings_get(self, params: dict[str, Any]) -> dict[str, Any]:
        return _settings(Config.load())

    def settings_set(self, params: dict[str, Any]) -> dict[str, Any]:
        cap = want(params, "daily_cap", int)
        if cap is not None:
            save_daily_cap(cap)  # config.py does its own writing (rule 3)
            # Downloads the old limit had stopped go on with a higher one (2026-12-28: they
            # waited for the next day, or for something else to start the queue).
            if self.lib is not None:
                self.start_queue()
        quality = want(params, "song_quality", str)
        if quality is not None:
            save_song_quality(quality)
        upload = want(params, "torrent_upload", str)
        if upload is not None:
            save_torrent_upload(upload)
            if self._films is not None:
                self._films.set_upload(TORRENT_UPLOADS[upload])  # for films joined now, too
        for name, kind in (("movies_folder", "movies"), ("videos_folder", "media")):
            chosen = want(params, name, str)
            if chosen is None:
                continue
            folder = Path(chosen) if chosen else None  # "": the usual folder again
            if folder is not None:
                self._check_media_folder(folder)
            save_media_folder(kind, folder)
            chosen_now = media_folders()  # for the next one kept, one on its way included
            if self._films is not None:
                self._films.movies = chosen_now["movies"]
            if self._fetcher is not None:
                self._fetcher.movies, self._fetcher.videos = (
                    chosen_now["movies"],
                    chosen_now["media"],
                )
        return _settings(Config.load())

    def _check_media_folder(self, folder: Path) -> None:
        """A folder for kept films or videos is never inside a library: nothing but the
        library's own files goes there (`fileops.keep_media` refuses it too)."""
        lib = self.lib
        if lib is None:
            return
        root, wanted = lib.root.resolve(), folder.expanduser().resolve()
        if wanted == root or root in wanted.parents:
            raise RpcError(
                USER_ERROR,
                "That folder is inside your music library. Movies and videos are kept "
                "outside it: choose another folder.",
            )

    # -- methods: add-ons, where movies and channels are listed (2026-10-07) --
    # Lookups only: nothing is played, downloaded or written in the library.

    def addon_list(self, params: dict[str, Any]) -> dict[str, Any]:
        return _addons(addons.listed(again=want(params, "again", bool) is True))

    def addon_add(self, params: dict[str, Any]) -> dict[str, Any]:
        return _addons(addons.add(need(params, "address", str)))

    def addon_remove(self, params: dict[str, Any]) -> dict[str, Any]:
        return _addons(addons.remove(need(params, "addon_id", str)))

    def addon_mark(self, params: dict[str, Any]) -> dict[str, Any]:
        """The owner's mark on an add-on: for adults only, or not."""
        marked = addons.mark_adult(need(params, "addon_id", str), need(params, "adult", bool))
        return _addons(marked)

    def addon_order(self, params: dict[str, Any]) -> dict[str, Any]:
        ids = need(params, "addon_ids", list)
        if not all(isinstance(one, str) for one in ids):
            raise RpcError(INVALID_PARAMS, "addon_ids should be a list of add-on ids.")
        return _addons(addons.reorder(ids))

    def addon_restore(self, params: dict[str, Any]) -> dict[str, Any]:
        return _addons(addons.restore())

    def addon_read_again(self, params: dict[str, Any]) -> dict[str, Any]:
        listed, answered = addons.read_again()
        return {**_addons(listed), "answered": answered}

    def addon_catalog(self, params: dict[str, Any]) -> dict[str, Any]:
        skip = want(params, "skip", int, 0) or 0
        if skip < 0:
            raise RpcError(INVALID_PARAMS, "skip can't be less than 0.")
        return addons.catalog(
            addons.named(need(params, "addon_id", str)),
            self._addon_type(params),
            need(params, "id", str),
            search=want(params, "search", str),
            genre=want(params, "genre", str),
            skip=skip,
            also=[g for g in want(params, "also", list, []) or [] if isinstance(g, str)][:4],
            reading=_genre_reading(params.get("reading")),
        )

    def addon_search(self, params: dict[str, Any]) -> dict[str, Any]:
        """Everything of one kind that the owner's add-ons find for some words: every
        add-on on the side asked (`adult`), not one list of one of them."""
        kind = self._addon_type(params)
        asked = addons.kept_to(want(params, "adult", bool) is True)
        return addons.search(asked, kind, need(params, "query", str))

    def addon_details(self, params: dict[str, Any]) -> dict[str, Any]:
        return addons.details(
            self._addon_type(params), need(params, "id", str), want(params, "addon_id", str),
            adult=want(params, "adult", bool) is True, gone=want(params, "gone", list) or (),
        )  # fmt: skip

    def addon_streams(self, params: dict[str, Any]) -> dict[str, Any]:
        # One side of the fence or the other: an ordinary film's ways to play never
        # come from an add-on for adults only.
        kind = self._addon_type(params)
        asked = addons.kept_to(want(params, "adult", bool) is True)
        token = want(params, "token", str)
        if want(params, "again", bool) is True:
            addons.ask_in_full()

        def heard(part: dict[str, Any]) -> None:
            self.writer.notify("addon.answered", {"token": token, **part})

        return addons.streams(
            asked, kind, need(params, "id", str), heard if token is not None else None
        )  # fmt: skip

    def addon_subtitles(self, params: dict[str, Any]) -> dict[str, Any]:
        """Subtitles for a film that's open and has none in the owner's language (2026-12-24).
        Never asked of an add-on for adults only, and there's no way to ask for it."""
        return addons.subtitles_for(
            addons.kept_to(False), need(params, "type", str), need(params, "id", str),
            _languages(params),
        )  # fmt: skip

    def addon_subtitle_text(self, params: dict[str, Any]) -> dict[str, Any]:
        """The text of one of them, for the film player to be handed: nothing is written."""
        addon = addons.named(need(params, "addon_id", str))
        if addons.is_adult(addon):
            raise RpcError(INVALID_PARAMS, "That add-on isn't asked for subtitles.")
        return addons.subtitle_text(addon, need(params, "url", str), _languages(params))

    def _addon_type(self, params: dict[str, Any]) -> str:
        """What kind of title an add-on is asked about; a channel only where one may be."""
        kind = need(params, "type", str)
        if kind == "channel":
            self._no_videos_for_a_child()
        return kind

    # -- methods: videos of any kind, and the channels the owner follows (2026-10-07) --

    def video_search(self, params: dict[str, Any]) -> dict[str, Any]:
        self._no_videos_for_a_child()
        query = need(params, "query", str).strip()
        limit = want(params, "limit", int, 25) or 25
        if not query:
            raise RpcError(INVALID_PARAMS, "query is empty.")
        if not 1 <= limit <= youtube.VIDEOS_MOST:
            raise RpcError(INVALID_PARAMS, f"limit must be 1 to {youtube.VIDEOS_MOST}.")
        return {"videos": [v.to_dict() for v in youtube.search_videos(query, limit)]}

    def channel_videos(self, params: dict[str, Any]) -> dict[str, Any]:
        self._no_videos_for_a_child()
        channel_id = need(params, "channel_id", str)
        limit = want(params, "limit", int, 50) or 50
        if not 1 <= limit <= youtube.VIDEOS_MOST:
            raise RpcError(INVALID_PARAMS, f"limit must be 1 to {youtube.VIDEOS_MOST}.")
        lib = self._library()
        found = youtube.channel_videos(channel_id, limit)
        return {
            "channel_id": found.channel_id,
            "name": found.name,
            "followers": found.followers,
            "description": found.description,
            "thumbnail": found.thumbnail,
            "followed": any(c["channel_id"] == channel_id for c in listening.followed(lib)),
            "videos": [v.to_dict() for v in found.videos],
        }

    def channel_search(self, params: dict[str, Any]) -> dict[str, Any]:
        self._no_videos_for_a_child()
        query = need(params, "query", str).strip()
        limit = want(params, "limit", int, 24) or 24
        if not query:
            raise RpcError(INVALID_PARAMS, "query is empty.")
        if not 1 <= limit <= youtube.VIDEOS_MOST:
            raise RpcError(INVALID_PARAMS, f"limit must be 1 to {youtube.VIDEOS_MOST}.")
        return {"channels": youtube.search_channels(query, limit)}

    def channel_follow(self, params: dict[str, Any]) -> dict[str, Any]:
        self._no_videos_for_a_child()
        channels = listening.follow(
            self._library(),
            need(params, "channel_id", str),
            need(params, "on", bool),
            name=want(params, "name", str, "") or "",
            thumbnail=want(params, "thumbnail", str),
        )
        return {"channels": channels}

    def channel_followed(self, params: dict[str, Any]) -> dict[str, Any]:
        self._no_videos_for_a_child()
        return {"channels": listening.followed(self._library())}

    # -- methods: a film played from a torrent while it arrives (2026-10-07) --
    # Only ever from the owner's click. What arrives is kept in the app's cache folder,
    # never in the library, and is deleted when the film is closed.

    def _stop_films(self) -> None:
        films, self._films = self._films, None
        if films is not None:
            films.stop()

    def torrent_play(self, params: dict[str, Any]) -> dict[str, Any]:
        info_hash = need(params, "info_hash", str)
        index = want(params, "file_index", int)
        trackers = want(params, "trackers", list, []) or []
        if not all(isinstance(t, str) for t in trackers):
            raise RpcError(INVALID_PARAMS, "trackers should be a list of addresses.")
        return self._film_player().play(info_hash, index, trackers)

    def sweep_caches(self, *, films: bool = True) -> None:
        """Clear what has sat unused too long in the app's cache, sparing what's in use: the
        films open or being kept, and the downloads under way the app has named
        (`Player.sweep`, `torrent.keeping`), the fetches under way (`Fetcher.sweep`), the
        films devices are sending (`Share.sweep`). Each kind on its own, so one that fails
        doesn't keep the others. `films`: the films' cache too."""
        cache = app_dirs().cache
        player, fetcher, share = self._films, self._fetcher, self._share
        keeping = self._keeping
        sweeps = [
            ("fetched", fetcher.sweep if fetcher is not None else lambda: fetch.sweep(cache)),
            ("uploads", share.sweep if share is not None else lambda: sharing.sweep_uploads(cache)),
            ("downloaders", doctor.forget_old_ytdlp),  # those Update the Downloader left behind
        ]
        if films:
            if player is not None:
                sweeps.insert(0, ("films", player.sweep))
            else:
                sweeps.insert(0, ("films", lambda: torrents.sweep(cache, keeping=keeping)))
        for name, sweep in sweeps:
            try:
                sweep()
            except Exception:  # noqa: BLE001 - the next hour tries again
                log.exception("serve: the %s cache couldn't be cleared", name)

    def _sweep_every_hour(self) -> None:
        """`sweep_caches` as the engine starts, and every hour after (2026-12-01: since the bear
        in the menu bar, the engine runs from login for weeks, and the one-day and two-day
        clear-outs ran only as it started). The films' cache waits, as the engine starts,
        until the app has named the downloads under way (`torrent.keeping`, which clears it
        then), or for the hour: a download the Mac was off for over a day isn't lost."""
        films = self._keeping_said.is_set()
        while True:
            self.sweep_caches(films=films)
            if self.stopping.wait(SWEEP_EVERY_S):
                return
            films = True

    def _quiet_for(self, seconds: float) -> bool:
        """Nothing's being answered or done, and nothing has been for `seconds`: no
        request, no job and no download."""
        with self._answering_lock:
            if self._answering or time.monotonic() - self._answered_at < seconds:
                return False
        if self._looking.locked():
            return False
        working = (self._queue_thread, self._job.thread if self._job else None)
        return not any(thread is not None and thread.is_alive() for thread in working)

    def _care_for_index(self) -> None:
        """Tidy the library's index while the engine has nothing else to do (2026-12-23: it
        was 737 MB, nine tenths of it LRCLIB's answers, mostly a field that's never read, and
        reading the library's own table took 9.8 s, its pages spread through the file). Once
        for each library opened: the answers LRCLIB gave before are kept slimmed and
        compressed, a few at a time (`Index.repack`); every hour, those past their time are
        let go first, a few at a time (`Index.prune_search`, never one kept for good); and
        when there's enough to give back and room for it, the file is made as small as what's
        in it (`Index.vacuum`). Each of them gives way at once, with nothing changed, to
        anything else that wants the index, and waits for the engine to be quiet again."""
        if self.stopping.wait(CARE_START_S):
            return
        root: Path | None = None
        after: str | None = ""  # where the repacking got to; None once it's done
        expired: list[str] | None = None  # what's left to let go this hour; None between
        look_for_room = False  # whether it's time to see if a VACUUM is worth it
        refile = True  # timings kept by a file's name are still to be kept by the song's
        repacked = pruned = 0
        pruned_at = vacuum_after = 0.0
        while not self.stopping.is_set():
            self._say_costs()
            lib = self.lib
            if lib is None or not lib.writable:
                self.stopping.wait(CARE_EVERY_S / 60)
                continue
            if lib.root != root:  # another library: started again
                root, after, expired, look_for_room, repacked, pruned, refile = (
                    lib.root, "", None, False, 0, 0, True
                )  # fmt: skip
                pruned_at = vacuum_after = 0.0
            now = time.monotonic()
            prune_due = expired is None and (not pruned_at or now - pruned_at >= CARE_EVERY_S)
            room_due = look_for_room and now >= vacuum_after
            if not (prune_due or expired is not None or refile or after is not None or room_due):
                self.stopping.wait(CARE_EVERY_S / 60)  # nothing to do: the index isn't opened
                continue
            if not self._quiet_for(CARE_QUIET_S):
                self.stopping.wait(CARE_QUIET_S / 3)
                continue
            try:
                with open_index(lib.paths, write=True) as index:
                    try:
                        if prune_due:
                            expired = index.expired_search()
                        if expired:
                            pruned += index.prune_search(expired[:CARE_BATCH])
                            expired = expired[CARE_BATCH:]
                        elif expired is not None:  # this hour's done
                            if pruned:
                                log.info("index: %d answers past their time let go", pruned)
                            expired, pruned, pruned_at, look_for_room = None, 0, now, True
                        elif refile:
                            refiled = heard.file_by_song(index)
                            refile = False
                            if refiled:
                                log.info("index: %d songs' timed lyrics kept by the song, not "
                                         "by its file", refiled)  # fmt: skip
                        elif after is not None:
                            prefix, slim = lyrics.CACHE_PREFIX, lyrics.slim_kept
                            done, after = index.repack(prefix, slim, after=after, most=CARE_BATCH)
                            repacked += done
                            if after is None:
                                look_for_room = True
                                if repacked:
                                    log.info("index: %d of LRCLIB's answers kept slimmed, "
                                             "compressed", repacked)  # fmt: skip
                        elif room_due:
                            look_for_room = False
                            if index.room_to_tidy() is not None:
                                self._tidy(index)
                                if index.room_to_tidy() is not None:  # it gave way: later
                                    look_for_room = True
                                    vacuum_after = time.monotonic() + CARE_EVERY_S
                    finally:
                        # Written back now, waiting for nobody, so that closing it (perhaps
                        # the engine's last connection to it, which writes back what's left
                        # holding everyone else off) has next to nothing left to do.
                        index.write_back()
            except GaveWay:  # nothing changed: carried on once the engine is quiet again
                self.stopping.wait(CARE_QUIET_S / 3)
                continue
            except (MusicOrgError, sqlite3.Error, OSError) as exc:
                log.warning("index: it couldn't be tidied just now: %s", exc)
                self.stopping.wait(CARE_EVERY_S)
                continue
            self.stopping.wait(CARE_PAUSE_S)

    def _say_costs(self) -> None:
        """Once a day, a line in the log about what the engine (and the app that started it)
        costs this computer (`costs`); and as the engine stops, if it's been an hour or more.
        Then nothing is asked of macOS: stopping never waits for that."""
        stopping, so_far = self.stopping.is_set(), self._day.so_far()
        if so_far < (costs.STOPPING_S if stopping else costs.DAY_S):
            return
        engine, app = os.getpid(), os.getppid()
        now = {} if stopping else tools.memory_of((engine, app))
        lib, films = self.lib, self._films
        self._day.say(
            app=now.get(app), engine=now.get(engine),
            index=lib.paths.index_file if lib is not None else None,
            film_engine=films is not None and films.running(),
        )  # fmt: skip

    def _tidy(self, index: Any) -> None:
        """VACUUM the index (`_care_for_index`), saying how it went."""
        began = time.monotonic()
        size = index.path.stat().st_size
        if index.vacuum():
            log.info("index: tidied from %.0f MB to %.0f MB in %.0f s", size / 1e6,
                     index.path.stat().st_size / 1e6, time.monotonic() - began)  # fmt: skip
        else:
            log.info("index: tidying it gave way to a request after %.0f s",
                     time.monotonic() - began)  # fmt: skip

    def torrent_keeping(self, params: dict[str, Any]) -> dict[str, Any]:
        """The app names the torrents of the downloads under way on this Mac, every
        profile's (2026-12-01, the owner's yes): what's arrived of them is never cleared
        from the films' cache, so one the Mac was off for over a day carries on where it
        got to. Said as the app opens, and whenever they change; the first time, the
        films' cache is cleared of the rest (held until then)."""
        hashes = want(params, "info_hashes", list, []) or []
        if not all(
            isinstance(one, str) and torrents.INFO_HASH.fullmatch(one.lower()) for one in hashes
        ):
            raise RpcError(INVALID_PARAMS, "info_hashes should be a list of torrent ids.")
        self._keeping = tuple(sorted({one.lower() for one in hashes}))
        if self._films is not None:
            self._films.keeping = self._keeping
        if not self._keeping_said.is_set():
            self._keeping_said.set()
            threading.Thread(target=self.sweep_caches, daemon=True, name="film-cache").start()
        return {}

    def _films_at_work(self) -> bool | None:
        """Whether a film is being downloaded or converted, for keeping the computer awake
        (`tools.AwakeWhile`). A film that's only playing isn't asked about here."""
        films, fetcher, converter = self._films, self._fetcher, self._converter
        said = [
            films.keeping_busy() if films is not None else None,
            fetcher.busy() if fetcher is not None else None,
            True if converter is not None and converter.busy() else None,
        ]
        return True if True in said else (False if False in said else None)

    def _film_player(self) -> torrents.Player:
        if self._films is None:
            self._films = torrents.Player(
                app_dirs().cache,
                movies=media_folders()["movies"],
                upload=TORRENT_UPLOADS[torrent_upload()],
            )
            self._films.keeping = self._keeping
        return self._films

    # -- methods: a film that's already kept, made one phones and tablets play --

    def media_convert(self, params: dict[str, Any]) -> dict[str, Any]:
        """Start converting one film or video in the Movies or the videos folder. The
        copy goes beside it as an MP4; the film itself is only read."""
        film = Path(need(params, "path", str))
        self._not_moving(film)
        with self._converter_lock:
            if self._converter is None:
                self._converter = convert.Converter(app_dirs().cache)
        folders = media_folders()
        return self._converter.start(
            film,
            [folders["movies"], folders["media"]],
            forbidden=[self.lib.root] if self.lib is not None else [],
            finished=lambda ended: self.writer.notify("media.converted", ended),
        )

    def media_converting(self, params: dict[str, Any]) -> dict[str, Any]:
        if self._converter is None:
            return {"converting": None, "waiting": [], "last": None}
        return self._converter.status()

    def media_stop_converting(self, params: dict[str, Any]) -> dict[str, Any]:
        """The owner doesn't want a film converted after all: one under way is stopped, one
        waiting leaves the list. The film itself was only ever read. Answers as
        `media.converting` does; `media.converted` says it was stopped."""
        film = Path(need(params, "path", str))
        if self._converter is not None:
            self._converter.stop_converting(film)
        return self.media_converting({})

    def media_trash(self, params: dict[str, Any]) -> dict[str, Any]:
        """Move one film or video in the Movies or the videos folder to the system Trash,
        at the owner's word (2026-10-17: a film deleted in the Finder by hand stayed in
        the app's list). Never a file of the library's or of a source, and never one
        that's being converted just now."""
        film = Path(need(params, "path", str))
        self._not_converting(film)
        folders = media_folders()
        gone = fileops.trash_media(
            film, folders["movies"], folders["media"], forbidden=self._not_kept_media()
        )
        self._film_left(film)  # so no device brings it back
        return {"path": str(gone)}

    def media_move(self, params: dict[str, Any]) -> dict[str, Any]:
        """Move one film or video in the Movies or the videos folder into another of the
        places they're kept (the owner, 2026-10-17: "right clicking on a downloaded
        movie/tv show, it can move to any download folder, including the 18+ one, incase
        there is a problem with detection"). `to` is a kind: `movie` (loose in the Movies
        folder), `series`, `anime`, `adult` (its 18+ folder) or `video` (the videos
        folder); an episode named "<Show> S01E02" goes into its show's season folder
        (`naming.kept_move_place`). Never over a file, never a file of the library's or
        a source's, and nothing for adults in what may be a child's profile."""
        film = Path(need(params, "path", str))
        kind = need(params, "to", str)
        if kind not in naming.MOVE_KINDS:
            raise RpcError(INVALID_PARAMS, f"to should be one of {', '.join(naming.MOVE_KINDS)}.")
        folders = media_folders()
        if self._maybe_child() and (
            kind == naming.KEPT_ADULT or self._is_adult_file(film, folders["movies"])
        ):
            raise RpcError(USER_ERROR, "That isn't part of this profile.")
        self._not_converting(film)
        root = folders["media"] if kind == naming.KEPT_VIDEO else folders["movies"]
        with self._being_moved(film):
            moved = fileops.move_media(
                film,
                root.joinpath(*naming.kept_move_place(kind, film.name)),
                folders["movies"],
                folders["media"],
                forbidden=self._not_kept_media(),
                should_stop=self.stopping.is_set,
            )
        self._film_left(film)  # so no device leaves a second copy where it was
        return {"path": str(moved)}

    @staticmethod
    def _is_adult_file(film: Path, movies: Path) -> bool:
        try:
            rel = Path(os.path.realpath(film)).relative_to(Path(os.path.realpath(movies)))
        except ValueError:
            return False
        return naming.kept_details(rel)["kind"] == naming.KEPT_ADULT

    @contextmanager
    def _being_moved(self, film: Path) -> Iterator[None]:
        """A film on its way to another folder, minutes of it to another drive: refused to a
        second move, the Trash and converting meanwhile, and waited for as the engine stops
        (2026-12-29: clicked twice, it was copied twice)."""
        which = os.path.realpath(film)
        with self._moved:
            if which in self._moving:
                raise RpcError(USER_ERROR, f"{film.name} is being moved just now.")
            self._moving.add(which)
        try:
            yield
        finally:
            with self._moved:
                self._moving.discard(which)
                self._moved.notify_all()

    def _not_moving(self, film: Path) -> None:
        with self._moved:
            if os.path.realpath(film) in self._moving:
                raise RpcError(USER_ERROR, f"{film.name} is being moved just now.")

    def _not_converting(self, film: Path) -> None:
        """Refuse a film that's being converted (`media.convert`) or moved just now."""
        self._not_moving(film)
        if self._converter is not None and self._converter.is_converting(film):
            raise RpcError(
                USER_ERROR,
                f"{film.name} is being converted just now. Try again when that has finished.",
            )

    def _film_left(self, film: Path) -> None:
        """A film has been moved, or put in the Trash: where it was is remembered
        (`sharing.film_left`), and it isn't waiting to be converted any more, nor converted
        if its turn came meanwhile. Only once it has gone (2026-12-24): done before, a move
        that was refused had lost it its turn, and a film still there was noted as gone."""
        sharing.film_left(film)
        if self._converter is not None:
            self._converter.stop_converting(film)

    def _not_kept_media(self) -> list[Path]:
        """What's never touched as a kept film, even inside the Movies folder: the open
        library, and the folders it reads from."""
        forbidden: list[Path] = []
        if self.lib is not None:
            forbidden.append(self.lib.root)
            with self._index() as index:
                forbidden += scan.source_folders(self.lib, index).values()
        return forbidden

    # ---- a profile's export and import (2026-10-12; module `transfer`) -------------------

    def profile_contents(self, params: dict[str, Any]) -> dict[str, Any]:
        """What this profile has to export, part by part. Nothing is written."""
        return transfer.contents(self._library())

    def profile_export(self, params: dict[str, Any]) -> dict[str, Any]:
        """Start an export of this profile into a new folder inside `folder`, a place
        the owner chose. It runs on; `profile.transfer` says how far it has got."""
        lib = self._library()
        folder = Path(need(params, "folder", str)).expanduser()
        parts = self._transfer_parts(params)
        profile = (want(params, "profile", str) or "").strip()
        app = want(params, "app", dict)
        self._transfer.start(
            "export",
            lambda tick: transfer.export_profile(
                lib, folder, parts=parts, profile=profile, app=app, tick=tick
            ),
            finished=lambda ended: self.writer.notify("profile.transferred", ended),
        )
        return {"started": True}

    def profile_import(self, params: dict[str, Any]) -> dict[str, Any]:
        """Bring an export into this profile's library. With `dry_run`, only say what
        would come (answered here); without, it's started and runs on."""
        lib = self._library()
        folder = Path(need(params, "folder", str)).expanduser()
        parts = self._transfer_parts(params)
        if want(params, "dry_run", bool):
            return transfer.import_profile(lib, folder, parts=parts, dry_run=True)
        transfer.read_export(folder)  # said now, not later, if it isn't an export

        def finished(ended: dict[str, Any]) -> None:
            self.writer.notify("profile.transferred", ended)
            self.writer.notify("library.changed", {})

        self._transfer.start(
            "import",
            lambda tick: transfer.import_profile(
                lib, folder, parts=parts, tick=tick, should_stop=self.stopping.is_set
            ),
            finished=finished,
        )
        return {"started": True}

    def profile_transfer(self, params: dict[str, Any]) -> dict[str, Any]:
        return self._transfer.status()

    @staticmethod
    def _transfer_parts(params: dict[str, Any]) -> list[str]:
        parts = need(params, "parts", list)
        if not parts or not all(isinstance(p, str) and p in transfer.PARTS for p in parts):
            raise RpcError(INVALID_PARAMS, f"parts should be any of {', '.join(transfer.PARTS)}.")
        return list(parts)

    def _kept_place(
        self, params: dict[str, Any], movies: Path | None
    ) -> tuple[tuple[str, ...], str]:
        """Where a film the owner keeps goes in the Movies folder, from what `torrent.keep`
        and `stream.keep` are told (`naming.kept_place`): its folders and its name. Kind
        `adult` (2026-10-17) is a film from the Finder for adults, kept in `18+`."""
        title = need(params, "title", str).strip()
        year = (want(params, "year", str) or "").strip()
        kind = want(params, "kind", str) or naming.KEPT_MOVIE
        show = (want(params, "show", str) or "").strip()
        season, episode = want(params, "season", int), want(params, "episode", int)
        if kind not in naming.KEPT_KINDS:
            raise RpcError(INVALID_PARAMS, "kind should be movie, series, anime or adult.")
        if kind == naming.KEPT_ADULT and self._kids["on"]:
            raise RpcError(USER_ERROR, "That isn't part of this profile.")
        if show and kind == naming.KEPT_MOVIE:
            raise RpcError(INVALID_PARAMS, "show is for a series or an anime: say which in kind.")
        if not show and (season is not None or episode is not None):
            raise RpcError(INVALID_PARAMS, "season and episode need the show they're of.")
        if any(n is not None and not 0 <= n <= 9999 for n in (season, episode)):
            raise RpcError(INVALID_PARAMS, "season and episode should be whole numbers from 0.")
        if not title and not show:
            raise RpcError(INVALID_PARAMS, "title is empty.")
        folder, name = naming.kept_place(
            kind, title, year=year if year.isdigit() and len(year) == 4 else None,
            show=show, season=season, episode=episode, root=movies,
        )  # fmt: skip
        if not name:
            raise RpcError(INVALID_PARAMS, "That title can't be made into a file's name.")
        return folder, name

    def torrent_keep(self, params: dict[str, Any]) -> dict[str, Any]:
        """Keep a film in the Movies folder once all of it has arrived, or an episode
        of a series or an anime in its show's folder there (`naming.kept_place`); a film
        from the Finder for adults in its 18+ folder. Only ever from the owner's click."""
        trackers = want(params, "trackers", list, []) or []
        if not all(isinstance(t, str) for t in trackers):
            raise RpcError(INVALID_PARAMS, "trackers should be a list of addresses.")
        player = self._film_player()
        folder, name = self._kept_place(params, player.movies)
        return player.keep(
            need(params, "info_hash", str), want(params, "file_index", int), trackers, name,
            folder=folder, convert=bool(want(params, "convert", bool, False)),
        )  # fmt: skip

    def torrent_status(self, params: dict[str, Any]) -> dict[str, Any]:
        if self._films is None:
            raise RpcError(USER_ERROR, "No film is being played from a torrent.")
        return self._films.status(need(params, "info_hash", str))

    def torrent_scrape(self, params: dict[str, Any]) -> dict[str, Any]:
        """Who has each of a film's torrents, as their trackers say (2026-11-12, the owner:
        "an automatic person detector"): asked when its ways to play are shown. Nothing is
        joined, nobody connects to this computer and nothing is fetched."""
        ways = need(params, "ways", list)
        asked: list[tuple[str, list[str]]] = []
        for way in ways:
            if not isinstance(way, dict) or not isinstance(way.get("info_hash"), str):
                raise RpcError(INVALID_PARAMS, "Each way should have an info_hash.")
            trackers = way.get("trackers") or []
            if not isinstance(trackers, list) or not all(isinstance(t, str) for t in trackers):
                raise RpcError(INVALID_PARAMS, "trackers should be a list of addresses.")
            asked.append((way["info_hash"], trackers))
        found = torrents.scrape(asked)
        return {
            "counts": [
                {"info_hash": info_hash, "seeds": seeds, "peers": everyone}
                for info_hash, (seeds, everyone) in found.items()
            ]
        }

    def torrent_stop_keeping(self, params: dict[str, Any]) -> dict[str, Any]:
        """A film that was being kept isn't any more. Nothing in the Movies folder is
        touched: nothing of it was there yet."""
        info_hash = need(params, "info_hash", str)
        playing = want(params, "playing", bool) is True
        films = self._films
        return {"finishing": films is not None and films.stop_keeping(info_hash, playing=playing)}

    def torrent_stop(self, params: dict[str, Any]) -> dict[str, Any]:
        info_hash = want(params, "info_hash", str)
        if self._films is not None:
            if info_hash is None:
                self._stop_films()
            else:
                self._films.close(info_hash)
        return {}

    # -- methods: a film downloaded from a plugin's web address (2026-10-17) --

    def _fetching(self) -> fetch.Fetcher:
        with self._fetcher_lock:
            if self._fetcher is None:
                folders = media_folders()
                self._fetcher = fetch.Fetcher(
                    app_dirs().cache,
                    folders["movies"],
                    videos=folders["media"],
                    forbidden=lambda: [self.lib.root] if self.lib is not None else [],
                )
            return self._fetcher

    def stream_keep(self, params: dict[str, Any]) -> dict[str, Any]:
        """Download a film from a web address a plugin gave (a Stream of kind `url`) and
        keep it in the Movies folder, filed as `torrent.keep` files one: a film from the
        Finder for adults (kind `adult`) in its 18+ folder. Only ever from the owner's
        click (or the app carrying on one it asked for before it was closed)."""
        url = need(params, "url", str)
        size = want(params, "size", int)
        fetcher = self._fetching()
        folder, name = self._kept_place(params, fetcher.movies)
        return fetcher.keep(
            url, name, folder=folder, convert=bool(want(params, "convert", bool, False)),
            size=size if size is not None and size > 0 else None,
        )  # fmt: skip

    def _which_fetch(self, params: dict[str, Any]) -> str:
        """Which download: its id, its address, or (a video from a page) its page's
        address, its place there and its quality."""
        which = want(params, "id", str) or want(params, "url", str)
        if not which:
            raise RpcError(INVALID_PARAMS, "Say which download: its id, or its url.")
        quality = want(params, "quality", str)
        if quality is not None and not want(params, "id", str):
            return fetch.page_id(which, self._page_item(params), quality)
        return which

    # -- methods: the videos on a web page (2026-10-17) --

    def _no_pages_for_a_child(self) -> None:
        """The URL page isn't part of a child's profile: anything from anywhere could
        come of it."""
        if self._kids["on"]:
            raise RpcError(USER_ERROR, "That isn't part of this profile.")

    @staticmethod
    def _page_item(params: dict[str, Any]) -> int | None:
        item = want(params, "item", int)
        if item is not None and not 1 <= item <= 10_000:
            raise RpcError(INVALID_PARAMS, "item should be a video's place on the page, from 1.")
        return item

    def page_videos(self, params: dict[str, Any]) -> dict[str, Any]:
        """The videos on a web page the owner pasted (the owner, 2026-10-17: "add in a
        "URL" which would get the video from the page from any website, shows which
        videos are on the page"). Nothing is downloaded (`youtube.page_videos`)."""
        self._no_pages_for_a_child()
        with youtube.waited_on():
            return youtube.page_videos(need(params, "url", str))

    def page_keep(self, params: dict[str, Any]) -> dict[str, Any]:
        """Download one video from a web page in the quality chosen, with yt-dlp, and keep
        it where the owner chose: `kind` `video` (the videos folder: the standard),
        `movie`, `series`, `anime` or `adult` (the Movies folder's 18+ folder), filed as
        `media.move` files one. Answered as `stream.keep` is, and followed with
        `stream.status` and `stream.stop` (by its id, or its `url`, `item` and
        `quality`). Only ever from the owner's click (or the app carrying on one it
        asked for before it was closed); never a YouTube or SoundCloud video."""
        self._no_pages_for_a_child()
        url = need(params, "url", str)
        quality = need(params, "quality", str)
        fetcher = self._fetching()
        name, folder, to_videos = self._saved_as(params, fetcher)
        return fetcher.keep_page(
            url, self._page_item(params), quality, name, folder=folder, to_videos=to_videos,
            convert=bool(want(params, "convert", bool, False)), mark=want(params, "mark", str),
        )  # fmt: skip

    def _saved_as(
        self, params: dict[str, Any], fetcher: fetch.Fetcher
    ) -> tuple[str, tuple[str, ...], bool]:
        """A video from a page's name, its folders and whether it goes in the videos
        folder, from `title` and `kind` (filed as `media.move` files one)."""
        title = need(params, "title", str).strip()
        kind = want(params, "kind", str) or naming.KEPT_VIDEO
        if kind not in naming.MOVE_KINDS:
            raise RpcError(INVALID_PARAMS, f"kind should be one of {', '.join(naming.MOVE_KINDS)}.")
        if kind == naming.KEPT_ADULT and self._maybe_child():
            raise RpcError(USER_ERROR, "That isn't part of this profile.")
        root = fetcher.videos if kind == naming.KEPT_VIDEO else fetcher.movies
        _, name = naming.kept_place(naming.KEPT_MOVIE, title, root=root)
        if not name:
            raise RpcError(INVALID_PARAMS, "That title can't be made into a file's name.")
        return name, naming.kept_move_place(kind, name), kind == naming.KEPT_VIDEO

    # -- methods: a video from the app's browser window (2026-10-18) --

    def browser_start(self, params: dict[str, Any]) -> dict[str, Any]:
        """A video the app's browser window is about to fetch, from a page the owner opened
        there (the owner, 2026-10-18: "It offers a open in browser option, and then if you
        click yes, it pulls the info needed once it opens"). The window fetches it, as the
        browser it is; the engine only takes the pieces (`browser.part`), puts them
        together (`browser.done`) and keeps it where the owner chose, as `page.keep` does.
        Followed with `stream.status`, stopped with `stream.stop`, by its `id`."""
        self._no_pages_for_a_child()
        fetcher = self._fetching()
        name, folder, to_videos = self._saved_as(params, fetcher)
        size = want(params, "size", int)
        return fetcher.browser_start(
            need(params, "page_url", str), need(params, "media_url", str), name, folder=folder,
            to_videos=to_videos, convert=bool(want(params, "convert", bool, False)),
            size=size if size is not None and size > 0 else None,
        )  # fmt: skip

    def browser_part(self, params: dict[str, Any]) -> dict[str, Any]:
        """One piece the browser window fetched, base64 in `data`, to go at `at` in its
        `track` (`video`, or `audio` when the sound comes apart)."""
        at = need(params, "at", int)
        try:
            data = base64.b64decode(need(params, "data", str), validate=True)
        except (binascii.Error, ValueError):
            raise RpcError(INVALID_PARAMS, "data should be the piece's bytes in base64.") from None
        return self._fetching().browser_part(
            need(params, "id", str), need(params, "track", str), at, data
        )

    def browser_progress(self, params: dict[str, Any]) -> dict[str, Any]:
        progress = params.get("progress")
        if isinstance(progress, bool) or not isinstance(progress, int | float):
            raise RpcError(INVALID_PARAMS, "progress should be a number from 0 to 1.")
        self._fetching().browser_progress(
            need(params, "id", str), float(progress), want(params, "size", int)
        )
        return {}

    def browser_done(self, params: dict[str, Any]) -> dict[str, Any]:
        seconds = params.get("seconds")
        known = isinstance(seconds, int | float) and not isinstance(seconds, bool)
        return self._fetching().browser_done(
            need(params, "id", str), seconds=float(seconds) if known else None
        )

    def stream_status(self, params: dict[str, Any]) -> dict[str, Any]:
        which = self._which_fetch(params)
        if self._fetcher is None:
            raise RpcError(USER_ERROR, "That film isn't being downloaded any more.")
        return self._fetcher.status(which)

    def stream_stop(self, params: dict[str, Any]) -> dict[str, Any]:
        """The owner has changed their mind about a download. What arrived stays in the
        app's cache for two days, so Download pressed again carries on from there."""
        which = self._which_fetch(params)
        return {"finishing": self._fetcher is not None and self._fetcher.stop(which)}

    # -- methods: TMDB, with the owner's own key (2026-11-05) --

    def tmdb_status(self, params: dict[str, Any]) -> dict[str, Any]:
        """Whether a TMDB key is saved for this computer. Never the key."""
        return tmdb.status()

    def tmdb_connect(self, params: dict[str, Any]) -> dict[str, Any]:
        """Save the owner's TMDB key, once TMDB has accepted it."""
        return tmdb.connect(need(params, "key", str))

    def tmdb_forget(self, params: dict[str, Any]) -> dict[str, Any]:
        return tmdb.forget()

    def tmdb_facts(self, params: dict[str, Any]) -> dict[str, Any]:
        titles = need(params, "titles", list)
        wanted = [w for w in want(params, "want", list, ["language"]) or [] if isinstance(w, str)]
        unreached: list[str] = []
        found = tmdb.facts([t for t in titles if isinstance(t, dict)], wanted, unreached)
        # A list, not a dictionary by id: an id is never a JSON key the app might rewrite.
        answer: dict[str, Any] = {
            "facts": [{"id": title_id, **said} for title_id, said in found.items()]
        }
        return {**answer, "unreached": unreached} if unreached else answer

    def tmdb_catalog(self, params: dict[str, Any]) -> dict[str, Any]:
        """A page of one of TMDB's lists; by up to two of TMDB's genres at once, and in an
        original language (2026-11-11, TMDB the standard plugin)."""
        skip = want(params, "skip", int, 0) or 0
        if skip < 0:
            raise RpcError(INVALID_PARAMS, "skip can't be less than 0.")
        genres = want(params, "genres", list, []) or []
        if len(genres) > tmdb.MOST_GENRES or not all(
            isinstance(g, str) and g.strip() for g in genres
        ):
            raise RpcError(
                INVALID_PARAMS, f"genres is at most {tmdb.MOST_GENRES} of TMDB's genre names."
            )
        language = want(params, "language", str)
        if language is not None and not tmdb.LANGUAGE_CODE.fullmatch(language):
            raise RpcError(INVALID_PARAMS, 'language is a two-letter code, such as "en".')
        return tmdb.catalog(
            need(params, "type", str), need(params, "list", str), skip, genres, language
        )

    def tmdb_details(self, params: dict[str, Any]) -> dict[str, Any]:
        return tmdb.details(need(params, "type", str), need(params, "id", str))

    def tmdb_genres(self, params: dict[str, Any]) -> dict[str, Any]:
        """TMDB's genres for its lists' menus, films' and series', A to Z."""
        return {"genres": {kind: tmdb.genres(kind) for kind in ("movie", "series")}}

    def tmdb_episodes(self, params: dict[str, Any]) -> dict[str, Any]:
        return tmdb.episodes(need(params, "type", str), need(params, "id", str))

    def tmdb_search(self, params: dict[str, Any]) -> dict[str, Any]:
        query = need(params, "query", str)
        if len(query) > 200:
            raise RpcError(INVALID_PARAMS, "query is 200 characters at most.")
        return tmdb.search(need(params, "type", str), query)

    def tmdb_recommendations(self, params: dict[str, Any]) -> dict[str, Any]:
        """Films or series like one, for the Recommended row on its page (2026-11-26)."""
        return tmdb.recommendations(need(params, "type", str), need(params, "id", str))

    def tmdb_person(self, params: dict[str, Any]) -> dict[str, Any]:
        return tmdb.person(need(params, "person_id", int))

    def tmdb_imdb(self, params: dict[str, Any]) -> dict[str, Any]:
        return {"id": tmdb.imdb_id(need(params, "type", str), need(params, "id", str))}

    def tmdb_calendar(self, params: dict[str, Any]) -> dict[str, Any]:
        return tmdb.releases(need(params, "year", int), need(params, "month", int))

    # -- methods: a child's profile (2026-10-07) --

    def kids_set(self, params: dict[str, Any]) -> dict[str, Any]:
        """Whether this engine is running for a child's profile, where only clean songs
        are looked up, whether a song with no clean version may be shown as it is, and
        whether Video Finder and channels are let in (2026-12-24)."""
        on = need(params, "on", bool)
        allow = on and bool(want(params, "allow_explicit", bool, False))
        videos = on and bool(want(params, "videos", bool, False))
        self._kids = {"on": on, "allow_explicit": allow, "videos": videos}
        self._kids_said = True
        addons.set_for_child(on)  # and no add-on for adults only is in this profile's list
        return dict(self._kids)

    def _no_videos_for_a_child(self) -> None:
        """Videos of every kind, and channels, carry no rating, so they aren't part of a
        child's profile unless it lets them in (the owner, 2026-12-24)."""
        if self._kids["on"] and not self._kids["videos"]:
            raise RpcError(USER_ERROR, "That isn't part of this profile.")

    def _maybe_child(self) -> bool:
        """Whether this may be a child's profile: it is one, or the app hasn't said yet.
        Then no film for adults is named to a device (`sharing`, 2026-10-17)."""
        return bool(self._kids["on"]) or not self._kids_said

    def _clean(self, answer: dict[str, Any], key: str, note: str = "kids_note") -> dict[str, Any]:
        """A lookup's answer as a child's profile gets it: `answer[key]` with only clean
        songs, and a sentence about what was left out. Anyone else's is untouched."""
        if not self._kids["on"] or not isinstance(answer.get(key), list):
            return answer
        shown, said = kids.clean_only(answer[key], allow_explicit=self._kids["allow_explicit"])
        notes = " ".join(part for part in (answer.get(note), said) if part) or None
        return {**answer, key: shown, note: notes}

    # -- methods: sharing the library with a phone player at home (2026-10-04) --

    def _stop_sharing(self) -> None:
        share, self._share = self._share, None
        if share is not None:
            share.stop()

    def sharing_status(self, params: dict[str, Any]) -> dict[str, Any]:
        lib = self._library()
        return self._share.status() if self._share is not None else sharing.status_off(lib)

    def sharing_set(self, params: dict[str, Any]) -> dict[str, Any]:
        """Switch sharing on or off. On, this engine listens on the home network until
        it's switched off or the engine stops; it never starts listening by itself."""
        on = need(params, "on", bool)
        films, awake = params.get("films"), params.get("awake")
        if films is not None and not isinstance(films, bool):
            raise RpcError(INVALID_PARAMS, "films must be true or false")
        if awake is not None and not isinstance(awake, bool):
            raise RpcError(INVALID_PARAMS, "awake must be true or false")
        lib = self._library()
        if on and self._share is None:
            share = sharing.Share(
                lib,
                changed=lambda: self.writer.notify("sharing.changed", {}),
                took=lambda: self.writer.notify("listening.changed", {}),
                watched=lambda whose: self.writer.notify("watching.changed", {"profile": whose}),
                films=films is True,
                awake=awake is not False,
                child=self._maybe_child,
            )
            share.start()
            self._share = share
        elif on and self._share is not None:
            if films is not None:
                self._share.films = films  # the next list a phone asks for has them, or not
            if awake is not None:
                self._share.awake = awake  # switched off: a Mac kept awake is let go at once
        elif not on:
            self._stop_sharing()
        return self.sharing_status({})

    def sharing_pair(self, params: dict[str, Any]) -> dict[str, Any]:
        """A six-digit code for pairing one device only, for an app from before 2026-12-24.
        The app now shows the one code of `sharing.setup` for every device."""
        self._library()
        if self._share is None:
            raise RpcError(USER_ERROR, "Switch sharing on first, then pair a device.")
        return self._share.new_code()

    def sharing_setup(self, params: dict[str, Any]) -> dict[str, Any]:
        """The six-digit code for the app to show, the one for every device (2026-12-24), and
        the app's profiles it tells a video app of (2026-11-06; section 3)."""
        self._library()
        try:
            profiles = sharing.setup_profiles(params.get("profiles"), for_code=True)
        except ValueError as exc:
            raise RpcError(INVALID_PARAMS, str(exc)) from None
        if self._share is None:
            raise RpcError(USER_ERROR, "Switch sharing on first, then add a device.")
        return self._share.new_setup_code(profiles)

    def sharing_profiles(self, params: dict[str, Any]) -> dict[str, Any]:
        """Every profile on the computer, from the app (2026-11-06, later), so a paired
        device can see when there's one it hasn't been set up with. Only their hashes are
        kept, in memory; works with sharing off too."""
        try:
            profiles = sharing.setup_profiles(params.get("profiles"))
        except ValueError as exc:
            raise RpcError(INVALID_PARAMS, str(exc)) from None
        return {"profiles": sharing.set_profiles(profiles)}

    def sharing_stop_pairing(self, params: dict[str, Any]) -> dict[str, Any]:
        if self._share is not None:
            self._share.stop_pairing()
        return self.sharing_status({})

    def sharing_forget(self, params: dict[str, Any]) -> dict[str, Any]:
        self._library()
        sharing.forget(need(params, "device_id", str))
        return self.sharing_status({})

    def sharing_forget_profile(self, params: dict[str, Any]) -> dict[str, Any]:
        """A profile was taken out of the app's list (2026-12-23): its devices' keys, its
        watching, its devices' films and the copies of its records go. Works with sharing off
        too, and needs no open library; one that never had any is no mistake. When some of it
        couldn't go, the rest has, and it's an error: the app asks again."""
        profile = _profile_of(params)
        try:
            return {"devices": sharing.forget_profile(profile, self._share)}
        finally:
            self.writer.notify("sharing.changed", {})

    def sharing_device_films(self, params: dict[str, Any]) -> dict[str, Any]:
        """The films each paired video app said it has downloaded (2026-11-10, section 3),
        with whether each is here already, asked for, or arriving. Read from what the
        devices said: works with sharing off too."""
        return {"devices": sharing.device_films(self._being_kept())}

    def _being_kept(self) -> list[str]:
        """The devices' films being copied into the Movies folder this moment."""
        share = self._share
        return share.being_kept() if share is not None else []

    def sharing_film_titles(self, params: dict[str, Any]) -> dict[str, Any]:
        """Which title each film in the Movies folder is, from the app (2026-12-23), for a
        paired video app's list of films. The whole set each time; kept in memory only,
        and works with sharing off too."""
        titles = need(params, "titles", list)
        if titles is None:
            raise RpcError(INVALID_PARAMS, "titles should be a list.")
        return {"count": sharing.set_film_titles(titles)}

    def sharing_want(self, params: dict[str, Any]) -> dict[str, Any]:
        """Ask for a film a paired video app has (or no longer want it): the device sends
        it at its next sync, while its app is open (2026-11-10)."""
        profile, device = need(params, "profile", str), need(params, "device", str)
        film, want = need(params, "film", str), params.get("want", True)
        if not isinstance(want, bool):
            raise RpcError(INVALID_PARAMS, "want must be true or false")
        # Nothing can come while it's off: it waited for ever (2026-12-28).
        if want and self._share is None:
            raise RpcError(
                USER_ERROR,
                "Sync is off, so your devices can't send anything. Switch it on in "
                "Settings → Sync, then choose Get It again.",
            )
        if want and self._share is not None and not self._share.films:
            raise RpcError(
                USER_ERROR,
                "Your devices can't send films just now. Switch on “Share your movies and "
                "downloaded videos too” in Settings → Sync, then choose Get It again.",
            )
        if not sharing.want_device_film(profile, device, film, want, self._being_kept()):
            raise RpcError(USER_ERROR, "That device hasn't said it has that film.")
        return {"devices": sharing.device_films(self._being_kept())}

    # -- methods: what's watched, for a paired video app (2026-10-16) --

    def watching_set(self, params: dict[str, Any]) -> dict[str, Any]:
        """A profile's watching, for its paired devices to have (section 3). Checked as a
        device's is; kept in watching.json, never in the library."""
        profile = _profile_of(params)
        try:
            revision = sharing.set_watching(profile, need(params, "watching", dict))
        except sharing.WatchingError as exc:
            raise RpcError(INVALID_PARAMS, exc.message) from None
        return {"revision": revision}

    def watching_sent(self, params: dict[str, Any]) -> dict[str, Any]:
        """What paired devices have sent of their watching, for the app to add to each
        profile's records."""
        return {"sent": sharing.sent_watching()}

    def watching_done(self, params: dict[str, Any]) -> dict[str, Any]:
        ids = need(params, "ids", list)
        if not all(isinstance(one, str) for one in ids):
            raise RpcError(INVALID_PARAMS, "ids should be the ids watching.sent gave.")
        return {"left": sharing.done_watching(ids)}

    def records_copy(self, params: dict[str, Any]) -> dict[str, Any]:
        """The app's own records of a profile (its Watchlist, what's watched and the rest) as
        they stand, kept as the day's copy (2026-12-23), once a day; never the library's."""
        profile, records = _profile_of(params), need(params, "records", dict) or {}
        if not all(isinstance(text, str) for text in records.values()):
            raise RpcError(INVALID_PARAMS, "records should be texts, each by its name.")
        if not records:
            raise RpcError(INVALID_PARAMS, "records has nothing in it to keep a copy of.")
        try:
            kept, day = copy_records(profile, records)
        except ValueError as exc:
            raise RpcError(INVALID_PARAMS, str(exc)) from None
        if kept:
            log.info("records: the day's copy is kept (%d records)", len(records))
        return {"kept": kept, "day": day}

    def records_copies(self, params: dict[str, Any]) -> dict[str, Any]:
        copies = record_copies(_profile_of(params))
        return {"copies": [{"day": day, "size": size} for day, size in copies]}

    def records_read(self, params: dict[str, Any]) -> dict[str, Any]:
        return {"records": read_records(_profile_of(params), need(params, "day", str) or "")}

    def youtube_stream(self, params: dict[str, Any]) -> dict[str, Any]:
        # `fresh`: the address given before has stopped working, so YouTube is asked
        # again; otherwise a video asked about moments ago isn't asked about twice.
        found = youtube.stream(
            need(params, "video_id", str), fresh=want(params, "fresh", bool) or False
        )
        return {"url": found.url, "http_headers": found.headers, "duration_s": found.duration_s,
                "likes": found.likes}  # fmt: skip

    def youtube_video(self, params: dict[str, Any]) -> dict[str, Any]:
        """A song's official music video, to play in the app: its sound, and its picture
        in each size on offer. Nothing is saved."""
        title, artist = need(params, "title", str), need(params, "artist", str)
        path = want(params, "path", str)
        video_id = want(params, "video_id", str)
        fresh = want(params, "fresh", bool) or False  # as for `youtube.stream`
        if video_id is not None:
            # A video played as itself (a channel's video, a trailer): that very one,
            # with nothing looked for by name.
            if not youtube.VIDEO_ID.fullmatch(video_id):
                raise RpcError(INVALID_PARAMS, "That isn't a video's id.")
            return self._video_answer(youtube.video(video_id, fresh=fresh), title, None)
        # A library song's file says which version it is: its version tag, and its title
        # as the owner writes a remix ("Song R"). Without it a remix would get the
        # original's video.
        versions = browse.version_tokens(self._library(), path) if path else ()
        with self._index(write=True) as index:  # the index keeps the search's answer
            match = youtube.find_video(title, artist, versions=versions, cache=index)
        if match is None:
            return {"found": False}
        return self._video_answer(
            youtube.video(match.video_id, fresh=fresh), match.title, match.duration_s
        )

    def _video_answer(self, found: Any, title: str, duration_s: float | None) -> dict[str, Any]:
        if not found.qualities:
            return {"found": False}

        def address(quality: Any) -> str:
            if not found.segmented:
                return quality.url
            # A long video: a list written here of this picture size with the sound,
            # read by the app's player from an address on this computer (`relay`).
            if self._relay is None:
                self._relay = relay.Relay()
            return self._relay.address_of(
                relay.master_playlist(
                    quality.url,
                    found.audio.url,
                    picture_codec=quality.codec,
                    sound_codec=found.sound_codec,
                    kbps=quality.kbps,
                    width=quality.width,
                    height=quality.height,
                    fps=quality.fps,
                )  # fmt: skip
            )

        return {
            "found": True,
            "video_id": found.video_id,
            "title": title,
            "duration_s": found.audio.duration_s or duration_s,
            "http_headers": found.audio.headers,
            "audio_url": found.audio.url,
            "likes": found.audio.likes,
            "segmented": found.segmented,
            "qualities": [{"label": q.label, "height": q.height, "fps": q.fps, "url": address(q)}
                          for q in found.qualities],
        }  # fmt: skip

    def lyrics_find(self, params: dict[str, Any]) -> dict[str, Any]:
        """Lyrics for a song being played from YouTube Music, or with `path` for one in the
        library (Karaoke, Edit Details), whose official track may be another cut
        (`pipeline.lyrics_query`). Looked up, never saved. `complete` is false when
        somewhere that may have them couldn't be asked: nothing found isn't then that
        there are none."""
        length = want(params, "duration_s", (int, float))
        query = lyrics.Query(
            title=need(params, "title", str),
            artist=want(params, "artist", str, "") or "",
            album=want(params, "album", str),
            duration_s=float(length) if length is not None else None,
            video_id=want(params, "video_id", str),
            official_s=float(length) if length is not None else None,
        )
        path = want(params, "path", str)
        with self._index(write=True) as index:  # the index keeps the answer for next time
            if path is not None:
                query = pipeline.lyrics_query(self._library(), index, path, query)
            found = lyrics.find(query, cache=index)
        return {
            "synced": found.synced, "plain": found.plain, "source": found.source,
            "complete": found.complete,
        }  # fmt: skip

    def queue_jobs(self, params: dict[str, Any]) -> dict[str, Any]:
        batch_id = need(params, "batch_id", str)
        with open_queue(self._library().paths, write=False) as store:
            jobs = store.jobs(batch_id=batch_id)
        return {"jobs": [{"job_id": job["id"], "kind": job["kind"], "state": job["state"],
                          "reason": job["reason"], "message": job["last_error"]}
                         for job in jobs]}  # fmt: skip

    def queue_tally(self, params: dict[str, Any]) -> dict[str, Any]:
        """How the newest batch of one kind of job stands, by each state's count: for a
        batch that runs for days and isn't in Downloads (the 256 swap, 2026-12-07,
        whose line in Settings says how far it's got). No batch: a `batch_id` of null.

        A swap that has been undone, or is over and swapped nothing, gives way to the one
        before it that swapped something and hasn't been undone, so that one can be too:
        `earlier` (2026-12-29) says which of the two the newest was ("undone", "nothing"),
        and is null when it's the newest that's told."""
        kind = need(params, "kind", str)
        with open_queue(self._library().paths, write=False) as store:
            batch_id, states = store.tally(kind)
            problem = store.meta(queue.SIGN_IN_PROBLEM) if kind in queue.SIGN_IN_KINDS else None
            gone = queue.undone_swaps(store) if kind == "swap" else []
            undone, earlier = batch_id in gone, None
            over = batch_id is not None and not (states.keys() & {"done", "queued", "running"})
            for one in store.batches(kind) if kind == "swap" and (undone or over) else []:
                if one not in gone and (then := store.tally_of(kind, one)).get("done"):
                    earlier = "undone" if undone else "nothing"
                    batch_id, states, undone = one, then, False
                    break
            if kind in queue.SIGN_IN_KINDS and store.meta(queue.PAUSED) == "1":
                problem = "Downloads are paused. Resume is on the Downloads page."
        return {
            "batch_id": batch_id, "total": sum(states.values()), "states": states,
            # Why its songs are waiting (the swap's sign-in, or the owner's pause: 2026-12-25),
            # while some are.
            "held": problem if states.get("queued") else None,
            "undone": batch_id is not None and undone, "earlier": earlier,
        }  # fmt: skip

    def queue_copied(self, params: dict[str, Any]) -> dict[str, Any]:
        """How a folder being copied in stands: a batch's, or the newest there was, with the
        folder itself, for the Import page to say after the app is opened again."""
        lib = self._library()
        found = queue.copied(lib.paths, want(params, "batch_id", str))
        item_id, folder = found.pop("item_id"), None
        if item_id is not None:
            with self._index() as index:
                item = index.item(item_id)
            source = state.sources(lib.load_state().data).get(item["source_id"]) if item else None
            folder = source.get("path") if source else None
        return {**found, "folder": folder}

    def queue_downloads(self, params: dict[str, Any]) -> dict[str, Any]:
        return queue.downloads_since(self._library().paths, want(params, "seen", str, None))

    def queue_dismiss(self, params: dict[str, Any]) -> dict[str, Any]:
        lib = self._library()
        if want(params, "waiting", bool, False):
            queue.dismiss_waiting(lib)  # every download that hasn't started
        elif want(params, "swap", bool, False):
            queue.stop_swap(lib)
        else:
            queue.dismiss_download(lib, need(params, "job_id", int))
        return {"downloads": queue.downloads(lib.paths)}

    def queue_retry(self, params: dict[str, Any]) -> dict[str, Any]:
        """One of the owner's downloads tried again, or every one that ended (2026-12-23), each
        from the old job's own operation."""
        lib = self._library()
        if want(params, "failed", bool, False):
            new = queue.retry_downloads(lib)
        else:
            new = queue.retry_downloads(lib, job_id=need(params, "job_id", int))
        if new:
            self.start_queue()
        return {"downloads": queue.downloads(lib.paths)}

    def lyrics_for_video(self, params: dict[str, Any]) -> dict[str, Any]:
        """A song's lyrics timed to its video, for the app to show while the video
        plays. Without `full` YouTube is asked nothing: only what's already known is
        given. With it (the app's Karaoke button) the video's sound is lined up with
        the song's and checked against the video's captions, and, when neither can do it,
        its words are timed by what's heard in it (`heard`, 2026-12-21), which is also how
        a mashup gets any. Never saved in the library."""
        lib = self._library()
        title, artist = need(params, "title", str), want(params, "artist", str, "") or ""
        video_id = need(params, "video_id", str)
        song_path = want(params, "song_path", str)
        full = bool(want(params, "full", bool, False))
        by_itself = bool(want(params, "by_itself", bool, False))
        video_length = want(params, "video_duration_s", (int, float))
        song_length = want(params, "song_duration_s", (int, float))
        with self._index(write=True) as index:  # the index keeps what's worked out
            found = videolyrics.for_video(
                lib, index, title=title, artist=artist, video_id=video_id,
                video_duration_s=float(video_length) if video_length is not None else None,
                song_path=song_path,
                song_video_id=want(params, "song_video_id", str),
                song_duration_s=float(song_length) if song_length is not None else None,
                video_path=want(params, "video_path", str), full=full, by_itself=by_itself,
            )  # fmt: skip
            if found.synced is None:
                words, others = None, ()
                if song_path:
                    words = browse.lyrics(lib, song_path)["plain"]
                if words is None and full:
                    length = float(song_length) if song_length is not None else None
                    known = self._published(lyrics.Query(title, artist, None, length), index)
                    words, others = known.plain, known.other_cuts
                listened = heard.for_song(
                    index,
                    heard.Song(title, artist, None, words, video_id=video_id, other_cuts=others),
                    lambda: None, ask=full,  # the video's own captions: no sound is fetched
                )  # fmt: skip
                if listened.synced:
                    found = listened
        return found.to_dict()

    @staticmethod
    def _published(query: lyrics.Query, index: Any) -> lyrics.Found:
        """What's published of a song, or nothing: with no answer just now, what's heard
        may still tell a mashup's words."""
        try:
            return lyrics.find(query, cache=index)
        except YouTubeBlockedError:
            raise
        except MusicOrgError as exc:
            log.info("lyrics: the words weren't looked up: %s", exc)
            return lyrics.Found("not_found")

    def lyrics_time(self, params: dict[str, Any]) -> dict[str, Any]:
        """Timed lyrics for the song that's playing, which has none (2026-12-21, the owner:
        "so the song ... would be able to sync if downloaded, or when played?"): what's
        been published for it by now, or its words timed by what's heard in it. `path` is
        a song in the library; without it, `video_id` is what's played from the service.
        The app asks by itself, once the lyrics have been on the screen for ten seconds.
        Never saved in the library. Lining two sounds up counts as a download."""
        lib = self._library()
        path = want(params, "path", str)

        def spend() -> None:
            queue.spend_download(lib.paths, "timing a song's lyrics", by_itself=True)

        with self._index(write=True) as index:
            if path is not None:
                return heard.for_library_song(lib, index, path, spend).to_dict()
            title, artist = need(params, "title", str), want(params, "artist", str, "") or ""
            video_id = need(params, "video_id", str)
            if not youtube.VIDEO_ID.fullmatch(video_id):
                return videolyrics.Timed(None).to_dict()  # SoundCloud writes no captions
            given = want(params, "duration_s", (int, float))
            length = float(given) if given is not None else None
            known = self._published(
                lyrics.Query(title, artist, None, length, video_id=video_id, official_s=length),
                index,
            )
            song = heard.Song(title, artist, length, known.plain, video_id=video_id,
                              other_cuts=known.other_cuts)  # fmt: skip
            return heard.for_song(index, song, spend).to_dict()

    def discover_suggest(self, params: dict[str, Any]) -> dict[str, Any]:
        """Songs the owner doesn't have, found from ones they do (Discover, v0.4).
        Lookups only: nothing is downloaded and the library isn't changed."""
        seeds = [discover.Seed.from_dict(seed) for seed in need(params, "seeds", list)]
        count = want(params, "count", int, 50)
        shuffle = want(params, "shuffle", str, "") or ""
        token = want(params, "token", str)
        exclude = want(params, "exclude", list, [])
        if len(exclude) > MAX_EXCLUDE or not all(isinstance(v, str) for v in exclude):
            raise RpcError(INVALID_PARAMS, f"exclude should be at most {MAX_EXCLUDE} video ids.")

        def progress(done: int, total: int) -> None:
            self.writer.notify("discover.progress", {"token": token, "done": done, "of": total})

        with self._index(write=True) as index:  # the index keeps YouTube Music's answers
            found = discover.suggest(
                self._library(), index, seeds, count, shuffle=shuffle, exclude=exclude,
                progress=progress, clean_first=self._kids["on"],
            )  # fmt: skip
        return self._clean(found, "picks", note="note")

    def discover_remixes(self, params: dict[str, Any]) -> dict[str, Any]:
        """Remixes and covers of the owner's songs that they don't have (Music Finder,
        2026-10-08). Lookups only. The answer is `discover.suggest`'s shape. Its progress
        carries the picks each search gave, for the page to show meanwhile (2026-12-23)."""
        count = want(params, "count", int, 50)
        shuffle = want(params, "shuffle", str, "") or ""
        token = want(params, "token", str)
        exclude = want(params, "exclude", list, [])
        if len(exclude) > MAX_EXCLUDE or not all(isinstance(v, str) for v in exclude):
            raise RpcError(INVALID_PARAMS, f"exclude should be at most {MAX_EXCLUDE} video ids.")

        def progress(done: int, total: int, picks: list[dict[str, Any]]) -> None:
            note: dict[str, Any] = {"token": token, "done": done, "of": total}
            # A child's page has only clean ones meanwhile: whether an explicit one has a clean
            # version, and so goes, isn't known until the last search.
            new = [one for one in picks if not self._kids["on"] or kids.is_clean(one)]
            self.writer.notify("discover.progress", note | ({"picks": new} if new else {}))

        with self._index(write=True) as index:
            found = discover.remixes(
                self._library(), index, count, shuffle=shuffle, exclude=exclude,
                progress=progress, clean_first=self._kids["on"],
            )  # fmt: skip
        return self._clean(found, "picks", note="note")

    def discover_playlists(self, params: dict[str, Any]) -> dict[str, Any]:
        """Playlists on YouTube Music around what the owner has been playing (Music
        Finder, 2026-10-08). Lookups only; one is read with `import.playlist`."""
        count = want(params, "count", int, 24)
        shuffle = want(params, "shuffle", str, "") or ""
        exclude = want(params, "exclude", list, [])
        if len(exclude) > MAX_EXCLUDE or not all(isinstance(v, str) for v in exclude):
            raise RpcError(INVALID_PARAMS, f"exclude should be at most {MAX_EXCLUDE} ids.")
        with self._index(write=True) as index:
            return discover.playlists(
                self._library(), index, count, shuffle=shuffle, exclude=exclude
            )

    def import_playlist(self, params: dict[str, Any]) -> dict[str, Any]:
        """A playlist from elsewhere, as its name and its songs (imports, v0.3). Only
        read: nothing is looked for or downloaded yet.

        `to_play`: its songs are to be shown and played as they are (Music Finder's
        Playlists), so a child's profile is given only the clean ones, with a sentence about
        the rest (2026-12-28: every explicit one was there, to play and to download)."""
        found = self._playlist_from(params)
        # Named as its playlist here will be (2026-12-30: one whose name had two spaces
        # together was made again at every press, the app finding none of that name).
        found["name"] = listening.tidy_name(found["name"])
        if not want(params, "to_play", bool, False) or not self._kids["on"]:
            return found
        tracks = found["tracks"]
        songs = [
            {**track["candidate"], "place": place}
            for place, track in enumerate(tracks)
            if track.get("candidate")
        ]
        shown, said = kids.clean_only(songs, allow_explicit=self._kids["allow_explicit"])
        kept = [{**tracks[song.pop("place")], "candidate": song} for song in shown]
        return {**found, "tracks": kept, "kids_note": said}

    def _playlist_from(self, params: dict[str, Any]) -> dict[str, Any]:
        source = need(params, "source", str)
        self._library()
        if source == "youtube":
            # A link, or one of the owner's own lists from `import.playlists` (signed in).
            playlist_id = want(params, "playlist_id", str)
            if playlist_id is not None:
                return imports.from_youtube_account(playlist_id)
            return imports.from_youtube(need(params, "link", str))
        if source == "spotify":
            return imports.from_spotify(need(params, "playlist_id", str))
        if source == "deezer":
            return imports.from_deezer(need(params, "link", str))
        if source == "lastfm":
            return imports.from_lastfm(need(params, "list", str))
        if source == "file":
            path, playlist = need(params, "path", str), want(params, "playlist", str)
            return imports.from_file(path, playlist, self._library())
        if source == "apple_music":
            return imports.from_apple_music(need(params, "link", str))
        if source == "music_app":
            return imports.from_music_app(need(params, "playlist_id", str))
        if source == "soundcloud":
            token = want(params, "token", str)

            def progress(done: int, total: int) -> None:
                if token is not None:
                    self.writer.notify(
                        "import.progress", {"token": token, "done": done, "of": total}
                    )

            return imports.from_soundcloud(need(params, "link", str), progress=progress)
        raise RpcError(INVALID_PARAMS, f"source should be one of: {', '.join(imports.SOURCES)}.")

    def import_playlists(self, params: dict[str, Any]) -> dict[str, Any]:
        """The playlists a signed-in service, or the Music app, has, to choose one from."""
        source = need(params, "source", str)
        if source == "spotify":
            return {"playlists": imports.spotify_playlists()}
        if source == "music_app":
            return {"playlists": imports.music_app_playlists()}
        if source == "youtube":
            return {"playlists": imports.youtube_playlists()}
        raise RpcError(
            INVALID_PARAMS, f"source should be one of: {', '.join(imports.LISTED_SOURCES)}."
        )

    # -- methods: sign-ins (for reading playlists) --

    def account_status(self, params: dict[str, Any]) -> dict[str, Any]:
        return {
            "spotify": spotify.status(),
            "lastfm": lastfm.status(),
            "youtube": _youtube_account(),
        }

    def account_connect(self, params: dict[str, Any]) -> dict[str, Any]:
        """Save the owner's Last.fm username and API key, once Last.fm has answered for
        them. There's no password and no sign-in page: Last.fm answers about any public
        profile, but only to an app with a key.

        Or (service `youtube`, 2026-12-07; any account's since 2026-12-26) the browser the
        owner's YouTube sign-in is read from, once songs have been looked at with it: only
        the browser's name is kept."""
        service = need(params, "service", str)
        if service == "youtube":
            return self._connect_youtube(need(params, "browser", str))
        if service != "lastfm":
            raise RpcError(INVALID_PARAMS, "service should be lastfm or youtube.")
        lastfm.connect(need(params, "user", str), want(params, "api_key", str))
        return self.account_status({})

    def _connect_youtube(self, browser: str) -> dict[str, Any]:
        """Look at up to `PREMIUM_CHECK_SONGS` songs with the browser's sign-in, the owner's
        downloads first (YouTube Music's own tracks, which it offers at 256 kbps to
        Premium), then any waiting in the queue. One that can't be had is passed over.

        A sign-in that YouTube gives songs to is kept, whatever the account (2026-12-26:
        until then only Premium's was): downloads use it when the service asks for one, a
        pause it asked for one with is over, and the owner's playlists are read with it.
        Whether it has Premium is kept with it: found when a song is offered at 256, or
        yt-dlp says YouTube shows it on the account (only ever a yes: it looks for YouTube
        Premium's logo, which YouTube Music Premium alone hasn't). With it, a swap waiting
        for the sign-in carries on; without, new songs come at 128 kbps."""
        songs = self._songs_to_check()
        if not songs:
            raise RpcError(
                USER_ERROR,
                "The check looks at one of your songs from YouTube Music, and this library "
                "has none yet, nor any waiting. Download a song first, then check again.",
            )
        name = youtube.browser_name(browser)
        looked, works, premium = 0, False, False
        gone: VideoUnavailableError | None = None
        try:
            for video_id in songs[: PREMIUM_CHECK_SONGS * 2]:
                try:
                    found = youtube.premium_check(browser, video_id)
                except VideoUnavailableError as exc:
                    gone = exc  # this song can't be had: another is looked at
                    continue
                looked += 1
                works = works or found["offers_128"] or found["offers_256"]
                if found["offers_256"] or found["premium"] is True:
                    premium = True
                if (premium and works) or looked >= PREMIUM_CHECK_SONGS:
                    break
        except SignInError:
            log.info("account: no sign-in to use was found in %s", name)
            self._sign_in_lost(browser)
            raise
        except youtube.YouTubeRefusedError:
            log.info("account: the sign-in from %s was turned away", name)
            raise
        if looked == 0 and gone is not None:
            raise gone
        if not works:
            log.info("account: the sign-in from %s was offered none of %d songs", name, looked)
            self._sign_in_lost(browser)
            raise RpcError(
                USER_ERROR,
                f"{name} is signed in to YouTube, but none of the {looked} songs looked at was "
                "offered to that account in the format the library keeps, so downloads can't "
                "use it. Try another account, or another browser.",
            )
        save_account("youtube", {"browser": browser, "premium": premium, "works": True,
                                 "checked_at": _now()})  # fmt: skip
        log.info("account: the sign-in from %s gets songs, and is used from now on", name)
        paths = self._library().paths
        go_on = queue.answer_with_sign_in(paths, browser)
        if premium and queue.lift_sign_in_hold(paths):
            go_on = True  # the swap was waiting for this
        if go_on:
            self.start_queue()
        return self.account_status({})

    def _songs_to_check(self) -> list[str]:
        """Songs to look at a sign-in with: the library's, its YouTube Music tracks first,
        then those waiting to download (a new library's first may be waiting for this)."""
        with self._index() as index:
            tracks = [t for t in index.library_tracks()
                      if not naming.is_video_path(str(t["rel_path"]))]  # fmt: skip
        tracks.sort(key=lambda t: t.get("source") != "youtube_music")
        waiting = [d for d in queue.downloads(self._library().paths) if not d["kept"]]
        found = [t.get("source_id") for t in tracks] + [d["video_id"] for d in waiting]
        return list(dict.fromkeys(
            one for one in found if isinstance(one, str) and youtube.VIDEO_ID.fullmatch(one)
        ))  # fmt: skip

    @staticmethod
    def _sign_in_lost(browser: str) -> None:
        """A check of the browser already chosen found no sign-in that works: kept, so
        Settings says so and new songs come at 128 until a check finds it again."""
        saved = youtube_sign_in()
        if saved is not None and saved.get("browser") == browser:
            save_account("youtube", {"browser": browser, "premium": False, "works": False,
                                     "checked_at": _now()})  # fmt: skip

    def account_sign_in(self, params: dict[str, Any]) -> dict[str, Any]:
        """Start signing in to Spotify: the engine listens on this computer for
        Spotify's answer, and the app opens the address given in the browser. The
        owner's password goes to Spotify's own page and nowhere else."""
        if need(params, "service", str) != "spotify":
            raise RpcError(INVALID_PARAMS, "service should be spotify.")

        def done(problem: str | None) -> None:
            self.writer.notify("account.changed", {"service": "spotify",
                                                   "signed_in": problem is None,
                                                   "problem": problem})  # fmt: skip

        return {"authorize_url": spotify.begin_sign_in(want(params, "client_id", str), done)}

    def account_sign_out(self, params: dict[str, Any]) -> dict[str, Any]:
        service = need(params, "service", str)
        if service == "spotify":
            spotify.sign_out()
        elif service == "lastfm":
            lastfm.forget()
        elif service == "youtube":
            save_account("youtube", None)  # only the browser's name was kept
        else:
            raise RpcError(INVALID_PARAMS, "service should be spotify, lastfm or youtube.")
        return self.account_status({})

    def import_find(self, params: dict[str, Any]) -> dict[str, Any]:
        """Each imported song found on YouTube Music, or known to be the owner's
        already. Lookups only; up to a hundred songs a call."""
        tracks = need(params, "tracks", list)
        token = want(params, "token", str)

        child, allow = self._kids["on"], self._kids["allow_explicit"]

        def clean(found: dict[str, Any]) -> dict[str, Any]:
            return kids.clean_found(found, allow_explicit=allow) if child else found

        def answered(done: int, total: int, found: dict[str, Any]) -> None:
            self.writer.notify("import.progress", {"token": token, "done": done, "of": total,
                                                   "found": clean(found)})  # fmt: skip

        # A long playlist takes an hour or more, a lot at a time (2026-12-30).
        with tools.keep_awake(), self._index(write=True) as index:  # (it keeps the answers)
            found = imports.find(
                self._library(), index, tracks, answered=answered, prefer_explicit=not child
            )
        return {"found": [clean(one) for one in found]}

    def import_folder(self, params: dict[str, Any]) -> dict[str, Any]:
        """A folder of the owner's songs (the Music app's own, an iTunes folder) read, each
        song looked for, and an adopt plan made of them, as a job (2026-12-23). The folder
        is only read; nothing is copied until the plan is applied (`plan.apply`)."""
        folder = Path(need(params, "path", str))
        lib = self._library()

        def work(progress: Callable[..., None]) -> dict[str, Any]:
            with open_index(lib.paths, write=True) as index:
                found = imports.copy_in_folder(lib, index, folder, progress=progress)
            self._review_changed()
            return found

        return self._start_job("import.folder", work)

    # -- methods: the Artist page --

    def artist_search(self, params: dict[str, Any]) -> dict[str, Any]:
        """The artists YouTube Music finds for what was typed (the Artists page)."""
        query = need(params, "query", str)
        self._library()
        with self._index(write=True) as index:  # the index keeps YouTube Music's answers
            return artist.search(index, query)

    def artist_info(self, params: dict[str, Any]) -> dict[str, Any]:
        """An artist's page on YouTube Music, by their name or their id, with which of
        their songs the owner has. Lookups only."""
        name, artist_id = want(params, "name", str), want(params, "artist_id", str)
        if (name is None) == (artist_id is None):
            raise RpcError(INVALID_PARAMS, "Give a name or an artist_id (one of them).")
        with self._index(write=True) as index:  # the index keeps YouTube Music's answers
            found = artist.info(self._library(), index, name=name, artist_id=artist_id)
        return self._clean(found, "songs")

    def artist_songs(self, params: dict[str, Any]) -> dict[str, Any]:
        playlist_id = need(params, "playlist_id", str)
        with self._index(write=True) as index:
            return self._clean(artist.songs(self._library(), index, playlist_id), "songs")

    def artist_album(self, params: dict[str, Any]) -> dict[str, Any]:
        browse_id = need(params, "browse_id", str)
        with self._index(write=True) as index:
            return self._clean(artist.album(self._library(), index, browse_id), "songs")

    def search_ytmusic(self, params: dict[str, Any]) -> dict[str, Any]:
        query = need(params, "query", str).strip()
        limit = want(params, "limit", int, 10)
        if not query:
            raise RpcError(INVALID_PARAMS, "query is empty.")
        if not 1 <= limit <= 100:
            raise RpcError(INVALID_PARAMS, "limit must be 1 to 100.")
        found = youtube.search_songs(query, limit)
        results = []
        for c in found:
            data = c.to_dict()
            data.update(candidate_id=match.candidate_id("search", c.video_id), version_tokens=[],
                        score=None, reasons=[])  # fmt: skip
            results.append(data)
        # `more`: there may be more to ask for, whatever a child's profile leaves out of these
        # (2026-12-28: one explicit song among them, and there was no Show More).
        answer = {"results": results, "more": len(found) >= limit and limit < 100}
        return self._clean(answer, "results")

    def search_uploads(self, params: dict[str, Any]) -> dict[str, Any]:
        """Fans' mashups and remixes, put up as a video and never released (2026-12-21),
        in the shape `search.ytmusic` gives, named as the library would name them. In a
        child's profile none is given: nobody marks an upload as clean."""
        query = need(params, "query", str).strip()
        limit = want(params, "limit", int, 8)
        if not query:
            raise RpcError(INVALID_PARAMS, "query is empty.")
        if not 1 <= limit <= 25:
            raise RpcError(INVALID_PARAMS, "limit must be 1 to 25.")
        if self._kids["on"]:
            return {"results": []}
        results = []
        for c in youtube.search_uploads(query, limit):
            data = c.to_dict()
            data.update(candidate_id=match.candidate_id("search", c.video_id), version_tokens=[],
                        score=None, reasons=[])  # fmt: skip
            results.append(data)
        return {"results": results}

    def search_soundcloud(self, params: dict[str, Any]) -> dict[str, Any]:
        """Tracks on SoundCloud for these words (2026-10-12), in the shape
        `search.ytmusic` gives: each one's `video_id` is "sc:" and its number, and is
        taken wherever a video's id is (`youtube.stream`, a download plan). In a child's
        profile none is given: SoundCloud marks nothing as clean."""
        query = need(params, "query", str).strip()
        limit = want(params, "limit", int, 25)
        if not query:
            raise RpcError(INVALID_PARAMS, "query is empty.")
        if not 1 <= limit <= youtube.SOUNDCLOUD_MOST:
            raise RpcError(INVALID_PARAMS, f"limit must be 1 to {youtube.SOUNDCLOUD_MOST}.")
        results = []
        for c in youtube.soundcloud_search(query, limit):
            data = c.to_dict()
            data.update(candidate_id=match.candidate_id("search", c.video_id), version_tokens=[],
                        score=None, reasons=[])  # fmt: skip
            results.append(data)
        return self._clean({"results": results}, "results")


def review_item(
    index: Any, folders: dict[str, Path], gate: dict[str, Any], item: dict[str, Any]
) -> dict[str, Any]:
    """An item in the ReviewItem shape (docs/ENGINE_API.md → Shapes)."""
    candidates = [c["payload"] for c in index.candidates(item["id"])]
    first = candidates[0]["video_id"] if candidates else None
    verdict = gate.get(item["id"], {}).get(first or "", None) if first else None
    return {
        "item_id": item["id"],
        "source_path": scan.item_path(folders, item),
        "parsed": {
            "artist": item.get("parsed_artist"),
            "title": item.get("parsed_title"),
            "version_tokens": item.get("parsed_version_json") or [],
            "confidence": item.get("parse_confidence"),
        },  # fmt: skip
        "duration_s": item.get("duration_s"),
        "state": item["state"],
        "reasons": item.get("reasons_json") or [],
        "candidates": candidates,
        "fingerprint": verdict,
    }


def _languages(params: dict[str, Any]) -> list[str]:
    """`languages`: every code and name one language goes by."""
    said = [one for one in need(params, "languages", list) if isinstance(one, str) and one.strip()]
    if not said:
        raise RpcError(INVALID_PARAMS, "languages should be a list of a language's codes.")
    return said[:12]


def _version(package: str) -> str | None:
    try:
        return version(package)
    except PackageNotFoundError:
        return None


def _allow_more_files() -> None:
    """Let the engine have `FILES_OPEN` files open at once (2026-12-21). macOS gives an app
    opened from the Dock or at login 256, connections counted among them, and the engine has
    some forty of its own; libtorrent takes up to 188 for the people sharing films. Three
    open films arriving slowly had 245 open, and 257 when let. Past it, libtorrent couldn't
    open a film's file and stopped the film for good, as though nobody shared it (and
    nothing else in the engine can open a file either). Windows has no such limit."""
    try:
        import resource
    except ImportError:
        return
    now, most = resource.getrlimit(resource.RLIMIT_NOFILE)
    wanted = FILES_OPEN if most == resource.RLIM_INFINITY else min(FILES_OPEN, most)
    if now == resource.RLIM_INFINITY or now >= wanted:
        return
    try:
        resource.setrlimit(resource.RLIMIT_NOFILE, (wanted, most))
    except (OSError, ValueError) as exc:
        log.warning("serve: the engine may only have %d files open: %s", now, exc)


def serve() -> int:
    """`musicorg serve`: speak JSON-RPC on stdin and stdout until stdin closes."""
    proto = protect_stdout()
    _allow_more_files()
    reader = sys.stdin.buffer
    server = Server(reader, Writer(proto))
    if hasattr(signal, "SIGTERM") and threading.current_thread() is threading.main_thread():
        _heed_sigterm(server)
    server.on_stopping = lambda: _leave_after(SHUTDOWN_LIMIT_S)
    log.info("serve: started (engine %s)", __version__)
    # deno, which every song from the music service needs, is looked for now, in the
    # background, rather than when the first song is clicked: on a busy Mac its first
    # start takes half a minute (2026-11-17). Not when answers are only replayed.
    if not os.environ.get(youtube.REPLAY_ENV):
        tools.warm_up()
    return server.run()


def _heed_sigterm(server: Server) -> None:
    """SIGTERM ends the read loop, which then shuts down cleanly; once it's over, another
    one changes nothing: it cut the shutting down short, the library's lock and the last
    of the watching with it (found 2026-12-26; macOS going off tells every program, the
    engine whose app has just closed it too).

    One that comes just as the loop goes back to waiting for the app, or that the system
    hands to another thread, doesn't wake it: Python acts on it when the loop next does
    something, which with a quiet app was never. So the loop's own thread is told again
    until it has heard."""

    def on_term(signum: int, frame: Any) -> None:
        if server.leaving:
            return
        server.leaving = True
        server.stopping.set()
        raise Stop

    if not hasattr(signal, "pthread_kill"):  # Windows, which sends no such signal
        signal.signal(signal.SIGTERM, on_term)
        return
    heard, came = os.pipe()  # Python's own handler writes there the moment a signal comes
    os.set_blocking(came, False)
    signal.set_wakeup_fd(came, warn_on_full_buffer=False)
    signal.signal(signal.SIGTERM, on_term)
    loop = threading.get_ident()

    def tell_again() -> None:
        while os.read(heard, 1) != bytes([signal.SIGTERM]):
            pass
        while not server.leaving:
            time.sleep(0.2)
            if not server.leaving:
                signal.pthread_kill(loop, signal.SIGTERM)

    threading.Thread(target=tell_again, daemon=True, name="sigterm").start()


def _leave_after(seconds: float) -> None:
    """Once the engine has begun to stop: if it's still here after `seconds` (a part
    that won't let go, or a thread Python waits for at the end), it leaves anyway."""

    def leave() -> None:
        time.sleep(seconds)
        log.warning("serve: stopping took longer than %.0f s, so the engine left anyway", seconds)
        logging.shutdown()
        os._exit(0)

    threading.Thread(target=leave, daemon=True, name="leave").start()
