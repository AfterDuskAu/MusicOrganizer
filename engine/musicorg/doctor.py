"""`musicorg doctor`: checks that everything the engine needs is in place, and
`--update-ytdlp` / `--rollback-ytdlp` (step 09a; the app's Update the Downloader and Go
Back to the One Before, 2026-12-24)."""

from __future__ import annotations

import importlib
import json
import logging
import platform
import re
import subprocess
import sys
import time
from dataclasses import asdict, dataclass
from importlib import metadata
from pathlib import Path

from musicorg import config, fileops, tools
from musicorg.config import OWN_DOWNLOADER, Config
from musicorg.errors import ConfigError, UserError

log = logging.getLogger(__name__)

MIN_PYTHON = (3, 12)

# (distribution name, fix if it's missing)
_PACKAGES = (
    ("yt-dlp", 'Reinstall the engine: pip install -e "engine[dev]"'),
    ("yt-dlp-ejs", 'It comes with yt-dlp. Run: pip install -U "yt-dlp[default]"'),
    ("ytmusicapi", 'Reinstall the engine: pip install -e "engine[dev]"'),
)


@dataclass(frozen=True)
class Check:
    kind: str  # "python", "tool", "package", "config" or "folder"
    name: str
    ok: bool
    detail: str
    fix: str | None = None

    def to_dict(self) -> dict[str, object]:
        return asdict(self)


def run_checks(cfg: Config | None, config_problem: str | None = None) -> list[Check]:
    """Run every check. `cfg` is None when config.json couldn't be loaded."""
    checks = [_python_check()]
    checks += [_tool_check(name, cfg) for name in tools.TOOL_NAMES]
    checks += [_package_check(dist, fix) for dist, fix in _PACKAGES]
    checks.append(_config_check(config_problem))
    dirs = config.app_dirs()
    checks.append(_folder_check("Config folder", dirs.config))
    checks.append(_folder_check("Log folder", dirs.logs))
    return checks


def describe_platform() -> str:
    if sys.platform == "darwin":
        return f"macOS {platform.mac_ver()[0]} {platform.machine()}"
    if sys.platform == "win32":
        return f"Windows {platform.version()} {platform.machine()}"
    return f"{platform.system()} {platform.release()} {platform.machine()}"


def _python_check() -> Check:
    version = ".".join(str(n) for n in sys.version_info[:3])
    ok = sys.version_info[:2] >= MIN_PYTHON
    needed = ".".join(str(n) for n in MIN_PYTHON)
    return Check(
        kind="python",
        name="Python",
        ok=ok,
        detail=version,
        fix=None if ok else f"Python {needed} or newer is needed. See README.md.",
    )


def _tool_check(name: str, cfg: Config | None) -> Check:
    info = tools.find(name, cfg)
    if info.ok:
        detail = f"{info.version}  {info.path}"
        if info.note:
            detail += f"  ({info.note})"
        return Check(kind="tool", name=name, ok=True, detail=detail)
    detail = "not found" if info.path is None else f"{info.path}: {info.problem}"
    if info.note:
        detail += f" ({info.note})"
    return Check(kind="tool", name=name, ok=False, detail=detail, fix=tools.install_hint(name))


def _package_check(dist: str, fix: str) -> Check:
    try:
        version = metadata.version(dist)
    except metadata.PackageNotFoundError:
        return Check(kind="package", name=dist, ok=False, detail="not installed", fix=fix)
    return Check(kind="package", name=dist, ok=True, detail=version)


def _config_check(problem: str | None) -> Check:
    path = config.config_path()
    if problem:
        return Check(
            kind="config",
            name="Settings file",
            ok=False,
            detail=problem,
            fix=f"Fix {path}, or move it away to go back to default settings.",
        )
    detail = str(path) if path.exists() else f"{path} (not created yet; defaults in use)"
    return Check(kind="config", name="Settings file", ok=True, detail=detail)


