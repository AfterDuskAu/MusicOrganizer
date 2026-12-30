"""Settings (config.json) and the app's own folders for config, logs and cache.

Under rule 3 of CLAUDE.md this module may write config.json (and beside it accounts.json,
downloads.json, devices.json, addons.json and, since 2026-10-16, watching.json; and since
2026-12-23, in backups/ there, a copy of each day's records of each profile's),
atomically, and it is the one place that creates the app's own folders. The library is
never stored here.

Setting MUSICORG_HOME puts all three folders under that one folder instead of the
platform defaults. Tests use it so they never touch the real settings.
"""

from __future__ import annotations

import json
import logging
import os
import re
import tempfile
import threading
from collections.abc import Callable, Iterable
from contextlib import suppress
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import platformdirs

from musicorg import costs
from musicorg.errors import ConfigError, ProfileRemovedError
from musicorg.state import _sync as _sync_file
from musicorg.state import _sync_folder, _today, copies_to_let_go

log = logging.getLogger(__name__)

APP_NAME = "MusicOrganizer"
CONFIG_FILE_NAME = "config.json"
# The download queue's pace (step 09a; the report's cost estimate uses it too): one
# download at a time, a random pause between them, slower pauses at the start of a
# session, and at most `daily_cap` in any 24 hours.
THROTTLE_DEFAULTS = {
    "pause_min_s": 8,
    "pause_max_s": 25,
    "quiet_start_downloads": 20,
    "quiet_start_min_s": 20,
    "quiet_start_max_s": 40,
    # 250, not the 300 the research found safe: a margin on purpose (owner, 2026-10-01).
    # Songs and videos count alike.
    "daily_cap": 250,
    # How long the whole queue waits after YouTube refuses us (step 09a).
    "youtube_pause_hours": 6,
}
# The most the owner may raise `daily_cap` to (owner, 2026-10-01; it was 300). 500 is the
# most the research ever ran with; above 250 the app warns that YouTube may refuse this
# computer for some hours.
MAX_DAILY_CAP = 500
# The fingerprint gate's thresholds (step 08). Conservative until step 09b calibrates them.
# `match_ber` and `uncertain_ber` are bit error rates; the rest come from the research on the
# owner's rips (Sep 2026): extra audio at either end of a rip was at most 7 s (start) and
# 11 s (end) in 90% of true matches, and no true match had a 10 s gap in the middle.
FINGERPRINT_DEFAULTS: dict[str, float] = {
    "match_ber": 0.15,
    "uncertain_ber": 0.25,
    "min_overlap": 0.6,
    "max_end_extra_s": 15.0,
    "max_middle_gap_s": 10.0,
}
CONFIG_SCHEMA = 1
HOME_ENV = "MUSICORG_HOME"


@dataclass(frozen=True)
class AppDirs:
    config: Path
    logs: Path
    cache: Path


def app_dirs() -> AppDirs:
    """Where the engine keeps its own files. Nothing is created here; see ensure_app_dir."""
    home = os.environ.get(HOME_ENV)
    if home:
        base = Path(home).expanduser()
        return AppDirs(config=base / "config", logs=base / "logs", cache=base / "cache")
    dirs = platformdirs.PlatformDirs(APP_NAME, appauthor=False)
    return AppDirs(
        config=Path(dirs.user_config_dir),
        logs=Path(dirs.user_log_dir),
        cache=Path(dirs.user_cache_dir),
    )


MEDIA_KINDS = ("movies", "media")


def default_media_folders() -> dict[str, Path]:
    """Where kept films and videos go until the owner chooses somewhere else: films in
    the computer's own Movies folder (Videos on Windows), and videos that aren't music
    in `Videos` inside it (the owner, 2026-10-08; before that, `Media` in Downloads).
    With `MUSICORG_HOME` set (every test), both are inside that folder, so the real
    ones are never touched."""
    home = os.environ.get(HOME_ENV)
    movies = Path(home).expanduser() / "Movies" if home else Path(platformdirs.user_videos_dir())
    return {"movies": movies, "media": movies / "Videos"}


def on_disk_away(folder: Path) -> bool:
    """Whether a folder is on another disk ("/Volumes/<disk>/…") that isn't connected: the
    app's own rule (`KeptShelf.onDiskAway`)."""
    parts = folder.parts
    return len(parts) > 2 and parts[1] == "Volumes" and not Path(*parts[:3]).exists()


def is_read_only(folder: Path) -> bool:
    """Whether nothing can be put in a folder, or in the nearest one above it that's there: a
    disk this Mac can only read, or a share that only lets files be read (2026-12-29: it was
    taken, and each video was then fetched whole five times over before it was found out). When
    it can't be told, it's taken to be fine: what can't be written says so itself."""
    try:
        there = next((one for one in (folder, *folder.parents) if one.is_dir()), None)
        return there is not None and not os.access(there, os.W_OK | os.X_OK)
    except OSError:  # one above it can't be looked in, or its disk or share gives errors
        return False


READ_ONLY = (
    "Nothing can be put in that folder: this computer can only read it. Choose another folder in "
    "Settings → Plugins → Downloads, then try again."
)


