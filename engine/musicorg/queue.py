"""The throttled download queue (step 09a), in `.musicorg/queue.sqlite`.

Bulk downloading is what gets a home connection blocked by YouTube, so there is exactly
one queue, it survives quitting, and it goes slowly:

- One job at a time. A random 8–25 s pause between downloads; 20–40 s for the first 20
  of a session ("quiet start"). The pause counts from this computer's last download,
  so a run that has just started waits out what's left of it (reopening the app isn't a
  way round the pause). At most 300 downloads in any 24 hours. All of these are
  in config.json under "throttle" (config.THROTTLE_DEFAULTS).
- **Retries:** after 1 min, 5 min, 30 min and 2 h. When the retry after the 2 h wait
  fails too, the job ends `failed` with its last error.
- **A download refused** (HTTP 403), or one the network dropped (a timeout, a lost
  connection), by the owner's rule of 2026-10-10. That download is left alone for 15
  minutes and tried again (15 minutes each time, as often as any retry). The queue
  moves on to another one a minute after the refusal. If that one is refused too (two
  different downloads in a row, nothing having come through between them), the whole
  queue rests for 30 minutes; then a third, one not refused yet if there is one, is
  tried, and if it's refused as well the queue pauses for 6 hours. Before that it was
  three in a row and six hours at once, the next tried at the usual pace; refusals
  turned out to come one attempt at a time, the same song arriving at the next try.
  **Different downloads** (the owner's yes, 2026-10-08): one song YouTube won't hand
  over, tried again and again, is that song's trouble and counts once, however often
  it's retried; it used to use up all three by itself, and stopped everything for an
  evening over one song. A download that comes through starts the count again.
- **YouTube refusing us** ("confirm you're not a bot", HTTP 429) pauses the whole queue
  at once (`paused_by_youtube`, as the rest and the pause above are too): for an hour the
  first time, three the second, and 6 from then on, until a song comes, which starts the
  waits again (`REFUSED_WAITS`). It was 6 hours every time until 2026-12-26: a try made
  eleven minutes into one had brought three songs, and eight songs took days (the owner:
  "try to improve the download aspect as much as possible"). One download asks at the end
  of a wait and no more. A pause is never retried in a tight loop and never worked around.
  The next session starts with the quiet-start pace again.
- **The song it was refused for goes behind the others** (2026-12-27): what asks at the end
  of the wait is a different one, if there is one. The same song asked each time, and on
  the owner's list it was turned away on three days running, with four behind it that were
  never asked for; others had come within a minute of a refusal. It's behind everything
  until something has come, then behind the others of its sort (a song asked for never
  waits for the whole 256 swap), the one turned away longest ago first. Turned away again
  though another has come since, it's this song's own trouble and the try is counted, so
  it ends `failed` after five, as a job of any kind does (`TURNED_AWAY`).
- **"Sign in to confirm you're not a bot", with a sign-in set up** (2026-12-26, the owner,
  whose downloads had stood still over it: "Build the sign-in"): it's answered with the
  owner's own YouTube sign-in, read from their browser (Settings → Downloads), instead of
  pausing. The same song is asked for again after the usual gap, signed in, and so is
  every one after it for six hours; then one is asked for without it again, so the
  account is used only while the service wants it. Turned away signed in as well, or the
  sign-in can't be read: the pause above, saying so. HTTP 429 always pauses: that's asking
  too much, which no sign-in answers. A sign-in checked in Settings while such a pause is
  on ends it (`answer_with_sign_in`).
- **One video's problem is only that job's:** age-restricted, private, removed or
  region-blocked → `needs_review` with `video_unavailable`, and the queue carries on.
  ("Sign in to confirm your age" is one video; "confirm you're not a bot" is us.)
- **Format 140 not offered** → `needs_review` with `format_140_unavailable`, after one
  retry: the research saw YouTube answer "format not available" for a video and offer it
  minutes later. The retry asks for format 140 again; there's never a fallback format.
  The 256 swap's format 141 the same way, as `format_256_unavailable` (2026-12-07).
- **The YouTube Music Premium sign-in can't be used** (2026-12-07: no sign-in in the
  browser, its cookies unreadable, or no Premium on it) → the job goes back to the queue
  uncounted and the queue pauses, saying why, as the owner's own pause: every song after
  it would fail the same way. Resuming tries again.
- **What can go goes on** (2026-12-24): while downloads can't go, a folder copied in, an
  edit or a tidy goes on, and at the daily limit lyrics and covers too. In a pause by
  YouTube, its rest or a hold, nothing that asks a service anything goes, but for the songs
  below. Songs are also copied in during the pause between two downloads.
- **SoundCloud's songs go on in YouTube's pause and its rest** (2026-12-27): it's never
  YouTube that's asked for them. They keep to everything else a download does: the pace, the
  day's limit, the owner's pause, the queue's own hold and the room on the drive. Nothing
  that happens to one counts for or against YouTube, its pause or the songs it turned away.
  SoundCloud refusing one pauses nothing: that song is tried again in 15 minutes. Three
  different ones refused alike in a row hold the queue, as any songs failing alike do.
- `queue pause` / `resume` flip a flag in queue.sqlite without the library lock; `queue
  run` checks it between jobs. The owner's pause is on downloads: what else is queued goes
  on, as at the daily limit (2026-12-25). A YouTube pause isn't lifted by `resume`; the
  owner's Try Now makes one try in the middle of one (`try_now`, 2026-12-26).
- On start, jobs left `running` by a crash go back to `queued`, and their staging
  folders are discarded.

Jobs belong to an open batch (made by `apply`, step 09b) and the batch is closed when its
last job ends. What a job does depends on its kind: step 09b registers the handlers
(`register`). A handler gets a `JobContext` and returns an `Outcome`; it downloads only
through `ctx.download()`, which applies the pace and the daily cap.
"""

from __future__ import annotations

import hashlib
import json
import logging
import math
import random
import shutil
import signal
import threading
import time
from collections import Counter, deque
from collections.abc import Callable, Iterator, Sequence
from contextlib import contextmanager
from dataclasses import dataclass, field, replace
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

from musicorg import fileops, tools, youtube
from musicorg.config import (
    READ_ONLY,
    Config,
    is_read_only,
    load_download_times,
    on_disk_away,
    save_download_times,
    youtube_sign_in,
)
from musicorg.errors import (
    ConfigError,
    DailyLimitError,
    DownloadError,
    FormatUnavailableError,
    MusicOrgError,
    NotFoundError,
    OfflineError,
    SignInError,
    UserError,
    VideosFolderError,
    VideoUnavailableError,
    YouTubeBlockedError,
    YouTubePausedError,
    YouTubeRefusedError,
)
from musicorg.index import QueueStore, open_queue
from musicorg.library import Library
from musicorg.naming import LibraryPaths

log = logging.getLogger(__name__)

JOB_STATES = ("queued", "running", "done", "failed", "needs_review", "cancelled")
QUEUE_STATES = ("running", "idle", "paused", "paused_by_youtube", "held")

BACKOFF = (timedelta(minutes=1), timedelta(minutes=5), timedelta(minutes=30), timedelta(hours=2))
MAX_ATTEMPTS = 1 + len(BACKOFF)  # the first try, then a retry after each wait
# One somebody is waiting for (`Kind.waited_for`): once more, this soon.
SOON, WAITED_FOR_ATTEMPTS = timedelta(seconds=5), 2
FORMAT_TRIES = 2  # format 140 missing: one retry first (the research's deviation)
# A download refused, or dropped by the network (the owner's rule, 2026-10-10):
REFUSED_RETRY = timedelta(minutes=15)  # that download is left alone this long
AFTER_REFUSAL = timedelta(minutes=1)  # and the queue moves on to another after this
NETWORK_FAILURES_TO_REST = 2  # different downloads in a row: the queue rests,
REST = timedelta(minutes=30)  # this long,
NETWORK_FAILURES_TO_PAUSE = 3  # and at the third it pauses (`youtube_pause_hours`)
# YouTube turning this computer away ("not a bot", HTTP 429): the hours the queue pauses, by
# how often in a row with no song between; never more than `youtube_pause_hours`.
REFUSED_WAITS = (1, 3)
RETRY_WAIT_LIMIT = timedelta(minutes=30)  # `queue run` waits for a retry this soon; else stops
# The internet can't be reached (2026-12-23): the job waits this long, its attempt not counted,
# and the queue's next download as long. Nothing is paused or counted as a refusal.
OFFLINE_WAIT = timedelta(minutes=1)
DAY = timedelta(hours=24)
# The computer's clock put right (2026-12-23): a date further ahead than the queue ever
# writes one was written while the clock was wrong (a year ahead, say), and is let go of
# rather than waited for. A minute's difference is only the clock being set.
CLOCK_SLACK = timedelta(minutes=1)
# No job waits longer to retry: a day, for lyrics that need a download at the day's limit.
LONGEST_RETRY = max(*BACKOFF, REFUSED_RETRY, OFFLINE_WAIT, DAY)
# Downloads held by the queue itself (2026-12-23, the audit): a change at the service fails
# every song the same way, and so does a full drive, and a long list burnt down to `failed`
# song by song, each try counted in the day's limit.
SAME_FAILURES_TO_HOLD = 3  # different songs in a row failing the same way:
SAME_FAILURE_HOLD = timedelta(hours=1)  # downloads wait this long, then one song tries again
ROOM_TO_DOWNLOAD = 1000**3  # bytes free on the library's drive before a download,
COPY_KINDS = ("adopt", "share")  # or before a song is copied in by these (2026-12-24)
NO_ROOM_WAIT = timedelta(minutes=10)  # looked at again this often
LONGEST_HOLD = max(SAME_FAILURE_HOLD, NO_ROOM_WAIT)


def longest_wait(config: Config | None = None) -> timedelta:
    """The longest the queue ever stops for before it can go on by itself: the day's limit,
    a pause by YouTube or its rest, a retry, a hold (2026-12-23: `serve` caps its wait to
    start the queue again by it, so a clock put back can't lengthen that)."""
    hours = (config if config is not None else Config.load()).throttle()["youtube_pause_hours"]
    return max(DAY, timedelta(hours=hours), REST, LONGEST_RETRY, LONGEST_HOLD) + CLOCK_SLACK


