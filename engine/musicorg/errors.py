"""Exception types.

Every message is plain English and can be shown to the user as it is. Each type carries
the CLI exit code from docs/ENGINE_API.md.
"""

from __future__ import annotations

from datetime import datetime

EXIT_OK = 0
EXIT_USER_ERROR = 1
EXIT_LOCKED = 2
EXIT_TOOL_MISSING = 3
EXIT_YOUTUBE_BLOCKED = 4
EXIT_INTERNAL = 10


class MusicOrgError(Exception):
    """Base class for errors the engine expects and can explain."""

    exit_code = EXIT_INTERNAL

    def __init__(self, message: str) -> None:
        super().__init__(message)
        self.message = message


class UserError(MusicOrgError):
    """Something the user can fix: a bad argument, a missing folder, a damaged setting."""

    exit_code = EXIT_USER_ERROR


class ConfigError(UserError):
    """config.json can't be read or saved."""


class ProfileRemovedError(UserError):
    """A profile that was taken out of the app's list: nothing is kept for it any more."""

    def __init__(self) -> None:
        super().__init__("That profile was removed from this computer.")


class StateError(UserError):
    """The library's state.json can't be read or saved."""


class VideosFolderError(UserError):
    """The folder videos are kept in can't be written just now: its disk is full or away."""


class PathTooLongError(UserError):
    """A library path can't be made to fit Windows' path length limit."""


class LibraryLockedError(MusicOrgError):
    """Another engine process holds the library's single-writer lock.

    `holder` is what the holder wrote to lock.info (pid, command, started_at, host), or
    None if that couldn't be read.
    """

    exit_code = EXIT_LOCKED

    def __init__(self, message: str, holder: dict[str, object] | None = None) -> None:
        super().__init__(message)
        self.holder = holder


class ToolMissingError(MusicOrgError):
    """ffmpeg, ffprobe, fpcalc or deno is missing or unusable."""

    exit_code = EXIT_TOOL_MISSING

    def __init__(self, tool: str, message: str) -> None:
        super().__init__(message)
        self.tool = tool


class YouTubeBlockedError(MusicOrgError):
    """YouTube is slowing us down, or the queue is paused because of it (step 09a)."""

    exit_code = EXIT_YOUTUBE_BLOCKED


class YouTubePausedError(YouTubeBlockedError):
    """YouTube refused or dropped several requests in a row, so everything that talks to
    it waits until `resume_at` (an aware datetime)."""

    def __init__(self, message: str, resume_at: datetime) -> None:
        super().__init__(message)
        self.resume_at = resume_at


class OfflineError(YouTubeBlockedError):
    """The internet can't be reached (2026-12-23): this computer's trouble, not the music
    service refusing us, so nothing pauses for it. What talks to the service holds back a
    few seconds (`youtube.OFFLINE_HOLD`), and a download in the queue is tried again in a
    minute with its attempt not counted. Background work that stops for a pause by the
    service stops for this too: it's a YouTubeBlockedError."""

    def __init__(
        self, message: str = "The internet can't be reached just now. Try again in a moment."
    ) -> None:
        super().__init__(message)


class DailyLimitError(UserError):
    """The day's downloads are used up, and something that costs one was asked for.
    `resume_at` (an aware datetime) is when there's room for one again."""

    def __init__(self, message: str, resume_at: datetime) -> None:
        super().__init__(message)
        self.resume_at = resume_at


class YouTubeRefusedError(YouTubeBlockedError):
    """YouTube refused us ("confirm you're not a bot", HTTP 429). A download: the whole queue
    pauses (step 09a). A look-up, to play a song: none is asked for in the next ten minutes
    (`youtube._not_while_refused`). Never retried in a loop, and never worked around.

    `wants_sign_in`: it asked who we are ("Sign in to confirm you're not a bot") and we
    weren't signed in. With a sign-in of the owner's set up, the queue answers with it
    (2026-12-26, the owner: "Build the sign-in") instead of pausing. `sent` False: nothing was
    asked, for a refusal of the last ten minutes."""

    def __init__(self, message: str, *, wants_sign_in: bool = False, sent: bool = True) -> None:
        super().__init__(message)
        self.wants_sign_in = wants_sign_in
        self.sent = sent