def _folder_check(name: str, path: Path) -> Check:
    problem = config.writable_problem(path)
    if problem:
        return Check(
            kind="folder",
            name=name,
            ok=False,
            detail=problem,
            fix="Check the folder's permissions, or free up disk space.",
        )
    return Check(kind="folder", name=name, ok=True, detail=str(path))


# ---- updating yt-dlp (step 09a; side by side since 2026-12-24) -------------------------
#
# The owner, 2026-12-24, "All ten", to: "Mac: an Update the Downloader button, with a way
# back. It fetches a new downloader from the internet when songs stop working."
#
# **The one in use is never touched.** Until then this ran `pip install -U` in the engine's
# own Python. pip (26.2.1, `req/__init__.py`, `install_given_reqs`) first moves the old
# package away, then copies some two thousand files in, and puts the old one back only when
# that fails with an error it can catch: with the Mac switched off or the program ended in
# between, there was no downloader at all, or half of one, and going back meant fetching the
# old one again, which needs the internet and the old one still being offered. So:
#
# - a new one is fetched into a folder of its own (`fileops.make_downloader_folder`, `pip
#   install --target`), never over anything, while the engine goes on with the one it has;
# - it's loaded once there, by a Python started for it (`youtube.try_downloader`): one that
#   can't be is deleted, and nothing has changed;
# - its files are flushed to the disk, and only then do the settings name it, in one write
#   (`config.save_downloader`). Cut off anywhere before that, the one in use is as it was,
#   and what had come is cleared a day later (`forget_old_ytdlp`);
# - the engine takes it up as it starts (`use_ytdlp`), and falls back to its own if the
#   folder isn't there or isn't whole;
# - going back is that one write again: nothing is fetched, and it works with no internet.
#
# What isn't promised: that a downloader that loads gets a song out of the service. Only
# asking the service would tell, and that's what Go Back is for.

YTDLP_PACKAGES = ("yt-dlp", "yt-dlp-ejs")
PIP_TIMEOUT_S = 900
TRY_TIMEOUT_S = 300  # loading it the first time, from a slow disk, with every file to compile
OLD_AFTER_S = 24 * 3600.0
# pip's own words when it couldn't get to where packages are kept.
_NOT_REACHED = re.compile(
    r"Retrying \(|Could not fetch URL|NewConnectionError|ConnectionError|Max retries|timed out",
    re.I,
)
# yt-dlp says which yt-dlp-ejs it goes with: "yt-dlp-ejs==0.9.0; extra == 'default'".
_EJS_PIN = re.compile(r"yt-dlp-ejs\s*==\s*([0-9A-Za-z.]+)\s*;[^;]*\bextra\s*==\s*['\"]default['\"]")


@dataclass(frozen=True)
class UpdateResult:
    before: dict[str, str | None]
    after: dict[str, str | None]

    def to_dict(self) -> dict[str, object]:
        return asdict(self)


def _versions(name: str) -> dict[str, str | None]:
    """The versions in one downloader's folder, or of the engine's own."""
    root = config.downloaders_folder()
    if name == OWN_DOWNLOADER:
        # Not one taken up at this start (`use_ytdlp`), which stands before it.
        places = [place for place in sys.path if Path(place).parent != root]
    else:
        places = [str(root / name)]
    found: dict[str, str | None] = {}
    for dist in YTDLP_PACKAGES:
        there = next(iter(metadata.distributions(name=dist, path=places)), None)
        found[dist] = there.metadata.get("Version") if there is not None else None
    return found


def _order(version: str | None) -> tuple[int, ...]:
    """A version as numbers to compare: "2026.12.12" → (2026, 12, 12). yt-dlp's versions
    are dates."""
    return tuple(int(number) for number in re.findall(r"\d+", version or ""))


def _whole(name: str) -> bool:
    """Whether a fetched downloader is there with both its parts."""
    folder = config.downloaders_folder() / name
    try:
        return folder.is_dir() and not folder.is_symlink() and all(_versions(name).values())
    except OSError:
        return False


