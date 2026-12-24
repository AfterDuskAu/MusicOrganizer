"""`musicorg doctor` output and exit codes."""

from __future__ import annotations

import io
import json
import os
import subprocess
import sys
import time
import zipfile
from collections.abc import Callable, Iterator
from importlib import metadata
from pathlib import Path

import pytest
from conftest import FakeTool

from musicorg import cli, config, doctor, fileops, library, rpc
from musicorg.config import OWN_DOWNLOADER, Config
from musicorg.errors import (
    EXIT_OK,
    EXIT_TOOL_MISSING,
    EXIT_USER_ERROR,
    OutsideLibraryError,
    UserError,
)


def run(capsys: pytest.CaptureFixture[str], *args: str) -> tuple[int, str, str]:
    code = cli.main(list(args))
    out, err = capsys.readouterr()
    return code, out, err


@pytest.fixture
def packages_installed(monkeypatch: pytest.MonkeyPatch) -> None:
    """Pretend yt-dlp, yt-dlp-ejs and ytmusicapi are installed, whatever the real venv has."""
    monkeypatch.setattr(doctor.metadata, "version", lambda dist: "2026.9.1")


def test_all_good(
    capsys: pytest.CaptureFixture[str], all_fake_tools: Path, packages_installed: None
) -> None:
    code, out, err = run(capsys, "doctor")
    assert code == EXIT_OK, out
    assert "✗" not in out
    for line in (
        "✓ Python",
        "✓ ffmpeg: 7.1.1",
        "✓ ffprobe: 7.1.1",
        "✓ fpcalc: 1.6.1",
        "✓ deno: 2.3.1",
        "✓ yt-dlp: 2026.9.1",
        "✓ yt-dlp-ejs",
        "✓ ytmusicapi",
        "✓ Settings file",
        "✓ Config folder",
        "✓ Log folder",
    ):
        assert line in out
    assert "Everything is in place." in out


def test_missing_tool_has_fix_and_exit_code(
    capsys: pytest.CaptureFixture[str],
    fake_tool: FakeTool,
    isolated_path: Callable[..., None],
    tmp_path: Path,
    packages_installed: None,
) -> None:
    folder = tmp_path / "bin"
    fake_tool(folder, "ffmpeg", "ffmpeg version 7.1.1")
    fake_tool(folder, "ffprobe", "ffprobe version 7.1.1")
    fake_tool(folder, "deno", "deno 2.1.0 stable")  # too old
    isolated_path([folder])  # and no fpcalc at all

    code, out, _ = run(capsys, "doctor")
    assert code == EXIT_TOOL_MISSING
    assert "✗ fpcalc: not found" in out
    assert "✗ deno:" in out and "too old" in out
    assert out.count("Fix: ") == 2
    assert "2 problems found" in out