class YouTubeError(UserError):
    """YouTube Music gave an answer the engine couldn't use (not a slow-down)."""


class PictureServerError(YouTubeError):
    """The server a picture is on is in trouble of its own (HTTP 5xx), asked three times
    (2026-12-24). It isn't the music service refusing us, so nothing pauses for it, and the
    picture isn't remembered as one that can't be had."""


# ---- downloads (step 09a) --------------------------------------------------------------


class DownloadError(UserError):
    """A download didn't work. `network` is True for network-level failures (HTTP 403,
    timeouts, dropped connections): three in a row pause the queue."""

    def __init__(self, message: str, *, network: bool = False) -> None:
        super().__init__(message)
        self.network = network


class FormatUnavailableError(DownloadError):
    """YouTube didn't offer format 140 (AAC in M4A) for this video, or format 141 (256 kbps
    AAC) for the 256 swap. There's no fallback to another format (CLAUDE.md rule 6).
    `reason` is the review reason the job ends with: `format_140_unavailable`, or
    `format_256_unavailable` for the swap (2026-12-07)."""

    def __init__(self, message: str, *, reason: str = "format_140_unavailable") -> None:
        super().__init__(message)
        self.reason = reason


class SignInError(UserError, YouTubeBlockedError):
    """The owner's YouTube sign-in couldn't be used (2026-12-07): the browser it's read
    from had no YouTube sign-in, or its cookies couldn't be read; for the 256 swap, no
    Premium on it either. It's never one song's problem: the swap waits until the owner
    puts it right, and downloads the service asked a sign-in for pause (2026-12-26). So it's
    a YouTubeBlockedError: what a job looks up on the way (a song's sound, to time its
    lyrics) stops for it and tells the queue, and isn't taken for a song with nothing."""


class VideoUnavailableError(DownloadError):
    """This one video can't be downloaded: age-restricted, private, removed, blocked in
    this country, members-only. The queue carries on with the next job."""


class ReplayMissError(UserError):
    """Replay mode (MUSICORG_REPLAY_DIR) has no recorded response for a request. Tests
    never reach the network; record the response first (scripts/record_ytm.py)."""


# ---- fileops (step 03b) ----------------------------------------------------------------


class OutsideLibraryError(UserError):
    """A file operation was asked to change something outside the library's managed
    folders (contract 6.2). Nothing was changed. `path` is the path as it was given."""

    def __init__(self, message: str, path: object = None) -> None:
        super().__init__(message)
        self.path = path


class CrossVolumeError(UserError):
    """A move would cross drives. Moves are renames and never copy-then-delete (contract 6.4)."""


class FileInUseError(UserError):
    """Windows: another app has the file open, so it can't be moved or replaced."""


class FileOperationError(UserError):
    """The operating system refused a file operation, e.g. no permission. Nothing was
    left half done."""


class SourceReadError(FileOperationError):
    """The file being copied is what couldn't be read (a bad patch of its disk, no
    permission), not where it was going: the ones after it may well come."""


class SourceChangedError(UserError):
    """A file outside the library changed while it was being copied in."""


class IntegrityError(MusicOrgError):
    """A copy or a tag write didn't verify. The original was left untouched."""

    exit_code = EXIT_USER_ERROR


class NotFoundError(UserError):
    """A batch, plan or item that doesn't exist."""


class PlanOutOfDateError(UserError):
    """A plan's preconditions no longer hold (a rip changed, an item was decided again,
    or the plan was applied already). Make a new plan."""


class UndoError(UserError):
    """An undo was refused, or stopped part way. It can be run again."""


class AudioError(UserError):
    """ffprobe or ffmpeg couldn't read a file's audio."""


class LibraryIndexError(UserError):
    """The library's index (index.sqlite) can't be opened or read. It's a cache: a
    rebuild fixes it."""