def media_folders() -> dict[str, Path]:
    """Where films (`movies`) and videos that aren't music (`media`) the owner keeps are
    put, outside the library: the folders chosen in the app's Settings → Downloads
    (config.json), or else the usual ones (`default_media_folders`).

    Nothing is created here: `fileops.keep_media` makes a folder when it first saves."""
    folders = default_media_folders()
    try:
        chosen = Config.load().data.get("media_folders")
    except ConfigError:
        chosen = None
    if isinstance(chosen, dict):
        for kind in MEDIA_KINDS:
            value = chosen.get(kind)
            if isinstance(value, str) and value and Path(value).expanduser().is_absolute():
                folders[kind] = Path(value).expanduser()
    return folders


def config_path() -> Path:
    return app_dirs().config / CONFIG_FILE_NAME


def ensure_app_dir(path: Path) -> Path:
    """Create one of the app's own folders. Refuses any other folder."""
    if path not in _app_dir_list():
        raise ValueError(f"{path} is not one of the app's own folders")
    try:
        path.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        raise ConfigError(
            f"Couldn't create the folder {path}: {exc.strerror or exc}. "
            "Check that you have permission to write there."
        ) from exc
    return path


def writable_problem(path: Path) -> str | None:
    """None if one of the app's own folders can be created and written, else why not."""
    try:
        ensure_app_dir(path)
        with tempfile.TemporaryFile(dir=path, prefix=".write-check-"):
            pass
    except ConfigError as exc:
        return exc.message
    except OSError as exc:
        return f"Can't write in {path}: {exc.strerror or exc}."
    return None


def default_data() -> dict[str, Any]:
    return {
        "schema": CONFIG_SCHEMA,
        "last_library": None,
        # Paths to ffmpeg, ffprobe, fpcalc or deno, when they're somewhere unusual.
        "tools": {},
        # Changes to the download pace (THROTTLE_DEFAULTS); empty means the defaults.
        "throttle": {},
        # Changes to the fingerprint gate (FINGERPRINT_DEFAULTS); empty means the defaults.
        "fingerprint": {},
        # When a song has both an explicit and a clean official version and the rip says
        # neither, match the explicit one (step 06).
        "prefer_explicit": True,
    }


class Config:
    """config.json. Keys this version doesn't know about are kept when saving."""

    def __init__(self, data: dict[str, Any] | None = None, path: Path | None = None) -> None:
        self.path = path if path is not None else config_path()
        self.data: dict[str, Any] = data if data is not None else default_data()

    @classmethod
    def load(cls, path: Path | None = None) -> Config:
        """Read config.json, or return the defaults if it doesn't exist yet."""
        path = path if path is not None else config_path()
        try:
            text = path.read_text(encoding="utf-8")
        except FileNotFoundError:
            return cls(None, path)
        except OSError as exc:
            raise ConfigError(
                f"Couldn't read your settings file {path}: {exc.strerror or exc}."
            ) from exc
        try:
            loaded = json.loads(text)
        except json.JSONDecodeError as exc:
            raise ConfigError(
                f"Your settings file {path} is damaged (line {exc.lineno}: {exc.msg}). "
                "Fix it, or move it somewhere else to start again with default settings."
            ) from exc
        if not isinstance(loaded, dict):
            raise ConfigError(
                f"Your settings file {path} is damaged (it should hold a JSON object). "
                "Fix it, or move it somewhere else to start again with default settings."
            )
        data = default_data()
        data.update(loaded)
        return cls(data, path)

    @property
    def last_library(self) -> Path | None:
        value = self.data.get("last_library")
        return Path(value) if isinstance(value, str) and value else None

    @last_library.setter
    def last_library(self, root: Path | None) -> None:
        self.data["last_library"] = str(root) if root is not None else None

    @property
    def prefer_explicit(self) -> bool:
        value = self.data.get("prefer_explicit", True)
        return value if isinstance(value, bool) else True

    def throttle(self) -> dict[str, int]:
        """The download pace: the defaults, with any the owner set in config.json."""
        values = dict(THROTTLE_DEFAULTS)
        chosen = self.data.get("throttle")
        if isinstance(chosen, dict):
            for key, value in chosen.items():
                if key in values and isinstance(value, int) and not isinstance(value, bool):
                    values[key] = value
        values["daily_cap"] = min(max(values["daily_cap"], 1), MAX_DAILY_CAP)
        return values

    def set_daily_cap(self, downloads: int) -> None:
        """The owner's own limit on downloads in 24 hours: 1 to MAX_DAILY_CAP."""
        if isinstance(downloads, bool) or not 1 <= downloads <= MAX_DAILY_CAP:
            raise ConfigError(f"Downloads per day should be a number from 1 to {MAX_DAILY_CAP}.")
        chosen = self.data.get("throttle")
        if not isinstance(chosen, dict):
            chosen = self.data["throttle"] = {}
        chosen["daily_cap"] = downloads

    def fingerprint(self) -> dict[str, float]:
        """The fingerprint gate's thresholds: the defaults, with any set in config.json."""
        values = dict(FINGERPRINT_DEFAULTS)
        chosen = self.data.get("fingerprint")
        if isinstance(chosen, dict):
            for key, value in chosen.items():
                if key in values and isinstance(value, int | float) and not isinstance(value, bool):
                    values[key] = float(value)
        return values

    def tool_path(self, tool: str) -> Path | None:
        tools = self.data.get("tools")
        if not isinstance(tools, dict):
            return None
        value = tools.get(tool)
        return Path(value).expanduser() if isinstance(value, str) and value else None

    def set_tool_path(self, tool: str, path: Path | None) -> None:
        tools = self.data.get("tools")
        if not isinstance(tools, dict):
            tools = {}
            self.data["tools"] = tools
        if path is None:
            tools.pop(tool, None)
        else:
            tools[tool] = str(path)

    def save(self) -> None:
        """Write config.json atomically: temp file, fsync, rename over the old one."""
        if self.path.parent in _app_dir_list():
            ensure_app_dir(self.path.parent)
        text = json.dumps(self.data, indent=2, ensure_ascii=False) + "\n"
        try:
            _write_atomic(self.path, text)
        except OSError as exc:
            raise ConfigError(
                f"Couldn't save your settings to {self.path}: {exc.strerror or exc}."
            ) from exc


