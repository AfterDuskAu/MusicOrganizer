"""CLAUDE.md's rules that held only because nobody broke them (2026-12-23, the audit's section
4): a search showed them true, and no test would notice if one stopped being so.

- Rule 8, one gate: only `youtube` talks to yt-dlp and ytmusicapi, and only the throttled
  queue downloads a song or a video through it (with the exceptions the rule names, each
  from the owner's click: a web page's video, and a song's sound for its lyrics' timing).
- Rule 3, one writer, for the programs the engine runs: only the modules named here run a
  program at all, and of those only `convert` and `fetch` (ffmpeg, writing the one file
  the rule names for each) and `doctor` (pip, mending the engine's own packages) run one
  that writes a file. The rest only read: ffmpeg writing to its standard output ("-"),
  ffprobe, fpcalc, tmutil, caffeinate, a tool's version.

Like test_write_rules.py, the modules are read with Python's `ast`, not grep. A new module
that downloads or runs a program is named here, with what for, or the test fails.
"""

from __future__ import annotations

import ast
from collections.abc import Iterator
from pathlib import Path

import pytest

import musicorg

PACKAGE_DIR = Path(musicorg.__file__).parent

GATE = "youtube.py"
GATED_LIBRARIES = frozenset({"yt_dlp", "ytmusicapi"})

# youtube's functions that fetch a whole song or video (or its whole sound), and the only
# modules that may call them.
DOWNLOADING = {
    "download_audio": {"queue.py"},  # JobContext.download: a queue job's turn (rule 8)
    "download_video": {"queue.py"},  # a saved video, the same way
    "download_page_video": {"fetch.py"},  # the URL page's video, from the owner's click
    "fetch_audio": {"videolyrics.py"},  # a song's sound to time its lyrics, counted as a download
}
# youtube's functions named like those that fetch nothing themselves.
NOT_DOWNLOADING = frozenset({"download_options", "download_problem"})

# Modules that run another program, and what for.
RUNS_PROGRAMS = {
    "tools.py": "a tool's version; caffeinate, which keeps the Mac awake",
    "tags.py": "ffprobe and ffmpeg reading a file (its details, its sound's hash and reach)",
    "fingerprint.py": "fpcalc reading a file, or sound held in memory",
    "library.py": "tmutil, asking whether there's a Time Machine disk",
    "musicapp.py": "osascript, asking the Music app what's in its playlists (it only reads)",
    "doctor.py": "pip, putting the engine's own packages right (`musicorg doctor`)",
    "convert.py": "ffprobe; and ffmpeg writing a kept film's converted copy (rule 3)",
    "fetch.py": "ffprobe; and ffmpeg joining a film's parts in fetched/ (rule 3)",
}
WRITES_WITH_PROGRAMS = frozenset({"convert.py", "fetch.py", "doctor.py"})

PROGRAM_MODULES = frozenset({"subprocess", "pty"})
PROGRAM_CALLS = frozenset(
    {"system", "popen", "execv", "execve", "execvp", "execl", "execlp", "spawnv", "spawnl",
     "posix_spawn", "posix_spawnp", "startfile", "create_subprocess_exec",
     "create_subprocess_shell"}
)  # fmt: skip


def modules() -> Iterator[tuple[str, ast.Module]]:
    for path in sorted(PACKAGE_DIR.glob("*.py")):
        yield path.name, ast.parse(path.read_text(encoding="utf-8"), filename=str(path))