def _in_use() -> str:
    """The downloader the engine runs on: the one the settings name, if it's there and it's
    newer than the engine's own (which a new version of the engine may have brought since)."""
    name, _ = config.downloader()
    if name == OWN_DOWNLOADER or not _whole(name):
        return OWN_DOWNLOADER
    own = _order(_versions(OWN_DOWNLOADER)["yt-dlp"])
    return name if _order(_versions(name)["yt-dlp"]) > own else OWN_DOWNLOADER


def _before() -> str | None:
    """The one Go Back goes to: none until the downloader has been updated."""
    _, before = config.downloader()
    if before is None or _in_use() == OWN_DOWNLOADER:
        return None
    return before if before == OWN_DOWNLOADER or _whole(before) else None


def use_ytdlp() -> None:
    """As the engine starts, before anything is loaded: a fetched downloader, if one is in
    use, is put where Python looks first. Never stops a start: with anything wrong, the
    engine's own is used."""
    try:
        name = _in_use()
        if name == OWN_DOWNLOADER:
            return
        folder = str(config.downloaders_folder() / name)
        if folder not in sys.path:
            sys.path.insert(0, folder)
            importlib.invalidate_caches()
        log.info("yt-dlp %s, from Update the Downloader", _versions(name)["yt-dlp"])
    except Exception:
        log.exception("The fetched yt-dlp couldn't be looked at; the engine's own is used")


def installed_versions() -> dict[str, str | None]:
    return _versions(_in_use())


def version_before() -> str | None:
    """The version of the downloader Go Back goes to, if there's one (`engine.hello`)."""
    before = _before()
    return _versions(before)["yt-dlp"] if before is not None else None


def update_ytdlp() -> UpdateResult:
    """Fetch the newest yt-dlp and its own part (`YTDLP_PACKAGES`), and nothing else, from
    where pip fetches packages, and have the engine use it from its next start on. With
    none newer than the one in use, nothing changes."""
    in_use = _in_use()
    before = _versions(in_use)
    wanted = _newest()
    if _order(wanted["yt-dlp"]) <= _order(before["yt-dlp"]):
        return UpdateResult(before, before)
    root = config.downloaders_folder()
    folder = fileops.make_downloader_folder(root)
    try:
        pins = [f"{dist}=={version}" if version else dist for dist, version in wanted.items()]
        # `--no-deps`: nothing else comes with it. What else yt-dlp uses (requests, mutagen…)
        # is the engine's, which its tags are written with; and yt-dlp does without what
        # isn't new enough for it. `--only-binary`: ready-made packages only, so nothing
        # is built, and no program of a package's own is run to install it.
        _pip("install", "--target", str(folder), "--no-deps", "--only-binary", ":all:",
             "--no-compile", *pins)  # fmt: skip
        _try(folder, wanted["yt-dlp"])
        fileops.settle_downloader_folder(folder, root=root)
        config.save_downloader(folder.name, in_use)
    except BaseException:
        fileops.forget_downloader_folder(folder, root=root)
        raise
    after = _versions(folder.name)
    log.info("yt-dlp %s → %s", before["yt-dlp"], after["yt-dlp"])
    return UpdateResult(before, after)


def rollback_ytdlp() -> UpdateResult:
    """Go back to the downloader from before the last update, from the engine's next start
    on. Nothing is fetched. There's one step back, not a row of them."""
    before = _before()
    if before is None:
        raise UserError("There's no earlier downloader to go back to: it hasn't been updated.")
    left = installed_versions()
    config.save_downloader(before, None)
    log.info("yt-dlp %s → %s (gone back)", left["yt-dlp"], _versions(before)["yt-dlp"])
    return UpdateResult(left, _versions(before))


