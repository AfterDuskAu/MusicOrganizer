"""sharing (2026-10-04): the library, shared with a phone player at home.

A phone player on the same home network copies the owner's songs, videos, covers, lyrics
and playlists from here, and then plays its own copies. docs/ENGINE_API.md section 3 is
the agreement between the two ("format 1"). This module is the computer's half of it:
the list of everything, the files the list names, pairing, and (since 2026-10-10) taking
what was done on the phone.

What the owner was promised, and where each promise is kept:

- **Off until they switch it on.** Nothing here starts by itself. The app starts it
  (`sharing.set`) each time it opens with its Settings switch on; the engine keeps no
  "on" of its own, so an engine nobody asked never listens.
- **Read-only for the music.** A phone can ask for the list and for files, and can
  pair. A file is only ever opened for reading, the index is opened read-only, and
  nothing in the library's music folders is written: not a file, not a tag, not a
  cover, not a sidecar.
- **What's done on a phone comes back, and nothing else** (`take_changes`). The owner
  asked for the first three things on 2026-10-10 (until then nothing came back): a
  playlist made on it, a song put in a playlist, and time spent listening to a song.
  For two more on 2026-10-11: a heart put on a song or taken off, and a song played
  to its end. And the same day for the rest of what can be done to a playlist: a new
  name, a song taken out, a new order, and the playlist deleted. They change what
  `listening` keeps in state.json (playlists, favourites, play counts, listening
  time), written by `state` as every change to it is, and nothing more: a song is
  never deleted or changed, only the lists it's in. What a phone sends is checked and
  bounded before any of it is kept, and none of its own words but a playlist's name
  is kept at all.
- **Paired once, by a six-digit code** the computer shows when asked (`sharing.setup`;
  `sharing.pair` for an app from before 2026-12-24). A code is good once and for five
  minutes; five wrong codes and every code is refused for a minute. The device is given
  a long random key, which it sends with every request after that. What's kept of the key
  is its SHA-256, in `devices.json` in the app's settings folder (through `config`), for
  this profile. A device that pairs
  again takes its old place in that list instead of a second one (2026-10-11): it's
  known by the key it still has, or by an id of its own making that it sends with the
  code, of which only the SHA-256 is kept too. **A device may unpair itself**
  (2026-10-11, the owner's choice): a phone that forgets the library says so, its own
  key stops working and its line goes from the app's list. It can do nothing to
  another device's pairing.
- **Home network only, and only while the app is open.** A caller whose address isn't
  private (RFC 1918), link-local or this computer's own is dropped before it's
  answered, and so is a request sent to any name that isn't this computer at home.
  Nothing is ever sent to the internet, and no port is opened on the router. The
  listener lives inside `musicorg serve`, which stops when the app does.
- **Awake while a device syncs** (2026-10-10). A paired device asking for the list or
  a file, or sending its changes, keeps the computer from going to sleep until it has
  asked for nothing for two minutes (`Share.busy`, as the queue does while it
  downloads). Nobody without a key can, and switching sharing off ends it at once.
- **What's watched, and films, for a video app** (2026-10-16, the owner's words in
  docs/ENGINE_API.md section 3). A paired device of **any** profile on this computer
  may hand over its own watching (its Watchlist, what it watched, where it got to,
  since 2026-11-17 the titles it gave a thumbs down, since 2026-12-12 the titles it took out
  of Continue Watching, New Episodes or Recently Watched, and since 2026-12-23 the films and
  series it gave a heart) and ask for its profile's
  (`watching.json`, through `config`: never the library or `state.json`; the app adds
  what came to its own records, and nothing is ever taken away); list the films in the
  Movies folder and fetch one; and send a film of its own, which arrives a part at a
  time in the app's cache (`fileops.write_upload_part`) and is then copied into the
  Movies folder by `fileops.keep_media`, never over a file that's there. Films go either
  way only while the app's films switch is on. The music requests still answer only the
  devices of the profile whose library is shared.
- **Films for adults, for a phone player that asks** (2026-10-17, the owner: "can be
  synced to [the phone player] ... it requires clicking download on the phone for it to
  download, just like how movies work"). The Movies folder's `18+` folder is listed, as
  kind `adult`, only to a phone player whose request for the list says `?adult=1`, only
  while the films switch is on and the profile open in the app isn't a child's; and its
  files are given only to the device whose list named them. Never to a video app (the
  films list and its files leave them out), and a device can't send one.
- **The computer's TMDB key, for a paired device that asks** (2026-11-05, the owner:
  "make the TMDB api ... pass over to any synced apps ... This will account for all
  accounts ... They all connect to D's inputted api key"). `GET /sync/v1/tmdb` answers a
  device paired with any profile with `{"key": ...}` (null when none is saved), so its
  TMDB features use the owner's key; the key is never logged. With the plugins' addresses
  a set-up gives (below), it's the only secret ever given to a device.
- **A video app set up with every profile by one code** (2026-11-06, the owner: "Is there
  a way to automatically pair the accounts to any new devices? So that i dont have to pair
  every new device to each account, and it grabs the plugins, etc from that account?";
  asked, they chose that it still takes a code, and that every plugin is copied, one set
  up by its own address too). The app shows a code (`Share.new_setup_code`, with
  its profiles); a device that sends it (`POST /sync/v1/setup`) is told each profile's
  name, child mark and Australian ratings, given the add-ons' names and addresses (never
  one for adults only) and a pass good for five minutes, and pairs each of its accounts
  with its profile by that pass (`POST /sync/v1/pair`), one key each, as by hand. Nothing
  is paired without a code, and the profiles are kept only in memory, with the code.
- **It's the one code for every device** (2026-12-24, the owner: "currently theres 2 ways to
  sync right? i always type the 6 code into the wrong one. Is it possible to make it only
  one 6 code to sync?"). The same code sent to `POST /sync/v1/pair` (a phone player, an
  older video app, or one asked to pair only the account in use) pairs that device with the
  profile that's open. It works once, whichever way it's used. Until then there were two
  codes, each refused where the other was meant.
- **The plugins at every sync** (the same day, later; the owner: "you can do all the worth
  fixing or adding"): a device paired with any profile may ask for the same plugins
  whenever it syncs (`GET /sync/v1/plugins`), with the hashes of the computer's profiles
  (`set_profiles`, from the app; never a name), so it keeps its plugins in step and can say
  when the computer has a profile it hasn't been set up with; and (2026-12-23, the owner's
  yes: "A child's age ratings set on the Mac also apply on the iPad, tablet and TVs") the
  child mark and ratings of **its own** profile, with when they were changed, never
  another's.

**Privacy.** No address, computer name, pairing code or key is ever logged or put in an
error, and no key is given out over RPC (the TMDB key goes to a paired device only, as
above). Every id in the list is a hash: a phone never
sees the library's own ids, a path, or where a song came from. The one thing it's told
is `discovered`: that a song is a download the owner hasn't moved into their main
library, which a phone lists apart from the owner's own songs.

Announcing the share on the network (Bonjour, `SERVICE_TYPE`) is the app's job: it has
the means without a new dependency, and an announcement made by the app ends with it.
"""

from __future__ import annotations

import contextlib
import errno
import gzip
import hashlib
import hmac
import ipaddress
import json
import logging
import math
import os
import re
import secrets
import select
import socket
import socketserver
import stat
import threading
import time
import unicodedata
from collections.abc import Callable, Collection, Iterable
from dataclasses import dataclass
from datetime import UTC, datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, unquote, urlsplit

from musicorg import browse, config, costs, fileops, listening, naming, tags, tmdb, tools
from musicorg import state as state_file
from musicorg.errors import (
    ConfigError,
    MusicOrgError,
    NotFoundError,
    ProfileRemovedError,
    StateError,
    UserError,
)
from musicorg.index import open_index
from musicorg.library import Library
from musicorg.normalize import compare_key
from musicorg.outside import as_json, from_json, split_url

log = logging.getLogger(__name__)

FORMAT = 1
PREFIX = "/sync/v1/"
SERVICE_TYPE = "_homemusicsync._tcp"  # how the app announces a share (Bonjour)
# The port a share listens on, so that an address typed into a phone by hand keeps
# working. If another program has it, any free port is used instead (the app shows it).
DEVICES_PORT = 38521  # the one devices know: never a share on this computer only's
PORT = DEVICES_PORT
PORT_TRIES = 8  # the engine before this one may still be letting go of the port
PORT_WAIT_S = 0.25
# Every address of this computer (IPv4). Callers are then checked one by one (`at_home`).
HOST = ""
# `MUSICORG_SHARE_LOOPBACK=<port>` (2026-12-24): the share listens on this computer only, at
# that port, never on the home network (`loopback_port`). A developer's unseen copy of the app
# sets it for its engine: a scratch profile with syncing on had answered on the real port, where
# the owner's devices sync.
LOOPBACK_ENV = "MUSICORG_SHARE_LOOPBACK"
LOOPBACK_HOST = "127.0.0.1"
CODE_LIFE_S = 300  # a code is good for five minutes
WRONG_TRIES = 5  # this many wrong codes…
LOCK_S = 60  # …and every code is refused for this long
REBUILD_LEAST_S = 5.0  # a file the list doesn't name: the list is made again, this often at most
QUIET_S = 60.0  # between two log lines about callers turned away
# While a paired device syncs, the computer is kept from going to sleep (2026-10-10): a
# film takes minutes to copy, and a computer that slept half-way cut the sync off.
AWAKE_QUIET_S = 120.0  # it may sleep again once the device has asked for nothing this long
AWAKE_CHECK_S = 1.0  # how often that's looked at
REQUEST_WAIT_S = 20  # a caller that goes silent is let go
CHUNK = 64 * 1024
MAX_BODY = 4096  # a pairing request is a few dozen bytes
# What a device may tell the computer was done on it (2026-10-10), and how much at once.
# Said in `hello`: a phone sends its changes only to a computer that says `changes`, a
# heart or a play only to one that says so too, and the rest of a playlist's changes (a
# new name, a song taken out, a new order, the playlist deleted) only to one that says
# `playlists` (all 2026-10-11).
ACCEPTS = ("changes", "favourites", "plays", "playlists")
# Also said in `hello`, by any share: a device may say it has forgotten this library.
FORGET = "forget"
# Said in `hello` by any share, just before `forget` (2026-11-06): a video app may be set up
# with every profile by one code (`POST /sync/v1/setup`).
SETUP = "setup"
# Said in `hello` by any share, between `setup` and `forget` (2026-11-06, later): a paired
# device may ask for the computer's plugins at every sync (`GET /sync/v1/plugins`).
PLUGINS = "plugins"
SETUP_PASS_S = 300  # a set-up pass is good for five minutes from when it's given
MOST_PROFILES = 50  # profiles the app may give with a code
# How the last code was used, as the app is told (`code_used` in the status; docs/ENGINE_API.md,
# Enums): one device was paired with it, or a video app was given every profile.
USED_TO_PAIR = "paired"
USED_TO_SET_UP = "set_up"
MOST_PROFILE_NAME = 100  # characters of a profile's name, as a device is told it
# The Australian ratings a child's profile may be kept to (the app's `AustralianRating`).
RATINGS = ("G", "PG", "M", "MA15+", "R18+")
PLAYLIST_EDITS = frozenset(
    {"playlist_remove", "playlist_rename", "playlist_order", "playlist_delete"}
)
CHANGE_KINDS = PLAYLIST_EDITS | {  # Sync change kind
    "playlist_new", "playlist_add", "listened", "favourite", "played"
}  # fmt: skip
MAX_CHANGES_BODY = 1024 * 1024  # a megabyte: thousands of changes
MAX_CHANGES = 2000  # taken from one request; any after them wait for the device's next sync
MAX_DISCARD = 8 * MAX_CHANGES_BODY  # a body too long to take is read and thrown away, up to this
# The library's formats that format 1 has a name for. A song in another (Ogg, Opus) is
# left out of the list: a phone can't play it.
SOUND_TYPES = {".m4a": "m4a", ".mp3": "mp3", ".flac": "flac"}
VIDEO_TYPE = "mp4"
# Kept films and videos (outside the library) that a phone can play, by their ending.
# Anything else in those folders (an MKV, an AVI) isn't listed.
MOVIE_TYPES = {".mp4": "mp4", ".m4v": "m4v", ".mov": "mov"}
# The films kept from the Finder for adults (2026-10-17): the Movies folder's `18+` folder,
# kind `adult`. A phone player is told of them only when it asks (`?adult=1` on the list),
# and only while the profile open on the computer isn't a child's; a video app never is.
# One made before this would have put them with its movies, since a kind it doesn't know
# is a movie to it.
ADULT_QUERY = "adult"
# Folders inside the Movies folder that are another program's own, never looked into.
NOT_OURS = frozenset({".fcpbundle", ".imovielibrary", ".tvlibrary", ".photoslibrary",
                      ".theater", ".localized", ".app"})  # fmt: skip
KEY_FIELD = "key_sha256"
ITS_ID_FIELD = "its_id_sha256"  # of the id a device made up for itself, if it sent one
MAX_ITS_ID = 100  # characters of such an id; a longer one isn't taken for one
_WHEN = "%Y-%m-%dT%H:%M:%SZ"
_RANGE = re.compile(r"bytes=(?P<first>\d{1,18})-(?P<last>\d{1,18})?")
_DEVICE_KIND = re.compile(r"[A-Za-z0-9 ]{1,20}")

# What's watched, and films, for a video app (2026-10-16). Said in `hello`: `watching` by
# every share, and `films` while the films switch is on. Both before `forget`.
WATCHING = "watching"
FILMS = "films"
# Waiting for a change (2026-11-05): a video app that asks for its profile's watching
# `?after=<the revision it has>` is answered as soon as that watching changes, or after
# `WATCHING_WAIT_S` with 304 and nothing else, so a change on one device reaches the
# others that are open within moments. Said in `hello` as `watching_wait`, after `watching`.
WATCHING_WAIT = "watching_wait"
WAIT_QUERY = "after"
# An ordinary sync that already has this revision (2026-12-23, `?unless=<it>`) is answered
# 304 with nothing else: every sync was given all of it, some 350 MB a day read, sent and
# added up again, nearly all of it the same as last time. A device that doesn't say is given
# all of it, as before; one that says it to a computer from before this is too.
UNLESS_QUERY = "unless"
SQUEEZE_OVER = 4096  # an answer longer than this is gzipped, for a device that says it reads that
WATCHING_WAIT_S = 50.0
MOST_WAITING = 8  # requests waiting at once; one more is answered at once, with 304
WAIT_CHECK_S = 1.0  # how often a waiting request looks whether its device is still there
MAX_WATCHING_BODY = 8 * 1024 * 1024  # 8 MB: a device's whole watching
# Said in `hello` while the films switch is on (2026-11-10): a video app may say which films it
# has downloaded (`POST /sync/v1/device-films`), and is told which of them the owner asked for.
DEVICE_FILMS = "device_films"
MOST_DEVICE_FILMS = 2000  # films one device says it has
MAX_DEVICE_FILMS_BODY = 2 * 1024 * 1024  # 2 MB: a device's whole list of films
MOST_TITLES = 5000  # on a Watchlist
MOST_WATCHED = 75_000  # films and episodes watched (the owner, 2026-11-14)
MOST_PROGRESS = 5000  # places got to
# Titles taken out of Continue Watching, New Episodes or (2026-12-23) Recently Watched: one
# line a title and a row. More is cut to the newest, not refused.
MOST_HIDDEN = 2 * MOST_TITLES
# The rows a title can be taken out of (`hidden`'s `list`).
HIDDEN_ROWS = ("continueWatching", "newEpisodes", "recentlyWatched")
# What was taken off a list (2026-12-20, the owner: "yes, taking things off watchlist affect
# other devices", and of Not Watched and a thumbs down taken off, "Yes, all three"): one line a
# title (or a film or episode watched) and a list, with when. Cut to the newest, never refused.
MOST_TAKEN_OFF = 20_000
TAKEN_OFF_LISTS = ("watchlist", "watched", "thumbsDown", "hearts")
MOST_ID = 100  # characters of a plugin's id for a title or an episode
MOST_NAME = 300  # characters of a title's name (and of an episode's `detail`)
MOST_POSTER = 1000  # characters of a poster's address
MOST_GENRES = 20
MOST_GENRE = 50
MOST_YEAR = 20  # "2019", or "2019–2021" for a series
MOST_SECONDS = 7 * 24 * 3600  # a place in a title, or its length: a week at most
EARLIEST_YEAR = 1970  # a time before this can't be when anything was watched on a device
TITLE_TYPES = ("movie", "series")
_POSTER_SHAPE = re.compile(r"[A-Za-z]{1,20}")
# A film a device sends to be copied into the Movies folder: never into its 18+ folder.
UPLOAD_KINDS = ("movie", "series", "anime")
UPLOAD_TYPES = ("mp4", "m4v", "mov", "mkv", "avi", "webm")
# What a video app's list of films has (2026-12-23): every kind of film a device may send,
# since it plays them all. Until then an MKV it had sent, or one the owner chose not to have
# converted, was in the Movies folder and in no list. A phone player's stays MOVIE_TYPES.
FILM_TYPES = {f".{ending}": ending for ending in UPLOAD_TYPES}
MOST_UPLOAD = 200 * 1024**3  # 200 GB
MOST_PART = 256 * 1024 * 1024  # 256 MB in one request
# A part refused unread is read and thrown away first (so the device gets the answer, not
# a broken connection), up to this much.
MAX_PART_DISCARD = 257 * 1024 * 1024
UPLOAD_KEEP_S = 2 * 24 * 3600  # what has arrived waits this long after its last part
# Nothing more of a film a device is sending has come for this long: it has stopped, and waits
# for the app to be open on the device again.
ARRIVING_QUIET_S = 120.0
TELL_PARTS_S = 4.0  # the app hears of a film's parts no more often than this
# A film from a device never fills a disk to its last gigabyte: the library's own records
# (state.json, the index) still need room to be saved (`tools.room_for`).
ROOM_TO_SPARE = tools.ROOM_TO_SPARE
KEEP_CHECK_S = 30.0  # while a film is copied into the Movies folder: still syncing, this often
KEEP_STOP_S = 4.0  # how long that copy is given to stop, and clear up, when sharing is
_UPLOAD_ID = re.compile(r"u-[0-9a-f]{24}")
_CONTENT_RANGE = re.compile(r"bytes (?P<first>\d{1,15})-(?P<last>\d{1,15})/(?P<size>\d{1,15})")
NOT_SHARED = "This computer isn't sharing its films just now: that's switched on in its Settings."
# Which code a pairing that's being saved was sent with (`Share._saving`).
SAVING_NEW, SAVING_OLDER = "new", "older"
FILMS_AWAY = "The computer's Movies folder is on a disk that isn't connected to it just now."
VIDEOS_AWAY = "The computer's Videos folder is on a disk that isn't connected to it just now."
LIBRARY_AWAY = "The computer's music library is on a disk that isn't connected to it just now."
FILMS_READ_ONLY = "The computer can only read its Movies folder, so nothing can be put in it."
NOT_PAIRED_YET = (
    "The computer couldn't save the pairing just now: its disk may be full. Nothing was paired. "
    "Make some room on it, then try again."
)


# ---- who may ask -------------------------------------------------------------------------


def at_home(address: str) -> bool:
    """Whether an address can only be on a home network, or this computer itself:
    private (RFC 1918: 10.x, 172.16 to 172.31, 192.168.x), link-local (169.254.x) or
    loopback (127.x). IPv4 only: a share doesn't listen on anything else."""
    try:
        found = ipaddress.ip_address(address)
    except ValueError:
        return False
    if found.version != 4:
        return False
    first, second = found.packed[0], found.packed[1]
    return (
        first == 10
        or (first == 172 and 16 <= second <= 31)
        or (first == 192 and second == 168)
        or (first == 169 and second == 254)
        or first == 127
    )


def host_at_home(header: str | None) -> bool:
    """Whether the name a request was sent to can only be this computer at home: an
    address there, `localhost`, or a `.local` name. A web page elsewhere that points a
    name of its own at this computer is turned away by this."""
    if not header:
        return False
    host = header.strip().lower()
    if host.startswith("["):
        return False  # an IPv6 address: a share doesn't listen on one
    host = host.rsplit(":", 1)[0].rstrip(".")
    return host == "localhost" or host.endswith(".local") or at_home(host)


def loopback_port() -> int | None:
    """The port `MUSICORG_SHARE_LOOPBACK` names, for a share on this computer only (127.0.0.1);
    None when it isn't set, or is set to nothing, and then nothing changes. Anything but a port
    number is refused in plain words: never the home network instead. So is the port devices
    know (38521): on this computer, a share there would answer what was asked of the owner's
    own share at 127.0.0.1, as one that had never paired them."""
    given = os.environ.get(LOOPBACK_ENV, "").strip()
    if not given:
        return None
    if not given.isdigit() or not 1 <= int(given) <= 65535:
        raise UserError(
            f"Sharing couldn't be switched on: {LOOPBACK_ENV} has to be a port number from 1 to "
            f"65535, and it's {given!r}."
        )
    if int(given) == DEVICES_PORT:
        raise UserError(
            f"Sharing couldn't be switched on: {LOOPBACK_ENV} can't be {DEVICES_PORT}, the port "
            "paired devices sync with. Give it another (the app's unseen copies use 47840)."
        )
    return int(given)


