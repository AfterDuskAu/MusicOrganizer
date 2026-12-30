"""sharing (2026-10-16): what's watched, and films, for a video app on a paired device.

A device paired with any profile on this computer may give the computer its watching and
ask for its profile's, list the films in the Movies folder and fetch one, and send a film
of its own, which is copied into the Movies folder once it has all arrived. The music's
requests still answer only the devices of the profile whose library is shared.

Every share here listens on this computer's own loopback address only (conftest), and is
asked over real HTTP. No address, pairing code or key is written in this file: each is
made while the test runs.
"""

from __future__ import annotations

import errno
import hashlib
import http.client
import io
import json
import logging
import os
import socket
import threading
import time
import unicodedata
from collections.abc import Iterator
from contextlib import suppress
from dataclasses import replace
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any
from urllib.parse import quote

import pytest
from conftest import LOOPBACK
from test_rpc import (  # noqa: F401  (fixtures)
    Capture,
    call,
    code,
    opened,
    out,
    result,
    root,
    server,
)
from test_sharing import Awake, ask, before_long, fetch, filled, keep, kept, paired, the_list
from test_sharing import share as share  # noqa: F401  (a fixture)

from musicorg import config, fileops, naming, rpc, sharing, tools
from musicorg.errors import ConfigError, FileOperationError, OutsideLibraryError, UserError
from musicorg.library import Library

_ = filled  # a fixture, used by `share`

KID = "kid-profile"  # another profile on the same computer
FILM = b"a made-up film, " * 4096  # 64 KiB


def paired_with(share: sharing.Share, monkeypatch: pytest.MonkeyPatch, profile: str) -> str:
    """Pair a device while `profile` is the one open in the app, as a video app is paired
    with its owner's profile; then the share's own profile is open again."""
    monkeypatch.setenv(config.PROFILE_ENV, profile)
    try:
        return paired(share, "iPad")
    finally:
        monkeypatch.delenv(config.PROFILE_ENV)


def title(number: int, **more: Any) -> dict[str, Any]:
    return {"id": f"tt{number:07d}", "type": "movie", "name": f"Made-up Film {number}", **more}


WATCHING = {
    "watchlist": [title(1, poster="https://pictures.example/1.jpg", year="2020"),
                  {"id": "tt0000002", "type": "series", "name": "A Made-up Show",
                   "genres": ["Drama"]}],
    "watched": [{"id": "tt0000002:1:1", "at": "2025-10-15T20:00:00Z"}],
    "progress": [{"id": "tt0000002", "type": "series", "name": "A Made-up Show",
                  "episode": "tt0000002:1:2", "detail": "S1 E2 · Its Title", "seconds": 600,
                  "length": 2400.5, "at": "2025-10-15T21:00:00Z"}],
}  # fmt: skip


def send_watching(share: sharing.Share, key: str, body: Any) -> tuple[int, Any]:
    return ask(share, "/sync/v1/watching", key=key, body=body)


def raw(share: sharing.Share, method: str, path: str, data: bytes, headers: dict[str, str]) -> Any:
    """A request sent as these very bytes: (status, the JSON answer)."""
    assert share.port is not None
    conn = http.client.HTTPConnection(LOOPBACK, share.port, timeout=30)
    conn.request(method, path, data, headers)
    response = conn.getresponse()
    answer = json.loads(response.read())
    conn.close()
    return response.status, answer


def start(share: sharing.Share, key: str, **film: Any) -> tuple[int, Any]:
    about = {"kind": "movie", "title": "A Made-up Film", "year": 2021, "type": "mkv",
             "size": len(FILM), **film}  # fmt: skip
    return ask(share, "/sync/v1/uploads", key=key, body=about)


def put(
    share: sharing.Share, key: str, upload: str, first: int, data: bytes, size: int = len(FILM)
) -> tuple[int, Any]:
    """One part of a film, as a device sends it."""
    last = first + len(data) - 1
    return raw(share, "PUT", "/sync/v1/uploads/" + upload, data, {
        "Authorization": "Bearer " + key, "Content-Type": "application/octet-stream",
        "Content-Range": f"bytes {first}-{last}/{size}",
    })  # fmt: skip


def written_watching() -> dict[str, Any]:
    """watching.json as the engine has written it (it's kept in memory, and what the app
    gives is written within a minute: `sharing.flush` writes it now)."""
    sharing.flush()
    return config.load_watching()


def counted_watching_writes(monkeypatch: pytest.MonkeyPatch) -> list[Path | None]:
    """Each write of watching.json from now on, by where it went."""
    writes: list[Path | None] = []
    real = config.save_watching_text

    def counting(text: str, path: Path | None = None) -> None:
        writes.append(path)
        real(text, path=path)

    monkeypatch.setattr(config, "save_watching_text", counting)
    return writes


def rewritten_watching(kept: dict[str, Any]) -> None:
    """watching.json changed by hand, as an older engine left it, and read again as a newly
    started engine would."""
    config.save_watching(kept)
    sharing._watching_file["kept"] = None


def uploads() -> Path:
    return config.app_dirs().cache / fileops.UPLOADS_DIR


def movies() -> Path:
    return config.media_folders()["movies"]


# ---- hello ---------------------------------------------------------------------------------


