"""The app's own settings files (accounts.json, devices.json, addons.json, devicefilms.json,
and since 2026-12-25 watching.json and downloads.json):
one that can't be read is never written over (2026-12-24). One that couldn't be read for a
moment was taken for one that isn't there, and the next save lost everything in it."""

from __future__ import annotations

import errno
import json
import threading
from collections.abc import Callable
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import pytest
from test_rpc import Capture, opened, out, result, root, server  # noqa: F401  (fixtures)

from musicorg import addons, config, library, queue, rpc, sharing
from musicorg.errors import ConfigError

ADDON = {"id": "a.b", "name": "Films", "version": "1", "types": [], "resources": [],
         "catalogs": [], "address": "https://x.invalid/manifest.json",
         "base": "https://x.invalid"}  # fmt: skip
DEVICE = {"id": "d_1", "device": "iPhone"}
THEN = datetime.now(UTC).isoformat()
FILMS = [{"device": "d_1", "profile": "default", "films": []}]

# Each file: how something is put in it, how it's read, and a change that reads it first.
KEPT: dict[str, tuple[Callable[[], Any], Callable[[], Any], Callable[[], Any]]] = {
    "accounts.json": (
        lambda: config.save_computer_account("tmdb", {"browser": "a made-up one"}),
        lambda: config.load_computer_account("tmdb"),
        lambda: config.save_account("lastfm", {"user": "somebody"}),
    ),
    "devices.json": (
        lambda: config.save_devices([DEVICE], profile="another"),
        lambda: config.load_all_devices(),
        lambda: config.save_devices([DEVICE]),
    ),
    "addons.json": (
        lambda: config.save_addons([ADDON], offered=list(addons.STARTING)),
        lambda: config.load_addons(),
        lambda: addons.mark_adult("a.b", True),
    ),
    "devicefilms.json": (
        lambda: config.save_device_films(FILMS, places=["a place"]),
        lambda: config.load_device_films(),
        lambda: config.save_device_films([]),
    ),
    "watching.json": (
        lambda: config.save_watching({"given": {"default": {"revision": "r"}}, "sent": []}),
        lambda: config.load_watching()["given"],
        lambda: sharing.set_watching("another", {}),
    ),
    "downloads.json": (
        lambda: config.save_download_times([THEN]),
        lambda: config.load_download_times(),
        lambda: count_one(),
    ),
}


def count_one() -> None:
    """A download of a new library's, on a computer that has counted others'."""
    where = config.app_dirs().cache / "a library"
    if not where.exists():
        where.parent.mkdir(parents=True, exist_ok=True)
        library.init(where)
    with library.open(where, write=True, command="pytest") as lib:
        queue.spend_download(lib.paths, "a test")


@pytest.fixture(autouse=True)
def nobody_told() -> None:
    config.when_put_aside(None)
    config._untold.clear()


def in_settings() -> list[str]:
    # (config.json remembers the library `count_one` makes.)
    there = (p.name for p in config.app_dirs().config.iterdir())
    return sorted(name for name in there if name != "config.json")


@pytest.mark.parametrize("name", list(KEPT))
def test_a_file_that_cant_be_read_just_now_is_left_as_it_is(
    name: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    put, read, change = KEPT[name]
    put()
    path = config.app_dirs().config / name
    before, was = path.read_bytes(), read()
    real = Path.read_text

    def too_many(self: Path, *args: Any, **more: Any) -> str:
        if self.name == name:
            raise OSError(errno.EMFILE, "Too many open files")
        return real(self, *args, **more)

    with monkeypatch.context() as patched:
        patched.setattr(Path, "read_text", too_many)
        for ask in (read, change):
            with pytest.raises(ConfigError, match="couldn't read its own file.*Too many open"):
                ask()
    assert path.read_bytes() == before and in_settings() == [name]
    assert read() == was  # readable again: it's all there


@pytest.mark.parametrize("damage", ['{"addons": [', "", "[1, 2]", "\x00\x00", None])
@pytest.mark.parametrize("name", list(KEPT))
def test_a_damaged_file_is_put_aside_and_the_owner_told_once(name: str, damage: str | None) -> None:
    put, read, change = KEPT[name]
    path = config.app_dirs().config / name
    path.parent.mkdir(parents=True)
    # (None: whole JSON, with something else where what it's for should be.)
    wrong = damage if damage is not None else json.dumps(
        {"addons": "x", "profiles": [1], "devices": "x", "given": [1], "times": "x"}
    )  # fmt: skip
    path.write_text(wrong, encoding="utf-8")
    told: list[dict[str, str]] = []
    assert not read()  # taken for none...
    config.when_put_aside(told.append)  # (put aside before the app was there to be told)
    aside = next(p for p in path.parent.iterdir() if p.name.startswith(f"{path.stem}.damaged-"))
    assert aside.read_text(encoding="utf-8") == wrong  # ...and kept, under another name
    assert [(one["file"], one["kept_as"]) for one in told] == [(name, aside.name)]
    assert name in told[0]["message"] and aside.name in told[0]["message"]
    # A new one is begun, the old one stays, and nobody is told again.
    put()
    assert read() and len(told) == 1 and in_settings() == sorted([aside.name, name])
    # Damaged again the same day: put aside beside the first, never over it.
    path.write_text("{", encoding="utf-8")
    assert not read()
    assert aside.read_text(encoding="utf-8") == wrong and len(told) == 2
    assert told[1]["kept_as"] not in ("", aside.name) and len(in_settings()) == 2


def test_a_damaged_file_that_cant_be_put_aside_isnt_written_over(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    path = config.addons_path()
    path.parent.mkdir(parents=True)
    path.write_text("{", encoding="utf-8")

    def refused(*_: object) -> None:
        raise OSError(errno.EACCES, "Permission denied")

    monkeypatch.setattr(config.os, "rename", refused)
    with pytest.raises(ConfigError, match="couldn't be put aside"):
        config.save_addons([ADDON])
    assert path.read_text(encoding="utf-8") == "{"


def test_the_app_is_told_of_a_file_put_aside(
    server: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
) -> None:
    path = config.accounts_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("{", encoding="utf-8")
    assert config.load_accounts() == {}  # before the app has said hello
    assert out.notes("settings.put_aside") == []
    result(server, "engine.hello", client="pytest")
    config.load_accounts()
    (said,) = out.notes("settings.put_aside")
    assert said["file"] == "accounts.json" and "sign in again" in said["message"]


def test_two_sign_ins_saved_at_once_are_both_kept(monkeypatch: pytest.MonkeyPatch) -> None:
    """Each save reads the whole file and writes it back: one at a time."""
    real, both = config._write_atomic, threading.Barrier(2)

    def slowly(path: Path, text: str) -> None:
        try:
            both.wait(0.3)  # both have read it by now, if both may
        except threading.BrokenBarrierError:
            pass
        real(path, text)

    monkeypatch.setattr(config, "_write_atomic", slowly)
    saves = [
        threading.Thread(target=config.save_account, args=("lastfm", {"user": "a"})),
        threading.Thread(target=config.save_computer_account, args=("tmdb", {"browser": "b"})),
    ]
    for one in saves:
        one.start()
    for one in saves:
        one.join(10)
    assert config.load_accounts() == {"lastfm": {"user": "a"}}
    assert config.load_computer_account("tmdb") == {"browser": "b"}