def own_address() -> str | None:
    """This computer's address on the home network, for the app's Settings to show (a
    phone that can't find the computer by itself is given it by hand). None when the
    computer isn't on a home network.

    Nothing is sent: pointing a UDP socket somewhere only makes the system say which of
    its addresses it would send from. Where it's pointed is an address set aside for
    examples (192.0.2.x), which no computer has."""
    far = str(ipaddress.IPv4Address(bytes((192, 0, 2, 1))))
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.connect((far, 9))
            found = str(probe.getsockname()[0])
    except OSError:
        return None
    if not at_home(found) or ipaddress.ip_address(found).is_loopback:
        return None
    return found


# ---- the paired devices ------------------------------------------------------------------

_devices_lock = threading.Lock()


# When each device last synced (profile, device id), as it's shown: written into devices.json
# at most every `SYNCED_SAVE_S` for each device, and as the engine stops (2026-12-23: it
# was written at every sync, every two minutes all night).
SYNCED_SAVE_S = 600.0
_synced_at: dict[tuple[str, str], str] = {}
_synced_saved: dict[tuple[str, str], float] = {}


def devices() -> list[dict[str, Any]]:
    """The devices paired with this profile's library, as the app lists them. Nothing
    of a device's key is in it."""
    profile = config.current_profile()
    return [
        {"id": d["id"], "device": d["device"], "paired_at": d.get("paired_at"),
         "last_synced": _last_synced(profile, d)}
        for d in _saved()
    ]  # fmt: skip


def _last_synced(profile: str, device: dict[str, Any]) -> str | None:
    """When a device last synced: what devices.json says, or later, what's not written
    there yet."""
    saved = device.get("last_synced")
    now = _synced_at.get((profile, str(device.get("id"))))
    if now is not None and (not isinstance(saved, str) or now > saved):
        return now
    return saved if isinstance(saved, str) else None


def forget(device_id: str, *, profile: str | None = None) -> None:
    """Unpair a device of this profile's (or of `profile`'s): its key stops working at
    once. The copies already on it stay."""
    with _devices_lock:
        saved = _saved(profile)
        kept = [d for d in saved if d["id"] != device_id]
        if len(kept) == len(saved):
            raise NotFoundError("That device isn't paired any more.")
        config.save_devices(kept, profile=profile)
    log.info("sharing: a device was unpaired")


def _saved(profile: str | None = None) -> list[dict[str, Any]]:
    """The devices paired with this profile (or with `profile`)."""
    return [d for d in config.load_devices(profile) if _whole(d)]


def _whole(device: dict[str, Any]) -> bool:
    return (
        isinstance(device.get("id"), str)
        and isinstance(device.get("device"), str)
        and isinstance(device.get(KEY_FIELD), str)
    )


def _digest(key: str) -> str:
    return hashlib.sha256(key.encode("utf-8", "replace")).hexdigest()


def _device_with(header: str | None, profile: str | None = None) -> dict[str, Any] | None:
    """The device paired with this profile (or with `profile`) whose key an
    `Authorization` header carries, if any. The music's requests answer only these."""
    if not header or not header.startswith("Bearer "):
        return None
    given = _digest(header[len("Bearer ") :].strip())
    found = None
    for device in _saved(profile):  # every one is compared, however early a match comes
        if hmac.compare_digest(given, device[KEY_FIELD]):
            found = device
    return found


def _any_device_with(header: str | None) -> tuple[str, dict[str, Any]] | None:
    """The device paired with **any** profile on this computer whose key an
    `Authorization` header carries, with the id of the profile it belongs to (the one
    that was open when it was paired). Only a video app's requests answer these
    (2026-10-16), each for its own profile's records and the computer's films."""
    if not header or not header.startswith("Bearer "):
        return None
    given = _digest(header[len("Bearer ") :].strip())
    found = None
    for profile, listed in config.load_all_devices().items():
        for device in listed:  # every one is compared, however early a match comes
            if _whole(device) and hmac.compare_digest(given, device[KEY_FIELD]):
                found = (profile, device)
    # (A removed profile's, whose key couldn't be deleted yet, is paired no more.)
    return None if found is not None and config.is_removed(found[0]) else found


def _add_device(
    kind: str, *, header: str | None = None, its_id: object = None, profile: str | None = None
) -> tuple[str, bool]:
    """Pair a device with this profile (or with `profile`: a set-up, 2026-11-06), and
    return its key (the only time the key exists in full here) and whether it was paired
    before.

    **A device that was paired before takes its old place, not a second one**
    (2026-10-11: a phone that forgot the library and paired again was listed twice).
    It's known in either of two ways, both optional and both the device's to send with
    the code:

    - the key it was given before, if it still has it (`header`, an `Authorization`
      header as on every other request);
    - an id of its own making (`its_id`: random, made once by the device, the same
      each time it pairs). Only its SHA-256 is kept, beside the key's.

    Its old key stops working: the new one takes its place. A device that sends
    neither is a new device, as before."""
    key = secrets.token_urlsafe(32)
    mark = _digest(its_id) if isinstance(its_id, str) and 0 < len(its_id) <= MAX_ITS_ID else None
    with _devices_lock:
        if profile is not None:
            config.not_removed(profile)
        saved = _saved(profile)
        holder = _device_with(header, profile)
        before = [
            d for d in saved
            if (holder is not None and d["id"] == holder["id"])
            or (mark is not None and d.get(ITS_ID_FIELD) == mark)
        ]  # fmt: skip
        entry = {
            "id": before[0]["id"] if before else "d_" + secrets.token_hex(4),
            "device": kind,
            "paired_at": _now(),
            "last_synced": _last_synced(profile, before[0]) if before else None,
            KEY_FIELD: _digest(key),
        }
        its = mark or (before[0].get(ITS_ID_FIELD) if before else None)
        if isinstance(its, str):
            entry[ITS_ID_FIELD] = its
        if before:
            # Its old place in the list; and were it there twice already, once now.
            twice = {d["id"] for d in before[1:]}
            saved = [entry if d["id"] == entry["id"] else d for d in saved if d["id"] not in twice]
        else:
            saved.append(entry)
        config.save_devices(saved, profile=profile)
    return key, bool(before)


def _mark_synced(device_id: str, profile: str | None = None) -> None:
    whose = profile or config.current_profile()
    costs.count(costs.SYNCS)
    with _devices_lock:
        _synced_at[(whose, device_id)] = _now()
        written = _synced_saved.get((whose, device_id))
        if written is not None and time.monotonic() - written < SYNCED_SAVE_S:
            return
        try:
            _write_synced(whose, {device_id})
        except (MusicOrgError, OSError) as exc:  # a full disk: the sync itself goes on
            log.warning("sharing: when a device last synced couldn't be saved: %s", exc)


def _write_synced(profile: str, device_ids: set[str]) -> None:
    """Write into devices.json when these of a profile's devices last synced. Called with
    `_devices_lock` held."""
    saved = _saved(profile)
    changed = False
    for device in saved:
        if device["id"] in device_ids:
            when = _last_synced(profile, device)
            if when != device.get("last_synced"):
                device["last_synced"], changed = when, True
            _synced_saved[(profile, device["id"])] = time.monotonic()
    if changed:
        config.save_devices(saved, profile=profile)


def _save_synced() -> None:
    """Write every device's last sync that isn't in devices.json yet (as the engine
    stops)."""
    with _devices_lock:
        profiles: dict[str, set[str]] = {}
        for profile, device_id in _synced_at:
            profiles.setdefault(profile, set()).add(device_id)
        for profile, ids in profiles.items():
            try:
                _write_synced(profile, ids)
            except (MusicOrgError, OSError) as exc:
                log.warning("sharing: when a device last synced couldn't be saved: %s", exc)


# What each device was last told of the routine parts of a sync (2026-12-23: five lines
# a sync, every two minutes, were nine tenths of the log, and pushed out a month of it).
_routine_said: dict[tuple[str, str, str], object] = {}
_routine_lock = threading.Lock()


def _routine_line(owner: tuple[str, dict[str, Any]], what: str, value: object,
                  message: str, *args: object) -> None:  # fmt: skip
    """Log a routine part of a device's sync: at info when it's new for that device (the
    first since the engine started, or not what it said or was told last time), else at
    debug."""
    its = (owner[0], str(owner[1].get("id")), what)
    with _routine_lock:
        same = its in _routine_said and _routine_said[its] == value
        _routine_said[its] = value
    log.log(logging.DEBUG if same else logging.INFO, message, *args)


def _device_kind(given: object) -> str:
    """What kind of device is asking ("iPhone", "iPad"), kept short and plain. It's the
    device's own word, shown in Settings: never trusted with anything."""
    return given if isinstance(given, str) and _DEVICE_KIND.fullmatch(given) else "Device"


def _same_code(sent: str, showing: str | None) -> bool:
    """Whether what a device sent is the code that's showing (None: none is)."""
    return showing is not None and hmac.compare_digest(sent.encode(), showing.encode())


def _now() -> str:
    return datetime.now(UTC).strftime(_WHEN)


# ---- the list ----------------------------------------------------------------------------


@dataclass(frozen=True)
class SharedFile:
    """A file the list names: what the list says of it, and where its bytes are."""

    id: str
    size: int
    version: str
    type: str
    path: Path  # the file itself, or the song or video a part is inside
    inside: str | None = None  # "cover" or "lyrics": taken out of that file's tags
    adult: bool = False  # a film in the Movies folder's 18+ folder (2026-10-17)

    def listed(self) -> dict[str, Any]:
        return {"id": self.id, "size": self.size, "version": self.version, "type": self.type}


def library_info(lib: Library) -> dict[str, str]:
    """The library's name (its folder's), and an id that never changes for it: made from
    when the library was created, which its records have kept since `init` and which
    moving or renaming the folder doesn't change. A phone remembers the id, so it knows
    its library again when the computer's address or name changes."""
    born = lib.load_state().data.get("created_at")
    key = born if isinstance(born, str) and born else state_file.normalise_path(lib.root)
    return {"id": _name("lib", key), "name": lib.root.name}


def kept_media(
    folders: dict[str, Path], types: dict[str, str] = MOVIE_TYPES
) -> list[tuple[dict[str, Any], SharedFile]]:
    """The films and videos the owner keeps outside the library (`config.media_folders`),
    as the list names them: `video` for what's in the videos folder, and for what's in
    the Movies folder `series` or `anime` inside its `Series` or `Anime` folder, `adult`
    inside its `18+` folder (2026-10-17; marked `adult`, for the callers to leave out
    unless they may give them) and `movie` anywhere else. Only looked at, never changed.

    An episode also says what it's part of and where it comes in it (`show`, `season`,
    `episode`), read from its folder and its name (`naming.kept_details`): nothing
    else records what a kept file is. Nothing more of where a file is kept is sent.

    Only real files of a kind a phone plays are listed (`types`: or of another set of
    kinds, by their endings, as a video app's list has). A link to somewhere else isn't
    followed, so nothing outside these two folders can be given out; hidden files and
    other programs' own folders (a Final Cut or TV library) are left alone."""
    found: list[tuple[dict[str, Any], SharedFile]] = []
    tops = {kind: folders.get(name) for kind, name in (("movie", "movies"), ("video", "media"))}
    for kind, top in tops.items():
        if top is None:
            continue
        # One kind's folder may be inside the other's (Videos, in Movies): what's in it
        # is listed once, as its own kind.
        others = {_folder_key(t) for k, t in tops.items() if k != kind and t is not None}
        if _folder_key(top) in others and kind == "video":
            continue  # the same folder for both: everything in it is a movie
        for folder, inside, names in os.walk(top, followlinks=False):
            inside[:] = sorted(
                d for d in inside
                if not d.startswith(".") and Path(d).suffix.lower() not in NOT_OURS
                and not (Path(folder) / d).is_symlink()
                and _folder_key(Path(folder) / d) not in others
            )  # fmt: skip
            for file_name in sorted(names):
                path = Path(folder) / file_name
                ending = types.get(path.suffix.lower())
                if ending is None or file_name.startswith("."):
                    continue
                try:
                    about = path.lstat()
                except OSError:
                    continue
                if not stat.S_ISREG(about.st_mode) or about.st_size == 0:
                    continue
                inside_top = path.relative_to(top).as_posix()
                # Ids go by the folder the file was found under, as they always have: a
                # film listed before episodes were told apart keeps the id it had.
                key = f"{kind}:{inside_top}"
                # A film, or an episode of a series or an anime, or a film for adults.
                about_it = naming.kept_details(inside_top) if kind == "movie" else {}
                adult = about_it.get("kind") == naming.KEPT_ADULT
                main = SharedFile(
                    _name("f", key), about.st_size, _stamp(about), ending, path, adult=adult
                )
                added = datetime.fromtimestamp(about.st_mtime, UTC).strftime(_WHEN)
                entry = {"id": _name("m", key), "title": path.stem, "kind": kind,
                         "added": added, "video": main.listed()}  # fmt: skip
                entry.update(about_it)
                found.append((entry, main))
    return found


# What was last found in the folders of kept films and videos: by which it is, and where.
_Kept = dict[tuple[str, str], list[tuple[dict[str, Any], SharedFile]]]


def _kept_or_last(
    folders: dict[str, Path], before: _Kept | None
) -> list[tuple[dict[str, Any], SharedFile]]:
    """`kept_media`; and for a folder on a disk that isn't connected, what was in it when it
    was last looked in (`before`, kept up here): its films haven't gone, and a phone was given
    a list without them (2026-12-29). One of their files asked for meanwhile is refused with
    why. Since the engine started: nothing is known of a disk that has been away longer."""
    before = {} if before is None else before
    away = {name for name, folder in folders.items() if folder and config.on_disk_away(folder)}
    found = kept_media({name: one for name, one in folders.items() if name not in away})
    for name, folder in folders.items():
        videos = name == "media"
        if name in away:
            found += before.get((name, str(folder)), [])
        else:
            before[name, str(folder)] = [
                one for one in found if (one[0]["kind"] == "video") == videos
            ]
    return found


def _must_be_here(lib: Library) -> None:
    """The library's own folder is there. With its drive unplugged, its records read as none and
    its songs as gone: a phone's hearts, plays and listening were answered as taken and lost for
    good, and it was given an empty list to copy (2026-12-29)."""
    if not lib.paths.state_file.parent.is_dir():
        raise StateError("The library's folder isn't there. Is its drive connected?")


def _is_films_away(exc: Exception) -> bool:
    return isinstance(exc, UserError) and exc.message == FILMS_AWAY


def _whats_away(file: Path, lib: Library) -> str:
    """Which folder's disk isn't connected, for a file that was asked for: a song's was said to be
    the Movies folder's (2026-12-30)."""
    if file.is_relative_to(lib.root):
        return LIBRARY_AWAY
    return FILMS_AWAY if file.is_relative_to(config.media_folders()["movies"]) else VIDEOS_AWAY


def _folder_key(folder: Path) -> str:
    return os.path.normcase(os.path.abspath(folder))


def the_list(
    lib: Library,
    info: dict[str, str],
    remembered: dict[tuple[str, int, int], dict[str, Any]],
    *,
    films: dict[str, Path] | None = None,
    adult: bool = False,
    kept_before: _Kept | None = None,
) -> tuple[dict[str, Any], dict[str, SharedFile]]:
    """The list of everything (format 1), and every file it names, by id. `films`: the
    folders of kept films and videos to list too, when the owner has switched that on
    (`kept_before`: what was in them, for when their disk isn't connected).
    `adult`: the films in the Movies folder's 18+ folder too (kind `adult`, 2026-10-17),
    when the phone asked for them and may have them (`Share.make_list` decides); without
    it none of them is named, and the revision is what it would be without them.

    Songs and videos are the library's files as the index has them; favourites, play
    counts, listening time, playlists and which downloads the owner moved into their
    main library come from `listening`. A file's details come from the index when the
    file hasn't changed since they were read; otherwise the file's tags are read now
    and kept in `remembered`, so that's done once."""
    _must_be_here(lib)
    heard = listening.get(lib)
    favourites = set(heard["favourites"])
    moved = set(heard["library"])
    with open_index(lib.paths, write=False) as index:
        rows = index.library_tracks()

    files: dict[str, SharedFile] = {}

    def listed(shared: SharedFile | None) -> dict[str, Any] | None:
        if shared is None:
            return None
        files[shared.id] = shared
        return shared.listed()

    tracks: list[dict[str, Any]] = []
    videos: list[tuple[dict[str, Any], tuple[str, str]]] = []
    ids: dict[str, str] = {}  # a song's id in the library → its id in the list
    named: dict[tuple[str, str], list[str]] = {}  # (title, artist) as compared → songs
    covers: dict[Path, SharedFile | None] = {}  # an album folder's cover.jpg, found once
    taken: set[str] = set()
    for row in rows:
        rel = row["rel_path"]
        path = lib.root.joinpath(*rel.split("/"))
        try:
            about = path.stat()
        except OSError:
            continue  # the index is a cache: a file that has gone just isn't listed
        video = naming.is_video_path(rel)
        kind = VIDEO_TYPE if video else SOUND_TYPES.get(path.suffix.lower())
        if kind is None or about.st_size == 0:
            continue
        # What the ids are made from: the library's own id for the file, which stays
        # the same when it's renamed or moved. A file without one (or a second file
        # with the same one) goes by its path.
        own = row.get("musicorg_id")
        key = own if isinstance(own, str) and own and own not in taken else f"path:{rel}"
        taken.add(key)

        when = (rel, about.st_size, about.st_mtime_ns)
        found = remembered.get(when)
        if found is None:
            found = remembered[when] = browse.details(row, path, about, video=video)

        title = found.get("title") or path.stem
        artist = found.get("artist") or found.get("album_artist") or naming.UNKNOWN_ARTIST
        length = row.get("duration_s")
        length = round(float(length), 3) if isinstance(length, int | float) else 0.0
        name_key = (compare_key(title), compare_key(artist))
        main = SharedFile(_name("f", key), about.st_size, _stamp(about), kind, path)
        own_cover = _from_tags(_name("c", key), path, found.get("cover_file"), "cover")

        if video:
            entry: dict[str, Any] = {"id": _name("v", key), "title": title, "artist": artist,
                                     "duration": length, "video": listed(main)}  # fmt: skip
            if own_cover is not None:  # a video's cover is its own picture, inside the file
                entry["cover"] = listed(own_cover)
            videos.append((entry, name_key))
            continue

        entry = {"id": _name("t", key), "title": title, "artist": artist}
        for ours, theirs in (("album", "album"), ("album_artist", "albumArtist"),
                             ("track", "trackNumber"), ("disc", "discNumber"),
                             ("year", "year"), ("genre", "genre")):  # fmt: skip
            if found.get(ours):
                entry[theirs] = found[ours]
        plays = heard["plays"].get(own) if isinstance(own, str) else None
        entry.update(
            duration=length,
            explicit=found.get("explicit") is True,
            favourite=own in favourites,
            playCount=plays["count"] if plays else 0,
        )
        if own == key:
            # The computer's own total, with what devices have told it added in. A file
            # that goes by its path has none: there's no id to keep its time by.
            entry["listened"] = heard["listened"].get(own, 0.0)
        if _is_download(row, found) and own not in moved:
            entry["discovered"] = True
        added = _when(found.get("acquired"))
        if added:
            entry["added"] = added
        entry["audio"] = listed(main)

        folder = path.parent
        if folder not in covers:  # the album folder's cover.jpg: one file for the album
            folder_rel = rel.rsplit("/", 1)[0]
            covers[folder] = _on_disk(
                _name("c", f"folder:{folder_rel}"), folder / naming.COVER_NAME, "jpg"
            )
        cover = covers[folder] or own_cover
        if own_cover is not None and not naming.shares_cover(folder.name):
            cover = own_cover  # songs with no album: each its own (2026-12-28)
        if cover is not None:
            entry["cover"] = listed(cover)
        words = _on_disk(_name("l", key), path.with_suffix(".lrc"), "lrc") or _from_tags(
            _name("l", key), path, found.get("lyrics_file"), "lyrics"
        )
        if words is not None:
            entry["lyrics"] = listed(words)

        tracks.append(entry)
        if isinstance(own, str) and own == key:
            ids[own] = entry["id"]
        named.setdefault(name_key, []).append(entry["id"])

    shown_videos = []
    for entry, name_key in videos:
        songs = named.get(name_key) or []
        if len(songs) == 1:  # the song a video belongs to, when it's clear which
            entry["track"] = songs[0]
        shown_videos.append(entry)

    playlists = [
        {"id": _name("p", p["id"]), "name": p["name"],
         "tracks": [ids[t] for t in p["track_ids"] if t in ids]}
        for p in heard["playlists"]
    ]  # fmt: skip
    movies: list[dict[str, Any]] = []
    for entry, main in _kept_or_last(films, kept_before) if films else []:
        if main.adult and not adult:
            continue
        files[main.id] = main
        movies.append(entry)
    body = json.dumps([tracks, shown_videos, playlists, movies], sort_keys=True, ensure_ascii=False)
    return {
        "format": FORMAT,
        "library": dict(info),
        "revision": hashlib.sha256(body.encode("utf-8", "surrogatepass")).hexdigest()[:16],
        "tracks": tracks,
        "videos": shown_videos,
        "playlists": playlists,
        "movies": movies,
    }, files


