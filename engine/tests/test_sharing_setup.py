"""sharing (2026-11-06): a video app set up with every profile by one code.

The owner: "Is there a way to automatically pair the accounts to any new devices? So that i
dont have to pair every new device to each account, and it grabs the plugins, etc from that
account?" Asked, they chose that it still takes a code, and that every plugin is copied, one
set up by its own address too. `POST /sync/v1/setup` with the set-up code tells a device the
profiles and the plugins and gives it a pass; each account then pairs with its profile by
that pass (`POST /sync/v1/pair`), one key each, as by hand.

Since 2026-12-24 it's the one code for every device: sent to `POST /sync/v1/pair` it pairs that
one with the profile that's open (the owner: "Is it possible to make it only one 6 code to
sync?").

Every share here listens on this computer's own loopback address only (conftest), and is
asked over real HTTP. No code, pass or key is written in this file: each is made while the
test runs. The plugins are made up, at addresses that are never asked.
"""

from __future__ import annotations

import json
import logging
import threading
import time
import uuid
from collections.abc import Iterator
from typing import Any

import pytest
from conftest import LOOPBACK
from test_rpc import Capture, code, opened, out, result, root, server  # noqa: F401  (fixtures)
from test_sharing import ask, paired, wrong  # noqa: F401  (fixtures)
from test_sharing import filled as filled  # noqa: F401  (a fixture)
from test_sharing import share as share  # noqa: F401  (a fixture)

from musicorg import config, rpc, sharing
from musicorg.errors import ConfigError
from musicorg.library import Library

OWNER, OTHER, KID = "default", "c-profile", "kid-profile"
PROFILES = [
    {"id": OWNER, "name": "D", "child": False},
    {"id": OTHER, "name": "  C  ", "child": False, "ratings": ["G"]},  # not a child's: no ratings
    {"id": KID, "name": "Made-up Kid", "child": True, "ratings": ["PG", "G", "X18", "M"]},
]
# A made-up setting a plugin's address may carry, built while the test runs.
SET_UP = "token=" + "a1B2" * 6
PLAIN = {
    "id": "made.up.plain",
    "name": "Made-up Plain",
    "address": "https://addons.example/plain/manifest.json",
}
OWN = {"id": "made.up.own", "name": "Made-up Own Set-up",
       "address": f"https://addons.example/{SET_UP}/manifest.json"}  # fmt: skip
ADULT = {"id": "made.up.adult", "name": "Made-up Adults Only", "adult": True,
         "address": "https://adults.example/manifest.json"}  # fmt: skip
ODD = {"id": "made.up.odd", "name": "Made-up Odd", "address": "file:///nowhere/manifest.json"}


def code_for(share: sharing.Share, profiles: list[dict[str, Any]] = PROFILES) -> str:
    return share.new_setup_code(sharing.setup_profiles(profiles))["code"]


def set_up(share: sharing.Share, shown: str, device: str = "Android") -> tuple[int, Any]:
    return ask(share, "/sync/v1/setup", body={"code": shown, "device": device})


def by_pass(share: sharing.Share, given: str, profile: str, **sent: Any) -> tuple[int, Any]:
    key = sent.pop("key", None)
    body = {"setup": given, "profile": profile, "device": "Android", **sent}
    return ask(share, "/sync/v1/pair", key=key, body=body)


def lines(profile: str) -> list[dict[str, Any]]:
    return sharing._saved(profile)


def test_one_code_tells_a_device_every_profile_and_the_plugins(share: sharing.Share) -> None:
    config.save_addons([PLAIN, ADULT, OWN, ODD])
    status, answer = set_up(share, code_for(share))
    assert status == 200, answer
    assert set(answer) == {"format", "setup", "seconds", "profiles", "plugins"}
    assert answer["format"] == 1 and answer["seconds"] == sharing.SETUP_PASS_S
    assert len(answer["setup"]) >= 40  # a long random pass, not a code
    # Every profile, in the app's order: its name, its child mark, and a child's ratings
    # (in their own order, words that aren't ratings left out). Nothing else of a profile.
    assert [{k: v for k, v in one.items() if k != "profile"} for one in answer["profiles"]] == [
        {"name": "D", "child": False},
        {"name": "C", "child": False},
        {"name": "Made-up Kid", "child": True, "ratings": ["G", "PG", "M"]},
    ]
    named = [one["profile"] for one in answer["profiles"]]
    assert named == [sharing.profile_name(p) for p in (OWNER, OTHER, KID)]
    assert all(n.startswith("pr-") and len(n) == 19 for n in named)
    assert OWNER not in str(named) and KID not in str(named)  # a profile's own id isn't sent
    # The plugins in the owner's order, a set-up address too (the owner's choice); never
    # one for adults only, nor one that isn't read over the web.
    assert answer["plugins"] == [
        {"name": PLAIN["name"], "address": PLAIN["address"]},
        {"name": OWN["name"], "address": OWN["address"]},
    ]
    # Nothing is paired by it.
    assert all(lines(p) == [] for p in (OWNER, OTHER, KID))