# queue_meta keys
PAUSED = "paused"  # "1" while the owner has paused the downloads
# Why the 256 swap's jobs are waiting (2026-12-07): the YouTube Music Premium sign-in
# couldn't be used, or songs in a row weren't offered at 256 kbps. Only the jobs that
# need the sign-in wait (`SIGN_IN_KINDS`); everything else in the queue goes on. A
# sign-in that checks out again lifts it (`lift_sign_in_hold`), and so does a resume.
SIGN_IN_PROBLEM = "sign_in_problem"
SWAP_UNDONE = "swap_undone"  # the batches of the 256 swaps that were undone (`undone_swaps`)
SIGN_IN_KINDS = ("swap",)
# How long what's waiting takes (`_time_left`): what a download takes beside its pause (the
# download, its check, its tags), roughly; and a list longer than this isn't reckoned to its end.
WORK_S_PER_DOWNLOAD = 10
MOST_RECKONED = 20_000
# Songs the swap asked for in a row that weren't offered at 256 kbps. yt-dlp can't say
# for sure whether YouTube sees Premium on an account (it looks for YouTube Premium's
# logo, which YouTube Music Premium alone doesn't have), so this is how a sign-in that
# has lost Premium shows: at this many the swap waits, instead of every song after it
# going to review.
SWAP_MISSES = "swap_misses_in_a_row"
SWAP_MISSES_TO_HOLD = 5
NOT_AT_256 = (
    f"{SWAP_MISSES_TO_HOLD} songs in a row weren't offered at 256 kbps, so the swap is "
    "waiting: the account signed in may not have Premium any more. Check the sign-in in "
    "Settings → Plugins → Downloads → Sign-In for Downloads, and the swap carries on once "
    "it's found."
)
# Until when the downloads are made with the owner's YouTube sign-in, because the service
# asked for one (2026-12-26: `_Runner._sign_in`).
SIGNED_IN_UNTIL = "signed_in_until"
SIGNED_IN_FOR = timedelta(hours=6)  # then one download asks without it again
SIGN_IN_WOULD_HELP = (
    "With a sign-in set up in Settings → Plugins → Downloads, they'd go on without waiting."
)
ASKED_AGAIN_SIGNED_IN = "The service asked for a sign-in, so this is asked for again with yours."
SIGN_IN_WASNT_ENOUGH = (
    "The service still asked with your sign-in given. Another browser's may do, or it lifts by "
    "itself with time."
)
SIGN_IN_NEEDS_CHECKING = (
    "The sign-in set up in Settings → Plugins → Downloads couldn't be used when it was last "
    "checked: check it again, or choose another browser."
)
SIGN_IN_GIVEN = "sign_in_given"  # the browser whose sign-in was given when YouTube still refused
YOUTUBE_PAUSED_UNTIL = "youtube_paused_until"
YOUTUBE_PAUSE_REASON = "youtube_pause_reason"
YOUTUBE_REFUSALS = "youtube_refusals"  # pauses in a row by YouTube's refusal (`REFUSED_WAITS`)
# The owner's Try Now (2026-12-26: `try_now`): until when the pause it lifted was on, when it
# was made, and how long after a refusal or another try one may be.
TRIED_IN_PAUSE_UNTIL = "tried_in_pause_until"
YOUTUBE_REFUSED_AT = "youtube_refused_at"
BETWEEN_TRIES = timedelta(minutes=10)
# JSON {job: whether a download has come since}: the jobs YouTube turned this computer away at,
# the one longest ago first (2026-12-27: `_note_turned_away`).
TURNED_AWAY = "turned_away"
ASKED_AFTER_THE_OTHERS = (
    "The service wanted to know who's asking when this one's turn came, so it's asked for "
    "again after the others."
)
ONLY_THIS_ONE_TURNED_AWAY = (
    "The service wants to know who's asking each time this one's turn comes, though others "
    "have come through. It may come with a sign-in (Settings → Plugins → Downloads), or another "
    "day."
)
ONLY_THIS_ONE_SIGNED_IN = (
    "The service wants to know who's asking each time this one's turn comes, even with your "
    "sign-in, though others have come through. It may come another day."
)
HELD_UNTIL = "held_until"  # downloads held by the queue itself until then (2026-12-23)
HELD_REASON = "held_reason"  # and why, in the owner's words
SAME_FAILURES = "same_failures"  # JSON {"sign", "who": [...]}: the songs failing alike, in a row
SOUNDCLOUD_SAME_FAILURES = "soundcloud_same_failures"  # the same, of SoundCloud's songs
DOWNLOADS = "downloads_24h"  # JSON list of the times of downloads in the last 24 hours
# JSON: the downloads refused in a row, each (its video's id) with its job
NETWORK_FAILURES = "network_failures_in_a_row"


# ---- what jobs return, and the kinds of job --------------------------------------------


@dataclass(frozen=True)
class Outcome:
    """How a job ended: `done`, or `needs_review` with a review reason (ENGINE_API.md)."""

    state: str
    reason: str | None = None
    message: str | None = None

    @classmethod
    def done(cls, message: str | None = None) -> Outcome:
        return cls("done", None, message)

    @classmethod
    def needs_review(cls, reason: str, message: str | None = None) -> Outcome:
        return cls("needs_review", reason, message)


Handler = Callable[["JobContext"], Outcome]


@dataclass(frozen=True)
class Kind:
    handler: Handler
    network: bool  # downloads: waits for its turn and counts toward the daily cap
    # Someone is waiting for it (an edit, a delete): tried once more in a few seconds, which
    # finishes one that was half done, then over and said, never done later (2026-12-28: a
    # locked file's edit was tried for two and a half hours with nothing said, and could go
    # over a newer one).
    waited_for: bool = False


KINDS: dict[str, Kind] = {}


def register(kind: str, handler: Handler, *, network: bool, waited_for: bool = False) -> None:
    """Say what jobs of `kind` do (step 09b: replace and adopt)."""
    KINDS[kind] = Kind(handler, network, waited_for)


@dataclass
class Clock:
    """Time, for the queue. Tests pass a fake one."""

    now: Callable[[], datetime] = field(default=lambda: datetime.now(UTC))
    sleep: Callable[[float], None] = field(default=time.sleep)
    uniform: Callable[[float, float], float] = field(default=random.uniform)


# How far along the download that's running is, by job id: the bytes so far and the bytes
# in all (None while YouTube hasn't said). Kept in memory by the process that runs the
# queue, for `downloads()` to report. A queue run by another process (`musicorg queue
# run` beside the app) reports none.
_progress: dict[int, tuple[int, int | None]] = {}
_progress_lock = threading.Lock()
AUDIO_BYTES_PER_S = 16_200  # format 140, measured: for guessing a video's sound in advance


class _Meter:
    """Counts a download's bytes for `_progress`. A song is one file. A video is two,
    its picture and then its sound: the second file's bytes follow on from the first's,
    and until it starts its size is guessed (`expected_extra`), so the share shown
    doesn't jump back when it does."""

    def __init__(
        self, job_id: int, forward: youtube.ProgressHook | None, expected_extra: int = 0
    ) -> None:
        self.job_id, self.forward = job_id, forward
        self.before = 0  # the bytes of the files already finished
        self.last: tuple[int, int | None] = (0, None)
        self.extra = expected_extra
        with _progress_lock:
            _progress[job_id] = (0, None)

    def __call__(self, done: int, total: int | None) -> None:
        if done < self.last[0]:  # a new file has started
            self.before += self.last[1] or self.last[0]
            self.extra = 0
        self.last = (done, total)
        whole = self.before + total + self.extra if total else None
        with _progress_lock:
            _progress[self.job_id] = (self.before + done, whole)
        if self.forward is not None:
            self.forward(done, total)

    def finished(self) -> None:
        """All of it has arrived: the job goes on to check and tag it."""
        with _progress_lock:
            done, whole = _progress.get(self.job_id, (0, None))
            _progress[self.job_id] = (max(done, whole or 0), max(done, whole or 0) or None)


def progress_of(job_id: int) -> float | None:
    """The share of a running download that has arrived (0 to 1), or None if that isn't
    known: it hasn't started, YouTube hasn't said how big it is, or another process is
    running the queue."""
    with _progress_lock:
        done, whole = _progress.get(job_id, (0, None))
    return round(min(1.0, done / whole), 3) if whole else None


class _DailyCapReached(Exception):
    def __init__(self, resume_at: datetime) -> None:
        super().__init__("daily cap")
        self.resume_at = resume_at


class JobContext:
    """What a handler gets: the library, the job's open batch, the job itself, and
    `download()`."""

    def __init__(self, runner: _Runner, batch: fileops.Batch, job: dict[str, Any]) -> None:
        self._runner = runner
        self.lib = runner.lib
        self.batch = batch
        self.job = job
        self.downloaded = 0
        self.refused: YouTubeBlockedError | None = None  # (or the sign-in that couldn't be read)

    @property
    def payload(self) -> dict[str, Any]:
        return self.job["payload"]

    def went_without(self, exc: YouTubeBlockedError) -> None:
        """A song that's here is kept without its lyrics or cover, which couldn't be asked
        for (2026-12-24: a finished download was thrown away over them). If that was
        YouTube refusing us, the queue still pauses for it, once the job has ended."""
        if isinstance(exc, YouTubeRefusedError | YouTubePausedError | SignInError):
            self.refused = exc

    def staging(self) -> Path:
        """This job's own empty folder in `_Staging/<batch_id>/`."""
        return fileops.stage_dir(self.batch, staging_name(self.job["id"]))

    def download(
        self,
        video_id: str,
        progress: youtube.ProgressHook | None = None,
        *,
        premium: youtube.Premium | None = None,
    ) -> tuple[Path, dict[str, Any]]:
        """Download a video's audio (format 140, or with `premium` format 141: see
        `youtube.download_audio`) into this job's staging folder, keeping to the pace and
        the daily cap."""
        self._runner.wait_for_download_turn()
        counted = self._runner.count_download()
        self.downloaded += 1
        meter = _Meter(self.job["id"], progress)
        try:
            found = youtube.download_audio(
                video_id, self.staging(), progress=meter, premium=premium
            )
            meter.finished()
            if not youtube.is_soundcloud(video_id):
                self._runner.answered(self.job["id"])
            return found
        except MusicOrgError as exc:
            self._not_a_download(exc, counted)
            raise
        finally:
            self._runner.downloaded()

    def _not_a_download(self, exc: MusicOrgError, counted: Any) -> None:
        """Take a download that fetched nothing out of the day's count: the sign-in is read
        before anything is fetched, with no internet nothing was (2026-12-23: offline for
        hours, each minute's try used one of the day's), and nor was anything when YouTube
        only asked who we are (2026-12-26), or while everything through the gate waits
        (2026-12-27: `youtube.RateLimiter`'s own pause). Told that it's too many requests,
        it's counted."""
        asked = exc.message in (youtube.DOWNLOADS_REFUSED, youtube.DOWNLOADS_REFUSED_SIGNED_IN)
        if asked or isinstance(exc, SignInError | OfflineError | YouTubePausedError):
            self._runner.uncount_download(counted)
            self.downloaded -= 1

    def download_video(
        self,
        video_id: str,
        height: int,
        fps: int | None = None,
        progress: youtube.ProgressHook | None = None,
        *,
        at_most: bool = False,
    ) -> tuple[Path, dict[str, Any]]:
        """Download a video (its picture at `height`, joined to its sound) into this
        job's staging folder. One download, for the pace and the daily cap, like a song.
        `at_most`: the largest picture up to `height` (a video kept outside the library)."""
        self._runner.wait_for_download_turn()
        counted = self._runner.count_download()
        self.downloaded += 1
        meter = _Meter(self.job["id"], progress, expected_extra=self._sound_bytes())
        try:
            found = youtube.download_video(
                video_id,
                self.staging(),
                height=height,
                fps=fps,
                at_most=at_most,
                progress=meter,
            )
            meter.finished()
            self._runner.answered(self.job["id"])
            return found
        except MusicOrgError as exc:
            self._not_a_download(exc, counted)
            raise
        finally:
            self._runner.downloaded()

    def spend_download(self) -> None:
        """Count one download for a job that takes as much from YouTube as one without
        saving a file: a song's whole sound, fetched into memory to line its lyrics up
        with the owner's own copy of it (2026-12-07; the owner, 2026-10-03: "anything
        that uses the daily limit will register"). It waits its turn and keeps to the
        daily cap as a download does: with the cap reached, the job waits for the next
        run, and nothing is fetched."""
        self._runner.wait_for_download_turn()
        self._runner.count_download()
        self.downloaded += 1
        self._runner.downloaded()

    def _sound_bytes(self) -> int:
        """About how big the video's sound will be, from the length the plan recorded."""
        ops = self.payload.get("ops")
        op = ops[0] if isinstance(ops, list) and ops and isinstance(ops[0], dict) else {}
        params = op.get("params") if isinstance(op.get("params"), dict) else {}
        candidate = params.get("candidate") if isinstance(params.get("candidate"), dict) else {}
        length = candidate.get("duration_s")
        return int(length * AUDIO_BYTES_PER_S) if isinstance(length, int | float) else 0


def staging_name(job_id: int) -> str:
    return f"job-{job_id}"


# ---- running the queue -----------------------------------------------------------------


@dataclass
class RunResult:
    """Why `queue run` stopped: `empty`, `paused`, `paused_by_youtube`, `daily_cap`,
    `waiting` (only retries left, not due soon), `held` (only the 256 swap's songs left,
    waiting for its sign-in: 2026-12-07) or `stopped` (Ctrl-C)."""

    stopped: str
    message: str
    resume_at: datetime | None = None
    counts: dict[str, int] = field(default_factory=dict)  # jobs ended this run, by state

    def to_dict(self) -> dict[str, Any]:
        return {
            "stopped": self.stopped,
            "message": self.message,
            "resume_at": _iso(self.resume_at) if self.resume_at else None,
            "jobs": dict(self.counts),
        }


Report = Callable[[str], None]
Ended = Callable[[dict[str, Any], str], None]  # a job and the state it ended in