def _is_download(row: dict[str, Any], found: dict[str, Any]) -> bool:
    """Whether a song is one the computer found for its owner: downloaded from YouTube
    Music or SoundCloud with no file of the owner's behind it (`MUSICORG_SOURCE` is
    `youtube_music` or `soundcloud`
    and there's no `MUSICORG_MATCH`). It's the rule the app lists Discover → Downloads
    by, and the one a download may be deleted by (`pipeline.plan_remove`). A rip that
    was replaced by a download, or kept with official details, has a match, so it's the
    owner's own. Read from what the library already records: nothing is written."""
    return row.get("source") in tags.DOWNLOAD_SOURCES and found.get("match") is None


def _name(kind: str, key: str) -> str:
    """An id for the list: a letter for what it names, and a hash of what it was made
    from. A phone is only ever given the hash."""
    digest = hashlib.sha256(f"{kind}\n{key}".encode("utf-8", "surrogatepass")).hexdigest()
    return f"{kind}-{digest[:24]}"


def _stamp(about: os.stat_result) -> str:
    """A file's version: it changes when the file is written again."""
    return f"{about.st_mtime_ns:x}-{about.st_size:x}"


def _on_disk(file_id: str, path: Path, kind: str) -> SharedFile | None:
    try:
        about = path.stat()
    except OSError:
        return None
    if not stat.S_ISREG(about.st_mode) or about.st_size == 0:
        return None
    return SharedFile(file_id, about.st_size, _stamp(about), kind, path)


def _from_tags(file_id: str, path: Path, measured: object, part: str) -> SharedFile | None:
    """A cover or lyrics kept inside a file's tags, as a file of its own (`browse`
    measured it when it read the tags)."""
    if not isinstance(measured, dict):
        return None
    size, version, kind = measured.get("size"), measured.get("version"), measured.get("type")
    if not (isinstance(size, int) and size > 0 and isinstance(version, str) and version):
        return None
    if not isinstance(kind, str):
        return None
    return SharedFile(file_id, size, version, kind, path, inside=part)


def _when(value: object) -> str | None:
    """A date and time in the form the list uses, or None if it can't be read as one."""
    if not isinstance(value, str) or not value:
        return None
    try:
        found = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    if found.tzinfo is None:
        found = found.replace(tzinfo=UTC)
    return found.astimezone(UTC).strftime(_WHEN)


# ---- what was done on a phone (2026-10-10) -------------------------------------------------


def take_changes(lib: Library, sent: list[Any]) -> tuple[list[str], dict[str, Any]]:
    """What a paired device says was done on it since it last said: a playlist made,
    changed or deleted, a song put in one or taken out, time spent listening to a song,
    a heart, a play (section 3, "Changes").
    Returns the ids of the changes dealt with, for the answer, and what came of them
    (`listening.from_devices`).

    Nothing a device sends is kept as it came, bar a playlist's name. Each change is
    checked here and put in the library's own terms first: a song by its own id, found
    from the list's id for it (a hash); a playlist the same way; and the ids the device
    made up, for a change and for a playlist of its own, as short hashes.

    - **Dealt with** means done, or never going to be: a song or a playlist that isn't
      here any more, a change that came before, or one that makes no sense (a length
      of time that isn't one). The device forgets those.
    - **Left with the device**, to send again: a kind this engine doesn't know (a
      newer phone's), a change with no id to answer it by, and any past the first
      `MAX_CHANGES` of a request.
    """
    with open_index(lib.paths, write=False) as index:
        rows = index.library_tracks()
    _must_be_here(lib)  # (after the songs were read: they say nothing if it went before)
    # The way back from the list's ids to the library's own.
    songs = {_name("t", row["musicorg_id"]): row["musicorg_id"] for row in rows
             if isinstance(row.get("musicorg_id"), str) and row["musicorg_id"]}  # fmt: skip
    playlists = {_name("p", p["id"]): p["id"] for p in listening.get(lib)["playlists"]}

    dealt_with: list[str] = []
    understood: list[listening.DeviceChange] = []
    for change in sent[:MAX_CHANGES]:
        if not isinstance(change, dict):
            continue
        given, kind = change.get("id"), change.get("kind")
        if not isinstance(given, str) or not given:
            continue
        if not isinstance(kind, str) or kind not in CHANGE_KINDS:
            continue
        dealt_with.append(given)
        mark = _mark("change", given)
        track, where, at = change.get("track"), change.get("playlist"), change.get("at")
        song = songs.get(track, "") if isinstance(track, str) else ""
        at = at if isinstance(at, str) else ""
        if not isinstance(where, str) or not where:
            where = None
        # A playlist is one of the library's, by the list's id for it; else it's one the
        # device made up an id for, or one that's gone.
        ours = playlists.get(where, "") if where else ""
        theirs = _mark("playlist", where) if where and not ours else ""
        if kind == "playlist_new":
            name = change.get("name")
            if where and isinstance(name, str):
                understood.append(
                    listening.DeviceChange(mark, kind, theirs=_mark("playlist", where), name=name)
                )
        elif kind in ("playlist_add", "playlist_remove"):
            if song and where:
                understood.append(
                    listening.DeviceChange(mark, kind, song, playlist_id=ours, theirs=theirs, at=at)
                )
        elif kind == "playlist_rename":
            name = change.get("name")
            if where and isinstance(name, str):
                understood.append(
                    listening.DeviceChange(
                        mark, kind, playlist_id=ours, theirs=theirs, name=name, at=at
                    )
                )
        elif kind == "playlist_order":
            order = change.get("tracks")
            if where and isinstance(order, list):
                tracks = tuple(
                    songs[given]
                    for given in order[: listening.MAX_PLAYLIST_SONGS]
                    if isinstance(given, str) and given in songs
                )
                understood.append(
                    listening.DeviceChange(
                        mark, kind, playlist_id=ours, theirs=theirs, tracks=tracks, at=at
                    )
                )
        elif kind == "playlist_delete":
            if where:
                understood.append(
                    listening.DeviceChange(mark, kind, playlist_id=ours, theirs=theirs, at=at)
                )
        elif kind == "listened":
            seconds = change.get("seconds")
            if song and isinstance(seconds, int | float) and not isinstance(seconds, bool):
                understood.append(listening.DeviceChange(mark, kind, song, seconds=seconds))
        else:  # favourite, played
            on = change.get("on")
            if song and (kind == "played" or isinstance(on, bool)):
                understood.append(listening.DeviceChange(mark, kind, song, on=on is True, at=at))
    return dealt_with, listening.from_devices(lib, understood)


def _mark(kind: str, key: str) -> str:
    """What's kept of an id a device made up: a short hash of it."""
    return _name(kind, key)[-16:]


# ---- what's watched, for a video app (2026-10-16) -------------------------------------------
#
# A profile's watching is seven lists (docs/ENGINE_API.md section 3): the titles on its
# Watchlist, what has been watched, where each title was got to, (2026-11-17, the owner's
# yes: "Should thumbs downs travel with the sync ... ?" "yes") the titles given a thumbs
# down, and (2026-12-12, the owner: "maybe we just add an option on holding down, to remove
# from the list, targeting continue watching, new episodes", and of it travelling: "Yes,
# sync it") the titles taken out of Home's Continue Watching or New Episodes, each with when;
# and (2026-12-20, the owner: "yes, taking things off watchlist affect other devices ... Yes,
# all three") what was taken off the Watchlist, marked Not Watched or had its thumbs down
# taken off, each with when (`takenOff`); and (2026-12-23, the owner's yes: "Hearts on films
# and series sync, as the Watchlist does") the films and series given a heart. A title on the
# Watchlist, or given a thumbs down or a heart, may say when (`at`), so the newer word wins on
# every side; the app does that reckoning.
# The app gives the engine each profile's (`watching.set`) for a paired
# device to have; a device sends its own, which waits here until the app takes it
# (`watching.sent`, `watching.done`) and adds it to the profile's records. Both are kept in
# watching.json, by `config`. The engine never merges them itself, and never touches the
# library or state.json for them.

WATCHING_LISTS = (
    "watchlist", "watched", "progress", "thumbsDown", "hearts", "hidden", "takenOff",
)  # fmt: skip
_watching_lock = threading.Lock()
# Told whenever a profile's watching is given afresh, or sharing is switched off: a
# request waiting for a change (`wait_for_watching`) looks again.
_watching_changed = threading.Condition(_watching_lock)
# How often a watching was given. A waiting request goes by this, not by being woken: a save
# holds the lock while it's written, and one whose second of waiting ran out meanwhile wasn't
# woken by it, so the device heard of the change up to `WATCHING_WAIT_S` late (2026-12-22).
_watching_news = [0]

# watching.json as it is now, kept in memory (2026-12-23: every sync of a paired device read
# and wrote the whole file several times, about a megabyte each with full flushes to the
# disk, though nearly every sync changed nothing). Read once, from where it was read
# (`_watching_kept`); what the app gives is written within `WATCHING_SAVE_S` and as the
# engine stops (`flush`): lost in a crash, it's given again by the app at its next start.
# What a device sends is written at once, before it's told it was kept: that the app hasn't
# taken yet survives anything.
WATCHING_SAVE_S = 60.0
_watching_file: dict[str, Any] = {
    "path": None, "kept": None, "dirty": False, "saved_at": None, "made": 0
}  # fmt: skip
_watching_timer: list[threading.Timer | None] = [None]
# Of each device (profile, device id): the revision of its sending the app last took, and
# the revision of the profile's watching as the app had given it then. The same sending
# again, with nothing given since, is one the app has had: it isn't kept again.
_watching_taken: dict[tuple[str, str], tuple[str, str]] = {}
_sent_revisions: dict[str, str] = {}


class WatchingError(UserError):
    """What a device (or the app) sent isn't a watching the computer takes: `status` is
    the answer's (400: it can't be read; 413: there's more than is taken at once)."""

    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status


def check_watching(sent: object, *, now: datetime | None = None) -> dict[str, list[dict[str, Any]]]:
    """A watching, as the computer keeps it: only the fields the agreement names, each
    checked and cut to its length. An entry that can't be read is left out (a title with
    no id or name, a time that isn't one); a field that can't be is left off its entry
    (a poster that isn't an `https` address, a Watchlist title's `at` that isn't a time). A
    title is on the Watchlist (or has a thumbs down, or a heart) once, the one that says the
    later `at` (one that says none is older; of two alike, the first), and an id watched once (the
    first); of two places for one title the later is kept, and so is the later of two
    removals of one title from one row (`hidden`), and of two take-offs of one id from one
    list (`takenOff`). A time later than `now` counts as now, so a device whose clock is
    wrong can't win forever.

    WatchingError when it isn't a watching at all (400), or has more in a list than is
    taken at once (413): then nothing of it is kept. The removals and the take-offs are the
    lists that are cut instead (to MOST_HIDDEN and MOST_TAKEN_OFF: `_cut_taken_off`), so a device
    that has taken a great many titles off still syncs.

    `hearts` is in the answer only when it was sent: a watching without it is an older app's,
    which says nothing of hearts at all (`_hearts_kept`)."""
    if not isinstance(sent, dict):
        raise WatchingError(400, "That isn't a list of what's been watched.")
    most = {"watchlist": (MOST_TITLES, "titles on a Watchlist"),
            "watched": (MOST_WATCHED, "films and episodes watched"),
            "progress": (MOST_PROGRESS, "places got to"),
            "thumbsDown": (MOST_TITLES, "titles given a thumbs down"),
            "hearts": (MOST_TITLES, "titles given a heart")}  # fmt: skip
    lists: dict[str, list[Any]] = {}
    for field in WATCHING_LISTS:
        given = sent.get(field)
        if given is None:
            given = []
        if not isinstance(given, list):
            raise WatchingError(400, "That isn't a list of what's been watched.")
        if field not in most:  # hidden, takenOff: cut below, never refused
            lists[field] = given
            continue
        count, what = most[field]
        if len(given) > count:
            raise WatchingError(
                413, f"That's more than the computer takes at once: {count:,} {what} at most."
            )
        lists[field] = given
    moment = (now or datetime.now(UTC)).astimezone(UTC).strftime(_WHEN)

    watchlist = _listed(lists["watchlist"], moment)
    thumbs_down = _listed(lists["thumbsDown"], moment)
    hearts = _listed(lists["hearts"], moment)
    watched: dict[str, dict[str, Any]] = {}
    for one in lists["watched"]:
        if isinstance(one, dict):
            seen, at = _an_id(one.get("id")), _moment(one.get("at"), moment)
            if seen is not None and at is not None and seen not in watched:
                watched[seen] = {"id": seen, "at": at}
    progress: dict[str, dict[str, Any]] = {}
    for one in lists["progress"]:
        line = _progress(one, moment)
        if line is not None and (
            line["id"] not in progress or line["at"] > progress[line["id"]]["at"]
        ):
            progress[line["id"]] = line
    hidden: dict[tuple[str, str], dict[str, Any]] = {}
    for one in lists["hidden"]:
        line = _hidden(one, moment)
        if line is not None:
            key = (line["id"], line["list"])
            if key not in hidden or line["at"] > hidden[key]["at"]:
                hidden[key] = line
    taken_off: dict[tuple[str, str], dict[str, Any]] = {}
    for one in lists["takenOff"]:
        line = _taken_off(one, moment)
        if line is not None:
            key = (line["id"], line["list"])
            if key not in taken_off or line["at"] > taken_off[key]["at"]:
                taken_off[key] = line
    checked = {"watchlist": list(watchlist.values()), "watched": list(watched.values()),
               "progress": list(progress.values()),
               "thumbsDown": list(thumbs_down.values()),
               "hidden": _newest(hidden.values(), MOST_HIDDEN),
               "takenOff": _cut_taken_off(taken_off.values())}  # fmt: skip
    if sent.get("hearts") is not None:
        checked["hearts"] = list(hearts.values())
    return checked


def _hearts_kept(
    checked: dict[str, list[dict[str, Any]]], before: object
) -> dict[str, list[dict[str, Any]]]:
    """`checked`, which takes the place of `before`: from an app that says nothing of hearts
    (one from before they travelled), the hearts kept already stay, and so do the ones taken
    off. Only a take-off ever takes a heart away."""
    if "hearts" in checked or not isinstance(before, dict) or "hearts" not in before:
        return checked
    was, said = _lists(before), {(one["id"], one["list"]) for one in checked["takenOff"]}
    off = [one for one in was["takenOff"]
           if one.get("list") == "hearts" and (one["id"], one["list"]) not in said]  # fmt: skip
    return {**checked, "hearts": was["hearts"],
            "takenOff": _cut_taken_off([*checked["takenOff"], *off])}  # fmt: skip


def _newest(lines: Iterable[dict[str, Any]], most: int | None) -> list[dict[str, Any]]:
    """Lines with a list and a time (`hidden`, `takenOff`), the newest first (two at one moment
    by list, then id), so the same lines are always kept in the same order and give the same
    revision; past `most`, the oldest go."""
    newest = sorted(lines, key=lambda line: (line["list"], line["id"]))
    newest.sort(key=lambda line: line["at"], reverse=True)
    return newest[:most]


def _cut_taken_off(lines: Iterable[dict[str, Any]]) -> list[dict[str, Any]]:
    """The take-offs, the newest first, cut to `MOST_TAKEN_OFF`: the oldest of what was marked
    Not Watched go first, then the oldest of the rest. One series marked Not Watched is a line
    for each episode of it, and a few dozen of them pushed out a heart taken off, or a title
    off the Watchlist, which the next device then brought back (2026-12-24)."""
    kept = _newest(lines, None)
    over = len(kept) - MOST_TAKEN_OFF
    if over <= 0:
        return kept
    watched = [n for n, line in enumerate(kept) if line["list"] == "watched"]
    go = set(watched[-over:])
    return [line for n, line in enumerate(kept) if n not in go][:MOST_TAKEN_OFF]


def _listed(given: list[Any], moment: str) -> dict[str, dict[str, Any]]:
    """The titles of a Watchlist (or given a thumbs down, or a heart), by id, each with when
    it was put there (`at`) if it says and that's a time. One a title: the one that says the
    later `at`, one that says none being older; of two alike, the first."""
    titles: dict[str, dict[str, Any]] = {}
    for one in given:
        title = _title(one)
        if title is None:
            continue
        at = _moment(one.get("at"), moment) if isinstance(one, dict) else None
        if at is not None:
            title["at"] = at
        before = titles.get(title["id"])
        if before is None or (at is not None and at > before.get("at", "")):
            titles[title["id"]] = title
    return titles


def _taken_off(one: object, moment: str) -> dict[str, Any] | None:
    """A title (or a film or episode watched) taken off one of the lists (a TakenOff line: its
    id, the list, and when), or None."""
    if not isinstance(one, dict):
        return None
    line_id, kind, at = _an_id(one.get("id")), one.get("list"), _moment(one.get("at"), moment)
    if line_id is None or kind not in TAKEN_OFF_LISTS or at is None:
        return None
    return {"id": line_id, "list": kind, "at": at}


def _hidden(one: object, moment: str) -> dict[str, Any] | None:
    """A title taken out of one of Home's rows (a Hidden line: its id, the row, and when),
    or None."""
    if not isinstance(one, dict):
        return None
    title_id, row, at = _an_id(one.get("id")), one.get("list"), _moment(one.get("at"), moment)
    if title_id is None or row not in HIDDEN_ROWS or at is None:
        return None
    return {"id": title_id, "list": row, "at": at}


def _title(one: object) -> dict[str, Any] | None:
    """A film or series as the app's lists have it (a Title), or None."""
    if not isinstance(one, dict):
        return None
    title_id, name, kind = _an_id(one.get("id")), _text(one.get("name"), MOST_NAME), _kind(one)
    if title_id is None or name is None or kind is None:
        return None
    title: dict[str, Any] = {"id": title_id, "type": kind[0], "name": name}
    poster = _poster(one.get("poster"))
    if poster is not None:
        title["poster"] = poster
    shape = one.get("posterShape")
    if isinstance(shape, str) and _POSTER_SHAPE.fullmatch(shape):
        title["posterShape"] = shape
    year = one.get("year")
    if isinstance(year, int) and not isinstance(year, bool):
        year = str(year)
    made = _text(year, MOST_YEAR)
    if made is not None:
        title["year"] = made
    genres = one.get("genres")
    if isinstance(genres, list):
        kept: list[str] = []
        for genre in genres:
            named = _text(genre, MOST_GENRE)
            if named is not None and named not in kept:
                kept.append(named)
                if len(kept) == MOST_GENRES:
                    break
        if kept:
            title["genres"] = kept
    if kind[1]:
        title["anime"] = True
    return title


def _progress(one: object, moment: str) -> dict[str, Any] | None:
    """Where a title was got to (a Progress line), or None."""
    if not isinstance(one, dict):
        return None
    line_id, name, kind = _an_id(one.get("id")), _text(one.get("name"), MOST_NAME), _kind(one)
    seconds, length = _seconds(one.get("seconds")), _seconds(one.get("length"))
    at = _moment(one.get("at"), moment)
    if line_id is None or name is None or kind is None or at is None:
        return None
    if seconds is None or length is None:
        return None
    line: dict[str, Any] = {"id": line_id, "type": kind[0], "name": name, "seconds": seconds,
                            "length": length, "at": at}  # fmt: skip
    poster, episode = _poster(one.get("poster")), _an_id(one.get("episode"))
    detail, title = _text(one.get("detail"), MOST_NAME), _title(one.get("title"))
    for field, value in (("poster", poster), ("episode", episode), ("detail", detail),
                         ("title", title)):  # fmt: skip
        if value is not None:
            line[field] = value
    return line


def _kind(one: dict[str, Any]) -> tuple[str, bool] | None:
    """A title's `type`, and whether it's an anime. `movie` and `series` are as sent. An
    add-on's list of anime calls its titles `anime`, which the agreement has no type
    for: one is kept as a `series` marked `anime`, as the app reads it. Anything else
    (a channel) isn't a title the agreement carries."""
    kind = one.get("type")
    if kind in TITLE_TYPES:
        return str(kind), one.get("anime") is True
    if kind == "anime":
        return "series", True
    return None


def _an_id(value: object) -> str | None:
    """A plugin's id (`tt…`, `kitsu:…`, an episode's `tt…:1:2`), exactly as sent: at
    most MOST_ID characters, with nothing unseen in it. Never cut: a cut id is another."""
    if not isinstance(value, str) or not 0 < len(value) <= MOST_ID or value != value.strip():
        return None
    if any(unicodedata.category(ch) in ("Cc", "Cf", "Cs", "Zl", "Zp") for ch in value):
        return None
    return value


def _text(value: object, most: int) -> str | None:
    """Words, with anything unseen taken out, spaces at the ends trimmed, and cut to
    `most` characters. None when nothing is left."""
    if not isinstance(value, str):
        return None
    kept = "".join(ch for ch in value if unicodedata.category(ch) not in ("Cc", "Cs")).strip()
    return kept[:most].rstrip() or None


def _poster(value: object) -> str | None:
    """A picture's address: `https`, with a host, at most MOST_POSTER characters."""
    if not isinstance(value, str) or not 0 < len(value) <= MOST_POSTER:
        return None
    if any(ch.isspace() or unicodedata.category(ch) in ("Cc", "Cf", "Cs") for ch in value):
        return None
    try:
        parts = urlsplit(value)
        host = parts.hostname
    except ValueError:
        return None
    return value if parts.scheme.lower() == "https" and host else None