def test_each_account_pairs_with_its_profile_by_the_pass(share: sharing.Share) -> None:
    answer = set_up(share, code_for(share))[1]
    keys = {}
    for profile in answer["profiles"]:
        status, paired_now = by_pass(
            share, answer["setup"], profile["profile"], id=str(uuid.uuid4())
        )
        assert status == 200, paired_now
        keys[profile["name"]] = paired_now["key"]
    assert len(set(keys.values())) == 3  # a key each
    # A line in each profile's list, as if paired by hand there.
    for profile in (OWNER, OTHER, KID):
        (line,) = lines(profile)
        assert line["device"] == "Android"
    # Each key is its own profile's: the open profile's for the music, and every one for
    # its own watching (which the app hasn't given yet).
    assert ask(share, "/sync/v1/library", key=keys["D"])[0] == 200
    assert ask(share, "/sync/v1/library", key=keys["C"])[0] == 401  # another profile's
    for key in keys.values():
        assert ask(share, "/sync/v1/hello", key=key)[1]["known"] is True
        assert ask(share, "/sync/v1/watching", key=key)[1]["error"] == "unavailable"
    assert sharing._any_device_with("Bearer " + keys["Made-up Kid"])[0] == KID
    # Each profile once: the pass doesn't pair a profile twice.
    status, again = by_pass(share, answer["setup"], answer["profiles"][0]["profile"])
    assert (status, again["error"]) == (403, "wrong_code")
    assert len(lines(OWNER)) == 1