def run(
    lib: Library,
    *,
    clock: Clock | None = None,
    should_stop: Callable[[], bool] = lambda: False,
    report: Report | None = None,
    kinds: dict[str, Kind] | None = None,
    config: Config | None = None,
    ended: Ended | None = None,
    wake: threading.Event | None = None,
) -> RunResult:
    """Work through the queue until it's empty, paused, or `should_stop()` says so (checked
    between jobs, so the current job always finishes). `ended(job, state)` is told of each
    job as it ends. `wake`, set by whoever gives the queue new work while this runs, stops
    a wait for a retry or for the pause between downloads, and the next job is chosen again
    (2026-12-23: an Edit Details or a Delete waited up to half an hour behind a retry); the
    pause between downloads still holds. Needs the library open for writing."""
    if not lib.writable:
        raise RuntimeError("queue.run needs the library open for writing")
    cfg = config if config is not None else Config.load()
    with open_queue(lib.paths, write=True) as store, tools.keep_awake():
        runner = _Runner(
            lib, store, cfg.throttle(), clock or Clock(), KINDS if kinds is None else kinds, report
        )
        runner.ended = ended or (lambda job, job_state: None)
        runner.wake = wake
        if config is None:
            runner.cap_now = lambda: Config.load().throttle()["daily_cap"]
        runner.requeue_interrupted()
        _clean_old_staging(lib)
        return runner.loop(should_stop)


def _clean_old_staging(lib: Library) -> None:
    """Downloads no rip matched are kept in `_Staging/` for 24 hours (step 09b), then
    cleaned up here. `_Staging/calibration/` is never cleaned."""
    try:
        fileops.clean_staging(lib)
    except (OSError, MusicOrgError) as exc:
        log.warning("Couldn't clean up old files in _Staging: %s", exc)