# ---- the downloader (yt-dlp) the engine runs on (2026-12-24) --------------------------------

# The one that came with the engine, in its own Python. It's never changed, so there's always
# one that works to go back to.
OWN_DOWNLOADER = "own"
_DOWNLOADER_NAME = re.compile(r"[0-9A-Za-z_-]{1,60}")


def downloaders_folder() -> Path:
    """Where the downloaders fetched by Update the Downloader are, each in a folder of its
    own: `downloader/` in the app's settings folder. `fileops` makes and clears them."""
    return app_dirs().config / "downloader"


def downloader(*, sure: bool = False) -> tuple[str, str | None]:
    """Which downloader is in use, and the one before it, if there's one to go back to: each
    the name of its folder in `downloaders_folder`, or `OWN_DOWNLOADER`. Settings that can't
    be read, or that say something else, mean the engine's own; with `sure`, ones that can't
    be read are a ConfigError."""
    try:
        kept = Config.load().data.get("downloader")
    except ConfigError:
        if sure:
            raise
        kept = None
    if not isinstance(kept, dict):
        return OWN_DOWNLOADER, None
    in_use, before = (
        name if isinstance(name, str) and _DOWNLOADER_NAME.fullmatch(name) else None
        for name in (kept.get("in_use"), kept.get("before"))
    )
    return in_use or OWN_DOWNLOADER, before


def save_downloader(in_use: str, before: str | None) -> None:
    """Take this downloader up from the engine's next start on: the one step of an update
    that changes anything, written whole or not at all."""
    cfg = Config.load()
    cfg.data["downloader"] = {"in_use": in_use, "before": before}
    cfg.save()


def remember_library(root: Path) -> None:
    """Make `root` the library that commands use when --library isn't given."""
    cfg = Config.load()
    cfg.last_library = root
    cfg.save()


# ---- profiles: whose sign-ins, and one count of downloads for the computer ----------------

PROFILE_ENV = "MUSICORG_PROFILE"
DEFAULT_PROFILE = "default"
_PROFILE_ID = re.compile(r"[A-Za-z0-9_-]{1,40}")


def current_profile() -> str:
    """Which of the app's local profiles this engine is running for. The app names it
    when it starts the engine (`MUSICORG_PROFILE`); without that, as from the command
    line, it's the first profile. A profile is a person's own library and sign-ins on
    this computer: there's nothing online about it."""
    given = os.environ.get(PROFILE_ENV, "")
    return given if is_profile_id(given) else DEFAULT_PROFILE


def is_profile_id(text: object) -> bool:
    """Whether `text` could be a profile's id: letters, digits, `-` and `_`, at most 40."""
    return isinstance(text, str) and _PROFILE_ID.fullmatch(text) is not None


# Profiles the app said were removed (`sharing.forget_profile`), for as long as the engine
# runs: a request that was under way as one was removed, the app's or a device's, brought its
# watching, its film list or a copy of its records back for good (2026-12-24). What keeps any
# of those asks `not_removed`, holding the lock its removal takes, so it's either kept before
# the removal (which deletes it) or not at all.
_removed: set[str] = set()


def profile_removed(profile: str) -> None:
    _removed.add(profile)


def profiles_there(profiles: Iterable[str]) -> None:
    """The profiles the app names now: one that was removed is there again."""
    _removed.difference_update(profiles)


def is_removed(profile: str) -> bool:
    return profile in _removed


def not_removed(profile: str) -> None:
    if is_removed(profile):
        raise ProfileRemovedError()


# ---- a file that can't be read is never written over (2026-12-24) --------------------------
# Until then one that couldn't be read for a moment (too many files open, a fault of the disk)
# was taken for one that isn't there: the next save wrote "nothing, and this one more" over it,
# and the owner's plugins, sign-ins or paired devices were gone.