def _seconds(value: object) -> float | None:
    """A number of seconds from 0 to MOST_SECONDS, or None."""
    if isinstance(value, bool) or not isinstance(value, int | float):
        return None
    if not math.isfinite(value) or not 0 <= value <= MOST_SECONDS:
        return None
    return float(value)


def _moment(value: object, moment: str) -> str | None:
    """A time, in the form the agreement uses, and never later than `moment` (now)."""
    if not isinstance(value, str) or not value or len(value) > 40:
        return None
    try:
        found = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    if found.tzinfo is None:
        found = found.replace(tzinfo=UTC)
    try:
        found = found.astimezone(UTC)
    except (OverflowError, ValueError):
        return None
    if found.year < EARLIEST_YEAR:
        return None
    return min(found.strftime(_WHEN), moment)


def _revision(watching: dict[str, Any]) -> str:
    body = json.dumps(watching, sort_keys=True, ensure_ascii=False)
    return hashlib.sha256(body.encode("utf-8", "surrogatepass")).hexdigest()[:16]


def set_watching(profile: str, sent: object) -> str:
    """The app gives the engine a profile's watching (`watching.set`), for that profile's
    paired devices to have. It's checked as a device's is. Returns its revision. The same
    watching given again changes nothing (2026-12-23): nothing is written and no waiting
    device is told. ProfileRemovedError for a removed profile's."""
    checked = check_watching(sent)
    with _watching_lock:
        config.not_removed(profile)
        kept = _watching_kept()
        was = kept["given"].get(profile)
        checked = _hearts_kept(checked, was)
        revision = _revision(checked)
        if isinstance(was, dict) and was.get("revision") == revision:
            return revision
        kept["given"][profile] = {"revision": revision, **checked}
        _save_watching_soon()
        _watching_news[0] += 1
        _watching_changed.notify_all()
    return revision


def _watching_kept() -> dict[str, Any]:
    """watching.json as it is now: read from the file once (and again if the app's settings
    folder is another, as in the tests), then kept here. Called with `_watching_lock`
    held."""
    path = config.watching_path()
    if _watching_file["kept"] is None or _watching_file["path"] != path:
        # (Another settings folder is only ever the tests': what wasn't written of the one
        # before is let go, as it would be in a crash.)
        _watching_file.update(path=path, kept=config.load_watching(), dirty=False, saved_at=None)
    return _watching_file["kept"]


def _watching_snapshot() -> tuple[Path, str, int] | None:
    """What watching.json is to say now, as text, to be written by `_watching_writer`, and
    it's no longer waiting to be written. Called with `_watching_lock` held: the text is
    made here, and written outside the lock (2026-12-23: a write with its full flush to a
    busy disk took up to a minute, and every device's sync waited behind the lock)."""
    path, kept = _watching_file["path"], _watching_file["kept"]
    if path is None or kept is None:
        return None
    _watching_file.update(dirty=False, saved_at=time.monotonic())
    _watching_file["made"] = made = _watching_file["made"] + 1
    return path, config.watching_text(kept), made


class _WatchingWriter:
    """Writes what `_watching_snapshot` made, one at a time, never an older one over a
    newer one: a snapshot made later has all of an earlier one in it."""

    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.written: dict[Path, int] = {}

    def submit(self, snapshot: tuple[Path, str, int]) -> None:
        """Write it now, unless a newer one has been already. ConfigError when it can't
        be written: it's waiting to be written again."""
        path, text, made = snapshot
        with self.lock:
            if self.written.get(path, 0) >= made or path != config.watching_path():
                return  # (a settings folder that's no longer this engine's: only the tests')
            try:
                config.save_watching_text(text, path=path)
            except ConfigError:
                with _watching_lock:  # tried again within the minute
                    if _watching_file["path"] == path:
                        _save_watching_soon()
                raise
            except Exception:
                with _watching_lock:  # still to be written: at the next change, or at the stop
                    if _watching_file["path"] == path:
                        _watching_file["dirty"] = True
                raise
            self.written[path] = made

    def has(self, path: Path, made: int) -> bool:
        """Whether that snapshot, or a newer one, is on the disk."""
        return self.written.get(path, 0) >= made


_watching_writer = _WatchingWriter()


def _save_watching_soon() -> None:
    """Have watching.json written within `WATCHING_SAVE_S` of when it last was (at once if
    it hasn't been for that long), however often it changes meanwhile. Called with
    `_watching_lock` held."""
    _watching_file["dirty"] = True
    if _watching_timer[0] is not None:
        return
    saved_at = _watching_file["saved_at"]
    wait = 0.0 if saved_at is None else max(0.0, saved_at + WATCHING_SAVE_S - time.monotonic())
    timer = threading.Timer(wait, _save_watching_later)
    timer.daemon = True
    _watching_timer[0] = timer
    timer.start()


def _save_watching_later() -> None:
    with _watching_lock:
        _watching_timer[0] = None
        snapshot = _watching_snapshot() if _watching_file["dirty"] else None
    if snapshot is None:
        return
    try:
        _watching_writer.submit(snapshot)
    except ConfigError as exc:
        log.warning("sharing: %s It's tried again in a minute.", exc.message)
    except Exception:
        log.exception("sharing: what was watched couldn't be written; it's tried again later")


def flush() -> None:
    """Write what's kept in memory for the sync (2026-12-23): watching.json if it has
    changed, and when each device last synced. Called as the engine stops: what the timer's
    thread has taken to write is waited for (2026-12-25), since that thread ends with the
    engine, wherever it had got to."""
    with _watching_lock:
        timer, _watching_timer[0] = _watching_timer[0], None
        if timer is not None:
            timer.cancel()
        snapshot = _watching_snapshot() if _watching_file["dirty"] else None
        path, made = _watching_file["path"], _watching_file["made"]
    if snapshot is not None:
        try:
            _watching_writer.submit(snapshot)
        except ConfigError as exc:
            log.warning("sharing: %s", exc.message)
        except Exception:  # the rest of the stop goes on all the same
            log.exception("sharing: what was watched couldn't be written at the stop")
    elif path is not None and made:
        until = time.monotonic() + WATCHING_SAVE_S
        while not (_watching_writer.has(path, made) or _watching_file["dirty"]):  # (one failed)
            if time.monotonic() > until:
                log.warning("sharing: what was watched was still being written at the stop")
                break
            time.sleep(0.02)
    _save_synced()


def wait_for_watching(profile: str, after: str, *, most: float, gone: Callable[[], bool]) -> bool:
    """Wait while a profile's watching is still at revision `after` (2026-11-05): True as
    soon as it isn't (the app gave a new one, or there's none to compare), False once `most`
    seconds have gone by or `gone()` comes true (sharing switched off, the device hung up).
    `gone` is asked about once every `WAIT_CHECK_S`; the watching file is read again only
    when the app gives a new one."""
    until = time.monotonic() + most
    with _watching_changed:
        current, news = _given_revision(profile), _watching_news[0]
        while current == after:
            left = until - time.monotonic()
            if left <= 0 or gone():
                return False
            _watching_changed.wait(min(left, WAIT_CHECK_S))
            if _watching_news[0] != news:
                current, news = _given_revision(profile), _watching_news[0]
        return True


def _given_revision(profile: str) -> str | None:
    """The revision of a profile's watching as the app last gave it; None if it never has
    or it can't be read. Called with `_watching_lock` held."""
    try:
        found = _watching_kept()["given"].get(profile)
    except (MusicOrgError, OSError):
        return None
    return str(found.get("revision") or "") if isinstance(found, dict) else None


def given_watching(profile: str) -> dict[str, Any] | None:
    """A profile's watching as the app last gave it, as a device is given it; None if the
    app never has."""
    with _watching_lock:
        found = _watching_kept()["given"].get(profile)
    if found is None:
        return None
    return {"format": FORMAT, "revision": str(found.get("revision") or ""), **_lists(found)}


def keep_sent(profile: str, device: dict[str, Any], checked: dict[str, Any]) -> str | None:
    """Keep what a device sent of its watching (checked already) until the app takes it.
    A newer sending from the device replaces its one that the app hasn't taken: each is
    all of the device's watching, so nothing is lost. Returns the sending's id, which is
    new each time (so the app letting go of the older one can't let go of this). It's
    written to the disk before this returns.

    None, and nothing kept (2026-12-23), when it's the very sending the app took last
    from this device, and the app hasn't given this profile anything new since: the app
    has had it. (A device sends all it has at every sync, the same every two minutes.)
    ProfileRemovedError when the profile was removed meanwhile."""
    revision = _revision(checked)
    with _watching_lock:
        config.not_removed(profile)
        kept = _watching_kept()
        waiting = [
            one for one in kept["sent"]
            if one.get("profile") == profile and one.get("device") == device["id"]
        ]  # fmt: skip
        given = kept["given"].get(profile)
        given_revision = str(given.get("revision") or "") if isinstance(given, dict) else ""
        if not waiting and _watching_taken.get((profile, device["id"])) == (
            revision, given_revision
        ):  # fmt: skip
            return None
        entry = {"id": "w_" + secrets.token_hex(8), "profile": profile, "device": device["id"],
                 "kind": device["device"], "at": _now(), "watching": checked}  # fmt: skip
        for one in waiting:
            entry["watching"] = _hearts_kept(entry["watching"], one.get("watching"))
        kept["sent"] = [one for one in kept["sent"] if not any(one is w for w in waiting)]
        kept["sent"].append(entry)
        _sent_revisions[entry["id"]] = _revision(entry["watching"]) if waiting else revision
        for one in waiting:
            _sent_revisions.pop(str(one.get("id")), None)
        snapshot = _watching_snapshot()
    if snapshot is not None:
        _watching_writer.submit(snapshot)  # on the disk before the device is told it's kept
    return entry["id"]


def sent_watching() -> list[dict[str, Any]]:
    """What devices have sent of their watching that the app hasn't taken yet, oldest
    first (`watching.sent`). A device is named by its id in the app's list of paired
    devices and the kind it says it is: nothing of its key."""
    with _watching_lock:
        sent = list(_watching_kept()["sent"])
    return [
        {
            "id": one["id"],
            "profile": one["profile"],
            "device": one.get("device"),
            "kind": one.get("kind"),
            "at": one.get("at"),
            "watching": _lists(one.get("watching")),
        }
        for one in sent
        if isinstance(one.get("id"), str) and isinstance(one.get("profile"), str)
    ]


def done_watching(ids: Iterable[str]) -> int:
    """The app has taken these sendings (`watching.done`): they're let go. Returns how
    many are still waiting. Written within `WATCHING_SAVE_S`: were the engine to stop
    before, the app is handed them again, and adding them again changes nothing."""
    gone = set(ids)
    with _watching_lock:
        kept = _watching_kept()
        left = [one for one in kept["sent"] if one.get("id") not in gone]
        if len(left) != len(kept["sent"]):
            for one in kept["sent"]:
                if one.get("id") not in gone:
                    continue
                its = (str(one.get("profile")), str(one.get("device")))
                revision = _sent_revisions.pop(str(one.get("id")), None)
                if revision is None:  # kept before the engine last started: as it was checked
                    found = one.get("watching")
                    revision = _revision(found if isinstance(found, dict) else {})
                given = kept["given"].get(its[0])
                given_revision = str(given.get("revision") or "") if isinstance(given, dict) else ""
                _watching_taken[its] = (revision, given_revision)
            kept["sent"] = left
            _save_watching_soon()
    return len(left)


def _lists(found: object) -> dict[str, list[dict[str, Any]]]:
    """The lists of a kept watching, each always a list (one kept before the thumbs downs
    travelled, or before the removals from Home's rows or the take-offs did, has none: an
    empty list). All but `hearts`, which is left out where it was never said: an app from
    before hearts travelled says nothing of them, and an empty list would say it has none."""
    found = found if isinstance(found, dict) else {}
    return {
        field: [one for one in found.get(field) or [] if isinstance(one, dict)]
        if isinstance(found.get(field), list) else []
        for field in WATCHING_LISTS
        if field != "hearts" or found.get(field) is not None
    }  # fmt: skip


# ---- a film sent from a device (2026-10-16) -------------------------------------------------
#
# A device's own film arrives a part at a time into `<cache>/uploads/<upload>.part`, with a
# note beside it (`<upload>.json`: what it is, where it will be kept, how much has
# arrived). `fileops` writes both. Once it has all arrived it's copied into the Movies
# folder (`fileops.keep_media`, never over a file that's there) and both are deleted.


def sweep_uploads(cache: Path, skip: Iterable[str] = ()) -> int:
    """Delete what has arrived of films that devices were sending and that have had no
    part for two days (`fileops.sweep_cached`): when the engine starts, when sharing is
    switched on, and when a device starts sending a film. `skip`: the files in use."""
    folder = cache / fileops.UPLOADS_DIR
    if not folder.is_dir():
        return 0
    try:
        return fileops.sweep_cached(folder, cache=cache, older_than_s=UPLOAD_KEEP_S, skip=skip)
    except MusicOrgError as exc:
        log.warning("sharing: films that stopped arriving couldn't be cleared: %s", exc.message)
        return 0


def _upload_details(asked: object) -> dict[str, Any]:
    """What a device says of a film it will send, checked as `torrent.keep` checks a
    film's name. WatchingError (400) when it isn't one."""

    def refuse(message: str) -> WatchingError:
        return WatchingError(400, message)

    if not isinstance(asked, dict):
        raise refuse("That isn't a film to send.")
    kind = asked.get("kind", naming.KEPT_MOVIE)
    if kind not in UPLOAD_KINDS:  # never `adult`: a device's own film isn't one of those
        raise refuse("kind should be movie, series or anime.")
    title, show, year = asked.get("title", ""), asked.get("show") or "", asked.get("year")
    if not isinstance(title, str) or not isinstance(show, str):
        raise refuse("title and show should be words.")
    title, show = title.strip(), show.strip()
    if isinstance(year, int) and not isinstance(year, bool):
        year = str(year)
    year = year.strip() if isinstance(year, str) else ""
    season, episode = asked.get("season"), asked.get("episode")
    for number in (season, episode):
        if number is not None and (
            isinstance(number, bool) or not isinstance(number, int) or not 0 <= number <= 9999
        ):
            raise refuse("season and episode should be whole numbers from 0.")
    if show and kind == naming.KEPT_MOVIE:
        raise refuse("show is for a series or an anime: say which in kind.")
    if not show and (season is not None or episode is not None):
        raise refuse("season and episode need the show they're of.")
    if not title and not show:
        raise refuse("A film needs a title.")
    ending = asked.get("type")
    ending = ending.strip().lstrip(".").lower() if isinstance(ending, str) else ""
    if ending not in UPLOAD_TYPES:
        raise refuse("type should be one of: " + ", ".join(UPLOAD_TYPES) + ".")
    size = asked.get("size")
    if isinstance(size, bool) or not isinstance(size, int) or not 0 < size <= MOST_UPLOAD:
        raise refuse("size should be the film's length in bytes, up to 200 GB.")
    return {"kind": kind, "title": title, "show": show,
            "year": year if year.isdigit() and len(year) == 4 else None,
            "season": season, "episode": episode, "type": ending, "size": size}  # fmt: skip