def test_an_account_that_couldnt_be_saved_can_be_paired_again(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-28, a full disk: tried again, it was told it "was set up already"."""
    answer = set_up(share, code_for(share))[1]
    first = answer["profiles"][0]["profile"]
    with monkeypatch.context() as patched:

        def full(*args: Any, **kwargs: Any) -> None:
            raise ConfigError("Couldn't write devices.json: No space left on device")

        patched.setattr(config, "save_devices", full)
        status, told = by_pass(share, answer["setup"], first)
        assert (status, told["error"]) == (500, "unavailable")
    assert by_pass(share, answer["setup"], first)[0] == 200


def test_the_pass_is_for_its_profiles_and_its_five_minutes(filled: Library) -> None:
    now = [1000.0]
    share = sharing.Share(filled, clock=lambda: now[0])
    share.start()
    try:
        answer = set_up(share, code_for(share))[1]
        given, first = answer["setup"], answer["profiles"][0]["profile"]
        for wrong_one in (given + "x", ""):
            status, refused = by_pass(share, wrong_one, first)
            assert (status, refused["error"]) == (403, "wrong_code")
        # A profile it didn't name, or something that isn't one.
        for odd in (sharing.profile_name("someone-else"), None):
            status, refused = by_pass(share, given, odd)  # type: ignore[arg-type]
            assert (status, refused["error"]) == (403, "wrong_code")
        assert by_pass(share, given, first)[0] == 200  # those didn't use it up
        for odd in (7, ["pr-"], first):  # (the first profile is paired now)
            status, refused = by_pass(share, given, odd)  # type: ignore[arg-type]
            assert (status, refused["error"]) == (403, "wrong_code")
        now[0] += sharing.SETUP_PASS_S + 1
        status, refused = by_pass(share, given, answer["profiles"][1]["profile"])
        assert (status, refused["error"]) == (403, "wrong_code")
        assert "Add a Device" in refused["message"]
    finally:
        share.stop()


def test_wrong_passes_count_with_wrong_codes(filled: Library) -> None:
    share = sharing.Share(filled)
    share.start()
    try:
        answer = set_up(share, code_for(share))[1]
        for _ in range(sharing.WRONG_TRIES):
            assert by_pass(share, answer["setup"] + "x", answer["profiles"][0]["profile"])[0] == 403
        # Every code, and the pass itself, is refused for a minute.
        status, refused = by_pass(share, answer["setup"], answer["profiles"][0]["profile"])
        assert (status, refused["error"]) == (429, "too_many_tries")
        shown = share.new_code()["code"]
        status, refused = ask(share, "/sync/v1/pair", body={"code": shown, "device": "iPad"})
        assert (status, refused["error"]) == (429, "too_many_tries")
        assert set_up(share, code_for(share))[0] == 429
    finally:
        share.stop()


def test_the_code_works_once_and_runs_out(filled: Library) -> None:
    now = [1000.0]
    share = sharing.Share(filled, clock=lambda: now[0])
    share.start()
    try:
        status, refused = set_up(share, "123456")
        assert (status, refused["error"]) == (403, "wrong_code")  # none showing
        assert "Add a Device" in refused["message"]
        shown = code_for(share)
        assert share.status()["setting_up"] is True
        assert share.status()["setting_up_seconds_left"] == sharing.CODE_LIFE_S
        status, refused = set_up(share, wrong(shown))
        assert (status, refused["error"]) == (403, "wrong_code")
        assert set_up(share, shown)[0] == 200
        assert share.status()["setting_up"] is False
        assert set_up(share, shown)[0] == 403  # once
        shown = code_for(share)
        now[0] += sharing.CODE_LIFE_S + 1
        assert set_up(share, shown)[0] == 403  # run out
        # A new code: the one before stops working, and so does a pass not used up.
        given = set_up(share, code_for(share))[1]["setup"]
        old = code_for(share)
        newer = code_for(share)
        assert old == newer or set_up(share, old)[0] == 403
        share.stop_pairing()
        assert share.status()["setting_up"] is False
        assert set_up(share, newer)[0] == 403
        status, refused = by_pass(share, given, sharing.profile_name(OWNER))
        assert (status, refused["error"]) == (403, "wrong_code")
    finally:
        share.stop()


def pair_with(share: sharing.Share, shown: str, device: str = "iPhone", **sent: Any) -> Any:
    return ask(share, "/sync/v1/pair", body={"code": shown, "device": device, **sent})


def refused_by_both(share: sharing.Share, shown: str) -> None:
    for status, refused in (pair_with(share, shown), set_up(share, shown)):
        assert (status, refused["error"]) == (403, "wrong_code")
        assert "Add a Device" in refused["message"]  # where a code that works is


def test_the_one_code_pairs_one_device_with_the_open_profile(share: sharing.Share) -> None:
    """A phone player, an older video app, or one asked to pair only the account in use."""
    shown = code_for(share)
    assert share.status()["code_used"] is None
    status, answer = pair_with(share, shown)
    assert status == 200 and set(answer) == {"key"}  # nothing of the profiles or the plugins
    assert [len(lines(p)) for p in (OWNER, OTHER, KID)] == [1, 0, 0]
    assert ask(share, "/sync/v1/library", key=answer["key"])[0] == 200
    now = share.status()
    assert now["code_used"] == {"how": "paired", "device": "iPhone"}
    assert (now["setting_up"], now["pairing"]) == (False, False)
    # Once, whichever way it's sent.
    refused_by_both(share, shown)
    assert len(lines(OWNER)) == 1


def test_the_one_code_sets_a_video_app_up_once(share: sharing.Share) -> None:
    shown = code_for(share)
    status, answer = set_up(share, shown, "iPad")
    assert status == 200 and len(answer["profiles"]) == 3
    assert share.status()["code_used"] == {"how": "set_up", "device": "iPad"}
    refused_by_both(share, shown)
    assert all(lines(p) == [] for p in (OWNER, OTHER, KID))
    # The pass is still good after the code is used up, and after another code paired a phone.
    named = [one["profile"] for one in answer["profiles"]]
    assert by_pass(share, answer["setup"], named[0])[0] == 200
    assert pair_with(share, code_for(share))[0] == 200
    assert by_pass(share, answer["setup"], named[1])[0] == 200
    # A new code: how the last one was used isn't said any more.
    code_for(share)
    assert share.status()["code_used"] is None


def test_a_device_paired_again_is_said_too(share: sharing.Share) -> None:
    """It takes its old place in the list, so the list alone doesn't say the code was used."""
    mine = str(uuid.uuid4())
    assert pair_with(share, code_for(share), id=mine)[0] == 200
    before = [one["id"] for one in share.status()["devices"]]
    assert pair_with(share, code_for(share), id=mine)[0] == 200
    now = share.status()
    assert [one["id"] for one in now["devices"]] == before
    assert now["code_used"] == {"how": "paired", "device": "iPhone"}


def test_wrong_tries_count_together_whichever_way_theyre_sent(filled: Library) -> None:
    now = [1000.0]
    share = sharing.Share(filled, clock=lambda: now[0])
    share.start()
    try:
        shown = code_for(share)
        ways = [pair_with, set_up] * sharing.WRONG_TRIES
        for way in ways[: sharing.WRONG_TRIES]:
            status, refused = way(share, wrong(shown))
            assert (status, refused["error"]) == (403, "wrong_code")
            # A code is showing: it's only not this one. No other kind is spoken of.
            assert refused["message"] == "That code isn't the one on the computer's screen."
        for way in (pair_with, set_up):  # even the right one, for a minute
            status, refused = way(share, shown)
            assert (status, refused["error"]) == (429, "too_many_tries")
        now[0] += sharing.LOCK_S + 1
        assert pair_with(share, shown)[0] == 200  # five minutes aren't over
    finally:
        share.stop()


def test_the_one_code_runs_out_for_both(filled: Library) -> None:
    now = [1000.0]
    share = sharing.Share(filled, clock=lambda: now[0])
    share.start()
    try:
        shown = code_for(share)
        now[0] += sharing.CODE_LIFE_S - 1
        assert share.status()["setting_up_seconds_left"] == 1
        now[0] += 2
        refused_by_both(share, shown)
        assert share.status()["code_used"] is None  # it ran out: nobody used it
        shown = code_for(share)
        now[0] += sharing.CODE_LIFE_S - 1
        assert pair_with(share, shown)[0] == 200
    finally:
        share.stop()


def test_two_devices_sending_the_code_at_once_one_wins(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    real = sharing._same_code

    def slowly(sent: str, showing: str | None) -> bool:
        found = real(sent, showing)
        time.sleep(0.2)  # long enough for the other to look at the code too, if it could
        return found

    monkeypatch.setattr(sharing, "_same_code", slowly)
    for ways in ((pair_with, pair_with), (pair_with, set_up), (set_up, set_up)):
        shown, together = code_for(share), threading.Barrier(2)
        answers: list[int] = []

        def send(way: Any, shown: str = shown, together: threading.Barrier = together,
                 answers: list[int] = answers) -> None:  # fmt: skip
            together.wait(10)
            answers.append(way(share, shown)[0])

        both = [threading.Thread(target=send, args=(way,)) for way in ways]
        for one in both:
            one.start()
        for one in both:
            one.join(20)
        assert sorted(answers) == [200, 403], ways


def test_taken_off_the_screen_nothing_of_it_works(share: sharing.Share) -> None:
    begun = set_up(share, code_for(share))[1]
    shown, older = code_for(share), share.new_code()["code"]
    share.stop_pairing()
    now = share.status()
    assert (now["setting_up"], now["pairing"]) == (False, False)
    refused_by_both(share, shown)
    refused_by_both(share, older)
    share._wrong = 0  # (four wrong codes: a fifth would lock every one)
    status, refused = by_pass(share, begun["setup"], sharing.profile_name(OWNER))
    assert (status, refused["error"]) == (403, "wrong_code")
    assert all(lines(p) == [] for p in (OWNER, OTHER, KID))


def test_an_older_apps_pairing_code_is_as_it_was(share: sharing.Share) -> None:
    """`sharing.pair`: an app from before 2026-12-24 has a button for pairing one device."""
    shown, older = code_for(share), share.new_code()["code"]
    while shown == older:  # one chance in a million: make them differ
        older = share.new_code()["code"]
    now = share.status()
    assert (now["setting_up"], now["pairing"]) == (True, True)
    # Only for pairing: it tells nobody of the profiles or the plugins.
    status, refused = set_up(share, older)
    assert (status, refused["error"]) == (403, "wrong_code")
    # Used, it goes, and the other stays.
    assert pair_with(share, older)[0] == 200
    now = share.status()
    assert (now["setting_up"], now["pairing"]) == (True, False)
    assert now["code_used"] == {"how": "paired", "device": "iPhone"}
    assert pair_with(share, older)[0] == 403
    assert set_up(share, shown)[0] == 200
    # With only the older app's showing, a video app is told where the other is.
    older = share.new_code()["code"]
    status, refused = set_up(share, older)
    assert (status, refused["error"]) == (403, "wrong_code")
    assert "Add a Device" in refused["message"]
    assert pair_with(share, older)[0] == 200


def test_set_up_again_each_account_takes_its_old_place(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    # The device's first account was paired with D by hand before.
    mine = str(uuid.uuid4())
    shown = share.new_code()["code"]
    old_key = ask(share, "/sync/v1/pair", body={"code": shown, "device": "iPad", "id": mine})[1][
        "key"
    ]
    theirs = str(uuid.uuid4())
    first = set_up(share, code_for(share))[1]
    other_key = by_pass(share, first["setup"], sharing.profile_name(OTHER), id=theirs)[1]["key"]
    before = {p: [d["id"] for d in lines(p)] for p in (OWNER, OTHER)}

    # Set up again: known by its key, or by its own id, an account keeps its line.
    again = set_up(share, code_for(share))[1]
    new_mine = by_pass(share, again["setup"], sharing.profile_name(OWNER), key=old_key, id=mine)
    new_theirs = by_pass(share, again["setup"], sharing.profile_name(OTHER), id=theirs)
    assert new_mine[0] == 200 and new_theirs[0] == 200
    assert {p: [d["id"] for d in lines(p)] for p in (OWNER, OTHER)} == before
    # The old keys stop working; the new ones take their place.
    assert ask(share, "/sync/v1/hello", key=old_key)[1]["known"] is False
    assert ask(share, "/sync/v1/hello", key=other_key)[1]["known"] is False
    assert ask(share, "/sync/v1/hello", key=new_mine[1]["key"])[1]["paired"] is True
    # A key of another profile's doesn't move a line between profiles.
    third = set_up(share, code_for(share))[1]
    assert (
        by_pass(share, third["setup"], sharing.profile_name(KID), key=new_theirs[1]["key"])[0]
        == 200
    )
    assert len(lines(KID)) == 1 and len(lines(OTHER)) == 1
    assert ask(share, "/sync/v1/hello", key=new_theirs[1]["key"])[1]["known"] is True


def test_nothing_of_it_is_logged_or_kept(
    share: sharing.Share, caplog: pytest.LogCaptureFixture
) -> None:
    config.save_addons([OWN])
    with caplog.at_level(logging.DEBUG):
        shown = code_for(share)
        answer = set_up(share, shown)[1]
        key = by_pass(share, answer["setup"], answer["profiles"][2]["profile"])[1]["key"]
    assert "being set up (Android, 3 profiles)" in caplog.text
    assert "paired by a set-up" in caplog.text
    for secret in (shown, answer["setup"], key, SET_UP, "Made-up Kid", LOOPBACK):
        assert secret not in caplog.text
    # The profiles were only in memory: only the paired line is kept, as by hand.
    saved = config.devices_path().read_text(encoding="utf-8")
    assert "Made-up Kid" not in saved and answer["setup"] not in saved and key not in saved
    assert len(lines(KID)) == 1


def test_profiles_that_cant_be_read_are_refused() -> None:
    too_many = [{"id": f"p{n}", "name": "D"} for n in range(sharing.MOST_PROFILES + 1)]
    for odd in (None, [], "D", [{"id": OWNER}], [{"name": "D"}], [{"id": "no spaces", "name": "D"}],
                [{"id": OWNER, "name": "D"}, {"id": OWNER, "name": "E"}],
                [{"id": OWNER, "name": "D", "child": "yes"}], ["D"], too_many):  # fmt: skip
        with pytest.raises(ValueError):
            sharing.setup_profiles(odd)
    (only,) = sharing.setup_profiles([{"id": OWNER, "name": " Two   words \u0007", "child": True}])
    assert only == (
        OWNER,
        {"profile": sharing.profile_name(OWNER), "name": "Two words", "child": True},
    )
    (long,) = sharing.setup_profiles([{"id": OWNER, "name": "x" * 500}])
    assert len(long[1]["name"]) == sharing.MOST_PROFILE_NAME


def test_a_set_up_code_needs_sharing_on(filled: Library) -> None:
    share = sharing.Share(filled)
    with pytest.raises(sharing.UserError):
        share.new_setup_code(sharing.setup_profiles(PROFILES))


def test_the_app_asks_for_a_set_up_code(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
) -> None:
    assert code(opened, "sharing.setup", profiles=PROFILES) == rpc.USER_ERROR  # sharing off
    result(opened, "sharing.set", on=True)
    share = opened._share
    assert share is not None
    for odd in ({}, {"profiles": []}, {"profiles": [{"id": "x y", "name": "D"}]}):
        assert code(opened, "sharing.setup", **odd) == rpc.INVALID_PARAMS
    shown = result(opened, "sharing.setup", profiles=PROFILES)
    assert set(shown) == {"code", "seconds"} and shown["seconds"] == sharing.CODE_LIFE_S
    status = result(opened, "sharing.status")
    assert (status["setting_up"], status["pairing"]) == (True, False)
    assert status["code_used"] is None
    answer = set_up(share, shown["code"])[1]
    assert out.notes("sharing.changed") == [{}]  # the code was used: the app closes it
    status = result(opened, "sharing.status")
    assert status["setting_up"] is False
    assert status["code_used"] == {"how": "set_up", "device": "Android"}
    key = by_pass(share, answer["setup"], answer["profiles"][0]["profile"], id=str(uuid.uuid4()))[
        1
    ]["key"]
    (device,) = result(opened, "sharing.status")["devices"]  # the open profile's own line
    assert device["device"] == "Android"
    assert len(out.notes("sharing.changed")) == 2
    # The code, the pass and the key reach only the device: nothing sent to the app has them.
    sent = out.data.decode("utf-8")
    assert answer["setup"] not in sent and key not in sent
    shown = result(opened, "sharing.setup", profiles=PROFILES)["code"]
    assert pair_with(share, shown)[0] == 200  # the same code, for one device
    assert len(out.notes("sharing.changed")) == 3
    status = result(opened, "sharing.status")
    assert status["code_used"] == {"how": "paired", "device": "iPhone"}
    assert sorted(one["device"] for one in status["devices"]) == ["Android", "iPhone"]
    assert result(opened, "sharing.setup", profiles=PROFILES)["code"] != ""
    status = result(opened, "sharing.stop_pairing")
    assert (status["setting_up"], status["code_used"]) == (False, None)


def test_hello_says_a_device_can_be_set_up(share: sharing.Share) -> None:
    assert ask(share, "/sync/v1/hello")[1]["accepts"][-3:] == ["setup", "plugins", "forget"]
    # Asked, not told: a GET there is answered as any other without a key.
    assert ask(share, "/sync/v1/setup")[0] == 401


# ---- the plugins at every sync (2026-11-06, later) ------------------------------------


@pytest.fixture(autouse=True)
def no_profiles_known() -> Iterator[None]:
    """Every test starts with the app having given no profiles (they're kept in memory)."""
    sharing._profile_names, sharing._profile_own = None, {}
    sharing._changed_ahead.clear()
    yield
    sharing._profile_names, sharing._profile_own = None, {}
    sharing._changed_ahead.clear()


def test_a_paired_device_of_any_profile_is_given_the_plugins(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    config.save_addons([PLAIN, ADULT, OWN, ODD])
    answer = set_up(share, code_for(share))[1]
    mine = by_pass(share, answer["setup"], sharing.profile_name(OWNER))[1]["key"]
    kids = by_pass(share, answer["setup"], sharing.profile_name(KID))[1]["key"]
    for key in (mine, kids):  # the open profile's device and another's (a child's too)
        status, given = ask(share, "/sync/v1/plugins", key=key)
        assert status == 200, given
        assert given["plugins"] == answer["plugins"]  # exactly a set-up's: never adults only
        assert "profiles" not in given  # the app hasn't said which profiles there are
        assert len(given["revision"]) == 16
    # Nobody else.
    for key in (None, "not-a-key-" + "x" * 30):
        assert ask(share, "/sync/v1/plugins", key=key)[0] == 401


def test_the_revision_follows_the_plugins_and_the_profiles(share: sharing.Share) -> None:
    config.save_addons([PLAIN])
    key = paired(share, "iPad")
    first = ask(share, "/sync/v1/plugins", key=key)[1]
    assert ask(share, "/sync/v1/plugins", key=key)[1]["revision"] == first["revision"]
    config.save_addons([PLAIN, OWN])  # a plugin added on the computer
    second = ask(share, "/sync/v1/plugins", key=key)[1]
    assert second["revision"] != first["revision"]
    assert [p["name"] for p in second["plugins"]] == [PLAIN["name"], OWN["name"]]
    # The app says which profiles there are: only their hashes are told, in its order.
    assert sharing.set_profiles(sharing.setup_profiles(PROFILES)) == 3
    third = ask(share, "/sync/v1/plugins", key=key)[1]
    assert third["profiles"] == [sharing.profile_name(p) for p in (OWNER, OTHER, KID)]
    assert third["revision"] != second["revision"]
    assert "Made-up Kid" not in str(third) and OWNER not in str(third["profiles"])


def test_a_device_is_told_its_own_profiles_ratings_and_no_others(
    share: sharing.Share, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The owner's yes of 2026-12-23: a child's age ratings set on the Mac also apply on the
    devices. Each account's device hears of its own profile, and of no other's anything."""
    config.save_addons([PLAIN])
    changed = "2026-12-20T08:00:00Z"
    profiles = [
        {"id": OWNER, "name": "The Owner's Name", "changed": "2026-12-01T18:00:00+10:00"},
        {"id": OTHER, "name": "Another Child", "child": True, "ratings": ["M"], "changed": changed},
        {"id": KID, "name": "Made-up Kid", "child": True, "ratings": ["PG", "G"],
         "changed": changed},
    ]  # fmt: skip
    answer = set_up(share, code_for(share))[1]
    keys = {
        profile: by_pass(share, answer["setup"], sharing.profile_name(profile))[1]["key"]
        for profile in (OWNER, KID)
    }
    before = {who: ask(share, "/sync/v1/plugins", key=key)[1] for who, key in keys.items()}
    assert all("own" not in one for one in before.values())  # the app hasn't said yet
    sharing.set_profiles(sharing.setup_profiles(profiles))
    kids = ask(share, "/sync/v1/plugins", key=keys[KID])[1]
    owners = ask(share, "/sync/v1/plugins", key=keys[OWNER])[1]
    assert kids["own"] == {"child": True, "ratings": ["G", "PG"], "changed": changed}
    assert owners["own"] == {"child": False, "changed": "2026-12-01T08:00:00Z"}
    assert kids["revision"] != before[KID]["revision"]
    # Nothing of another's anywhere in it, and no name, its own included.
    for given in (kids, owners):
        assert set(given) == {"format", "revision", "plugins", "profiles", "own"}
        for one in profiles:
            assert one["name"] not in json.dumps(given) and one["id"] not in json.dumps(given)
    assert '"M"' not in json.dumps(kids) and "ratings" not in json.dumps(owners)
    # Changed on the computer: that profile's devices see another revision, the others don't.
    profiles[2] = {"id": KID, "name": "Made-up Kid", "changed": "2026-12-21T08:00:00Z"}
    sharing.set_profiles(sharing.setup_profiles(profiles))
    later = ask(share, "/sync/v1/plugins", key=keys[KID])[1]
    assert later["own"] == {"child": False, "changed": "2026-12-21T08:00:00Z"}
    assert later["revision"] != kids["revision"]
    assert ask(share, "/sync/v1/plugins", key=keys[OWNER])[1] == owners
    # A profile that isn't on the computer any more is told nothing of itself.
    sharing.set_profiles(sharing.setup_profiles(profiles[:1]))
    assert "own" not in ask(share, "/sync/v1/plugins", key=keys[KID])[1]


def test_when_a_profiles_ratings_were_changed_is_a_time_or_nothing() -> None:
    given = [{"id": f"p{n}", "name": "D", "changed": changed} for n, changed in enumerate(
        ["2026-12-20T18:00:00+10:00", "yesterday", 5, None, "9999-01-01T00:00:00Z"])]  # fmt: skip
    told = [one.get("changed") for _, one in sharing.setup_profiles(given)]
    assert told[:4] == ["2026-12-20T08:00:00Z", None, None, None]
    assert told[4] is not None and told[4] < "9999"  # later than now counts as now


def test_a_change_that_is_ahead_is_told_as_the_same_moment_each_time(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """2026-12-24: it was counted as now at every telling, so later each time: the device took
    the Mac's ratings again at every sync, over a choice made on it."""
    now = ["2026-12-24T00:00:00Z"]
    monkeypatch.setattr(sharing, "_now", lambda: now[0])

    def told(moment: str, changed: str, **more: Any) -> tuple[str, str]:
        now[0] = moment
        kid = {"id": KID, "name": "Made-up Kid", "child": True, "changed": changed, **more}
        sharing.set_profiles(sharing.setup_profiles([kid]))
        said = sharing.plugins_now(KID)
        return said["own"]["changed"], said["revision"]

    ahead = "2026-12-26T00:00:00Z"
    first = told("2026-12-24T00:00:00Z", ahead)
    assert first[0] == "2026-12-24T00:00:00Z"
    for later in ("2026-12-24T00:02:00Z", "2026-12-25T00:00:00Z", "2027-01-01T00:00:00Z"):
        assert told(later, ahead) == first  # once its day has come and gone too
    # Changed again on the computer: another moment, ahead or not.
    assert told("2027-01-02T00:00:00Z", "2027-03-01T00:00:00Z")[0] == "2027-01-02T00:00:00Z"
    assert told("2027-01-03T00:00:00Z", "2027-01-03T00:00:00Z")[0] == "2027-01-03T00:00:00Z"
    assert told("2027-01-04T00:00:00Z", "2027-01-03T12:00:00Z")[0] == "2027-01-03T12:00:00Z"


def test_a_child_whose_ratings_arent_known_here_is_never_told_as_one_with_no_limit() -> None:
    """A device given `child` with no ratings takes every limit off. So with none of the
    ratings known (a word from an app newer than this engine), it's given nothing to take."""
    child = {"id": KID, "name": "Made-up Kid", "child": True, "changed": "2026-12-20T08:00:00Z"}
    for odd in (["TV-Q"], [], "PG", 7, [["PG"]]):  # (or none told: `[]`; or not a list)
        ((_, unknown),) = sharing.setup_profiles([{**child, "ratings": odd}])
        assert "ratings" not in unknown and "changed" not in unknown, odd
    ((_, some),) = sharing.setup_profiles([{**child, "ratings": ["TV-Q", "PG"]}])
    assert some["ratings"] == ["PG"] and some["changed"] == child["changed"]
    for none in (child, {**child, "ratings": None}):
        ((_, limitless),) = sharing.setup_profiles([none])
        assert "ratings" not in limitless and limitless["changed"] == child["changed"]


def test_no_device_is_set_up_with_a_child_whose_ratings_cant_be_told(
    opened: rpc.Server,  # noqa: F811
    caplog: pytest.LogCaptureFixture,
) -> None:
    """2026-12-24: a set-up's answer is taken as it is, `changed` or none, so the child's
    account on the new device would have had no limit."""
    result(opened, "sharing.set", on=True)
    kid = {"id": KID, "name": "Made-up Kid", "child": True}
    for odd in (["TV-Q"], []):
        given = [*PROFILES[:2], {**kid, "ratings": odd}]
        with caplog.at_level(logging.DEBUG):
            answer = code(opened, "sharing.setup", profiles=given)
        assert answer == rpc.USER_ERROR
        assert result(opened, "sharing.status")["setting_up"] is False
        with pytest.raises(sharing.UserError, match="“Made-up Kid”.*Settings → Profile"):
            sharing.setup_profiles(given, for_code=True)
        assert result(opened, "sharing.profiles", profiles=given) == {"profiles": 3}
    assert "Made-up Kid" not in caplog.text  # said to the app, never to the log
    # A child's with no limit, or some known, is set up as ever.
    for fine in ({}, {"ratings": ["TV-Q", "G"]}):
        assert result(opened, "sharing.setup", profiles=[{**kid, **fine}])["code"]


def test_the_app_gives_the_profiles(
    opened: rpc.Server,  # noqa: F811
) -> None:
    # Works with sharing off; a list that can't be read is refused, as for a set-up code.
    assert result(opened, "sharing.profiles", profiles=PROFILES) == {"profiles": 3}
    assert sharing._profile_names == [sharing.profile_name(p) for p in (OWNER, OTHER, KID)]
    for odd in ({}, {"profiles": []}, {"profiles": [{"id": "x y", "name": "D"}]}):
        assert code(opened, "sharing.profiles", **odd) == rpc.INVALID_PARAMS
    assert sharing.set_profiles([]) == 0


def test_asking_for_the_plugins_is_logged_without_them(
    share: sharing.Share, caplog: pytest.LogCaptureFixture
) -> None:
    config.save_addons([OWN])
    key = paired(share, "iPad")
    with caplog.at_level(logging.DEBUG):
        assert ask(share, "/sync/v1/plugins", key=key)[0] == 200
    assert "asked for the plugins (1)" in caplog.text
    assert SET_UP not in caplog.text and key not in caplog.text