# What's said to the owner of a damaged one, after where it was put.
_BEGIN_AGAIN = {
    "accounts.json": "Your sign-ins and your TMDB key were in it: sign in again where you need "
    "to, in Settings.",
    "devices.json": "Your paired devices were in it: pair them again in Settings → Sync.",
    "addons.json": "Your plugins were in it: Bear Media starts again with its own few, and "
    "yours can be added again in Settings → Plugins.",
    "devicefilms.json": "The films on your devices were in it: each device says again what it "
    "has at its next sync.",
    "watching.json": "What's watched was in it, on its way between Bear Media and your devices: "
    "each of them gives all of its own again.",
    "downloads.json": "The day's downloads were counted in it: the count goes on from the ones "
    "this library knows of.",
}
_aside_lock = threading.Lock()
_untold: list[dict[str, str]] = []  # put aside, and nobody to tell yet
_tell: Callable[[dict[str, str]], None] | None = None


class _Damaged(Exception):
    """One of these files isn't what this module writes."""


def when_put_aside(tell: Callable[[dict[str, str]], None] | None) -> None:
    """Have `tell` hear of each damaged file as it's put aside, once: `{"file", "kept_as",
    "message"}`, the message for the owner. One put aside before is told now."""
    global _tell
    with _aside_lock:
        _tell = tell
        waiting = list(_untold) if tell is not None else []
        del _untold[: len(waiting)]
    for said in waiting:
        if tell is not None:
            tell(said)


def _look_in(path: Path, part: str, kind: type) -> dict[str, Any] | None:
    try:
        loaded = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return None
    except OSError as exc:
        raise ConfigError(
            f"Bear Media couldn't read its own file {path.name} just now "
            f"({exc.strerror or exc}), so nothing was changed. Try again in a moment."
        ) from exc
    except (ValueError, RecursionError):
        raise _Damaged from None
    if not isinstance(loaded, dict) or not isinstance(loaded.get(part, kind()), kind):
        raise _Damaged
    return loaded


def _read_whole(path: Path, part: str, kind: type) -> dict[str, Any] | None:
    """What one of these files holds (`part` is what it's for, a `kind`), or None when it
    isn't there. A damaged one is put aside under another name, and the owner told, before
    it's taken for none. ConfigError when it's there and can't be read: whoever meant to
    change it stops there, and it stays as it is."""
    try:
        return _look_in(path, part, kind)
    except _Damaged:
        pass
    with _aside_lock:
        try:
            # Again, now that nobody else is at it: a whole one may be in its place by now.
            return _look_in(path, part, kind)
        except _Damaged:
            aside, n = path.with_name(f"{path.stem}.damaged-{_today()}{path.suffix}"), 1
            while aside.exists():
                n += 1
                aside = path.with_name(f"{path.stem}.damaged-{_today()}-{n}{path.suffix}")
            try:
                os.rename(path, aside)
            except OSError as exc:
                raise ConfigError(
                    f"Bear Media's own file {path.name} is damaged, and couldn't be put aside "
                    f"({exc.strerror or exc}), so nothing was changed."
                ) from exc
        said = {
            "file": path.name,
            "kept_as": aside.name,
            "message": f"Bear Media's file {path.name} was damaged, so it was put aside, as "
            f"{aside.name} in the app's settings folder. {_BEGIN_AGAIN.get(path.name, '')}".strip(),
        }
        tell = _tell
        if tell is None:
            _untold.append(said)
    log.warning("config: %s was damaged; it was put aside as %s", path.name, aside.name)
    if tell is not None:
        tell(said)
    return None


# ---- sign-ins (imports, v0.3) --------------------------------------------------------------

ACCOUNTS_FILE_NAME = "accounts.json"


def accounts_path() -> Path:
    """Where sign-ins are kept: beside config.json, in the app's own settings folder.
    Never in the library and never in the repo. A separate file from config.json, so
    settings can be shown to someone helping without a login in them."""
    return app_dirs().config / ACCOUNTS_FILE_NAME


# One change of accounts.json at a time: each reads the whole file, and writes it back changed.
_accounts_lock = threading.Lock()


def _accounts_file() -> dict[str, Any]:
    """The whole of accounts.json. A missing or damaged file reads as empty (`_read_whole`)."""
    return _read_whole(accounts_path(), "profiles", dict) or {}


def _all_accounts() -> dict[str, dict[str, Any]]:
    """Every profile's sign-ins. A missing or damaged file reads as none: the owner
    just signs in again."""
    profiles = _accounts_file().get("profiles")
    if not isinstance(profiles, dict):
        return {}
    return {k: dict(v) for k, v in profiles.items() if isinstance(k, str) and isinstance(v, dict)}


def _computer_accounts() -> dict[str, dict[str, Any]]:
    """The computer's own keys, the same whichever profile is open (2026-11-05: TMDB's)."""
    computer = _accounts_file().get("computer")
    if not isinstance(computer, dict):
        return {}
    return {k: dict(v) for k, v in computer.items() if isinstance(k, str) and isinstance(v, dict)}


def _write_accounts(profiles: dict[str, Any], computer: dict[str, Any]) -> None:
    """accounts.json written whole: every profile's sign-ins and the computer's keys.
    Atomically, and readable by this user only (the temp file it's written through is
    made that way)."""
    path = accounts_path()
    ensure_app_dir(path.parent)
    whole: dict[str, Any] = {"profiles": profiles}
    if computer:
        whole["computer"] = computer
    text = json.dumps(whole, indent=2, ensure_ascii=False) + "\n"
    try:
        _write_atomic(path, text)
    except OSError as exc:
        raise ConfigError(
            f"Couldn't save the sign-in on this computer: {exc.strerror or exc}."
        ) from exc


