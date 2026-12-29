"""Finding ffmpeg, ffprobe, fpcalc and deno."""

from __future__ import annotations

import contextlib
import os
import threading
import time
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest
from conftest import REQUIRE_TOOLS, FakeTool

from musicorg import tools
from musicorg.config import Config
from musicorg.errors import EXIT_TOOL_MISSING, ToolMissingError

Isolate = Callable[..., None]


# ---- version parsing -------------------------------------------------------------------


@pytest.mark.parametrize(
    ("tool", "output", "expected"),
    [
        (
            "ffmpeg",
            "ffmpeg version 7.1.1 Copyright (c) 2000-2025 the FFmpeg developers\n"
            "built with Apple clang",
            "7.1.1",
        ),
        (
            "ffmpeg",
            "ffmpeg version N-117821-g2a1b3c4d5e-tessus  https://evermeet.cx/ffmpeg/",
            "N-117821-g2a1b3c4d5e-tessus",
        ),
        (
            "ffmpeg",
            "ffmpeg version 2025-01-15-git-4f3c9f2f03-full_build-www.gyan.dev",
            "2025-01-15-git-4f3c9f2f03-full_build-www.gyan.dev",
        ),
        ("ffprobe", "ffprobe version 7.1.1 Copyright (c) 2007-2025", "7.1.1"),
        ("fpcalc", "fpcalc version 1.6.1 (FFmpeg Lavc61.19.100 Lavf61.7.100 SwR5.3.100)", "1.6.1"),
        (
            "deno",
            "deno 2.3.1 (stable, release, x86_64-apple-darwin)\nv8 13.5\ntypescript 5.8",
            "2.3.1",
        ),
        ("deno", "deno 2.5.0+1a2b3c4 (canary, release, aarch64-apple-darwin)", "2.5.0+1a2b3c4"),
        ("deno", "something else entirely", None),
        ("ffmpeg", "", None),
    ],
)
def test_parse_version(tool: str, output: str, expected: str | None) -> None:
    assert tools.parse_version(tool, output) == expected


@pytest.mark.parametrize(
    ("version", "ok"),
    [
        ("1.46.3", False),
        ("2.0.0", False),
        ("2.2.12", False),
        ("2.3.0", True),
        ("2.3.1", True),
        ("2.10.0", True),
        ("3.0.0", True),
        ("garbage", False),
    ],
)
def test_deno_minimum_version(version: str, ok: bool) -> None:
    assert tools.deno_version_ok(version) is ok


# ---- searching -------------------------------------------------------------------------


def test_finds_tool_on_path(fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path) -> None:
    exe = fake_tool(tmp_path / "bin", "ffmpeg", "ffmpeg version 7.1.1 Copyright")
    isolated_path([tmp_path / "bin"])
    info = tools.find("ffmpeg")
    assert info.ok
    assert info.path == exe
    assert info.version == "7.1.1"
    assert info.found_in == "PATH"


def test_fallback_folder_when_not_on_path(
    fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path
) -> None:
    exe = fake_tool(tmp_path / "fallback", "fpcalc", "fpcalc version 1.6.1")
    isolated_path([tmp_path / "empty"], fallback=[tmp_path / "fallback"])
    info = tools.find("fpcalc")
    assert info.ok
    assert info.path == exe
    assert info.found_in == "fallback folder"


def test_path_comes_before_fallback(
    fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path
) -> None:
    on_path = fake_tool(tmp_path / "bin", "fpcalc", "fpcalc version 1.6.1")
    fake_tool(tmp_path / "fallback", "fpcalc", "fpcalc version 1.5.0")
    isolated_path([tmp_path / "bin"], fallback=[tmp_path / "fallback"])
    assert tools.find("fpcalc").path == on_path


def test_config_override_wins(fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path) -> None:
    fake_tool(tmp_path / "bin", "ffmpeg", "ffmpeg version 7.1.1")
    custom = fake_tool(tmp_path / "custom", "ffmpeg", "ffmpeg version 6.0")
    isolated_path([tmp_path / "bin"])
    cfg = Config.load()
    cfg.set_tool_path("ffmpeg", custom)
    info = tools.find("ffmpeg", cfg)
    assert info.path == custom
    assert info.version == "6.0"
    assert info.found_in == "config.json"