class _Runner:
    def __init__(
        self,
        lib: Library,
        store: QueueStore,
        throttle: dict[str, int],
        clock: Clock,
        kinds: dict[str, Kind],
        report: Report | None,
    ) -> None:
        self.lib, self.store, self.throttle, self.clock = lib, store, throttle, clock
        self.kinds = kinds
        self.report = report or (lambda message: None)
        self.session_downloads = 0
        self.next_download_at: datetime | None = None
        self.counts: dict[str, int] = {}
        self.should_stop: Callable[[], bool] = lambda: False
        self.ended: Ended = lambda job, job_state: None
        self.wake: threading.Event | None = None  # new work came (`run`)
        self.cap_now: Callable[[], int] | None = None  # the daily limit as it's set now

    # -- the loop --

    def loop(self, should_stop: Callable[[], bool]) -> RunResult:
        self.should_stop = should_stop
        downloads = tuple(name for name, kind in self.kinds.items() if kind.network)
        while True:
            if should_stop():
                return self._result("stopped", "Stopped after the current job, as asked.")
            if self.wake is not None:
                self.wake.clear()  # what's come so far is chosen from now
            now = self.clock.now()
            no_sign_in = SIGN_IN_KINDS if self.store.meta(SIGN_IN_PROBLEM) else ()
            # The owner's pause holds the downloads and nothing else (2026-12-25: with a button for
            # it in the app, an Edit Details or a Delete would have waited for Resume too).
            paused = self.store.meta(PAUSED) == "1"
            held = (*no_sign_in, *downloads) if paused else no_sign_in
            # Why downloads can't go now, if they can't. What can go goes on all the same
            # (2026-12-24: a folder copied in, or lyrics looked up, waited days behind a
            # long list of songs): in a pause, a rest or a hold only the work that asks
            # nothing of anyone (`here`); at the day's limit everything but downloads.
            pause, hold = self.youtube_pause(), self.download_hold()
            stopped: RunResult | None = None
            if pause is not None:
                stopped = self._youtube_result(pause)
            elif hold is not None:
                stopped = self._hold_result(hold)
            full = _no_room(self.lib.root)
            if full is not None:
                needs_room = [k for k in (*downloads, *COPY_KINDS) if k not in held]
                if stopped is None and self.store.count_queued(needs_room):
                    stopped = self._hold_result(self.hold_downloads(full, NO_ROOM_WAIT))
                held = (*held, *COPY_KINDS)
            here = stopped is not None
            # YouTube's pause is no reason for SoundCloud's songs to wait (2026-12-27).
            # Whatever else holds downloads holds them too.
            soundcloud = pause is not None and hold is None and full is None
            job = self._next(now, held, here=here, soundcloud=soundcloud)
            room_in_day: datetime | None = None
            if job is not None and job["kind"] in downloads:
                room_in_day = self._cap_reached()
                if room_in_day is not None:
                    stopped = stopped or self._cap_result(room_in_day)
                    held = (*held, *downloads)
                    job = self._next(now, held, here=here)
            if job is None:
                retry = _parse(self.store.next_retry_at(held, here=here, soundcloud=soundcloud))
                if retry is not None and retry - now > LONGEST_RETRY + CLOCK_SLACK:
                    self._clock_was_ahead(now, retry)
                    continue
                if paused and stopped is None:
                    stopped = self._result(
                        "paused", "Downloads are paused. `musicorg queue resume` starts them again."
                    )
                if stopped is not None:
                    # Sooner than the downloads can go, if something else can by then.
                    times = [stopped.resume_at, retry, room_in_day]
                    # In YouTube's pause, SoundCloud's songs wait only for what else holds them.
                    theirs = pause is not None and not paused and self.store.soundcloud_songs() > 0
                    if theirs:
                        times.append(hold)
                    if full is not None and (theirs or self.store.count_queued(COPY_KINDS)):
                        times.append(now + NO_ROOM_WAIT)
                    return replace(
                        stopped, resume_at=min((t for t in times if t is not None), default=None)
                    )
                if retry is None and no_sign_in and self.store.count_queued(no_sign_in):
                    problem = self.store.meta(SIGN_IN_PROBLEM)
                    return self._result("held", f"The swap is waiting. {problem}")
                if retry is None:
                    return self._result("empty", "The queue is empty.")
                cap = self._cap_reached()
                if cap is not None and retry >= cap:
                    return self._cap_result(cap)  # all that's left waits for room in the day
                if retry - now > RETRY_WAIT_LIMIT:
                    return self._result(
                        "waiting",
                        f"The jobs left are waiting to retry; the next one can go at "
                        f"{_clock(retry)}. Run `musicorg queue run` again then.",
                        resume_at=retry,
                    )
                self.report(f"Waiting until {_clock(retry)} to retry a job.")
                # stopped, paused or woken: the loop says which
                self._sleep_until(retry, longest=RETRY_WAIT_LIMIT)
                continue
            if job["kind"] in downloads and self._until_turn() > 0:
                # In the pause between two downloads, a song is copied in.
                job = self._next(now, held, here=True) or job
            kind = self.kinds.get(job["kind"])
            if kind is None:
                self._end(job, "failed", error=f"No handler for jobs of kind {job['kind']!r}.")
                continue
            if kind.network:
                if not self._wait_for_turn_between_jobs():
                    continue  # stopped, paused or woken while waiting: the loop says which
                if _no_room(self.lib.root) is not None:
                    continue  # it filled up meanwhile: held, by the loop
            try:
                self._run_job(job, kind)
            except _YouTubePause as pause:
                if pause.until <= self.clock.now():  # (a pause set to no hours at all)
                    return self._youtube_result(pause.until)
            except _DownloadHold as hold:
                log.debug("Downloads are held until %s; what else can go goes on", hold.until)
            except _SignInHold as problem:
                # Only the swap waits for the sign-in; the rest of the queue goes on.
                self.store.set_meta(SIGN_IN_PROBLEM, problem.message)
                self.store.set_meta(SWAP_MISSES, None)
                log.warning("The swap is waiting: %s", problem.message)
                self.report(f"The swap is waiting: {problem.message}")

    def _next(
        self, now: datetime, held: Sequence[str], *, here: bool = False, soundcloud: bool = False
    ) -> dict[str, Any] | None:
        last, behind = self._refused_jobs()
        return self.store.next_ready(
            _iso(now), last=last, held=held, here=here, soundcloud=soundcloud, behind=behind
        )

    def _run_job(self, job: dict[str, Any], kind: Kind) -> None:
        now = self.clock.now()
        try:
            batch = fileops.resume_batch(self.lib, job["batch_id"])
        except NotFoundError as exc:
            if job["kind"] == "download":
                # `cancelled` left it out of the app's list, with nothing said (2026-12-24).
                gone = ("The library's journal has no record of this download being asked for, "
                        "so it wasn't started. Try it again.")  # fmt: skip
                self._end(job, "failed", error=gone)
            else:
                self._end(job, "cancelled", error=exc.message)
            return
        except UserError as exc:
            self._end(job, "cancelled", error=exc.message)
            return
        attempts = job["attempts"] + 1
        self.store.update_job(job["id"], _iso(now), state="running", attempts=attempts)
        self.report(f"Job {job['id']} ({job['kind']}): started, attempt {attempts}.")
        ctx = JobContext(self, batch, job)
        soundcloud = _from_soundcloud(job)
        browser = self._sign_in()
        try:
            try:
                with youtube.own_requests(sign_in=browser):
                    outcome = kind.handler(ctx)
            except Exception as exc:
                if not isinstance(exc, OfflineError):
                    _forget_offline(self.lib, job["id"])
                raise
            finally:
                with _progress_lock:
                    _progress.pop(job["id"], None)
        except _DailyCapReached as cap:
            # A download waits with the others (`loop`). Work that only sometimes needs one
            # (lyrics, for a song that has to be listened to) is put back to the hour there's
            # room, and the rest of its kind goes on (2026-12-24: chosen first again, one such
            # song held up the hundreds behind it that needed no download).
            self._requeue(job, attempts=job["attempts"],
                          until=None if kind.network else cap.resume_at)  # fmt: skip
        except OfflineError as exc:
            self._offline(job, attempts, exc)
        except (YouTubeRefusedError, YouTubePausedError) as exc:
            if soundcloud:
                # Nothing was asked: the look-ups are waiting (`youtube.RateLimiter`'s own
                # pause), and all that goes through the gate with them. No refusal of this song.
                again = getattr(exc, "resume_at", None) or self.clock.now() + REFUSED_RETRY
                self._requeue(job, attempts=job["attempts"], error=exc.message, until=again)
                return
            if self._answer_with_sign_in(exc):
                self._requeue(job, attempts=job["attempts"], error=ASKED_AGAIN_SIGNED_IN)
                return
            if _asked_who(exc):
                no_sign_in = getattr(exc, "wants_sign_in", False)
                self._behind_the_others(
                    job, attempts, ASKED_AFTER_THE_OTHERS,
                    ONLY_THIS_ONE_TURNED_AWAY if no_sign_in else ONLY_THIS_ONE_SIGNED_IN,
                )  # fmt: skip
            else:
                self._requeue(job, attempts=job["attempts"], error=exc.message)
            raise self._turned_away(exc) from exc
        except SignInError as exc:
            if job["kind"] not in SIGN_IN_KINDS and browser is not None:
                # It was turned away, which is why it was asked for signed in.
                self._behind_the_others(job, attempts, exc.message, exc.message)
                raise self._turned_away(exc) from exc
            if job["kind"] not in SIGN_IN_KINDS:
                self._retry(job, attempts, exc.message)
                return
            self._requeue(job, attempts=job["attempts"], error=exc.message)
            raise _SignInHold(exc.message) from exc
        except VideoUnavailableError as exc:
            self._network_ok(job)
            self._not_alike(job)
            self._end(job, "needs_review", reason="video_unavailable", error=exc.message)
        except FormatUnavailableError as exc:
            self._network_ok(job)
            if self._missed_256(job, exc.reason):
                self._requeue(job, attempts=job["attempts"], error=exc.message)
                raise _SignInHold(NOT_AT_256) from exc
            if attempts >= FORMAT_TRIES:
                self._end(job, "needs_review", reason=exc.reason, error=exc.message)
            else:
                self._retry(job, attempts, exc.message)
            if exc.reason != "format_256_unavailable":
                # A song not offered at 256 kbps has the swap's own rule (five in a row hold
                # the swap, not every download: 2026-12-23).
                # None of them offered as before: a newer yt-dlp may be what's needed.
                self._failed_alike(job, kind, f"{exc.message} {youtube.MAY_NEED_UPDATING}")
        except DownloadError as exc:
            if exc.network and soundcloud:
                # SoundCloud's refusal says nothing of YouTube, and pauses nothing (rule 8).
                self._retry(job, attempts, exc.message, wait=REFUSED_RETRY)
                self.next_download_at = self.clock.now() + AFTER_REFUSAL
                self._failed_alike(job, kind, exc.message)
            elif exc.network:
                self._refused(job, attempts, exc)
            else:
                self._network_ok(job)
                self._retry(job, attempts, exc.message)
                self._failed_alike(job, kind, exc.message)
        except VideosFolderError as exc:  # (no reason for the songs after it to wait)
            self._retry(job, attempts, exc.message)
        except MusicOrgError as exc:
            self._retry(job, attempts, exc.message)
            self._failed_alike(job, kind, exc.message)
        except KeyboardInterrupt:
            self._requeue(job, attempts=job["attempts"], error="Stopped by Ctrl-C.")
            raise
        except Exception as exc:
            log.exception("Job %s failed unexpectedly", job["id"])
            said = f"Something unexpected went wrong: {exc}"
            self._retry(job, attempts, said)
            self._failed_alike(job, kind, said)
        else:
            if ctx.downloaded:
                self._network_ok(job)
                self._not_alike(job)
            if outcome.state not in ("done", "needs_review"):
                raise ValueError(f"a handler returned {outcome.state!r}")
            if job["kind"] in SIGN_IN_KINDS and ctx.downloaded:
                if outcome.state == "done":
                    self.store.set_meta(SWAP_MISSES, None)  # Premium is there
                elif self._missed_256(job, outcome.reason):
                    self._end(job, outcome.state, reason=outcome.reason, error=outcome.message)
                    raise _SignInHold(NOT_AT_256)
            self._end(job, outcome.state, reason=outcome.reason, error=outcome.message)
            if ctx.refused is None or soundcloud:  # (its picture: nothing YouTube refused)
                return
            if not self._answer_with_sign_in(ctx.refused):
                raise self._turned_away(ctx.refused)

    # -- the owner's sign-in, when the service asks for one (2026-12-26) --

    def _sign_in(self) -> str | None:
        """The browser this job's requests are signed in from, or None: only while the
        service has asked for a sign-in in the last six hours, and the owner has one set
        up. Over, taken away, or dated by a clock that was ahead, it's cleared."""
        until = _parse(self.store.meta(SIGNED_IN_UNTIL))
        if until is None:
            return None
        left, browser = until - self.clock.now(), sign_in_browser()
        if browser is None or not timedelta(0) < left <= SIGNED_IN_FOR + CLOCK_SLACK:
            self.store.set_meta(SIGNED_IN_UNTIL, None)
            return None
        return browser

    def _turned_away(self, exc: YouTubeBlockedError) -> _YouTubePause:
        """The pause YouTube's refusal begins, its reason saying what would help: a sign-in,
        or why the one there couldn't be read (with which it wanted the owner signed in)."""
        said = exc.message
        if isinstance(exc, SignInError):
            self.store.set_meta(SIGNED_IN_UNTIL, None)
            said = f"{youtube.DOWNLOADS_REFUSED} {exc.message}"
        elif getattr(exc, "wants_sign_in", False):
            said = f"{exc.message} {SIGN_IN_WOULD_HELP}"
        elif exc.message == youtube.DOWNLOADS_REFUSED_SIGNED_IN:
            self.store.set_meta(SIGN_IN_GIVEN, sign_in_browser())
        return _YouTubePause(self.refused_by_youtube(said))

    def _answer_with_sign_in(self, exc: YouTubeBlockedError) -> bool:
        """The service asked for a sign-in and the owner has one set up: used from now on,
        and nothing pauses. False when it asked for nothing of the kind, there's none, or
        it was given already (`YouTubeRefusedError.wants_sign_in`)."""
        browser = sign_in_browser() if getattr(exc, "wants_sign_in", False) else None
        if browser is None:
            return False
        until = self.clock.now() + SIGNED_IN_FOR
        self.store.set_meta(SIGNED_IN_UNTIL, _iso(until))
        name = youtube.browser_name(browser)
        log.info("YouTube asked for a sign-in: downloads use %s's until %s", name, _iso(until))
        self.report(f"The service asked for a sign-in: downloads go on with the one from {name}.")
        return True

    def _clock_was_ahead(self, now: datetime, retry: datetime) -> None:
        """Jobs to retry later than any wait the queue gives were dated by a clock that was
        ahead: they're tried now rather than at that date (2026-12-23)."""
        latest = _iso(now + LONGEST_RETRY + CLOCK_SLACK)
        brought = self.store.bring_forward(latest, _iso(now))
        log.warning(
            "%d jobs were to retry at %s, later than any wait: the computer's clock must have "
            "been ahead. They're tried now.", brought, _iso(retry),
        )  # fmt: skip

    def _failed_alike(self, job: dict[str, Any], kind: Kind, error: str) -> None:
        """Note a download that failed in a way of its own, not the network's. The third
        different song in a row to fail the same way holds downloads for an hour
        (2026-12-23): that's the service having changed, or the drive being full, and
        every song after it would fail too. SoundCloud's songs are counted by themselves."""
        if not kind.network:
            return
        who = _job_video_id(job) or f"job:{job['id']}"
        sign = _failure_sign(error, who)
        noted = SOUNDCLOUD_SAME_FAILURES if _from_soundcloud(job) else SAME_FAILURES
        try:
            run = json.loads(self.store.meta(noted) or "{}")
        except ValueError:
            run = {}
        listed = run.get("who") if isinstance(run, dict) and run.get("sign") == sign else []
        alike = [w for w in listed if isinstance(w, str) and w != who] if isinstance(
            listed, list) else []  # fmt: skip
        alike = [*alike, who][-SAME_FAILURES_TO_HOLD:]
        self.store.set_meta(noted, json.dumps({"sign": sign, "who": alike}))
        if len(alike) < SAME_FAILURES_TO_HOLD:
            return
        reason = (
            f"{len(alike)} songs in a row couldn't be downloaded, each the same way, so "
            f"downloads are waiting an hour: the service may have changed. {error.strip()} "
            "Then one song tries again."
        )
        wait, pause = SAME_FAILURE_HOLD, self.youtube_pause()
        if pause is not None:
            # In YouTube's pause only SoundCloud's songs go, and theirs is no reason for
            # YouTube's to wait once it's over (2026-12-27).
            wait = min(wait, pause - self.clock.now())
        raise _DownloadHold(self.hold_downloads(reason, wait))

    def _not_alike(self, job: dict[str, Any]) -> None:
        """A download that went another way: the run of songs failing alike is over. One
        from SoundCloud says nothing of how YouTube's are going."""
        over = [SOUNDCLOUD_SAME_FAILURES] if _from_soundcloud(job) else [
            SOUNDCLOUD_SAME_FAILURES, SAME_FAILURES]  # fmt: skip
        for noted in over:
            if self.store.meta(noted) is not None:
                self.store.set_meta(noted, None)

    def _missed_256(self, job: dict[str, Any], reason: str | None) -> bool:
        """Count a swap's song that wasn't offered at 256 kbps; True when that makes
        `SWAP_MISSES_TO_HOLD` in a row."""
        if job["kind"] not in SIGN_IN_KINDS or reason != "format_256_unavailable":
            return False
        missed = int(self.store.meta(SWAP_MISSES) or 0) + 1
        self.store.set_meta(SWAP_MISSES, str(missed))
        return missed >= SWAP_MISSES_TO_HOLD

    # -- ending jobs --

    def _end(
        self,
        job: dict[str, Any],
        state: str,
        *,
        reason: str | None = None,
        error: str | None = None,
    ) -> None:
        self.store.update_job(
            job["id"], _iso(self.clock.now()), state=state, reason=reason, last_error=error,
            next_attempt_at=None,
        )  # fmt: skip
        _forget_offline(self.lib, job["id"])
        self.counts[state] = self.counts.get(state, 0) + 1
        why = f" ({reason})" if reason else ""
        self.report(f"Job {job['id']} ({job['kind']}): {state.replace('_', ' ')}{why}.")
        self._clean(job)
        self._close_batch_if_finished(job["batch_id"])
        try:
            self.ended(job, state)
        except Exception:
            log.exception("Telling of job %s's end failed", job["id"])

    def _refused(self, job: dict[str, Any], attempts: int, exc: DownloadError) -> None:
        """YouTube wouldn't hand a download over, or the network dropped it (the owner's
        rule, 2026-10-10: the module's notes). This one waits a quarter of an hour, and
        the queue goes on to another in a minute; the second different one in a row
        rests the queue, and the third pauses it."""
        different, again = self._network_failed(job)
        self._retry(job, attempts, exc.message, wait=REFUSED_RETRY)
        self.next_download_at = self.clock.now() + AFTER_REFUSAL
        if again:
            return  # the same one refused once more: its own trouble, counted once
        if different >= NETWORK_FAILURES_TO_PAUSE:
            raise _YouTubePause(
                self.pause_for_youtube(
                    f"{different} different downloads in a row failed on the network."
                )
            ) from exc
        if different == NETWORK_FAILURES_TO_REST:
            raise _YouTubePause(
                self.rest_for_youtube(
                    f"{different} different downloads in a row failed on the network, so "
                    f"downloads are resting for {REST.seconds // 60} minutes."
                )
            ) from exc

    def _offline(self, job: dict[str, Any], attempts: int, exc: OfflineError) -> None:
        """The internet can't be reached (2026-12-23): not the service refusing us, nor the
        job's own trouble. It's tried again in a minute, its attempt not counted, and nothing
        is paused: until then a moment without internet was taken for a refusal, and the
        third such song paused downloads for six hours.

        Unless something has reached the internet since this job first met none (another
        download, a search): then it's the song's own address that can't be reached, and
        the try counts as any failure does, so it ends after five (it was tried every
        minute for ever)."""
        if _reached_since_offline(self.lib, job["id"]):
            self._retry(job, attempts, f"{exc.message} Other requests get through, so it's "
                        "this song's own address that can't be reached.")  # fmt: skip
            return
        now = self.clock.now()
        at = now + OFFLINE_WAIT
        self.store.update_job(
            job["id"], _iso(now), state="queued", attempts=job["attempts"],
            next_attempt_at=_iso(at), last_error=exc.message,
        )  # fmt: skip
        if self.next_download_at is None or self.next_download_at < at:
            self.next_download_at = at
        log.info("Job %s: the internet can't be reached; tried again at %s", job["id"], _clock(at))
        self.report(f"Job {job['id']} ({job['kind']}): {exc.message} Tried again at {_clock(at)}.")
        self._clean(job)

    def _retry(
        self, job: dict[str, Any], attempts: int, error: str, wait: timedelta | None = None
    ) -> None:
        kind = self.kinds.get(job["kind"])
        waited_for = kind is not None and kind.waited_for
        if attempts >= (WAITED_FOR_ATTEMPTS if waited_for else MAX_ATTEMPTS):
            self._end(job, "failed", error=error)
            return
        at = self.clock.now() + (wait or (SOON if waited_for else BACKOFF[attempts - 1]))
        self.store.update_job(
            job["id"], _iso(self.clock.now()), state="queued", next_attempt_at=_iso(at),
            last_error=error,
        )  # fmt: skip
        self.counts["retrying"] = self.counts.get("retrying", 0) + 1
        self.report(f"Job {job['id']} ({job['kind']}): will retry at {_clock(at)}. {error}")
        self._clean(job)

    def _requeue(
        self,
        job: dict[str, Any],
        *,
        attempts: int,
        error: str | None = None,
        until: datetime | None = None,
    ) -> None:
        """Back to the queue, the attempt not counted: it wasn't the job's fault. With
        `until`, not before then."""
        when = {"next_attempt_at": _iso(until)} if until is not None else {}
        self.store.update_job(
            job["id"], _iso(self.clock.now()), state="queued", attempts=attempts,
            last_error=error or job["last_error"], **when,
        )  # fmt: skip
        self._clean(job)

    def _clean(self, job: dict[str, Any]) -> None:
        folder = self.lib.paths.staging / job["batch_id"] / staging_name(job["id"])
        if folder.exists() or folder.is_symlink():
            try:
                fileops.discard_staged(self.lib, folder)
            except (OSError, MusicOrgError) as exc:
                log.warning("Couldn't clear %s: %s", folder, exc)

    def _close_batch_if_finished(self, batch_id: str) -> None:
        if self.store.open_jobs(batch_id) == 0:
            try:
                fileops.close_batch(self.lib, batch_id)
            except NotFoundError:
                pass

    def requeue_interrupted(self) -> int:
        """Jobs a crash left `running` go back to `queued`, their staging discarded. A
        job the engine stopped during as many times as it may be tried ends `failed`, so
        a job that crashes the engine can't block the front of the queue forever (a
        lesson from the Photonizer project's crash-loop guard)."""
        stuck = self.store.jobs(state="running")
        for job in stuck:
            if job["attempts"] >= MAX_ATTEMPTS:
                self._end(
                    job,
                    "failed",
                    error=f"The engine stopped in the middle of this job {job['attempts']} "
                    "times, so it's been set aside. Make a new plan to try it again.",
                )
                log.warning("Job %s was interrupted too often; it's failed", job["id"])
                continue
            self._requeue(job, attempts=job["attempts"])
            log.info("Job %s was interrupted; it's queued again", job["id"])
        if stuck:
            self.report(f"{len(stuck)} interrupted job(s) queued again.")
        return len(stuck)

    # -- the pace and the daily cap --

    def _gap(self) -> float:
        t = self.throttle
        if self.session_downloads < t["quiet_start_downloads"]:
            return self.clock.uniform(t["quiet_start_min_s"], t["quiet_start_max_s"])
        return self.clock.uniform(t["pause_min_s"], t["pause_max_s"])

    def _wait_for_turn_between_jobs(self) -> bool:
        """Wait for the pause between downloads. False if stopped, paused or given new work
        meanwhile (`wake`): then the next job is chosen again, and a download chosen waits
        for the same time as before."""
        wait = self._until_turn()
        if self.next_download_at is None:
            return True
        if wait > 0:
            self.report(f"Waiting {wait:.0f} s before the next download.")
        return self._sleep_until(self.next_download_at, longest=self._longest_pace())

    def _until_turn(self) -> float:
        """How many seconds until the next download may start (0 or less: now)."""
        if self.next_download_at is None:
            # A run that has just started. The pause counts from this computer's last
            # download, whenever that was: closing the app and opening it again isn't a
            # way round the pause. (Three openings in a row fetched three songs in 24
            # seconds on 2026-10-09, the very thing YouTube had been refusing.)
            recent = self._recent_downloads(self.clock.now())
            if not recent:
                return 0.0
            self.next_download_at = recent[-1] + timedelta(seconds=self._gap())
        return (self.next_download_at - self.clock.now()).total_seconds()

    def wait_for_download_turn(self) -> None:
        """Inside a job (a second download in the same job): wait, and check the cap."""
        if self.next_download_at is not None:
            self._sleep_until(self.next_download_at, interruptible=False,
                              longest=self._longest_pace())  # fmt: skip
        cap = self._cap_reached()
        if cap is not None:
            raise _DailyCapReached(cap)

    def count_download(self) -> datetime:
        now = self.clock.now()
        with _COUNTING:
            _count(self.store, self._recent_downloads(now), now)
        self.session_downloads += 1
        return now

    def uncount_download(self, when: datetime) -> None:
        try:
            with _COUNTING:
                _uncount(self.store, self._recent_downloads(self.clock.now()), when)
        except ConfigError as exc:  # it stays counted: one too many, never one too few
            log.warning("A download that never began stays counted: %s", exc.message)
        self.session_downloads -= 1

    def downloaded(self) -> None:
        self.next_download_at = self.clock.now() + timedelta(seconds=self._gap())

    def _recent_downloads(self, now: datetime) -> list[datetime]:
        return recent_downloads(self.store, now)

    def _cap_reached(self) -> datetime | None:
        """When the next download may start, if the rolling 24-hour cap is reached."""
        now = self.clock.now()
        times = self._recent_downloads(now)
        if self.cap_now is not None:
            # Changed in Settings while a run went on: obeyed by it (2026-12-28).
            self.throttle["daily_cap"] = self.cap_now()
        if len(times) < self.throttle["daily_cap"]:
            return None
        return times[len(times) - self.throttle["daily_cap"]] + DAY

    def _sleep_until(
        self, when: datetime, *, interruptible: bool = True, longest: timedelta | None = None
    ) -> bool:
        """Sleep in steps of at most a second. With `interruptible`, returns False as soon
        as Ctrl-C or `queue pause` asks the run to stop, or new work comes (`wake`).

        The time slept is counted as well as the clock looked at, and the wait ends at
        whichever comes first: a clock put back meanwhile doesn't lengthen it (2026-12-23:
        put right three hours while waiting for the next download, it waited three hours).
        `longest` caps it too, for a date that was set before the clock was put back."""
        budget = (when - self.clock.now()).total_seconds()
        if longest is not None:
            budget = min(budget, longest.total_seconds())
        slept = 0.0
        while True:
            left = min((when - self.clock.now()).total_seconds(), budget - slept)
            if left <= 0:
                return True
            woken = self.wake is not None and self.wake.is_set()
            if interruptible and (woken or self.should_stop() or self.store.meta(PAUSED) == "1"):
                return False
            step = min(1.0, left)
            self.clock.sleep(step)
            slept += step

    def _longest_pace(self) -> timedelta:
        """The longest the queue ever waits between two downloads."""
        t = self.throttle
        gap = timedelta(seconds=max(t["pause_max_s"], t["quiet_start_max_s"]))
        return max(gap, AFTER_REFUSAL, OFFLINE_WAIT) + CLOCK_SLACK

    # -- YouTube pauses --

    def youtube_pause(self) -> datetime | None:
        """When the YouTube pause ends, if one is on. One that's over is cleared, and so is
        one longer than any pause, written while the computer's clock was ahead."""
        until = _parse(self.store.meta(YOUTUBE_PAUSED_UNTIL))
        if until is None:
            return None
        now = self.clock.now()
        ahead = _from_a_clock_ahead(until, now, self.throttle["youtube_pause_hours"])
        if now < until and not ahead:
            return until
        # The downloads refused in a row stay counted: after a rest, one more is the
        # third. (A pause emptied the count when it began.)
        self.store.set_meta(YOUTUBE_PAUSED_UNTIL, None)
        self.store.set_meta(YOUTUBE_PAUSE_REASON, None)
        if ahead:
            log.warning("A pause until %s was longer than any pause: the computer's clock "
                        "must have been ahead. It's lifted.", _iso(until))  # fmt: skip
        else:
            log.info("The YouTube pause is over")
        return None

    def download_hold(self) -> datetime | None:
        """When the queue's own hold on downloads ends, if one is on. One that's over is
        cleared, and so is one longer than any hold, written while the clock was ahead.
        The songs that failed alike stay noted: one more after the hour holds them again."""
        until = _parse(self.store.meta(HELD_UNTIL))
        if until is None:
            return None
        now = self.clock.now()
        if now < until <= now + LONGEST_HOLD + CLOCK_SLACK:
            return until
        self.store.set_meta(HELD_UNTIL, None)
        self.store.set_meta(HELD_REASON, None)
        log.info("Downloads are no longer held")
        return None

    def hold_downloads(self, reason: str, wait: timedelta) -> datetime:
        until = self.clock.now() + wait
        self.store.set_meta(HELD_UNTIL, _iso(until))
        self.store.set_meta(HELD_REASON, reason)
        log.warning("Downloads held until %s: %s", _iso(until), reason)
        return until

    def refused_by_youtube(self, reason: str) -> datetime:
        """The pause when YouTube turns this computer away, longer each time in a row. A try
        the owner made in the middle of one (`try_now`) goes back to it, and isn't counted."""
        now, back = self.clock.now(), _parse(self.store.meta(TRIED_IN_PAUSE_UNTIL))
        self.store.set_meta(YOUTUBE_REFUSED_AT, _iso(now))
        self.store.set_meta(TRIED_IN_PAUSE_UNTIL, None)
        if back is not None and timedelta(0) < back - now <= timedelta(
            hours=self.throttle["youtube_pause_hours"]
        ):
            return self.pause_for_youtube(reason, until=back)
        said = self.store.meta(YOUTUBE_REFUSALS) or ""
        before = int(said) if said.isdecimal() else 0
        self.store.set_meta(YOUTUBE_REFUSALS, str(before + 1))
        return self.pause_for_youtube(
            reason, REFUSED_WAITS[before] if before < len(REFUSED_WAITS) else None
        )

    def pause_for_youtube(
        self, reason: str, hours: int | None = None, *, until: datetime | None = None
    ) -> datetime:
        longest = self.throttle["youtube_pause_hours"]
        if until is None:
            until = self.clock.now() + timedelta(
                hours=longest if hours is None else min(hours, longest)
            )
        self.store.set_meta(YOUTUBE_PAUSED_UNTIL, _iso(until))
        self.store.set_meta(YOUTUBE_PAUSE_REASON, reason)
        self.store.set_meta(NETWORK_FAILURES, None)
        log.warning("Queue paused by YouTube until %s: %s", _iso(until), reason)
        return until

    def rest_for_youtube(self, reason: str) -> datetime:
        """The short rest after two different downloads in a row were refused. Which
        two is kept, so one more refused after the rest is the third in a row."""
        until = self.clock.now() + REST
        self.store.set_meta(YOUTUBE_PAUSED_UNTIL, _iso(until))
        self.store.set_meta(YOUTUBE_PAUSE_REASON, reason)
        log.warning("Queue resting until %s: %s", _iso(until), reason)
        return until

    def _network_failures(self) -> dict[str, int | None]:
        """The downloads that have had a network-level failure since the last thing
        that went right: each one's video id, with its job."""
        try:
            failed = json.loads(self.store.meta(NETWORK_FAILURES) or "{}")
        except ValueError:
            return {}
        if isinstance(failed, list):  # the video ids alone, from before 2026-10-10
            return {who: None for who in failed if isinstance(who, str)}
        if not isinstance(failed, dict):  # a bare count, from before that
            return {}
        return {who: job if isinstance(job, int) else None for who, job in failed.items()}

    def _network_failed(self, job: dict[str, Any]) -> tuple[int, bool]:
        """Note a network-level failure. Says how many different downloads have had one
        since the last thing that went right, and whether this one had already: the
        same download failing again (its retry) is counted once."""
        failed = self._network_failures()
        who = _download_row(job)["video_id"] or f"job:{job['id']}"
        again = who in failed
        if not again or failed[who] != job["id"]:
            failed[who] = job["id"]
            self.store.set_meta(NETWORK_FAILURES, json.dumps(failed))
        return len(failed), again

    def _behind_the_others(
        self, job: dict[str, Any], attempts: int, error: str, at_last: str
    ) -> None:
        """A job YouTube turned this computer away at goes back to the queue behind the
        others, its attempt not counted unless another has come since the last time; the
        fifth counted ends it, saying `at_last`."""
        if not self._note_turned_away(job["id"]):
            self._requeue(job, attempts=job["attempts"], error=error)
        elif attempts < MAX_ATTEMPTS:
            self._requeue(job, attempts=attempts, error=error)
        else:
            self._end(job, "failed", error=at_last)

    def _refused_jobs(self) -> tuple[list[int], list[int]]:
        """The jobs behind every other, so what's tried next is a different download: those
        refused in a row, and those YouTube turned this computer away at, until something
        comes. And the jobs behind the others of their sort: those it turned away, once
        something has come. (One turned away again puts them all behind every other again:
        thirty never given would hold up the library's own work by themselves.)"""
        failed = [job for job in self._network_failures().values() if job is not None]
        away = [job for job in self._turned_away_at() if job not in failed]
        if self.store.meta(YOUTUBE_REFUSALS) is not None:  # nothing has come since the last
            return [*away, *failed], []
        return failed, away

    def _turned_away_at(self) -> dict[int, bool]:
        """The jobs YouTube turned this computer away at, the one longest ago first, each
        with whether a download has come since."""
        try:
            noted = json.loads(self.store.meta(TURNED_AWAY) or "{}")
        except ValueError:
            return {}
        if not isinstance(noted, dict):
            return {}
        return {int(job): came is True for job, came in noted.items() if job.isdecimal()}

    def _note_turned_away(self, job_id: int) -> bool:
        """Put this job behind the others. Whether it was turned away before and a download
        has come since: then it's this song that's asked about, not this computer."""
        noted = self._turned_away_at()
        others_came = noted.pop(job_id, False)
        for job in [*noted]:
            row = self.store.job(job)
            if row is None or row["state"] != "queued":
                del noted[job]  # it came, or the owner took it off the list
        self.store.set_meta(TURNED_AWAY, json.dumps({**noted, job_id: False}))
        return others_came

    def _network_ok(self, job: dict[str, Any]) -> None:
        """Something came of asking for this one: the count of YouTube's refusals in a row
        starts again, unless it was SoundCloud that was asked."""
        if not _from_soundcloud(job) and self.store.meta(NETWORK_FAILURES) is not None:
            self.store.set_meta(NETWORK_FAILURES, None)

    def answered(self, job_id: int) -> None:
        """YouTube gave a download, this job's: its next refusal waits an hour again
        (`REFUSED_WAITS`), and for the jobs it turned away, another has come."""
        for noted in (YOUTUBE_REFUSALS, TRIED_IN_PAUSE_UNTIL):
            if self.store.meta(noted) is not None:
                self.store.set_meta(noted, None)
        away = self._turned_away_at()
        if job_id in away or not all(away.values()):
            others = {job: True for job in away if job != job_id}
            self.store.set_meta(TURNED_AWAY, json.dumps(others) if others else None)

    # -- results --

    def _result(self, stopped: str, message: str, resume_at: datetime | None = None) -> RunResult:
        return RunResult(stopped, message, resume_at, dict(self.counts))

    def _youtube_result(self, until: datetime) -> RunResult:
        reason = self.store.meta(YOUTUBE_PAUSE_REASON) or "YouTube asked us to slow down."
        return self._result(
            "paused_by_youtube",
            f"YouTube is slowing us down; resuming at {_clock(until)}. {reason} Nothing is "
            "lost: run `musicorg queue run` again after that.",
            resume_at=until,
        )

    def _hold_result(self, until: datetime) -> RunResult:
        reason = self.store.meta(HELD_REASON) or "Downloads are waiting."
        return self._result(
            "held", f"{reason} Downloads carry on by themselves at {_clock(until)}.",
            resume_at=until,
        )  # fmt: skip

    def _cap_result(self, resume_at: datetime) -> RunResult:
        return self._result(
            "daily_cap",
            f"That's {self.throttle['daily_cap']} downloads in 24 hours, the daily limit. The "
            f"next can start at {_clock(resume_at)}; run `musicorg queue run` again then.",
            resume_at=resume_at,
        )