def load_computer_account(service: str) -> dict[str, Any]:
    """One of the computer's own keys (`service`), or empty: a key that belongs to the
    Mac rather than a person, so every profile (a child's too) is served by it."""
    return _computer_accounts().get(service) or {}


def save_computer_account(service: str, account: dict[str, Any] | None) -> None:
    """Save one of the computer's own keys, or remove it (`None`)."""
    with _accounts_lock:
        computer = _computer_accounts()
        if account is None:
            computer.pop(service, None)
        else:
            computer[service] = dict(account)
        _write_accounts(_all_accounts(), computer)


def load_accounts() -> dict[str, dict[str, Any]]:
    """This profile's sign-ins, by service ("spotify"). Another profile's are never
    given out: one person's Spotify isn't the next person's."""
    mine = _all_accounts().get(current_profile()) or {}
    return {k: dict(v) for k, v in mine.items() if isinstance(k, str) and isinstance(v, dict)}


def save_account(service: str, account: dict[str, Any] | None) -> None:
    """Save one service's sign-in for this profile, or remove it (`None`). Written
    atomically, and readable by this user only (the temp file it's written through is
    made that way)."""
    with _accounts_lock:
        everyone = _all_accounts()
        mine = everyone.get(current_profile()) or {}
        if account is None:
            mine.pop(service, None)
        else:
            mine[service] = dict(account)
        if mine:
            everyone[current_profile()] = mine
        else:
            everyone.pop(current_profile(), None)
        _write_accounts(everyone, _computer_accounts())


# ---- devices paired for sharing (2026-10-04) -----------------------------------------------

DEVICES_FILE_NAME = "devices.json"


def devices_path() -> Path:
    """Where the devices paired with this computer are kept (`sharing`): beside
    config.json, in the app's own settings folder. Never in the library and never in
    the repo. What's kept of a device's key is its SHA-256, so the file can't be used
    to pass for a device."""
    return app_dirs().config / DEVICES_FILE_NAME


def _all_devices() -> dict[str, list[dict[str, Any]]]:
    """Every profile's paired devices. A missing or damaged file reads as none
    (`_read_whole`): the owner just pairs again."""
    profiles = (_read_whole(devices_path(), "profiles", dict) or {}).get("profiles") or {}
    return {
        k: [dict(d) for d in v if isinstance(d, dict)]
        for k, v in profiles.items()
        if isinstance(k, str) and isinstance(v, list)
    }


def load_devices(profile: str | None = None) -> list[dict[str, Any]]:
    """The devices paired with this profile's library (or with `profile`'s). Another
    profile's are never given out: a phone paired for one person's music can't read the
    next person's."""
    return _all_devices().get(profile or current_profile()) or []


def load_all_devices() -> dict[str, list[dict[str, Any]]]:
    """Every profile's paired devices, by profile id. Only for `sharing` to know whose
    device a key is (2026-10-16: a video app's requests answer a device of any profile,
    each for its own profile's records); nothing of it is given out."""
    return _all_devices()


def save_devices(devices: list[dict[str, Any]], *, profile: str | None = None) -> None:
    """Replace this profile's paired devices (or `profile`'s). Written atomically, and
    readable by this user only (the temp file it's written through is made that way)."""
    whose = profile or current_profile()
    everyone = _all_devices()
    if devices:
        everyone[whose] = [dict(d) for d in devices]
    else:
        everyone.pop(whose, None)
    path = devices_path()
    ensure_app_dir(path.parent)
    text = json.dumps({"profiles": everyone}, indent=2, ensure_ascii=False) + "\n"
    try:
        _write_atomic(path, text)
    except OSError as exc:
        raise ConfigError(
            f"Couldn't save the paired device on this computer: {exc.strerror or exc}."
        ) from exc


# ---- what's watched, for a paired video app (2026-10-16) -------------------------------------

WATCHING_FILE_NAME = "watching.json"


def watching_path() -> Path:
    """Where the home share keeps what's watched for a paired video app (`sharing`):
    beside config.json, in the app's own settings folder. Never in the library and never
    in the repo. Each profile's watching as the app last gave it (`given`), and what
    devices sent that the app hasn't taken yet (`sent`). No key is in it."""
    return app_dirs().config / WATCHING_FILE_NAME


def load_watching() -> dict[str, Any]:
    """`{"given": {profile: watching}, "sent": [sending]}`. A missing or damaged file
    reads as nothing (`_read_whole`): the app gives its watching again, and a device sends
    all of its own at every sync."""
    loaded = _read_whole(watching_path(), "given", dict) or {}
    given, sent = loaded.get("given"), loaded.get("sent")
    return {
        "given": {
            k: dict(v) for k, v in given.items() if isinstance(k, str) and isinstance(v, dict)
        }
        if isinstance(given, dict)
        else {},
        "sent": [dict(one) for one in sent if isinstance(one, dict)]
        if isinstance(sent, list)
        else [],
    }