def test_config_override_can_be_a_folder(
    fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path
) -> None:
    custom = fake_tool(tmp_path / "custom", "deno", "deno 2.4.0 stable")
    isolated_path([])
    cfg = Config.load()
    cfg.set_tool_path("deno", tmp_path / "custom")
    assert tools.find("deno", cfg).path == custom


def test_bad_override_is_ignored_with_note(
    fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path
) -> None:
    exe = fake_tool(tmp_path / "bin", "ffmpeg", "ffmpeg version 7.1.1")
    isolated_path([tmp_path / "bin"])
    cfg = Config.load()
    cfg.set_tool_path("ffmpeg", tmp_path / "nowhere" / "ffmpeg")
    info = tools.find("ffmpeg", cfg)
    assert info.ok
    assert info.path == exe
    assert info.note is not None and "config.json" in info.note


def test_missing_tool(isolated_path: Isolate, tmp_path: Path) -> None:
    isolated_path([tmp_path / "empty"], fallback=[tmp_path / "also-empty"])
    info = tools.find("fpcalc")
    assert not info.ok
    assert info.path is None
    assert info.problem == "not found"


@pytest.mark.parametrize("version", ["1.46.3", "2.2.12"])
def test_old_deno_counts_as_missing(
    fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path, version: str
) -> None:
    exe = fake_tool(tmp_path / "bin", "deno", f"deno {version} stable")
    isolated_path([tmp_path / "bin"])
    info = tools.find("deno")
    assert not info.ok
    assert info.path == exe
    assert info.version == version
    assert "too old" in (info.problem or "")
    with pytest.raises(ToolMissingError) as err:
        tools.require("deno")
    assert "too old" in err.value.message
    assert err.value.exit_code == EXIT_TOOL_MISSING


def test_new_enough_deno_found_after_old_one(
    fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path
) -> None:
    fake_tool(tmp_path / "bin", "deno", "deno 1.46.3 stable")
    newer = fake_tool(tmp_path / "home-deno", "deno", "deno 2.3.0 stable")
    isolated_path([tmp_path / "bin"], fallback=[tmp_path / "home-deno"])
    info = tools.find("deno")
    assert info.ok
    assert info.path == newer
    assert info.note is not None and "too old" in info.note


def test_deno_without_version_is_unusable(
    fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path
) -> None:
    fake_tool(tmp_path / "bin", "deno", "hello")
    isolated_path([tmp_path / "bin"])
    assert "version" in (tools.find("deno").problem or "")


def test_tool_that_fails_is_unusable(
    fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path
) -> None:
    fake_tool(tmp_path / "bin", "ffprobe", "dyld: Library not loaded", exit_code=3)
    isolated_path([tmp_path / "bin"])
    info = tools.find("ffprobe")
    assert not info.ok
    assert "error code 3" in (info.problem or "")


def test_require_returns_path(fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path) -> None:
    exe = fake_tool(tmp_path / "bin", "fpcalc", "fpcalc version 1.6.1")
    isolated_path([tmp_path / "bin"])
    assert tools.require("fpcalc") == exe


def test_require_explains_missing_tool(isolated_path: Isolate, tmp_path: Path) -> None:
    isolated_path([tmp_path / "empty"])
    with pytest.raises(ToolMissingError) as err:
        tools.require("ffmpeg")
    assert err.value.tool == "ffmpeg"
    assert "isn't installed" in err.value.message
    assert "config.json" in err.value.message


def test_unknown_tool_name_is_a_bug() -> None:
    with pytest.raises(ValueError):
        tools.find("vlc")


# ---- hints and folders -----------------------------------------------------------------


def test_install_hints_mac() -> None:
    assert "brew install ffmpeg" in tools.install_hint("ffmpeg", "darwin")
    assert "brew install ffmpeg" in tools.install_hint("ffprobe", "darwin")
    assert "brew install chromaprint" in tools.install_hint("fpcalc", "darwin")
    deno = tools.install_hint("deno", "darwin")
    assert "brew install deno" in deno and "deno.land/install.sh" in deno


def test_install_hints_windows() -> None:
    assert "winget install ffmpeg" in tools.install_hint("ffmpeg", "win32")
    assert "winget install DenoLand.Deno" in tools.install_hint("deno", "win32")
    fpcalc = tools.install_hint("fpcalc", "win32")
    assert "chromaprint/releases" in fpcalc and "isn't on winget" in fpcalc