def forget_old_ytdlp(now: float | None = None) -> None:
    """Clear the fetched downloaders that aren't used any more, and what came of one that
    was cut off: every one but the one in use, the one before it and the one this engine runs
    on, once it's a day old (one may be arriving). None while the settings, which say which
    those are, can't be read (2026-12-25: the one in use was cleared with the rest)."""
    root = config.downloaders_folder()
    try:
        named = config.downloader(sure=True)
    except ConfigError as exc:
        log.warning("The downloaders that aren't used weren't cleared: %s", exc.message)
        return
    kept = {*named, *(Path(p).name for p in sys.path if Path(p).parent == root)}
    now = time.time() if now is None else now
    if not root.is_dir():
        return
    for folder in sorted(root.iterdir()):
        if folder.name in kept or folder.is_symlink() or not folder.is_dir():
            continue
        if now - folder.stat().st_mtime > OLD_AFTER_S:
            fileops.forget_downloader_folder(folder, root=root)


def _newest() -> dict[str, str | None]:
    """The newest release of yt-dlp there is, and of its own part the version it goes with.
    pip is asked what it would install, and installs nothing. (`--ignore-installed`: asked of
    the internet in any case. Without it, pip with no internet says that the one here is
    good enough, which would be shown as "already the newest".)"""
    answer = _pip("install", "--dry-run", "--quiet", "--report", "-", "--ignore-installed",
                  "--no-deps", "--only-binary", ":all:", "yt-dlp")  # fmt: skip
    try:
        found = json.loads(answer)["install"][0]["metadata"]
        version = str(found["version"])
        needs = [str(one) for one in found.get("requires_dist") or []]
    except (ValueError, LookupError, TypeError, AttributeError) as exc:
        raise UserError(
            "What the newest downloader is couldn't be found out. Nothing was changed."
        ) from exc
    pins = (_EJS_PIN.match(one) for one in needs)
    return {"yt-dlp": version, "yt-dlp-ejs": next((pin[1] for pin in pins if pin), None)}


def _try(folder: Path, version: str | None) -> None:
    """Load the downloader in `folder` with a Python of its own, as the engine would."""
    command = [sys.executable, "-P", "-c", "import sys; from musicorg import youtube; "
               "print(youtube.try_downloader(sys.argv[1]))", str(folder)]  # fmt: skip
    try:
        result = _run(command, TRY_TIMEOUT_S)
        said = result.stdout.strip().splitlines()[-1:] if result.returncode == 0 else []
        why = (result.stderr.strip().splitlines() or ["no details"])[-1]
    except (OSError, subprocess.TimeoutExpired) as exc:
        said, why = [], str(exc)
    if not said or _order(said[0]) != _order(version):
        log.warning("yt-dlp %s couldn't be loaded: %s", version, why)
        raise UserError(
            f"The new downloader ({version}) couldn't be loaded, so it was let go of. The one "
            "you had is still in use."
        )


def _run(command: list[str], timeout_s: float) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        command,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        stdin=subprocess.DEVNULL,
        timeout=timeout_s,
        check=False,
    )


def _pip(*args: str) -> str:
    """Run the engine's own pip, and give what it printed. (It isn't asked whether there's a
    newer pip: that's one more thing fetched.)"""
    command = [sys.executable, "-m", "pip", "--disable-pip-version-check", "--no-input", *args]
    try:
        result = _run(command, PIP_TIMEOUT_S)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise UserError(f"The new downloader couldn't be fetched: {exc}") from exc
    if result.returncode != 0:
        said = (result.stderr or result.stdout).strip()
        log.warning("pip didn't finish (%s):\n%s", " ".join(args), said[-4000:])
        if _NOT_REACHED.search(said):
            raise UserError(
                "The new downloader couldn't be fetched: the internet, or the place it's kept, "
                "couldn't be reached. The one you had is still in use."
            )
        last = (said.splitlines() or ["no details"])[-1]
        raise UserError(
            f"The new downloader couldn't be fetched, and the one you had is still in use. ({last})"
        )
    return result.stdout