def save_watching(kept: dict[str, Any], *, path: Path | None = None) -> None:
    """Replace watching.json (or `path`, where it was read from: `sharing` keeps it in
    memory). Written atomically, and readable by this user only (the temp file it's
    written through is made that way). Compact: it can hold thousands of titles."""
    save_watching_text(watching_text(kept), path=path)


def watching_text(kept: dict[str, Any]) -> str:
    """What watching.json says for `kept`."""
    return json.dumps(kept, ensure_ascii=False, separators=(",", ":")) + "\n"


def save_watching_text(text: str, *, path: Path | None = None) -> None:
    """Replace watching.json (or `path`) with `text`, made by `watching_text`."""
    path = path or watching_path()
    ensure_app_dir(path.parent)
    try:
        _write_atomic(path, text)
        costs.count(costs.WRITTEN, path.stat().st_size)
    except OSError as exc:
        raise ConfigError(
            f"Couldn't save what was watched on this computer: {exc.strerror or exc}."
        ) from exc
    costs.count(costs.WRITES)


# ---- a copy of each day's records of a profile's (2026-12-23) -----------------------------------
# The owner's yes to "A daily copy of the Watchlist and what's watched", as state.json has. What
# they hold is the app's to say (its own records, each a name and its text): it's kept as given
# and never read here. **No sign-in, key or plugin's address is ever given to it.**

RECORDS_FOLDER = "backups"
RECORDS_FORMAT = 1
RECORDS_KEPT = 7  # the newest of each profile; an older one is deleted
RECORDS_MOST = 40_000_000  # bytes, one day's copy
_DAY = r"[0-9]{4}-[0-9]{2}-[0-9]{2}"
_records_lock = threading.Lock()


def records_folder() -> Path:
    return app_dirs().config / RECORDS_FOLDER


def _records_there(profile: str, name: str) -> dict[str, Path]:
    """What's in the folder by a name of this profile's: by day, the oldest first."""
    named = re.compile(name.format(profile=re.escape(profile), day=f"({_DAY})"))
    try:
        found = [(named.fullmatch(one.name), one) for one in records_folder().iterdir()]
    except FileNotFoundError:
        return {}
    return dict(sorted((match.group(1), path) for match, path in found if match))


def _record_copies(profile: str) -> dict[str, Path]:
    return _records_there(profile, r"records-{profile}-{day}\.json")


def _clear_half_written(profile: str) -> None:
    """A copy the engine was stopped in the middle of writing is only ever half a file by
    another name (`_write_atomic`): it goes. One that can't be deleted is in nobody's way."""
    with suppress(OSError):
        for left in _records_there(profile, r"\.records-{profile}-{day}\.json\..*\.tmp").values():
            left.unlink(missing_ok=True)


def copy_records(profile: str, records: dict[str, str]) -> tuple[bool, str]:
    """The profile's records as they stand kept as today's copy, `backups/
    records-<profile>-<day>.json`, by this computer's clock: (whether it was made now, the
    day). A day that has its copy is left alone, never written over. The newest
    `RECORDS_KEPT` of the profile's are kept. Readable by this user only, as every file here.
    ValueError for more than `RECORDS_MOST`; ProfileRemovedError for a removed profile's."""
    day = _today().isoformat()
    folder = records_folder()
    path = folder / f"records-{profile}-{day}.json"
    with _records_lock:
        not_removed(profile)
        if path.exists():
            return False, day
        kept = {"format": RECORDS_FORMAT, "profile": profile, "day": day, "records": records}
        text = json.dumps(kept, ensure_ascii=False, separators=(",", ":")) + "\n"
        try:
            size = len(text.encode("utf-8"))
        except UnicodeEncodeError:  # half a character in it: written as JSON writes those
            text = json.dumps(kept, separators=(",", ":")) + "\n"
            size = len(text)
        if size > RECORDS_MOST:
            raise ValueError(
                f"A day's copy of the records is {RECORDS_MOST // 1_000_000} MB at most; "
                f"these are {size // 1_000_000}."
            )
        ensure_app_dir(folder.parent)
        try:
            folder.mkdir(exist_ok=True)
            _clear_half_written(profile)
            _write_atomic(path, text)
        except OSError as exc:
            raise ConfigError(
                f"Couldn't keep today's copy of what was watched: {exc.strerror or exc}. "
                "The records themselves are as they were."
            ) from exc
        with suppress(OSError):  # today's is kept; an old one left over goes tomorrow
            there = _record_copies(profile)
            for old in copies_to_let_go(there, day, RECORDS_KEPT):
                there[old].unlink(missing_ok=True)
    return True, day


def record_copies(profile: str) -> list[tuple[str, int]]:
    """The days there's a copy for, and each one's size in bytes: the newest first."""
    with _records_lock:
        try:
            found = [(day, one.stat().st_size) for day, one in _record_copies(profile).items()]
        except OSError as exc:
            raise ConfigError(
                f"Couldn't look at the copies of what was watched: {exc.strerror or exc}."
            ) from exc
    return found[::-1]