def _asked_who(exc: YouTubeBlockedError) -> bool:
    """Whether YouTube was asked and wanted to know who we are, a sign-in given or not: some
    songs meet that while others come. (Told to slow down, any song would be.)"""
    if not isinstance(exc, YouTubeRefusedError) or not exc.sent:
        return False
    return exc.wants_sign_in or exc.message == youtube.DOWNLOADS_REFUSED_SIGNED_IN


class _DownloadHold(Exception):
    def __init__(self, until: datetime) -> None:
        super().__init__(until)
        self.until = until


class _YouTubePause(Exception):
    def __init__(self, until: datetime) -> None:
        super().__init__("paused by YouTube")
        self.until = until


class _SignInHold(Exception):
    def __init__(self, message: str) -> None:
        super().__init__(message)
        self.message = message


# The worker and a request from the app can both count a download at the same moment:
# one at a time, so neither's is lost.
_COUNTING = threading.Lock()


def _count(store: QueueStore, recent: list[datetime], now: datetime) -> None:
    """Add one download at `now` to the day's count, here and for the whole computer."""
    _save_times(store, [_iso(t) for t in [*recent, now]])


def _uncount(store: QueueStore, recent: list[datetime], when: datetime) -> None:
    """Take back the download counted at `when`: one that never began."""
    times = [_iso(t) for t in recent]
    if _iso(when) in times:
        times.remove(_iso(when))
        _save_times(store, times)