def _read_note(uploads: Path, upload_id: str) -> dict[str, Any] | None:
    """The note beside an upload, if it's there and whole."""
    try:
        note = json.loads((uploads / f"{upload_id}.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not isinstance(note, dict) or note.get("upload") != upload_id:
        return None
    folder, size, have = note.get("folder"), note.get("size"), note.get("have")
    if not (isinstance(folder, list) and all(isinstance(part, str) for part in folder)):
        return None
    if not all(isinstance(note.get(k), str) for k in ("profile", "device", "name", "type")):
        return None
    if note["type"] not in UPLOAD_TYPES or not note["name"]:
        return None
    if not all(isinstance(n, int) and not isinstance(n, bool) for n in (size, have)):
        return None
    if not 0 < size <= MOST_UPLOAD or not 0 <= have <= size:
        return None
    return note


def _arrived(uploads: Path, upload_id: str, note: dict[str, Any] | None) -> int:
    """How many of an upload's bytes the computer has: what its note counts, as far as
    its file has them."""
    if note is None:
        return 0
    try:
        about = (uploads / f"{upload_id}.part").lstat()
    except OSError:
        return 0
    if not stat.S_ISREG(about.st_mode):
        return 0
    return min(int(note["have"]), about.st_size)


def _notes(uploads: Path) -> list[dict[str, Any]]:
    """The notes of every film that's arriving, or was."""
    try:
        names = sorted(path.stem for path in uploads.glob("u-*.json"))
    except OSError:
        return []
    return [note for one in names if (note := _read_note(uploads, one)) is not None]


def _note_of(
    notes: list[dict[str, Any]],
    upload_id: str,
    kind: str | None,
    place: tuple[tuple[str, ...] | list[str], str, str, int],
) -> dict[str, Any] | None:
    """The note of a film a device sends: its own (`upload_id`), else the very same film's
    (its place, ending and size to the byte) from the same kind of device (`kind`). A device's
    accounts are each paired on their own, and nothing says they're one device's: a film half
    sent under one of them began again from nothing under another (2026-12-29)."""
    own = next((note for note in notes if note["upload"] == upload_id), None)
    if own is not None or not kind:
        return own
    folder, name, ending, size = place
    return next(
        (note for note in notes
         if note.get("sent_by") == kind
         and (note["folder"], note["name"], note["type"], note["size"])
         == (list(folder), name, ending, size)),
        None,
    )  # fmt: skip


def _has_stopped(uploads: Path, upload_id: str) -> bool:
    """Whether nothing of a film a device was sending has come for `ARRIVING_QUIET_S`: the
    app on it was closed, say, or it went to sleep. What it goes by is when its file was last
    written, which is all the time while a part arrives."""
    last = 0.0
    for ending in (".part", ".json"):
        with contextlib.suppress(OSError):
            last = max(last, (uploads / f"{upload_id}{ending}").lstat().st_mtime)
    return time.time() - last > ARRIVING_QUIET_S


def _upload_id(
    profile: str,
    device_id: str,
    folder: tuple[str, ...] | list[str],
    name: str,
    ending: str,
    size: int,
) -> str:
    """The id of a film a device sends: the same film from the same device is the same
    upload, so a retry carries on from where it got to."""
    return _name("u", "\n".join((profile, device_id, *folder, name, ending, str(size))))


def _named_already(folder: Path, name: str) -> bool:
    """Whether `folder` has a film called `name` already, with any of a film's endings
    (and in any capitals). Only looked at. An empty file isn't a film (2026-11-10: one
    left by a copy cut off part way was taken for the film, and the device sending it
    was told the computer had it, so it never sent it again)."""
    try:
        with os.scandir(folder) as entries:
            names = [entry.name for entry in entries if _has_something(entry)]
    except OSError:
        return False
    wanted = unicodedata.normalize("NFC", naming.safe_component(name)).casefold()
    for found in names:
        stem, dot, ending = found.rpartition(".")
        if dot and ending.lower() in UPLOAD_TYPES:
            if unicodedata.normalize("NFC", stem).casefold() == wanted:
                return True
    return False


def _has_something(entry: os.DirEntry[str]) -> bool:
    """Whether a file found in a folder has anything in it (or is a folder): an empty
    file is never taken for a film."""
    try:
        if not entry.is_file(follow_symlinks=False):
            return True
        return entry.stat(follow_symlinks=False).st_size > 0
    except OSError:
        return False


def _why_not_kept(exc: BaseException) -> str:
    """Why a film couldn't be put in the Movies folder, as a device is told it: plain
    words, and nothing of where the folder is."""
    cause = exc if isinstance(exc, OSError) else exc.__cause__
    if isinstance(cause, OSError) and cause.errno == errno.ENOSPC:
        return (
            "There isn't room for that film in the computer's Movies folder. Make some "
            "room, then try again."
        )
    return "The computer couldn't put that film in its Movies folder just now. Try again later."


# ---- sharing, switched on ----------------------------------------------------------------


def profile_name(profile_id: str) -> str:
    """What a device is told a profile is called by (2026-11-06): a hash of its id, the
    same every time, so a device knows a profile it set up before."""
    digest = hashlib.sha256(f"profile\n{profile_id}".encode("utf-8", "surrogatepass")).hexdigest()
    return f"pr-{digest[:16]}"


def setup_profiles(given: object, *, for_code: bool = False) -> list[tuple[str, dict[str, Any]]]:
    """The profiles the app gives with a code (`sharing.setup`), checked: each
    profile's id, and what a device is told of it (`profile`, `name`, `child`, for a child's
    kept to them, `ratings`, and `changed`, when those two were last changed on the computer,
    if the app says and it's a time: 2026-12-23). A child's given with ratings of which none is
    known here (or none at all: `[]`) is never told as one with no limit, which is what a
    device reads in a child's with no ratings. It has no `changed`, without which a device
    takes nothing; and `for_code` (a set-up, whose answer a device takes as it is), it's a
    UserError saying which profile to look at (2026-12-24). ValueError, saying what's wrong,
    for a list that can't be read."""
    if not isinstance(given, list) or not 0 < len(given) <= MOST_PROFILES:
        raise ValueError(f"profiles should be a list of 1 to {MOST_PROFILES} profiles.")
    checked: list[tuple[str, dict[str, Any]]] = []
    moment = _now()
    for one in given:
        if not isinstance(one, dict):
            raise ValueError("Each profile should be an object with its id and name.")
        profile_id = one.get("id")
        if not config.is_profile_id(profile_id) or any(profile_id == had for had, _ in checked):
            raise ValueError("Each profile needs an id of its own, one of the app's profile ids.")
        name = _text(one.get("name"), MOST_PROFILE_NAME)
        if name is None:
            raise ValueError("Each profile needs a name.")
        child = one.get("child")
        if child is not None and not isinstance(child, bool):
            raise ValueError("A profile's child should be true or false.")
        told: dict[str, Any] = {
            "profile": profile_name(profile_id),
            "name": " ".join(name.split()),
            "child": child is True,
        }
        ratings, untold = one.get("ratings"), False
        if child is True and ratings is not None:
            known = isinstance(ratings, list)
            kept = [rating for rating in RATINGS if known and rating in ratings]
            if kept:
                told["ratings"] = kept
            untold = not kept
        if untold and for_code:
            raise UserError(
                f"The ratings “{told['name']}” is kept to can't be read, so no device can be set "
                "up: it would show that profile everything. Choose them again under Films and "
                "Series Rated, in that profile's menu in Settings → Profile."
            )
        changed = _changed_at(profile_id, one.get("changed"), moment)
        if changed is not None and not untold:
            told["changed"] = changed
        checked.append((profile_id, told))
    return checked


def setup_plugins() -> list[dict[str, str]]:
    """The computer's add-ons as a set-up gives them (2026-11-06): each one's name and
    the address it's read at, in the owner's order, the set-up an address holds included
    (the owner's choice). Never one for adults only, by its own word or the owner's mark:
    a video app shows none, and a child's account on it mustn't have one. Only what's
    kept is read: nothing is fetched."""
    given: list[dict[str, str]] = []
    for one in config.load_addons() or []:
        address, name = one.get("address"), one.get("name")
        if one.get("adult") is True or not isinstance(address, str) or not isinstance(name, str):
            continue
        if split_url(address).scheme not in ("http", "https") or len(address) > 2000:
            continue
        given.append({"name": name, "address": address})
    return given


# Every profile on the computer, as a device is told it (`profile_name`), in the app's order,
# as the app last gave them (`sharing.profiles`); None until it has. In memory only.
_profiles_lock = threading.Lock()
_profile_names: list[str] | None = None
# And of each, by its id, whether it's a child's, its ratings, and when they were changed
# (2026-12-23): told to a device of that very profile and to no other.
_profile_own: dict[str, dict[str, Any]] = {}
OWN_FIELDS = ("child", "ratings", "changed")
# A `changed` later than now, as the app gave it, and the moment it was first counted as: the
# same each time it's given (`_changed_at`), by the profile's id.
_changed_ahead: dict[str, tuple[object, str]] = {}


def _changed_at(profile_id: str, given: object, moment: str) -> str | None:
    """When a profile's ratings were changed, never later than now. One that's ahead (the
    computer's clock was, that day) is the moment it was first given for good (2026-12-24):
    counted as now each time, it was later at every telling, so a device took the ratings
    again at every sync, over what had been chosen on it."""
    at = _moment(given, moment)
    with _profiles_lock:
        said, first = _changed_ahead.get(profile_id, (None, ""))
        if at is not None and said == given:
            return first
        if at == moment:
            _changed_ahead[profile_id] = (given, moment)
        else:
            _changed_ahead.pop(profile_id, None)
    return at


def set_profiles(profiles: list[tuple[str, dict[str, Any]]]) -> int:
    """Every profile on the computer (`setup_profiles`), from the app (2026-11-06, later).
    Only what a device is called them by is kept, their hashes, and of each its child mark and
    ratings with when they were changed; never a name. One that was removed and is named
    again is there again (`forget_profile`)."""
    global _profile_names, _profile_own
    config.profiles_there(profile for profile, _ in profiles)
    with _profiles_lock:
        _profile_names = [told["profile"] for _, told in profiles]
        _profile_own = {
            profile: {field: told[field] for field in OWN_FIELDS if field in told}
            for profile, told in profiles
        }
        return len(_profile_names)


def plugins_now(profile: str) -> dict[str, Any]:
    """`GET /sync/v1/plugins`' answer to a device of `profile`: the plugins a set-up gives,
    the hashes of the computer's profiles and that one profile's own child mark and ratings
    (both left out until the app has given them), with a revision that changes whenever any
    of them does."""
    with _profiles_lock:
        names = None if _profile_names is None else list(_profile_names)
        own = _profile_own.get(profile)
    answer: dict[str, Any] = {"format": FORMAT, "plugins": setup_plugins()}
    if names is not None:
        answer["profiles"] = names
        if own is not None:
            answer["own"] = dict(own)
    body = json.dumps(answer, sort_keys=True, ensure_ascii=False)
    answer["revision"] = hashlib.sha256(body.encode("utf-8", "surrogatepass")).hexdigest()[:16]
    return answer


# ---- the films on a paired device (2026-11-10) ------------------------------------------------
#
# The owner, 2026-11-10: "when a movie is downloaded on any of the devices. On bear media mac.
# it offers the ability to download from that device." A video app says which films it has
# downloaded (`POST /sync/v1/device-films`), all of them at each sync, and is told which of
# them the owner asked for on the computer (`wanted`). It sends those the usual way (an
# upload), even one it took to be here already. The computer never fetches from a device: a
# device sends. Kept in devicefilms.json, by `config`, for the app (`sharing.device_films`,
# `sharing.want`). The engine never merges them into anything.

_device_films_lock = threading.Lock()


def check_device_films(asked: object) -> list[dict[str, Any]]:
    """A device's list of its films, checked: each film's own id on the device, what a film
    sent is named by (`_upload_details`, as an upload's), and a poster (`https`) and the
    plugin's id for the title when it says. A film that can't be read is left out, and a
    second with the same id. WatchingError when it isn't a list of films (400), or has more
    than MOST_DEVICE_FILMS (413): then nothing of it is kept."""
    films = asked.get("films") if isinstance(asked, dict) else None
    if not isinstance(films, list):
        raise WatchingError(400, "That isn't a list of films.")
    if len(films) > MOST_DEVICE_FILMS:
        most = f"{MOST_DEVICE_FILMS:,} films at most"
        raise WatchingError(413, f"That's more than the computer takes at once: {most}.")
    kept: dict[str, dict[str, Any]] = {}
    for one in films:
        if not isinstance(one, dict):
            continue
        film_id = _an_id(one.get("id"))
        if film_id is None or film_id in kept:
            continue
        try:
            about = _upload_details(one)
        except WatchingError:
            continue
        film: dict[str, Any] = {"id": film_id, **about}
        poster, item = _poster(one.get("poster")), _an_id(one.get("item"))
        if poster is not None:
            film["poster"] = poster
        if item is not None:
            film["item"] = item
        kept[film_id] = film
    return list(kept.values())


# ---- which title each film on the computer is (2026-12-23) -------------------------------------
#
# The app knows which title most films in the Movies folder are (it notes it as they're
# kept, or finds it by name); a device had only a file's name to go by. The app gives them
# (`sharing.film_titles`) when the engine starts and whenever they change, and the films
# list then has a film's `item`: the plugin's id for its title, a series' own for an
# episode. In memory only, never on the disk and never in a phone player's list.

MOST_FILM_TITLES = 20_000
_film_titles_lock = threading.Lock()
_film_titles: dict[str, str] = {}  # a film's path, as compared (`_title_key`) → its title's id


def set_film_titles(titles: list[Any]) -> int:
    """Which title each film the app is sure of is: `[{"path", "item"}]`, in place of all it
    said before. How many were kept: a line that can't be read is left out, and so is
    anything that isn't in the Movies folder, or is in its folder for adults."""
    movies = config.media_folders()["movies"]
    kept: dict[str, str] = {}
    for one in titles[:MOST_FILM_TITLES]:
        path = one.get("path") if isinstance(one, dict) else None
        item = _an_id(one.get("item")) if isinstance(one, dict) else None
        if item is None or not isinstance(path, str) or "\0" in path:
            continue
        try:
            rel = Path(os.path.abspath(path)).relative_to(os.path.abspath(movies))
        except ValueError:
            continue
        if naming.kept_details(rel).get("kind") != naming.KEPT_ADULT:
            kept[_title_key(Path(path))] = item
    global _film_titles
    with _film_titles_lock:
        _film_titles = kept
    return len(kept)


def _title_key(path: Path) -> str:
    """A film's path as two of them are compared: an accent written either way is one."""
    return unicodedata.normalize("NFC", _folder_key(path))


# ---- the places films have been in (2026-12-23) -------------------------------------------------
#
# A video app sends the films it downloaded itself that aren't on the computer. So a film
# the owner deleted here came back, gigabytes of it, from the next device or account that
# had it, and one they moved came back as a second copy where it had been. Every place a
# film has been listed or kept in is remembered, in devicefilms.json: only as hashes, never
# a name. A device offering a film that was there and isn't now is told it's here already
# (`Share.start_upload`), unless the owner clicked Get It for it. Nothing is ever forgotten
# because the folder is empty: its disk may only be unplugged.

MOST_PLACES = 20_000  # the newest are kept
# What was last read or noted of them, by the file it's in, so a sync reads no file; and
# whether some of it is still to be written there.
_places: tuple[Path, dict[str, None], bool] | None = None


def _place_key(folder: tuple[str, ...], name: str) -> str:
    """A place in the Movies folder, from there down and without the film's ending, as a
    hash: capitals and how an accent is written don't count, as in `_named_already`."""
    place = "\n".join((*folder, name))
    folded = unicodedata.normalize("NFC", unicodedata.normalize("NFC", place).casefold())
    return hashlib.sha256(folded.encode("utf-8", "surrogatepass")).hexdigest()[:24]


def _places_known() -> dict[str, None]:
    """The places remembered, the oldest first (called holding `_device_films_lock`)."""
    global _places
    path = config.device_films_path()
    if _places is None or _places[0] != path:
        _places = (path, dict.fromkeys(config.load_film_places()), False)
    return _places[1]


def _note_places(places: Iterable[tuple[tuple[str, ...], str]]) -> None:
    """Remember these places (called holding `_device_films_lock`). The file is written
    only when one of them is new, or one before couldn't be written (2026-12-24: after a full
    disk it was never tried again, and a film deleted here came back once the engine had
    been started again). One that can't be written is only logged: a sync, or the owner's
    own delete, never fails for it."""
    global _places
    try:
        known = _places_known()
    except ConfigError as exc:
        log.warning("sharing: where a film was couldn't be remembered: %s", exc.message)
        return
    new = [key for key in dict.fromkeys(_place_key(*place) for place in places) if key not in known]
    if not new and _places is not None and not _places[2]:
        return
    kept = [*known, *new][-MOST_PLACES:]
    _places = (config.device_films_path(), dict.fromkeys(kept), True)
    try:
        config.save_device_films(config.load_device_films(), places=kept)
        _places = (*_places[:2], False)
    except MusicOrgError as exc:
        log.warning("sharing: where a film was couldn't be remembered: %s", exc.message)


def film_left(film: Path) -> None:
    """The owner moved a film to the Trash, or into another folder (`media.trash`,
    `media.move`): where it was is remembered, so no device brings it back there."""
    place = _place_of(film, config.media_folders()["movies"])
    if place is not None:
        with _device_films_lock:
            _note_places([place])


def _place_of(film: Path, movies: Path) -> tuple[tuple[str, ...], str] | None:
    """Where a film is in the Movies folder, from there down: its folders, and its name
    without the ending. None when it isn't there, or is for adults (no device sends one)."""
    try:
        rel = Path(os.path.abspath(film)).relative_to(os.path.abspath(movies))
    except ValueError:
        return None
    if not rel.parts or naming.kept_details(rel).get("kind") == naming.KEPT_ADULT:
        return None
    return rel.parts[:-1], rel.stem


def _wanted_places(entry: dict[str, Any], movies: Path) -> dict[str, str]:
    """The films the owner clicked Get It for in this device's list: each one's id, and the
    place it goes in (`_place_key`)."""
    wanted, found = entry.get("wanted"), {}
    if not isinstance(wanted, list) or not wanted:
        return {}
    for film in entry.get("films") or []:
        if isinstance(film, dict) and film.get("id") in wanted:
            try:
                found[film["id"]] = _place_key(*_film_place(film, movies))
            except (KeyError, TypeError, ValueError):
                continue  # a damaged line: the device says its films again
    return found


def _of_this_device(entry: dict[str, Any], owner: tuple[str, dict[str, Any]]) -> bool:
    """Whether what's kept of a device's films is this device's, under this account or
    another of the same device (each account is paired on its own)."""
    profile, device = owner
    return _same_device(entry, profile, device["id"]) or entry.get("kind") == device["device"]


def _not_wanted_back(
    place: tuple[tuple[str, ...], str], owner: tuple[str, dict[str, Any]], movies: Path
) -> bool:
    """Whether a film a device offers was in this place once, and the owner hasn't clicked
    Get It for it: it isn't there now because they deleted or moved it."""
    key = _place_key(*place)
    with _device_films_lock:
        if key not in _places_known():
            return False
        return not any(
            key in _wanted_places(entry, movies).values()
            for entry in config.load_device_films() if _of_this_device(entry, owner)
        )  # fmt: skip


def _film_arrived(place: tuple[tuple[str, ...], str], movies: Path) -> None:
    """A film from a device was kept in this place: it's remembered, and it isn't asked for
    any more under any account (left asked for, it came back once it was deleted)."""
    key = _place_key(*place)
    with _device_films_lock:
        _note_places([place])
        kept, changed = config.load_device_films(), False
        for entry in kept:
            got = {one for one, where in _wanted_places(entry, movies).items() if where == key}
            if got:
                entry["wanted"] = [w for w in entry["wanted"] if w not in got]
                changed = True
        if changed:
            config.save_device_films(kept)


def _film_place(film: dict[str, Any], movies: Path) -> tuple[tuple[str, ...], str]:
    """Where a device's film goes in the Movies folder, as an upload of it would be kept."""
    folder, name = naming.kept_place(
        film["kind"], film["title"], year=film.get("year"), show=film.get("show") or "",
        season=film.get("season"), episode=film.get("episode"), root=movies,
    )  # fmt: skip
    return tuple(folder), name


def _film_here(film: dict[str, Any], movies: Path) -> bool:
    folder, name = _film_place(film, movies)
    return bool(name) and _named_already(movies.joinpath(*folder), name)


def _said_of(film: dict[str, Any]) -> str:
    """A device's film, in words: “Sintel”, or “Show”, season 1 episode 2."""
    if film.get("show") and film.get("episode") is not None:
        where = f"season {film['season']} " if film.get("season") is not None else ""
        return f"“{film['show']}”, {where}episode {film['episode']}"
    return f"“{film['title']}”"


def _same_device(entry: dict[str, Any], profile: str, device_id: str) -> bool:
    return entry.get("profile") == profile and entry.get("device") == device_id


def device_films(keeping: Collection[str] = ()) -> list[dict[str, Any]]:
    """Each paired device's films as it last said them, for the app (`sharing.device_films`),
    each with whether it's in the Movies folder already (`here`), whether the owner asked
    for it (`wanted`), and how much of it has arrived while it's being sent (`arriving`,
    0 to 1), with `stopped` when nothing more of it has come for a while: never one all here
    that's being copied into the Movies folder (`keeping`, `Share.being_kept`), which can take
    longer. Only devices still paired. Only looked at."""
    movies = config.media_folders()["movies"]
    if config.on_disk_away(movies):
        return []  # which of them are here can't be told, and none could be kept (2026-12-28)
    uploads = config.app_dirs().cache / fileops.UPLOADS_DIR
    notes = _notes(uploads)
    paired = {
        (profile, device["id"])
        for profile, listed in config.load_all_devices().items()
        for device in listed if _whole(device)
    }  # fmt: skip
    with _device_films_lock:
        kept = config.load_device_films()
    answer: list[dict[str, Any]] = []
    for entry in kept:
        profile, device_id = entry.get("profile"), entry.get("device")
        if (profile, device_id) not in paired:
            continue
        assert isinstance(profile, str) and isinstance(device_id, str)
        wanted = set(entry.get("wanted") or [])
        films: list[dict[str, Any]] = []
        for film in entry.get("films") or []:
            if not isinstance(film, dict) or not isinstance(film.get("id"), str):
                continue
            try:
                folder, name = _film_place(film, movies)
            except (KeyError, TypeError, ValueError):
                continue
            shown = dict(film)
            shown["here"] = bool(name) and _named_already(movies.joinpath(*folder), name)
            shown["wanted"] = film["id"] in wanted and not shown["here"]
            upload = _upload_id(profile, device_id, folder, name, film["type"], film["size"])
            place = (folder, name, film["type"], film["size"])
            note = _note_of(notes, upload, entry.get("kind"), place)
            if note is not None and not shown["here"]:
                upload = note["upload"]
                shown["arriving"] = min(_arrived(uploads, upload, note) / film["size"], 1.0)
                if upload not in keeping and _has_stopped(uploads, upload):
                    shown["stopped"] = True
            films.append(shown)
        answer.append({"device": device_id, "profile": profile,
                       "kind": entry.get("kind") or "Device", "at": entry.get("at"),
                       "films": films})  # fmt: skip
    return answer


def want_device_film(
    profile: str, device_id: str, film_id: str, want: bool = True, keeping: Collection[str] = ()
) -> bool:
    """The owner asked for a device's film (or no longer wants it): the device is told at
    its next sync, and sends it. False when that device hasn't said it has that film; a
    UserError when it couldn't be kept if it came (2026-12-28: it waited for ever). No longer
    wanted, what had arrived of it goes too, once it has stopped coming (2026-12-29); one
    being copied into the Movies folder (`keeping`) is finished."""
    movies = config.media_folders()["movies"]
    if want and config.on_disk_away(movies):
        raise UserError(
            "Your Movies folder is on a disk that isn't connected. Connect it, then choose Get It "
            "again."
        )
    if want and config.is_read_only(movies):
        raise UserError(config.READ_ONLY)
    with _device_films_lock:
        kept = config.load_device_films()
        entry = next((e for e in kept if _same_device(e, profile, device_id)), None)
        films = entry.get("films") if entry is not None else None
        if not isinstance(films, list) or not any(
            isinstance(f, dict) and f.get("id") == film_id for f in films
        ):
            return False
        assert entry is not None
        size = next((f.get("size") for f in films if f.get("id") == film_id), 0) or 0
        if want and not tools.room_for(size, size, config.app_dirs().cache, movies):
            raise UserError(
                "There isn't room on this Mac for that film. Make some room, then choose "
                "Get It again."
            )
        wanted = [w for w in entry.get("wanted") or [] if w != film_id]
        entry["wanted"] = [*wanted, film_id] if want else wanted
        config.save_device_films(kept)
    if not want:
        film = next(f for f in films if f.get("id") == film_id)
        with contextlib.suppress(KeyError, TypeError, ValueError):  # a damaged line
            folder, name = _film_place(film, movies)
            place = (folder, name, film["type"], film["size"])
            uploads = config.app_dirs().cache / fileops.UPLOADS_DIR
            own = _upload_id(profile, device_id, *place)
            note = _note_of(_notes(uploads), own, entry.get("kind"), place)
            upload = note["upload"] if note is not None else None
            if upload and upload not in keeping and _has_stopped(uploads, upload):
                _forget_arrived(upload, config.app_dirs().cache)
    return True


# ---- a profile that's removed (2026-12-23) ------------------------------------------------------


def forget_profile(profile: str, share: Share | None = None) -> int:
    """The owner took a profile out of the app's list: its devices' keys go first, then the
    films they said they have, its watching (given, and sent and not taken yet), what had
    arrived of films they were sending, and the daily copies of its records. Until then they
    stayed paired, were given its old watching for ever, and what they sent was thrown away.
    How many devices it had; a device of its is told it isn't paired, as when it's removed
    by hand. Nothing of its library is touched, and nothing of another profile's.

    **Every part is done, whatever another one failed at** (2026-12-24: a full disk at the
    second left the rest for good, and the app was told all was well). Then a UserError says
    what couldn't be, and the app asks again. Nothing of its comes back meanwhile: it's a
    removed profile (`config.not_removed`) until the app names it again (`set_profiles`).

    `share`: the library being shared, if it is."""
    config.profile_removed(profile)
    with _devices_lock:
        many = len(_saved(profile))
    parts: tuple[Callable[[], object], ...] = (
        lambda: _forget_its_devices(profile),
        lambda: _forget_its_films(profile),
        lambda: _forget_its_watching(profile),
        lambda: forget_uploads_of(profile, skip=share.leave_out(profile) if share else ()),
        lambda: config.forget_records(profile),
    )
    problems: list[str] = []
    for part in parts:
        try:
            part()
        except MusicOrgError as exc:
            log.warning("sharing: as a profile was removed: %s", exc.message)
            problems.append(exc.message)
        except Exception as exc:  # noqa: BLE001 - the rest goes all the same
            log.exception("sharing: as a profile was removed")
            problems.append(f"Something unexpected went wrong ({type(exc).__name__}).")
    with _routine_lock:
        for line in [one for one in _routine_said if one[0] == profile]:
            del _routine_said[line]
    if problems:
        raise UserError(
            "Some of what was kept for that profile and its devices couldn't be deleted. "
            + " ".join(dict.fromkeys(problems))
        )
    log.info("sharing: a profile was removed, and its %d paired devices with it", many)
    return many


def _forget_its_devices(profile: str) -> None:
    with _devices_lock:
        for memory in (_synced_at, _synced_saved):
            for its in [one for one in memory if one[0] == profile]:
                del memory[its]
        if config.load_devices(profile):
            config.save_devices([], profile=profile)


def _forget_its_films(profile: str) -> None:
    with _device_films_lock:
        said = config.load_device_films()
        left = [entry for entry in said if entry.get("profile") != profile]
        if len(left) != len(said):
            config.save_device_films(left)


def _forget_its_watching(profile: str) -> None:
    """Its watching, given and sent. ConfigError when that couldn't be written: it's gone from
    what's kept in memory, and is tried again within the minute, and by the app's next asking
    (so it's never told all's gone while the file still has it)."""
    with _watching_lock:
        kept = _watching_kept()
        gone = [one for one in kept["sent"] if one.get("profile") == profile]
        for one in gone:
            _sent_revisions.pop(str(one.get("id")), None)
        for its in [one for one in _watching_taken if one[0] == profile]:
            del _watching_taken[its]
        if kept["given"].pop(profile, None) is not None or gone:
            kept["sent"] = [one for one in kept["sent"] if one.get("profile") != profile]
            _watching_file["dirty"] = True
            _watching_news[0] += 1  # a device of its that's waiting for a change stops waiting
            _watching_changed.notify_all()
        snapshot = _watching_snapshot() if _watching_file["dirty"] else None
    if snapshot is not None:
        _watching_writer.submit(snapshot)


def _uploads_of(profile: str) -> list[str]:
    """The films this profile's devices were sending that haven't all arrived."""
    uploads = config.app_dirs().cache / fileops.UPLOADS_DIR
    return [note["upload"] for note in _notes(uploads) if note["profile"] == profile]


def forget_uploads_of(profile: str, skip: Iterable[str] = ()) -> None:
    """Let go of what had arrived of them, but for the ones in use (`skip`: their ids)."""
    busy = set(skip)
    cache = config.app_dirs().cache
    for upload_id in _uploads_of(profile):
        if upload_id not in busy:
            _forget_arrived(upload_id, cache)


def _forget_arrived(upload_id: str, cache: Path) -> None:
    for ending in (".part", ".json"):
        fileops.forget_cached(cache / fileops.UPLOADS_DIR / f"{upload_id}{ending}", cache=cache)


def refusal(error: str, message: str) -> dict[str, str]:
    return {"error": error, "message": message}


def status_off(lib: Library) -> dict[str, Any]:
    """What the app's Settings shows while sharing is off."""
    return {"on": False, "port": None, "address": None, "name": lib.root.name,
            "service": SERVICE_TYPE, "devices": devices(), "pairing": False,
            "pairing_seconds_left": 0, "setting_up": False, "setting_up_seconds_left": 0,
            "code_used": None, "films": False, "awake": True}  # fmt: skip


class Share:
    """One library being shared: the listener, the code on the screen, and the list."""

    def __init__(
        self,
        lib: Library,
        *,
        changed: Callable[[], None] | None = None,
        took: Callable[[], None] | None = None,
        watched: Callable[[str], None] | None = None,
        films: bool = False,
        awake: bool = True,
        child: Callable[[], bool] | None = None,
        host: str | None = None,
        port: int | None = None,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self.lib = lib
        self.info = library_info(lib)
        self._changed = changed
        self._took = took  # called when a device's changes changed what `listening` keeps
        # Called with a profile's id when one of its devices has sent its watching.
        self._watched = watched
        # Whether kept films and videos (outside the library) are in the list too. Off
        # until the owner switches it on, apart from sharing itself.
        self.films = films
        # Whether the computer is kept awake while a paired device syncs (`busy`). On
        # unless the owner switches it off in the app's Settings (2026-10-11).
        self.awake = awake
        # Whether the profile open in the app is a child's, or might be (the app hasn't
        # said yet): then no film for adults is ever named to a device (2026-10-17).
        # Without anyone to ask, it's taken as a child's.
        self._child = child if child is not None else (lambda: True)
        # On this computer only when `MUSICORG_SHARE_LOOPBACK` says so (a developer's unseen
        # copy); a host given here (a test's) is kept as it is.
        loop = loopback_port() if host is None else None
        self.loopback = loop is not None
        self._host = LOOPBACK_HOST if loop is not None else HOST if host is None else host
        self._port = port if port is not None else loop if loop is not None else PORT
        self._clock = clock
        self._lock = threading.Lock()
        self._http: _Listener | None = None
        # The code on the screen, and the profiles the app gave with it. It's taken for pairing
        # one device and for setting up a video app with every profile (2026-12-24). Once a
        # video app has used it (2026-11-06), the pass that pairs each of those profiles once,
        # and the ones not yet paired by it (by what a device is told a profile is called, to
        # its id). In memory only.
        self._saving: str | None = None  # the code of a pairing being saved this moment
        self._setup_code: str | None = None
        self._setup_until = 0.0
        self._setup_profiles: list[tuple[str, dict[str, Any]]] = []
        self._pass: str | None = None
        self._pass_until = 0.0
        self._pass_left: dict[str, str] = {}
        # An app's from before then, for pairing one device only (`sharing.pair`).
        self._code: str | None = None
        self._code_until = 0.0
        # How the last code was used, and the kind of device that used it, for the app to say.
        self._code_used: dict[str, str] | None = None
        self._wrong = 0
        self._locked_until = 0.0
        self._files: dict[str, SharedFile] = {}
        self._built_at: float | None = None
        # The films for adults the list named, for each device whose request asked for
        # them (2026-10-17): by the device's id in the list of paired devices. Only these
        # are given out, and only to that device.
        self._adult_files: dict[str, dict[str, SharedFile]] = {}
        self._kept_before: _Kept = {}  # what was in the films' folders when last looked in
        self._told_part_at: float | None = None  # when the app last heard a film was arriving
        self._film_files: dict[str, SharedFile] = {}  # the films list's, by id
        self._films_built_at: float | None = None
        self._uploading: set[str] = set()  # uploads a request is working on right now
        self._keeping: set[str] = set()  # those all here, being copied into the Movies folder
        self._keep_lock = threading.Lock()  # one film is copied into the Movies folder at a time
        self._keeps: list[threading.Thread] = []  # those being copied, or waiting to be
        self._sent_here: set[tuple[Path, str]] = set()  # the films devices sent, since it began
        self._remembered: dict[tuple[str, int, int], dict[str, Any]] = {}
        self._turned_away_at: float | None = None
        self._awake_until = 0.0  # a paired device asked for something: awake until then
        self._awake: threading.Thread | None = None
        self._off = threading.Event()  # sharing was switched off: awake no longer
        self._waiting = 0  # requests waiting for a profile's watching to change

    # -- on and off --

    @property
    def listening(self) -> bool:
        return self._http is not None

    @property
    def port(self) -> int | None:
        return self._http.server_port if self._http is not None else None

    def start(self) -> None:
        if self._http is not None:
            return
        self._off.clear()
        self._http = _listen(self, self._host, self._port)
        sweep_uploads(config.app_dirs().cache)  # films that stopped arriving two days ago
        threading.Thread(
            target=self._http.serve_forever,
            kwargs={"poll_interval": 0.2},
            name="sharing",
            daemon=True,
        ).start()
        log.info("sharing: switched on%s", " (this computer only)" if self.loopback else "")

    def stop(self) -> None:
        """Stop listening, at once: a file on its way to a phone is cut off too, and a
        computer kept awake for a syncing device may sleep again. A film being copied into
        the Movies folder stops there and takes what it had copied away with it (2026-12-24);
        what a device sent of it stays, for the next try."""
        with self._lock:
            listener, self._http = self._http, None
            self._code = None
            self._end_setup()
            self._saving = None
            awake = self._awake
        self._off.set()
        with _watching_changed:
            _watching_changed.notify_all()  # a request waiting for a change stops waiting
        if awake is not None:
            awake.join(timeout=10)
        if listener is None:
            return
        listener.shutdown()
        listener.server_close()
        until = time.monotonic() + KEEP_STOP_S
        for worker in list(self._keeps):
            worker.join(max(0.0, until - time.monotonic()))
        log.info("sharing: switched off")

    def status(self) -> dict[str, Any]:
        with self._lock:
            now = self._clock()
            # A code a device has just sent is showing still, till its pairing is saved.
            older, new = self._saving == SAVING_OLDER, self._saving == SAVING_NEW
            left = self._code_until - now if self._code or older else 0.0
            setting_up = self._setup_until - now if self._setup_code or new else 0.0
            used = dict(self._code_used) if self._code_used else None
        on = self.listening
        return {
            "on": on,
            "port": self.port,
            "address": (LOOPBACK_HOST if self.loopback else own_address()) if on else None,
            "name": self.info["name"],
            "service": SERVICE_TYPE,
            "devices": devices(),
            "pairing": left > 0,
            "pairing_seconds_left": max(0, round(left)),
            "setting_up": setting_up > 0,
            "setting_up_seconds_left": max(0, round(setting_up)),
            "code_used": used,
            "films": self.films,
            "awake": self.awake,
        }

    # -- pairing --

    def new_code(self) -> dict[str, Any]:
        """A fresh six-digit code for pairing one device only: an older app's, which has a
        button for it (until 2026-12-24). Only `pair` takes it. One before it stops working."""
        if not self.listening:
            raise UserError("Switch sharing on first, then pair a device.")
        with self._lock:
            self._code_used = self._saving = None
            self._code = f"{secrets.randbelow(1_000_000):06d}"
            self._code_until = self._clock() + CODE_LIFE_S
            return {"code": self._code, "seconds": CODE_LIFE_S}

    def stop_pairing(self) -> None:
        """The code is taken off the screen: it no longer works, for pairing or for setting
        up, and nor does a set-up pass not yet used up (2026-11-06)."""
        with self._lock:
            self._code = None
            self._end_setup()
            self._saving = None

    def new_setup_code(self, profiles: list[tuple[str, dict[str, Any]]]) -> dict[str, Any]:
        """A fresh six-digit code for the computer's screen, and the app's profiles
        (`setup_profiles`). It's the one code for every device (2026-12-24): `setup` takes it,
        for a video app with every profile, and so does `pair`, for one device with the
        profile that's open. One before it stops working."""
        if not self.listening:
            raise UserError("Switch sharing on first, then add a device.")
        with self._lock:
            self._code_used = self._saving = None
            self._setup_code = f"{secrets.randbelow(1_000_000):06d}"
            self._setup_until = self._clock() + CODE_LIFE_S
            self._setup_profiles = list(profiles)
            return {"code": self._setup_code, "seconds": CODE_LIFE_S}

    def being_kept(self) -> list[str]:
        """The uploads that are all here and being copied into the Movies folder this moment."""
        with self._lock:
            return list(self._keeping)

    def leave_out(self, profile: str) -> list[str]:
        """A profile that was removed isn't one a set-up under way can pair with any more.
        Returns the uploads being worked on this moment, not to be cleared."""
        with self._lock:
            self._setup_profiles = [one for one in self._setup_profiles if one[0] != profile]
            self._pass_left = {
                told: whose for told, whose in self._pass_left.items() if whose != profile
            }
            return list(self._uploading)

    def _end_setup(self) -> None:
        """No code of `new_setup_code`'s showing, and no pass working. Called holding `_lock`."""
        self._setup_code, self._setup_profiles = None, []
        self._pass, self._pass_left = None, {}

    def _wrong_try(self, now: float) -> None:
        """A wrong code, however it was sent, or a wrong pass. Called holding `_lock`."""
        self._wrong += 1
        if self._wrong >= WRONG_TRIES:
            self._wrong = 0
            self._locked_until = now + LOCK_S

    def _wrong_code(self, now: float, *showing: str | None) -> tuple[int, dict[str, str]]:
        """What a device that sent a wrong code is told, and the try counted. `showing` are
        the codes it could have been. Called holding `_lock`."""
        self._wrong_try(now)
        if not any(showing):  # none was made, or it was used, taken away or has run out
            return 403, refusal(
                "wrong_code",
                "That code doesn't work now. Choose Add a Device on the computer, then type the "
                "code it shows.",
            )
        return 403, refusal("wrong_code", "That code isn't the one on the computer's screen.")

    def setup(self, code: str, device: object) -> tuple[int, dict[str, Any]]:
        """A video app has sent the code, to be set up with every profile (2026-11-06): (the
        HTTP status, the answer's body). Right, it's told every profile the app gave with the
        code, the add-ons, and a pass for pairing each profile once; nothing is paired yet.
        The code is used up by it, for `pair` too."""
        kind = _device_kind(device)
        with self._lock:
            now = self._clock()
            if now < self._locked_until:
                return 429, refusal(
                    "too_many_tries", "Too many wrong codes. Wait a minute, then try again."
                )
            showing = self._setup_code if now < self._setup_until else None
            if not _same_code(code, showing):
                return self._wrong_code(now, showing)
            self._wrong = 0
            profiles = self._setup_profiles
            self._setup_code, self._setup_profiles = None, []  # a code works once
            self._code_used = {"how": USED_TO_SET_UP, "device": kind}
            self._pass = secrets.token_urlsafe(32)
            self._pass_until = now + SETUP_PASS_S
            self._pass_left = {told["profile"]: profile_id for profile_id, told in profiles}
            given = self._pass
        log.info("sharing: a device is being set up (%s, %d profiles)", kind, len(profiles))
        self._tell()
        return 200, {
            "format": FORMAT,
            "setup": given,
            "seconds": SETUP_PASS_S,
            "profiles": [dict(told) for _, told in profiles],
            "plugins": setup_plugins(),
        }

    def pair_by_pass(
        self,
        given: str,
        profile: object,
        device: object,
        *,
        header: str | None = None,
        its_id: object = None,
    ) -> tuple[int, dict[str, Any]]:
        """One account of a device being set up pairs with its profile, by the pass
        (2026-11-06): as `pair`, but with that profile, whichever is open."""
        wrong = refusal(
            "wrong_code",
            "That set-up has run out, or this account was set up already. Start again: "
            "choose Add a Device on the computer.",
        )
        with self._lock:
            now = self._clock()
            if now < self._locked_until:
                return 429, refusal(
                    "too_many_tries", "Too many wrong codes. Wait a minute, then try again."
                )
            working = self._pass if self._pass and now < self._pass_until else None
            if working is None or not hmac.compare_digest(given.encode(), working.encode()):
                self._wrong_try(now)
                return 403, wrong
            profile_id = self._pass_left.pop(profile, None) if isinstance(profile, str) else None
            if profile_id is None:
                self._wrong_try(now)
                return 403, wrong
            self._wrong = 0
        kind = _device_kind(device)
        try:
            key, again = _add_device(kind, header=header, its_id=its_id, profile=profile_id)
        except ProfileRemovedError:  # this very moment
            return 403, wrong
        except (MusicOrgError, OSError):  # nothing was paired: it may be asked for again
            with self._lock:
                if self._pass == given and isinstance(profile, str):
                    self._pass_left.setdefault(profile, profile_id)
            raise
        log.info("sharing: a device was paired by a set-up%s (%s)", " again" if again else "", kind)
        self._tell()
        return 200, {"key": key}

    def pair(
        self, code: str, device: object, *, header: str | None = None, its_id: object = None
    ) -> tuple[int, dict[str, Any]]:
        """A device has sent the code, to be paired with the profile that's open: (the HTTP
        status, the answer's body). `header` and `its_id` are how a device paired before is
        known again (`_add_device`): they're looked at only once the code is right. The code
        is used up by it, for `setup` too; a set-up already begun with another goes on."""
        kind = _device_kind(device)
        with self._lock:
            now = self._clock()
            if now < self._locked_until:
                return 429, refusal(
                    "too_many_tries", "Too many wrong codes. Wait a minute, then try again."
                )
            showing = self._setup_code if now < self._setup_until else None
            older = self._code if now < self._code_until else None  # an older app's
            profiles = self._setup_profiles
            by_older = not _same_code(code, showing)
            if not by_older:
                self._setup_code, self._setup_profiles = None, []  # a code works once
            elif _same_code(code, older):
                self._code = None
            else:
                return self._wrong_code(now, showing, older)
            self._wrong = 0
            self._saving = saving = SAVING_OLDER if by_older else SAVING_NEW
        try:
            key, again = _add_device(kind, header=header, its_id=its_id)
        except (MusicOrgError, OSError):
            # Nothing was paired (a full disk), so the code still works, unless it has been
            # taken back or there's a newer one: it was used up, and Settings said the
            # device was paired (2026-12-28).
            with self._lock:
                if self._saving == saving:
                    self._saving = None
                    if by_older:
                        self._code = older
                    else:
                        self._setup_code, self._setup_profiles = showing, profiles
            raise
        with self._lock:
            if self._saving == saving:
                self._saving = None
                self._code_used = {"how": USED_TO_PAIR, "device": kind}
        log.info("sharing: a device was paired%s (%s)", " again" if again else "", kind)
        self._tell()
        return 200, {"key": key}

    # -- the list and its files --

    def adult_allowed(self) -> bool:
        """Whether films for adults may be named to a phone that asks for them: while
        the films switch is on and the profile open in the app isn't a child's."""
        return self.films and not self._child()

    def make_list(self, *, adult: bool = False, device: str | None = None) -> dict[str, Any]:
        """The list of everything, made now. The files it names are remembered, to be
        given out when they're asked for.

        `adult`: the phone asked for the films in the Movies folder's 18+ folder too
        (`?adult=1`, 2026-10-17). They're named only when `adult_allowed`, and their
        files are remembered for `device` alone; a list made without them forgets that
        device's, so it can fetch none of them until it asks again."""
        adult = adult and self.adult_allowed()
        found, files = the_list(
            self.lib, self.info, self._remembered,
            films=config.media_folders() if self.films else None, adult=adult,
            kept_before=self._kept_before,
        )  # fmt: skip
        theirs = {file_id: one for file_id, one in files.items() if one.adult}
        with self._lock:
            self._files = {file_id: one for file_id, one in files.items() if not one.adult}
            self._built_at = self._clock()
            if device is not None:
                if theirs:
                    self._adult_files[device] = theirs
                else:
                    self._adult_files.pop(device, None)
        return found

    def file(self, file_id: str, device: str | None = None) -> SharedFile | None:
        """The file a list named by this id, or None. Only a file the list names is
        ever given out: no path comes from a phone. A film for adults only to `device`,
        when the last list it was given named it, and while it may still have them."""
        with self._lock:
            found = self._files.get(file_id)
            if found is None and device is not None:
                found = self._adult_files.get(device, {}).get(file_id)
            stale = self._built_at is None or self._clock() - self._built_at > REBUILD_LEAST_S
        if found is not None and found.adult and not self.adult_allowed():
            return None  # the films switch went off, or a child's profile is open now
        if found is None and stale:
            # The phone's list may be newer than the one remembered here (the engine
            # has started again since), so the list is made again, but not every time.
            # (Without the films for adults: those are named only when a phone asks.)
            self.make_list()
            with self._lock:
                found = self._files.get(file_id)
        return found

    def synced(self, device: dict[str, Any]) -> None:
        _mark_synced(device["id"])
        self._tell()

    # -- what was done on a device --

    @property
    def accepts(self) -> list[str]:
        """What this share takes from a device besides its requests, as `hello` says it.
        Changes are taken only by an engine that holds the library's lock, as the one
        the app starts always does: nothing else may write the library's records. A
        device's watching (`watching`) is taken by any share, and films (`films`) while
        the films switch is on: neither is the library's (2026-10-16). A device saying it
        has forgotten the library is taken by any share: that changes the list of paired
        devices, not the library."""
        films = (FILMS, DEVICE_FILMS) if self.films else ()
        writes = ACCEPTS if self.lib.writable else ()
        return [*writes, WATCHING, WATCHING_WAIT, *films, SETUP, PLUGINS, FORGET]

    def start_waiting(self) -> bool:
        """A request will wait for its profile's watching to change: False when
        `MOST_WAITING` are waiting already (it's answered at once instead)."""
        with self._lock:
            if self._waiting >= MOST_WAITING:
                return False
            self._waiting += 1
            return True

    def stop_waiting(self) -> None:
        with self._lock:
            self._waiting = max(self._waiting - 1, 0)

    def forgotten_by(self, device: dict[str, Any], profile: str | None = None) -> None:
        """A paired device says it has forgotten this library: it's unpaired, as the
        owner's Remove in the app does, and the app is told so its list is right. A
        device of another profile's is unpaired from that profile (2026-10-16)."""
        try:
            forget(device["id"], profile=profile)
        except NotFoundError:
            pass  # the owner removed it this very moment: it's gone either way
        log.info("sharing: that device said it had forgotten this library")
        self._tell()

    def take(self, sent: list[Any]) -> list[str]:
        """A paired device's changes (`take_changes`): the ids of the ones dealt with.
        The app is told when any of them changed something: a playlist, a heart, a play
        count or a song's listening time. The log says how many of each, and no more."""
        dealt_with, done = take_changes(self.lib, sent)
        if any(done.values()):
            listened = round(done["seconds"])
            log.info(
                "sharing: a device's changes were taken (playlists made: %d, songs put in "
                "playlists: %d, listening: %d min %d s, hearts changed: %d, plays counted: %d, "
                "songs taken out of playlists: %d, playlists renamed: %d, put in a new "
                "order: %d, deleted: %d)",
                done["playlists"], done["songs"], listened // 60, listened % 60,
                done["hearts"], done["plays"], done["removed"], done["renamed"],
                done["ordered"], done["deleted"],
            )  # fmt: skip
            if self._took is not None:
                self._took()
        return dealt_with

    # -- what's watched, and films, for a video app (2026-10-16) --

    def watching_for(self, owner: tuple[str, dict[str, Any]]) -> dict[str, Any] | None:
        """The watching of a device's profile, as the app last gave it, or None. Asking
        for it is a sync: the device's line in the app's list says when it last did."""
        profile, device = owner
        found = given_watching(profile)
        if found is not None:
            _mark_synced(device["id"], profile)
            self._tell()
        return found

    def take_watching(self, owner: tuple[str, dict[str, Any]], sent: object) -> None:
        """A device's own watching (all of it): checked, kept for the app until it takes
        it, and the app told. WatchingError when it can't be taken (nothing is kept)."""
        profile, device = owner
        checked = check_watching(sent)
        if keep_sent(profile, device, checked) is None:
            log.debug("sharing: a device sent what was watched on it, the same as last time")
            return
        log.info("sharing: a device sent what was watched on it (%d on its Watchlist, "
                 "%d watched, %d places got to)", len(checked["watchlist"]),
                 len(checked["watched"]), len(checked["progress"]))  # fmt: skip
        if self._watched is not None:
            self._watched(profile)

    def take_device_films(
        self, owner: tuple[str, dict[str, Any]], asked: object
    ) -> tuple[int, dict[str, Any]]:
        """A device says which films it has downloaded (`POST /sync/v1/device-films`):
        (the HTTP status, the answer's body), the answer saying which of them the owner
        asked for, under this account or another of the same device. Its list replaces
        the one it said before; one asked for that has arrived, or that it no longer has,
        isn't asked for any more. WatchingError when the list can't be taken."""
        if not self.films:
            return 403, refusal("not_shared", NOT_SHARED)
        films = check_device_films(asked)
        profile, device = owner
        movies = config.media_folders()["movies"]
        with _device_films_lock:
            config.not_removed(profile)
            kept = config.load_device_films()
            by_id = {film["id"]: film for film in films}
            # Asked for under any account of this device (each account is paired on its own,
            # and only the one open there says its films): the one saying now sends it.
            its = [entry for entry in kept if _of_this_device(entry, owner)]
            asked: list[str] = []
            for entry in its:
                asked += [w for w in entry.get("wanted") or [] if w not in asked]
            arrived = {w for w in asked if w in by_id and _film_here(by_id[w], movies)}
            wanted = [w for w in asked if w in by_id and w not in arrived]
            # One that's here now isn't asked for under any of its accounts: left asked for
            # under another, it came back once the owner deleted it (2026-12-23).
            settled = False
            for entry in its:
                if not _same_device(entry, profile, device["id"]):
                    left = [w for w in entry.get("wanted") or [] if w not in arrived]
                    settled = settled or left != (entry.get("wanted") or [])
                    entry["wanted"] = left
            entry = {"device": device["id"], "profile": profile, "kind": device["device"],
                     "at": _now(), "films": films, "wanted": wanted}  # fmt: skip
            before = next((e for e in kept if _same_device(e, profile, device["id"])), None)
            # The app takes the list said last by any account of a device as what it has
            # now, by `at`: a list that's the same as before is written again only when
            # another account of the device has said one since.
            others = [e.get("at") or "" for e in kept if e.get("kind") == device["device"]
                      and not _same_device(e, profile, device["id"])]  # fmt: skip
            same = (
                before is not None
                and all(before.get(f) == entry[f] for f in ("kind", "films", "wanted"))
                and (before.get("at") or "") >= max(others, default="")
            )
            if settled or not same:  # (2026-12-23: the same list was written at every sync)
                kept = [e for e in kept if not _same_device(e, profile, device["id"])]
                config.save_device_films([*kept, entry])
        said = (device["device"], films, wanted)
        _routine_line(owner, "films said", said, "sharing: a device said which films it has (%d)",
                      len(films))  # fmt: skip
        self._tell()
        return 200, {"format": FORMAT, "wanted": wanted}

    def films_list(self) -> dict[str, Any]:
        """The films and episodes in the Movies folder, as the list's `movies` names them,
        without the videos folder's. The files it names are remembered, to be given out
        to a device of any profile when they're asked for."""
        # A folder that can't be looked in just now isn't an empty one (2026-12-28).
        if config.on_disk_away(config.media_folders()["movies"]):
            raise UserError(FILMS_AWAY)
        # Never the videos folder's, and never a film for adults (2026-10-17): the 18+
        # folder is for a phone player that asks for it, not for a video app.
        found = [
            (entry, main) for entry, main in kept_media(config.media_folders(), FILM_TYPES)
            if entry["kind"] != "video" and not main.adult
        ]  # fmt: skip
        # The title each one is, where the app has said (2026-12-23: `set_film_titles`).
        with _film_titles_lock:
            titles = _film_titles
        for entry, main in found:
            item = titles.get(_title_key(main.path)) if titles else None
            if item is not None:
                entry["item"] = item
        movies = [entry for entry, _ in found]
        with self._lock:
            self._film_files = {main.id: main for _, main in found}
            self._films_built_at = self._clock()
        # Where each one is, remembered: one that goes isn't taken back from a device.
        top = config.media_folders()["movies"]
        places = [_place_of(main.path, top) for _, main in found]
        with _device_films_lock:
            _note_places(place for place in places if place is not None)
        body = json.dumps(movies, sort_keys=True, ensure_ascii=False)
        revision = hashlib.sha256(body.encode("utf-8", "surrogatepass")).hexdigest()[:16]
        return {"format": FORMAT, "revision": revision, "movies": movies}

    def film_file(self, file_id: str, *, rebuild: bool = True) -> SharedFile | None:
        """The film the films list named by this id, or None. As with `file`, only a file
        a list names is ever given out, and a list newer than the one remembered here is
        made again, but not every time."""
        with self._lock:
            found = self._film_files.get(file_id)
            built = self._films_built_at
        stale = built is None or self._clock() - built > REBUILD_LEAST_S
        if found is None and rebuild and stale:
            self.films_list()
            with self._lock:
                found = self._film_files.get(file_id)
        return found

    def start_upload(
        self, owner: tuple[str, dict[str, Any]], asked: object
    ) -> tuple[int, dict[str, Any]]:
        """A device will send a film of its own (`POST /sync/v1/uploads`): (the HTTP
        status, the answer's body). WatchingError (400) when what it says of the film
        can't be taken."""
        if not self.films:
            return 403, refusal("not_shared", NOT_SHARED)
        about = _upload_details(asked)
        movies = config.media_folders()["movies"]
        folder, name = naming.kept_place(
            about["kind"], about["title"], year=about["year"], show=about["show"],
            season=about["season"], episode=about["episode"], root=movies,
        )  # fmt: skip
        if not name:
            raise WatchingError(400, "That title can't be made into a file's name.")
        if config.on_disk_away(movies):
            return 500, refusal("unavailable", FILMS_AWAY)
        profile, device = owner
        cache = config.app_dirs().cache
        uploads = cache / fileops.UPLOADS_DIR
        # The same film from the same device is the same upload, so a retry carries on, under
        # whichever of its accounts is open on it now (`_note_of`).
        place = (folder, name, about["type"], about["size"])
        upload_id = _upload_id(profile, device["id"], *place)
        begun = _note_of(_notes(uploads), upload_id, device["device"], place)
        if begun is not None:
            upload_id = begun["upload"]
        with self._lock:
            working = upload_id in self._uploading
            if not working:
                self._uploading.add(upload_id)
            others = self._in_use()
        if working:  # a part of it is arriving this moment: say how much is here
            have = _arrived(uploads, upload_id, _read_note(uploads, upload_id))
            return 200, {"upload": upload_id, "have": have, "already": False}
        try:
            sweep_uploads(cache, skip=others)
            note = _read_note(uploads, upload_id)
            here = _named_already(movies.joinpath(*folder), name)
            if here:
                with _device_films_lock:
                    _note_places([(folder, name)])
            elif _not_wanted_back((folder, name), owner, movies):
                here = True
                log.info("sharing: a film a device has was deleted or moved on this computer, "
                         "so it isn't taken again")  # fmt: skip
            if here:
                # Nothing more is sent; what had arrived of it isn't needed.
                if note is not None:
                    self._forget_upload(upload_id)
                return 200, {"upload": upload_id, "have": 0, "already": True}
            if config.is_read_only(movies):  # (one that's there already needs nothing written)
                return 500, refusal("unavailable", FILMS_READ_ONLY)
            have = _arrived(uploads, upload_id, note)
            if note is not None and have == note["size"]:
                # All of it arrived before, and it couldn't be kept then: try again now.
                why = self._keep_upload(note)
                self._tell()
                if why is not None:
                    return 500, refusal("unavailable", why)
                return 200, {"upload": upload_id, "have": 0, "already": True}
            if not tools.room_for(about["size"] - have, about["size"], cache, movies):
                named = _said_of(about)
                return 500, refusal(
                    "unavailable",
                    f"There isn't room on the computer for {named} just now. Make some room on "
                    "it, then try again.",
                )
            note = {"upload": upload_id, "profile": profile, "device": device["id"],
                    "sent_by": device["device"], "kind": about["kind"],
                    "folder": list(folder), "name": name,
                    "type": about["type"], "size": about["size"], "have": have,
                    "at": _now()}  # fmt: skip
            config.ensure_app_dir(cache)
            fileops.make_cached_folder(uploads, cache=cache)
            fileops.write_upload_note(uploads / f"{upload_id}.json", json.dumps(note), cache=cache)
        finally:
            with self._lock:
                self._uploading.discard(upload_id)
        if have == 0:
            log.info("sharing: a device is sending a film (%d MB)", about["size"] // 1_000_000)
        return 200, {"upload": upload_id, "have": have, "already": False}

    def upload_part(
        self,
        owner: tuple[str, dict[str, Any]],
        upload_id: str,
        content_range: str | None,
        length: int,
        source: Any,
    ) -> tuple[int, dict[str, Any], bool]:
        """The next part of a film a device is sending (`PUT /sync/v1/uploads/<id>`):
        (the HTTP status, the answer's body, whether the part's bytes were read). With
        the last part the film is kept in the Movies folder before the answer."""
        if not self.films:
            return 403, refusal("not_shared", NOT_SHARED), False
        gone = refusal(
            "not_found", "The computer has no such film arriving. Start sending it again."
        )
        if not _UPLOAD_ID.fullmatch(upload_id):
            return 404, gone, False
        cache = config.app_dirs().cache
        uploads = cache / fileops.UPLOADS_DIR
        with self._lock:
            working = upload_id in self._uploading
            if not working:
                self._uploading.add(upload_id)
        if working:  # another part of it is arriving this moment
            have = _arrived(uploads, upload_id, _read_note(uploads, upload_id))
            return 409, {**self._elsewhere(), "have": have}, False
        try:
            profile, device = owner
            note = _read_note(uploads, upload_id)
            if note is None or not (
                (note["profile"], note["device"]) == (profile, device["id"])
                or note.get("sent_by") == device["device"]  # another account's of it
            ):
                return 404, gone, False  # another device's is as good as none
            found = _CONTENT_RANGE.fullmatch((content_range or "").strip())
            if found is None:
                return 400, refusal("bad_request", "A part needs its Content-Range."), False
            first, last, size = int(found["first"]), int(found["last"]), int(found["size"])
            if size != note["size"] or not first <= last < size or length != last - first + 1:
                return 400, refusal(
                    "bad_request", "That part doesn't fit the film the computer was told of."
                ), False  # fmt: skip
            if length > MOST_PART:
                return 413, refusal(
                    "bad_request", "That's more than the computer takes at once: 256 MB at most."
                ), False  # fmt: skip
            have = _arrived(uploads, upload_id, note)
            if first != have:
                return 409, {**self._elsewhere(), "have": have}, False
            written = fileops.write_upload_part(
                uploads / f"{upload_id}.part", first, source, length, cache=cache,
                going_on=self._still_on,
            )  # fmt: skip
            note["have"], note["at"] = first + written, _now()
            fileops.write_upload_note(uploads / f"{upload_id}.json", json.dumps(note), cache=cache)
            if written < length:  # cut off: what arrived is kept, for the device to carry on
                return 400, {**refusal(
                    "bad_request", "Only part of that part arrived. Carry on from what has."
                ), "have": note["have"]}, True  # fmt: skip
            if note["have"] < note["size"]:
                self._tell_of_a_part()
                return 200, {"have": note["have"]}, True
            why = self._keep_upload(note)
            self._tell()  # it's in the Movies folder now, or it couldn't be put there
            if why is not None:
                return 500, {**refusal("unavailable", why), "have": note["have"]}, True
            return 200, {"have": note["have"], "kept": True}, True
        finally:
            with self._lock:
                self._uploading.discard(upload_id)

    def _tell_of_a_part(self) -> None:
        """The app hears that more of a film has arrived, every few seconds at most: until
        2026-12-29 it heard nothing after the first moment, and a film asked for with Get It
        stood at "Waiting" until its page was opened again."""
        now = self._clock()
        with self._lock:
            if self._told_part_at is not None and now - self._told_part_at < TELL_PARTS_S:
                return
            self._told_part_at = now
        self._tell()

    def _keep_upload(self, note: dict[str, Any]) -> str | None:
        """Copy a film that has all arrived into the Movies folder, under the name it was
        sent with (as `torrent.keep` names a film), never over a file that's there, and
        let go of what arrived. None when it's kept; otherwise why not, in words a
        device can show (what arrived is kept, for another try)."""
        cache = config.app_dirs().cache
        part = cache / fileops.UPLOADS_DIR / f"{note['upload']}.part"
        movies = config.media_folders()["movies"]
        outcome: list[str | None] = []

        def keep() -> None:
            folder = movies.joinpath(*note["folder"])
            place = (folder, note["name"].casefold())
            try:
                with self._keep_lock:
                    # The same film may have come from another device while this one was
                    # arriving (2026-12-24: it was kept twice). A file of its name that no
                    # device sent isn't taken for it: this one goes beside it.
                    if place not in self._sent_here or not _named_already(folder, note["name"]):
                        fileops.keep_media(
                            part, folder, f"{note['name']}.{note['type']}",
                            cache=cache, allowed=[movies], forbidden=[self.lib.root],
                            should_stop=lambda: not self.listening,
                        )  # fmt: skip
                    self._sent_here.add(place)
            except (MusicOrgError, ValueError, OSError) as exc:
                log.warning("sharing: a film sent from a device couldn't be kept: %s",
                            getattr(exc, "message", None) or exc)  # fmt: skip
                outcome.append(_why_not_kept(exc))
                return
            outcome.append(None)

        # Copying a big film takes a while: the device is syncing all that time.
        worker = threading.Thread(target=keep, name="sharing-keep", daemon=True)
        self._keeps = [one for one in self._keeps if one.is_alive()] + [worker]
        with self._lock:
            self._keeping.add(note["upload"])
        try:
            worker.start()
            while worker.is_alive():
                worker.join(KEEP_CHECK_S)
                self.busy()
        finally:
            with self._lock:
                self._keeping.discard(note["upload"])
        why = outcome[0] if outcome else _why_not_kept(RuntimeError())
        if why is None:
            self._forget_upload(note["upload"])
            log.info("sharing: a film sent from a device was kept in the Movies folder")
            try:
                _film_arrived((tuple(note["folder"]), note["name"]), movies)
            except MusicOrgError as exc:  # it's kept all the same
                log.warning("sharing: a film that arrived is still asked for: %s", exc.message)
        return why

    @staticmethod
    def _forget_upload(upload_id: str) -> None:
        _forget_arrived(upload_id, config.app_dirs().cache)

    def sweep(self) -> int:
        """What has arrived of films devices stopped sending two days ago goes (`sweep_uploads`);
        those arriving now stay."""
        with self._lock:
            others = self._in_use()
        return sweep_uploads(config.app_dirs().cache, skip=others)

    def _in_use(self) -> list[str]:
        """The files of the uploads being worked on (called holding `_lock`)."""
        return [f"{one}{ending}" for one in self._uploading for ending in (".part", ".json")]

    def _still_on(self, written: int) -> bool:
        """While a part arrives: the device is syncing, and carries on unless sharing has
        been switched off."""
        self.busy()
        return self.listening

    @staticmethod
    def _elsewhere() -> dict[str, str]:
        return refusal("wrong_place", "That part doesn't start where what has arrived ends.")

    # -- awake while a device syncs --

    def busy(self) -> None:
        """A paired device is syncing: it asked for the list or a file, or is being sent
        one, or sent its changes. The computer is kept from going to sleep until the
        device has asked for nothing for `AWAKE_QUIET_S` (the screen may still turn
        off), as it is while the queue downloads (`tools.keep_awake`). Only a paired
        device's requests count: nobody else can keep the computer awake. Switching
        sharing off lets it sleep at once, and so does the owner's switch for this
        (`awake`), which also stops it being kept awake at all."""
        with self._lock:
            if self._http is None or not self.awake:
                return
            self._awake_until = self._clock() + AWAKE_QUIET_S
            if self._awake is None:
                self._awake = threading.Thread(
                    target=self._stay_awake, name="sharing-awake", daemon=True
                )
                self._awake.start()

    def _stay_awake(self) -> None:
        """Holds the computer awake, from one thread from start to end (Windows ties
        it to the thread that asked), until the device has gone quiet or sharing is
        switched off."""
        log.info("sharing: a device is syncing, so the computer is kept awake")
        with tools.keep_awake():
            while True:
                with self._lock:
                    left = self._awake_until - self._clock()
                    if left <= 0 or self._http is None or not self.awake:
                        self._awake = None
                        break
                self._off.wait(min(left, AWAKE_CHECK_S))
        log.info("sharing: the computer is no longer kept awake for a device")

    def turned_away(self) -> None:
        """A caller from outside the home network was dropped. Said in the log, without
        its address, and not for every one of a run of them."""
        with self._lock:
            now = self._clock()
            recent = self._turned_away_at is not None and now - self._turned_away_at < QUIET_S
            if not recent:
                self._turned_away_at = now
        if not recent:
            log.warning("sharing: turned away a caller that isn't on the home network")

    def _tell(self) -> None:
        if self._changed is not None:
            self._changed()


def _for_any_profile(path: str) -> bool:
    """Whether a device paired with another profile may ask for this (2026-10-16): its
    profile's watching, the films, a film's file (`do_GET` checks it's a film's), the
    computer's TMDB key (2026-11-05), and its plugins (2026-11-06)."""
    anyones = (PREFIX + "watching", PREFIX + "films", PREFIX + "tmdb", PREFIX + "plugins")
    return path in anyones or path.startswith(PREFIX + "files/")


def _listen(share: Share, host: str, port: int) -> _Listener:
    for _ in range(PORT_TRIES if port else 1):
        try:
            return _Listener((host, port), share)
        except OSError:
            time.sleep(PORT_WAIT_S)
    try:
        return _Listener((host, 0), share)  # any free port
    except OSError as exc:
        raise UserError(
            "Sharing couldn't be switched on: this computer wouldn't open a port for it "
            f"({exc.strerror or 'no reason given'})."
        ) from None


class _Listener(ThreadingHTTPServer):
    daemon_threads = True
    # On Windows "reuse" would let a second program listen on the same port.
    allow_reuse_address = os.name != "nt"

    def __init__(self, address: tuple[str, int], share: Share) -> None:
        super().__init__(address, _Handler)
        self.share = share

    def server_bind(self) -> None:
        """Without looking up this computer's name, which the server's own class does and
        nothing here uses (2026-12-24): at home that asks the network, for as long as nobody
        answers, and everything else the app asked waited behind the switch."""
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "", self.server_address[1]

    def verify_request(self, request: Any, client_address: Any) -> bool:
        """Only a caller at home is answered. Anyone else is dropped without a word."""
        if at_home(str(client_address[0])):
            return True
        self.share.turned_away()
        return False

    def handle_error(self, request: Any, client_address: Any) -> None:
        """Into the log, without the caller's address. A phone dropping a connection
        (it went to sleep, or left the Wi-Fi) is normal."""
        import sys

        exc = sys.exc_info()[1]
        if isinstance(exc, ConnectionError | TimeoutError):
            log.debug("sharing: a device dropped the connection")
        else:
            log.warning("sharing: a request failed", exc_info=True, extra={"console": False})


class _Handler(BaseHTTPRequestHandler):
    server: _Listener
    server_version = "HomeMusicSync/1"
    sys_version = ""  # nothing about this computer's software
    timeout = REQUEST_WAIT_S

    def log_message(self, format: str, *args: Any) -> None:
        # The path and the status only: never the caller's address or a header.
        log.debug("sharing: %s %s", self.command, args[1] if len(args) > 1 else "")

    def send_error(self, code: int, message: str | None = None, explain: str | None = None) -> None:
        """Every answer is JSON, a request that couldn't be read included."""
        self.close_connection = True
        self._answer(code, refusal("bad_request", "The computer didn't understand that request."))

    # -- routing --

    def do_GET(self) -> None:
        share = self.server.share
        asked = urlsplit(self.path)
        path = asked.path
        if not self._welcome():
            return
        header = self.headers.get("Authorization")
        if path == PREFIX + "hello":
            paired = _device_with(header) is not None
            known = paired or _any_device_with(header) is not None
            self._answer(200, {"format": FORMAT, "library": dict(share.info), "paired": paired,
                               "known": known, "accepts": share.accepts})  # fmt: skip
            return
        if not path.startswith(PREFIX):
            self._answer(404, refusal("not_found", "There's nothing at that address."))
            return
        # A device of the profile whose library is shared may ask for anything; one of
        # another profile's only for what a video app asks for (2026-10-16).
        device = _device_with(header)
        owner = (
            (config.current_profile(), device) if device is not None else _any_device_with(header)
        )
        if owner is None or (device is None and not _for_any_profile(path)):
            self._answer(401, refusal("not_paired", "This device isn't paired with the computer."))
            return
        query = parse_qs(asked.query) if path == PREFIX + "watching" else {}
        after = query.get(WAIT_QUERY)
        if after:
            # Waiting for a change isn't syncing: it doesn't keep the computer awake.
            self._watching_waited(owner, after[0])
            return
        share.busy()  # a paired device is syncing: the computer stays awake for it
        if path == PREFIX + "watching":
            self._watching_given(owner, unless=(query.get(UNLESS_QUERY) or [None])[0])
            return
        if path == PREFIX + "films":
            self._films(owner)
            return
        if path == PREFIX + "plugins":
            given = plugins_now(owner[0])
            _routine_line(owner, "plugins", given, "sharing: a device asked for the plugins (%d)",
                          len(given["plugins"]))  # fmt: skip
            self._answer(200, given)
            return
        if path == PREFIX + "tmdb":
            key = tmdb.for_devices()
            said = "given" if key else "none saved"
            _routine_line(owner, "tmdb", said, "sharing: a device asked for the TMDB key (%s)",
                          said)  # fmt: skip
            self._answer(200, {"key": key})
            return
        if path == PREFIX + "library" and device is not None:  # this profile's devices only
            # The films for adults only when asked for, exactly so (2026-10-17).
            adult = parse_qs(asked.query).get(ADULT_QUERY) == ["1"]
            try:
                found = share.make_list(adult=adult, device=device["id"])
            except (MusicOrgError, OSError) as exc:
                log.warning("sharing: the list couldn't be made: %s", exc)
                self._answer(500, refusal(
                    "unavailable", "The computer couldn't read its library just now. Try again."
                ))  # fmt: skip
                return
            share.synced(device)
            log.info("sharing: a device was given the list (%d songs, %d videos, %d films)",
                     len(found["tracks"]), len(found["videos"]), len(found["movies"]))  # fmt: skip
            self._answer(200, found)
            return
        if path.startswith(PREFIX + "files/"):
            file_id = unquote(path[len(PREFIX + "files/") :])
            try:
                # A film the films list named, for a device of any profile; anything the
                # list of everything named, for one of this profile's only.
                shared = share.film_file(file_id, rebuild=False) if share.films else None
                if shared is None and device is not None:
                    shared = share.file(file_id, device["id"])
                if shared is None and share.films:
                    shared = share.film_file(file_id)
                away = None
                if shared is not None and config.on_disk_away(shared.path):
                    away = _whats_away(shared.path, share.lib)
            except (MusicOrgError, OSError) as exc:
                # The list couldn't be made, so nothing is known of the file (2026-12-30).
                log.warning("sharing: a file asked for couldn't be looked for: %s", exc)
                shared, away = None, "The computer couldn't read its library just now. Try again."
                if _is_films_away(exc):
                    away = FILMS_AWAY
            if away:  # not gone: a video app deletes what it has of a film that is (2026-12-28)
                self._answer(500, refusal("unavailable", away))
                return
            if shared is None or not self._send(shared):
                self._answer(
                    404, refusal("not_found", "The computer doesn't have that file any more.")
                )
            return
        self._answer(404, refusal("not_found", "There's nothing at that address."))

    def do_POST(self) -> None:
        if not self._welcome():
            return
        path = urlsplit(self.path).path
        if path == PREFIX + "changes":
            self._changes()
            return
        if path == PREFIX + "forget":
            self._forget()
            return
        if path == PREFIX + "watching":
            self._watching_sent()
            return
        if path == PREFIX + "uploads":
            self._upload_start()
            return
        if path == PREFIX + "device-films":
            self._device_films()
            return
        if path not in (PREFIX + "pair", PREFIX + "setup"):
            self._answer(404, refusal("not_found", "There's nothing at that address."))
            return
        wrong = refusal("wrong_code", "That code isn't the one on the computer's screen.")
        if not (self.headers.get("Content-Type") or "").startswith("application/json"):
            self._answer(403, wrong)
            return
        try:
            length = max(0, min(int(self.headers.get("Content-Length") or 0), MAX_BODY))
            asked = from_json(self.rfile.read(length) or b"{}")
            code, device, its_id = str(asked.get("code", "")), asked.get("device"), asked.get("id")
            given = asked.get("setup")
        except (ValueError, AttributeError):
            self._answer(403, wrong)
            return
        share = self.server.share
        try:
            if path == PREFIX + "setup":
                status, body = share.setup(code, device)
            elif isinstance(given, str):  # an account of a device being set up (2026-11-06)
                status, body = share.pair_by_pass(
                    given, asked.get("profile"), device,
                    header=self.headers.get("Authorization"), its_id=its_id,
                )  # fmt: skip
            else:
                status, body = share.pair(
                    code, device, header=self.headers.get("Authorization"), its_id=its_id
                )
        except (MusicOrgError, OSError) as exc:
            log.warning("sharing: a device couldn't be paired: %s", exc)
            status, body = 500, refusal("unavailable", NOT_PAIRED_YET)
        self._answer(status, body)

    def do_PUT(self) -> None:
        """Only the parts of a film a device is sending are put (2026-10-16)."""
        if not self._welcome():
            return
        path = urlsplit(self.path).path
        if not path.startswith(PREFIX + "uploads/"):
            self.send_error(501)  # nothing else is ever put
            return
        self._upload_part(unquote(path[len(PREFIX + "uploads/") :]))

    def _forget(self) -> None:
        """A paired device says it has forgotten this library (2026-10-11): it's
        unpaired. Only by its own key, so only ever itself; whatever else it sent is
        read and not looked at. A device of another profile's is unpaired from it
        (2026-10-16). This isn't syncing: it keeps no computer awake."""
        self._body(MAX_BODY)
        owner = _any_device_with(self.headers.get("Authorization"))
        if owner is None:
            self._answer(401, refusal("not_paired", "This device isn't paired with the computer."))
            return
        profile, device = owner
        try:
            self.server.share.forgotten_by(device, profile)
        except (MusicOrgError, OSError) as exc:
            log.warning("sharing: a device couldn't be unpaired: %s", exc)
            self._answer(500, refusal(
                "unavailable", "The computer couldn't do that just now. Try again."
            ))  # fmt: skip
            return
        self._answer(200, {"forgotten": True})

    def _changes(self) -> None:
        """A paired device says what was done on it (2026-10-10). The body is read before
        anything is answered, so that the answer isn't lost behind what's left of it."""
        share = self.server.share
        body = self._body(MAX_CHANGES_BODY)
        if _device_with(self.headers.get("Authorization")) is None:
            self._answer(401, refusal("not_paired", "This device isn't paired with the computer."))
            return
        share.busy()
        if "changes" not in share.accepts:  # as `hello` said: nothing is taken here
            self._answer(404, refusal("not_found", "There's nothing at that address."))
            return
        if body is None:
            self._answer(413, refusal(
                "bad_request", "That's more than the computer takes at once."
            ))  # fmt: skip
            return
        try:
            sent = from_json(body or b"{}").get("changes", [])
        except (ValueError, AttributeError, RecursionError):
            self._answer(400, refusal("bad_request", "That isn't a list of changes."))
            return
        try:
            taken = share.take(sent if isinstance(sent, list) else [])
        except (MusicOrgError, OSError) as exc:
            log.warning("sharing: a device's changes couldn't be taken: %s", exc)
            self._answer(500, refusal(
                "unavailable", "The computer couldn't keep those changes just now. Try again."
            ))  # fmt: skip
            return
        self._answer(200, {"taken": taken})

    # -- what's watched, and films, for a video app (2026-10-16) --

    def _watching_given(self, owner: tuple[str, dict[str, Any]], unless: str | None = None) -> None:
        """A profile's watching; or, when it's still at the revision the device says it has
        (`unless`), 304 and nothing else. Either is a sync."""
        try:
            found = self.server.share.watching_for(owner)
        except (MusicOrgError, OSError) as exc:
            log.warning("sharing: a profile's watching couldn't be read: %s", exc)
            found = None
        if found is None:
            self._answer(500, refusal(
                "unavailable", "The computer doesn't have that yet. Try again at the next sync."
            ))  # fmt: skip
            return
        if unless and unless == found["revision"]:
            costs.count(costs.NOTHING_NEW)
            self._unchanged()
            return
        self._answer(200, found)

    def _watching_waited(self, owner: tuple[str, dict[str, Any]], after: str) -> None:
        """A video app waiting for its profile's watching to change from the revision it
        has (2026-11-05): answered with it as soon as it changes, or after `WATCHING_WAIT_S`
        with 304 and nothing else; at once when it isn't at that revision (or there's none
        yet, which is 500 as without waiting). Waiting keeps the computer awake no longer
        than it would have been; an answer with a change does, as any sync does. With
        `MOST_WAITING` waiting already, it's 304 at once. Switching sharing off, or the
        device hanging up, ends the wait without an answer."""
        share = self.server.share
        if not share.start_waiting():
            self._unchanged()
            return
        try:
            changed = wait_for_watching(
                owner[0], after[:MOST_ID], most=WATCHING_WAIT_S,
                gone=lambda: not share.listening or self._hung_up(),
            )  # fmt: skip
        finally:
            share.stop_waiting()
        if not share.listening:
            self.close_connection = True
            return
        if not changed:
            self._unchanged()
            return
        # Unpaired while it waited (`forget`, `forget_profile`): it's told so, and nothing more.
        if _any_device_with(self.headers.get("Authorization")) is None:
            self._answer(401, refusal("not_paired", "This device isn't paired with the computer."))
            return
        share.busy()
        self._watching_given(owner)

    def _hung_up(self) -> bool:
        """Whether the device has closed its end of the connection (it went to the
        background, or left the Wi-Fi): a request waiting for it stops."""
        try:
            ready, _, _ = select.select([self.connection], [], [], 0)
            return bool(ready) and self.connection.recv(1, socket.MSG_PEEK) == b""
        except (OSError, ValueError):
            return True

    def _unchanged(self) -> None:
        """304: nothing has changed since what the device has. No body."""
        self.send_response(304)
        self.send_header("Cache-Control", "no-store")
        self.end_headers()

    def _watching_sent(self) -> None:
        """A device's own watching. The body is read before anything is answered."""
        share = self.server.share
        body = self._body(MAX_WATCHING_BODY)
        owner = _any_device_with(self.headers.get("Authorization"))
        if owner is None:
            self._answer(401, refusal("not_paired", "This device isn't paired with the computer."))
            return
        share.busy()
        if body is None:
            self._answer(413, refusal(
                "bad_request", "That's more than the computer takes at once."
            ))  # fmt: skip
            return
        try:
            sent = from_json(body or b"{}")
        except (ValueError, RecursionError):
            self._answer(400, refusal("bad_request", "That isn't a list of what's been watched."))
            return
        try:
            share.take_watching(owner, sent)
        except ProfileRemovedError:
            self._answer(401, refusal("not_paired", "This device isn't paired with the computer."))
            return
        except WatchingError as exc:
            self._answer(exc.status, refusal("bad_request", exc.message))
            return
        except (MusicOrgError, OSError) as exc:
            log.warning("sharing: a device's watching couldn't be kept: %s", exc)
            self._answer(500, refusal(
                "unavailable", "The computer couldn't keep that just now. Try again."
            ))  # fmt: skip
            return
        self._answer(200, {"taken": True})

    def _films(self, owner: tuple[str, dict[str, Any]]) -> None:
        share = self.server.share
        if not share.films:
            self._answer(403, refusal("not_shared", NOT_SHARED))
            return
        try:
            found = share.films_list()
        except (MusicOrgError, OSError) as exc:
            log.warning("sharing: the list of films couldn't be made: %s", exc)
            self._answer(500, refusal(
                "unavailable",
                FILMS_AWAY if _is_films_away(exc)
                else "The computer couldn't read its films just now. Try again.",
            ))  # fmt: skip
            return
        _routine_line(
            owner,
            "films",
            len(found["movies"]),
            "sharing: a device was given the list of films (%d)",
            len(found["movies"]),
        )
        self._answer(200, found)

    def _device_films(self) -> None:
        """Which films a device has downloaded (2026-11-10). The body is read before
        anything is answered."""
        share = self.server.share
        body = self._body(MAX_DEVICE_FILMS_BODY)
        owner = _any_device_with(self.headers.get("Authorization"))
        if owner is None:
            self._answer(401, refusal("not_paired", "This device isn't paired with the computer."))
            return
        share.busy()
        if body is None:
            self._answer(413, refusal(
                "bad_request", "That's more than the computer takes at once."
            ))  # fmt: skip
            return
        try:
            asked = from_json(body or b"{}")
        except (ValueError, RecursionError):
            self._answer(400, refusal("bad_request", "That isn't a list of films."))
            return
        try:
            status, answer = share.take_device_films(owner, asked)
        except ProfileRemovedError:
            self._answer(401, refusal("not_paired", "This device isn't paired with the computer."))
            return
        except WatchingError as exc:
            self._answer(exc.status, refusal("bad_request", exc.message))
            return
        except (MusicOrgError, OSError) as exc:
            log.warning("sharing: a device's list of films couldn't be kept: %s", exc)
            self._answer(500, refusal(
                "unavailable", "The computer couldn't keep that just now. Try again."
            ))  # fmt: skip
            return
        self._answer(status, answer)

    def _upload_start(self) -> None:
        share = self.server.share
        body = self._body(MAX_BODY)
        owner = _any_device_with(self.headers.get("Authorization"))
        if owner is None:
            self._answer(401, refusal("not_paired", "This device isn't paired with the computer."))
            return
        share.busy()
        if body is None:
            self._answer(
                413, refusal("bad_request", "That's more than the computer takes at once.")
            )
            return
        try:
            asked = from_json(body or b"{}")
        except (ValueError, RecursionError):
            self._answer(400, refusal("bad_request", "That isn't a film to send."))
            return
        try:
            status, answer = share.start_upload(owner, asked)
        except WatchingError as exc:
            self._answer(exc.status, refusal("bad_request", exc.message))
            return
        except (MusicOrgError, OSError) as exc:
            log.warning("sharing: a film couldn't be made ready to arrive: %s", exc)
            self._answer(500, refusal(
                "unavailable", "The computer couldn't get ready for that film just now. Try again."
            ))  # fmt: skip
            return
        self._answer(status, answer)

    def _upload_part(self, upload_id: str) -> None:
        """The next part of a film a device is sending. Its bytes go straight from the
        connection to the file (`fileops.write_upload_part`), never all in memory. A part
        that's refused unread is read and thrown away first, so that the device gets the
        answer rather than a broken connection."""
        share = self.server.share
        self.close_connection = True
        try:
            length = int(self.headers.get("Content-Length") or "")
        except ValueError:
            length = -1
        owner = _any_device_with(self.headers.get("Authorization"))
        if owner is None:
            self._discard(min(max(length, 0), MAX_DISCARD))
            self._answer(401, refusal("not_paired", "This device isn't paired with the computer."))
            return
        share.busy()
        try:
            status, answer, read = share.upload_part(
                owner, upload_id, self.headers.get("Content-Range"), length, self.rfile
            )
        except (MusicOrgError, OSError) as exc:
            log.warning("sharing: part of a film from a device couldn't be kept: %s", exc)
            status, answer, read = 500, refusal(
                "unavailable", "The computer couldn't keep that part just now. Try again."
            ), True  # fmt: skip
        if not read:
            self._discard(min(max(length, 0), MAX_PART_DISCARD))
        self._answer(status, answer)

    def _body(self, most: int) -> bytes | None:
        """The request's body, or None if it's longer than `most`: that one is read and
        thrown away instead (up to a point), and nothing of it is looked at."""
        try:
            length = max(0, int(self.headers.get("Content-Length") or 0))
        except ValueError:
            length = 0
        if length <= most:
            return self.rfile.read(length)
        self.close_connection = True
        self._discard(min(length, max(MAX_DISCARD, 2 * most)))
        return None

    def _discard(self, left: int) -> None:
        """Read `left` bytes of a request's body and throw them away."""
        while left > 0:
            try:
                chunk = self.rfile.read(min(CHUNK, left))
            except OSError:
                break
            if not chunk:
                break
            left -= len(chunk)

    # -- the checks --

    def _welcome(self) -> bool:
        """Whether this request is one to answer: sharing is still on, it was sent to
        this computer by its home name or address, and no web page is behind it."""
        if not self.server.share.listening:
            self.close_connection = True
            return False
        if not host_at_home(self.headers.get("Host")) or self.headers.get("Origin"):
            self._answer(
                403, refusal("not_home", "This computer only shares music on its home network.")
            )
            return False
        return True

    # -- answers --

    def _answer(self, status: int, body: dict[str, Any]) -> None:
        # (2026-12-29: one odd character in a change's id, and the device was hung up on, so it sent
        # the same changes again at every sync.)
        data = as_json(body)
        squeezed = len(data) > SQUEEZE_OVER and self._reads_gzip()
        if squeezed:  # text like this goes to about an eighth; the quickest setting is enough
            data = gzip.compress(data, compresslevel=1, mtime=0)
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        if squeezed:
            self.send_header("Content-Encoding", "gzip")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def _reads_gzip(self) -> bool:
        """Whether the device says it can read a gzipped answer (`Accept-Encoding`)."""
        headers = getattr(self, "headers", None)  # none when the request couldn't be read
        for one in ((headers.get("Accept-Encoding") if headers else None) or "").split(","):
            name, _, more = one.partition(";")
            if name.strip().lower() == "gzip":
                return re.fullmatch(r"\s*q\s*=\s*0(\.0*)?\s*", more.lower()) is None
        return False

    def _send(self, shared: SharedFile) -> bool:
        """Send a file's bytes. False (and nothing sent) if it isn't what the list said
        any more: gone, or written again since. The phone's next sync brings the new one."""
        if shared.inside is not None:
            try:
                data = browse.inside(shared.path, shared.inside)
            except (MusicOrgError, OSError):
                return False
            if data is None or len(data) != shared.size:
                return False
            if hashlib.sha256(data).hexdigest()[:16] != shared.version:
                return False
            part = self._part(shared)
            if part is None:
                return True  # a part that isn't in the file: refused, and answered
            self._begin(shared, part)
            self.wfile.write(data[part[0] : part[1] + 1])
            return True
        try:
            f = open(shared.path, "rb")
        except OSError:
            return False
        with f:
            about = os.fstat(f.fileno())
            if about.st_size != shared.size or _stamp(about) != shared.version:
                return False
            part = self._part(shared)
            if part is None:
                return True
            self._begin(shared, part)
            f.seek(part[0])
            left = part[1] - part[0] + 1
            while left > 0 and self.server.share.listening:
                chunk = f.read(min(CHUNK, left))
                if not chunk:
                    break
                self.wfile.write(chunk)
                left -= len(chunk)
                self.server.share.busy()  # a film is minutes of this: still syncing
        return True

    def _part(self, shared: SharedFile) -> tuple[int, int] | None:
        """Which bytes to send, first and last: all of the file, or the part a phone
        asked for to carry on a file that was cut off (`Range: bytes=<from>-`, with
        `If-Range` naming the version it has the start of; a different version gets
        the whole file, never new bytes joined to old). None: it asked for a part that
        isn't in the file, and has been told so (416)."""
        whole = (0, shared.size - 1)
        asked = (self.headers.get("Range") or "").strip()
        if not asked:
            return whole
        has = (self.headers.get("If-Range") or "").strip().strip('"')
        if has and has != shared.version:
            return whole
        found = _RANGE.fullmatch(asked)
        if found is None:
            return whole  # several parts, or the last so-many bytes: the whole file instead
        first = int(found["first"])
        last = min(int(found["last"]), shared.size - 1) if found["last"] else shared.size - 1
        if first >= shared.size or first > last:
            self.send_response(416)
            self.send_header("Content-Range", f"bytes */{shared.size}")
            self.send_header("Content-Length", "0")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            return None
        return first, last

    def _begin(self, shared: SharedFile, part: tuple[int, int]) -> None:
        first, last = part
        whole = (first, last) == (0, shared.size - 1)
        self.send_response(200 if whole else 206)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(last - first + 1))
        if not whole:
            self.send_header("Content-Range", f"bytes {first}-{last}/{shared.size}")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("ETag", f'"{shared.version}"')
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
