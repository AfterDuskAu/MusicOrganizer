"""rpc (step 11): the JSON-RPC server for the app. In-process tests check every method's
shape and every error code; subprocess tests drive `musicorg serve` itself: the
handshake, shutdown on EOF with the lock released, and a stdout that nothing else can
write to."""

from __future__ import annotations

import ast
import contextlib
import io
import json
import os
import shutil
import signal
import sqlite3
import subprocess
import sys
import threading
import time
from collections.abc import Iterator
from contextlib import contextmanager
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

import pytest
from conftest import require_tool
from index_support import add_candidates, add_item, add_source, candidate

from musicorg import (
    addons,
    browse,
    config,
    fileops,
    library,
    lyrics,
    queue,
    rpc,
    scan,
    sharing,
    tools,
    youtube,
)
from musicorg.errors import OfflineError
from musicorg.index import Index, open_index, open_queue

ENGINE = Path(__file__).resolve().parents[1]
MODULES = ENGINE / "musicorg"


class Capture(io.RawIOBase):
    """A thread-safe byte sink that remembers every line written."""

    def __init__(self) -> None:
        self.data = bytearray()
        self.lock = threading.Lock()

    def writable(self) -> bool:
        return True

    def write(self, b: Any) -> int:
        with self.lock:
            self.data += bytes(b)
        return len(b)

    def lines(self) -> list[dict[str, Any]]:
        with self.lock:
            text = self.data.decode("utf-8")
        return [json.loads(line) for line in text.splitlines()]

    def notes(self, method: str) -> list[dict[str, Any]]:
        return [m["params"] for m in self.lines() if m.get("method") == method]


@pytest.fixture
def out() -> Capture:
    return Capture()


@pytest.fixture
def server(out: Capture) -> Iterator[rpc.Server]:
    srv = rpc.Server(io.BytesIO(), rpc.Writer(out))  # type: ignore[arg-type]
    yield srv
    srv.shutdown()


def call(srv: rpc.Server, method: str, **params: Any) -> dict[str, Any]:
    reply = srv.handle({"jsonrpc": "2.0", "id": 7, "method": method, "params": params})
    assert reply is not None and reply["id"] == 7
    return reply


def result(srv: rpc.Server, method: str, **params: Any) -> Any:
    reply = call(srv, method, **params)
    assert "error" not in reply, reply
    return reply["result"]


def code(srv: rpc.Server, method: str, **params: Any) -> int:
    reply = call(srv, method, **params)
    assert "error" in reply, reply
    assert isinstance(reply["error"]["message"], str) and reply["error"]["message"]
    return reply["error"]["code"]


def wait_job(srv: rpc.Server) -> None:
    assert srv._job is not None
    srv._job.thread.join(60)
    assert not srv._job.thread.is_alive()


def wait_queue(srv: rpc.Server) -> None:
    if srv._queue_thread is not None:
        srv._queue_thread.join(60)


@pytest.fixture
def root(tmp_path: Path) -> Path:
    folder = tmp_path / "Library"
    library.init(folder)
    return folder


@pytest.fixture
def opened(server: rpc.Server, root: Path) -> rpc.Server:
    result(server, "engine.hello", client="pytest", client_version="1")
    assert result(server, "library.open", root=str(root)) == {"status": "open"}
    wait_queue(server)
    return server


# ---- the handshake and errors -----------------------------------------------------------


def test_hello_comes_first(server: rpc.Server) -> None:
    assert code(server, "library.status") == rpc.INVALID_REQUEST
    hello = result(server, "engine.hello", client="mac-app", client_version="0.2.0")
    assert set(hello) == {"engine_version", "schema_version", "ytdlp_version", "ytdlp_before",
                          "ytmusicapi_version", "capabilities"}  # fmt: skip
    assert "review.decide" in hello["capabilities"]
    assert hello["ytdlp_version"] and hello["ytmusicapi_version"]


def test_protocol_errors(server: rpc.Server, out: Capture) -> None:
    server.handle_line(b"not json\n")
    server.handle_line(b'[{"jsonrpc": "2.0", "id": 1, "method": "engine.hello"}]\n')
    server.handle_line(b'{"id": 2, "method": "engine.hello"}\n')  # no "jsonrpc": "2.0"
    assert [m["error"]["code"] for m in out.lines()] == [
        rpc.PARSE_ERROR, rpc.INVALID_REQUEST, rpc.INVALID_REQUEST,
    ]  # fmt: skip
    result(server, "engine.hello", client="x")
    assert code(server, "no.such.method") == rpc.METHOD_NOT_FOUND
    assert code(server, "library.open", root=5) == rpc.INVALID_PARAMS
    assert code(server, "library.open") == rpc.INVALID_PARAMS
    assert code(server, "library.status") == rpc.USER_ERROR  # no library yet
    # A notification from the app (no id) gets no reply, even an error.
    assert server.handle({"jsonrpc": "2.0", "method": "no.such.method"}) is None