def test_hello_says_what_a_video_app_may_ask_and_whether_a_device_is_known(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    hello = ask(share, "/sync/v1/hello")[1]
    assert hello["accepts"] == ["changes", "favourites", "plays", "playlists", "watching",
                                "watching_wait", "setup", "plugins", "forget"]  # fmt: skip
    assert (hello["paired"], hello["known"]) == (False, False)
    share.films = True
    accepts = ask(share, "/sync/v1/hello")[1]["accepts"]
    assert accepts[-6:] == ["watching_wait", "films", "device_films", "setup", "plugins", "forget"]

    mine, theirs = paired(share), paired_with(share, monkeypatch, KID)
    for key, paired_here in ((mine, True), (theirs, False)):
        said = ask(share, "/sync/v1/hello", key=key)[1]
        assert (said["paired"], said["known"]) == (paired_here, True)
    assert ask(share, "/sync/v1/hello", key=theirs + "x")[1]["known"] is False
    # Unpaired from its own profile, it's known nowhere.
    (gone,) = config.load_devices(KID)
    sharing.forget(gone["id"], profile=KID)
    assert ask(share, "/sync/v1/hello", key=theirs)[1]["known"] is False


# ---- which profile -------------------------------------------------------------------------


def test_a_device_of_another_profile_gets_only_a_video_apps_requests(
    share: sharing.Share, filled: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    keep(movies(), "A Film (2020).mp4", b"film bytes")
    share.films = True
    mine, theirs = paired(share), paired_with(share, monkeypatch, KID)
    song = the_list(share, mine)["tracks"][0]["audio"]

    # The music is the open profile's: another profile's device isn't paired for it.
    for path in ("/sync/v1/library", "/sync/v1/files/" + quote(song["id"], safe=""),
                 "/sync/v1/whatever"):  # fmt: skip
        status, answer = ask(share, path, key=theirs)
        assert status in (401, 404) and answer["error"] in ("not_paired", "not_found"), path
    assert ask(share, "/sync/v1/library", key=theirs)[0] == 401
    status, answer = ask(share, "/sync/v1/changes", key=theirs, body={"changes": []})
    assert (status, answer["error"]) == (401, "not_paired")

    # What a video app asks for, it's given: films, a film's bytes, its own watching.
    films = ask(share, "/sync/v1/films", key=theirs)[1]
    assert [m["title"] for m in films["movies"]] == ["A Film (2020)"]
    assert fetch(share, theirs, films["movies"][0]["video"]) == b"film bytes"
    sharing.set_watching(KID, WATCHING)
    sharing.set_watching(config.current_profile(), {"watchlist": [title(9)]})
    assert ask(share, "/sync/v1/watching", key=theirs)[1]["watchlist"][0]["id"] == "tt0000001"
    assert ask(share, "/sync/v1/watching", key=mine)[1]["watchlist"][0]["id"] == "tt0000009"
    assert start(share, theirs)[0] == 200

    # A song's file is never a film's, whatever key asks: only the open profile's gets it.
    status, answer = ask(share, "/sync/v1/files/" + quote(song["id"], safe=""), key=theirs)
    assert (status, answer["error"]) == (404, "not_found")
    assert fetch(share, mine, song)


def test_a_video_apps_requests_keep_the_computer_awake(
    filled: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    awake = Awake()
    monkeypatch.setattr(tools, "keep_awake", awake)
    monkeypatch.setattr(sharing, "AWAKE_CHECK_S", 0.01)
    share = sharing.Share(filled, films=True)
    share.start()
    try:
        ask(share, "/sync/v1/watching", key="not-a-key-" + "x" * 20)
        ask(share, "/sync/v1/films")
        time.sleep(0.1)
        assert awake.kept == 0  # nobody without a key keeps it awake
        theirs = paired_with(share, monkeypatch, KID)
        ask(share, "/sync/v1/films", key=theirs)
        assert before_long(lambda: awake.kept == 1)
    finally:
        share.stop()


def test_a_device_of_another_profile_can_forget_the_computer(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    mine, theirs = paired(share), paired_with(share, monkeypatch, KID)
    status, answer = ask(share, "/sync/v1/forget", key=theirs, body={})
    assert (status, answer) == (200, {"forgotten": True})
    assert config.load_devices(KID) == []
    assert len(sharing.devices()) == 1 and ask(share, "/sync/v1/hello", key=mine)[1]["paired"]


# ---- what's watched ------------------------------------------------------------------------


def test_only_the_agreements_fields_are_kept_checked_and_cut() -> None:
    now = datetime(2026, 10, 16, 12, 0, tzinfo=UTC)
    sent = {
        "watchlist": [
            title(1, poster="https://pictures.example/1.jpg", posterShape="landscape",
                  year=2020, genres=[f"Genre {n}" * 10 for n in range(30)], anime=True,
                  stream={"infoHash": "made-up"}, url="https://elsewhere.example/play"),
            title(2, poster="http://pictures.example/2.jpg", posterShape="not a shape!"),
            title(1, name="The same id again"),  # once: the first
            {"id": "kitsu:1", "type": "anime", "name": "A Made-up Anime"},
            {"id": "a" * 101, "type": "movie", "name": "An id too long"},
            {"id": "tt0000003", "type": "channel", "name": "Not a title"},
            {"id": "tt0000004", "type": "movie", "name": "  "},
            {"id": "tt0000005", "type": "movie", "name": "N" * 400 + "\x00\ud800"},
            "not a title", None, 7,
        ],
        "watched": [
            {"id": "tt0000002:1:1", "at": "2026-10-15T20:00:00.250+02:00"},
            {"id": "tt0000002:1:1", "at": "2026-10-01T00:00:00Z"},  # once: the first
            {"id": "tt0000002:1:2", "at": "2099-01-01T00:00:00Z"},  # later than now: now
            {"id": "tt0000002:1:3", "at": "not a time"},
            {"id": "tt0000002:1:4"},
            {"id": "tt0000002:1:5", "at": "0001-01-01T00:00:00Z"},
            {"id": " tt0000006", "at": "2026-10-15T20:00:00Z"},
        ],
        "progress": [
            {"id": "tt0000002", "type": "series", "name": "Show", "episode": "tt0000002:1:2",
             "seconds": 60, "length": 2400, "at": "2026-10-15T20:00:00Z", "extra": True,
             "title": title(2, type="series")},
            {"id": "tt0000002", "type": "series", "name": "Show", "episode": "tt0000002:1:5",
             "seconds": 30.5, "length": 2400, "at": "2026-10-15T21:00:00Z"},  # later: wins
            {"id": "tt0000007", "type": "movie", "name": "NaN", "seconds": float("nan"),
             "length": 1, "at": "2026-10-15T20:00:00Z"},
            {"id": "tt0000008", "type": "movie", "name": "Bool", "seconds": True,
             "length": 1, "at": "2026-10-15T20:00:00Z"},
            {"id": "tt0000009", "type": "movie", "name": "Too long", "seconds": 1,
             "length": 10**9, "at": "2026-10-15T20:00:00Z"},
            {"id": "tt0000010", "type": "movie", "name": "No time", "seconds": 1, "length": 2},
        ],
        "somethingElse": ["never kept"],
    }  # fmt: skip
    checked = sharing.check_watching(sent, now=now)
    assert set(checked) == {
        "watchlist", "watched", "progress", "thumbsDown", "hidden", "takenOff",
    }  # fmt: skip

    first, second, anime, cut = checked["watchlist"]
    genres = [(f"Genre {n}" * 10)[:50].rstrip() for n in range(20)]  # 20, of 50 characters
    assert first == {"id": "tt0000001", "type": "movie", "name": "Made-up Film 1",
                     "poster": "https://pictures.example/1.jpg", "posterShape": "landscape",
                     "year": "2020", "genres": genres, "anime": True}  # fmt: skip
    assert second == {"id": "tt0000002", "type": "movie", "name": "Made-up Film 2"}
    assert anime == {"id": "kitsu:1", "type": "series", "name": "A Made-up Anime", "anime": True}
    assert cut["id"] == "tt0000005" and cut["name"] == "N" * 300

    assert checked["watched"] == [
        {"id": "tt0000002:1:1", "at": "2026-10-15T18:00:00Z"},
        {"id": "tt0000002:1:2", "at": "2026-10-16T12:00:00Z"},
    ]
    (line,) = checked["progress"]
    assert line == {"id": "tt0000002", "type": "series", "name": "Show", "seconds": 30.5,
                    "length": 2400.0, "at": "2026-10-15T21:00:00Z",
                    "episode": "tt0000002:1:5"}  # fmt: skip
    # What's kept can always be written as JSON a device reads: no NaN, no lone surrogate.
    json.dumps(checked, allow_nan=False).encode("utf-8")


def test_a_device_sends_its_watching_and_the_app_takes_it(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    told: list[str] = []
    share._watched = told.append
    theirs = paired_with(share, monkeypatch, KID)
    status, answer = send_watching(share, theirs, WATCHING)
    assert (status, answer) == (200, {"taken": True})
    assert told == [KID]
    (sent,) = sharing.sent_watching()
    (device,) = config.load_devices(KID)
    assert (sent["profile"], sent["device"], sent["kind"]) == (KID, device["id"], "iPad")
    # Nothing of hearts: it said nothing of them (an app from before they travelled).
    assert sent["watching"] == sharing.check_watching(WATCHING)
    assert "hearts" not in sent["watching"]
    assert sent["id"].startswith("w_") and sent["at"]

    # A newer sending replaces the one the app hasn't taken; another device's stays.
    again = {**WATCHING, "watchlist": [title(5)]}
    assert send_watching(share, theirs, again) == (200, {"taken": True})
    (newer,) = sharing.sent_watching()
    assert newer["id"] != sent["id"] and newer["watching"]["watchlist"] == [title(5)]
    mine = paired(share)
    assert send_watching(share, mine, {"watched": []})[0] == 200
    assert [s["profile"] for s in sharing.sent_watching()] == [KID, config.current_profile()]
    # The app letting go of the older one doesn't let go of the newer.
    assert sharing.done_watching([sent["id"]]) == 2
    assert sharing.done_watching([newer["id"]]) == 1
    assert told == [KID, KID, config.current_profile()]


def test_a_devices_watching_is_checked_before_any_is_kept(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    theirs = paired_with(share, monkeypatch, KID)
    sent = {"Authorization": "Bearer " + theirs, "Content-Type": "application/json"}
    for data in (b"not json", b"[1, 2]", b'"watching"', b"\xff\xfe", b"[" * 100_000,
                 b'{"watchlist": "all"}', b'{"progress": {"id": "x"}}'):  # fmt: skip
        status, answer = raw(share, "POST", "/sync/v1/watching", data, sent)
        assert (status, answer["error"]) == (400, "bad_request"), data[:20]
    for too_many in ({"watchlist": [title(1)] * (sharing.MOST_TITLES + 1)},
                     {"progress": [{}] * (sharing.MOST_PROGRESS + 1)},
                     {"watched": [{}] * (sharing.MOST_WATCHED + 1)},
                     {"thumbsDown": [title(1)] * (sharing.MOST_TITLES + 1)},
                     {"hearts": [title(1)] * (sharing.MOST_TITLES + 1)}):  # fmt: skip
        status, answer = send_watching(share, theirs, too_many)
        assert (status, answer["error"]) == (413, "bad_request")
        assert "at most" in answer["message"]
    big = b'{"watched": [' + b'{"id": "tt1", "at": "2026-10-15T20:00:00Z"},' * 200_000 + b"{}]}"
    assert len(big) > sharing.MAX_WATCHING_BODY
    status, answer = raw(share, "POST", "/sync/v1/watching", big, sent)
    assert (status, answer["error"]) == (413, "bad_request")
    assert sharing.sent_watching() == []
    # Without a key, nothing is looked at; with nothing in it, it's an empty watching.
    status, answer = send_watching(share, "not-a-key-" + "x" * 20, WATCHING)
    assert (status, answer["error"]) == (401, "not_paired")
    assert raw(share, "POST", "/sync/v1/watching", b"", sent)[0] == 200
    (empty,) = sharing.sent_watching()
    assert empty["watching"] == {
        "watchlist": [],
        "watched": [],
        "progress": [],
        "thumbsDown": [],
        "hidden": [],
        "takenOff": [],
    }


def test_a_profiles_watching_is_given_as_the_app_last_gave_it(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    theirs = paired_with(share, monkeypatch, KID)
    status, answer = ask(share, "/sync/v1/watching", key=theirs)
    assert (status, answer["error"]) == (500, "unavailable")  # the app hasn't given it yet
    revision = sharing.set_watching(KID, WATCHING)
    status, given = ask(share, "/sync/v1/watching", key=theirs)
    assert status == 200
    checked = sharing.check_watching(WATCHING)
    assert given == {"format": 1, "revision": revision, **checked}
    assert (config.load_devices(KID)[0]["last_synced"] or "") != ""
    # Its revision changes when it does, and only then.
    assert sharing.set_watching(KID, WATCHING) == revision
    assert sharing.set_watching(KID, {**WATCHING, "watched": []}) != revision


def test_what_was_sent_waits_across_a_restart(
    share: sharing.Share, filled: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    theirs = paired_with(share, monkeypatch, KID)
    sharing.set_watching(KID, WATCHING)
    assert send_watching(share, theirs, {"watchlist": [title(5)]})[0] == 200
    share.stop()
    sharing.flush()  # as the engine stops
    sharing._watching_file["kept"] = None  # and a new one starts
    again = sharing.Share(filled)
    again.start()
    try:
        (sent,) = sharing.sent_watching()
        assert sent["watching"]["watchlist"] == [title(5)]
        assert ask(again, "/sync/v1/watching", key=theirs)[1]["watchlist"][0]["id"] == "tt0000001"
    finally:
        again.stop()
    # It's kept in the app's settings folder, readable by this user only, with no key.
    kept_at = config.watching_path()
    assert kept_at.parent == config.app_dirs().config
    if os.name != "nt":
        assert kept_at.stat().st_mode & 0o077 == 0
    text = kept_at.read_text(encoding="utf-8")
    assert theirs not in text and hashlib.sha256(theirs.encode()).hexdigest() not in text


def test_what_a_device_sent_is_on_the_disk_before_it_is_told_and_survives_a_crash(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23: watching.json is kept in memory, but a device told its watching was kept
    never loses it, whatever happens to the engine after."""
    theirs = paired_with(share, monkeypatch, KID)
    assert send_watching(share, theirs, {"watchlist": [title(5)]})[0] == 200
    (on_disk,) = config.load_watching()["sent"]  # read from the file, with nothing flushed
    assert on_disk["watching"]["watchlist"] == [title(5)]
    sharing._watching_file["kept"] = None  # the engine stops with no time to write anything
    (sent,) = sharing.sent_watching()
    assert sent["watching"]["watchlist"] == [title(5)]


def test_the_same_watching_given_again_writes_nothing_and_tells_nobody(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    writes = counted_watching_writes(monkeypatch)
    revision = sharing.set_watching(KID, WATCHING)
    news = sharing._watching_news[0]
    sharing.flush()
    assert len(writes) == 1
    for _ in range(5):
        assert sharing.set_watching(KID, WATCHING) == revision
    sharing.flush()
    assert len(writes) == 1 and sharing._watching_news[0] == news


def test_what_the_app_gives_is_written_within_a_minute_and_as_the_engine_stops(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    theirs = paired_with(share, monkeypatch, KID)
    first = sharing.set_watching(KID, WATCHING)
    # The first change after a quiet minute is written at once (on a thread of its own).
    deadline = time.monotonic() + 10
    while config.load_watching()["given"].get(KID, {}).get("revision") != first:
        assert time.monotonic() < deadline, "the first watching given wasn't written"
        time.sleep(0.05)
    # The next, within the minute, waits for it: devices are given it from memory meanwhile.
    second = sharing.set_watching(KID, {**WATCHING, "watched": []})
    time.sleep(0.3)
    assert config.load_watching()["given"][KID]["revision"] == first
    assert ask(share, "/sync/v1/watching", key=theirs)[1]["revision"] == second
    sharing.flush()  # the engine stops: it's written
    assert config.load_watching()["given"][KID]["revision"] == second
    # And within the minute, by itself.
    monkeypatch.setattr(sharing, "WATCHING_SAVE_S", 0.2)
    third = sharing.set_watching(KID, {**WATCHING, "watchlist": []})
    deadline = time.monotonic() + 10
    # (Read at the very moment it's replaced, Windows refuses it: that's nothing yet, not a fault.)
    while config.load_watching()["given"].get(KID, {}).get("revision") != third:
        assert time.monotonic() < deadline, "a watching given wasn't written within its time"
        time.sleep(0.05)


def test_a_sending_the_app_has_had_is_not_kept_again(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23: a device sends all it has every two minutes, nearly always the same. The
    same again, with nothing new given to its profile since the app took it, is let go."""
    told: list[str] = []
    share._watched = told.append
    theirs = paired_with(share, monkeypatch, KID)
    sharing.set_watching(KID, WATCHING)
    sent = {"watchlist": [title(5)]}
    assert send_watching(share, theirs, sent) == (200, {"taken": True})
    (one,) = sharing.sent_watching()
    assert sharing.done_watching([one["id"]]) == 0
    writes = counted_watching_writes(monkeypatch)
    sharing.flush()
    writes.clear()
    # The same again: answered as taken, but not kept, not written, and the app isn't told.
    assert send_watching(share, theirs, sent) == (200, {"taken": True})
    assert sharing.sent_watching() == [] and writes == [] and told == [KID]
    # Something else from it is kept, and so is the first again after it (it's the newest).
    assert send_watching(share, theirs, {"watchlist": [title(6)]})[0] == 200
    assert send_watching(share, theirs, sent)[0] == 200
    (waiting,) = sharing.sent_watching()
    assert waiting["watching"]["watchlist"] == [title(5)] and told == [KID, KID, KID]
    assert sharing.done_watching([waiting["id"]]) == 0
    # Once the app gives the profile something new, the same sending is the app's to see again.
    sharing.set_watching(KID, {**WATCHING, "watched": []})
    assert send_watching(share, theirs, sent)[0] == 200
    assert len(sharing.sent_watching()) == 1 and told[-1] == KID and len(told) == 4
    # A sending kept by an engine before this one, taken by the app now, counts the same.
    (again,) = sharing.sent_watching()
    sharing.flush()
    sharing._watching_file["kept"] = None
    sharing._sent_revisions.clear()
    assert sharing.done_watching([again["id"]]) == 0
    assert send_watching(share, theirs, sent)[0] == 200
    assert sharing.sent_watching() == []


def test_a_sync_that_changes_nothing_writes_nothing(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """2026-12-23: a device's sync every two minutes wrote watching.json, devicefilms.json
    and devices.json each time, and five lines into the log."""
    share.films = True
    theirs = paired_with(share, monkeypatch, KID)
    sharing.set_watching(KID, WATCHING)
    films = {"films": [device_film("dl-1")]}
    clock = iter(f"2026-12-23T01:{minute:02d}:00Z" for minute in range(60))
    monkeypatch.setattr(sharing, "_now", lambda: next(clock))
    saved: dict[str, int] = {"devices": 0, "films": 0}
    for name, kind in (("save_devices", "devices"), ("save_device_films", "films")):
        real = getattr(config, name)

        def counting(*args: Any, _real: Any = real, _kind: str = kind, **kwargs: Any) -> Any:
            saved[_kind] += 1
            return _real(*args, **kwargs)

        monkeypatch.setattr(config, name, counting)

    def sync() -> None:
        assert ask(share, "/sync/v1/watching", key=theirs)[0] == 200
        assert send_watching(share, theirs, {"watchlist": [title(5)]})[0] == 200
        assert ask(share, "/sync/v1/device-films", key=theirs, body=films)[0] == 200
        assert ask(share, "/sync/v1/films", key=theirs)[0] == 200
        assert ask(share, "/sync/v1/plugins", key=theirs)[0] == 200
        assert ask(share, "/sync/v1/tmdb", key=theirs)[0] == 200
        for one in sharing.sent_watching():
            sharing.done_watching([one["id"]])

    with caplog.at_level(logging.INFO, logger="musicorg.sharing"):
        sync()
    first = [r.getMessage() for r in caplog.records if r.levelno >= logging.INFO]
    assert saved == {"devices": 1, "films": 1}
    routine = ("sent what", "said which", "given the list", "asked for the")
    assert sum(any(part in line for part in routine) for line in first) == 5
    caplog.clear()
    with caplog.at_level(logging.INFO, logger="musicorg.sharing"):
        sync()
    assert saved == {"devices": 1, "films": 1}
    assert [r.getMessage() for r in caplog.records if r.levelno >= logging.INFO] == []
    # When it last synced is shown as it is, though devices.json has it at most every ten
    # minutes, and as the engine stops.
    (device,) = config.load_devices(KID)
    monkeypatch.setattr(config, "current_profile", lambda: KID)
    (listed,) = sharing.devices()
    assert listed["last_synced"] > device["last_synced"]
    sharing.flush()
    assert config.load_devices(KID)[0]["last_synced"] == listed["last_synced"]
    # A list of films that changes is written, and said.
    with caplog.at_level(logging.INFO, logger="musicorg.sharing"):
        assert ask(share, "/sync/v1/device-films", key=theirs, body={"films": []})[0] == 200
    assert saved["films"] == 2
    assert any("which films it has (0)" in r.getMessage() for r in caplog.records)


def test_removals_from_homes_rows_travel_with_the_watching(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The titles taken out of Continue Watching or New Episodes (2026-12-12, the owner: "Yes,
    sync it") are a fifth list: one line a title and a row, the later of two kept, checked and
    given both ways; past MOST_HIDDEN only the newest are kept, never refused; a device or a
    watching from before them has none."""
    theirs = paired_with(share, monkeypatch, KID)
    now = datetime(2026, 12, 12, 12, 0, tzinfo=UTC)
    sent = [
        {"id": "tt0000007", "list": "newEpisodes", "at": "2026-12-10T08:00:00Z"},
        {"id": "tt0000007", "list": "continueWatching", "at": "2026-12-09T08:00:00Z"},
        {"id": "tt0000007", "list": "newEpisodes", "at": "2026-12-11T08:00:00Z"},  # the later
        {"id": "tt0000007", "list": "newEpisodes", "at": "2026-12-01T08:00:00Z"},  # earlier: no
        {"id": "kitsu:12", "list": "continueWatching", "at": "2026-12-11T18:00:00+10:00"},
        {"id": "tt0000008", "list": "continueWatching", "at": "2027-06-01T00:00:00Z"},  # now
        {"id": "tt0000009", "list": "watchlist", "at": "2026-12-10T08:00:00Z"},  # not a row
        {"id": "tt0000009", "list": "newEpisodes"},  # no time
        {"id": " tt0000009", "list": "newEpisodes", "at": "2026-12-10T08:00:00Z"},  # spaces
        {"list": "newEpisodes", "at": "2026-12-10T08:00:00Z"},  # no id
        {"id": "tt0000009", "list": "newEpisodes", "at": "yesterday"},
        "not even a line",
    ]
    checked = sharing.check_watching({**WATCHING, "hidden": sent}, now=now)
    # The newest first, each moment as the agreement writes it.
    assert checked["hidden"] == [
        {"id": "tt0000008", "list": "continueWatching", "at": "2026-12-12T12:00:00Z"},
        {"id": "kitsu:12", "list": "continueWatching", "at": "2026-12-11T08:00:00Z"},
        {"id": "tt0000007", "list": "newEpisodes", "at": "2026-12-11T08:00:00Z"},
        {"id": "tt0000007", "list": "continueWatching", "at": "2026-12-09T08:00:00Z"},
    ]
    # Sent in another order, the same removals are kept the same way (the same revision).
    again = sharing.check_watching({**WATCHING, "hidden": list(reversed(sent))}, now=now)
    assert again["hidden"] == checked["hidden"]
    # The rest is as it was without them.
    assert {k: v for k, v in checked.items() if k != "hidden"} == {
        k: v for k, v in sharing.check_watching(WATCHING, now=now).items() if k != "hidden"
    }
    assert sharing.check_watching(WATCHING)["hidden"] == []
    with pytest.raises(sharing.WatchingError):
        sharing.check_watching({"hidden": {"id": "tt0000007"}})

    # More than are kept: the newest MOST_HIDDEN, never a refusal.
    many = [{"id": f"tt{n:07d}", "list": "newEpisodes",
             "at": (now - timedelta(minutes=n)).strftime("%Y-%m-%dT%H:%M:%SZ")}
            for n in range(sharing.MOST_HIDDEN + 5)]  # fmt: skip
    cut = sharing.check_watching({"hidden": many}, now=now)["hidden"]
    assert len(cut) == sharing.MOST_HIDDEN
    assert [line["id"] for line in cut] == [one["id"] for one in many[: sharing.MOST_HIDDEN]]
    assert send_watching(share, theirs, {"hidden": many})[0] == 200
    (kept,) = sharing.sent_watching()
    assert len(kept["watching"]["hidden"]) == sharing.MOST_HIDDEN
    sharing.done_watching([kept["id"]])

    # Given by the app, a device has them; changed, the revision changes.
    revision = sharing.set_watching(KID, WATCHING)
    with_hidden = sharing.set_watching(KID, {**WATCHING, "hidden": sent[:1]})
    assert with_hidden != revision
    status, given = ask(share, "/sync/v1/watching", key=theirs)
    assert status == 200 and given["revision"] == with_hidden
    assert given["hidden"] == [
        {"id": "tt0000007", "list": "newEpisodes", "at": "2026-12-10T08:00:00Z"}
    ]
    # Sent by a device, the app is handed them.
    assert send_watching(share, theirs, {"hidden": sent[1:2]})[0] == 200
    (one,) = sharing.sent_watching()
    assert one["watching"]["hidden"] == [sent[1]]

    # A watching kept before the removals travelled (no list) is given with an empty one.
    kept_now = written_watching()
    for watching in [
        kept_now["given"][KID],
        *(sending["watching"] for sending in kept_now["sent"]),
    ]:
        watching.pop("hidden", None)
    rewritten_watching(kept_now)
    assert ask(share, "/sync/v1/watching", key=theirs)[1]["hidden"] == []
    assert sharing.sent_watching()[0]["watching"]["hidden"] == []


def test_a_removal_from_recently_watched_travels_too(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A third row a title can be taken out of (2026-12-23): kept beside the same title's
    removals from the other two, given and taken as they are."""
    theirs = paired_with(share, monkeypatch, KID)
    sent = [
        {"id": "tt0000007", "list": "recentlyWatched", "at": "2026-12-11T08:00:00Z"},
        {"id": "tt0000007", "list": "continueWatching", "at": "2026-12-10T08:00:00Z"},
        {"id": "tt0000007", "list": "recentlyWatched", "at": "2026-12-01T08:00:00Z"},
    ]
    sharing.set_watching(KID, {**WATCHING, "hidden": sent})
    assert ask(share, "/sync/v1/watching", key=theirs)[1]["hidden"] == sent[:2]
    assert send_watching(share, theirs, {"hidden": sent[:1]})[0] == 200
    (one,) = sharing.sent_watching()
    assert one["watching"]["hidden"] == sent[:1]


def test_thumbs_downs_travel_with_the_watching(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The titles given a thumbs down (2026-11-17, the owner's yes) are a fourth list, checked
    as the Watchlist's titles are, given and taken both ways; a device or a computer from
    before them sends none, and a watching kept before them reads as having none."""
    theirs = paired_with(share, monkeypatch, KID)
    down = [title(7, poster="https://pictures.example/7.jpg"),
            {"id": "kitsu:12", "type": "anime", "name": "A Made-up Anime"},
            title(7),  # a title once: the first
            {"id": "tt0000008", "type": "channel", "name": "Not a title"},  # left out
            {"id": " tt0000009", "type": "movie", "name": "Spaces"},  # left out
            {"type": "movie", "name": "No id"},  # left out
            "not even a title"]  # fmt: skip
    checked = sharing.check_watching({**WATCHING, "thumbsDown": down})
    assert checked["thumbsDown"] == [
        title(7, poster="https://pictures.example/7.jpg"),
        {"id": "kitsu:12", "type": "series", "name": "A Made-up Anime", "anime": True},
    ]
    # The rest is as it was without them.
    assert {k: v for k, v in checked.items() if k != "thumbsDown"} == {
        k: v for k, v in sharing.check_watching(WATCHING).items() if k != "thumbsDown"
    }
    # A watching with none (a device from before) has an empty list; a list that isn't one is
    # refused, as any other list is.
    assert sharing.check_watching(WATCHING)["thumbsDown"] == []
    with pytest.raises(sharing.WatchingError):
        sharing.check_watching({"thumbsDown": {"id": "tt0000007"}})

    # Given by the app, a device has them; changed, the revision changes.
    revision = sharing.set_watching(KID, WATCHING)
    with_down = sharing.set_watching(KID, {**WATCHING, "thumbsDown": [title(7)]})
    assert with_down != revision
    status, given = ask(share, "/sync/v1/watching", key=theirs)
    assert status == 200 and given["revision"] == with_down
    assert given["thumbsDown"] == [title(7)]
    # Sent by a device, the app is handed them.
    assert send_watching(share, theirs, {"thumbsDown": [title(8)]})[0] == 200
    (sent,) = sharing.sent_watching()
    assert sent["watching"]["thumbsDown"] == [title(8)]

    # A watching kept before thumbs downs travelled (no list) is given with an empty one.
    kept = written_watching()
    for one in [kept["given"][KID], *(sending["watching"] for sending in kept["sent"])]:
        one.pop("thumbsDown", None)
    rewritten_watching(kept)
    assert ask(share, "/sync/v1/watching", key=theirs)[1]["thumbsDown"] == []
    assert sharing.sent_watching()[0]["watching"]["thumbsDown"] == []


def test_hearts_travel_with_the_watching(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The films and series given a heart (2026-12-23, the owner's yes) are a seventh list,
    checked as the thumbs downs are, given and taken both ways; and a heart taken off is a
    take-off like the others."""
    theirs = paired_with(share, monkeypatch, KID)
    given = [
        {**title(7, poster="https://pictures.example/7.jpg"), "at": "2026-12-19T08:00:00Z"},
        {"id": "kitsu:12", "type": "anime", "name": "A Made-up Anime"},
        title(7),  # a title once: the one that says when
        {"id": "UC123", "type": "channel", "name": "A Channel"},  # channels don't travel
        {"type": "movie", "name": "No id"},
    ]
    checked = sharing.check_watching({**WATCHING, "hearts": given})
    assert checked["hearts"] == [
        given[0], {"id": "kitsu:12", "type": "series", "name": "A Made-up Anime", "anime": True},
    ]  # fmt: skip
    assert {k: v for k, v in checked.items() if k != "hearts"} == sharing.check_watching(WATCHING)
    with pytest.raises(sharing.WatchingError):
        sharing.check_watching({"hearts": {"id": "tt0000007"}})

    # Never said, it's left out, never an empty list, which would say there are none.
    revision = sharing.set_watching(KID, WATCHING)
    assert "hearts" not in ask(share, "/sync/v1/watching", key=theirs)[1]
    # Given by the app, a device has them; changed, the revision changes.
    heart = {**title(7), "at": "2026-12-19T08:00:00Z"}
    off = {"id": "tt0000009", "list": "hearts", "at": "2026-12-20T08:00:00Z"}
    hearted = sharing.set_watching(KID, {**WATCHING, "hearts": [heart], "takenOff": [off]})
    assert hearted != revision
    status, answer = ask(share, "/sync/v1/watching", key=theirs)
    assert status == 200 and answer["revision"] == hearted
    assert answer["hearts"] == [heart] and answer["takenOff"] == [off]
    # Sent by a device, the app is handed them.
    assert send_watching(share, theirs, {"hearts": [title(8)], "takenOff": [off]})[0] == 200
    (sent,) = sharing.sent_watching()
    assert sent["watching"]["hearts"] == [title(8)] and sent["watching"]["takenOff"] == [off]
    # None at all is said too, and isn't the same as saying nothing.
    assert send_watching(share, theirs, {"hearts": []})[0] == 200
    assert sharing.sent_watching()[0]["watching"]["hearts"] == []


def test_an_app_that_says_nothing_of_hearts_empties_none(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Only a take-off takes a heart away: a watching without the list is an app's from before
    hearts travelled, and what's kept of them stays, the ones taken off as well."""
    theirs = paired_with(share, monkeypatch, KID)
    heart = {**title(7), "at": "2026-12-19T08:00:00Z"}
    off = {"id": "tt0000009", "list": "hearts", "at": "2026-12-20T08:00:00Z"}
    listed = {"id": "tt0000009", "list": "watchlist", "at": "2026-12-21T08:00:00Z"}
    with_hearts = {**WATCHING, "hearts": [heart], "takenOff": [off]}
    older = {**WATCHING, "takenOff": [listed]}
    sharing.set_watching(KID, with_hearts)
    revision = sharing.set_watching(KID, older)
    _, answer = ask(share, "/sync/v1/watching", key=theirs)
    assert answer["hearts"] == [heart] and answer["takenOff"] == [listed, off]
    assert sharing.set_watching(KID, older) == revision == answer["revision"]  # the same again
    # An app that knows of them and has none says so: an empty list is one.
    sharing.set_watching(KID, {**older, "hearts": []})
    _, answer = ask(share, "/sync/v1/watching", key=theirs)
    assert answer["hearts"] == [] and answer["takenOff"] == [listed]
    # A device's too, while the app hasn't taken what it sent before.
    assert send_watching(share, theirs, with_hearts)[0] == 200
    assert send_watching(share, theirs, older)[0] == 200
    (sent,) = sharing.sent_watching()
    assert sent["watching"]["hearts"] == [heart] and sent["watching"]["takenOff"] == [listed, off]
    # Another profile's are never touched by it.
    sharing.set_watching("pmusic", WATCHING)
    given = sharing.given_watching("pmusic")
    assert given is not None and "hearts" not in given


def test_a_series_marked_not_watched_never_pushes_out_what_else_was_taken_off(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-24: each episode is a line, and a few dozen series' of them pushed out an older
    heart taken off, or a title off the Watchlist: the next device brought it back."""
    monkeypatch.setattr(sharing, "MOST_TAKEN_OFF", 50)

    def off(item: str, kind: str, day: int) -> dict[str, str]:
        return {"id": item, "list": kind, "at": f"2026-11-{day:02d}T00:00:00Z"}

    others = [off("tt-h", "hearts", 1), off("tt-w", "watchlist", 2), off("tt-t", "thumbsDown", 3)]
    episodes = [off(f"tt9:{season}:{n}", "watched", 10 + season)
                for season in (1, 2, 3) for n in range(20)]  # fmt: skip
    cut = sharing.check_watching({"takenOff": [*episodes, *others]})["takenOff"]
    assert len(cut) == 50 and [one for one in cut if one["list"] != "watched"] == others[::-1]
    assert [line["at"] for line in cut] == sorted((line["at"] for line in cut), reverse=True)
    gone = {one["id"] for one in episodes} - {one["id"] for one in cut}
    assert len(gone) == 13 and all(one.startswith("tt9:1:") for one in gone)  # the oldest
    # With no more of them to let go of, the oldest of the rest.
    many = [off(f"tt{n:03}", "watchlist", 1 + n % 28) for n in range(60)]
    left = sharing.check_watching({"takenOff": [*many, *episodes]})["takenOff"]
    assert len(left) == 50 and all(one["list"] == "watchlist" for one in left)
    # Kept so too where an app from before gives a watching with no hearts in it.
    sharing.set_watching(KID, {"hearts": [], "takenOff": others})
    sharing.set_watching(KID, {"takenOff": episodes})
    kept = sharing.given_watching(KID)
    assert kept is not None and len(kept["takenOff"]) == 50
    assert others[0] in kept["takenOff"]


def test_what_was_taken_off_travels_with_the_watching(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """What was taken off the Watchlist, marked Not Watched or had its thumbs down taken off
    (2026-12-20, the owner: "yes, taking things off watchlist affect other devices ... Yes,
    all three") is a sixth list: one line an id and a list, the later of two kept, checked
    and given both ways; past MOST_TAKEN_OFF only the newest, never refused; a device or a
    watching from before has none."""
    theirs = paired_with(share, monkeypatch, KID)
    now = datetime(2026, 12, 20, 12, 0, tzinfo=UTC)
    sent = [
        {"id": "tt0000007", "list": "watchlist", "at": "2026-12-19T08:00:00Z"},
        {"id": "tt0000007", "list": "thumbsDown", "at": "2026-12-18T08:00:00Z"},
        {"id": "tt0000007", "list": "watchlist", "at": "2026-12-20T08:00:00Z"},  # the later
        {"id": "tt0000007", "list": "watchlist", "at": "2026-12-01T08:00:00Z"},  # earlier: no
        {"id": "tt0000002:1:3", "list": "watched", "at": "2026-12-19T18:00:00+10:00"},
        {"id": "tt0000008", "list": "thumbsDown", "at": "2027-06-01T00:00:00Z"},  # now
        {"id": "tt0000009", "list": "newEpisodes", "at": "2026-12-10T08:00:00Z"},  # no such
        {"id": "tt0000009", "list": "watchlist"},  # no time: it doesn't travel
        {"id": " tt0000009", "list": "watchlist", "at": "2026-12-10T08:00:00Z"},  # spaces
        {"list": "watchlist", "at": "2026-12-10T08:00:00Z"},  # no id
        {"id": "tt0000009", "list": "watched", "at": "yesterday"},
        "not even a line",
    ]
    checked = sharing.check_watching({**WATCHING, "takenOff": sent}, now=now)
    assert checked["takenOff"] == [
        {"id": "tt0000008", "list": "thumbsDown", "at": "2026-12-20T12:00:00Z"},
        {"id": "tt0000007", "list": "watchlist", "at": "2026-12-20T08:00:00Z"},
        {"id": "tt0000002:1:3", "list": "watched", "at": "2026-12-19T08:00:00Z"},
        {"id": "tt0000007", "list": "thumbsDown", "at": "2026-12-18T08:00:00Z"},
    ]
    again = sharing.check_watching({**WATCHING, "takenOff": list(reversed(sent))}, now=now)
    assert again["takenOff"] == checked["takenOff"]
    assert {k: v for k, v in checked.items() if k != "takenOff"} == {
        k: v for k, v in sharing.check_watching(WATCHING, now=now).items() if k != "takenOff"
    }
    assert sharing.check_watching(WATCHING)["takenOff"] == []
    with pytest.raises(sharing.WatchingError):
        sharing.check_watching({"takenOff": {"id": "tt0000007"}})

    # More than are kept: the newest MOST_TAKEN_OFF, never a refusal.
    many = [{"id": f"tt{n:07d}:1:1", "list": "watched",
             "at": (now - timedelta(seconds=n)).strftime("%Y-%m-%dT%H:%M:%SZ")}
            for n in range(sharing.MOST_TAKEN_OFF + 5)]  # fmt: skip
    cut = sharing.check_watching({"takenOff": many}, now=now)["takenOff"]
    assert [line["id"] for line in cut] == [one["id"] for one in many[: sharing.MOST_TAKEN_OFF]]
    assert send_watching(share, theirs, {"takenOff": many})[0] == 200
    (kept,) = sharing.sent_watching()
    assert len(kept["watching"]["takenOff"]) == sharing.MOST_TAKEN_OFF
    sharing.done_watching([kept["id"]])

    # Given by the app, a device has them; changed, the revision changes.
    revision = sharing.set_watching(KID, WATCHING)
    with_off = sharing.set_watching(KID, {**WATCHING, "takenOff": sent[:1]})
    assert with_off != revision
    status, given = ask(share, "/sync/v1/watching", key=theirs)
    assert status == 200 and given["revision"] == with_off
    assert given["takenOff"] == [sent[0]]
    # Sent by a device, the app is handed them.
    assert send_watching(share, theirs, {"takenOff": sent[1:2]})[0] == 200
    (one,) = sharing.sent_watching()
    assert one["watching"]["takenOff"] == [sent[1]]

    # A watching kept before take-offs travelled (no list) is given with an empty one.
    kept_now = written_watching()
    for watching in [
        kept_now["given"][KID],
        *(sending["watching"] for sending in kept_now["sent"]),
    ]:
        watching.pop("takenOff", None)
    rewritten_watching(kept_now)
    assert ask(share, "/sync/v1/watching", key=theirs)[1]["takenOff"] == []
    assert sharing.sent_watching()[0]["watching"]["takenOff"] == []


def test_a_watchlist_title_and_a_thumbs_down_may_say_when(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """When a title was put on the Watchlist, or given its thumbs down (2026-12-20), so the
    newer word wins against a take-off. Optional: a title that doesn't say is as before."""
    theirs = paired_with(share, monkeypatch, KID)
    now = datetime(2026, 12, 20, 12, 0, tzinfo=UTC)
    listed = [
        title(1),  # says no time: kept as it is
        {**title(2), "at": "2026-12-19T08:00:00+10:00"},
        {**title(3), "at": "not a time"},  # kept, without it
        {**title(4), "at": "2027-01-01T00:00:00Z"},  # later than now: now
        {**title(5), "at": "2026-12-10T08:00:00Z"},
        {**title(5), "at": "2026-12-11T08:00:00Z"},  # the same title, later: this one
        {**title(5), "at": "2026-12-01T08:00:00Z"},  # earlier: no
        title(5),  # no time: older than any
    ]
    for field in ("watchlist", "thumbsDown", "hearts"):
        checked = sharing.check_watching({field: listed}, now=now)[field]
        assert checked == [
            title(1),
            {**title(2), "at": "2026-12-18T22:00:00Z"},
            title(3),
            {**title(4), "at": "2026-12-20T12:00:00Z"},
            {**title(5), "at": "2026-12-11T08:00:00Z"},
        ], field
    # Given and taken with it.
    on = {**title(2), "at": "2026-12-19T08:00:00Z"}
    sharing.set_watching(KID, {**WATCHING, "watchlist": [on]})
    assert ask(share, "/sync/v1/watching", key=theirs)[1]["watchlist"] == [on]
    down = {**title(6), "at": "2026-12-19T08:00:00Z"}
    assert send_watching(share, theirs, {"thumbsDown": [down]})[0] == 200
    assert sharing.sent_watching()[0]["watching"]["thumbsDown"] == [down]


def test_the_engine_stopping_writes_what_the_app_gave(opened: rpc.Server) -> None:  # noqa: F811
    first = result(opened, "watching.set", profile=KID, watching=WATCHING)["revision"]
    deadline = time.monotonic() + 10
    while config.load_watching()["given"].get(KID, {}).get("revision") != first:
        assert time.monotonic() < deadline, "the first watching given wasn't written"
        time.sleep(0.05)
    second = result(opened, "watching.set", profile=KID, watching={"watched": []})["revision"]
    assert config.load_watching()["given"][KID]["revision"] == first  # within the minute
    opened.shutdown()
    assert config.load_watching()["given"][KID]["revision"] == second


def test_the_app_gives_and_takes_watching(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    assert code(opened, "watching.set", profile="not a profile!", watching={}) == rpc.INVALID_PARAMS
    assert code(opened, "watching.set", profile=KID, watching=[]) == rpc.INVALID_PARAMS
    assert code(opened, "watching.set", profile=KID) == rpc.INVALID_PARAMS
    many = {"watchlist": [title(1)] * (sharing.MOST_TITLES + 1)}
    assert code(opened, "watching.set", profile=KID, watching=many) == rpc.INVALID_PARAMS
    given = result(opened, "watching.set", profile=KID, watching=WATCHING)
    assert set(given) == {"revision"}
    assert result(opened, "watching.sent") == {"sent": []}

    result(opened, "sharing.set", on=True)
    share = opened._share
    assert share is not None
    monkeypatch.setenv(config.PROFILE_ENV, KID)
    shown = result(opened, "sharing.pair")["code"]
    key = ask(share, "/sync/v1/pair", body={"code": shown, "device": "iPad"})[1]["key"]
    (device,) = result(opened, "sharing.status")["devices"]
    monkeypatch.delenv(config.PROFILE_ENV)

    assert ask(share, "/sync/v1/watching", key=key)[1]["revision"] == given["revision"]
    assert send_watching(share, key, {"watchlist": [title(5)]})[0] == 200
    assert out.notes("watching.changed") == [{"profile": KID}]
    (sent,) = result(opened, "watching.sent")["sent"]
    assert set(sent) == {"id", "profile", "device", "kind", "at", "watching"}
    assert (sent["profile"], sent["device"], sent["kind"]) == (KID, device["id"], "iPad")
    assert sent["watching"] == {
        "watchlist": [title(5)],
        "watched": [],
        "progress": [],
        "thumbsDown": [],
        "hidden": [],
        "takenOff": [],
    }
    assert code(opened, "watching.done", ids=[1]) == rpc.INVALID_PARAMS
    assert result(opened, "watching.done", ids=[sent["id"], "w_not_there"]) == {"left": 0}
    assert result(opened, "watching.sent") == {"sent": []}
    # The key is the device's alone: nothing the app was sent has it.
    said = out.data.decode("utf-8")
    assert key not in said and hashlib.sha256(key.encode()).hexdigest() not in said
    result(opened, "sharing.set", on=False)


# ---- the films -----------------------------------------------------------------------------


def test_the_films_are_listed_only_while_shared(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    folders = config.media_folders()
    keep(folders["movies"], "A Film (2020).mp4", b"a film")
    kept("series", "Pilot", show="A Made-up Show", season=1, episode=1)
    clip = keep(folders["media"], "A Clip.mp4", b"a clip")  # the videos folder: not a film
    theirs, mine = paired_with(share, monkeypatch, KID), paired(share)

    for key in (theirs, mine):
        status, answer = ask(share, "/sync/v1/films", key=key)
        assert (status, answer["error"]) == (403, "not_shared")
        assert "Settings" in answer["message"]
    share.films = True
    films = ask(share, "/sync/v1/films", key=theirs)[1]
    assert set(films) == {"format", "revision", "movies"} and films["format"] == 1
    assert sorted((m["title"], m["kind"]) for m in films["movies"]) == [
        ("A Film (2020)", "movie"), ("Pilot", "series")
    ]  # fmt: skip
    # Exactly as the list of everything gives them.
    everything = the_list(share, mine)["movies"]
    assert [m for m in everything if m["kind"] != "video"] == films["movies"]
    assert films["revision"] == ask(share, "/sync/v1/films", key=mine)[1]["revision"]
    keep(folders["movies"], "Another Film.mov")
    assert ask(share, "/sync/v1/films", key=mine)[1]["revision"] != films["revision"]

    # A clip in the videos folder is the open profile's devices' only.
    (video,) = [m for m in everything if m["kind"] == "video"]
    assert fetch(share, mine, video["video"]) == clip.read_bytes()
    status, _ = ask(share, "/sync/v1/files/" + quote(video["video"]["id"], safe=""), key=theirs)
    assert status == 404
    # Switched off again: no film is given out, by the id it had either.
    share.films = False
    share._films_built_at = None
    film = films["movies"][0]["video"]
    status, _ = ask(share, "/sync/v1/files/" + quote(film["id"], safe=""), key=theirs)
    assert status == 404


def test_a_video_apps_list_has_every_kind_of_film_a_device_may_send(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23: an MKV a device had sent, or one kept without converting, was in the
    Movies folder and in no list. A phone player's list stays as it was: it can't play one."""
    share.films = True
    folders = config.media_folders()
    for ending in (*sharing.UPLOAD_TYPES, "txt", "part"):
        keep(folders["movies"], f"A {ending} Film.{ending}", FILM)
    keep(folders["movies"], "In Capitals.MKV", FILM)
    keep(folders["movies"], "18+/Not Listed (2020).mkv")
    keep(folders["media"], "A Clip.mkv")
    theirs, mine = paired_with(share, monkeypatch, KID), paired(share)
    films = ask(share, "/sync/v1/films", key=theirs)[1]["movies"]
    assert {(m["title"], m["video"]["type"]) for m in films} == {
        *((f"A {ending} Film", ending) for ending in sharing.UPLOAD_TYPES),
        ("In Capitals", "mkv"),
    }  # nothing for adults, nothing of the videos folder's, nothing that isn't a film
    mkv = next(m for m in films if m["title"] == "A mkv Film")
    assert fetch(share, theirs, mkv["video"]) == FILM

    everything = the_list(share, mine)["movies"]
    assert {m["video"]["type"] for m in everything} == {"mp4", "m4v", "mov"}
    status, asked = ask(share, "/sync/v1/library?adult=1", key=mine)
    assert status == 200 and all(m["video"]["type"] != "mkv" for m in asked["movies"])


# ---- a film sent from a device -------------------------------------------------------------


def test_a_film_arrives_in_parts_and_is_kept_in_the_movies_folder(
    share: sharing.Share, filled: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    share.films = True
    theirs = paired_with(share, monkeypatch, KID)
    status, began = start(share, theirs)
    assert status == 200 and began["have"] == 0 and began["already"] is False
    upload = began["upload"]
    assert upload.startswith("u-") and len(upload) == 26
    half = len(FILM) // 2

    assert put(share, theirs, upload, 0, FILM[:half]) == (200, {"have": half})
    # Asked again (the same device, name and size): the same upload, from where it got to.
    assert start(share, theirs)[1] == {"upload": upload, "have": half, "already": False}
    assert start(share, theirs, size=len(FILM) + 1)[1]["upload"] != upload
    # A part that doesn't start where what arrived ends: nothing is written.
    status, answer = put(share, theirs, upload, half + 10, FILM[half + 10 :])
    assert (status, answer["error"], answer["have"]) == (409, "wrong_place", half)
    status, answer = put(share, theirs, upload, 0, FILM[:10])
    assert (status, answer["have"]) == (409, half)
    assert (uploads() / f"{upload}.part").read_bytes() == FILM[:half]

    status, answer = put(share, theirs, upload, half, FILM[half:])
    assert (status, answer) == (200, {"have": len(FILM), "kept": True})
    film = movies() / "A Made-up Film (2021).mkv"
    assert film.read_bytes() == FILM
    # What arrived is let go once it's kept.
    assert not any(uploads().glob(upload + ".*"))
    # Sent again, it's there already: nothing more is sent.
    assert start(share, theirs)[1] == {"upload": upload, "have": 0, "already": True}
    assert start(share, theirs, type="mp4")[1]["already"] is True  # any ending
    # And nothing of the library's was touched.
    assert not any(filled.root.rglob("*.mkv"))


# ---- the films on a device (2026-11-10) ---------------------------------------------------


def test_half_an_emoji_from_a_device_never_ends_in_no_answer(
    share: sharing.Share,  # noqa: F811
) -> None:
    """2026-12-29: one in a change's id, a playlist's name or a film's title, and the device was
    hung up on: it sent the same again at every sync, and nothing of it was ever taken."""
    share.films = True
    key = paired(share)
    half = "\ud83d"
    made = {"id": half, "kind": "playlist_new", "playlist": "p" + half, "name": "Mine " + half}
    film = device_film("f" + half, title="A Film " + half)
    for path, body in (("changes", {"changes": [made]}), ("device-films", {"films": [film]})):
        data = json.dumps(body).encode()
        headers = {"Authorization": f"Bearer {key}", "Content-Length": str(len(data))}
        assert raw(share, "POST", f"/sync/v1/{path}", data, headers)[0] == 200
    assert "Mine ?" in [one["name"] for one in the_list(share, key)["playlists"]]
    assert [one["films"][0]["title"] for one in config.load_device_films()] == ["A Film ?"]


def its_films(share: sharing.Share, key: str, films: Any) -> tuple[int, Any]:
    return ask(share, "/sync/v1/device-films", key=key, body={"films": films})


def device_film(film_id: str, **more: Any) -> dict[str, Any]:
    return {"id": film_id, "kind": "movie", "title": "A Made-up Film", "year": 2021,
            "type": "mkv", "size": len(FILM), **more}  # fmt: skip


def test_a_device_says_its_films_and_sends_the_ones_asked_for(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-11-10, the owner: "when a movie is downloaded on any of the devices. On bear
    media mac. it offers the ability to download from that device"."""
    theirs = paired_with(share, monkeypatch, KID)
    (device,) = config.load_devices(KID)
    films = [
        device_film("dl-1", poster="https://pictures.example/1.jpg", item="tt0000001"),
        device_film("dl-2", kind="series", title="Pilot", show="A Made-up Show", season=1,
                    episode=1, year=None, size=2000),
    ]  # fmt: skip
    status, answer = its_films(share, theirs, films)
    assert (status, answer["error"]) == (403, "not_shared")  # not while films aren't shared
    share.films = True
    assert its_films(share, theirs, films) == (200, {"format": 1, "wanted": []})
    (said,) = sharing.device_films()
    assert (said["device"], said["profile"], said["kind"]) == (device["id"], KID, "iPad")
    first, second = said["films"]
    assert (first["id"], first["poster"], first["item"]) == (
        "dl-1",
        "https://pictures.example/1.jpg",
        "tt0000001",
    )
    assert (first["here"], first["wanted"], "arriving" in first) == (False, False, False)
    assert (second["show"], second["season"], second["episode"]) == ("A Made-up Show", 1, 1)

    # The owner asks for one on the computer: the device is told at its next sync.
    assert sharing.want_device_film(KID, device["id"], "dl-1")
    assert not sharing.want_device_film(KID, device["id"], "not-its")
    assert not sharing.want_device_film("default", device["id"], "dl-1")
    assert [f["wanted"] for f in sharing.device_films()[0]["films"]] == [True, False]
    assert its_films(share, theirs, films)[1]["wanted"] == ["dl-1"]

    # It sends it the usual way; while it arrives, the app sees how far.
    upload = start(share, theirs)[1]["upload"]
    assert put(share, theirs, upload, 0, FILM[:100])[0] == 200
    arriving = sharing.device_films()[0]["films"][0]["arriving"]
    assert arriving == pytest.approx(100 / len(FILM))
    assert put(share, theirs, upload, 100, FILM[100:]) == (
        200, {"have": len(FILM), "kept": True}
    )  # fmt: skip
    kept = sharing.device_films()[0]["films"][0]
    assert (kept["here"], kept["wanted"], "arriving" in kept) == (True, False, False)
    assert its_films(share, theirs, films)[1]["wanted"] == []

    # Asked for, then no longer: not asked for.
    assert sharing.want_device_film(KID, device["id"], "dl-2")
    assert sharing.want_device_film(KID, device["id"], "dl-2", want=False)
    assert its_films(share, theirs, films)[1]["wanted"] == []
    # One the device no longer has isn't asked for.
    assert sharing.want_device_film(KID, device["id"], "dl-2")
    assert its_films(share, theirs, films[:1])[1]["wanted"] == []
    # A device that's unpaired isn't listed.
    sharing.forget(device["id"], profile=KID)
    assert sharing.device_films() == []


def test_a_film_asked_for_is_sent_by_whichever_account_of_the_device_says_its_films(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A set-up device has a key for each account, and only the account open on it says its
    films: one asked for under another account is still sent."""
    share.films = True
    first = paired_with(share, monkeypatch, KID)
    second = paired_with(share, monkeypatch, "p_other")
    (one,) = config.load_devices(KID)
    films = [device_film("dl-1")]
    assert its_films(share, first, films)[1]["wanted"] == []
    assert sharing.want_device_film(KID, one["id"], "dl-1")
    # The other account is the one open now: it's told.
    assert its_films(share, second, films)[1]["wanted"] == ["dl-1"]


def test_the_app_hears_as_a_film_arrives_and_when_its_kept(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-29: it heard nothing after a device named its films, so one asked for with Get
    It stood at "Waiting" until its page was opened again, though it was in the Movies folder."""
    share.films = True
    key = paired(share, "iPad")
    now = [1000.0]
    monkeypatch.setattr(share, "_clock", lambda: now[0])
    told: list[str] = []
    monkeypatch.setattr(share, "_changed", lambda: told.append("changed"))
    upload = start(share, key)[1]["upload"]
    told.clear()
    assert put(share, key, upload, 0, FILM[:100])[0] == 200
    assert len(told) == 1
    # Not at every part: small ones come many a second.
    assert put(share, key, upload, 100, FILM[100:200])[0] == 200
    assert len(told) == 1
    now[0] += sharing.TELL_PARTS_S + 1
    assert put(share, key, upload, 200, FILM[200:300])[0] == 200
    assert len(told) == 2
    # Kept: at once, however lately it heard.
    assert put(share, key, upload, 300, FILM[300:])[1]["kept"] is True
    assert len(told) == 3


def grown_quiet(upload: str) -> None:
    """Nothing of this film has come for a while."""
    then = time.time() - sharing.ARRIVING_QUIET_S - 5
    for ending in (".part", ".json"):
        os.utime(uploads() / f"{upload}{ending}", (then, then))


def test_a_film_that_stopped_arriving_says_so_and_can_be_let_go(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-29: with the app on the device closed half way, the Mac said "Arriving 43%" for
    two days, with no way to stop waiting."""
    share.films = True
    key = paired_with(share, monkeypatch, KID)
    (device,) = config.load_devices(KID)
    films = [device_film("dl-1")]
    assert its_films(share, key, films)[0] == 200
    assert sharing.want_device_film(KID, device["id"], "dl-1")
    upload = start(share, key)[1]["upload"]
    half = len(FILM) // 2
    assert put(share, key, upload, 0, FILM[:half])[0] == 200
    (film,) = sharing.device_films()[0]["films"]
    assert film["arriving"] == pytest.approx(0.5) and "stopped" not in film
    # Not wanted after all while it's arriving: what comes is left to come.
    assert sharing.want_device_film(KID, device["id"], "dl-1", want=False)
    assert (uploads() / f"{upload}.part").exists()
    assert sharing.want_device_film(KID, device["id"], "dl-1")

    grown_quiet(upload)
    (film,) = sharing.device_films()[0]["films"]
    assert film["arriving"] == pytest.approx(0.5) and film["stopped"] is True
    # The device goes on with it: it's arriving again.
    assert start(share, key)[1] == {"upload": upload, "have": half, "already": False}
    assert "stopped" not in sharing.device_films()[0]["films"][0]
    # Stopped again, and no longer wanted: what had come of it goes.
    grown_quiet(upload)
    assert sharing.want_device_film(KID, device["id"], "dl-1", want=False)
    assert list(uploads().glob("*")) == []
    (film,) = sharing.device_films()[0]["films"]
    assert not film["wanted"] and "arriving" not in film


def test_a_film_being_copied_into_the_movies_folder_hasnt_stopped(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-29, a second reader: copying a big film can take longer than a film may be quiet
    for, and Don't Get It then took its file from under the copy."""
    share.films = True
    key = paired(share)
    (device,) = config.load_devices()
    assert its_films(share, key, [device_film("dl-1")])[0] == 200
    upload = start(share, key)[1]["upload"]
    copying, go_on = threading.Event(), threading.Event()
    real = fileops.keep_media

    def slowly(*asked: Any, **more: Any) -> Path:
        copying.set()
        assert go_on.wait(20)
        return real(*asked, **more)

    monkeypatch.setattr(fileops, "keep_media", slowly)
    answers: list[Any] = []
    sending = threading.Thread(target=lambda: answers.append(put(share, key, upload, 0, FILM)))
    sending.start()
    try:
        assert copying.wait(20)
        grown_quiet(upload)
        assert share.being_kept() == [upload]
        (film,) = sharing.device_films(share.being_kept())[0]["films"]
        assert film["arriving"] == 1.0 and "stopped" not in film
        # Not wanted after all: it's finished all the same.
        assert sharing.want_device_film(
            "default", device["id"], "dl-1", want=False, keeping=share.being_kept()
        )
        assert (uploads() / f"{upload}.part").is_file()
    finally:
        go_on.set()
        sending.join(20)
    assert answers[0][0] == 200 and share.being_kept() == []
    assert sharing.device_films()[0]["films"][0]["here"] is True


def test_a_film_half_sent_under_one_account_goes_on_under_another(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-29: a device's accounts are each paired on their own, so with another account
    open on it, all of a film was sent again, and what had come of it was left lying."""
    share.films = True
    first = paired_with(share, monkeypatch, KID)
    second = paired_with(share, monkeypatch, "p_other")
    monkeypatch.setenv(config.PROFILE_ENV, "p_television")
    television = paired(share, "Android TV")
    monkeypatch.delenv(config.PROFILE_ENV)
    upload = start(share, first)[1]["upload"]
    half = len(FILM) // 2
    assert put(share, first, upload, 0, FILM[:half])[0] == 200

    # Another kind of device isn't it, nor is another film.
    assert start(share, television)[1]["upload"] != upload
    assert put(share, television, upload, half, FILM[half:])[0] == 404
    assert start(share, second, title="Another Made-up Film")[1]["upload"] != upload
    assert start(share, second, type="mp4")[1]["upload"] != upload
    assert start(share, second, size=len(FILM) + 1)[1]["upload"] != upload

    assert its_films(share, second, [device_film("dl-1")])[0] == 200
    assert start(share, second)[1] == {"upload": upload, "have": half, "already": False}
    theirs = next(d for d in sharing.device_films() if d["profile"] == "p_other")
    assert theirs["films"][0]["arriving"] == pytest.approx(0.5)
    # And back under the first, whose sending goes on too.
    assert put(share, first, upload, half, FILM[half : half + 100])[0] == 200
    status, answer = put(share, second, upload, half + 100, FILM[half + 100 :])
    assert (status, answer["kept"]) == (200, True)
    assert (movies() / "A Made-up Film (2021).mkv").read_bytes() == FILM


def test_the_account_that_said_its_films_last_is_newest_though_its_list_is_the_same(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The app takes the list said last by any account of a device as what it has now. A
    list the same as before isn't written again (2026-12-23), unless another account has
    said one since: else that one's film, deleted since, would still be offered."""
    share.films = True
    clock = iter(f"2026-12-2{day}T10:00:00Z" for day in range(1, 10))
    monkeypatch.setattr(sharing, "_now", lambda: next(clock))
    first = paired_with(share, monkeypatch, KID)
    second = paired_with(share, monkeypatch, "p_other")
    a, b = device_film("dl-a"), device_film("dl-b")
    assert its_films(share, first, [a])[0] == 200  # Monday, one account
    assert its_films(share, second, [a, b])[0] == 200  # Tuesday, the other
    assert its_films(share, first, [a])[0] == 200  # Wednesday: B deleted, the first again
    newest = max(sharing.device_films(), key=lambda said: said["at"])
    assert newest["profile"] == KID and [f["id"] for f in newest["films"]] == ["dl-a"]
    at = newest["at"]
    assert its_films(share, first, [a])[0] == 200  # and again: nothing changes
    assert max(said["at"] for said in sharing.device_films()) == at


def test_a_devices_list_of_films_is_checked(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    share.films = True
    theirs = paired_with(share, monkeypatch, KID)
    for wrong in ("all", {"id": "x"}, None):
        status, answer = ask(share, "/sync/v1/device-films", key=theirs, body={"films": wrong})
        assert (status, answer["error"]) == (400, "bad_request")
    many = [device_film(f"dl-{n}") for n in range(sharing.MOST_DEVICE_FILMS + 1)]
    status, answer = its_films(share, theirs, many)
    assert (status, answer["error"]) == (413, "bad_request")
    films = [
        device_film("ok", poster="http://pictures.example/1.jpg", item=" tt1"),
        device_film("ok", title="Another"),  # the same id again: the first is kept
        device_film("adult", kind="adult"),
        device_film("no-type", type="exe"),
        device_film(""),
        "not a film",
    ]
    assert its_films(share, theirs, films)[0] == 200
    (only,) = sharing.device_films()[0]["films"]
    assert only["id"] == "ok" and only["title"] == "A Made-up Film"
    assert "poster" not in only and "item" not in only  # not https; spaces at its ends
    status, answer = its_films(share, "not-a-key-" + "x" * 20, films)
    assert (status, answer["error"]) == (401, "not_paired")


def test_the_app_asks_for_a_devices_film(
    opened: rpc.Server,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    assert result(opened, "sharing.device_films") == {"devices": []}
    result(opened, "sharing.set", on=True, films=True)
    share = opened._share
    assert share is not None
    monkeypatch.setenv(config.PROFILE_ENV, KID)
    shown = result(opened, "sharing.pair")["code"]
    key = ask(share, "/sync/v1/pair", body={"code": shown, "device": "Android TV"})[1]["key"]
    (device,) = result(opened, "sharing.status")["devices"]
    monkeypatch.delenv(config.PROFILE_ENV)
    assert its_films(share, key, [device_film("dl-1")])[0] == 200
    (said,) = result(opened, "sharing.device_films")["devices"]
    assert (said["kind"], [f["id"] for f in said["films"]]) == ("Android TV", ["dl-1"])
    asked = dict(profile=KID, device=device["id"], film="dl-1")
    assert result(opened, "sharing.want", **asked)["devices"][0]["films"][0]["wanted"] is True
    assert code(opened, "sharing.want", **{**asked, "film": "nope"}) == rpc.USER_ERROR
    assert code(opened, "sharing.want", **{**asked, "want": "yes"}) == rpc.INVALID_PARAMS
    assert code(opened, "sharing.want", profile=KID) == rpc.INVALID_PARAMS

    # 2026-12-28: asked for when it can't come, it says why, and nothing waits for ever.
    def refused(**params: Any) -> str:
        reply = call(opened, "sharing.want", **{**asked, **params})
        assert reply["error"]["code"] == rpc.USER_ERROR
        assert result(opened, "sharing.device_films")["devices"][0]["films"][0]["wanted"] is False
        return reply["error"]["message"]

    assert result(opened, "sharing.want", **asked, want=False)["devices"][0]["device"]
    result(opened, "sharing.set", on=True, films=False)
    assert "Share your movies and downloaded videos too" in refused()
    result(opened, "sharing.set", on=True, films=True)
    with monkeypatch.context() as full:

        class Usage:
            free = 0

        full.setattr(tools.shutil, "disk_usage", lambda path: Usage)
        assert "isn't room" in refused()
    assert result(opened, "sharing.want", **asked)["devices"][0]["films"][0]["wanted"] is True
    assert its_films(share, key, [device_film("dl-1")])[1]["wanted"] == ["dl-1"]
    # Kept by `config`, beside the other settings: nothing of a key in it.
    text = config.device_films_path().read_text(encoding="utf-8")
    assert key not in text


def test_a_film_on_the_list_says_which_title_it_is(
    opened: rpc.Server,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """2026-12-23: the app knows which title most films are, and now a device does too."""
    folders = config.media_folders()
    film = keep(folders["movies"], "A Film (2020).mkv")
    accented = keep(folders["movies"], unicodedata.normalize("NFD", "Café (2021).mp4"))
    episode = kept("series", "Pilot", show="A Made-up Show", season=1, episode=1)
    adult = keep(folders["movies"], "18+/Not Said (2020).mp4")
    said = [
        {"path": str(film), "item": "tt0000001"},
        {"path": unicodedata.normalize("NFC", str(accented)), "item": "tt0000002"},
        {"path": str(episode), "item": "tt0000003"},
        {"path": str(adult), "item": "tt0000004"},  # never one for adults
        {"path": str(config.app_dirs().config / "A Film.mp4"), "item": "tt0000005"},  # elsewhere
        {"path": str(film.with_name("Gone.mp4"))}, {"item": "tt0000006"}, "not a line", None,
        {"path": str(film.with_name("Too Long.mp4")), "item": "t" * 101},
    ]  # fmt: skip
    # Before sharing is on, too: the app says it as the engine starts.
    assert result(opened, "sharing.film_titles", titles=said) == {"count": 3}
    result(opened, "sharing.set", on=True, films=True)
    share = opened._share
    assert share is not None
    mine = paired(share, "iPad")

    def items() -> dict[str, str | None]:
        found = ask(share, "/sync/v1/films", key=mine)[1]["movies"]
        return {unicodedata.normalize("NFC", m["title"]): m.get("item") for m in found}

    assert items() == {
        "A Film (2020)": "tt0000001", "Café (2021)": "tt0000002", "Pilot": "tt0000003",
    }  # fmt: skip
    # A phone player's list is as it was, and nothing of it is kept on the disk.
    everything = ask(share, "/sync/v1/library?adult=1", key=mine)[1]
    assert everything["movies"] and "tt00000" not in json.dumps(everything)
    for path in config.app_dirs().config.rglob("*"):
        assert path.is_dir() or b"tt00000" not in path.read_bytes(), path.name

    # The whole set each time, and a device sees that it changed.
    before = ask(share, "/sync/v1/films", key=mine)[1]["revision"]
    assert result(opened, "sharing.film_titles", titles=said[:1]) == {"count": 1}
    assert items() == {"A Film (2020)": "tt0000001", "Café (2021)": None, "Pilot": None}
    assert ask(share, "/sync/v1/films", key=mine)[1]["revision"] != before
    for wrong in ({}, {"titles": "tt0000001"}, {"titles": None}):
        assert code(opened, "sharing.film_titles", **wrong) == rpc.INVALID_PARAMS
    assert items()["A Film (2020)"] == "tt0000001"  # a call that's refused changes nothing


def test_a_film_deleted_here_isnt_taken_back_from_a_device(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23: a device sends the films it downloaded that the computer hasn't got, so
    one the owner had deleted came back from the next device or account that had it."""
    share.films = True
    theirs, other = paired_with(share, monkeypatch, KID), paired_with(share, monkeypatch, "p_two")
    upload = start(share, theirs)[1]["upload"]
    assert put(share, theirs, upload, 0, FILM)[1] == {"have": len(FILM), "kept": True}
    film = movies() / "A Made-up Film (2021).mkv"
    film.unlink()
    for key in (theirs, other):
        assert start(share, key) == (200, {"upload": start(share, key)[1]["upload"],
                                           "have": 0, "already": True})  # fmt: skip
    assert start(share, other, type="mp4", size=5)[1]["already"] is True  # another copy of it
    assert start(share, theirs, year=1999)[1]["already"] is False  # another film
    assert not film.exists()

    # Clicked Get It on the computer: it's sent again, under whichever account is open.
    films = [device_film("dl-1")]
    its_films(share, theirs, films)
    (one,) = config.load_devices(KID)
    assert sharing.want_device_film(KID, one["id"], "dl-1")
    began = start(share, other)[1]
    assert began["already"] is False
    assert put(share, other, began["upload"], 0, FILM)[1]["kept"] is True
    assert film.read_bytes() == FILM

    # Deleted again: having asked for it that once doesn't bring it back.
    film.unlink()
    assert its_films(share, other, films)[1]["wanted"] == []
    assert its_films(share, theirs, films)[1]["wanted"] == []
    assert start(share, other)[1]["already"] is True
    # A newly started engine remembers.
    monkeypatch.setattr(sharing, "_places", None)
    assert start(share, theirs)[1]["already"] is True


def test_a_film_asked_for_that_came_another_way_isnt_asked_for_under_any_account(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    share.films = True
    theirs, other = paired_with(share, monkeypatch, KID), paired_with(share, monkeypatch, "p_two")
    films = [device_film("dl-1")]
    its_films(share, theirs, films)
    (one,) = config.load_devices(KID)
    assert sharing.want_device_film(KID, one["id"], "dl-1")
    film = keep(movies(), "A Made-up Film (2021).mp4")  # downloaded on the computer meanwhile
    assert its_films(share, other, films)[1]["wanted"] == []
    film.unlink()
    assert its_films(share, other, films)[1]["wanted"] == []
    assert its_films(share, theirs, films)[1]["wanted"] == []


def test_a_film_moved_or_put_in_the_trash_isnt_taken_back(
    opened: rpc.Server,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Moved to another folder, or to the Trash, from the app: remembered though no device
    had synced since it was kept. Moved to the folder for adults too."""
    names = ("Moved to Series", "Moved to 18+", "In the Trash")
    kept_here = [keep(movies(), f"{name} (2021).mp4") for name in names]
    keep(movies(), "Never Here Before (1990).txt")
    result(opened, "kids.set", on=False)
    result(opened, "media.move", path=str(kept_here[0]), to="series")
    result(opened, "media.move", path=str(kept_here[1]), to="adult")
    result(opened, "media.trash", path=str(kept_here[2]))
    result(opened, "sharing.set", on=True, films=True)
    share = opened._share
    assert share is not None
    theirs = paired_with(share, monkeypatch, KID)
    for name in names:
        assert start(share, theirs, title=name)[1]["already"] is True, name
    assert start(share, theirs, title="Never Here Before", year=1990)[1]["already"] is False


def test_a_place_that_couldnt_be_written_is_written_at_the_next_look(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-24: after a full disk it was taken as written, so the next start of the engine
    knew nothing of it, and the deleted film came back from a device."""
    share.films = True
    theirs = paired_with(share, monkeypatch, KID)
    film = keep(movies(), "A Made-up Film (2021).mkv")
    real, tries = config.save_device_films, []

    def full(*_: Any, **__: Any) -> None:
        tries.append(1)
        raise ConfigError("Couldn't save the films on your devices: No space left on device.")

    monkeypatch.setattr(config, "save_device_films", full)
    for _ in range(2):  # the sync goes on all the same, and each one tries again
        assert ask(share, "/sync/v1/films", key=theirs)[0] == 200
    assert len(tries) == 2 and config.load_film_places() == []
    monkeypatch.setattr(config, "save_device_films", real)
    ask(share, "/sync/v1/films", key=theirs)
    assert len(config.load_film_places()) == 1
    monkeypatch.setattr(config, "save_device_films", full)
    ask(share, "/sync/v1/films", key=theirs)
    assert len(tries) == 2  # written: nothing more to write
    film.unlink()
    monkeypatch.setattr(sharing, "_places", None)  # the engine started again
    assert start(share, theirs)[1]["already"] is True


def test_the_places_films_were_in_are_kept_as_hashes_whatever_the_folder_does(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    share.films = True
    theirs = paired_with(share, monkeypatch, KID)
    keep(movies(), "A Made-up Film (2021).mkv")
    episode = kept("series", "Secret Pilot", show="A Made-up Show", season=1, episode=2)
    pilot = dict(kind="series", title="Secret Pilot", show="A MADE-UP SHOW", season=1, episode=2,
                 year=None)  # fmt: skip
    ask(share, "/sync/v1/films", key=theirs)
    text = config.device_films_path().read_text(encoding="utf-8")
    assert len(json.loads(text)["places"]) == 2
    assert "Made-up" not in text and "Secret" not in text and "Season" not in text

    # The disk they're on is away: nothing is forgotten, and nothing is sent again.
    away = movies().with_name("Unplugged")
    movies().rename(away)
    assert ask(share, "/sync/v1/films", key=theirs)[1]["movies"] == []
    for film in ({}, pilot):
        assert start(share, theirs, **film)[1]["already"] is True
    away.rename(movies())
    assert len(ask(share, "/sync/v1/films", key=theirs)[1]["movies"]) == 2
    episode.unlink()
    assert start(share, theirs, **pilot)[1]["already"] is True

    # The devices' own lists are kept beside them, each without losing the other; and a
    # sync with nothing new in the folder writes nothing.
    its_films(share, theirs, [device_film("dl-1")])
    assert len(config.load_film_places()) == 2 and len(config.load_device_films()) == 1
    before = config.device_films_path().stat().st_mtime_ns
    ask(share, "/sync/v1/films", key=theirs)
    start(share, theirs)
    assert config.device_films_path().stat().st_mtime_ns == before

    # The oldest go once there are more than are kept.
    monkeypatch.setattr(sharing, "MOST_PLACES", 2)
    keep(movies(), "Another Film (2000).mp4")
    ask(share, "/sync/v1/films", key=theirs)
    assert len(config.load_film_places()) == 2


def test_an_empty_file_of_the_films_name_isnt_the_film(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-11-10: a copy cut off part way left an empty file with the film's name, and a
    device sending the film again was told the computer had it already, so it never did."""
    share.films = True
    theirs = paired_with(share, monkeypatch, KID)
    movies().mkdir(parents=True, exist_ok=True)
    (movies() / "A Made-up Film (2021).mkv").write_bytes(b"")
    status, began = start(share, theirs)
    assert status == 200 and began["already"] is False
    # Nor is it a film to list.
    assert all(m["title"] != "A Made-up Film (2021)" for m in share.films_list()["movies"])
    # A film with something in it is.
    (movies() / "A Made-up Film (2021).mkv").write_bytes(FILM[:10])
    assert start(share, theirs)[1]["already"] is True


def test_episodes_and_anime_go_in_their_folders_never_over_a_file(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    share.films = True
    key = paired(share)
    places = []
    for about in (
        {"kind": "series", "show": "A Made-up Show", "season": 1, "episode": 2,
         "title": "Its Title", "type": "mp4"},
        {"kind": "anime", "show": "A Made-up Anime", "season": 0, "episode": 1, "title": ""},
        {"kind": "anime", "title": "An Anime Film", "year": "1999", "type": "webm"},
    ):  # fmt: skip
        status, began = start(share, key, **about)
        assert status == 200 and began["already"] is False, began
        places.append(began["upload"])
    # A file of the first one's name appears while it's arriving: it isn't written over.
    season = movies() / "Series" / "A Made-up Show" / "Season 1"
    episode = keep(season, "A Made-up Show S01E02 - Its Title.mp4", b"the owner's own copy")
    for upload in places:
        assert put(share, key, upload, 0, FILM)[1] == {"have": len(FILM), "kept": True}
    assert episode.read_bytes() == b"the owner's own copy"
    assert (season / "A Made-up Show S01E02 - Its Title (2).mp4").read_bytes() == FILM
    anime = movies() / "Anime"
    assert (anime / "A Made-up Anime" / "Specials" / "A Made-up Anime S00E01.mkv").is_file()
    assert (anime / "An Anime Film (1999).webm").is_file()
    # And each is read back from where it is as what it is.
    found = sorted(naming.kept_details(p.relative_to(movies()).as_posix())["kind"]
                   for p in movies().rglob("*") if p.is_file())  # fmt: skip
    assert found == ["anime", "anime", "series", "series"]


def test_what_a_device_says_of_a_film_is_checked(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    key = paired(share)
    # Not while the films switch is off.
    status, answer = start(share, key)
    assert (status, answer["error"]) == (403, "not_shared")
    status, answer = put(share, key, "u-" + "0" * 24, 0, FILM[:10])
    assert (status, answer["error"]) == (403, "not_shared")
    share.films = True
    for wrong in ({"kind": "video"}, {"kind": "documentary"}, {"show": "A Show"},
                  {"kind": "series", "season": 1}, {"title": "", "kind": "movie"},
                  {"kind": "series", "show": "A Show", "season": -1},
                  {"kind": "series", "show": "A Show", "episode": True},
                  {"type": "exe"}, {"type": None}, {"size": 0}, {"size": "12"},
                  {"size": True}, {"size": sharing.MOST_UPLOAD + 1}, {"title": 7}):  # fmt: skip
        status, answer = start(share, key, **wrong)
        assert (status, answer["error"]) == (400, "bad_request"), wrong
        assert answer["message"]
    sent = {"Authorization": "Bearer " + key, "Content-Type": "application/json"}
    for data in (b"not json", b"[]", b"7"):
        assert raw(share, "POST", "/sync/v1/uploads", data, sent)[0] == 400
    assert raw(share, "POST", "/sync/v1/uploads", b"{" + b" " * 5000 + b"}", sent)[0] == 413
    assert start(share, "not-a-key-" + "x" * 20)[0] == 401
    assert start(share, key, size=sharing.MOST_UPLOAD)[0] in (200, 500)  # 200 GB is the most
    assert list(uploads().glob("*.part")) == []  # nothing was sent: nothing is written


def test_a_part_is_checked_before_any_of_it_is_written(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    share.films = True
    mine, theirs = paired(share), paired_with(share, monkeypatch, KID)
    upload = start(share, mine)[1]["upload"]
    for wrong in ("not-an-upload", "u-" + "0" * 24, upload.upper()):
        status, answer = put(share, mine, wrong, 0, FILM[:10])
        assert (status, answer["error"]) == (404, "not_found"), wrong
    # Another device's upload is as good as none.
    status, answer = put(share, theirs, upload, 0, FILM[:10])
    assert (status, answer["error"]) == (404, "not_found")
    status, answer = put(share, "not-a-key-" + "x" * 20, upload, 0, FILM[:10])
    assert (status, answer["error"]) == (401, "not_paired")
    headers = {"Authorization": "Bearer " + mine}
    path = "/sync/v1/uploads/" + upload
    for ranges in (None, "bytes=0-9", "bytes 0-9/12", "bytes 5-4/" + str(len(FILM)),
                   f"bytes 0-{len(FILM)}/{len(FILM)}", "bytes 0-19/" + str(len(FILM))):  # fmt: skip
        sent = dict(headers, **({"Content-Range": ranges} if ranges else {}))
        status, answer = raw(share, "PUT", path, FILM[:10], sent)
        assert (status, answer["error"]) == (400, "bad_request"), ranges
    monkeypatch.setattr(sharing, "MOST_PART", 10)
    status, answer = put(share, mine, upload, 0, FILM[:11])
    assert (status, answer["error"]) == (413, "bad_request")
    assert not (uploads() / f"{upload}.part").exists()
    # Nothing else is ever put.
    for other in ("/sync/v1/library", "/sync/v1/uploads", "/sync/v1/watching"):
        assert raw(share, "PUT", other, b"", headers)[0] == 501


def test_a_part_cut_off_is_kept_as_far_as_it_came(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    share.films = True
    key = paired(share)
    upload = start(share, key)[1]["upload"]
    assert share.port is not None
    with socket.create_connection((LOOPBACK, share.port), timeout=10) as conn:
        head = (f"PUT /sync/v1/uploads/{upload} HTTP/1.1\r\nHost: localhost\r\n"
                f"Authorization: Bearer {key}\r\nContent-Length: {len(FILM)}\r\n"
                f"Content-Range: bytes 0-{len(FILM) - 1}/{len(FILM)}\r\n\r\n")  # fmt: skip
        conn.sendall(head.encode() + FILM[:1000])
        conn.shutdown(socket.SHUT_WR)  # the device went out of reach
        conn.recv(4096)
    assert before_long(lambda: start(share, key)[1]["have"] == 1000)
    assert put(share, key, upload, 1000, FILM[1000:])[1] == {"have": len(FILM), "kept": True}
    assert (movies() / "A Made-up Film (2021).mkv").read_bytes() == FILM


def test_a_film_that_cant_be_kept_is_kept_for_another_try(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    share.films = True
    key = paired(share)
    upload = start(share, key)[1]["upload"]
    real = fileops.keep_media
    full = OSError(errno.ENOSPC, "No space left on device")

    def no_room(*args: Any, **kwargs: Any) -> Path:
        raise FileOperationError(f"Couldn't keep it in {movies()}: no room.") from full

    monkeypatch.setattr(fileops, "keep_media", no_room)
    with caplog.at_level(logging.WARNING):
        status, answer = put(share, key, upload, 0, FILM)
    assert (status, answer["error"], answer["have"]) == (500, "unavailable", len(FILM))
    assert "room" in answer["message"] and str(movies()) not in answer["message"]
    assert "couldn't be kept" in caplog.text
    assert (uploads() / f"{upload}.part").read_bytes() == FILM  # kept, for another try
    # Started again, it's kept now: nothing more is sent.
    monkeypatch.setattr(fileops, "keep_media", real)
    assert start(share, key)[1] == {"upload": upload, "have": 0, "already": True}
    assert (movies() / "A Made-up Film (2021).mkv").read_bytes() == FILM
    assert list(uploads().iterdir()) == []


def test_the_same_film_sent_by_two_devices_at_once_is_kept_once(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-24: whether it's here was looked at only as each began to send, so two devices
    coming home left it twice."""
    share.films = True
    keys = [paired_with(share, monkeypatch, KID), paired(share, "Tablet")]
    theirs = [start(share, key)[1]["upload"] for key in keys]
    assert len(set(theirs)) == 2
    real = fileops._sync_file

    def slowly(fd: int) -> None:
        time.sleep(0.05)
        real(fd)

    monkeypatch.setattr(fileops, "_sync_file", slowly)
    said: list[tuple[int, Any]] = []
    sending = [
        threading.Thread(target=lambda k=key, u=upload: said.append(put(share, k, u, 0, FILM)))
        for key, upload in zip(keys, theirs, strict=True)
    ]
    for one in sending:
        one.start()
    for one in sending:
        one.join(20)
    assert said == [(200, {"have": len(FILM), "kept": True})] * 2  # each may let go of its own
    assert [p.name for p in movies().iterdir()] == ["A Made-up Film (2021).mkv"]
    assert list(uploads().iterdir()) == []


def test_sharing_switched_off_as_a_film_is_copied_leaves_nothing_behind(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    share.films = True
    key = paired(share)
    upload = start(share, key)[1]["upload"]
    copying, real = threading.Event(), fileops._sync_file

    def slowly(fd: int) -> None:
        if share._keeps:
            copying.set()
            while share.listening:
                time.sleep(0.01)
            time.sleep(0.3)
        real(fd)

    monkeypatch.setattr(fileops, "_sync_file", slowly)

    def send() -> None:
        with suppress(OSError, http.client.HTTPException, ValueError):
            put(share, key, upload, 0, FILM)

    threading.Thread(target=send, daemon=True).start()
    assert copying.wait(20)
    assert [p.name.startswith(".musicorg-") for p in movies().iterdir()] == [True]
    share.stop()
    assert list(movies().iterdir()) == []
    assert (uploads() / f"{upload}.part").read_bytes() == FILM  # for the next try


def test_switching_on_never_looks_up_the_computers_name(
    filled: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-24: the server's own class does, which asks the network, for half a minute when
    nobody answers, with everything else the app asked waiting."""
    asked: list[object] = []
    monkeypatch.setattr(socket, "getfqdn", lambda *name: asked.append(name) or "a name")
    share = sharing.Share(filled)
    share.start()
    try:
        assert ask(share, "/sync/v1/hello")[0] == 200 and share.port
    finally:
        share.stop()
    assert asked == []


def test_paired_devices_that_cant_be_read_just_now_arent_told_theyre_unpaired(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-24: every device was refused as one that was never paired."""
    key = paired(share)
    real = Path.read_text

    def fails(self: Path, *args: Any, **more: Any) -> str:
        if self.name == config.DEVICES_FILE_NAME:
            raise OSError(errno.EMFILE, "Too many open files")
        return real(self, *args, **more)

    with monkeypatch.context() as patched:
        patched.setattr(Path, "read_text", fails)
        with pytest.raises((OSError, http.client.HTTPException)):  # dropped, to try again
            ask(share, "/sync/v1/library", key=key)
    assert ask(share, "/sync/v1/library", key=key)[0] == 200


def test_a_film_goes_to_the_trash_though_where_it_was_cant_be_remembered(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """The owner's own delete never fails for the file that remembers it (2026-12-24)."""
    film = keep(movies(), "A Film (2020).mp4", FILM)
    config.save_device_films([], places=["a place"])
    kept_as = config.device_films_path().read_bytes()

    def fails(*_: Any, **more: Any) -> str:
        raise OSError(errno.EMFILE, "Too many open files")

    with monkeypatch.context() as patched:
        patched.setattr(Path, "read_text", fails)
        sharing.film_left(film)
    assert config.device_films_path().read_bytes() == kept_as


def test_a_movies_folder_on_a_disk_thats_away_isnt_an_empty_one(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-28: a video app was told there are no films, the Mac offered films that were
    on that disk, and a device sent a whole film before it was refused."""
    share.films = True
    key = paired(share)
    folders = config.media_folders()
    keep(folders["movies"], "A Film (2020).mp4", b"a film")
    keep(folders["media"], "A Video.mp4", b"a video")
    listed = the_list(share, key)["movies"]
    assert sorted(one["title"] for one in listed) == ["A Film (2020)", "A Video"]
    (film,) = ask(share, "/sync/v1/films", key=key)[1]["movies"]
    assert its_films(share, key, [device_film("dl-1")])[0] == 200
    (device,) = sharing.device_films()

    away = Path("/Volumes") / "A Made-up Disk" / "Movies"
    monkeypatch.setattr(config, "media_folders", lambda: {**folders, "movies": away})
    assert ask(share, "/sync/v1/films", key=key)[0] == 500
    for status, answer in (ask(share, "/sync/v1/films", key=key), start(share, key)):
        assert (status, answer["error"]) == (500, "unavailable")
        assert "isn't connected" in answer["message"]
    assert list(uploads().glob("*")) == []
    assert sharing.device_films() == []
    # Another folder altogether, not the one it had: nothing is known of what's in it.
    assert [one["title"] for one in the_list(share, key)["movies"]] == ["A Video"]
    with pytest.raises(UserError, match="isn't connected"):
        sharing.want_device_film(device["profile"], device["device"], "dl-1")
    # A film it was told of before, asked for now: not gone, only out of reach.
    share._film_files = {
        one.id: replace(one, path=away / one.path.name) for one in share._film_files.values()
    }
    where = "/sync/v1/files/" + quote(film["video"]["id"], safe="")
    status, answer = ask(share, where, key=key)
    assert status == 500 and "isn't connected" in answer["message"]
    share._film_files, share._films_built_at = {}, None  # the engine has started again since
    status, answer = ask(share, where, key=key)
    assert status == 500 and "isn't connected" in answer["message"]


def test_a_phone_is_still_told_of_films_whose_disk_is_away(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-29: with the Movies folder's disk unplugged, a phone player's sync went well and
    left it no films to choose from. What was there is named still, with what's in the other
    folder now; one asked for says why it can't be had."""
    share.films = True
    key = paired(share)
    folders = config.media_folders()
    film = keep(folders["movies"], "A Film (2020).mp4", b"a film")
    keep(folders["media"], "A Video.mp4", b"a video")
    listed = the_list(share, key)["movies"]
    assert sorted(one["title"] for one in listed) == ["A Film (2020)", "A Video"]

    unplugged = film.with_name("elsewhere")
    film.rename(unplugged)
    with monkeypatch.context() as patched:
        patched.setattr(config, "on_disk_away", lambda folder: folder == folders["movies"])
        keep(folders["media"], "Another Video.mp4", b"another video")
        now = the_list(share, key)["movies"]
        assert [one for one in now if one["kind"] == "movie"] == [
            one for one in listed if one["kind"] == "movie"
        ]
        assert sorted(one["title"] for one in now) == ["A Film (2020)", "A Video", "Another Video"]
        named = next(one for one in now if one["kind"] == "movie")["video"]["id"]
        status, answer = ask(share, "/sync/v1/files/" + quote(named, safe=""), key=key)
        assert (status, answer["error"]) == (404, "not_found")  # (its file is away; its disk isn't)
        patched.setattr(config, "on_disk_away", lambda path: path.is_relative_to(folders["movies"]))
        status, answer = ask(share, "/sync/v1/files/" + quote(named, safe=""), key=key)
        assert (status, answer["error"]) == (500, "unavailable")
        assert "Movies folder" in answer["message"]
    # Back, and it's what is really there again.
    assert sorted(one["title"] for one in the_list(share, key)["movies"]) == [
        "A Video", "Another Video"
    ]  # fmt: skip
    unplugged.rename(film)
    assert len(the_list(share, key)["movies"]) == 3


def test_a_device_isnt_asked_for_a_film_that_cant_be_kept(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-29: into a Movies folder the computer can only read, it was sent whole first."""
    share.films = True
    key = paired(share)
    assert its_films(share, key, [device_film("dl-1")])[0] == 200
    (device,) = sharing.device_films()
    monkeypatch.setattr(config, "is_read_only", lambda folder: True)
    status, answer = start(share, key)
    assert (status, answer["error"]) == (500, "unavailable")
    assert "can only read" in answer["message"] and list(uploads().glob("*")) == []
    with pytest.raises(UserError, match="can only read"):
        sharing.want_device_film(device["profile"], device["device"], "dl-1")
    # One that's there already needs nothing written: the device is told so, as ever.
    folder, name = naming.kept_place(
        "movie", "A Made-up Film", year=2021, root=config.media_folders()["movies"]
    )
    place = config.media_folders()["movies"].joinpath(*folder)
    place.mkdir(parents=True, exist_ok=True)
    (place / f"{name}.mkv").write_bytes(FILM)
    status, answer = start(share, key)
    assert status == 200 and answer["already"] is True
    monkeypatch.undo()


def test_a_film_needs_room_on_the_computer(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    share.films = True
    key = paired(share)

    class Usage:
        free = sharing.ROOM_TO_SPARE + len(FILM)  # room for it once, not twice

    monkeypatch.setattr(tools.shutil, "disk_usage", lambda path: Usage)
    status, answer = start(share, key)
    assert (status, answer["error"]) == (500, "unavailable")
    assert "room on the computer for “A Made-up Film” just now" in answer["message"]
    Usage.free += len(FILM)
    assert start(share, key)[0] == 200


def test_what_stopped_arriving_two_days_ago_is_cleared(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    share.films = True
    key = paired(share)
    old = start(share, key, title="An Old Film")[1]["upload"]
    assert put(share, key, old, 0, FILM[:100])[0] == 200
    long_ago = time.time() - sharing.UPLOAD_KEEP_S - 60
    for ending in (".part", ".json"):
        os.utime(uploads() / f"{old}{ending}", (long_ago, long_ago))
    new = start(share, key, title="A New Film")[1]["upload"]  # sweeps as it starts
    assert sorted(p.name for p in uploads().iterdir()) == [f"{new}.json"]
    assert start(share, key, title="An Old Film")[1]["have"] == 0
    assert sharing.sweep_uploads(config.app_dirs().cache) == 0
    assert sharing.sweep_uploads(config.app_dirs().cache / "nowhere") == 0


def test_nothing_private_is_logged_or_said(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    share.films = True
    keep(movies(), "A Film.mp4", b"a film")
    with caplog.at_level(logging.DEBUG):
        theirs = paired_with(share, monkeypatch, KID)
        answers = [ask(share, "/sync/v1/hello", key=theirs),
                   ask(share, "/sync/v1/films", key=theirs),
                   ask(share, "/sync/v1/watching", key=theirs),
                   send_watching(share, theirs, WATCHING), send_watching(share, theirs, []),
                   start(share, theirs)]  # fmt: skip
        upload = answers[-1][1]["upload"]
        answers += [put(share, theirs, upload, 5, FILM), put(share, theirs, upload, 0, FILM),
                    ask(share, "/sync/v1/library", key=theirs)]  # fmt: skip
    logged = caplog.text
    assert "sharing" in logged
    said = json.dumps(answers)
    for private in (theirs, hashlib.sha256(theirs.encode()).hexdigest(), LOOPBACK, "Bearer"):
        assert private not in logged, private
        assert private not in said, private
    home = str(config.app_dirs().cache.parent)
    assert home not in said  # nothing of where anything is kept is said to a device


# ---- a profile that's removed (2026-12-23) --------------------------------------------------


def test_a_removed_profiles_devices_and_records_go(
    opened: rpc.Server,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Until then its devices stayed paired, were given its old watching for ever, and what
    they sent was thrown away."""
    result(opened, "sharing.set", on=True, films=True)
    share = opened._share
    assert share is not None
    mine, theirs = paired(share, "iPad"), paired_with(share, monkeypatch, KID)
    again = paired_with(share, monkeypatch, KID)
    profile = config.current_profile()
    result(opened, "watching.set", profile=KID, watching=WATCHING)
    result(opened, "watching.set", profile=profile, watching={"watchlist": [title(9)]})
    for key, name in ((mine, "My Film"), (theirs, "Their Film")):
        assert send_watching(share, key, {"watchlist": [title(5)]})[0] == 200
        assert its_films(share, key, [device_film("dl-1")])[0] == 200
        upload = start(share, key, title=name)[1]["upload"]
        assert put(share, key, upload, 0, FILM[:100])[0] == 200
    codes = result(opened, "sharing.setup", profiles=[{"id": KID, "name": "Kid"},
                                                      {"id": profile, "name": "Me"}])  # fmt: skip
    setup = ask(share, "/sync/v1/setup", body={"code": codes["code"], "device": "iPad"})[1]
    writes = counted_watching_writes(monkeypatch)

    assert result(opened, "sharing.forget_profile", profile=KID) == {"devices": 2}
    assert len(writes) == 1
    for key in (theirs, again):
        for path in ("/sync/v1/watching", "/sync/v1/films", "/sync/v1/plugins"):
            status, answer = ask(share, path, key=key)
            assert (status, answer["error"]) == (401, "not_paired")
        assert ask(share, "/sync/v1/hello", key=key)[1]["known"] is False
    assert config.load_all_devices().keys() == {profile}
    for text in (config.devices_path().read_text(encoding="utf-8"),
                 json.dumps(written_watching()),
                 config.device_films_path().read_text(encoding="utf-8")):  # fmt: skip
        assert KID not in text and profile in text
    assert [one["profile"] for one in sharing.sent_watching()] == [profile]
    notes = [json.loads(note.read_text(encoding="utf-8")) for note in uploads().glob("*.json")]
    assert [note["profile"] for note in notes] == [profile]
    assert len(list(uploads().glob("*.part"))) == 1
    # A set-up under way can't pair with it any more; with the others it still can.
    for asked, status in ((KID, 403), (profile, 200)):
        said = {"setup": setup["setup"], "profile": sharing.profile_name(asked), "device": "iPad"}
        assert ask(share, "/sync/v1/pair", body=said)[0] == status, asked

    # Mine goes on as before.
    assert ask(share, "/sync/v1/watching", key=mine)[1]["watchlist"][0]["id"] == "tt0000009"
    # Again, or one that never had any: nothing to do, and no mistake.
    assert result(opened, "sharing.forget_profile", profile=KID) == {"devices": 0}
    result(opened, "sharing.set", on=False)
    assert result(opened, "sharing.forget_profile", profile="p_never") == {"devices": 0}
    for wrong in ({}, {"profile": ""}, {"profile": None}, {"profile": "../x"}, {"profile": 7}):
        assert code(opened, "sharing.forget_profile", **wrong) == rpc.INVALID_PARAMS
    assert len(config.load_devices()) == 2  # mine, and the one the set-up paired


def kept_of(profile: str) -> dict[str, bool]:
    """What there still is of a profile's, on the disk."""
    given = written_watching()
    return {
        "devices": bool(config.load_all_devices().get(profile)),
        "films": any(one["profile"] == profile for one in config.load_device_films()),
        "watching": profile in given["given"]
        or any(one["profile"] == profile for one in given["sent"]),
        "uploads": any(profile in note.read_text("utf-8") for note in uploads().glob("*.json")),
        "copies": bool(config.record_copies(profile)),
    }


@pytest.mark.parametrize("part", ["devices", "films", "watching", "copies"])
def test_every_part_of_a_removal_is_done_whatever_one_fails_at(
    opened: rpc.Server,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
    part: str,
) -> None:
    """2026-12-24: a full disk at one part left the ones after it for good; and copies that
    couldn't be deleted were answered as gone."""
    result(opened, "sharing.set", on=True, films=True)
    share = opened._share
    assert share is not None
    theirs = paired_with(share, monkeypatch, KID)
    result(opened, "watching.set", profile=KID, watching=WATCHING)
    result(opened, "records.copy", profile=KID, records={"watchlist": "[]"})
    assert send_watching(share, theirs, {"watchlist": [title(5)]})[0] == 200
    assert its_films(share, theirs, [device_film("dl-1")])[0] == 200
    assert put(share, theirs, start(share, theirs)[1]["upload"], 0, FILM[:100])[0] == 200
    sharing.flush()
    assert all(kept_of(KID).values())

    def full(*_: Any, **__: Any) -> None:
        raise ConfigError("Couldn't save it: No space left on device.")

    unlink = Path.unlink

    def held(self: Path, missing_ok: bool = False) -> None:
        if self.name.startswith("records-"):
            raise PermissionError(1, "Operation not permitted")
        unlink(self, missing_ok=missing_ok)

    with monkeypatch.context() as patched:
        if part == "copies":
            patched.setattr(Path, "unlink", held)
        else:
            its = {"devices": "save_devices", "films": "save_device_films",
                   "watching": "save_watching_text"}  # fmt: skip
            patched.setattr(config, its[part], full)
        for _ in range(2):  # asked again while it's still so: still not told it's all gone
            assert code(opened, "sharing.forget_profile", profile=KID) == rpc.USER_ERROR
            assert kept_of(KID) == {one: one == part for one in kept_of(KID)}
        # Its devices aren't paired any more, even while their keys are still in the file.
        assert ask(share, "/sync/v1/watching", key=theirs)[0] == 401
    result(opened, "sharing.forget_profile", profile=KID)  # there's room again
    assert not any(kept_of(KID).values())


def test_nothing_under_way_brings_a_removed_profile_back(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-24: a request past its key check as the profile was removed was kept after it:
    its watching for ever, never taken by an app that has no such profile."""
    share.films = True
    theirs = paired_with(share, monkeypatch, KID)

    def meanwhile(name: str) -> None:
        """The profile's removed as `name` is under way."""
        real = getattr(sharing, name)

        def then(*given: Any, **more: Any) -> Any:
            monkeypatch.setattr(sharing, name, real)
            answer = real(*given, **more)
            sharing.forget_profile(KID)
            return answer

        monkeypatch.setattr(sharing, name, then)

    def again() -> str:
        config.profiles_there([KID])
        return paired_with(share, monkeypatch, KID)

    meanwhile("check_watching")
    status, answer = send_watching(share, theirs, WATCHING)
    assert (status, answer["error"]) == (401, "not_paired") and sharing.sent_watching() == []
    theirs = again()
    meanwhile("check_device_films")
    status, answer = its_films(share, theirs, [device_film("dl-1")])
    assert (status, answer["error"]) == (401, "not_paired") and config.load_device_films() == []
    config.profiles_there([KID])
    shown = share.new_setup_code(sharing.setup_profiles([{"id": KID, "name": "Kid"}]))["code"]
    setup = ask(share, "/sync/v1/setup", body={"code": shown, "device": "iPad"})[1]
    meanwhile("_device_kind")
    said = {"setup": setup["setup"], "profile": sharing.profile_name(KID), "device": "iPad"}
    assert ask(share, "/sync/v1/pair", body=said)[0] == 403
    assert config.load_all_devices() == {}


def test_a_removed_profile_is_kept_nothing_until_the_app_names_it_again(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    begun, go, real = threading.Event(), threading.Event(), sharing.check_watching

    def slowly(*given: Any, **more: Any) -> Any:
        begun.set()
        assert go.wait(10)
        return real(*given, **more)

    # Its watching is on the way when it's removed: the removal waits its turn behind it, and
    # the app's other requests don't wait behind the removal.
    monkeypatch.setattr(sharing, "check_watching", slowly)
    for number, method, more in ((901, "watching.set", {"watching": WATCHING}),
                                 (902, "sharing.forget_profile", {})):  # fmt: skip
        line = {
            "jsonrpc": "2.0",
            "id": number,
            "method": method,
            "params": {"profile": KID, **more},
        }
        opened.handle_line(json.dumps(line).encode("utf-8"))
    assert begun.wait(5)
    line = {"jsonrpc": "2.0", "id": 903, "method": "sharing.status"}
    opened.handle_line(json.dumps(line).encode("utf-8"))

    def answered() -> list[int]:
        return [one["id"] for one in out.lines() if one.get("id") in (901, 902, 903)]

    assert before_long(lambda: answered() == [903])
    go.set()
    assert before_long(lambda: answered() == [903, 901, 902])
    asked = {"watching": WATCHING, "records": {"watchlist": "[]"}}
    for method in ("watching.set", "records.copy"):
        assert code(opened, method, profile=KID, **asked) == rpc.USER_ERROR
    assert sharing.given_watching(KID) is None and config.record_copies(KID) == []
    result(opened, "sharing.profiles", profiles=[{"id": "p_other", "name": "Other"}])
    assert code(opened, "watching.set", profile=KID, **asked) == rpc.USER_ERROR
    result(opened, "sharing.profiles", profiles=[{"id": KID, "name": "Kid"}])
    result(opened, "watching.set", profile=KID, **asked)
    assert result(opened, "records.copy", profile=KID, **asked)["kept"] is True
    assert sharing.given_watching(KID) is not None


# ---- the writer: fileops (2026-10-16) ------------------------------------------------------


class Connection(io.RawIOBase):
    """Stands in for a device's connection: `data`, then the connection ends (or `fails`
    after so many bytes)."""

    def __init__(self, data: bytes, fails_after: int | None = None) -> None:
        self.data, self.at, self.fails_after = data, 0, fails_after

    def read(self, n: int = -1) -> bytes:  # type: ignore[override]
        if self.fails_after is not None and self.at >= self.fails_after:
            raise TimeoutError("the device went silent")
        end = len(self.data) if n < 0 else self.at + n
        if self.fails_after is not None:
            end = min(end, self.fails_after)
        chunk, self.at = self.data[self.at : end], min(end, len(self.data))
        return chunk


@pytest.fixture
def arriving(tmp_path: Path) -> Iterator[tuple[Path, Path]]:
    """The app's cache folder, and its uploads folder in it."""
    cache = tmp_path / "cache"
    folder = fileops.make_cached_folder(cache / fileops.UPLOADS_DIR, cache=cache)
    yield cache, folder


def test_a_part_is_written_where_it_belongs(arriving: tuple[Path, Path]) -> None:
    cache, folder = arriving
    part = folder / "u-1.part"
    assert fileops.write_upload_part(part, 0, Connection(FILM[:100]), 100, cache=cache) == 100
    assert fileops.write_upload_part(part, 100, Connection(FILM[100:]), len(FILM) - 100,
                                     cache=cache) == len(FILM) - 100  # fmt: skip
    assert part.read_bytes() == FILM
    if os.name != "nt":
        assert part.stat().st_mode & 0o077 == 0  # readable by this user only


def test_a_part_cut_off_counts_only_what_arrived(arriving: tuple[Path, Path]) -> None:
    """A crash, the network's or the computer's: what was counted is what's there."""
    cache, folder = arriving
    part = folder / "u-1.part"
    # The connection ends early, or goes silent: what arrived is written, and counted.
    assert fileops.write_upload_part(part, 0, Connection(FILM[:30]), 100, cache=cache) == 30
    assert fileops.write_upload_part(part, 30, Connection(FILM[30:], fails_after=20), 100,
                                     cache=cache) == 20  # fmt: skip
    assert part.read_bytes() == FILM[:50]
    # Bytes beyond what was counted (the computer stopped before the note was saved) are
    # cut off by the next part, which goes where the count says.
    assert fileops.write_upload_part(part, 40, Connection(b"X" * 5), 5, cache=cache) == 5
    assert part.read_bytes() == FILM[:40] + b"X" * 5
    # Told to stop (sharing was switched off): it stops after the chunk it's on.
    asked: list[int] = []
    big = FILM * 40  # more than one chunk
    written = fileops.write_upload_part(part, 0, Connection(big), len(big), cache=cache,
                                        going_on=lambda n: asked.append(n) or False)  # fmt: skip
    assert written == asked[0] < len(big) and part.stat().st_size == written


def test_a_part_must_follow_on_from_what_arrived(arriving: tuple[Path, Path]) -> None:
    cache, folder = arriving
    part = folder / "u-1.part"
    with pytest.raises(UserError):
        fileops.write_upload_part(part, 10, Connection(FILM), 10, cache=cache)
    assert part.stat().st_size == 0
    with pytest.raises(ValueError):
        fileops.write_upload_part(part, -1, Connection(FILM), 10, cache=cache)


def test_parts_are_written_only_in_the_caches_uploads_folder(
    arriving: tuple[Path, Path], tmp_path: Path
) -> None:
    cache, folder = arriving
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    (cache / "torrents").mkdir()
    for wrong in (cache / "u-1.part", cache / "torrents" / "u-1.part", elsewhere / "u-1.part",
                  folder / "inside" / "u-1.part", folder / ".." / "u-1.part"):  # fmt: skip
        with pytest.raises(OutsideLibraryError):
            fileops.write_upload_part(wrong, 0, Connection(FILM), 10, cache=cache)
        with pytest.raises(OutsideLibraryError):
            fileops.write_upload_note(wrong, "{}", cache=cache)
    for junk in (".hidden", ".DS_Store", "._u-1.part"):
        with pytest.raises(ValueError):
            fileops.write_upload_part(folder / junk, 0, Connection(FILM), 10, cache=cache)
    assert list(elsewhere.iterdir()) == [] and not (cache / "u-1.part").exists()
    # Something in the way of a name: a folder, or a link to somewhere else.
    (folder / "u-2.part").mkdir()
    with pytest.raises(OutsideLibraryError):
        fileops.write_upload_part(folder / "u-2.part", 0, Connection(FILM), 10, cache=cache)
    target = elsewhere / "Precious.mp4"
    target.write_bytes(b"the owner's own")
    try:
        (folder / "u-3.part").symlink_to(target)
        moved = tmp_path / "moved-uploads"
        moved.mkdir()
    except OSError:
        return  # Windows without the right to make links: there's nothing to follow
    with pytest.raises(OutsideLibraryError):
        fileops.write_upload_part(folder / "u-3.part", 0, Connection(FILM), 10, cache=cache)
    with pytest.raises(OutsideLibraryError):
        fileops.write_upload_note(folder / "u-3.part", "{}", cache=cache)
    assert target.read_bytes() == b"the owner's own"
    # The uploads folder itself a link to somewhere else: nothing is written through it.
    (folder / "u-3.part").unlink()
    (folder / "u-2.part").rmdir()
    folder.rmdir()
    folder.symlink_to(moved, target_is_directory=True)
    with pytest.raises(OutsideLibraryError):
        fileops.write_upload_part(folder / "u-1.part", 0, Connection(FILM), 10, cache=cache)
    assert list(moved.iterdir()) == []


def test_a_note_is_replaced_whole(
    arriving: tuple[Path, Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    cache, folder = arriving
    note = folder / "u-1.json"
    fileops.write_upload_note(note, '{"have": 1}', cache=cache)
    fileops.write_upload_note(note, '{"have": 2}', cache=cache)
    assert json.loads(note.read_text(encoding="utf-8")) == {"have": 2}

    def fails(src: Path, dst: Path) -> None:
        raise OSError(errno.EIO, "the disk went away")

    monkeypatch.setattr(fileops, "_replace", fails)
    with pytest.raises(FileOperationError):
        fileops.write_upload_note(note, '{"have": 3}', cache=cache)
    assert json.loads(note.read_text(encoding="utf-8")) == {"have": 2}  # the old one, whole
    assert [p.name for p in folder.iterdir()] == ["u-1.json"]  # and no temp file left


def test_a_stop_writes_what_another_thread_was_still_to_write(
    share: sharing.Share,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """The timer's thread was still writing what was watched as the engine stopped: the
    thread ended with the engine, and it was lost (2026-12-25). The stop waits for it."""
    real, taken, go_on = config.save_watching_text, threading.Event(), threading.Event()
    held: list[threading.Thread] = []

    def slow(text: str, *, path: Path) -> None:
        if not held:
            held.append(threading.current_thread())
            taken.set()
            go_on.wait(10)
        real(text, path=path)

    monkeypatch.setattr(config, "save_watching_text", slow)
    sharing.set_watching(config.current_profile(), WATCHING)
    assert taken.wait(10)
    assert held != [threading.main_thread()]
    threading.Timer(0.3, go_on.set).start()
    sharing.flush()
    assert config.current_profile() in config.load_watching()["given"]
