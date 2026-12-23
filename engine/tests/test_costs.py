"""What running the engine costs, said in one line a day (2026-12-23): only numbers."""

from __future__ import annotations

import logging
import os
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest
from test_rpc import opened as opened  # noqa: F401  (fixtures)
from test_rpc import out as out  # noqa: F401
from test_rpc import root as root  # noqa: F401
from test_rpc import server as server  # noqa: F401
from test_sharing import filled as filled  # noqa: F401
from test_sharing import paired
from test_sharing import share as share  # noqa: F401
from test_sharing_video import WATCHING
from test_sharing_wait import answered

from musicorg import addons, config, costs, rpc, sharing, tools
from musicorg.index import open_index


@pytest.fixture(autouse=True)
def nothing_counted_yet() -> None:
    costs.taken()


def said(caplog: pytest.LogCaptureFixture) -> list[logging.LogRecord]:
    return [one for one in caplog.records if one.name == "musicorg.costs"]


def test_the_line_says_what_was_counted_and_starts_again(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level("INFO", logger="musicorg.costs")
    index = tmp_path / "index.sqlite"
    index.write_bytes(b"x" * 1_500_000)
    day = costs.Day()
    day._began -= costs.DAY_S
    for _ in range(3):
        costs.count(costs.SYNCS)
    costs.count(costs.NOTHING_NEW)
    costs.count(costs.WRITES)
    costs.count(costs.WRITTEN, 2_000_000)
    costs.count(costs.QUESTIONS, 7)
    day.say(app=512_000_000, engine=80_000_000, index=index, film_engine=True)
    (line,) = said(caplog)
    words = line.getMessage()
    assert line.levelno == logging.INFO and "Over its limit" not in words
    for part in (
        "in 24 h", "the app 512.0 MB", "the engine 80.0 MB",
        "3 syncs (1 with nothing new to give)", "watching written 1 times (2.0 MB)",
        "7 questions to plugins", "the index 1.5 MB", "the film engine running",
    ):  # fmt: skip
        assert part in words, part
    assert "\n" not in words and str(tmp_path) not in words
    # The next day starts from nothing.
    assert day.so_far() < 60
    day.say(app=None, engine=None, index=tmp_path / "not here", film_engine=False)
    words = said(caplog)[1].getMessage()
    assert "the app not known" in words and "0 syncs" in words and "the index not known" in words
    assert "the film engine resting" in words


def test_the_line_is_a_warning_when_something_is_over_its_limit(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    index = tmp_path / "index.sqlite"
    index.write_bytes(b"x" * 1000)
    day = costs.Day()
    day.say(app=costs.APP_MOST + 1, engine=1, index=index, film_engine=False)
    monkeypatch.setattr(costs, "INDEX_MOST", 999)
    day.say(app=costs.APP_MOST, engine=1, index=index, film_engine=False)
    first, second = said(caplog)
    assert first.levelno == second.levelno == logging.WARNING
    assert first.getMessage().endswith("Over its limit: the app's memory")
    assert second.getMessage().endswith("Over its limit: the index")


def test_syncs_and_what_they_write_are_counted(share: sharing.Share) -> None:  # noqa: F811
    key = paired(share, "iPad")
    revision = sharing.set_watching(config.current_profile(), WATCHING)
    sharing.flush()
    counted = costs.taken()
    assert counted[costs.WRITES] >= 1
    assert counted[costs.WRITTEN] >= config.watching_path().stat().st_size > 0
    for query in ("", f"?unless={revision}"):
        answered(share, key, "/sync/v1/watching" + query)
    counted = costs.taken()
    assert counted[costs.SYNCS] == 2 and counted[costs.NOTHING_NEW] == 1


def test_questions_to_plugins_are_counted(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("MUSICORG_REPLAY_DIR")
    answer = SimpleNamespace(status_code=200, json=lambda: {"metas": []})
    session = SimpleNamespace(get=lambda url, **how: answer)
    monkeypatch.setattr(addons, "_session", lambda: session)
    assert addons._http("https://plugin.example/manifest.json") == {"metas": []}
    assert costs.taken() == {costs.QUESTIONS: 1}


def test_the_engine_says_it_once_a_day_and_as_it_stops(
    opened: rpc.Server,  # noqa: F811
    caplog: pytest.LogCaptureFixture,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    caplog.set_level("INFO", logger="musicorg.costs")
    asked: list[tuple[int, ...]] = []

    def memory(processes: tuple[int, ...]) -> dict[int, int]:
        asked.append(processes)
        return {os.getpid(): 90_000_000, os.getppid(): 300_000_000}

    monkeypatch.setattr(tools, "memory_of", memory)
    assert opened.lib is not None
    with open_index(opened.lib.paths, write=True):
        pass  # it's made
    opened._day._began -= costs.DAY_S - 60
    opened._say_costs()
    assert said(caplog) == [] and asked == []  # not a day yet
    opened._day._began -= 120
    opened._say_costs()
    (line,) = said(caplog)
    words = line.getMessage()
    assert "the app 300.0 MB, the engine 90.0 MB" in words and "the index not" not in words
    opened._say_costs()
    assert len(said(caplog)) == 1
    # Stopping: only after an hour or more, and with nothing asked of macOS.
    opened._day._began -= costs.STOPPING_S + 60
    opened._say_costs()
    assert len(said(caplog)) == 1
    opened.shutdown()
    assert len(said(caplog)) == 2 and len(asked) == 1


@pytest.mark.skipif(sys.platform == "win32", reason="not asked on Windows")
def test_a_process_memory_is_asked_of_the_computer() -> None:
    ended = subprocess.Popen([sys.executable, "-c", ""])
    ended.wait()
    now = tools.memory_of((os.getpid(), ended.pid))  # one that isn't there is left out
    assert list(now) == [os.getpid()] and now[os.getpid()] > 5_000_000
    highest = costs.highest_memory()
    assert highest is not None and highest > 5_000_000


def test_not_being_able_to_ask_is_no_trouble(monkeypatch: pytest.MonkeyPatch) -> None:
    def refused(*args: object, **how: object) -> None:
        raise OSError("no such program")

    monkeypatch.setattr(tools.subprocess, "run", refused)
    assert tools.memory_of((1,)) == {}