def _save_times(store: QueueStore, times: list[str]) -> None:
    store.set_meta(DOWNLOADS, json.dumps(times))
    try:  # and for the other libraries on this computer
        save_download_times(times)
    except ConfigError as exc:
        log.warning("%s The daily limit is counted for this library alone.", exc.message)


KEPT_BACK = 5  # what the app does by itself leaves one download in this many


def spend_download(
    paths: LibraryPaths,
    what: str,
    *,
    by_itself: bool = False,
    now: datetime | None = None,
    config: Config | None = None,
) -> None:
    """Count one download against the daily limit for something that isn't a queued
    download but takes as much from YouTube as one: Karaoke fetching a video's whole
    sound (owner, 2026-10-03: "anything that uses the daily limit will register"). With
    the limit reached, nothing is counted and it's a DailyLimitError saying when there's
    room again: the caller doesn't fetch. `what` names the thing in that message.

    `by_itself` is for what the app does with no click (lyrics timing themselves,
    2026-12-21): it stops with a fifth of the day's limit left (`KEPT_BACK`), so it never
    takes the last of them from a song the owner wants to download."""
    now = now or datetime.now(UTC)
    whole = (config if config is not None else Config.load()).throttle()["daily_cap"]
    cap = max(1, whole - whole // KEPT_BACK) if by_itself and whole > 0 else whole
    with _COUNTING, open_queue(paths, write=True) as store:
        recent = recent_downloads(store, now)
        if cap > 0 and len(recent) >= cap:
            resume_at = recent[len(recent) - cap] + DAY
            raise DailyLimitError(
                f"Today's download limit is used up ({cap} in 24 hours), and {what} counts "
                f"as one. There's room again at {_clock(resume_at)}.",
                resume_at,
            )
        _count(store, recent, now)


def recent_downloads(
    store: QueueStore, now: datetime, *, only_shown: bool = False
) -> list[datetime]:
    """Download times in the 24 hours before `now`, oldest first: this library's, and
    every other library's on this computer (another profile's). YouTube counts the
    computer, so the daily limit is one count however many people share it.

    ConfigError when the computer's list is there and can't be read (2026-12-25: it counted
    as none, and the next download was written over it): nothing is downloaded on a count
    that isn't known. `only_shown`: then it's this library's own."""
    try:
        raw = json.loads(store.meta(DOWNLOADS) or "[]")
    except ValueError:
        raw = []

    def times(values: Any) -> Counter[datetime]:
        listed = values if isinstance(values, list) else []
        found = (_parse(v) for v in listed if isinstance(v, str))
        return Counter(t for t in found if t is not None)

    # A download is in this library's list and in the computer's: counted once. Two that
    # started at the very same moment are two. One dated ahead of the clock was counted by
    # a clock that was wrong: it isn't counted, or it would hold the limit until that date.
    try:
        everyones = load_download_times()
    except ConfigError:
        if not only_shown:
            raise
        everyones = []
    merged = times(raw) | times(everyones)
    return sorted(t for t in merged.elements() if -CLOCK_SLACK <= now - t < DAY)


# ---- status, pause, resume (no lock) ---------------------------------------------------


def status(
    paths: LibraryPaths, *, now: datetime | None = None, config: Config | None = None
) -> dict[str, Any]:
    """The queue's state and counts (ENGINE_API.md → `queue.status`). Needs no lock."""
    now = now or datetime.now(UTC)
    throttle = (config if config is not None else Config.load()).throttle()
    cap = throttle["daily_cap"]
    with open_queue(paths, write=False) as store:
        counts = store.counts()
        paused = store.meta(PAUSED) == "1"
        sign_in = store.meta(SIGN_IN_PROBLEM) if store.count_queued(SIGN_IN_KINDS) else None
        until = _parse(store.meta(YOUTUBE_PAUSED_UNTIL))
        reason = store.meta(YOUTUBE_PAUSE_REASON)
        # (The songs asked for only: they go before the library's own work, the 256 swap's.)
        waiting = store.count_queued(("download",))
        first_try = _parse(store.first_try_at("download"))
        held_until = _parse(store.meta(HELD_UNTIL))
        held_reason = store.meta(HELD_REASON)
        soundcloud_songs = store.soundcloud_songs() if until is not None else 0
        recent = recent_downloads(store, now, only_shown=True)
    daily = len(recent)
    # At the daily limit the next download waits for the oldest of them to be a day old.
    daily_resume = recent[daily - cap] + DAY if cap > 0 and daily >= cap else None
    youtube_paused = (
        until is not None and now < until
        and not _from_a_clock_ahead(until, now, throttle["youtube_pause_hours"])
    )  # fmt: skip
    own_hold = held_until is not None and now < held_until <= now + LONGEST_HOLD + CLOCK_SLACK
    held = own_hold and not youtube_paused
    if paused:  # first (2026-12-25): with it on, nothing carries on by itself after the others
        state, youtube_paused, held = "paused", False, False
    elif youtube_paused:
        state = "paused_by_youtube"
    elif held:
        state = "held"
        reason, until = held_reason, held_until
    elif counts.get("running"):
        state = "running"
    else:
        state = "idle"
    result: dict[str, Any] = {
        "state": state,
        "reason": reason if youtube_paused or held else ("paused by you" if paused else None),
        "resume_at": _iso(until) if (youtube_paused or held) and until else None,
        # Why the 256 swap's songs are waiting, while there are some (2026-12-07).
        "sign_in_problem": sign_in,
        "sign_in_note": _sign_in_note(reason or "") if youtube_paused else None,
        # In YouTube's pause: songs from SoundCloud are on their way, and it doesn't hold them
        # (2026-12-27). Not while something else does.
        "soundcloud_goes_on": (
            youtube_paused and soundcloud_songs > 0 and not own_hold and daily_resume is None
            and _no_room(paths.root) is None
        ),
    }  # fmt: skip
    for name in JOB_STATES:
        result[name] = counts.get(name, 0)
    result.update(daily_count=daily, daily_cap=cap)
    result["daily_resume_at"] = _iso(daily_resume) if daily_resume else None
    # About how long what's waiting takes (2026-12-26), while nothing holds it up.
    going = state in ("running", "idle") and waiting > 0 and cap > 0
    start = max(now, first_try) if first_try else now  # each may be waiting for its next try
    result["time_left_s"] = _time_left(waiting, recent, throttle, now, start) if going else None
    return result


def goes_on_after_a_wait(paths: LibraryPaths) -> bool:
    """Whether anything queued goes on by itself when the service's rest, or the wait for a
    retry, is over: what the computer is kept awake for meanwhile (2026-12-26). Not in the
    owner's pause, not for the swap's songs while they wait for its sign-in, and not in a hold
    of the queue's own (no room on the drive, songs failing the same way): those follow one
    another until something changes, and the computer would never have slept again."""
    found = status(paths)
    if found["state"] in ("paused", "held"):
        return False
    waiting = int(found["queued"])
    if found["sign_in_problem"] and waiting:
        with open_queue(paths, write=False) as store:
            waiting -= store.count_queued(SIGN_IN_KINDS)
    return waiting > 0


def pause(paths: LibraryPaths) -> dict[str, Any]:
    """Pause the downloads after the one under way, until `resume`; what else is queued goes
    on (2026-12-25: until then everything waited). Needs no lock."""
    with open_queue(paths, write=True) as store:
        store.set_meta(PAUSED, "1")
    return status(paths)


def resume(paths: LibraryPaths) -> dict[str, Any]:
    """Lift the owner's pause, and the swap's wait for the Premium sign-in (which is
    tried again). A pause by YouTube stays until it ends by itself."""
    with open_queue(paths, write=True) as store:
        store.set_meta(PAUSED, None)
        store.set_meta(SIGN_IN_PROBLEM, None)
        store.set_meta(SWAP_MISSES, None)
        store.set_meta(HELD_UNTIL, None)  # the queue's own hold: the owner's word to try
        store.set_meta(HELD_REASON, None)
    return status(paths)


def try_now(paths: LibraryPaths, *, now: datetime | None = None) -> bool:
    """The owner's Try Now, in a pause that's on because YouTube wants to know who's asking
    (`sign_in_note`; 2026-12-26: a try made eleven minutes into one had brought three songs).
    The next download is asked for: if it comes the rest follow, and if it's turned away the
    pause is on again until the same time as before, so a try costs nothing. One in ten
    minutes, and none sooner after a refusal: it's a click, not a loop. False when no such
    pause is on. Needs no lock; the caller starts the queue."""
    now = now or datetime.now(UTC)
    with open_queue(paths, write=True) as store:
        until = _parse(store.meta(YOUTUBE_PAUSED_UNTIL))
        why = store.meta(YOUTUBE_PAUSE_REASON) or ""
        if until is None or until <= now or _sign_in_note(why) is None:
            return False
        last = _parse(store.meta(YOUTUBE_REFUSED_AT))
        if last is not None and timedelta(0) <= now - last < BETWEEN_TRIES:
            left = math.ceil((BETWEEN_TRIES - (now - last)).total_seconds() / 60)
            raise UserError(
                "YouTube turned this Mac away less than ten minutes ago, and asking again so "
                f"soon is no use. Try again in {left} minute{'s' if left > 1 else ''}."
            )
        store.set_meta(TRIED_IN_PAUSE_UNTIL, _iso(until))
        store.set_meta(YOUTUBE_PAUSED_UNTIL, None)
        store.set_meta(YOUTUBE_PAUSE_REASON, None)
    log.info("The YouTube pause until %s is tried by the owner", _iso(until))
    return True


def _time_left(
    waiting: int, recent: list[datetime], throttle: dict[str, int], now: datetime, start: datetime
) -> int:
    """About how many seconds until the last of the `waiting` downloads is here, the first
    asked for at `start`, at the pace and the day's limit set: each a pause after the one
    before (the slower one for the first few, as a session begins with it), and none while
    the 24 hours before it have the limit in them.
    To the minute, or from an hour and a half to the half hour: so it's the same each time
    it's asked, and the app draws nothing again for it."""
    t, at, times = throttle, start, deque(recent)
    cap, quiet = t["daily_cap"], t["quiet_start_downloads"]
    each = WORK_S_PER_DOWNLOAD + (t["pause_min_s"] + t["pause_max_s"]) / 2
    slower = WORK_S_PER_DOWNLOAD + (t["quiet_start_min_s"] + t["quiet_start_max_s"]) / 2
    for n in range(min(waiting, MOST_RECKONED)):
        at += timedelta(seconds=slower if n < quiet else each)
        while times and at - times[0] >= DAY:
            times.popleft()
        if len(times) >= cap > 0:
            at = max(at, times[len(times) - cap] + DAY)
        times.append(at)
    left = (at - now).total_seconds()
    step = 60 if left < 90 * 60 else 30 * 60
    return round(left / step) * step


def lift_sign_in_hold(paths: LibraryPaths) -> bool:
    """The Premium sign-in checked out again: the swap's songs may go on. Whether any are
    waiting, for the caller to start the queue."""
    with open_queue(paths, write=True) as store:
        store.set_meta(SIGN_IN_PROBLEM, None)
        store.set_meta(SWAP_MISSES, None)
        return store.count_queued(SIGN_IN_KINDS) > 0


def sign_in_browser() -> str | None:
    """The browser the owner's YouTube sign-in is read from, if one is set up (Settings →
    Downloads) and its last check could use it. A settings file that can't be read is no
    sign-in, and is said elsewhere."""
    try:
        found = youtube_sign_in()
    except (ConfigError, OSError) as exc:
        log.warning("Couldn't see whether a YouTube sign-in is set up: %s", exc)
        return None
    if found is None or found.get("works") is False:
        return None
    browser = str(found["browser"])
    return browser if browser in youtube.PREMIUM_BROWSERS else None


def _sign_in_note(reason: str) -> str | None:
    """What there is to do about a pause that's on because YouTube wants to know who's asking
    (2026-12-26), or None for any other. One from before that has no such words of its own."""
    if reason.startswith(youtube.DOWNLOADS_REFUSED_SIGNED_IN):
        return SIGN_IN_WASNT_ENOUGH
    if not reason.startswith(youtube.DOWNLOADS_REFUSED):
        return None
    said = reason[len(youtube.DOWNLOADS_REFUSED) :].strip() or SIGN_IN_WOULD_HELP
    if said == SIGN_IN_WOULD_HELP and _sign_in_failed():
        return SIGN_IN_NEEDS_CHECKING
    return said


def _sign_in_failed() -> bool:
    """Whether there's a sign-in set up that its last check couldn't use."""
    try:
        return (youtube_sign_in() or {}).get("works") is False
    except (ConfigError, OSError):
        return False


def answer_with_sign_in(paths: LibraryPaths, browser: str) -> bool:
    """The owner's sign-in in `browser` was just checked, and YouTube answered it: a pause
    that's on because it wanted one is over, and the downloads go on signed in. So is one
    that came with another browser's given. Whether one was on, for the caller to start the
    queue."""
    ends = (youtube.DOWNLOADS_REFUSED,)
    with open_queue(paths, write=True) as store:
        if store.meta(SIGN_IN_GIVEN) != browser:
            ends += (youtube.DOWNLOADS_REFUSED_SIGNED_IN,)
        reason = store.meta(YOUTUBE_PAUSE_REASON) or ""
        if store.meta(YOUTUBE_PAUSED_UNTIL) is None or not reason.startswith(ends):
            return False
        store.set_meta(YOUTUBE_PAUSED_UNTIL, None)
        store.set_meta(YOUTUBE_PAUSE_REASON, None)
        store.set_meta(YOUTUBE_REFUSALS, None)
        store.set_meta(TRIED_IN_PAUSE_UNTIL, None)
        store.set_meta(TURNED_AWAY, None)  # each has its own place again: this is what it wanted
        store.set_meta(SIGNED_IN_UNTIL, _iso(datetime.now(UTC) + SIGNED_IN_FOR))
    log.info("The YouTube pause is over: the sign-in it asked for was checked")
    return True


def add_jobs(lib: Library, jobs: list[dict[str, Any]]) -> list[int]:
    """Queue jobs (step 09b's `apply`): dicts with batch_id, plan_id, kind, item_id and
    payload. Needs the library open for writing."""
    if not lib.writable:
        raise RuntimeError("adding jobs needs the library open for writing")
    for job in jobs:
        if job["kind"] not in fileops.BATCH_KINDS:
            raise ValueError(f"unknown job kind {job['kind']!r}")
    with open_queue(lib.paths, write=True) as store:
        return store.add_jobs(jobs, _iso(datetime.now(UTC)))


# ---- the owner's own downloads, for the app's Downloads page (v0.2) ---------------------

UNFINISHED = ("queued", "running", "failed", "needs_review")
ON_ITS_WAY = ("queued", "running")
TRIED_AGAIN = ("failed", "needs_review")  # the ones `retry_downloads` takes


def downloads(paths: LibraryPaths) -> list[dict[str, Any]]:
    """The downloads the owner asked for (plan kind `download`) that haven't arrived:
    waiting, downloading, or ended without the song. Newest first. Needs no lock."""
    with open_queue(paths, write=False) as store:
        jobs = store.jobs(kind="download", states=UNFINISHED)
    return [_download_row(job) for job in reversed(jobs)]


def downloads_since(paths: LibraryPaths, seen: str | None) -> dict[str, Any]:
    """`downloads`, for the app to ask for every second or so: with `mark`, a word for the list
    as it is, and given that word back (`seen`) while nothing on the list has changed, only
    how far the one under way has got. (2026-12-26: a thousand songs take days, and all of
    their 390 kB went to the app every second of them.) Needs no lock."""

    def mark_of(rows: list[tuple[int, str, Any, Any]]) -> str:
        said = json.dumps([str(paths.root), rows]).encode()
        return hashlib.blake2b(said, digest_size=12).hexdigest()

    with open_queue(paths, write=False) as store:
        standing = store.standing("download", UNFINISHED)
        if seen is not None and mark_of(standing) == seen:
            under_way = [{"job_id": job_id, "progress": progress_of(job_id)}
                         for job_id, state, _, _ in standing if state == "running"]  # fmt: skip
            return {"downloads": None, "mark": seen, "under_way": under_way}
        jobs = store.jobs(kind="download", states=UNFINISHED)
    # The mark is of the rows given, not of the look before them: a job could change between.
    given = [(job["id"], job["state"], job["reason"], job["last_error"]) for job in jobs]
    return {"downloads": [_download_row(job) for job in reversed(jobs)], "mark": mark_of(given),
            "under_way": []}  # fmt: skip


def _download_row(job: dict[str, Any]) -> dict[str, Any]:
    ops = job["payload"].get("ops") if isinstance(job.get("payload"), dict) else None
    op = ops[0] if isinstance(ops, list) and ops and isinstance(ops[0], dict) else {}
    params = op.get("params") if isinstance(op.get("params"), dict) else {}
    candidate = params.get("candidate") if isinstance(params.get("candidate"), dict) else {}
    kept = op.get("action") == "keep_video"  # into Downloads, not the library
    video = kept or op.get("action") == "download_video"
    return {
        "job_id": job["id"],
        "batch_id": job["batch_id"],
        "state": job["state"],
        "reason": job["reason"],
        "message": job["last_error"],
        "video_id": params.get("video_id"),
        "title": candidate.get("title"),
        "artists": [a for a in candidate.get("artists") or [] if isinstance(a, str)],
        "video": video,
        "kept": kept,
        "height": params.get("height") if video else None,
        "fps": params.get("fps") if video else None,
        "thumbnail": candidate.get("thumbnail"),
        "progress": progress_of(job["id"]) if job["state"] == "running" else None,
    }


COPY_PROBLEMS = 200  # how many of the songs that couldn't be copied in are named


def copied(paths: LibraryPaths, batch_id: str | None = None) -> dict[str, Any]:
    """How a folder of songs being copied in stands (`queue.copied`, 2026-12-24: nothing
    ever said how it ended, and twelve of three hundred could fail without a word): how
    many are in, how many are still to come and what holds them, and those that couldn't
    be, each with why. The newest such batch, or `batch_id`. Needs no lock."""
    with open_queue(paths, write=False) as store:
        if batch_id is None:
            batch_id, _ = store.tally("adopt")
        if batch_id is None:
            return {"batch_id": None, "copied": 0, "waiting": 0, "held": None, "failed": 0,
                    "problems": [], "item_id": None}  # fmt: skip
        done, waiting = store.copies(batch_id)
        ended = store.jobs(batch_id=batch_id, states=TRIED_AGAIN)
        held = _no_room(paths.root) if waiting else None
        first = store.first_waiting(batch_id) if waiting else None
    if first is not None and held is None:
        held = first["last_error"]  # why it's to be tried again, if it has been tried
    some = first or (ended[0] if ended else None)
    return {
        "batch_id": batch_id, "copied": done, "waiting": waiting, "held": held,
        "failed": len(ended), "item_id": some["item_id"] if some else None,
        "problems": [{"job_id": job["id"], "name": _file_name(job), "message": job["last_error"]}
                     for job in ended[:COPY_PROBLEMS]],
    }  # fmt: skip


def _file_name(job: dict[str, Any]) -> str:
    """The name of the file a job copies in."""
    ops = job["payload"].get("ops") if isinstance(job.get("payload"), dict) else None
    op = ops[0] if isinstance(ops, list) and ops and isinstance(ops[0], dict) else {}
    params = op.get("params") if isinstance(op.get("params"), dict) else {}
    return Path(str(params.get("rip") or "")).name


def dismiss_download(lib: Library, job_id: int) -> None:
    """Take one of the owner's downloads off the list: one still waiting is cancelled
    before it starts, one that ended without the song is just no longer shown. One
    that's downloading right now can't be stopped. Needs the library's lock."""
    if not lib.writable:
        raise RuntimeError("dismissing a download needs the library open for writing")
    with open_queue(lib.paths, write=True) as store:
        job = store.job(job_id)
        if job is None or job["kind"] != "download" or job["state"] not in UNFINISHED:
            raise NotFoundError("That download isn't on the list any more.")
        if not store.cancel_job(
            job_id, _iso(datetime.now(UTC)), states=("queued", "failed", "needs_review")
        ):
            raise UserError("That one is downloading right now, so it can't be removed.")
        finished = store.open_jobs(job["batch_id"]) == 0
    if finished:
        try:
            fileops.close_batch(lib, job["batch_id"])
        except NotFoundError:
            pass


def _asked_for(job: dict[str, Any]) -> tuple[str, str] | None:
    """What a download job is to fetch: how (a song, a saved video) and which."""
    ops = job["payload"].get("ops") if isinstance(job.get("payload"), dict) else None
    op = ops[0] if isinstance(ops, list) and ops and isinstance(ops[0], dict) else {}
    params = op.get("params") if isinstance(op.get("params"), dict) else {}
    action, video_id = op.get("action"), params.get("video_id")
    return (action, video_id) if isinstance(action, str) and isinstance(video_id, str) else None


def ended_before(lib: Library, new: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """The downloads that had ended without the songs these jobs, just queued, are for."""
    wanted = {_asked_for(job) for job in new} - {None}
    batches = {job["batch_id"] for job in new}
    with open_queue(lib.paths, write=False) as store:
        old = store.jobs(kind="download", states=TRIED_AGAIN)
    return [job for job in old if job["batch_id"] not in batches and _asked_for(job) in wanted]


def let_go(lib: Library, old: list[dict[str, Any]]) -> int:
    """Take these ended downloads off the list, as Try Again does (2026-12-28: a song asked
    for again from an imported playlist was listed twice, the one that failed for good).
    Needs the library's lock. How many."""
    now = _iso(datetime.now(UTC))
    with open_queue(lib.paths, write=True) as store:
        gone = [job for job in old if store.cancel_job(job["id"], now, states=TRIED_AGAIN)]
        ended = [bid for bid in dict.fromkeys(j["batch_id"] for j in gone)
                 if store.open_jobs(bid) == 0]  # fmt: skip
    for batch_id in ended:
        try:
            fileops.close_batch(lib, batch_id)
        except NotFoundError:
            pass
    return len(gone)


def retry_downloads(lib: Library, *, job_id: int | None = None) -> list[int]:
    """Try the owner's downloads again (2026-12-23, the audit): one that ended without the
    song (`job_id`), or else every one of them, `failed` or `needs_review` (until 2026-12-28
    only `failed`, and the app's Try All Again left the rest). Each is a new job made from the
    old one's own operation, so it keeps the playlist it was for and the names it was found
    by (the app's Try Again asked for the video id alone, and a song from an import joined
    no playlist). They go in one new batch; the old rows are cancelled, as `dismiss_download`
    leaves them. Needs the library's lock. The new jobs' ids."""
    if not lib.writable:
        raise RuntimeError("trying downloads again needs the library open for writing")
    with open_queue(lib.paths, write=False) as store:
        if job_id is None:
            old = store.jobs(kind="download", states=TRIED_AGAIN)
        else:
            job = store.job(job_id)
            if job is None or job["kind"] != "download" or job["state"] not in TRIED_AGAIN:
                raise NotFoundError("That download isn't on the list any more.")
            old = [job]
    if not old:
        return []
    b = fileops.open_batch(lib, "download")
    now = _iso(datetime.now(UTC))
    with open_queue(lib.paths, write=True) as store:
        # The new ones first: stopped between, both are listed, and nothing is lost.
        new = store.add_jobs(
            [{"batch_id": b.batch_id, "plan_id": job["plan_id"], "kind": "download",
              "item_id": job["item_id"], "payload": job["payload"]} for job in old],
            now,
        )  # fmt: skip
        for job in old:
            store.cancel_job(job["id"], now, states=TRIED_AGAIN)
        ended = [bid for bid in dict.fromkeys(j["batch_id"] for j in old)
                 if store.open_jobs(bid) == 0]  # fmt: skip
    for batch_id in ended:
        try:
            fileops.close_batch(lib, batch_id)
        except NotFoundError:
            pass
    log.info("Trying %d downloads again, in batch %s", len(new), b.batch_id)
    return new


def dismiss_waiting(lib: Library) -> int:
    """Cancel every one of the owner's downloads that's still waiting its turn (the
    app's Cancel Waiting, after hundreds were asked for at once). The one downloading
    right now carries on, and ones that ended without the song stay on the list. Needs
    the library's lock. Returns how many were cancelled."""
    if not lib.writable:
        raise RuntimeError("dismissing downloads needs the library open for writing")
    now = _iso(datetime.now(UTC))
    cancelled = 0
    with open_queue(lib.paths, write=True) as store:
        batches: dict[str, None] = {}  # in the order met
        for job in store.jobs(kind="download", state="queued"):
            if store.cancel_job(job["id"], now, states=("queued",)):  # not started meanwhile
                cancelled += 1
                batches[job["batch_id"]] = None
        finished = [batch_id for batch_id in batches if store.open_jobs(batch_id) == 0]
    for batch_id in finished:
        try:
            fileops.close_batch(lib, batch_id)
        except NotFoundError:
            pass
    return cancelled


def undone_swaps(store: QueueStore) -> list[str]:
    """The batches of the 256 swaps that were undone, the last one last."""
    return [one for one in (store.meta(SWAP_UNDONE) or "").split(",") if one]


def note_swap_undone(store: QueueStore, batch_id: str) -> None:
    """Every one is kept, not only the last (2026-12-29): a swap that was stopped and started
    again is two, and only the second could be undone."""
    before = [one for one in undone_swaps(store) if one != batch_id]
    store.set_meta(SWAP_UNDONE, ",".join([*before[-99:], batch_id]))


def stop_swap(lib: Library) -> int:
    """The newest 256 swap goes no further (Settings' Stop, 2026-12-28: it said the swap could be
    undone, and there was no way to stop one that takes days): the songs it hasn't come to are left
    as they are, and the one being swapped now is finished. Needs the library's lock. Returns how
    many were left."""
    if not lib.writable:
        raise RuntimeError("stopping the swap needs the library open for writing")
    with open_queue(lib.paths, write=True) as store:
        batch_id, _ = store.tally("swap")
        if batch_id is None:
            return 0
        left = store.cancel_queued(batch_id, _iso(datetime.now(UTC)), kind="swap")
        over = store.open_jobs(batch_id) == 0
    if over:
        try:
            fileops.close_batch(lib, batch_id)
        except NotFoundError:
            pass
    log.info("The swap %s was stopped: %d songs left as they are", batch_id, left)
    return left


class BatchJobs:
    """The queue's side of `fileops.undo`: cancel a batch's queued jobs, and count its
    running ones. Used while holding the library's lock."""

    def __init__(self, lib: Library) -> None:
        self.lib = lib

    def cancel_queued(self, batch_id: str) -> int:
        with open_queue(self.lib.paths, write=True) as store:
            return store.cancel_queued(batch_id, _iso(datetime.now(UTC)))

    def running(self, batch_id: str) -> int:
        with open_queue(self.lib.paths, write=False) as store:
            return sum(1 for _ in store.jobs(state="running", batch_id=batch_id))


def requeue_interrupted(lib: Library) -> int:
    """Put jobs a crash left `running` back in the queue (holding the lock, with no queue
    running in this process)."""
    with open_queue(lib.paths, write=True) as store:
        runner = _Runner(lib, store, Config.load().throttle(), Clock(), KINDS, None)
        return runner.requeue_interrupted()


@contextmanager
def graceful_ctrl_c() -> Iterator[Callable[[], bool]]:
    """The first Ctrl-C asks `queue run` to stop after the current job; a second one
    stops at once (the job is queued again next time). Yields `should_stop`."""
    asked = threading.Event()
    if threading.current_thread() is not threading.main_thread():
        yield asked.is_set
        return

    def handler(signum: int, frame: Any) -> None:
        if asked.is_set():
            raise KeyboardInterrupt
        asked.set()
        log.warning("Ctrl-C: stopping after the current job (press it again to stop now)")

    previous = signal.signal(signal.SIGINT, handler)
    try:
        yield asked.is_set
    finally:
        signal.signal(signal.SIGINT, previous)


# ---- times -----------------------------------------------------------------------------


def _iso(when: datetime) -> str:
    return when.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


def room_to_copy(root: Path) -> int | None:
    """How many bytes of songs can be copied into the library before the queue holds them
    for want of room (`_no_room`). None if the drive can't say."""
    free = _free_bytes(root)
    return None if free is None else max(0, free - ROOM_TO_DOWNLOAD)


def _no_room(root: Path) -> str | None:
    """Words for a drive with too little room to download or copy into, else None."""
    free = _free_bytes(root)
    if free is None or free >= ROOM_TO_DOWNLOAD:
        return None  # can't tell: a download that can't be written says so itself
    return (
        f"The drive that holds the library is full: {free / 1000**3:.1f} GB free, and "
        "downloads and songs copied in need at least 1 GB. They carry on by themselves once "
        "there's room."
    )


def no_room_for_videos(folder: Path) -> str | None:
    """Words for a videos folder that can't be written just now, on a disk that isn't connected
    or one that's full, else None. Asked before a video is fetched (2026-12-29: each was fetched
    whole five times over, and counted towards the day's limit each time)."""
    if on_disk_away(folder):
        return (
            "The disk your videos folder is on isn't connected. Connect it, or choose another "
            "folder in Settings → Plugins → Downloads, then try again."
        )
    if is_read_only(folder):
        return READ_ONLY
    there = next((one for one in (folder, *folder.parents) if one.is_dir()), folder)
    free = _free_bytes(there)
    if free is None or free >= ROOM_TO_DOWNLOAD:
        return None
    return (
        f"The drive that holds your videos folder is full: {free / 1000**3:.1f} GB free, and a "
        "video needs at least 1 GB."
    )


def _free_bytes(root: Path) -> int | None:
    try:
        return shutil.disk_usage(root).free
    except OSError as exc:
        log.debug("Couldn't see how much room there is at %s: %s", root, exc)
        return None


# What the limiter had reached when each job first met no internet, while the engine runs
# (the limiter's own life): {(library, job id): (the limiter's id, its `reached`)}.
_OFFLINE_FIRST: dict[tuple[str, int], tuple[int, int]] = {}
_OFFLINE_LOCK = threading.Lock()


def _reached_since_offline(lib: Library, job_id: int) -> bool:
    """Whether a request has got through since this job first met no internet (2026-12-23):
    then a song still meeting none can't reach its own address, and its tries count."""
    limiter = youtube.limiter()
    key = (str(lib.root), job_id)
    with _OFFLINE_LOCK:
        seen = _OFFLINE_FIRST.get(key)
        if seen is None or seen[0] != id(limiter):
            _OFFLINE_FIRST[key] = (id(limiter), limiter.reached)
            return False
        return limiter.reached > seen[1]


def _forget_offline(lib: Library, job_id: int) -> None:
    """The job met something else since, or ended: the next time it meets no internet is a
    first time again (2026-12-24: once remembered for good, every later cut of the internet
    counted as the song's own trouble, and five ended it)."""
    with _OFFLINE_LOCK:
        _OFFLINE_FIRST.pop((str(lib.root), job_id), None)


def _job_video_id(job: dict[str, Any]) -> str | None:
    """The song a job downloads: a download's (its operation's), or a payload's own."""
    payload = job.get("payload")
    ops = payload.get("ops") if isinstance(payload, dict) else None
    op = ops[0] if isinstance(ops, list) and ops and isinstance(ops[0], dict) else {}
    params = op.get("params") if isinstance(op.get("params"), dict) else {}
    candidate = params.get("candidate") if isinstance(params.get("candidate"), dict) else {}
    found = params.get("video_id") or candidate.get("video_id")
    if not found and isinstance(payload, dict):
        found = payload.get("video_id")
    return found if isinstance(found, str) and found else None


def _from_soundcloud(job: dict[str, Any]) -> bool:
    """Whether the song this job downloads is SoundCloud's, so YouTube isn't asked for it."""
    return youtube.is_soundcloud(_job_video_id(job))


def _failure_sign(error: str, who: str) -> str:
    """What two songs' failures have in common: the words without the song's own id, so
    "ERROR: [youtube] <id>: Requested format is not available" is the same for each."""
    words = error.replace(who, " ")
    if who.startswith("sc:"):
        words = words.replace(who[3:], " ")
    return " ".join(words.lower().split())[:300]


def _from_a_clock_ahead(until: datetime, now: datetime, pause_hours: int) -> bool:
    """A pause ending later than any pause could: written while the clock was ahead."""
    return until - now > max(REST, timedelta(hours=pause_hours)) + CLOCK_SLACK


def _parse(text: str | None) -> datetime | None:
    if not text:
        return None
    try:
        when = datetime.fromisoformat(text.replace("Z", "+00:00"))
    except ValueError:
        return None
    return when if when.tzinfo else when.replace(tzinfo=UTC)


def _clock(when: datetime) -> str:
    local = when.astimezone()
    today = datetime.now(UTC).astimezone().date()
    time_text = local.strftime("%I:%M%p").lstrip("0").lower()
    return time_text if local.date() == today else f"{time_text} on {local:%a %d %b}"