def imported(tree: ast.Module) -> set[str]:
    """The top-level names of everything a module imports, wherever in it."""
    found: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            found.update(alias.name.split(".")[0] for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.module and not node.level:
            found.add(node.module.split(".")[0])
    return found


def youtube_names_used(tree: ast.Module) -> set[str]:
    """`youtube.<name>`, and names taken by `from musicorg.youtube import <name>`."""
    found: set[str] = set()
    for node in ast.walk(tree):
        if (
            isinstance(node, ast.Attribute)
            and isinstance(node.value, ast.Name)
            and node.value.id == "youtube"
        ):
            found.add(node.attr)
        elif isinstance(node, ast.ImportFrom) and node.module == "musicorg.youtube":
            found.update(alias.name for alias in node.names)
    return found


def runs_a_program(tree: ast.Module) -> bool:
    if imported(tree) & PROGRAM_MODULES:
        return True
    return any(
        isinstance(node, ast.Attribute) and node.attr in PROGRAM_CALLS for node in ast.walk(tree)
    )


def ffmpeg_commands(tree: ast.Module) -> Iterator[ast.List]:
    """List literals that start a command with ffmpeg (`tools.require("ffmpeg")` and the like)."""
    for node in ast.walk(tree):
        if isinstance(node, ast.List) and node.elts:
            first = node.elts[0]
            if any(
                isinstance(part, ast.Constant) and part.value == "ffmpeg"
                for part in ast.walk(first)
            ):
                yield node


# ---- rule 8 ------------------------------------------------------------------------------


def test_only_youtube_talks_to_yt_dlp_and_ytmusicapi() -> None:
    talking = {name: sorted(imported(tree) & GATED_LIBRARIES) for name, tree in modules()}
    assert {name: libs for name, libs in talking.items() if libs and name != GATE} == {}
    assert talking[GATE] == sorted(GATED_LIBRARIES)


def test_only_the_queue_downloads() -> None:
    callers: dict[str, set[str]] = {}
    for name, tree in modules():
        if name == GATE:
            continue
        for used in youtube_names_used(tree) & set(DOWNLOADING):
            callers.setdefault(used, set()).add(name)
    assert {f: who - DOWNLOADING[f] for f, who in callers.items() if who - DOWNLOADING[f]} == {}


def test_every_way_youtube_downloads_is_named_here() -> None:
    (tree,) = [tree for name, tree in modules() if name == GATE]
    defined = {node.name for node in tree.body if isinstance(node, ast.FunctionDef)}
    assert set(DOWNLOADING) <= defined  # renamed: rename it here too
    named_so = {name for name in defined if name.startswith(("download_", "fetch_audio"))}
    assert named_so - set(DOWNLOADING) - NOT_DOWNLOADING == set()


# ---- rule 3, the programs the engine runs ------------------------------------------------


def test_only_named_modules_run_programs() -> None:
    running = {name for name, tree in modules() if runs_a_program(tree)}
    assert running - set(RUNS_PROGRAMS) == set()  # a new one: name it, and what for
    assert set(RUNS_PROGRAMS) - running == set()  # one that stopped: take it off


@pytest.mark.parametrize("module", sorted(set(RUNS_PROGRAMS) - WRITES_WITH_PROGRAMS))
def test_the_rest_run_only_programs_that_read(module: str) -> None:
    """No ffmpeg asked to overwrite a file ("-y"), and every ffmpeg command writes to its own
    output ("-"), never to a file."""
    tree = ast.parse((PACKAGE_DIR / module).read_text(encoding="utf-8"))
    overwrites = [
        n.lineno for n in ast.walk(tree) if isinstance(n, ast.Constant) and n.value == "-y"
    ]
    assert overwrites == []
    for command in ffmpeg_commands(tree):
        last = command.elts[-1]
        assert isinstance(last, ast.Constant) and (
            last.value == "-" or str(last.value).startswith("pipe:")
        ), f"{module}:{command.lineno}: ffmpeg writing somewhere other than its own output"


def test_the_writers_are_seen_writing() -> None:
    """The check above would pass on nothing at all: it does see the ffmpeg that writes."""
    for module in ("convert.py", "fetch.py"):
        tree = ast.parse((PACKAGE_DIR / module).read_text(encoding="utf-8"))
        assert any(
            not (isinstance(c.elts[-1], ast.Constant) and c.elts[-1].value == "-")
            for c in ffmpeg_commands(tree)
        ), module