def read_records(profile: str, day: str) -> dict[str, str]:
    """A day's copy, as it was given. ConfigError when there's none, or it can't be read."""
    with _records_lock:
        path = _record_copies(profile).get(day)
        if path is None:
            raise ConfigError("There's no copy of that day.")
        try:
            kept = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError, RecursionError):
            kept = None
    records = kept.get("records") if isinstance(kept, dict) else None
    if not isinstance(records, dict):
        raise ConfigError("That day's copy is damaged and can't be read. Try another day's.")
    return {name: text for name, text in records.items() if isinstance(text, str)}


def forget_records(profile: str) -> int:
    """The profile was removed: its copies go with it. How many there were. ConfigError when
    one couldn't be deleted; the others are."""
    failed: OSError | None = None
    with _records_lock:
        _clear_half_written(profile)
        try:
            copies = list(_record_copies(profile).values())
        except OSError as exc:
            copies, failed = [], exc
        for one in copies:
            try:
                one.unlink(missing_ok=True)
            except OSError as exc:
                failed = exc
    if failed is not None:
        raise ConfigError(
            f"Couldn't delete the copies of that profile's records: {failed.strerror or failed}."
        ) from failed
    return len(copies)


# ---- the films on paired devices (2026-11-10) ---------------------------------------------------

DEVICE_FILMS_FILE_NAME = "devicefilms.json"


def device_films_path() -> Path:
    """Where the home share keeps the films each paired video app said it has, and which of
    them the owner asked for (`sharing`): beside config.json, in the app's own settings
    folder. Never in the library and never in the repo. No key is in it."""
    return app_dirs().config / DEVICE_FILMS_FILE_NAME


def load_device_films() -> list[dict[str, Any]]:
    """`[{"device", "profile", "kind", "at", "films": [...], "wanted": [...]}]`, one for each
    device that has said. A missing or damaged file reads as none (`_read_whole`): each
    device says again at its next sync (what the owner asked for is asked again)."""
    found = (_read_whole(device_films_path(), "devices", list) or {}).get("devices")
    return [dict(one) for one in found if isinstance(one, dict)] if isinstance(found, list) else []


def load_film_places() -> list[str]:
    """The places films in the Movies folder have been in (`sharing`, 2026-12-23), so one
    the owner deleted or moved isn't taken back from a device: hashes, the oldest first,
    never a name. Missing or damaged reads as none."""
    found = (_read_whole(device_films_path(), "devices", list) or {}).get("places")
    return [one for one in found if isinstance(one, str)] if isinstance(found, list) else []


def save_device_films(devices: list[dict[str, Any]], *, places: list[str] | None = None) -> None:
    """Replace devicefilms.json. Written atomically, and readable by this user only.
    `places`: where films have been (`load_film_places`); left as they were when not given."""
    path = device_films_path()
    ensure_app_dir(path.parent)
    if places is None:
        places = load_film_places()
    kept: dict[str, Any] = {"devices": devices}
    if places:
        kept["places"] = places
    text = json.dumps(kept, ensure_ascii=False, separators=(",", ":")) + "\n"
    try:
        _write_atomic(path, text)
    except OSError as exc:
        raise ConfigError(
            f"Couldn't save the films on your devices: {exc.strerror or exc}."
        ) from exc


# ---- add-ons: where movies and channels are listed -----------------------------------------

ADDONS_FILE_NAME = "addons.json"


def addons_path() -> Path:
    """Where the owner's add-ons are kept: beside config.json, in the app's own settings
    folder. Each is an add-on's address and what its manifest said, nothing private."""
    return app_dirs().config / ADDONS_FILE_NAME


def load_addons() -> list[dict[str, Any]] | None:
    """The add-ons the owner has, in their order. None when none were ever saved (the
    app then starts with its own few); a damaged file reads the same way (`_read_whole`)."""
    listed = (_read_whole(addons_path(), "addons", list) or {}).get("addons")
    if not isinstance(listed, list):
        return None
    return [dict(one) for one in listed if isinstance(one, dict)]


def addons_offered() -> list[str] | None:
    """The addresses of the app's own add-ons that have been put in the owner's list at
    some time (so one they removed isn't put back by itself). None: not kept yet."""
    offered = (_read_whole(addons_path(), "addons", list) or {}).get("offered")
    if not isinstance(offered, list):
        return None
    return [one for one in offered if isinstance(one, str)]


def save_addons(addons: list[dict[str, Any]], *, offered: list[str] | None = None) -> None:
    """Replace the list of add-ons. Written atomically. `offered`: the app's own add-ons
    put in the list so far; left as it was when not given."""
    path = addons_path()
    ensure_app_dir(path.parent)
    if offered is None:
        offered = addons_offered()
    kept: dict[str, Any] = {"addons": addons}
    if offered is not None:
        kept["offered"] = offered
    text = json.dumps(kept, indent=2, ensure_ascii=False) + "\n"
    try:
        _write_atomic(path, text)
    except OSError as exc:
        raise ConfigError(
            f"Couldn't save the list of add-ons on this computer: {exc.strerror or exc}."
        ) from exc


# ---- the day's downloads, for the whole computer ------------------------------------------

