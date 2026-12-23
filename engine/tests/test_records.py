"""A copy of each day's records of a profile's (2026-12-23, the owner's yes to "A daily copy of
the Watchlist and what's watched"): `config` keeps it, `records.*` asks for it."""

from __future__ import annotations

import json
import os
from datetime import date, timedelta
from typing import Any

import pytest
from test_rpc import Capture, code, out, result, server  # noqa: F401  (fixtures)

from musicorg import config, rpc
from musicorg.errors import ConfigError

MINE, OTHERS = "p_mine", "p_mine-2"  # (one's id begins with the other's)
RECORDS = {"watchlist": '[{"id":"tt0000001","name":"Amélie"}]', "finished": "{}"}
FIRST = date(2026, 12, 20)


@pytest.fixture
def day(monkeypatch: pytest.MonkeyPatch) -> list[date]:
    """The computer's day, to be moved by the test."""
    now = [FIRST]
    monkeypatch.setattr(config, "_today", lambda: now[0])
    return now


def names() -> list[str]:
    folder = config.records_folder()
    return sorted(one.name for one in folder.iterdir()) if folder.is_dir() else []


def test_a_days_copy_is_made_once_and_never_written_over(day: list[date]) -> None:
    assert config.copy_records(MINE, RECORDS) == (True, "2026-12-20")
    assert names() == ["records-p_mine-2026-12-20.json"]
    assert config.records_folder().parent == config.watching_path().parent
    # Later the same day the records have changed: the copy is still the day's first.
    assert config.copy_records(MINE, {"watchlist": "[]"}) == (False, "2026-12-20")
    assert config.read_records(MINE, "2026-12-20") == RECORDS
    if os.name != "nt":  # this user's only, as every file there
        path = config.records_folder() / names()[0]
        assert path.stat().st_mode & 0o077 == 0


def test_the_newest_seven_of_each_profile_are_kept(day: list[date]) -> None:
    config.copy_records(OTHERS, RECORDS)
    for _ in range(9):
        assert config.copy_records(MINE, RECORDS)[0]
        day[0] += timedelta(days=1)
    kept = [one for one, _ in config.record_copies(MINE)]
    assert kept == [f"2026-12-{n}" for n in range(28, 21, -1)]  # the newest first
    # Another profile's is another profile's, though its id begins the same.
    assert [one for one, _ in config.record_copies(OTHERS)] == ["2026-12-20"]
    assert all(size > 0 for _, size in config.record_copies(MINE))


def test_a_removed_profiles_copies_go_with_it(server: rpc.Server, day: list[date]) -> None:  # noqa: F811
    result(server, "engine.hello", client="pytest", client_version="1")
    config.copy_records(MINE, RECORDS)
    config.copy_records(OTHERS, RECORDS)
    half = config.records_folder() / ".records-p_mine-2026-12-19.json.abc.tmp"
    half.write_text("{", encoding="utf-8")  # the engine was stopped as it wrote one
    assert result(server, "sharing.forget_profile", profile=MINE) == {"devices": 0}
    assert names() == ["records-p_mine-2-2026-12-20.json"]
    assert config.record_copies(MINE) == []


def test_a_copy_that_was_never_finished_goes_at_the_next(day: list[date]) -> None:
    config.copy_records(MINE, RECORDS)
    left = config.records_folder() / ".records-p_mine-2026-12-20.json.abc.tmp"
    left.write_text("{", encoding="utf-8")
    assert [one for one, _ in config.record_copies(MINE)] == ["2026-12-20"]  # it's no copy
    day[0] += timedelta(days=1)
    config.copy_records(MINE, RECORDS)
    assert names() == ["records-p_mine-2026-12-20.json", "records-p_mine-2026-12-21.json"]


def test_a_copy_cut_short_leaves_nothing_by_its_name(
    day: list[date], monkeypatch: pytest.MonkeyPatch
) -> None:
    def full(*_: Any) -> None:
        raise OSError(28, "No space left on device")

    with monkeypatch.context() as patched:
        patched.setattr(config.os, "replace", full)
        with pytest.raises(ConfigError, match="Couldn't keep today's copy"):
            config.copy_records(MINE, RECORDS)
    assert names() == [] and config.record_copies(MINE) == []
    assert config.copy_records(MINE, RECORDS)[0]  # and the day still gets its copy