def test_missing_package(
    capsys: pytest.CaptureFixture[str], all_fake_tools: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def version(dist: str) -> str:
        if dist == "yt-dlp-ejs":
            raise metadata.PackageNotFoundError(dist)
        return "1.0"

    monkeypatch.setattr(doctor.metadata, "version", version)
    code, out, _ = run(capsys, "doctor")
    assert code == EXIT_USER_ERROR
    assert "✗ yt-dlp-ejs: not installed" in out
    assert 'pip install -U "yt-dlp[default]"' in out


def test_damaged_config_is_reported_not_fatal(
    capsys: pytest.CaptureFixture[str],
    all_fake_tools: Path,
    app_home: Path,
    packages_installed: None,
) -> None:
    (app_home / "config").mkdir()
    (app_home / "config" / "config.json").write_text("{oops", encoding="utf-8")
    code, out, _ = run(capsys, "doctor")
    assert code == EXIT_USER_ERROR
    assert "✗ Settings file" in out and "damaged" in out
    assert "✓ ffmpeg" in out  # the other checks still ran


def test_unwritable_folders(
    capsys: pytest.CaptureFixture[str],
    all_fake_tools: Path,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    packages_installed: None,
) -> None:
    blocker = tmp_path / "a-file"
    blocker.write_text("not a folder")
    monkeypatch.setenv("MUSICORG_HOME", str(blocker))
    code, out, _ = run(capsys, "doctor")
    assert code == EXIT_USER_ERROR
    assert "✗ Config folder" in out
    assert "✗ Log folder" in out


def test_config_override_used(
    capsys: pytest.CaptureFixture[str],
    all_fake_tools: Path,
    fake_tool: FakeTool,
    tmp_path: Path,
    packages_installed: None,
) -> None:
    from musicorg.config import Config

    custom = fake_tool(tmp_path / "custom", "fpcalc", "fpcalc version 1.5.1")
    cfg = Config.load()
    cfg.set_tool_path("fpcalc", custom)
    cfg.save()
    code, out, _ = run(capsys, "doctor")
    assert code == EXIT_OK
    assert f"✓ fpcalc: 1.5.1  {custom}" in out


def test_json(
    capsys: pytest.CaptureFixture[str], all_fake_tools: Path, packages_installed: None
) -> None:
    code, out, _ = run(capsys, "doctor", "--json")
    assert code == EXIT_OK
    data = json.loads(out)
    assert data["ok"] is True
    names = [c["name"] for c in data["checks"]]
    assert names == [
        "Python",
        "ffmpeg",
        "ffprobe",
        "fpcalc",
        "deno",
        "yt-dlp",
        "yt-dlp-ejs",
        "ytmusicapi",
        "Settings file",
        "Config folder",
        "Log folder",
    ]
    assert all(set(c) == {"kind", "name", "ok", "detail", "fix"} for c in data["checks"])


def test_real_packages_are_installed() -> None:
    """The engine's own dependencies, as installed by pip install -e "engine[dev]"."""
    for dist in ("yt-dlp", "yt-dlp-ejs", "ytmusicapi"):
        assert metadata.version(dist)


# ---- --update-ytdlp and --rollback-ytdlp (step 09a; side by side since 2026-12-24) --------

NEW, NEWER = "2099.1.2", "2099.3.4"  # later than any the engine's own will be


def put(folder: Path, version: str, ejs: str = "0.8.0") -> None:
    """The files of a made-up yt-dlp and its own part, as pip leaves them in a folder."""
    for dist, package, one in (("yt-dlp", "yt_dlp", version), ("yt-dlp-ejs", "yt_dlp_ejs", ejs)):
        info = folder / f"{dist.replace('-', '_')}-{one}.dist-info"
        info.mkdir(parents=True)
        (info / "METADATA").write_text(f"Metadata-Version: 2.1\nName: {dist}\nVersion: {one}\n")
        (folder / package).mkdir()
        (folder / package / "__init__.py").write_text("")


class Pip:
    """Stands in for pip: what it was asked, and the release it has to give."""

    def __init__(self) -> None:
        self.calls: list[tuple[str, ...]] = []
        self.newest = NEW
        self.breaks: BaseException | None = None  # part way through fetching

    def __call__(self, *args: str) -> str:
        self.calls.append(args)
        # Nothing it's ever asked may change the Python the owner's app runs from.
        assert "--dry-run" in args or "--target" in args
        if "--dry-run" in args:
            needs = ["certifi; extra == 'default'", 'yt-dlp-ejs==0.8.0; extra == "default"',
                     "yt-dlp-ejs==0.7.0; extra == 'pin'"]  # fmt: skip
            about = {"name": "yt-dlp", "version": self.newest, "requires_dist": needs}
            return json.dumps({"install": [{"metadata": about}]})
        folder = Path(args[args.index("--target") + 1])
        assert folder.is_dir() and not list(folder.iterdir())  # a new folder, never one in use
        if self.breaks is not None:
            (folder / "yt_dlp").mkdir()
            raise self.breaks
        put(folder, self.newest)
        return ""

    @property
    def fetched(self) -> list[tuple[str, ...]]:
        return [call for call in self.calls if "--dry-run" not in call]


REALLY_TRY = doctor._try


@pytest.fixture
def pip(monkeypatch: pytest.MonkeyPatch) -> Iterator[Pip]:
    fake = Pip()
    monkeypatch.setattr(doctor, "_pip", fake)
    monkeypatch.setattr(doctor, "_try", lambda folder, version: None)
    before = list(sys.path)
    yield fake
    sys.path[:] = before


def folders() -> list[str]:
    root = config.downloaders_folder()
    return sorted(one.name for one in root.iterdir()) if root.is_dir() else []


def own() -> str:
    return metadata.version("yt-dlp")


def test_an_update_goes_beside_the_one_in_use_and_nothing_else_is_fetched(pip: Pip) -> None:
    result = doctor.update_ytdlp()
    assert (result.before["yt-dlp"], result.after["yt-dlp"]) == (own(), NEW)
    [fetched] = pip.fetched
    assert fetched[-2:] == (f"yt-dlp=={NEW}", "yt-dlp-ejs==0.8.0")  # the part it goes with
    assert "--no-deps" in fetched and "-U" not in fetched
    [name] = folders()
    assert config.downloader() == (name, OWN_DOWNLOADER)
    assert doctor.installed_versions() == {"yt-dlp": NEW, "yt-dlp-ejs": "0.8.0"}
    assert doctor.version_before() == own()
    assert metadata.version("yt-dlp") == own()  # this run of the engine goes on with its own


def test_the_engine_takes_it_up_as_it_starts(pip: Pip, capsys: pytest.CaptureFixture[str]) -> None:
    doctor.update_ytdlp()
    assert cli.main(["doctor", "--json"]) in (EXIT_OK, EXIT_TOOL_MISSING)
    checks = {c["name"]: c for c in json.loads(capsys.readouterr().out)["checks"]}
    assert checks["yt-dlp"]["detail"] == NEW
    assert sys.path[0] == str(config.downloaders_folder() / folders()[0])


@pytest.mark.parametrize("breaks", [UserError("no internet"), KeyboardInterrupt()])
def test_one_that_does_not_arrive_changes_nothing(pip: Pip, breaks: BaseException) -> None:
    pip.breaks = breaks
    with pytest.raises(type(breaks)):
        doctor.update_ytdlp()
    assert (config.downloader(), folders()) == ((OWN_DOWNLOADER, None), [])
    assert doctor.installed_versions()["yt-dlp"] == own()


def test_cut_off_half_way_the_one_in_use_is_used_and_the_rest_is_cleared(
    pip: Pip, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The Mac switched off, or the program ended, with half of it here: no line of ours
    runs after it, so nothing is tidied, and the settings never came to name it."""
    doctor.update_ytdlp()
    in_use = config.downloader()
    pip.newest, pip.breaks = NEWER, KeyboardInterrupt()
    with monkeypatch.context() as ended:
        ended.setattr(fileops, "forget_downloader_folder", lambda folder, root: None)
        with pytest.raises(KeyboardInterrupt):
            doctor.update_ytdlp()
    [half] = set(folders()) - {in_use[0]}
    assert config.downloader() == in_use
    assert doctor.installed_versions()["yt-dlp"] == NEW
    doctor.forget_old_ytdlp()
    assert half in folders()  # it may still be arriving
    doctor.forget_old_ytdlp(now=time.time() + 2 * 24 * 3600)
    assert folders() == [in_use[0]]


def test_one_that_cannot_be_loaded_is_let_go_of(pip: Pip, monkeypatch: pytest.MonkeyPatch) -> None:
    # The real one: a Python of its own, asked for what isn't in there.
    monkeypatch.setattr(doctor, "_try", REALLY_TRY)
    with pytest.raises(UserError, match=rf"{NEW}\) couldn't be loaded.*still in use"):
        doctor.update_ytdlp()
    assert (config.downloader(), folders()) == ((OWN_DOWNLOADER, None), [])


def test_the_one_here_loads_the_way_a_new_one_is_tried(tmp_path: Path) -> None:
    """`youtube.try_downloader` itself, on the engine's own yt-dlp put in a folder: so an
    update isn't turned away for a reason of the check's own."""
    here = Path(metadata.distribution("yt-dlp").locate_file("")).resolve()
    for name in ("yt_dlp", "yt_dlp_ejs"):
        try:
            (tmp_path / name).symlink_to(here / name, target_is_directory=True)
        except OSError:
            pytest.skip("this computer makes no links")
    code = (
        "import sys, pathlib; from musicorg import youtube; "
        "pathlib.Path.resolve = lambda self, strict=False: self.absolute(); "
        "print(youtube.try_downloader(sys.argv[1]))"
    )
    ran = subprocess.run(
        [sys.executable, "-c", code, str(tmp_path)], capture_output=True, text=True, timeout=300
    )
    assert ran.returncode == 0, ran.stderr
    assert doctor._order(ran.stdout) == doctor._order(own())


def test_with_nothing_newer_nothing_is_fetched(pip: Pip) -> None:
    pip.newest = own()
    result = doctor.update_ytdlp()
    assert result.before == result.after
    assert (pip.fetched, folders(), doctor.version_before()) == ([], [], None)


def test_going_back_fetches_nothing(pip: Pip) -> None:
    doctor.update_ytdlp()
    pip.newest = NEWER
    doctor.update_ytdlp()
    asked = len(pip.calls)
    result = doctor.rollback_ytdlp()
    assert (result.before["yt-dlp"], result.after["yt-dlp"]) == (NEWER, NEW)
    assert (len(pip.calls), doctor.installed_versions()["yt-dlp"]) == (asked, NEW)
    # One step back, and it says so.
    assert doctor.version_before() is None
    with pytest.raises(UserError, match="no earlier downloader"):
        doctor.rollback_ytdlp()


def test_going_back_to_the_engines_own(pip: Pip) -> None:
    doctor.update_ytdlp()
    assert doctor.rollback_ytdlp().after["yt-dlp"] == own()
    doctor.use_ytdlp()
    assert not any(str(config.downloaders_folder()) in place for place in sys.path)


def test_with_its_folder_gone_or_not_whole_the_engines_own_is_used(pip: Pip) -> None:
    doctor.update_ytdlp()
    folder = config.downloaders_folder() / folders()[0]
    (folder / "yt_dlp_ejs-0.8.0.dist-info" / "METADATA").unlink()
    assert (doctor.installed_versions()["yt-dlp"], doctor.version_before()) == (own(), None)
    fileops.forget_downloader_folder(folder, root=folder.parent)
    doctor.use_ytdlp()
    assert (doctor.installed_versions()["yt-dlp"], str(folder) in sys.path) == (own(), False)


def test_one_older_than_the_engines_own_is_not_used(pip: Pip) -> None:
    """A new version of the engine brought a newer yt-dlp than the one fetched before it."""
    doctor.update_ytdlp()
    old = config.downloaders_folder() / "old"
    put(old, "2020.1.1")
    config.save_downloader("old", OWN_DOWNLOADER)
    assert doctor.installed_versions()["yt-dlp"] == own()


def test_settings_that_say_something_else_mean_the_engines_own() -> None:
    cfg = Config.load()
    for said in ("x", {"in_use": "../../elsewhere"}, {"in_use": 3, "before": ["a"]}, None):
        cfg.data["downloader"] = said
        cfg.save()
        assert config.downloader() == (OWN_DOWNLOADER, None)
        doctor.use_ytdlp()
    config.app_dirs().config.joinpath("config.json").write_text("{ not json")
    doctor.use_ytdlp()  # a start is never stopped by it
    assert doctor.installed_versions()["yt-dlp"] == own()


def test_the_one_this_engine_runs_on_is_never_cleared(pip: Pip) -> None:
    """Updated twice without the engine being started again: it still reads its own."""
    doctor.update_ytdlp()
    doctor.use_ytdlp()
    [running] = folders()
    for pip.newest in (NEWER, "2099.5.6"):
        doctor.update_ytdlp()
    assert running not in config.downloader()
    doctor.forget_old_ytdlp(now=time.time() + 2 * 24 * 3600)
    assert running in folders() and len(folders()) == 3


def test_nothing_is_cleared_while_the_settings_cant_be_read(pip: Pip) -> None:
    """2026-12-25: the settings say which downloader is in use. Not read, the engine's own was
    taken to be, and the one in use was cleared by the next hour's sweep."""
    doctor.update_ytdlp()
    in_use, settings = config.downloader(), config.app_dirs().config / "config.json"
    kept = settings.read_text(encoding="utf-8")
    settings.write_text("{ not json", encoding="utf-8")
    doctor.forget_old_ytdlp(now=time.time() + 2 * 24 * 3600)
    settings.write_text(kept, encoding="utf-8")
    assert config.downloader() == in_use and folders() == [in_use[0]]


def test_only_the_apps_own_downloaders_are_ever_cleared(tmp_path: Path) -> None:
    root = config.downloaders_folder()
    folder = fileops.make_downloader_folder(root)
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    (elsewhere / "song").write_text("mine")
    for wrong in (elsewhere, root, folder / "deeper", root / ".." / "logs"):
        with pytest.raises(OutsideLibraryError):
            fileops.forget_downloader_folder(wrong, root=root)
    if os.name != "nt":
        (root / "link").symlink_to(elsewhere)
        with pytest.raises(OutsideLibraryError):
            fileops.forget_downloader_folder(root / "link", root=root)
        (folder / "link").symlink_to(elsewhere)  # removed with the folder, never followed
    fileops.forget_downloader_folder(folder, root=root)
    assert (elsewhere / "song").read_text() == "mine" and not folder.exists()


def wheel(place: Path, dist: str, version: str, needs: tuple[str, ...] = ()) -> None:
    """A package as pip fetches one, with nothing in it but its name."""
    package = dist.replace("-", "_")
    info = f"{package}-{version}.dist-info"
    lines = ["Metadata-Version: 2.1", f"Name: {dist}", f"Version: {version}"]
    lines += [f"Requires-Dist: {one}" for one in needs] + ["Provides-Extra: default"]
    files = {
        f"{package}/__init__.py": f"__version__ = {version!r}\n",
        f"{info}/METADATA": "\n".join(lines) + "\n",
        f"{info}/WHEEL": "Wheel-Version: 1.0\nGenerator: t\nRoot-Is-Purelib: true\n"
        "Tag: py3-none-any\n",
    }
    files[f"{info}/RECORD"] = "".join(f"{name},,\n" for name in [*files, f"{info}/RECORD"])
    with zipfile.ZipFile(place / f"{package}-{version}-py3-none-any.whl", "w") as z:
        for name, text in files.items():
            z.writestr(name, text)


def test_with_the_real_pip_and_made_up_packages(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """pip itself, kept off the internet (`PIP_NO_INDEX`) with two made-up packages to find:
    that its answer is read right, that the folder is where they go, and that the Python it
    runs in is left as it was."""
    monkeypatch.setenv("PIP_NO_INDEX", "1")
    monkeypatch.setenv("PIP_FIND_LINKS", str(tmp_path))
    monkeypatch.setenv("PIP_CONFIG_FILE", os.devnull)
    monkeypatch.setattr(doctor, "_try", lambda folder, version: None)
    real = doctor._pip

    def kept_out(*args: str) -> str:
        assert "--dry-run" in args or "--target" in args
        return real(*args)

    monkeypatch.setattr(doctor, "_pip", kept_out)
    with pytest.raises(UserError, match="still in use"):
        doctor.update_ytdlp()  # nothing there to find
    assert folders() == []
    wheel(tmp_path, "yt-dlp-ejs", "0.8.0")
    wheel(tmp_path, "yt-dlp-ejs", "0.9.9")
    needs = ("requests>=99; extra == 'default'", "yt-dlp-ejs==0.8.0; extra == 'default'")
    wheel(tmp_path, "yt-dlp", NEW, needs)
    result = doctor.update_ytdlp()
    assert result.after == {"yt-dlp": NEW, "yt-dlp-ejs": "0.8.0"}
    assert metadata.version("yt-dlp") == own() == result.before["yt-dlp"]
    assert (config.downloaders_folder() / folders()[0] / "yt_dlp" / "__init__.py").is_file()


@pytest.mark.parametrize(
    ("said", "words"),
    [
        ("WARNING: Retrying (Retry(total=4)) after connection broken\nERROR: No matching",
         "couldn't be reached"),
        ("ERROR: Could not install packages: [Errno 28] No space left on device", "No space"),
    ],
)  # fmt: skip
def test_why_pip_could_not_is_said_plainly(
    monkeypatch: pytest.MonkeyPatch, said: str, words: str
) -> None:
    failed = subprocess.CompletedProcess([], 1, "", said)
    monkeypatch.setattr(doctor, "_run", lambda command, timeout: failed)
    with pytest.raises(UserError, match=words) as told:
        doctor.update_ytdlp()
    assert "still in use" in told.value.message


def test_it_can_be_fetched_while_a_library_is_open(pip: Pip, lib: library.Library) -> None:
    """The app's engine goes on while a new one is fetched: nothing it uses is touched."""
    doctor.update_ytdlp()
    assert doctor.installed_versions()["yt-dlp"] == NEW


def test_the_engine_says_there_is_one_to_go_back_to(pip: Pip) -> None:
    server = rpc.Server(io.BytesIO(), rpc.Writer(io.BytesIO()))
    assert server.engine_hello({"client": "pytest"})["ytdlp_before"] is None
    doctor.update_ytdlp()
    assert server.engine_hello({"client": "pytest"})["ytdlp_before"] == own()


def test_cli_update(pip: Pip, capsys: pytest.CaptureFixture[str]) -> None:
    assert cli.main(["doctor", "--update-ytdlp", "--json"]) == 0
    said = json.loads(capsys.readouterr().out)
    assert (said["before"]["yt-dlp"], said["after"]["yt-dlp"]) == (own(), NEW)
    assert cli.main(["doctor", "--update-ytdlp"]) == 0
    out = capsys.readouterr().out
    assert f"yt-dlp: {NEW} (unchanged)" in out
    assert "--rollback-ytdlp" in out
    assert cli.main(["doctor", "--rollback-ytdlp"]) == 0
    assert "once it's started again" in capsys.readouterr().out
    assert cli.main(["doctor", "--update-ytdlp", "--rollback-ytdlp"]) == 1