def test_fallback_dirs_mac() -> None:
    dirs = tools.fallback_dirs("darwin")
    assert Path("/usr/local/bin") in dirs
    assert Path("/opt/homebrew/bin") in dirs
    assert Path("/opt/local/bin") in dirs
    assert Path.home() / ".deno" / "bin" in dirs


def test_fallback_dirs_windows(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("LOCALAPPDATA", str(Path("C:/Users/me/AppData/Local")))
    monkeypatch.setenv("ProgramData", str(Path("C:/ProgramData")))
    dirs = tools.fallback_dirs("win32")
    assert Path("C:/Users/me/AppData/Local/Microsoft/WinGet/Links") in dirs
    assert Path("C:/ProgramData/chocolatey/bin") in dirs


# ---- the real tools (needed in CI) -----------------------------------------------------


@pytest.mark.parametrize("name", tools.TOOL_NAMES)
def test_real_tool_present(name: str) -> None:
    info = tools.find(name)
    if not info.ok:
        message = tools.missing_message(info)
        if REQUIRE_TOOLS:
            pytest.fail(message)
        pytest.skip(message)
    assert info.path is not None and info.path.exists()
    assert info.version
    if name == "deno":
        assert tools.deno_version_ok(info.version)


@pytest.mark.skipif(os.name == "nt", reason="uses a POSIX file mode")
def test_non_executable_file_is_ignored(isolated_path: Isolate, tmp_path: Path) -> None:
    folder = tmp_path / "bin"
    folder.mkdir()
    (folder / "ffmpeg").write_text("#!/bin/sh\necho 'ffmpeg version 1'\n")
    isolated_path([folder])
    assert tools.find("ffmpeg").path is None


# ---- keep_awake ------------------------------------------------------------------------

REAL_KEEP_AWAKE = tools.keep_awake  # conftest replaces it in every test


class FakeProcess:
    def __init__(self, args: list[str], **kw: object) -> None:
        self.args = args
        self.ended = False

    def terminate(self) -> None:
        self.ended = True

    def wait(self, timeout: float | None = None) -> int:
        return 0


def test_keep_awake_on_a_mac(monkeypatch: pytest.MonkeyPatch) -> None:
    started: list[FakeProcess] = []

    def popen(args: list[str], **kw: object) -> FakeProcess:
        started.append(FakeProcess(args))
        return started[-1]

    monkeypatch.setattr(tools.subprocess, "Popen", popen)
    with REAL_KEEP_AWAKE("darwin"):
        (process,) = started
        assert process.args == ["/usr/bin/caffeinate", "-i", "-w", str(os.getpid())]
        assert not process.ended
    assert process.ended


def test_keep_awake_carries_on_without_caffeinate(monkeypatch: pytest.MonkeyPatch) -> None:
    def popen(args: list[str], **kw: object) -> None:
        raise FileNotFoundError(args[0])

    monkeypatch.setattr(tools.subprocess, "Popen", popen)
    ran = False
    with REAL_KEEP_AWAKE("darwin"):
        ran = True
    assert ran


def test_keep_awake_on_windows(monkeypatch: pytest.MonkeyPatch) -> None:
    import ctypes
    import types

    calls: list[int] = []
    kernel32 = types.SimpleNamespace(SetThreadExecutionState=lambda f: calls.append(f) or 1)
    monkeypatch.setattr(ctypes, "windll", types.SimpleNamespace(kernel32=kernel32), raising=False)
    with REAL_KEEP_AWAKE("win32"):
        assert calls == [0x80000001]
    assert calls == [0x80000001, 0x80000000]


def test_keep_awake_elsewhere_does_nothing(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(tools.subprocess, "Popen", None)
    with REAL_KEEP_AWAKE("linux"):
        pass


# ---- a tool found good is remembered (2026-10-13) ----------------------------------------


def test_a_good_tool_is_asked_its_version_once(
    fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    exe = fake_tool(tmp_path / "bin", "deno", "deno 2.9.7 (stable)")
    isolated_path([tmp_path / "bin"])
    monkeypatch.setattr(tools, "_good", {})
    looked: list[str] = []
    inspect = tools._inspect

    def counting(tool: str, path: Path, found_in: str) -> tools.ToolInfo:
        looked.append(tool)
        return inspect(tool, path, found_in)

    monkeypatch.setattr(tools, "_inspect", counting)
    assert tools.require("deno") == exe
    assert tools.require("deno") == exe
    assert tools.require("deno") == exe
    assert looked == ["deno"]  # every look-up at YouTube used to run it again

    # A copy that's been replaced is looked at afresh, and a bad one isn't remembered.
    fake_tool(tmp_path / "bin", "deno", "deno 1.0.0 (an old one, written over the good one)")
    with pytest.raises(ToolMissingError):
        tools.require("deno")
    with pytest.raises(ToolMissingError):
        tools.require("deno")
    assert looked == ["deno", "deno", "deno"]


def test_a_tool_too_slow_to_start_isnt_said_to_be_missing(tmp_path: Path) -> None:
    slow = tools.ToolInfo(
        name="deno", path=tmp_path / "deno", found_in="fallback folder",
        problem=f"{tools._TOO_SLOW} {tools.VERSION_TIMEOUT_S} seconds",
    )  # fmt: skip
    said = tools.missing_message(slow, "darwin")
    assert "very busy" in said and "Try again in a moment" in said
    # Nothing about installing it: it's installed. (And no word a download's error
    # sorter takes for the network: the install hint's "curl -fsSL" was read as "ssl".)
    assert "install" not in said.lower() and "ssl" not in said.lower()
    broken = tools.ToolInfo(
        name="deno", path=tmp_path / "deno", problem="it stopped with error code 1"
    )
    assert "brew install deno" in tools.missing_message(broken, "darwin")


# ---- a busy Mac makes a song slower, not a failure (2026-11-17) -------------------------


def test_a_slow_first_start_is_waited_for_not_failed() -> None:
    # On the owner's Mac the first start of deno, read from a busy spinning disk, took
    # 20 to 36 seconds; twenty were allowed, and the song failed. Two minutes now.
    assert tools.VERSION_TIMEOUT_S >= 120
    slow = tools.ToolInfo(
        name="deno", path=Path("deno"),
        problem=f"{tools._TOO_SLOW} {tools._how_long(tools.VERSION_TIMEOUT_S)}",
    )  # fmt: skip
    assert "took more than 2 minutes to start" in tools.missing_message(slow, "darwin")
    assert tools._how_long(45) == "45 seconds"


def test_two_asking_at_once_share_one_look(
    fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # A song's sound, its video and its lyrics are asked for within moments: on a busy
    # disk, two starts of deno at once are each slower than one.
    exe = fake_tool(tmp_path / "bin", "deno", "deno 2.9.7 (stable)")
    isolated_path([tmp_path / "bin"])
    monkeypatch.setattr(tools, "_good", {})
    looked: list[str] = []
    inspect = tools._inspect

    def slow(tool: str, path: Path, found_in: str) -> tools.ToolInfo:
        looked.append(tool)
        time.sleep(0.3)  # a slow start: the others arrive while it's under way
        return inspect(tool, path, found_in)

    monkeypatch.setattr(tools, "_inspect", slow)
    found: list[Path] = []
    askers = [threading.Thread(target=lambda: found.append(tools.require("deno"))) for _ in "abc"]
    for asker in askers:
        asker.start()
    for asker in askers:
        asker.join(10)
    assert found == [exe, exe, exe]
    assert looked == ["deno"]


def test_the_engine_looks_ahead_so_the_first_song_doesnt_wait(
    fake_tool: FakeTool, isolated_path: Isolate, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    exe = fake_tool(tmp_path / "bin", "deno", "deno 2.9.7 (stable)")
    isolated_path([tmp_path / "bin"])
    monkeypatch.setattr(tools, "_good", {})
    looked: list[str] = []
    inspect = tools._inspect

    def counting(tool: str, path: Path, found_in: str) -> tools.ToolInfo:
        looked.append(tool)
        return inspect(tool, path, found_in)

    monkeypatch.setattr(tools, "_inspect", counting)
    tools.warm_up(after_s=0)
    _wait_for_warm_up()
    assert looked == ["deno"]
    assert tools.require("deno") == exe  # the song's own look: nothing run again
    assert looked == ["deno"]


def test_a_look_ahead_never_fails_the_engine(
    isolated_path: Isolate, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # No deno at all: the look-ahead says so in the log and stops; the song says it when
    # it's wanted, as before.
    isolated_path([tmp_path / "empty"])
    monkeypatch.setattr(tools, "_good", {})
    tools.warm_up(after_s=0)
    _wait_for_warm_up()
    with pytest.raises(ToolMissingError):
        tools.require("deno")


def _wait_for_warm_up() -> None:
    for thread in threading.enumerate():
        if thread.name == "tools-warm-up":
            thread.join(10)
            assert not thread.is_alive()


class Kept:
    """Stands in for `keep_awake`: how often the computer was kept awake, and let go."""

    def __init__(self) -> None:
        self.kept = self.let_go = 0

    @contextlib.contextmanager
    def __call__(self) -> Iterator[None]:
        self.kept += 1
        try:
            yield
        finally:
            self.let_go += 1


def soon(true: Callable[[], bool]) -> bool:
    until = time.monotonic() + 5
    while not true() and time.monotonic() < until:
        time.sleep(0.005)
    return true()


def test_the_computer_is_kept_awake_while_work_gets_on(monkeypatch: pytest.MonkeyPatch) -> None:
    kept = Kept()
    monkeypatch.setattr(tools, "keep_awake", kept)
    monkeypatch.setattr(tools.AwakeWhile, "LOOK_S", 0.01)
    monkeypatch.setattr(tools.AwakeWhile, "LINGER_S", 0.05)
    working: bool | None = True
    awake = tools.AwakeWhile(lambda: working, "Something is being done")
    assert kept.kept == 0  # nothing until it's told there may be work
    awake.look()
    assert soon(lambda: kept.kept == 1)
    awake.look()  # more work while it's kept awake: once is enough
    time.sleep(0.1)
    assert (kept.kept, kept.let_go) == (1, 0)
    working = False  # there's work, but it isn't getting anywhere: the computer may sleep
    assert soon(lambda: kept.let_go == 1) and awake._thread is not None
    working = True  # and it does again: nobody has to say so
    assert soon(lambda: kept.kept == 2)
    working = None  # all done: let go of, and nothing is left looking
    assert soon(lambda: kept.let_go == 2 and awake._thread is None)
    working = True
    awake.look()
    assert soon(lambda: kept.kept == 3)
    awake.stop()  # the engine stops: at once
    assert kept.let_go == 3
    awake.look()
    time.sleep(0.03)
    assert kept.kept == 3


def test_a_look_that_fails_never_ends_the_keeping_awake_for_good(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """2026-12-24: one failure ended the thread, which was then taken to be running still, so
    a night's downloads were left to a Mac going to sleep until the app was reopened."""
    kept = Kept()
    monkeypatch.setattr(tools, "keep_awake", kept)
    monkeypatch.setattr(tools.AwakeWhile, "LOOK_S", 0.01)
    monkeypatch.setattr(
        tools.AwakeWhile, "LINGER_S", 1.0
    )  # (two looks took a slow Mac longer than 0.05)
    answers: list[bool | None | Exception] = [RuntimeError("one bad look")] * 3
    then: bool | None = True

    def at_work() -> bool | None:
        answer = answers.pop(0) if answers else then
        if isinstance(answer, Exception):
            raise answer
        return answer

    awake = tools.AwakeWhile(at_work, "Something is being done")
    awake.look()
    assert soon(lambda: kept.kept == 1)
    assert caplog.text.count("asked again") == 1  # said once, however often it fails
    answers = [RuntimeError("while it's kept awake")] * 2
    assert soon(lambda: not answers)
    time.sleep(0.02)
    assert (kept.kept, kept.let_go) == (1, 0)  # the work got on again before it was let go of
    then = None
    assert soon(lambda: kept.let_go == 1 and awake._thread is None)

    # The computer refusing to be kept awake is tried again too.
    def refused() -> contextlib.AbstractContextManager[None]:
        monkeypatch.setattr(tools, "keep_awake", kept)
        raise RuntimeError("not now")

    monkeypatch.setattr(tools, "keep_awake", refused)
    then = True
    awake.look()
    assert soon(lambda: kept.kept == 2)
    awake.stop()