def test_an_old_copy_that_cant_be_deleted_doesnt_lose_todays(
    day: list[date], monkeypatch: pytest.MonkeyPatch
) -> None:
    for _ in range(7):
        config.copy_records(MINE, RECORDS)
        day[0] += timedelta(days=1)

    def held(self: Any, missing_ok: bool = False) -> None:
        raise PermissionError(13, "Permission denied")

    with monkeypatch.context() as patched:
        patched.setattr(type(config.records_folder()), "unlink", held)
        assert config.copy_records(MINE, RECORDS) == (True, "2026-12-27")
    assert len(names()) == 8
    day[0] += timedelta(days=1)
    config.copy_records(MINE, RECORDS)
    assert len(names()) == 7  # it goes at the next


def test_a_clock_that_was_once_ahead_doesnt_cost_each_days_copy(day: list[date]) -> None:
    """2026-12-24: seven copies of days still to come were the newest, so each day's own was
    deleted as soon as it was made, for as long as the clock had been ahead."""
    day[0] = date(2027, 3, 1)
    for _ in range(7):
        config.copy_records(MINE, {"watchlist": "ahead"})
        day[0] += timedelta(days=1)
    day[0] = FIRST
    for n in range(8):
        assert config.copy_records(MINE, {"watchlist": f"day {n}"})[0]
        today = day[0].isoformat()
        assert config.read_records(MINE, today) == {"watchlist": f"day {n}"}
        assert config.copy_records(MINE, RECORDS) == (False, today)  # it's there to stay
        assert len(names()) == 7
        day[0] += timedelta(days=1)
    kept = [one for one, _ in config.record_copies(MINE)]
    assert kept == [f"2026-12-{n}" for n in range(27, 20, -1)]  # and those to come are gone


def test_a_damaged_copy_says_so_and_a_day_without_one_too(day: list[date]) -> None:
    config.copy_records(MINE, RECORDS)
    path = config.records_folder() / names()[0]
    for odd in ("not json", "[]", '{"records": 5}'):
        path.write_text(odd, encoding="utf-8")
        with pytest.raises(ConfigError, match="damaged"):
            config.read_records(MINE, "2026-12-20")
    for never in ("2026-12-19", "", "../../config", "٢٠٢٦-١٢-٢٠"):
        with pytest.raises(ConfigError, match="no copy of that day"):
            config.read_records(MINE, never)


def test_the_app_asks_for_copies(
    server: rpc.Server,  # noqa: F811
    day: list[date],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Needs no open library: they're the app's own records, not the library's."""
    result(server, "engine.hello", client="pytest", client_version="1")
    assert result(server, "records.copies", profile=MINE) == {"copies": []}
    first = result(server, "records.copy", profile=MINE, records=RECORDS)
    assert first == {"kept": True, "day": "2026-12-20"}
    again = result(server, "records.copy", profile=MINE, records={"watchlist": "[]"})
    assert again == {"kept": False, "day": "2026-12-20"}
    (copy,) = result(server, "records.copies", profile=MINE)["copies"]
    assert copy["day"] == "2026-12-20"
    assert copy["size"] == (config.records_folder() / names()[0]).stat().st_size
    assert result(server, "records.read", profile=MINE, day="2026-12-20") == {"records": RECORDS}
    assert code(server, "records.read", profile=MINE, day="2026-12-19") == rpc.USER_ERROR
    # Nothing is a copy of nothing: it would take the day's place, and in a week every other's.
    for wrong in ({}, {"watchlist": []}, None, "text"):
        asked = {"profile": OTHERS, "records": wrong}
        assert code(server, "records.copy", **asked) == rpc.INVALID_PARAMS
    for method in rpc.RECORDS_LANE:
        given = {"records": RECORDS, "day": "2026-12-20"}
        assert code(server, method, profile="../p", **given) == rpc.INVALID_PARAMS
    monkeypatch.setattr(config, "RECORDS_MOST", 1000)
    over = {"watchlist": "é" * 600}  # counted as it's written, not by its letters
    assert code(server, "records.copy", profile=OTHERS, records=over) == rpc.INVALID_PARAMS
    assert result(server, "records.copies", profile=OTHERS) == {"copies": []}


def test_records_are_kept_whatever_letters_are_in_them(day: list[date]) -> None:
    half = {"names": json.loads('"\\ud83c"')}  # half a letter, as a name cut short can end
    assert config.copy_records(MINE, half)[0]
    assert config.read_records(MINE, "2026-12-20") == half


def test_the_copy_never_holds_the_other_requests_up() -> None:
    """Some megabytes flushed to a busy disk as the app opens: never on the main line, nor in
    front of what paired devices sent, which the app's opening waits for."""
    for method in rpc.RECORDS_LANE:
        assert rpc.LANE_OF[method] == "records"
    assert "records" not in {rpc.LANE_OF[one] for one in (*rpc.WATCHING_LANE, *rpc.FILM_LANE)}