def test_a_slow_request_is_logged_by_its_name_alone(
    server: rpc.Server, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """2026-12-09: which request an opening's time went on, never what it was asked."""
    result(server, "engine.hello", client="pytest")
    seen: list[str] = []
    monkeypatch.setitem(server.methods, "library.status", lambda params: seen.append("ran") or {})
    clock = iter([100.0, 100.2, 200.0, 203.5])
    with monkeypatch.context() as timed, caplog.at_level("INFO", logger="musicorg.rpc"):
        timed.setattr(rpc.time, "monotonic", lambda: next(clock))
        result(server, "library.status", secret="a song's name")  # 0.2 s: not logged
        result(server, "library.status", secret="a song's name")  # 3.5 s: logged
    said = [r.getMessage() for r in caplog.records if "took" in r.getMessage()]
    assert said == ["rpc: library.status took 3.5 s"]
    assert "song" not in caplog.text and seen == ["ran", "ran"]


def test_the_queues_requests_have_a_lane_of_their_own(
    server: rpc.Server, out: Capture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23: the app asks how the queue stands every minute, and on the busy disk that
    held up the main line for up to 20 s. Now it waits for nothing on the main line, nor the
    main line for it; and a download taken off the list is answered after a list asked for
    before it, never before (the row came back for a moment)."""
    result(server, "engine.hello", client="pytest")
    let_go, order = threading.Event(), []
    assert set(rpc.QUEUE_LANE) == {"queue.status", "queue.downloads", "queue.tally",
                                   "queue.copied", "queue.dismiss", "queue.retry"}  # fmt: skip
    for method in rpc.QUEUE_LANE:
        said = lambda _, method=method: let_go.wait(10) and order.append(method) or {}  # noqa: E731
        monkeypatch.setitem(server.methods, method, said)
    monkeypatch.setitem(server.methods, "engine.ping", lambda _: {"pong": True})
    asked = ("queue.downloads", "queue.dismiss", "queue.status", "engine.ping")
    for number, method in enumerate(asked, start=1):
        line = {"jsonrpc": "2.0", "id": number, "method": method, "params": {}}
        server.handle_line(json.dumps(line).encode() + b"\n")
    until = time.monotonic() + 5
    while not [m for m in out.lines() if m.get("id") == 4]:
        assert time.monotonic() < until, out.lines()
        time.sleep(0.01)
    assert [m["id"] for m in out.lines() if m.get("id") in (1, 2, 3, 4)] == [4]
    let_go.set()
    until = time.monotonic() + 10
    while len([m for m in out.lines() if m.get("id") in (1, 2, 3)]) < 3:
        assert time.monotonic() < until, out.lines()
        time.sleep(0.01)
    assert [m["id"] for m in out.lines() if m.get("id") in (1, 2, 3, 4)] == [4, 1, 2, 3]
    assert order == ["queue.downloads", "queue.dismiss", "queue.status"]


def test_making_and_applying_a_plan_holds_up_nothing_else(
    server: rpc.Server, out: Capture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-24: Download looked its song up on the main line, and Find Missing Lyrics
    read every song on it: hearts, plays and the playing song's lyrics waited behind them.
    The rest of the plans are made at once, and stay on it. Plans are applied one after
    another, so one asked for twice at once is still taken once."""
    result(server, "engine.hello", client="pytest")
    let_go, order = threading.Event(), []

    def slow(params: dict[str, Any]) -> dict[str, Any]:
        order.append(params.get("kind") or params["plan_id"])
        let_go.wait(10)
        order.append("done")
        return {}

    monkeypatch.setitem(server.methods, "plan.create", slow)
    monkeypatch.setitem(server.methods, "plan.apply", slow)
    monkeypatch.setitem(server.methods, "engine.ping", lambda _: {"pong": True})
    asked: list[tuple[str, dict[str, Any]]] = [
        ("plan.create", {"kind": "download"}), ("plan.create", {"kind": "lyrics"}),
        ("plan.create", {"kind": "artwork"}), ("plan.apply", {"plan_id": "first"}),
        ("plan.apply", {"plan_id": "second"}), ("engine.ping", {}),
    ]  # fmt: skip
    for number, (method, params) in enumerate(asked, start=1):
        line = {"jsonrpc": "2.0", "id": number, "method": method, "params": params}
        server.handle_line(json.dumps(line).encode() + b"\n")
    until = time.monotonic() + 5
    while not [m for m in out.lines() if m.get("id") == 6] or len(order) < 4:
        assert time.monotonic() < until, out.lines()
        time.sleep(0.01)
    assert set(order) == {"download", "lyrics", "artwork", "first"}  # "second" waits its turn
    assert [m["id"] for m in out.lines() if m.get("id") in range(1, 7)] == [6]
    let_go.set()
    until = time.monotonic() + 10
    while len([m for m in out.lines() if m.get("id") in range(1, 6)]) < 5:
        assert time.monotonic() < until, out.lines()
        time.sleep(0.01)
    assert order.index("second") > order.index("done")
    for kind in ("edit", "remove", "share", "adopt", None, ["download"]):
        message = {"method": "plan.create", "params": {"kind": kind}}
        assert not rpc._answered_aside(message), kind


def test_the_index_is_tidied_only_while_the_engine_is_quiet(
    opened: rpc.Server, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23: LRCLIB's answers kept before are slimmed and compressed, and those past
    their time let go, by a thread of the engine's that waits for nothing else to be doing.
    Each time it opens the index it writes its log back before closing it, and with nothing
    due it doesn't open it at all."""
    for name, value in (("CARE_START_S", 0.0), ("CARE_QUIET_S", 0.3), ("CARE_PAUSE_S", 0.0),
                        ("CARE_EVERY_S", 60.0)):  # fmt: skip
        monkeypatch.setattr(rpc, name, value)
    events: list[str] = []
    real_open, real_write_back = rpc.open_index, Index.write_back
    real_wait = opened.stopping.wait
    care = threading.Thread(target=opened._care_for_index, daemon=True)

    @contextmanager
    def watched_open(*args: Any, **kwargs: Any) -> Iterator[Any]:
        if threading.current_thread() is not care:
            with real_open(*args, **kwargs) as index:
                yield index
            return
        events.append("open")
        with real_open(*args, **kwargs) as index:
            yield index
        events.append("close")

    def watched_write_back(self: Index) -> None:
        if threading.current_thread() is care:
            events.append("write back")
        real_write_back(self)

    def watched_wait(timeout: float | None = None) -> bool:
        if threading.current_thread() is care and timeout == rpc.CARE_EVERY_S / 60:
            events.append("idle")  # nothing due: it waits without opening the index
        return real_wait(timeout)

    monkeypatch.setattr(rpc, "open_index", watched_open)
    monkeypatch.setattr(Index, "write_back", watched_write_back)
    monkeypatch.setattr(opened.stopping, "wait", watched_wait)
    old = (datetime.now(UTC) - timedelta(days=40)).strftime("%Y-%m-%dT%H:%M:%SZ")
    recent = (datetime.now(UTC) - timedelta(days=2)).strftime("%Y-%m-%dT%H:%M:%SZ")
    record = {"id": 1, "trackName": "T", "lyricsfile": "x" * 2000}
    paths = opened._library().paths
    with open_index(paths, write=True) as index, index.transaction() as conn:
        rows = [(f"lrclib get {n}", recent, json.dumps({"body": record})) for n in range(30)]
        rows += [("album gone", old, "[]"), ("heard 1 kept", old, '{"synced": null}')]
        rows += [("heard 1 Song.mp3 1 2", old, '{"synced": "[00:01.00]a"}')]
        conn.executemany(
            "INSERT INTO search_cache (query_key, fetched_at, response_json) VALUES (?, ?, ?)",
            rows,
        )
        conn.execute(
            "INSERT INTO library_tracks (rel_path, musicorg_id, size, mtime_ns, duration_s, "
            "details_json) VALUES ('Music/A/Song.mp3', 'one', 1, 2, 9.0, '{\"format\": \"mp3\"}')"
        )

    def packed() -> int:
        with open_index(paths, write=False) as reader:
            assert reader.conn is not None
            return int(reader.conn.execute(
                "SELECT COUNT(*) FROM search_cache WHERE response_z IS NOT NULL"
            ).fetchone()[0])  # fmt: skip

    with opened._answering_lock:
        opened._answering = 1  # a request being answered: nothing is done
    care.start()
    time.sleep(1.0)
    assert packed() == 0 and events == []
    with opened._answering_lock:
        opened._answering = 0
        opened._answered_at = time.monotonic()
    # Not looked at meanwhile: a look would make the tidying give way (on a loaded Mac, over
    # and over). Pruned, repacked, and whether it's worth a VACUUM looked at, then nothing due.
    until = time.monotonic() + 120
    while "idle" not in events:
        assert time.monotonic() < until, events
        time.sleep(0.05)
    assert packed() == 30
    with open_index(paths, write=False) as reader:
        assert reader.cached_search("album gone", max_age_days=100) is None
        assert reader.cached_search("heard 1 kept", max_age_days=100) == {"synced": None}
        assert reader.cached_search("heard 2 one 9 mp3", max_age_days=100) == {
            "synced": "[00:01.00]a"
        }
        body = reader.cached_search("lrclib get 3", max_age_days=10)["body"]
    assert body == {"id": 1, "trackName": "T"}
    worked = events[: events.index("idle")]
    assert len(worked) >= 3 * 4 and worked == ["open", "write back", "close"] * (len(worked) // 3)
    until = time.monotonic() + 30
    while events.count("idle") < 3:
        assert time.monotonic() < until, events
        time.sleep(0.05)
    assert events[len(worked) :] == ["idle"] * (len(events) - len(worked))  # never opened
    opened.stopping.set()
    care.join(10)
    assert not care.is_alive()


def test_work_given_as_the_queue_ends_isnt_left_waiting(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23 (the audit): between a run finding the queue empty and its thread's end, new
    work found the thread alive and went unrun until something else started the queue (a
    Delete of several downloads, one batch a song, could meet it, and the app said it didn't
    work). Now the worker is told, and goes round again."""
    calls: list[Any] = []
    ending, go_on = threading.Event(), threading.Event()

    def run(lib: Any, **kwargs: Any) -> queue.RunResult:
        calls.append(kwargs.get("wake"))
        if len(calls) == 1:
            ending.set()  # "the queue is empty", and the thread not yet ended
            go_on.wait(10)
        return queue.RunResult("empty", "The queue is empty.")

    monkeypatch.setattr(queue, "run", run)
    opened.start_queue()
    assert ending.wait(10)
    opened.start_queue()  # new work, given then
    go_on.set()
    until = time.monotonic() + 10
    while len(calls) < 2:
        assert time.monotonic() < until, calls
        time.sleep(0.01)
    wait_queue(opened)
    assert len(calls) == 2


def test_a_worker_that_stops_on_a_problem_says_so_and_starts_again(
    opened: rpc.Server, out: Capture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23 (the audit): a worker that stopped on an error (a locked database, a full
    disk) said so only in the log, and a download stayed "Downloading…" until the app was
    reopened. Now `queue.state` says so, and it's started again a minute later."""
    monkeypatch.setattr(rpc, "WORKER_RESTART_S", 0.05)
    monkeypatch.setattr(rpc, "RESUME_LEAST_S", 0.01)
    monkeypatch.setattr(rpc, "RESUME_CHECK_S", 0.01)
    calls: list[int] = []

    def run(lib: Any, **kwargs: Any) -> queue.RunResult:
        calls.append(1)
        if len(calls) <= 2:
            raise sqlite3.OperationalError("database is locked")
        return queue.RunResult("empty", "The queue is empty.")

    monkeypatch.setattr(queue, "run", run)
    opened.start_queue()
    until = time.monotonic() + 10
    while len(calls) < 3 or (opened._queue_thread and opened._queue_thread.is_alive()):
        assert time.monotonic() < until, calls
        time.sleep(0.01)
    held = [n for n in out.notes("queue.state") if n["state"] == "held"]
    assert held and "database is locked" in held[0]["reason"] and held[0]["resume_at"]
    assert "start again by themselves" in held[0]["reason"]
    states = [n["state"] for n in out.notes("queue.state")]
    assert states[states.index("held") + 1] != "held"  # started again: not held while it runs
    assert result(opened, "queue.status")["state"] == "idle"  # forgotten once a run ends well


def test_a_queue_file_that_cant_be_read_holds_the_worker_and_says_so(
    opened: rpc.Server, out: Capture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23 (a second reading): the worker said how the queue stood before its run,
    outside what catches a stop, so a queue file that couldn't be read ended the worker
    with nothing said and no restart."""
    monkeypatch.setattr(rpc, "WORKER_RESTART_S", 0.05)
    monkeypatch.setattr(rpc, "RESUME_LEAST_S", 0.01)
    monkeypatch.setattr(rpc, "RESUME_CHECK_S", 0.01)
    real = queue.status
    broken = [2]  # its first two readings fail

    def status(*args: Any, **kwargs: Any) -> dict[str, Any]:
        if broken[0] > 0:
            broken[0] -= 1
            raise sqlite3.DatabaseError("file is not a database")
        return real(*args, **kwargs)

    calls: list[int] = []

    def run(lib: Any, **kwargs: Any) -> queue.RunResult:
        calls.append(1)
        return queue.RunResult("empty", "The queue is empty.")

    monkeypatch.setattr(queue, "status", status)
    monkeypatch.setattr(queue, "run", run)
    opened.start_queue()
    until = time.monotonic() + 10
    while not calls or (opened._queue_thread and opened._queue_thread.is_alive()):
        assert time.monotonic() < until, (calls, out.notes("queue.state"))
        time.sleep(0.01)
    held = [n for n in out.notes("queue.state") if n["state"] == "held"]
    assert held and "file is not a database" in held[0]["reason"] and held[0]["resume_at"]
    assert calls == [1]  # started again, and ran
    assert result(opened, "queue.status")["state"] == "idle"


def test_a_worker_that_keeps_stopping_is_left_stopped_after_five(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(rpc, "WORKER_RESTART_S", 0.02)
    monkeypatch.setattr(rpc, "RESUME_LEAST_S", 0.01)
    monkeypatch.setattr(rpc, "RESUME_CHECK_S", 0.01)
    calls: list[int] = []

    def run(lib: Any, **kwargs: Any) -> queue.RunResult:
        calls.append(1)
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(queue, "run", run)
    opened.start_queue()
    until = time.monotonic() + 10
    while len(calls) < 1 + rpc.WORKER_RESTARTS:
        assert time.monotonic() < until, calls
        time.sleep(0.01)
    time.sleep(0.3)  # long enough for a sixth start, were there one
    assert len(calls) == 1 + rpc.WORKER_RESTARTS
    said = result(opened, "queue.status")
    assert said["state"] == "held" and said["resume_at"] is None and said["time_left_s"] is None
    assert "6 times in a row" in said["reason"] and "No space left" in said["reason"]
    result(opened, "queue.resume")  # the owner's word: it's tried again, and five more after
    until = time.monotonic() + 10
    while len(calls) < 2 * (1 + rpc.WORKER_RESTARTS):
        assert time.monotonic() < until, calls
        time.sleep(0.01)


def test_no_internet_is_said_plainly_and_isnt_a_pause() -> None:
    """2026-12-23: not -32004 with a time to wait: the app shows the words, and asks again."""
    said = rpc.error_for(OfflineError())
    assert said.code == rpc.USER_ERROR and "internet can't be reached" in said.message


def test_quiet_means_no_request_no_job_and_no_download(opened: rpc.Server) -> None:
    opened._answered_at = time.monotonic() - 100
    assert opened._quiet_for(30)
    result(opened, "engine.hello", client="pytest")
    assert not opened._quiet_for(30)
    opened._answered_at = time.monotonic() - 100
    busy = threading.Event()
    opened._queue_thread = threading.Thread(target=busy.wait, daemon=True)
    opened._queue_thread.start()
    assert not opened._quiet_for(30)
    busy.set()
    opened._queue_thread.join(5)
    assert opened._quiet_for(30)


def test_the_watching_has_a_lane_of_its_own(
    server: rpc.Server, out: Capture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-17: a watching.set that takes a minute (the busy disk) never holds up the app's
    other requests, a film's among them, and the watching's own are answered in the order they
    came, one at a time."""
    result(server, "engine.hello", client="pytest")
    let_go = threading.Event()
    order: list[str] = []

    def slow_set(params: dict[str, Any]) -> dict[str, Any]:
        let_go.wait(10)
        order.append(params["profile"])
        return {"revision": params["profile"]}

    monkeypatch.setitem(server.methods, "watching.set", slow_set)
    sent = lambda _: order.append("sent") or {"sent": []}  # noqa: E731
    monkeypatch.setitem(server.methods, "watching.sent", sent)
    monkeypatch.setitem(server.methods, "torrent.status", lambda _: {"state": "playing"})
    asked = [("watching.set", {"profile": "p_one"}), ("watching.set", {"profile": "p_two"}),
             ("watching.sent", {}), ("torrent.status", {})]  # fmt: skip
    for number, (method, params) in enumerate(asked, start=1):
        line = {"jsonrpc": "2.0", "id": number, "method": method, "params": params}
        server.handle_line(json.dumps(line).encode() + b"\n")
    # The film's request is answered (on its own lane) while the first watching.set is still at
    # work.
    until = time.monotonic() + 5
    while not [m for m in out.lines() if m.get("id") in (1, 2, 3, 4)]:
        assert time.monotonic() < until, out.lines()
        time.sleep(0.01)
    assert [m["id"] for m in out.lines() if "id" in m and m["id"] in (1, 2, 3, 4)] == [4]
    assert order == []
    let_go.set()
    until = time.monotonic() + 10
    while len([m for m in out.lines() if m.get("id") in (1, 2, 3)]) < 3:
        assert time.monotonic() < until, out.lines()
        time.sleep(0.01)
    assert order == ["p_one", "p_two", "sent"]
    assert [m["id"] for m in out.lines() if m.get("id") in (1, 2, 3, 4)] == [4, 1, 2, 3]


def test_a_film_never_waits_behind_the_main_line(
    server: rpc.Server, out: Capture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-21: Play, and how the film is doing, waited behind the list of songs or the
    queue's count, up to 43 s that day. They're answered meanwhile, in the order they came."""
    result(server, "engine.hello", client="pytest")
    let_go, order = threading.Event(), []
    monkeypatch.setitem(
        server.methods, "library.tracks", lambda _: let_go.wait(10) and {"tracks": []}
    )
    for method in rpc.FILM_LANE:
        said = lambda _, method=method: order.append(method) or {}  # noqa: E731
        monkeypatch.setitem(server.methods, method, said)

    def send(number: int, method: str) -> None:
        line = {"jsonrpc": "2.0", "id": number, "method": method, "params": {}}
        server.handle_line(json.dumps(line).encode() + b"\n")

    def answered() -> list[int]:
        return [m["id"] for m in out.lines() if m.get("id") in range(50, 60)]

    # The main line is held by the list of songs; the films' come after it.
    films = ["torrent.play", "torrent.status", "torrent.keep", "torrent.stop_keeping",
             "torrent.stop"]  # fmt: skip
    held = threading.Thread(target=send, args=(50, "library.tracks"), daemon=True)
    held.start()
    for number, method in enumerate(films, start=51):
        send(number, method)
    until = time.monotonic() + 5
    while len(answered()) < 5:
        assert time.monotonic() < until, out.lines()
        time.sleep(0.01)
    assert answered() == [51, 52, 53, 54, 55] and order == films
    let_go.set()
    held.join(5)
    assert answered()[-1] == 50


@pytest.mark.skipif(sys.platform == "win32", reason="Windows has no such limit")
@pytest.mark.parametrize(
    ("now", "most", "becomes"),
    [(256, -1, 1024), (256, 512, 512), (4096, -1, None), (-1, -1, None), (1024, 4096, None)],
)
def test_the_engine_may_have_enough_files_open(
    monkeypatch: pytest.MonkeyPatch, now: int, most: int, becomes: int | None
) -> None:
    """macOS gives an app opened from the Dock 256, and films from torrents passed it: one
    whose file couldn't be opened stopped for good (2026-12-21). Never fewer than it had."""
    import resource

    told: list[tuple[int, int]] = []
    real = {-1: resource.RLIM_INFINITY}
    now, most = real.get(now, now), real.get(most, most)
    monkeypatch.setattr(resource, "getrlimit", lambda _: (now, most))
    monkeypatch.setattr(resource, "setrlimit", lambda _, limits: told.append(limits))
    rpc._allow_more_files()
    assert told == ([] if becomes is None else [(becomes, most)])


def test_the_watching_sent_before_the_engine_stops_is_written_first(
    server: rpc.Server, out: Capture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """As the main line's requests are: the app closing the engine after giving the watching
    doesn't lose what it gave."""
    result(server, "engine.hello", client="pytest")
    written: list[str] = []

    def slow_set(params: dict[str, Any]) -> dict[str, Any]:
        time.sleep(0.3)
        written.append(params["profile"])
        return {"revision": params["profile"]}

    monkeypatch.setitem(server.methods, "watching.set", slow_set)
    for number, profile in enumerate(("p_one", "p_two"), start=1):
        line = {"jsonrpc": "2.0", "id": number, "method": "watching.set",
                "params": {"profile": profile}}  # fmt: skip
        server.handle_line(json.dumps(line).encode() + b"\n")
    server.shutdown()
    assert written == ["p_one", "p_two"]
    assert [m["id"] for m in out.lines() if m.get("id") in (1, 2) and "result" in m] == [1, 2]


def test_engine_errors(opened: rpc.Server, tmp_path: Path) -> None:
    assert code(opened, "plan.get", plan_id="p_nope") == rpc.NOT_FOUND
    assert code(opened, "journal.undo", batch_id="b_nope", dry_run=True) == rpc.NOT_FOUND
    assert code(opened, "sources.add", path=str(tmp_path / "missing")) == rpc.USER_ERROR
    assert code(opened, "review.list", state="nonsense") == rpc.INVALID_PARAMS


def test_error_mapping() -> None:
    from datetime import UTC, datetime

    from musicorg.errors import (
        LibraryLockedError,
        OutsideLibraryError,
        PlanOutOfDateError,
        ToolMissingError,
        YouTubePausedError,
        YouTubeRefusedError,
    )

    when = datetime(2026, 10, 1, 3, 10, tzinfo=UTC)
    assert rpc.error_for(OutsideLibraryError("x")).code == rpc.OUTSIDE
    assert rpc.error_for(PlanOutOfDateError("x")).code == rpc.PLAN_OUT_OF_DATE
    tool = rpc.error_for(ToolMissingError("fpcalc", "fpcalc is missing"))
    assert (tool.code, tool.data) == (rpc.TOOL_MISSING, {"tool": "fpcalc"})
    paused = rpc.error_for(YouTubePausedError("slow down", when))
    assert (paused.code, paused.data) == (rpc.YOUTUBE_PAUSED, {"resume_at": when.isoformat()})
    # A look-up it refuses is the same code with no time to say (the app goes by it).
    refused = rpc.error_for(YouTubeRefusedError(youtube.PLAYING_REFUSED))
    assert (refused.code, refused.data) == (rpc.YOUTUBE_PAUSED, {"resume_at": None})
    assert refused.message == youtube.PLAYING_REFUSED
    locked = LibraryLockedError.__new__(LibraryLockedError)
    Exception.__init__(locked, "locked")
    locked.message = "locked"  # type: ignore[attr-defined]
    assert rpc.error_for(locked).code == rpc.LOCKED
    internal = rpc.error_for(ZeroDivisionError("boom"))
    assert internal.code == rpc.INTERNAL and "log" in (internal.data or {})


def test_busy(opened: rpc.Server) -> None:
    release = threading.Event()
    started = opened._start_job("a test job", lambda progress: (release.wait(30), {})[1])
    assert set(started) == {"job_id"}
    assert code(opened, "match.run", limit=5) == rpc.BUSY
    assert code(opened, "sources.scan") == rpc.BUSY
    release.set()
    wait_job(opened)


def test_progress_is_throttled_and_the_job_finishes(opened: rpc.Server, out: Capture) -> None:
    def work(progress: Any) -> dict[str, Any]:
        for n in range(1, 1001):
            progress(n, 1000, "working")
        return {"did": 1000}

    job = opened._start_job("a test job", work)
    wait_job(opened)
    progress = out.notes("job.progress")
    assert 1 <= len(progress) <= 10  # 4 a second at most, and the last one always
    assert progress[-1]["done"] == 1000
    (finished,) = out.notes("job.finished")
    assert finished == {"job_id": job["job_id"], "ok": True, "summary": {"did": 1000}}


def test_a_failing_job_says_so(opened: rpc.Server, out: Capture) -> None:
    from musicorg.errors import UserError

    def work(progress: Any) -> dict[str, Any]:
        raise UserError("It didn't work, in plain English.")

    opened._start_job("a test job", work)
    wait_job(opened)
    (finished,) = out.notes("job.finished")
    assert (finished["ok"], finished["error"]) == (False, "It didn't work, in plain English.")


def test_a_thousand_notifications_from_threads_never_break_a_line(out: Capture) -> None:
    writer = rpc.Writer(out)  # type: ignore[arg-type]

    def burst(n: int) -> None:
        for k in range(250):
            writer.notify("job.progress", {"job_id": f"j{n}", "done": k, "total": 250,
                                           "message": "é ✓ " * 50})  # fmt: skip

    threads = [threading.Thread(target=burst, args=(n,)) for n in range(4)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    lines = out.lines()  # every line parses
    assert len(lines) == 1000


# ---- every method's shape ---------------------------------------------------------------


def test_library_and_sources(opened: rpc.Server, root: Path, tmp_path: Path,
                             samples: dict[str, Path], out: Capture,
                             monkeypatch: pytest.MonkeyPatch) -> None:  # fmt: skip
    rips = tmp_path / "rips"
    rips.mkdir()
    shutil.copyfile(samples["mp3"], rips / "Band - Song.mp3")
    status = result(opened, "library.status")
    assert set(status) == {"items_by_state", "tracks", "only_copy", "queue", "warnings"}
    # Its warnings are looked for (macOS asked about the Time Machine disk) only when
    # they're asked for: the app reads this after every change (2026-12-23).
    looked: list[Path] = []
    monkeypatch.setattr(
        library, "environment_warnings", lambda at: looked.append(at) or ["Nearly full."]
    )
    assert result(opened, "library.status")["warnings"] == [] and looked == []
    assert result(opened, "library.status", warnings=True)["warnings"] == ["Nearly full."]
    assert len(looked) == 1
    assert rpc._answered_aside({"method": "library.status", "params": {"warnings": True}})
    assert not rpc._answered_aside({"method": "library.status", "params": {}})
    source = result(opened, "sources.add", path=str(rips))["source"]
    listed = result(opened, "sources.list")["sources"]
    assert [s["id"] for s in listed] == [source["id"]]
    assert set(listed[0]) == {"id", "path", "added_at", "scanned_at"}
    job = result(opened, "sources.scan")
    wait_job(opened)
    (finished,) = out.notes("job.finished")
    assert finished["job_id"] == job["job_id"] and finished["ok"], finished
    assert finished["summary"]["new"] == 1
    assert out.notes("review.changed")
    assert result(opened, "library.status")["items_by_state"] == {"new": 1}
    # A second library.open of the same folder is fine; the same engine keeps it.
    assert result(opened, "library.open", root=str(root)) == {"status": "open"}


def test_library_init(server: rpc.Server, tmp_path: Path) -> None:
    result(server, "engine.hello", client="x")
    made = result(server, "library.init", root=str(tmp_path / "New Library"))
    assert made["status"] == "created" and isinstance(made["warnings"], list)
    assert result(server, "library.init", root=str(tmp_path / "New Library"))["status"] == "exists"


def test_review_list_and_decide(opened: rpc.Server, tmp_path: Path, out: Capture) -> None:
    lib = opened._library()
    with open_index(lib.paths, write=True) as index:
        add_source(index, tmp_path / "rips")
        iid = add_item(index, "Band - Song", state="review", reasons=["duration_mismatch"])
        options = [candidate("vid00000001", "Song", ("Band",), 200),
                   candidate("vid00000002", "Song (Live)", ("Band",), 260)]  # fmt: skip
        add_candidates(index, iid, options)
    page = result(opened, "review.list", state="review", offset=0, limit=10)
    assert page["total"] == 1
    (item,) = page["items"]
    assert set(item) == {"item_id", "source_path", "parsed", "duration_s", "state", "reasons",
                         "candidates", "fingerprint"}  # fmt: skip
    assert set(item["parsed"]) == {"artist", "title", "version_tokens", "confidence"}
    shape = {"candidate_id", "video_id", "title", "artists", "album", "album_browse_id",
             "duration_s", "is_official_audio", "is_explicit", "version_tokens", "score",
             "reasons"}  # fmt: skip
    assert shape <= set(item["candidates"][0])
    second = item["candidates"][1]["candidate_id"]
    decided = result(opened, "review.decide", item_id=iid, decision="candidate",
                     candidate_id=second)["item"]  # fmt: skip
    assert decided["state"] == "matched_user"
    from musicorg import state

    chosen = state.decisions(opened._library().load_state().data)[iid]
    assert (chosen["decision"], chosen["video_id"]) == ("candidate", "vid00000002")
    assert out.notes("review.changed")[-1] == {"review": 0, "not_found": 0}
    assert code(opened, "review.decide", item_id=iid, decision="maybe") == rpc.INVALID_PARAMS
    assert code(opened, "review.decide", item_id=iid, decision="candidate",
                candidate_id="c_nope") == rpc.NOT_FOUND  # fmt: skip


def test_a_low_scoring_pasted_link_is_the_first_candidate(
    opened: rpc.Server, tmp_path: Path
) -> None:
    """Replayed: SpTYh-uYgQs is Michael Franti & Spearhead's Bomb the World (4:29). It
    scores 0.35 against this rip; the three candidates already there score more."""
    lib = opened._library()
    with open_index(lib.paths, write=True) as index:
        add_source(index, tmp_path / "rips")
        iid = add_item(index, "Kygo - Bomb the World R", state="review", seconds=240,
                       reasons=["version_mismatch"])  # fmt: skip
        add_candidates(index, iid, [
            candidate("Bom1xxxxxxx", "Bomb the World", ("Kygo",), 240),
            candidate("Bom2xxxxxxx", "Bomb the World (Live)", ("Kygo",), 300),
            candidate("Bom3xxxxxxx", "Bomb the World", ("Kygo",), 250),
        ])  # fmt: skip
    by_score = ["Bom1xxxxxxx", "Bom3xxxxxxx", "Bom2xxxxxxx"]
    (before,) = result(opened, "review.list", state="review")["items"]
    assert [c["video_id"] for c in before["candidates"]] == by_score
    assert all("pasted" not in c for c in before["candidates"])

    kept = result(opened, "review.decide", item_id=iid, decision="url",
                  url="https://music.youtube.com/watch?v=SpTYh-uYgQs")["item"]  # fmt: skip
    assert (kept["state"], kept["reasons"]) == ("review", ["url_low_score"])
    assert [c["video_id"] for c in kept["candidates"]] == ["SpTYh-uYgQs", *by_score]
    first = kept["candidates"][0]
    assert (first["pasted"], first["score"]) == (True, 0.35)  # marked, with its real score
    assert first["artists"] == ["Michael Franti & Spearhead"]
    assert all("pasted" not in c for c in kept["candidates"][1:])
    (listed,) = result(opened, "review.list", state="review")["items"]
    assert listed["candidates"] == kept["candidates"]

    # `accept` with no candidate_id takes candidate 1: the pasted track.
    decided = result(opened, "review.decide", item_id=iid, decision="accept")["item"]
    assert decided["state"] == "matched_user"
    assert all("pasted" not in c for c in decided["candidates"])
    from musicorg import state

    chosen = state.decisions(opened._library().load_state().data)[iid]
    assert (chosen["decision"], chosen["video_id"]) == ("accept", "SpTYh-uYgQs")


def test_plans_queue_and_journal(opened: rpc.Server, tmp_path: Path, samples: dict[str, Path],
                                 out: Capture) -> None:  # fmt: skip
    lib = opened._library()
    rips = tmp_path / "rips"
    rips.mkdir()
    shutil.copyfile(samples["mp3"], rips / "Band - Rare.mp3")
    with open_index(lib.paths, write=True) as index:
        add_source(index, rips)
        iid = add_item(index, "Band - Rare", state="only_copy", seconds=3)
        item = index.item(iid)
        assert item is not None
        index.put_items([{**item, "parse_confidence": 0.95}])

    created = result(opened, "plan.create", kind="adopt")
    assert {"operations", "downloads", "est_minutes", "low_confidence_adopts"} <= set(
        created["summary"]
    )
    assert created["summary"]["operations"] == 1
    plan = result(opened, "plan.get", plan_id=created["plan_id"])["plan"]
    assert plan["kind"] == "adopt" and len(plan["operations"]) == 1
    assert code(opened, "plan.create", kind="nonsense") == rpc.INVALID_PARAMS

    batch = result(opened, "plan.apply", plan_id=created["plan_id"])["batch_id"]
    wait_queue(opened)  # the queue runs by itself after plan.apply
    assert (lib.paths.music / "Band" / "Unsorted" / "Rare.mp3").is_file()
    assert out.notes("queue.state")
    assert out.notes("library.changed")[-1]["tracks_changed"] == 1
    assert code(opened, "plan.apply", plan_id=created["plan_id"]) == rpc.PLAN_OUT_OF_DATE

    status = result(opened, "queue.status")
    assert {"state", "queued", "running", "done", "failed", "needs_review", "daily_count",
            "daily_cap"} <= set(status)  # fmt: skip
    assert result(opened, "queue.pause") == {"state": "paused"}
    assert result(opened, "queue.resume")["state"] in ("idle", "running")
    wait_queue(opened)

    # Try Now, in the middle of YouTube's pause: over, and the queue goes on by itself.
    with open_queue(lib.paths, write=True) as store:
        until = datetime.now(UTC) + timedelta(hours=1)
        store.set_meta(queue.YOUTUBE_PAUSED_UNTIL, until.isoformat())
        store.set_meta(queue.YOUTUBE_PAUSE_REASON, youtube.DOWNLOADS_REFUSED)
    assert result(opened, "queue.status")["state"] == "paused_by_youtube"
    assert result(opened, "queue.try_now")["state"] in ("idle", "running")
    wait_queue(opened)
    assert result(opened, "queue.status")["state"] == "idle"

    batches = result(opened, "journal.batches", limit=5)["batches"]
    assert batch in [b["batch_id"] for b in batches]
    preview = result(opened, "journal.undo", batch_id=batch, dry_run=True)["operations"]
    assert preview and preview[0]["status"] == "planned"
    job = result(opened, "journal.undo", batch_id=batch, dry_run=False)
    wait_job(opened)
    finished = out.notes("job.finished")[-1]
    assert finished["job_id"] == job["job_id"] and finished["ok"]
    assert not (lib.paths.music / "Band" / "Unsorted" / "Rare.mp3").exists()


def test_the_room_songs_set_aside_take(opened: rpc.Server) -> None:
    """2026-12-25: said in the app's Settings. It walks the folder, so nothing waits behind it."""
    assert result(opened, "library.set_aside") == {"files": 0, "bytes": 0}
    replaced = opened._library().paths.replaced
    (replaced / "2026-12-01" / "Band").mkdir(parents=True)
    (replaced / "2026-12-01" / "Band" / "1 Song.mp3").write_bytes(b"x" * 3000)
    (replaced / "2026-12-01" / "Band" / "1 Song.lrc").write_bytes(b"x" * 20)
    (replaced / "2026-12-01" / ".DS_Store").write_bytes(b"x" * 500)
    assert result(opened, "library.set_aside") == {"files": 2, "bytes": 3020}
    assert "library.set_aside" in rpc.SLOW_METHODS
    # Nor behind the log of what was deleted, which reads the whole journal (2026-12-29).
    assert "library.removed" in rpc.SLOW_METHODS


def test_search(opened: rpc.Server) -> None:
    found = result(opened, "search.ytmusic", query="alessia cara here", limit=3)["results"]
    assert 1 <= len(found) <= 3
    assert {"candidate_id", "video_id", "title", "artists", "duration_s"} <= set(found[0])
    assert code(opened, "search.ytmusic", query="  ") == rpc.INVALID_PARAMS


def test_a_profiles_export_and_import_over_rpc(opened: rpc.Server, tmp_path: Path) -> None:
    said = result(opened, "profile.contents")
    assert set(said["parts"]) == {"music", "videos", "movies", "records", "settings"}
    drive = tmp_path / "drive"
    drive.mkdir()
    assert result(
        opened, "profile.export", folder=str(drive), parts=["records", "settings"],
        profile="D", app={"look": "warm"},
    ) == {"started": True}  # fmt: skip
    opened._transfer.wait(10)
    last = result(opened, "profile.transfer")["last"]
    assert (last["kind"], last["ok"]) == ("export", True)
    folder = Path(last["summary"]["folder"])
    assert folder.parent == drive and (folder / "export.json").is_file()
    # What an import of it would bring: nothing is written by asking.
    would = result(
        opened, "profile.import", folder=str(folder), parts=["records", "settings"], dry_run=True
    )
    assert would["dry_run"] is True and would["app"] == {"look": "warm"}
    assert code(opened, "profile.export", folder=str(drive), parts=["nonsense"]) == (
        rpc.INVALID_PARAMS
    )
    assert code(opened, "profile.import", folder=str(drive), parts=["music"]) != 0  # not an export


def test_a_soundcloud_search(opened: rpc.Server) -> None:
    found = result(opened, "search.soundcloud", query="creative commons piano", limit=5)["results"]
    assert len(found) == 5
    # The same shape as a YouTube Music search, with a SoundCloud track's id.
    assert {"candidate_id", "video_id", "title", "artists", "duration_s"} <= set(found[0])
    assert all(youtube.is_soundcloud(one["video_id"]) for one in found)
    assert code(opened, "search.soundcloud", query="  ") == rpc.INVALID_PARAMS
    assert code(opened, "search.soundcloud", query="x", limit=500) == rpc.INVALID_PARAMS
    # It waits on the network, so it never holds up the other requests.
    assert "search.soundcloud" in rpc.SLOW_METHODS


def test_a_search_for_fans_uploads(opened: rpc.Server, monkeypatch: pytest.MonkeyPatch) -> None:
    made = youtube.Candidate(video_id="fanfanfan01", title="Pulse (Mashup)", artists=("A", "B"),
                             duration_s=324, video_type=youtube.UPLOAD)  # fmt: skip
    monkeypatch.setattr(youtube, "search_uploads", lambda query, limit: [made][:limit])
    (found,) = result(opened, "search.uploads", query="pulse")["results"]
    assert (found["video_id"], found["title"], found["artists"]) == (
        "fanfanfan01", "Pulse (Mashup)", ["A", "B"])  # fmt: skip
    assert found["candidate_id"] and found["score"] is None
    assert code(opened, "search.uploads", query=" ") == rpc.INVALID_PARAMS
    assert code(opened, "search.uploads", query="x", limit=99) == rpc.INVALID_PARAMS
    assert "search.uploads" in rpc.SLOW_METHODS
    # Nobody marks an upload as clean, so a child's profile is given none.
    result(opened, "kids.set", on=True)
    assert result(opened, "search.uploads", query="pulse") == {"results": []}


def test_a_search_typed_goes_ahead_of_a_batch_of_look_ups(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    """What someone is looking at the screen for is marked so, and a batch isn't."""
    marked: list[bool] = []

    def search(query: str, limit: int) -> list[youtube.Candidate]:
        marked.append(youtube.is_waited_on())
        return []

    monkeypatch.setattr(youtube, "search_songs", search)
    result(opened, "search.ytmusic", query="band")
    assert marked == [True] and not youtube.is_waited_on()
    # So is a Download somebody pressed (2026-12-24).
    monkeypatch.setattr(youtube, "get_track", lambda _: marked.append(youtube.is_waited_on()))
    result(opened, "plan.create", kind="download", options={"video_ids": ["abcdefghijk"]})
    assert marked == [True, True] and not youtube.is_waited_on()
    assert not rpc._is_waited_on("plan.create", {"kind": "lyrics"})
    assert rpc.WAITED_ON <= set(opened.methods)
    assert not {m for m in rpc.WAITED_ON if m.startswith(("discover.", "import.", "plan."))}


def test_a_childs_profile_only_finds_clean_songs(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    band = ("Band",)
    loud = youtube.Candidate(video_id="loud0000001", title="Loud", artists=band, is_explicit=True)
    sunny = youtube.Candidate(video_id="sunny000001", title="Sun", artists=band, is_explicit=False)
    monkeypatch.setattr(youtube, "search_songs", lambda query, limit: [loud, sunny])
    # Anyone else's search is as it was, with nothing added.
    assert set(result(opened, "search.ytmusic", query="band")) == {"results", "more"}

    assert result(opened, "kids.set", on=True) == {
        "on": True, "allow_explicit": False, "videos": False}  # fmt: skip
    found = result(opened, "search.ytmusic", query="band")
    assert [r["title"] for r in found["results"]] == ["Sun"]
    assert found["kids_note"] == "No clean version was found for: Loud (Band)."
    # A full page of them, though one was left out: there may be more to ask for (2026-12-28).
    assert result(opened, "search.ytmusic", query="band", limit=2)["more"] is True
    assert result(opened, "search.ytmusic", query="band", limit=3)["more"] is False
    assert result(opened, "search.ytmusic", query="band", limit=100)["more"] is False

    assert result(opened, "kids.set", on=True, allow_explicit=True)["allow_explicit"] is True
    found = result(opened, "search.ytmusic", query="band")
    assert [(r["title"], r.get("only_explicit")) for r in found["results"]] == [
        ("Loud", True), ("Sun", None)]  # fmt: skip
    assert found["kids_note"] is None

    # Off again: the switch doesn't outlive the mark.
    assert result(opened, "kids.set", on=False, allow_explicit=True) == {
        "on": False, "allow_explicit": False, "videos": False}  # fmt: skip
    assert code(opened, "kids.set") == rpc.INVALID_PARAMS


def test_a_childs_profile_has_no_videos_or_channels_unless_theyre_let_in(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-24: a video there carries no rating, so nobody can say it's for a child."""
    asked: list[str] = []
    monkeypatch.setattr(youtube, "search_videos", lambda query, limit: asked.append(query) or [])
    monkeypatch.setattr(youtube, "search_channels", lambda query, limit: asked.append(query) or [])
    monkeypatch.setattr(youtube, "channel_videos", lambda *_: pytest.fail("a channel was read"))
    monkeypatch.setattr(addons, "named", lambda addon_id: {"id": addon_id})
    monkeypatch.setattr(addons, "kept_to", lambda adult: [])
    for name in ("catalog", "search", "details", "streams"):
        monkeypatch.setattr(addons, name, lambda *a, **k: asked.append("plugin") or {"items": []})
    refused: list[tuple[str, dict[str, Any]]] = [
        ("video.search", {"query": "trains"}),
        ("channel.search", {"query": "trains"}),
        ("channel.videos", {"channel_id": "UC1"}),
        ("channel.follow", {"channel_id": "UC1", "on": True}),
        ("channel.followed", {}),
        ("addon.catalog", {"addon_id": "a", "type": "channel", "id": "all"}),
        ("addon.search", {"type": "channel", "query": "trains"}),
        ("addon.details", {"type": "channel", "id": "UC1"}),
        ("addon.streams", {"type": "channel", "id": "UC1"}),
        ("plan.create", {"kind": "download", "options": {"media": [{"video_id": "x"}]}}),
    ]
    result(opened, "kids.set", on=True)
    for method, params in refused:
        reply = call(opened, method, **params)
        assert reply["error"]["code"] == rpc.USER_ERROR, method
        assert reply["error"]["message"] == "That isn't part of this profile.", method
    assert asked == []
    # Films and series are asked about as ever: their ratings are the app's to go by.
    result(opened, "addon.search", type="movie", query="trains")
    # Let in, or anyone else's profile: as before.
    for said in ({"on": True, "videos": True}, {"on": False}):
        result(opened, "kids.set", **said)
        assert result(opened, "video.search", query="trains") == {"videos": []}
        assert result(opened, "channel.search", query="trains") == {"channels": []}
        assert result(opened, "channel.followed") == {"channels": []}
        result(opened, "addon.search", type="channel", query="trains")
    # The switch doesn't outlive the mark.
    assert result(opened, "kids.set", on=False, videos=True)["videos"] is False


# ---- `musicorg serve` as a real process -------------------------------------------------


def serve_process() -> subprocess.Popen[bytes]:
    return subprocess.Popen(
        [sys.executable, "-m", "musicorg", "serve"], stdin=subprocess.PIPE,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=dict(os.environ),
    )  # fmt: skip


def send(process: subprocess.Popen[bytes], method: str, **params: Any) -> dict[str, Any]:
    assert process.stdin is not None and process.stdout is not None
    request = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params}
    process.stdin.write(json.dumps(request).encode() + b"\n")
    process.stdin.flush()
    while True:
        message = json.loads(process.stdout.readline())
        if "id" in message:
            return message


def test_serve_opens_and_releases_the_library_on_eof(root: Path) -> None:
    process = serve_process()
    try:
        assert "result" in send(process, "engine.hello", client="pytest")
        assert send(process, "library.open", root=str(root))["result"] == {"status": "open"}
        # Another engine can't have the library meanwhile.
        second = serve_process()
        send(second, "engine.hello", client="pytest")
        refused = send(second, "library.open", root=str(root))
        assert refused["error"]["code"] == rpc.LOCKED
        assert second.stdin is not None
        second.stdin.close()
        assert second.wait(30) == 0
        assert process.stdin is not None
        process.stdin.close()
        assert process.wait(30) == 0
    finally:
        for p in (process,):
            if p.poll() is None:
                p.kill()
    with library.open(root, write=True, command="pytest"):
        pass  # the lock was released


@pytest.mark.skipif(sys.platform == "win32", reason="Windows has no SIGTERM from the parent")
def test_sigterm_shuts_down_cleanly(root: Path) -> None:
    process = serve_process()
    try:
        send(process, "engine.hello", client="pytest")
        send(process, "library.open", root=str(root))
        process.send_signal(signal.SIGTERM)
        assert process.wait(30) == 0
    finally:
        if process.poll() is None:
            process.kill()
    with library.open(root, write=True, command="pytest"):
        pass


def serve_told(root: Path, script: str) -> int:
    """`serve` run by a script of its own, its library opened and its stdin left open: how
    it leaves, and that it let go of the library's lock."""
    process = subprocess.Popen(
        [sys.executable, "-c", script], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL, env=dict(os.environ),
    )  # fmt: skip
    try:
        send(process, "engine.hello", client="pytest")
        assert send(process, "library.open", root=str(root))["result"] == {"status": "open"}
        left = process.wait(30)
    finally:
        if process.poll() is None:
            process.kill()
    with library.open(root, write=True, command="pytest"):
        pass
    return left


@pytest.mark.skipif(sys.platform == "win32", reason="Windows has no SIGTERM from the parent")
def test_a_sigterm_that_doesnt_wake_the_loop_is_heard(root: Path) -> None:
    # It may come as the loop goes back to waiting, or to another thread of the engine's:
    # here another thread's, so the loop is never woken by it (one stop in a hundred).
    script = (
        "import signal, threading, time\n"
        "from musicorg import rpc\n"
        "opened = rpc.Server.library_open\n"
        "def later():\n"
        "    time.sleep(1)\n"
        "    signal.pthread_kill(threading.get_ident(), signal.SIGTERM)\n"
        "def then_told(self, params):\n"
        "    done = opened(self, params)\n"
        "    threading.Thread(target=later, daemon=True).start()\n"
        "    return done\n"
        "rpc.Server.library_open = then_told\n"
        "raise SystemExit(rpc.serve())\n"
    )
    assert serve_told(root, script) == 0


@pytest.mark.skipif(sys.platform == "win32", reason="Windows has no SIGTERM from the parent")
def test_a_second_sigterm_doesnt_cut_the_stopping_short(root: Path) -> None:
    # macOS going off tells every program to stop, the engine whose app has closed it too.
    script = (
        "import os, signal, threading, time\n"
        "from musicorg import rpc\n"
        "opened, films = rpc.Server.library_open, rpc.Server._stop_films\n"
        "def later():\n"
        "    time.sleep(1)\n"
        "    os.kill(os.getpid(), signal.SIGTERM)\n"
        "def then_told(self, params):\n"
        "    done = opened(self, params)\n"
        "    threading.Thread(target=later, daemon=True).start()\n"
        "    return done\n"
        "def told_again(self):\n"
        "    os.kill(os.getpid(), signal.SIGTERM)\n"
        "    time.sleep(0.5)\n"
        "    films(self)\n"
        "rpc.Server.library_open, rpc.Server._stop_films = then_told, told_again\n"
        "raise SystemExit(rpc.serve())\n"
    )
    assert serve_told(root, script) == 0


@pytest.mark.skipif(sys.platform == "win32", reason="Windows has no SIGTERM from the parent")
def test_a_sigterm_with_no_library_open_stops_everything_too() -> None:
    # Films, a conversion and sharing's records don't need a library: until 2026-12-26 none
    # of them was stopped or kept when it had none open.
    script = (
        "import sys\n"
        "from musicorg import rpc\n"
        "rpc.Server._stop_films = lambda self: print('films stopped', file=sys.stderr)\n"
        "raise SystemExit(rpc.serve())\n"
    )
    process = subprocess.Popen(
        [sys.executable, "-c", script], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, env=dict(os.environ),
    )  # fmt: skip
    try:
        send(process, "engine.hello", client="pytest")
        process.send_signal(signal.SIGTERM)
        assert process.wait(30) == 0
        assert process.stderr is not None
        assert b"films stopped" in process.stderr.read()
    finally:
        if process.poll() is None:
            process.kill()


def test_serve_leaves_in_the_end_whatever_wont_stop(root: Path) -> None:
    # The owner, 2026-10-17: an engine took nearly five minutes to stop after the app had
    # quit, and the app opened again found the library taken. A part of stopping that
    # hangs (here the film player's) doesn't keep the engine, or the lock, past the limit.
    script = (
        "import time\n"
        "from musicorg import rpc\n"
        "rpc.SHUTDOWN_LIMIT_S = 2.0\n"
        "rpc.Server._stop_films = lambda self: time.sleep(3600)\n"
        "raise SystemExit(rpc.serve())\n"
    )
    process = subprocess.Popen(
        [sys.executable, "-c", script], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, env=dict(os.environ),
    )  # fmt: skip
    try:
        send(process, "engine.hello", client="pytest")
        assert send(process, "library.open", root=str(root))["result"] == {"status": "open"}
        assert process.stdin is not None
        began = time.monotonic()
        process.stdin.close()
        assert process.wait(30) == 0
        assert time.monotonic() - began < 15
    finally:
        if process.poll() is None:
            process.kill()
    with library.open(root, write=True, command="pytest"):
        pass  # the lock went with it


def test_a_child_process_cant_write_into_the_stream() -> None:
    ffmpeg = require_tool("ffmpeg")
    script = (
        "import subprocess, sys\n"
        "from musicorg import rpc\n"
        "proto = rpc.protect_stdout()\n"
        "print('a stray print')\n"
        f"subprocess.run([{str(ffmpeg)!r}, '-version'])\n"
        "rpc.Writer(proto).notify('job.progress', {'done': 1})\n"
    )
    done = subprocess.run([sys.executable, "-c", script], capture_output=True, timeout=60)
    assert done.returncode == 0, done.stderr
    lines = done.stdout.decode("utf-8").splitlines()
    assert [json.loads(line)["method"] for line in lines] == ["job.progress"]
    assert b"ffmpeg version" in done.stderr and b"a stray print" in done.stderr


# ---- the no-print rule ------------------------------------------------------------------


def test_only_cli_prints() -> None:
    """In `serve`, stdout is the protocol: no module but cli.py may call print()."""
    offenders = []
    for path in sorted(MODULES.glob("*.py")):
        if path.name == "cli.py":
            continue
        for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Name):
                if node.func.id == "print":
                    offenders.append(f"{path.name}:{node.lineno}")
    assert offenders == []


def test_the_api_doc_lists_every_method() -> None:
    doc = (ENGINE.parent / "docs" / "ENGINE_API.md").read_text(encoding="utf-8")
    srv = rpc.Server(io.BytesIO(), rpc.Writer(io.BytesIO()))  # type: ignore[arg-type]
    for method in srv.methods:
        assert f"`{method}`" in doc or method in ("queue.pause", "queue.resume"), method
    assert "`queue.pause` / `queue.resume`" in doc


def test_the_test_client_runs_end_to_end(tmp_path: Path) -> None:
    """scripts/rpc_client.py: hello, open, status, scan, match.run, notifications, EOF."""
    require_tool("ffmpeg")
    script = ENGINE.parent / "scripts" / "rpc_client.py"
    done = subprocess.run([sys.executable, str(script)], capture_output=True, timeout=300,
                          env=dict(os.environ, TMPDIR=str(tmp_path)))  # fmt: skip
    text = done.stdout.decode("utf-8", errors="replace")
    assert done.returncode == 0, text + done.stderr.decode("utf-8", errors="replace")
    assert "job.finished" in text and "Everything worked" in text


def test_stream_jobs_and_the_new_plan_kinds(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    from musicorg import youtube

    monkeypatch.setattr(
        youtube,
        "stream",
        lambda video_id, fresh=False: youtube.Stream("https://example.invalid/a", {}, 9.0, 5200),
    )
    assert result(opened, "youtube.stream", video_id="abcdefghijk") == {
        "url": "https://example.invalid/a", "http_headers": {}, "duration_s": 9.0, "likes": 5200,
    }  # fmt: skip
    assert code(opened, "youtube.stream") == rpc.INVALID_PARAMS

    # A song's official video: looked for by the song's title and artist.
    asked: list[str] = []
    sizes: tuple[youtube.VideoQuality, ...] = (
        youtube.VideoQuality(1080, 60, "https://example.invalid/v1"),
        youtube.VideoQuality(720, 24, "https://example.invalid/v2"),
    )

    def video(video_id: str, fresh: bool = False) -> youtube.Video:
        asked.append(video_id)
        sound = youtube.Stream("https://example.invalid/a", {"User-Agent": "x"}, 245.0)
        return youtube.Video(video_id, sound, sizes)

    monkeypatch.setattr(youtube, "video", video)
    assert result(opened, "youtube.video", title="Work Out", artist="J. Cole") == {
        "found": True, "video_id": "W5hSdGt2M8w", "title": "Work Out", "duration_s": 245.0,
        "http_headers": {"User-Agent": "x"}, "audio_url": "https://example.invalid/a",
        "likes": None,  # YouTube hid the count
        "segmented": False,
        "qualities": [
            {"label": "1080p60", "height": 1080, "fps": 60, "url": "https://example.invalid/v1"},
            {"label": "720p", "height": 720, "fps": 24, "url": "https://example.invalid/v2"},
        ],
    }  # fmt: skip

    # A long video: each picture's address is a playlist on this computer, written here,
    # naming that picture and the sound.
    def long_video(video_id: str, fresh: bool = False) -> youtube.Video:
        sound = youtube.Stream("https://example.invalid/s.m3u8", {}, 3479.0)
        size = youtube.VideoQuality(
            720, 30, "https://example.invalid/p.m3u8", codec="avc1.64001F", kbps=2600.0
        )
        return youtube.Video(video_id, sound, (size,), segmented=True, sound_codec="mp4a.40.2")

    monkeypatch.setattr(youtube, "video", long_video)
    long = result(opened, "youtube.video", title="T", artist="", video_id="W5hSdGt2M8w")
    assert long["segmented"] is True and long["audio_url"] == "https://example.invalid/s.m3u8"
    (size,) = long["qualities"]
    assert size["url"].startswith("http://127.0.0.1:") and size["url"].endswith(".m3u8")
    from urllib.request import urlopen

    with urlopen(size["url"], timeout=5) as answer:  # noqa: S310
        text = answer.read().decode()
    assert (
        "https://example.invalid/p.m3u8" in text and 'URI="https://example.invalid/s.m3u8"' in text
    )
    monkeypatch.setattr(youtube, "video", video)
    assert result(opened, "youtube.video", title="cLOUDs", artist="J. Cole") == {"found": False}
    # A library song's path tells its version: the rip was "Work Out R", a remix, so the
    # original's video isn't its video.
    from musicorg import browse

    seen: list[tuple[str, ...]] = []
    real = youtube.find_video

    def find(title: str, artist: str, **kw: Any) -> Any:
        seen.append(kw["versions"])
        return None if kw["versions"] else real(title, artist, **kw)

    monkeypatch.setattr(youtube, "find_video", find)
    monkeypatch.setattr(browse, "version_tokens", lambda lib, path: ("remix",))
    asked_with_path = result(
        opened, "youtube.video", title="Work Out", artist="J. Cole", path="Music/A/Work Out.mp3"
    )
    assert asked_with_path == {"found": False} and seen == [("remix",)]
    monkeypatch.setattr(youtube, "find_video", real)
    assert asked == ["W5hSdGt2M8w"]  # nothing more is asked about a song with no video
    sizes = ()  # a video with no picture the app can show
    assert result(opened, "youtube.video", title="Work Out", artist="J. Cole") == {"found": False}
    assert code(opened, "youtube.video", title="Work Out") == rpc.INVALID_PARAMS
    assert result(opened, "queue.jobs", batch_id="b_nothing") == {"jobs": []}
    found = result(opened, "queue.downloads")
    assert (found["downloads"], found["under_way"]) == ([], [])
    # Given its mark back, with nothing changed since: only that.
    again = result(opened, "queue.downloads", seen=found["mark"])
    assert again == {"downloads": None, "mark": found["mark"], "under_way": []}
    assert code(opened, "queue.downloads", seen=5) == rpc.INVALID_PARAMS
    assert code(opened, "queue.dismiss", job_id=12345) == rpc.NOT_FOUND
    assert code(opened, "queue.dismiss") == rpc.INVALID_PARAMS
    # Every download still waiting, at once: with none waiting there's nothing to do.
    assert result(opened, "queue.dismiss", waiting=True) == {"downloads": []}
    assert code(opened, "plan.create", kind="download") == rpc.INVALID_PARAMS
    assert code(opened, "plan.create", kind="download", options={"video_ids": []}) == (
        rpc.INVALID_PARAMS
    )
    # A video to save whole: its id and the picture size chosen in the player.
    monkeypatch.setattr(
        youtube, "get_track",
        lambda video_id: youtube.Candidate(video_id, "Melody", ("Band",), None, None, 245,
                                           None, youtube.OFFICIAL_VIDEO),
    )  # fmt: skip
    planned = result(opened, "plan.create", kind="download",
                     options={"videos": [{"video_id": "abcdefghijk", "height": 720}]})  # fmt: skip
    assert (planned["summary"]["downloads"], planned["summary"]["videos"]) == (1, 1)
    # A size is the picture's own number of lines (2026-12-24): a wide film's 1080p is 800
    # or 804, and an upright one's 1920. Its room is reckoned as the nearest size measured.
    for height, mb in ((800, 35.5), (804, 35.5), (1080, 101.9), (1920, 101.9), (106, 7.0)):
        sized = {"videos": [{"video_id": "abcdefghijk", "height": height}]}
        planned = result(opened, "plan.create", kind="download", options=sized)
        assert planned["summary"]["videos"] == 1, height
        assert planned["summary"]["disk_mb"] == mb, height
        made = result(opened, "plan.get", plan_id=planned["plan_id"])["plan"]["operations"]
        assert made[0]["params"]["height"] == height
        wanted = {"video_id": "abcdefghijk", "title": "A match", "height": height}
        kept = result(opened, "plan.create", kind="download", options={"media": [wanted]})
        assert kept["summary"]["kept"] == 1, height
    # A video's song and the video itself, by one id, are two downloads (Download Both).
    both = {"video_ids": ["abcdefghijk"], "media": [wanted]}
    planned = result(opened, "plan.create", kind="download", options=both)
    made = result(opened, "plan.get", plan_id=planned["plan_id"])["plan"]["operations"]
    assert [op["action"] for op in made] == ["download", "keep_video"]
    for height in (0, 49, 1921, 720.0, "720", True, None):
        sized = {"videos": [{"video_id": "abcdefghijk", "height": height}]}
        assert code(opened, "plan.create", kind="download", options=sized) == rpc.USER_ERROR
        wanted = {"media": [{"video_id": "abcdefghijk", "title": "A match", "height": height}]}
        assert code(opened, "plan.create", kind="download", options=wanted) == rpc.USER_ERROR
    assert code(opened, "plan.create", kind="download", options={"video_ids": ["bad id"]}) == (
        rpc.USER_ERROR
    )
    assert code(opened, "plan.create", kind="edit", options={"path": "Music/none.mp3"}) == (
        rpc.NOT_FOUND
    )
    assert code(opened, "plan.create", kind="edit", options={"path": "../x.mp3"}) == rpc.OUTSIDE
    assert code(opened, "plan.create", kind="remove", options={"paths": ["Music/none.m4a"]}) == (
        rpc.NOT_FOUND
    )
    assert code(opened, "plan.create", kind="remove", options={"paths": []}) == rpc.USER_ERROR
    assert code(opened, "plan.create", kind="remove", options={}) == rpc.INVALID_PARAMS
    # The log of downloads deleted and kept is empty, and nothing else can be put back.
    assert result(opened, "library.removed") == {"removed": []}
    assert code(opened, "library.put_back", batch_id="b_nothing") == rpc.USER_ERROR
    assert code(opened, "library.put_back") == rpc.INVALID_PARAMS
    # `keep` (out of the library, the file kept) is yes or no, and nothing else.
    assert (
        code(
            opened,
            "plan.create",
            kind="remove",
            options={"paths": ["Music/none.m4a"], "keep": "yes"},
        )
        == rpc.INVALID_PARAMS
    )
    assert (
        code(
            opened,
            "plan.create",
            kind="remove",
            options={"paths": ["Music/none.m4a"], "keep": True},
        )
        == rpc.NOT_FOUND
    )


def test_settings(opened: rpc.Server) -> None:
    home = config.app_dirs().config.parent
    usual = {
        "movies_folder": str(home / "Movies"),
        "videos_folder": str(home / "Movies" / "Videos"),
    }
    assert result(opened, "settings.get") == {
        "daily_cap": 250, "daily_cap_default": 250, "daily_cap_max": 500, **usual,
        "torrent_upload": "max",
        "movies_folder_default": usual["movies_folder"],
        "videos_folder_default": usual["videos_folder"],
        "song_quality": "128", "song_qualities": ["128", "256"],
    }  # fmt: skip
    assert result(opened, "settings.set", daily_cap=120)["daily_cap"] == 120
    assert result(opened, "settings.get")["daily_cap"] == 120
    assert result(opened, "queue.status")["daily_cap"] == 120
    for bad in (0, 501):
        assert code(opened, "settings.set", daily_cap=bad) == rpc.USER_ERROR
    assert result(opened, "settings.get")["daily_cap"] == 120
    assert result(opened, "settings.set", daily_cap=500)["daily_cap"] == 500  # the most


def test_a_higher_daily_limit_starts_the_downloads_the_old_one_stopped(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-28: they waited for the next day, whatever Settings said by then."""
    ran = threading.Event()

    def run(lib: object, **_: object) -> queue.RunResult:
        ran.set()
        return queue.RunResult("empty", "Empty.")

    monkeypatch.setattr(queue, "run", run)
    result(opened, "settings.set", song_quality="128")  # not for anything else set there
    wait_queue(opened)
    assert not ran.is_set()
    result(opened, "settings.set", daily_cap=300)
    assert ran.wait(5)
    wait_queue(opened)


def test_the_daily_limit_can_be_set_with_no_library_open(server: rpc.Server) -> None:
    result(server, "engine.hello", client="x")
    assert result(server, "settings.set", daily_cap=300)["daily_cap"] == 300


def test_lyrics_for_a_song_played_from_youtube(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    from musicorg import lyrics

    asked: list[lyrics.Query] = []

    def find(query: lyrics.Query, *, cache: Any = None) -> lyrics.Found:
        asked.append(query)
        return lyrics.Found("synced", plain="Made-up", synced="[00:01.00]Made-up", source="LRCLIB")

    monkeypatch.setattr(lyrics, "find", find)
    found = result(opened, "lyrics.find", title="Song", artist="Band", duration_s=187,
                   video_id="abcdefghijk")  # fmt: skip
    assert found == {"synced": "[00:01.00]Made-up", "plain": "Made-up", "source": "LRCLIB",
                     "complete": True}  # fmt: skip
    assert (asked[0].title, asked[0].artist, asked[0].duration_s, asked[0].video_id) == (
        "Song", "Band", 187.0, "abcdefghijk",
    )  # fmt: skip
    assert code(opened, "lyrics.find") == rpc.INVALID_PARAMS
    # Nothing found because somewhere couldn't be asked is told from there being none.
    monkeypatch.setattr(
        lyrics, "find", lambda query, *, cache=None: lyrics.Found("not_found", complete=False)
    )
    assert result(opened, "lyrics.find", title="Song") == {
        "synced": None, "plain": None, "source": None, "complete": False,
    }  # fmt: skip


# ---- the queue starts again by itself ----------------------------------------------------


def test_a_queue_stopped_until_a_time_starts_again_then(
    server: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(rpc, "RESUME_LEAST_S", 0.0)
    monkeypatch.setattr(rpc, "RESUME_CHECK_S", 0.01)
    started = threading.Event()
    monkeypatch.setattr(server, "start_queue", started.set)

    server._resume_queue_at(datetime.now(UTC) + timedelta(hours=6))  # an older wait
    server._resume_queue_at(datetime.now(UTC) + timedelta(seconds=0.05))
    assert started.wait(10)
    # Only the newest wait counts: the six-hour one has given up, not just gone quiet.
    waits = [t for t in threading.enumerate() if t.name == "queue-resume"]
    for thread in waits:
        thread.join(10)
    assert not any(thread.is_alive() for thread in waits)


def test_the_computer_is_kept_awake_through_a_short_wait_while_something_waits(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-26: a Mac that sleeps after an idle minute slept through the service's rest, and
    the downloads stood still until somebody came back."""
    kept: list[str] = []

    @contextlib.contextmanager
    def awake() -> Iterator[None]:
        kept.append("awake")
        yield
        kept.append("let go")

    monkeypatch.setattr(tools, "keep_awake", awake)
    monkeypatch.setattr(rpc, "RESUME_LEAST_S", 0.0)
    monkeypatch.setattr(rpc, "RESUME_CHECK_S", 0.01)
    monkeypatch.setattr(rpc, "AWAKE_LOOK_S", 0.0)
    started = threading.Event()
    monkeypatch.setattr(opened, "start_queue", started.set)
    monkeypatch.setattr(rpc, "AWAKE_OVERLAP_S", 5.0)
    waiting = [True]
    monkeypatch.setattr(queue, "goes_on_after_a_wait", lambda paths: waiting[0])

    def reached(wanted: list[str]) -> bool:
        until = time.monotonic() + 10
        while kept != wanted and time.monotonic() < until:
            time.sleep(0.01)
        return kept == wanted

    def waits() -> list[threading.Thread]:
        return [t for t in threading.enumerate() if t.name == "queue-resume"]

    # The computer is the wait's before the run that ended lets go of it, and until the next
    # run has it.
    opened._resume_queue_at(datetime.now(UTC) + timedelta(seconds=0.3))
    assert kept == ["awake"]
    assert started.wait(10) and kept == ["awake"]
    assert reached(["awake", "let go"])

    # Nothing to go on with any more: let go at once, and it's still looked at then.
    kept.clear()
    opened._resume_queue_at(datetime.now(UTC) + timedelta(hours=1))
    assert kept == ["awake"]
    waiting[0] = False
    assert reached(["awake", "let go"]) and waits()

    # Not through a long one (the daily limit, the service's six hours).
    kept.clear()
    waiting[0] = True
    opened._resume_queue_at(datetime.now(UTC) + timedelta(hours=6))
    time.sleep(0.1)
    assert kept == []


def test_the_queues_run_keeps_the_computer_awake_till_the_wait_has_it(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    kept: list[str] = []

    @contextlib.contextmanager
    def awake() -> Iterator[None]:
        kept.append("awake")
        yield
        kept.append("let go")

    monkeypatch.setattr(tools, "keep_awake", awake)
    monkeypatch.setattr(queue, "goes_on_after_a_wait", lambda paths: True)
    resting = queue.RunResult(
        "paused_by_youtube", "resting", datetime.now(UTC) + timedelta(hours=1)
    )
    monkeypatch.setattr(queue, "run", lambda *args, **how: resting)
    opened.start_queue()
    until = time.monotonic() + 10
    while len(kept) < 3 and time.monotonic() < until:
        time.sleep(0.01)
    assert kept == ["awake", "awake", "let go"]  # the run, the wait, and then the run lets go


def test_a_clock_put_back_doesnt_hold_the_queue_longer(
    server: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23 (a second reading): the time to start the queue again was a date, looked
    at against the clock: put back three hours meanwhile, the queue waited three hours more.
    Now the time waited is measured too, and whichever comes first starts it."""
    monkeypatch.setattr(rpc, "RESUME_LEAST_S", 0.0)
    monkeypatch.setattr(rpc, "RESUME_CHECK_S", 0.01)
    started = threading.Event()
    monkeypatch.setattr(server, "start_queue", started.set)
    behind = [timedelta(0)]
    monkeypatch.setattr(rpc, "_wall_now", lambda: datetime.now(UTC) - behind[0])
    server._resume_queue_at(datetime.now(UTC) + timedelta(seconds=0.2))
    behind[0] = timedelta(hours=3)  # the computer's clock put right, mid-wait
    assert started.wait(10)


def test_a_stopping_engine_does_not_start_the_queue_again(
    server: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(rpc, "RESUME_LEAST_S", 0.0)
    monkeypatch.setattr(rpc, "RESUME_CHECK_S", 0.01)
    started = threading.Event()
    monkeypatch.setattr(server, "start_queue", started.set)
    server.stopping.set()
    server._resume_queue_at(datetime.now(UTC) - timedelta(seconds=1))
    assert not started.wait(0.3)


def test_the_daily_limit_ends_the_run_with_a_time_to_start_again(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    later = datetime.now(UTC) + timedelta(hours=5)
    asked: list[datetime] = []
    monkeypatch.setattr(opened, "_resume_queue_at", asked.append)
    monkeypatch.setattr(
        queue, "run", lambda lib, **_: queue.RunResult("daily_cap", "The daily limit.", later)
    )
    opened.start_queue()
    wait_queue(opened)
    assert asked == [later]
    # A run that just emptied the queue asks for nothing more.
    monkeypatch.setattr(queue, "run", lambda lib, **_: queue.RunResult("empty", "Empty."))
    opened.start_queue()
    wait_queue(opened)
    assert asked == [later]


def test_where_kept_movies_and_videos_go_can_be_chosen(
    opened: rpc.Server, root: Path, tmp_path: Path
) -> None:
    usual = result(opened, "settings.get")
    films, clips = tmp_path / "Big Disk" / "Films", tmp_path / "Big Disk" / "Clips"
    films.mkdir(parents=True)
    clips.mkdir()
    opened._fetching()  # a download from an address has been asked for before (2026-12-24)
    said = result(opened, "settings.set", movies_folder=str(films))
    assert opened._fetcher is not None and opened._fetcher.movies == films
    assert (said["movies_folder"], said["videos_folder"]) == (str(films), usual["videos_folder"])
    assert said["movies_folder_default"] == usual["movies_folder"]
    said = result(opened, "settings.set", videos_folder=str(clips))
    assert (opened._fetcher.movies, opened._fetcher.videos) == (films, clips)
    assert (said["movies_folder"], said["videos_folder"]) == (str(films), str(clips))
    assert config.media_folders() == {"movies": films, "media": clips}
    assert said["daily_cap"] == usual["daily_cap"]  # nothing else is touched

    # Not a folder that isn't there, and never one inside the library.
    assert code(opened, "settings.set", movies_folder=str(tmp_path / "nowhere")) == rpc.USER_ERROR
    inside = root / "Music"
    inside.mkdir(exist_ok=True)
    assert code(opened, "settings.set", videos_folder=str(inside)) == rpc.USER_ERROR
    assert code(opened, "settings.set", videos_folder=str(root)) == rpc.USER_ERROR
    assert config.media_folders() == {"movies": films, "media": clips}

    # "": the usual folder again, each by itself.
    said = result(opened, "settings.set", movies_folder="")
    assert (said["movies_folder"], said["videos_folder"]) == (usual["movies_folder"], str(clips))
    assert (
        result(opened, "settings.set", videos_folder="")["videos_folder"] == usual["videos_folder"]
    )


@pytest.mark.skipif(
    sys.platform == "win32" or getattr(os, "geteuid", lambda: 1)() == 0,
    reason="a folder that can only be read is made by its mode, which nothing stops there",
)
def test_a_folder_that_can_only_be_read_isnt_taken(opened: rpc.Server, tmp_path: Path) -> None:
    usual, shared = config.media_folders(), tmp_path / "Shared"
    shared.mkdir()
    shared.chmod(0o500)
    try:
        for which in ("movies_folder", "videos_folder"):
            reply = call(opened, "settings.set", **{which: str(shared)})
            assert "can only read it" in reply["error"]["message"]
        assert config.media_folders() == usual
    finally:
        shared.chmod(0o700)
    result(opened, "settings.set", movies_folder=str(shared))
    assert config.media_folders()["movies"] == shared


def test_lyrics_for_a_song_of_the_librarys_are_looked_up_as_that_song(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    asked: list[lyrics.Query] = []

    def find(query: lyrics.Query, *, cache: Any = None) -> lyrics.Found:
        asked.append(query)
        return lyrics.Found("not_found")

    monkeypatch.setattr(lyrics, "find", find)
    found = {"title": "Tune", "artist": "Band", "duration_s": 230, "video_id": "vid"}
    result(opened, "lyrics.find", **found)
    assert (asked[-1].video_id, asked[-1].official_s) == ("vid", 230.0)
    # The library doesn't know this one's official track: it isn't taken to be the file itself.
    result(opened, "lyrics.find", **found, path="Music/Band/Tune.mp3")
    assert (asked[-1].video_id, asked[-1].official_s) == (None, None)
    assert asked[-1].duration_s == 230.0


def test_converting_a_kept_film_is_asked_for_by_its_path(
    opened: rpc.Server, tmp_path: Path
) -> None:
    assert result(opened, "media.converting") == {"converting": None, "waiting": [], "last": None}
    assert code(opened, "media.convert") == rpc.INVALID_PARAMS
    # Not a film in the Movies or Videos folder: refused, in plain words.
    stray = tmp_path / "stray.mkv"
    stray.write_bytes(b"not in a kept folder")
    assert code(opened, "media.convert", path=str(stray)) == rpc.USER_ERROR
    assert result(opened, "media.converting") == {"converting": None, "waiting": [], "last": None}


def test_how_fast_torrents_send_on_can_be_limited(opened: rpc.Server) -> None:
    from musicorg import torrents

    assert result(opened, "settings.get")["torrent_upload"] == "max"
    for limit in ("5", "3", "1", "none", "max"):
        assert result(opened, "settings.set", torrent_upload=limit)["torrent_upload"] == limit
    assert code(opened, "settings.set", torrent_upload="2") == rpc.USER_ERROR
    assert result(opened, "settings.get")["torrent_upload"] == "max"

    # What libtorrent is told: a rate, or for "none" no turn for anyone.
    assert torrents.upload_settings(None)["upload_rate_limit"] == 0  # its word for no limit
    assert torrents.upload_settings(3_000_000)["upload_rate_limit"] == 3_000_000
    assert torrents.upload_settings(0)["unchoke_slots_limit"] == 0
    assert torrents.upload_settings(None)["unchoke_slots_limit"] > 0

    # A player that's already running is told at once, and a new one starts with it.
    class Session:
        said: dict[str, int] = {}

        def apply_settings(self, settings: dict[str, int]) -> None:
            self.said = settings

    player = torrents.Player(config.app_dirs().cache)
    player._session = Session()
    opened._films = player
    result(opened, "settings.set", torrent_upload="1")
    assert player.upload == 1_000_000 and player._session.said["upload_rate_limit"] == 1_000_000
    result(opened, "settings.set", torrent_upload="none")
    assert player._session.said["unchoke_slots_limit"] == 0
    player._session = None
    opened._films = None
    result(opened, "settings.set", torrent_upload="5")
    assert opened._film_player().upload == 5_000_000
    opened._films = None


def test_try_again_reads_the_apps_own_add_ons_that_couldnt_be(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    from musicorg import addons

    asked: list[str] = []

    def http(url: str) -> Any:
        asked.append(url)
        raise addons.AddonError("It took too long to answer.")

    monkeypatch.setattr(addons, "_http", http)
    monkeypatch.setattr(addons, "_starting_missed", {})
    config.save_addons([
        {"id": "a.b", "name": "Films", "version": "1", "address": "https://x.invalid/manifest.json",
         "base": "https://x.invalid", "types": [], "resources": [], "catalogs": [], "adult": False},
    ], offered=list(addons.FIRST_STARTING))  # fmt: skip
    assert result(opened, "addon.list")["unread"] == ["anime"] and len(asked) == 1
    assert result(opened, "addon.list")["unread"] == ["anime"] and len(asked) == 1
    monkeypatch.setattr(addons, "_slow_until", {"x.invalid": 9e9})
    assert result(opened, "addon.list", again=True)["unread"] == ["anime"] and len(asked) == 2
    assert not addons._slow_until  # Try Again gives each its whole time
    # Every change to the list says it too, so the app never goes on by what it was before.
    marked = result(opened, "addon.mark", addon_id="a.b", adult=False)
    ordered = result(opened, "addon.order", addon_ids=["a.b"])
    assert marked["unread"] == ordered["unread"] == ["anime"]
    assert result(opened, "addon.remove", addon_id="a.b") == {"addons": [], "unread": ["anime"]}


def test_a_childs_engine_hides_adults_only_add_ons(opened: rpc.Server) -> None:
    from musicorg import addons

    config.save_addons([
        {"id": "a.b", "name": "Films", "version": "1", "address": "https://x.invalid/manifest.json",
         "base": "https://x.invalid", "types": [], "resources": [], "catalogs": [], "adult": False},
        {"id": "c.d", "name": "Grown", "version": "1", "address": "https://y.invalid/manifest.json",
         "base": "https://y.invalid", "types": [], "resources": [], "catalogs": [], "adult": True},
    ], offered=list(addons.STARTING))  # fmt: skip
    assert [a["name"] for a in result(opened, "addon.list")["addons"]] == ["Films", "Grown"]
    assert result(opened, "addon.list", again=True)["unread"] == []  # every one has been given
    assert result(opened, "addon.mark", addon_id="a.b", adult=True)["addons"][0]["adult"] is True
    result(opened, "addon.mark", addon_id="a.b", adult=False)
    result(opened, "kids.set", on=True)
    assert [a["name"] for a in result(opened, "addon.list")["addons"]] == ["Films"]
    assert code(opened, "addon.mark", addon_id="a.b", adult=True) == rpc.USER_ERROR
    result(opened, "kids.set", on=False)
    assert len(result(opened, "addon.list")["addons"]) == 2


def test_half_an_emoji_in_an_answer_is_still_an_answer(server: rpc.Server, out: Capture) -> None:
    """2026-12-24: a plugin that cuts its words at so many characters sent one, the answer
    couldn't be written, and the app waited for it for good."""
    server.methods["addon.catalog"] = lambda _: {"items": ["Caf\u00e9 \ud83c"]}
    result(server, "engine.hello", client="pytest")
    line = {"jsonrpc": "2.0", "id": 9, "method": "addon.catalog", "params": {}}
    server.handle_line(json.dumps(line).encode() + b"\n")
    until = time.monotonic() + 5
    while not (said := [m for m in out.lines() if m.get("id") == 9]):
        assert time.monotonic() < until, out.lines()
        time.sleep(0.01)
    assert said[0]["result"] == {"items": ["Caf\u00e9 ?"]}


def test_ways_to_play_are_told_as_each_add_on_answers(
    opened: rpc.Server, out: Capture, monkeypatch: pytest.MonkeyPatch
) -> None:
    from musicorg import addons

    offers = [{"name": "stream", "types": ["movie"], "id_prefixes": []}]
    config.save_addons([
        {"id": f"a.{name}", "name": name, "version": "1", "types": ["movie"], "catalogs": [],
         "address": f"https://{name}.invalid/manifest.json", "base": f"https://{name}.invalid",
         "resources": offers, "adult": name == "grown"}
        for name in ("one", "grown", "two", "three")
    ], offered=list(addons.STARTING))  # fmt: skip

    def http(url: str) -> Any:
        host = url[8:].split(".")[0]
        time.sleep({"one": 0.3, "two": 0.0, "three": 0.15}[host])
        if host == "three":
            raise addons.AddonError("three.invalid couldn't be reached.")
        return {"streams": [{"url": f"https://{host}.invalid/film.mp4", "name": "1080p"}]}

    monkeypatch.setattr(addons, "_http", http)
    asked = {"type": "movie", "id": "tt1"}
    whole = result(opened, "addon.streams", **asked)
    assert out.notes("addon.answered") == []  # an app that doesn't ask for them hears nothing
    assert result(opened, "addon.streams", **asked, token="t1") == whole
    told = out.notes("addon.answered")
    assert [(one["token"], one["place"], one["of"]) for one in told] == [
        ("t1", 1, 3), ("t1", 2, 3), ("t1", 0, 3),
    ]  # fmt: skip
    one, two = whole["sources"]
    assert [part["source"] for part in told] == [two, None, one]
    assert [part["problem"] for part in told] == [None, whole["problems"][0], None]
    # Try Again: one that was slow lately is given its whole time; otherwise it isn't.
    late = {"two.invalid": time.monotonic() + 300}
    monkeypatch.setattr(addons, "_slow_until", dict(late))
    result(opened, "addon.streams", **asked, again=False)
    assert addons._slow_until == late
    result(opened, "addon.streams", **asked, again=True)
    assert addons._slow_until == {}


def test_the_app_is_told_when_no_add_on_has_a_title(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-28: `has_none`, not to be taken for one that couldn't be asked."""
    asked = {"type": "series", "id": "tt1", "gone": ["org.gone"]}

    def saying(has_none: bool) -> Any:
        def details(*_: Any, gone: Any, **__: Any) -> Any:
            assert gone == ["org.gone"]  # who hasn't answered for a week, as the app says
            told = addons.AddonError("Not that one.")
            told.has_none = has_none
            raise told

        monkeypatch.setattr(addons, "details", details)
        return call(opened, "addon.details", **asked)["error"]

    assert saying(True) == {
        "code": rpc.USER_ERROR, "message": "Not that one.", "data": {"has_none": True}
    }  # fmt: skip
    assert saying(False) == {"code": rpc.USER_ERROR, "message": "Not that one."}


def test_a_childs_profile_downloads_nothing_for_adults(opened: rpc.Server) -> None:
    result(opened, "kids.set", on=True)
    for method, more in (("torrent.keep", {"info_hash": "ab" * 20}),
                         ("stream.keep", {"url": "https://x.invalid/a.mp4"})):  # fmt: skip
        reply = call(opened, method, title="A Film", kind="adult", **more)
        assert reply["error"]["code"] == rpc.USER_ERROR
        assert "isn't part of this profile" in reply["error"]["message"]


def test_the_browser_windows_pieces_have_a_lane_of_their_own() -> None:
    """2026-12-24: each piece, flushed right to the disk, held up everything else."""
    methods = {m for m in rpc.Server(io.BytesIO(), rpc.Writer(io.BytesIO())).methods
               if m.startswith("browser.")}  # fmt: skip
    assert methods == rpc.BROWSER_LANE
    assert {m for m, lane in rpc.LANE_OF.items() if lane == "browser"} == rpc.BROWSER_LANE


def test_a_list_by_two_genres_is_asked_on_with_its_reading(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    """`addon.catalog`'s `reading` (2026-11-11) is handed to the add-on reader as the last
    answer gave it, and anything that isn't one is taken as none."""
    from musicorg import addons

    given: list[Any] = []

    def catalog(addon: Any, kind: str, catalog_id: str, **asked: Any) -> dict[str, Any]:
        given.append(asked["reading"])
        return {"items": [], "more": True, "next_skip": 24, "reading": {"genre": None, "step": 3}}

    monkeypatch.setattr(addons, "named", lambda addon_id: {"id": addon_id})
    monkeypatch.setattr(addons, "catalog", catalog)
    asked = {"addon_id": "a.b", "type": "movie", "id": "top", "genre": "Crime", "also": ["War"]}
    answer = result(opened, "addon.catalog", **asked, skip=24, reading={"genre": None, "step": 3})
    assert answer["reading"] == {"genre": None, "step": 3}
    result(opened, "addon.catalog", **asked, reading={"genre": "War", "step": 50})
    result(opened, "addon.catalog", **asked)
    for wrong in ({"genre": 3, "step": 50}, {"genre": "War", "step": 0}, {"genre": "War"},
                  {"step": True}, "War", [50]):  # fmt: skip
        result(opened, "addon.catalog", **asked, reading=wrong)
    assert given == [{"genre": None, "step": 3}, {"genre": "War", "step": 50}] + [None] * 7


def test_the_caches_are_cleared_every_hour_sparing_what_is_in_use(
    server: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Since the bear in the menu bar, the engine runs from login for weeks: what has sat
    unused too long in the app's cache goes every hour, not only as the engine starts
    (2026-12-01); a film that's open stays, whatever its age."""
    from musicorg import torrents

    cache = config.app_dirs().cache
    old = time.time() - 3 * 86400

    def put(*parts: str) -> Path:
        path = cache.joinpath(*parts)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"x")
        for each in (path, path.parent):
            os.utime(each, (old, old))
        return path

    left = put("torrents", "Old Film", "film.mkv")
    playing = put("torrents", "Playing Film", "film.mkv")
    fetched = put("fetched", "abc.part")
    upload = put("uploads", "u1.part")

    class Player:  # the films open now, as `torrents.Player.sweep` spares them
        def sweep(self) -> int:
            return torrents.sweep(cache, skip=["Playing Film"])

        def stop(self) -> None:
            pass

    server._films = Player()  # type: ignore[assignment]
    server.sweep_caches()
    assert not left.parent.exists() and playing.exists()
    assert not fetched.exists() and not upload.exists()

    # As the engine starts, then every hour, until it stops.
    swept: list[float] = []
    monkeypatch.setattr(rpc, "SWEEP_EVERY_S", 0.05)
    monkeypatch.setattr(server, "sweep_caches", lambda films=True: swept.append(time.monotonic()))
    hourly = threading.Thread(target=server._sweep_every_hour)
    hourly.start()
    until = time.monotonic() + 10
    while len(swept) < 3 and time.monotonic() < until:
        time.sleep(0.02)
    server.stopping.set()
    hourly.join(5)
    assert len(swept) >= 3 and not hourly.is_alive()


def test_the_films_cache_waits_for_the_app_to_name_the_downloads_under_way(
    server: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    """As the engine starts, the films' cache isn't cleared until the app has said which
    torrents are being downloaded (2026-12-01): then it's cleared of the rest, theirs spared."""
    swept: list[tuple[str, tuple[str, ...]]] = []
    monkeypatch.setattr(
        rpc.torrents, "sweep", lambda cache, keeping=(): swept.append(("films", tuple(keeping)))
    )
    monkeypatch.setattr(rpc.fetch, "sweep", lambda cache: swept.append(("fetched", ())))
    monkeypatch.setattr(rpc.sharing, "sweep_uploads", lambda cache: swept.append(("uploads", ())))
    monkeypatch.setattr(rpc, "SWEEP_EVERY_S", 30.0)
    hourly = threading.Thread(target=server._sweep_every_hour)
    hourly.start()
    until = time.monotonic() + 5
    while len(swept) < 2 and time.monotonic() < until:
        time.sleep(0.02)
    assert [kind for kind, _ in swept] == ["fetched", "uploads"]  # not the films' yet

    result(server, "engine.hello", client="pytest", client_version="1")
    bad = call(server, "torrent.keeping", info_hashes=["not a torrent's id"])
    assert bad["error"]["code"] == rpc.INVALID_PARAMS
    kept = "AB" * 20
    assert result(server, "torrent.keeping", info_hashes=[kept, kept.lower()]) == {}
    until = time.monotonic() + 5
    while ("films", (kept.lower(),)) not in swept and time.monotonic() < until:
        time.sleep(0.02)
    assert ("films", (kept.lower(),)) in swept
    server.stopping.set()
    hourly.join(5)


def test_every_failed_download_can_be_tried_again_at_once(
    opened: rpc.Server, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """`queue.retry` with `failed`: each from its own job, in one new batch, and the queue
    is started. Those that need review too (2026-12-28: they stayed as they were)."""
    started: list[int] = []
    monkeypatch.setattr(opened, "start_queue", lambda: started.append(1))
    lib = opened._library()
    b = fileops.open_batch(lib, "download")
    payloads = [{"ops": [{"action": "download", "params": {"video_id": f"vid{n:08d}",
                                                           "playlist_id": "pl_1"}}]}
                for n in range(3)]  # fmt: skip
    ids = queue.add_jobs(lib, [{"batch_id": b.batch_id, "plan_id": "p_1", "kind": "download",
                                "item_id": None, "payload": p} for p in payloads])  # fmt: skip
    with open_queue(lib.paths, write=True) as store:
        for job_id, state in zip(ids, ("failed", "failed", "needs_review"), strict=True):
            store.update_job(job_id, "2026-12-23T00:00:00Z", state=state)
    answer = result(opened, "queue.retry", failed=True)
    states = sorted((d["state"], d["video_id"]) for d in answer["downloads"])
    assert states == [("queued", f"vid{n:08d}") for n in range(3)]
    assert started == [1]
    assert code(opened, "queue.retry", job_id=ids[0]) == rpc.NOT_FOUND  # cancelled now
    assert "queue.retry" in rpc.QUEUE_LANE


def test_an_index_that_cant_be_read_is_made_again_from_the_app(
    opened: rpc.Server, out: Capture, samples: dict[str, Path]
) -> None:
    """2026-12-23 (the audit): the app had no way to mend a damaged index (its page said to
    run a command in the Terminal). `library.rebuild` makes it again, as a job."""
    lib = opened._library()
    song = lib.paths.music / "Band" / "Song.m4a"
    song.parent.mkdir(parents=True)
    shutil.copyfile(samples["m4a"], song)
    lib.paths.index_file.write_bytes(b"cut short by a full disk " * 100)
    assert code(opened, "library.tracks") != 0  # can't be read
    result(opened, "library.rebuild")
    wait_job(opened)
    (finished,) = out.notes("job.finished")
    assert finished["ok"], finished
    assert finished["summary"]["library_tracks"] == 1
    said = [note["message"] for note in out.notes("job.progress")]
    assert any(m.startswith("Reading the library's songs: ") for m in said), said
    assert len(result(opened, "library.tracks")["tracks"]) == 1
    assert out.notes("library.changed")
    assert list(lib.paths.index_file.parent.glob("index.sqlite.damaged-*"))
    assert not opened._rebuilding.is_set()


def test_the_queue_waits_while_the_index_is_made_again(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls: list[str] = []

    def run(lib: Any, **kwargs: Any) -> queue.RunResult:
        calls.append("queue")
        return queue.RunResult("empty", "The queue is empty.")

    def rebuild(lib: Any, index: Any, **kwargs: Any) -> scan.RebuildResult:
        opened.start_queue()  # work given meanwhile: it waits for the rebuild
        alive = opened._queue_thread is not None and opened._queue_thread.is_alive()
        calls.append("rebuild, with the queue running" if alive else "rebuild")
        return scan.RebuildResult(0, scan.ScanResult())

    monkeypatch.setattr(queue, "run", run)
    monkeypatch.setattr(scan, "rebuild", rebuild)
    result(opened, "library.rebuild")
    wait_job(opened)
    wait_queue(opened)
    assert calls == ["rebuild", "queue"]


def test_the_computer_stays_awake_while_a_film_is_downloaded(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    """An hour's download, or a film converted overnight, stopped where it was when the
    computer went to sleep (2026-12-23)."""
    kept: list[str] = []

    @contextmanager
    def awake() -> Iterator[None]:
        kept.append("awake")
        yield
        kept.append("let go")

    def soon(wanted: list[str]) -> bool:
        until = time.monotonic() + 5
        while kept != wanted and time.monotonic() < until:
            time.sleep(0.005)
        return kept == wanted

    class Fetching:
        movies = None
        at_work: bool | None = True

        def keep(self, *args: Any, **how: Any) -> dict[str, Any]:
            return {}

        def busy(self) -> bool | None:
            return self.at_work

        def status(self, which: str) -> dict[str, Any]:
            return {}

        def stop_all(self) -> None:
            pass

    monkeypatch.setattr(tools, "keep_awake", awake)
    monkeypatch.setattr(tools.AwakeWhile, "LOOK_S", 0.01)
    monkeypatch.setattr(tools.AwakeWhile, "LINGER_S", 0.02)
    fetching = opened._fetcher = Fetching()  # type: ignore[assignment]
    address = "https://films.example/a.mp4"
    result(opened, "stream.status", url=address)
    time.sleep(0.05)
    assert kept == []  # only asked about
    result(opened, "stream.keep", url=address, title="A Film", year="1922")
    assert soon(["awake"])
    fetching.at_work = None
    assert soon(["awake", "let go"])


# ---- the songs looked at on the disk, behind the list (2026-12-23) ------------------------


@pytest.fixture
def one_song(opened: rpc.Server, samples: dict[str, Path], monkeypatch: pytest.MonkeyPatch) -> Path:
    """The library open with a song in it, and no wait before the disk is looked at."""
    monkeypatch.setattr(rpc, "LOOK_AFTER_S", 0.0)
    lib = opened._library()
    song = lib.paths.music / "Band" / "Song.m4a"
    song.parent.mkdir(parents=True)
    shutil.copyfile(samples["m4a"], song)
    with open_index(lib.paths, write=True) as index:
        scan.scan_library(lib, index)
    return song


def wait_look(srv: rpc.Server) -> None:
    if srv._look_thread is not None:
        srv._look_thread.join(10)
        assert not srv._look_thread.is_alive()


def test_songs_missed_are_looked_for_again_by_themselves(
    opened: rpc.Server, out: Capture, one_song: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23 (the second reader): the artist's folder was away as the disk was looked at,
    the app was told, and the songs stayed out of the list once it was back."""
    monkeypatch.setattr(browse, "AWAY_FOR_S", 1e-6)  # the next look is the second one
    turns = [threading.Event(), threading.Event()]  # when each look again may begin
    real_wait = opened.stopping.wait

    def wait(timeout: float | None = None) -> bool:
        if timeout in rpc.LOOK_FOR_MISSED_S:
            assert turns[rpc.LOOK_FOR_MISSED_S.index(timeout)].wait(10)
            return opened.stopping.is_set()
        return real_wait(timeout)

    monkeypatch.setattr(opened.stopping, "wait", wait)
    result(opened, "library.tracks")
    wait_look(opened)
    assert opened._missed_thread is None  # nothing missed: not looked again

    away = one_song.parent.with_name("Away")
    one_song.parent.rename(away)
    assert len(result(opened, "library.tracks", look=True)["tracks"]) == 1  # no telling yet
    missed = opened._missed_thread
    assert missed is not None and out.notes("library.changed") == []
    time.sleep(0.05)  # (Windows' clock goes on 16 ms at a time)
    turns[0].set()
    until = time.monotonic() + 10
    while len(out.notes("library.changed")) < 1:  # still away: it's said to have gone
        assert time.monotonic() < until
        time.sleep(0.01)
    assert result(opened, "library.tracks")["tracks"] == []
    away.rename(one_song.parent)
    turns[1].set()
    missed.join(10)
    assert out.notes("library.changed") == [{"tracks_added": 0, "tracks_changed": 1}] * 2
    assert len(result(opened, "library.tracks")["tracks"]) == 1
    wait_look(opened)


def test_the_disk_is_looked_at_behind_the_list_and_a_difference_is_said_once(
    opened: rpc.Server, out: Capture, one_song: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    assert len(result(opened, "library.tracks")["tracks"]) == 1
    wait_look(opened)
    assert opened._looked is not None and out.notes("library.changed") == []  # nothing to say
    one_song.unlink()  # by hand, in the Finder
    assert len(result(opened, "library.tracks")["tracks"]) == 1
    wait_look(opened)
    assert out.notes("library.changed") == []  # not within a minute of the last look
    monkeypatch.setattr(rpc, "LOOK_EVERY_S", 0.0)
    monkeypatch.setattr(rpc, "LOOK_REST", 0.0)
    result(opened, "library.tracks")
    wait_look(opened)
    assert out.notes("library.changed") == [{"tracks_added": 0, "tracks_changed": 1}]
    assert result(opened, "library.tracks")["tracks"] == []  # the app reads the list again
    wait_look(opened)
    assert len(out.notes("library.changed")) == 1  # and that starts nothing round again


def test_a_look_that_took_long_isnt_soon_begun_again(opened: rpc.Server, one_song: Path) -> None:
    opened._looked = (time.monotonic() - 100, 10.0)
    result(opened, "library.tracks")
    assert opened._look_thread is None
    opened._looked = (time.monotonic() - 201, 10.0)
    result(opened, "library.tracks")
    assert opened._look_thread is not None
    wait_look(opened)


def test_refresh_looks_at_the_disk_first_and_holds_nothing_up(
    opened: rpc.Server, out: Capture, one_song: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    result(opened, "library.tracks")
    wait_look(opened)
    one_song.unlink()
    let_go, real = threading.Event(), browse.check
    monkeypatch.setattr(browse, "check", lambda *a, **more: (let_go.wait(10), real(*a, **more))[1])

    def send(number: int, method: str, **params: Any) -> None:
        line = {"jsonrpc": "2.0", "id": number, "method": method, "params": params}
        opened.handle_line(json.dumps(line).encode() + b"\n")

    def answer(number: int) -> Any:
        return next((m["result"] for m in out.lines() if m.get("id") == number), None)

    send(71, "library.tracks", look=True)
    send(72, "library.tracks")  # answered from the index meanwhile
    assert len(answer(72)["tracks"]) == 1 and answer(71) is None
    let_go.set()
    until = time.monotonic() + 10
    while answer(71) is None:
        assert time.monotonic() < until, out.lines()
        time.sleep(0.01)
    assert answer(71)["tracks"] == []


def test_there_is_one_look_at_a_time_and_refresh_takes_its_place(
    opened: rpc.Server, one_song: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    at_once, most, ended = [0], [0], []
    began = threading.Event()

    def check(lib: Any, index: Any, stop: Any, **_: bool) -> browse.Look | None:
        at_once[0] += 1
        most[0] = max(most[0], at_once[0])
        began.set()
        until = time.monotonic() + (10 if not ended else 0)
        while time.monotonic() < until and not stop():
            time.sleep(0.01)
        ended.append(stop())
        at_once[0] -= 1
        return None if ended[-1] else browse.Look(0, missing=False)

    monkeypatch.setattr(browse, "check", check)
    result(opened, "library.tracks")
    assert began.wait(5)
    behind = opened._look_thread
    result(opened, "library.tracks")
    assert opened._look_thread is behind  # one is under way
    result(opened, "library.tracks", look=True)
    wait_look(opened)
    assert ended == [True, False] and most == [1]


def test_a_look_ends_when_the_engine_stops_or_the_index_is_made_again(
    opened: rpc.Server, out: Capture, one_song: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    began, ended = threading.Event(), []

    def check(lib: Any, index: Any, stop: Any, **_: bool) -> browse.Look | None:
        began.set()
        until = time.monotonic() + 10
        while not stop():
            assert time.monotonic() < until
            time.sleep(0.01)
        ended.append(opened.lib is not None)  # the library's still open
        return None

    monkeypatch.setattr(browse, "check", check)
    result(opened, "library.tracks")
    assert began.wait(5)
    result(opened, "library.rebuild")
    wait_job(opened)
    assert ended == [True] and out.notes("job.finished")[-1]["ok"]
    began.clear()
    opened._look_again(0)
    assert began.wait(5)
    opened.shutdown()
    assert ended == [True, True]


def test_a_look_up_has_the_disk_looked_at_once_an_hour(
    opened: rpc.Server, one_song: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setitem(opened.methods, "discover.suggest", lambda _: {})
    result(opened, "discover.suggest")
    assert opened._look_thread is not None
    wait_look(opened)
    first = opened._look_thread
    opened._looked = (time.monotonic() - 1800, 0.1)
    result(opened, "discover.suggest")
    assert opened._look_thread is first
    opened._looked = (time.monotonic() - 3700, 0.1)
    result(opened, "discover.suggest")
    assert opened._look_thread is not first
    wait_look(opened)


def test_the_whole_stop_keeps_to_one_limit_and_the_watching_is_written_before_the_films(
    server: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-25: the lanes were waited for one after another before the limit was counted,
    and the watching was written after libtorrent had ended, a minute on a slow disk."""
    result(server, "engine.hello", client="pytest")
    go_on = threading.Event()
    for method in ("torrent.keep", "plan.apply", "records.copy", "watching.sent"):
        monkeypatch.setitem(server.methods, method, lambda params: go_on.wait(20))
        line = {"jsonrpc": "2.0", "id": method, "method": method, "params": {}}
        server.handle_line(json.dumps(line).encode() + b"\n")
    monkeypatch.setattr(rpc, "FILM_DRAIN_S", 0.5)
    monkeypatch.setattr(rpc, "SHUTDOWN_GRACE_S", 0.5)
    sharing.set_watching("default", {})
    sharing.flush()
    sharing.set_watching("another", {})  # written within the minute, or at the stop
    said: list[str] = []
    drained: list[float] = []

    def films() -> None:
        drained.append(time.monotonic() - began)
        said.append("films" if "another" in config.load_watching()["given"] else "unwritten")

    server.on_stopping = lambda: said.append(f"counted, {server.stopping.is_set()}")
    monkeypatch.setattr(server, "_stop_films", films)
    began = time.monotonic()
    server.shutdown()
    go_on.set()
    assert said == ["counted, False", "films"]
    assert drained[0] < 1.5  # half a second for the four of them, not for each


def test_two_films_converted_at_once_are_given_to_one_converter(
    opened: rpc.Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    made: list[object] = []

    class Slow:
        def __init__(self, cache: Path) -> None:
            time.sleep(0.2)
            made.append(self)

        def start(self, film: Path, folders: list[Path], **more: Any) -> dict[str, Any]:
            return {"needed": True}

        def stop(self) -> None: ...

    monkeypatch.setattr(rpc.convert, "Converter", Slow)
    asked = [
        threading.Thread(target=opened.media_convert, args=({"path": f"/{n}.mkv"},))
        for n in range(2)
    ]
    for one in asked:
        one.start()
    for one in asked:
        one.join(10)
    assert len(made) == 1
    opened._converter = None


def test_the_queue_starts_whatever_goes_wrong_with_the_songs_waiting_for_a_playlist(
    server: rpc.Server, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    started: list[bool] = []
    monkeypatch.setattr(server, "start_queue", lambda: started.append(True))

    def broken(lib: Any) -> Any:
        raise KeyError("a record of another shape")

    monkeypatch.setattr(rpc.listening, "all_waiting", broken)
    result(server, "engine.hello", client="pytest")
    assert result(server, "library.open", root=str(root)) == {"status": "open"}
    assert started == [True]


def test_a_swap_held_back_is_told_when_its_time_comes() -> None:
    """2026-12-30: a song swapped within half a minute of the last telling was told with a later
    one, or as the run ended, and until then it was passed over under its old name."""
    told: list[float] = []
    telling = rpc._Telling(0.3, lambda: told.append(time.monotonic()))
    telling()
    assert len(told) == 1  # the first at once
    telling()
    telling()
    assert len(told) == 1
    deadline = time.monotonic() + 5
    while len(told) < 2 and time.monotonic() < deadline:
        time.sleep(0.01)
    assert len(told) == 2 and told[1] - told[0] >= 0.29  # both held back, told once
    telling()
    telling.settle()  # the end of the run tells it all
    time.sleep(0.4)
    assert len(told) == 2