DOWNLOAD_TIMES_FILE_NAME = "downloads.json"


def download_times_path() -> Path:
    return app_dirs().config / DOWNLOAD_TIMES_FILE_NAME


def load_download_times() -> list[str]:
    """When this computer's recent downloads started, whichever library they went into.
    YouTube counts a computer, not a person: with several profiles the daily limit has
    to be one count. Missing or damaged reads as none (`_read_whole`)."""
    times = (_read_whole(download_times_path(), "times", list) or {}).get("times")
    return [t for t in times if isinstance(t, str)] if isinstance(times, list) else []


def save_download_times(times: list[str]) -> None:
    """Replace the list (the queue passes the last 24 hours' worth)."""
    path = download_times_path()
    ensure_app_dir(path.parent)
    try:
        _write_atomic(path, json.dumps({"times": list(times)}, indent=2) + "\n")
    except OSError as exc:
        raise ConfigError(
            f"Couldn't save the count of downloads to {path}: {exc.strerror or exc}."
        ) from exc


def _app_dir_list() -> list[Path]:
    dirs = app_dirs()
    return [dirs.config, dirs.logs, dirs.cache]


def _write_atomic(path: Path, text: str) -> None:
    fd, tmp_name = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    tmp = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
            f.flush()
            # state.json's own flush (F_FULLFSYNC on macOS): a plain fsync only reaches the
            # drive's cache there, so a power cut could still lose the change.
            _sync_file(f.fileno())
        os.replace(tmp, path)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise
    _sync_folder(path.parent)


def save_media_folder(kind: str, folder: Path | None) -> Config:
    """Set where kept films (`movies`) or kept videos (`media`) go, in config.json.
    None: the usual folder again. Only the choice is written; no folder is made."""
    if kind not in MEDIA_KINDS:
        raise ValueError(f"not a kind of kept media: {kind!r}")
    config = Config.load()
    chosen = config.data.get("media_folders")
    if not isinstance(chosen, dict):
        chosen = config.data["media_folders"] = {}
    if folder is None:
        chosen.pop(kind, None)
    else:
        folder = folder.expanduser()
        if not folder.is_absolute() or not folder.is_dir():
            raise ConfigError(f"{folder} isn't a folder on this computer.")
        if is_read_only(folder):
            raise ConfigError(
                f"Nothing can be put in {folder}: this computer can only read it. "
                "Choose another folder."
            )
        chosen[kind] = str(folder)
    config.save()
    return config


# How fast a torrent may send what it has fetched on to others (the owner, 2026-10-08):
# no limit, 5, 3 or 1 megabyte a second, or nothing at all. Bytes a second; None: no limit.
TORRENT_UPLOADS: dict[str, int | None] = {
    "max": None, "5": 5_000_000, "3": 3_000_000, "1": 1_000_000, "none": 0,
}  # fmt: skip
TORRENT_UPLOAD_DEFAULT = "max"


def torrent_upload() -> str:
    """The owner's choice of `TORRENT_UPLOADS`, from config.json."""
    try:
        chosen = Config.load().data.get("torrent_upload")
    except ConfigError:
        chosen = None
    return (
        chosen if isinstance(chosen, str) and chosen in TORRENT_UPLOADS else TORRENT_UPLOAD_DEFAULT
    )


def save_torrent_upload(limit: str) -> Config:
    if limit not in TORRENT_UPLOADS:
        raise ConfigError("The upload speed should be one of: " + ", ".join(TORRENT_UPLOADS) + ".")
    config = Config.load()
    config.data["torrent_upload"] = limit
    config.save()
    return config


# ---- songs at 256 kbps (the owner, 2026-12-07) -------------------------------------------
# "Build the 256 swap, including in settings, 128,256 download preference": the quality new
# songs are downloaded at, for the whole computer. 256 needs a YouTube Music Premium
# sign-in (`youtube_sign_in`, each profile's own); without one, or where a song isn't
# offered at 256, a song still comes at 128.
SONG_QUALITIES = ("128", "256")
SONG_QUALITY_DEFAULT = "128"


def song_quality() -> str:
    """The owner's choice of `SONG_QUALITIES`, from config.json."""
    try:
        chosen = Config.load().data.get("song_quality")
    except ConfigError:
        chosen = None
    return chosen if chosen in SONG_QUALITIES else SONG_QUALITY_DEFAULT


def save_song_quality(quality: str) -> Config:
    if quality not in SONG_QUALITIES:
        raise ConfigError("The song quality should be 128 or 256.")
    config = Config.load()
    config.data["song_quality"] = quality
    config.save()
    return config


def youtube_sign_in() -> dict[str, Any] | None:
    """This profile's YouTube Music sign-in (2026-12-07): only the name of the browser
    it's read from, with what the last check found. No cookie, password or token is
    ever kept here: yt-dlp reads the browser's own sign-in each time it's needed."""
    found = load_accounts().get("youtube")
    if not found or not isinstance(found.get("browser"), str):
        return None
    return found


def save_daily_cap(downloads: int) -> Config:
    """Set the owner's downloads-per-day limit in config.json and save it."""
    config = Config.load()
    config.set_daily_cap(downloads)
    config.save()
    return config
