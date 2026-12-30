"""listening (v0.2): the owner's favourites, play counts, listening time and playlists.

None of this can live in a file's tags (a playlist isn't about one recording, and a play
count would mean rewriting the song every time it's heard), so it's kept in state.json
under "listening", which the contract (section 5) sets aside for exactly this. Songs are
named by their MUSICORG_ID, which stays the same when a file is renamed, moved or
upgraded, so a playlist survives a tidy.

    "listening": {
        "favourites": {track_id: {"since": ISO time}},
        "plays": {track_id: {"count": 3, "last_played": ISO time}},
        "listened": {track_id: 15324.5},                 # seconds spent listening to it
        "playlists": [{"id": "pl_…", "name": "…", "created_at": ISO time,
                       "changed_at": ISO time,           # once it has been changed
                       "track_ids": [track_id, …]}],     # in the owner's order
        "deleted_playlists": [{…a playlist as above…,    # deleted, and can be put back
                               "deleted_at": ISO time, "by": "computer" | "device",
                               "made": […its notes from "devices", below…]}],
        "library": {track_id: {"since": ISO time}},      # downloads moved into the main library
        "devices": {"taken": ["9f2c…", …],               # changes taken from paired devices
                    "made": [{"theirs": "5b1e…", "playlist": "pl_…", "new": true}]}
    }

A download stays under Discover → Downloads until the owner moves it into the main
library (or sets the app to show all downloads there). That's the owner's sorting, not a
fact about the recording, and no file moves, so it's kept here too.

**Listening time (2026-10-10)** is how long a song has been listened to, in seconds: one
figure for a song, wherever it was heard. The app adds what its own player played
(`listened`), and a paired phone player adds what was played on it (`from_devices`). It
is time, not a count: a play is still a song heard to its end.

**Changes from a paired device (2026-10-10).** A phone player tells the computer what
was done on it: a playlist made, a song put in a playlist, time spent listening and,
since 2026-10-11, a heart put on a song or taken off, a song played to its end, and the
rest of what can be done to a playlist: a new name, a song taken out, a new order, and
the playlist deleted (`sharing` checks what it sent and hands it over as
`DeviceChange`s; docs/ENGINE_API.md, section 3). What's kept so that each is taken once,
under "devices":

- `taken`: a short hash of every change taken, the oldest first, `TAKEN_KEPT` at most.
  A change that comes again (its answer was lost on the way) is known by it.
- `made`: for a playlist made on a device, which of the library's playlists it is, by
  a hash of the id the device made up for it. A song the device puts in "its" playlist
  lands in ours, in the same request or a later one. Gone with the playlist. `new` says
  the playlist was made here for the device; without it, the device's playlist was one
  of a name the library had already, which the device has never seen (`_named`).

**A deleted playlist is kept** (2026-10-11, the owner's choice), whether it was deleted
here or on a paired device: it moves to "deleted_playlists" with its songs in their
order, when it was deleted and by which (a **Playlist deleted by**, docs/ENGINE_API.md →
Enums), and `restore_playlist` puts it back. The newest `DELETED_KEPT` are kept. Until
that day a deleted playlist was gone for good, and a phone can delete one.

**When a playlist was last changed** (`changed_at`, 2026-10-11) is kept so that a
playlist deleted on a device stays if the owner has changed it here since: the newer
word wins, as for a heart. A playlist nobody has changed since has only `created_at`.

**What a song deleted from the library took with it** (its heart, plays, listening time
and places in playlists) is kept beside "listening" when its file was kept too, so that a
song put back has them again (2026-12-23: `forget`, `give_back`).

Every function takes the open library (its lock must be held to change anything) and
returns plain data in the shapes docs/ENGINE_API.md gives.
"""

from __future__ import annotations

import re
import secrets
from collections import Counter
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Any

from musicorg import state
from musicorg.errors import NotFoundError, UserError
from musicorg.library import Library

KEY = "listening"
MAX_NAME = 200
CHANNEL_ID = re.compile(r"UC[A-Za-z0-9_-]{22}")
MAX_SECONDS = 24 * 3600  # more listening than this at once isn't believed
# What a paired device's changes may come to, whatever it sends.
TAKEN_KEPT = 5000  # the changes remembered as taken: the newest
MADE_KEPT = 500  # the playlists remembered as a device's own: the newest
MAX_PLAYLISTS = 1000  # a device can't make a playlist in a library that has this many
MAX_PLAYLIST_SONGS = 10_000  # nor make a playlist longer than this
DELETED_KEPT = 50  # the deleted playlists that can still be put back: the newest


@dataclass(frozen=True)
class DeviceChange:
    """One thing done on a paired device, in the library's own terms. `kind` is a Sync
    change kind (docs/ENGINE_API.md → Enums)."""

    mark: str  # a short hash of the change's own id: a change is taken once
    kind: str
    track_id: str = ""  # the song, for the kinds that are about one
    playlist_id: str = ""  # a playlist's kinds: one of the library's playlists…
    theirs: str = ""  # …or one the device made, by the hash of its id there
    name: str = ""  # `playlist_new` and `playlist_rename`: what the device called it
    seconds: float = 0.0  # `listened`
    on: bool = False  # `favourite`: the heart was put on, or taken off
    at: str = ""  # when the device says it was done
    tracks: tuple[str, ...] = ()  # `playlist_order`: the songs, in the device's order


def get(lib: Library) -> dict[str, Any]:
    """Everything, cleaned of anything malformed: `{favourites, plays, listened,
    playlists, deleted_playlists, library, heard}`. What's kept about paired devices
    isn't part of it."""
    return _shown(_read(lib.load_state().data))


def set_favourite(lib: Library, track_id: str, on: bool) -> list[str]:
    """Mark or unmark a favourite. Returns the favourites, most recent first."""
    return set_favourites(lib, [track_id], on)


def set_favourites(lib: Library, track_ids: list[str], on: bool) -> list[str]:
    """The same for many songs in one save (2026-12-23: each was a save of its own, a tenth
    of a second, one after another). Hearted together, they keep the order they're given in:
    each is a millionth of a second before the one above it."""
    for track_id in track_ids:
        _check_id(track_id)
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        if on:
            new = [one for one in dict.fromkeys(track_ids) if one not in data["favourites"]]
            now = _now() if new else ""
            for below, one in enumerate(reversed(new)):
                since = now if len(new) == 1 else f"{now.removesuffix('Z')}.{below:06d}Z"
                data["favourites"][one] = {"since": since}
        else:
            for track_id in track_ids:
                data["favourites"].pop(track_id, None)
        st.data[KEY] = data
    return _shown(data)["favourites"]


def move(lib: Library, track_ids: list[str], *, to_library: bool) -> list[str]:
    """Move downloads into the main library's lists, or back under Downloads. Returns
    the ids that are in the main library now."""
    for track_id in track_ids:
        _check_id(track_id)
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        for track_id in track_ids:
            if to_library:
                data["library"].setdefault(track_id, {"since": _now()})
            else:
                data["library"].pop(track_id, None)
        st.data[KEY] = data
    return _shown(data)["library"]


# What a song deleted from the library and kept took with it, for when it's put back
# (2026-12-23: it came back with no heart, no plays, and in none of its playlists). Kept in
# state.json beside "listening", under the batch that deleted it: the newest songs, as many
# as Deleted Items lists.
TAKEN_KEY = "taken_with_songs"
TAKEN_SONGS_KEPT = 500
_BY_SONG = ("favourites", "plays", "listened", "library")


def forget(lib: Library, track_ids: list[str], *, batch_id: str | None = None) -> None:
    """Take songs that have left the library (deleted downloads) out of everything here:
    favourites, play counts, listening time, playlists and the moved-to-library list. With
    `batch_id`, the batch that deleted them and can be undone, what each of them took is
    kept for `give_back`."""
    if not track_ids:
        return
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        taken = _taken(st.data)
        for track_id in dict.fromkeys(track_ids):
            took: dict[str, Any] = {
                name: data[name].pop(track_id) for name in _BY_SONG if track_id in data[name]
            }
            places = []
            for playlist in data["playlists"] + data["deleted_playlists"]:
                songs = playlist["track_ids"]
                at = [place for place, one in enumerate(songs) if one == track_id]
                if at:
                    places.append({"id": playlist["id"], "at": at})
                    playlist["track_ids"] = [one for one in songs if one != track_id]
            if places:
                took["playlists"] = places
            if batch_id is not None and took:
                taken.append({"batch_id": batch_id, "track_id": track_id, "took": took})
        st.data[KEY] = data
        if taken:
            st.data[TAKEN_KEY] = taken[-TAKEN_SONGS_KEPT:]


def give_back(lib: Library, batch_id: str, track_ids: set[str]) -> int:
    """These songs are in the library again, and any of them that this batch had deleted is
    given back its heart, plays, listening time, and its places in playlists. How many had
    anything to be given back. Nothing is written when none had.

    Nothing done since is lost: plays and time are added to any there have been meanwhile,
    a heart given meanwhile keeps its date, a playlist that has gone is passed over (one in
    Deleted Items isn't gone), one that already has the song is left as it is, and a place
    past a playlist's end is its end. The song that left last goes back first, so that
    several from one playlist find their own places."""
    if not any(one["batch_id"] == batch_id for one in _taken(lib.load_state().data)):
        return 0
    back = 0
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        left = []
        for one in reversed(_taken(st.data)):
            if one["batch_id"] != batch_id or one["track_id"] not in track_ids:
                left.append(one)
                continue
            back += 1
            _return_to(data, one["track_id"], one["took"])
        st.data[KEY] = data
        st.data[TAKEN_KEY] = left[::-1]
    return back


def _return_to(data: dict[str, Any], track_id: str, took: dict[str, Any]) -> None:
    # Read as the rest of the records are: only what's well formed.
    was = _read({KEY: {name: {track_id: took[name]} for name in _BY_SONG if name in took}})
    for name in ("favourites", "library"):
        for one, note in was[name].items():
            data[name].setdefault(one, note)
    for one, before in was["plays"].items():
        now = data["plays"].setdefault(one, {"count": 0, "last_played": None})
        now["count"] += before["count"]
        if isinstance(before["last_played"], str):
            now["last_played"] = _later(now["last_played"], before["last_played"])
    for one, seconds in was["listened"].items():
        data["listened"][one] = _added(data["listened"].get(one), seconds)
    playlists = {p["id"]: p for p in data["playlists"] + data["deleted_playlists"]}
    places = took.get("playlists")
    for place in places if isinstance(places, list) else []:
        found = playlists.get(place.get("id")) if isinstance(place, dict) else None
        if found is None or track_id in found["track_ids"]:
            continue
        for at in place.get("at") or []:
            if isinstance(at, int) and at >= 0:
                found["track_ids"].insert(at, track_id)  # past the end: at the end


def _taken(data: dict[str, Any]) -> list[dict[str, Any]]:
    """What deleted songs took with them, the oldest first."""
    raw = data.get(TAKEN_KEY)
    kept = []
    for one in raw if isinstance(raw, list) else []:
        if not isinstance(one, dict):
            continue
        batch_id, track_id, took = one.get("batch_id"), one.get("track_id"), one.get("took")
        if (
            not isinstance(batch_id, str)
            or not (isinstance(track_id, str) and track_id)
            or not isinstance(took, dict)
        ):
            continue
        kept.append({"batch_id": batch_id, "track_id": track_id, "took": took})
    return kept


def played(lib: Library, track_id: str) -> dict[str, Any]:
    """Count one play of a song. Returns its `{count, last_played}`."""
    _check_id(track_id)
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        entry = data["plays"].setdefault(track_id, {"count": 0})
        entry["count"] = int(entry.get("count", 0)) + 1
        entry["last_played"] = _now()
        st.data[KEY] = data
    return dict(entry)


def listened(lib: Library, track_id: str, seconds: float) -> float:
    """Add time spent listening to a song: the time it was playing, however much of the
    song that was. Returns the song's total, in seconds."""
    _check_id(track_id)
    if not _believable(seconds):
        raise UserError("That isn't a length of time spent listening.")
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        total = data["listened"][track_id] = _added(data["listened"].get(track_id), seconds)
        st.data[KEY] = data
    return total


def from_devices(lib: Library, changes: list[DeviceChange]) -> dict[str, Any]:
    """Take what was done on a paired device, all of it in one save: either every change
    here is in state.json with the note that it was taken, or none is.

    A change taken before is left alone. One that can't be done any more (its playlist
    has been deleted since) is dropped, and is noted as taken all the same. Returns what
    was done: `{playlists, songs, seconds, hearts, plays, removed, renamed, ordered,
    deleted}` (playlists made, songs put in playlists, listening time added, hearts put
    on or taken off, plays counted; and songs taken out of playlists, playlists given a
    new name, put in a new order, and deleted)."""
    done: dict[str, Any] = {"playlists": 0, "songs": 0, "seconds": 0.0, "hearts": 0, "plays": 0,
                            "removed": 0, "renamed": 0, "ordered": 0, "deleted": 0}  # fmt: skip
    if not changes:
        return done
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        taken: list[str] = data["devices"]["taken"]
        made: list[dict[str, str]] = data["devices"]["made"]
        seen = set(taken)
        for change in changes:
            if change.mark in seen:
                continue  # it came before, and its answer was lost on the way
            seen.add(change.mark)
            taken.append(change.mark)
            if change.kind == "playlist_new":
                done["playlists"] += _made_on_a_device(data, change)
            elif change.kind == "playlist_add":
                done["songs"] += _added_on_a_device(data, change)
            elif change.kind == "listened" and change.track_id and _believable(change.seconds):
                time = data["listened"]
                time[change.track_id] = _added(time.get(change.track_id), change.seconds)
                done["seconds"] = round(done["seconds"] + change.seconds, 1)
            elif change.kind == "favourite" and change.track_id:
                done["hearts"] += _hearted_on_a_device(data, change)
            elif change.kind == "played" and change.track_id:
                entry = data["plays"].setdefault(change.track_id, {"count": 0})
                entry["count"] = int(entry.get("count", 0)) + 1
                entry["last_played"] = _later(entry.get("last_played"), change.at)
                done["plays"] += 1
            elif change.kind == "playlist_remove":
                done["removed"] += _removed_on_a_device(data, change)
            elif change.kind == "playlist_rename":
                done["renamed"] += _renamed_on_a_device(data, change)
            elif change.kind == "playlist_order":
                done["ordered"] += _ordered_on_a_device(data, change)
            elif change.kind == "playlist_delete":
                done["deleted"] += _deleted_on_a_device(data, change)
        del taken[:-TAKEN_KEPT]
        del made[:-MADE_KEPT]
        st.data[KEY] = data
    return done


def _made_on_a_device(data: dict[str, Any], change: DeviceChange) -> int:
    """A playlist made on a device. **If the library has a playlist of that name
    already, that one is used** and nothing is made: a device can't see a playlist made
    here since it last synced, and nobody could tell two of one name apart. The same
    spelling comes first, then the same name in other capitals. A name longer than the
    library allows is cut. Returns how many playlists were made (1 or 0)."""
    made = data["devices"]["made"]
    name = " ".join(change.name.split())[:MAX_NAME].strip()
    if not name or not change.theirs or any(m["theirs"] == change.theirs for m in made):
        return 0  # nothing to call it, nothing to know it by, or made already
    same = [p for p in data["playlists"] if p["name"] == name]
    same += [p for p in data["playlists"] if p["name"].casefold() == name.casefold()]
    if same:
        made.append({"theirs": change.theirs, "playlist": same[0]["id"]})
        return 0
    if len(data["playlists"]) >= MAX_PLAYLISTS:
        return 0
    new = {"id": "pl_" + secrets.token_hex(6), "name": name, "created_at": _now(), "track_ids": []}
    data["playlists"].append(new)
    made.append({"theirs": change.theirs, "playlist": new["id"], "new": True})
    return 1


def _named(
    data: dict[str, Any], change: DeviceChange, *, to_change: bool = False
) -> dict[str, Any] | None:
    """The playlist a device's change names: one of the library's, by its id, or one
    the device made, by the note kept when it was made. None if it has been deleted
    since, or was never made.

    `to_change` is for everything but putting a song in. **By the id a device made up,
    only a playlist that was made here for that device can be changed.** If the
    device's playlist turned out to be one the library had already (the same name),
    the device has never seen that one: it mustn't rename, reorder or delete what it
    has only ever put songs in. Once it has the list, it names the playlist by the
    list's id, and can."""
    wanted = change.playlist_id
    if not wanted:
        for note in data["devices"]["made"]:
            if note["theirs"] == change.theirs and (note.get("new") or not to_change):
                wanted = note["playlist"]
    return next((p for p in data["playlists"] if p["id"] == wanted), None)


def _added_on_a_device(data: dict[str, Any], change: DeviceChange) -> int:
    """A song put in a playlist on a device: it goes at the end, **unless the playlist
    has it already** (a device can't see what was put in here since it last synced, so a
    second copy would be one nobody asked for). Returns how many songs went in (1 or 0)."""
    found = _named(data, change)
    if found is None:
        return 0  # the playlist has been deleted since
    songs = found["track_ids"]
    if not change.track_id or change.track_id in songs or len(songs) >= MAX_PLAYLIST_SONGS:
        return 0
    songs.append(change.track_id)
    found["changed_at"] = _later(found.get("changed_at"), change.at)
    return 1


def _removed_on_a_device(data: dict[str, Any], change: DeviceChange) -> int:
    """A song taken out of a playlist on a device (2026-10-11). Only the playlist loses
    it: the song stays in the library. One change takes one copy out; if the playlist
    has the song more than once, the last copy goes, so the song keeps the place it was
    first given. Returns how many songs were taken out (1 or 0)."""
    found = _named(data, change, to_change=True)
    if found is None or change.track_id not in found["track_ids"]:
        return 0
    songs = found["track_ids"]
    del songs[len(songs) - 1 - songs[::-1].index(change.track_id)]
    found["changed_at"] = _later(found.get("changed_at"), change.at)
    return 1


def _renamed_on_a_device(data: dict[str, Any], change: DeviceChange) -> int:
    """A playlist given a new name on a device (2026-10-11). The name is tidied and cut
    as a new playlist's is. Another playlist may have that name already, as on the
    computer. Returns how many names changed (1 or 0)."""
    found = _named(data, change, to_change=True)
    name = " ".join(change.name.split())[:MAX_NAME].strip()
    if found is None or not name or found["name"] == name:
        return 0
    found["name"] = name
    found["changed_at"] = _later(found.get("changed_at"), change.at)
    return 1


def _ordered_on_a_device(data: dict[str, Any], change: DeviceChange) -> int:
    """A playlist put in a new order on a device (2026-10-11). **An order never puts a
    song in or takes one out:** the songs the playlist has are put in the order the
    device gives, and any it has that the device didn't name (put in here since the
    device last synced) stay, after the others, in the order they were. A song the
    device names that the playlist doesn't have is passed over. Returns how many
    playlists changed (1 or 0)."""
    found = _named(data, change, to_change=True)
    if found is None:
        return 0
    before: list[str] = found["track_ids"]
    left = Counter(before)  # a song may be in a playlist more than once
    first: list[str] = []
    for track_id in change.tracks:
        if left[track_id] > 0:
            left[track_id] -= 1
            first.append(track_id)
    placed = Counter(first)
    rest: list[str] = []
    for track_id in before:
        if placed[track_id] > 0:
            placed[track_id] -= 1
        else:
            rest.append(track_id)
    if first + rest == before:
        return 0
    found["track_ids"] = first + rest
    found["changed_at"] = _later(found.get("changed_at"), change.at)
    return 1


def _deleted_on_a_device(data: dict[str, Any], change: DeviceChange) -> int:
    """A playlist deleted on a device (2026-10-11). Only the list goes: its songs stay
    in the library. **The newer word wins:** the playlist stays if it was changed here
    (a song put in or taken out, a new order, a new name) after the device says it
    deleted it, since the device tells of it only at its next sync, which may be days
    later. A time that can't be read counts as now. Returns how many playlists were
    deleted (1 or 0)."""
    found = _named(data, change, to_change=True)
    if found is None:
        return 0
    known = [_time(found.get("changed_at")), _time(found.get("created_at"))]
    here = max((when for when in known if when is not None), default=None)
    there = _time(change.at)
    if here is not None and there is not None and here > there:
        return 0
    _set_aside(data, found, by="device")
    return 1


def _set_aside(data: dict[str, Any], playlist: dict[str, Any], *, by: str) -> None:
    """Delete a playlist, keeping it so that it can be put back (`restore_playlist`):
    its name, its songs in their order, and the notes of which device made it. `by` is
    a Playlist deleted by. Only the newest `DELETED_KEPT` are kept."""
    data["playlists"].remove(playlist)
    made = data["devices"]["made"]
    notes = [note for note in made if note["playlist"] == playlist["id"]]
    made[:] = [note for note in made if note["playlist"] != playlist["id"]]
    kept = data["deleted_playlists"]
    kept.append({**playlist, "deleted_at": _now(), "by": by, "made": notes})
    del kept[:-DELETED_KEPT]


def _hearted_on_a_device(data: dict[str, Any], change: DeviceChange) -> int:
    """A heart put on a song on a device, or taken off (2026-10-11). **The newer word
    wins:** a heart taken off on the device stays on if the song was hearted here after
    the device says it took it off (the device tells of it only at its next sync, which
    may be days later). A time that can't be read counts as now. Returns how many
    hearts changed (1 or 0)."""
    hearts = data["favourites"]
    kept = hearts.get(change.track_id)
    if change.on:
        if kept is not None:
            return 0
        hearts[change.track_id] = {"since": _now()}
        return 1
    if kept is None:
        return 0
    here, there = _time(kept.get("since")), _time(change.at)
    if here is not None and there is not None and here > there:
        return 0
    del hearts[change.track_id]
    return 1


def _later(kept: object, said: str) -> str:
    """When something was last done (a song played, a playlist changed), with what a
    device did counted in: the later of what's kept and when the device says, which is
    never later than now. A time that can't be read counts as now."""
    now = datetime.now(UTC)
    when = min(_time(said) or now, now)
    before = _time(kept)
    return max(when, before or when).strftime("%Y-%m-%dT%H:%M:%SZ")


def _time(value: object) -> datetime | None:
    """A date and time as this file writes them (or as a device sends them), or None."""
    if not isinstance(value, str) or not value or len(value) > 40:
        return None
    try:
        found = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    return found if found.tzinfo is not None else found.replace(tzinfo=UTC)


def _believable(seconds: object) -> bool:
    """Whether this can be time spent listening: a number above nothing, and no more
    than a day at once. (True and False are numbers to Python, and JSON has a "not a
    number": neither is a length of time.)"""
    return (
        isinstance(seconds, int | float)
        and not isinstance(seconds, bool)
        and 0 < seconds <= MAX_SECONDS
    )


def _added(before: object, seconds: float) -> float:
    return round((before if isinstance(before, int | float) else 0.0) + seconds, 1)


def heard(lib: Library, video_id: str) -> dict[str, Any]:
    """Note that a song from YouTube, or since 2026-12-23 from SoundCloud ("sc:" and its
    number), was played all the way through (it isn't the owner's: a pick or a search
    result). Kept for good, per library, so the app can mark what's been heard. Returns
    its `{count, last_heard}`."""
    if not isinstance(video_id, str) or not (youtube_id(video_id) or soundcloud_id(video_id)):
        raise UserError("That isn't a song's id.")
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        entry = data["heard"].setdefault(video_id, {"count": 0})
        entry["count"] = int(entry.get("count", 0)) + 1
        entry["last_heard"] = _now()
        st.data[KEY] = data
    return dict(entry)


def followed(lib: Library) -> list[dict[str, Any]]:
    """The channels the owner follows, by name: `[{channel_id, name, thumbnail}]`."""
    return _channels(_read(lib.load_state().data))


def follow(
    lib: Library, channel_id: str, on: bool, *, name: str = "", thumbnail: str | None = None
) -> list[dict[str, Any]]:
    """Follow a channel, or stop. Kept with the library, like favourites: it's a note
    of whose videos to list, nothing more. Returns the channels followed."""
    if not isinstance(channel_id, str) or not CHANNEL_ID.fullmatch(channel_id):
        raise UserError("That isn't a channel's id.")
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        if on:
            kept = data["channels"].get(channel_id, {})
            data["channels"][channel_id] = {
                "name": _name(name) if name.strip() else kept.get("name") or channel_id,
                "thumbnail": thumbnail or kept.get("thumbnail"),
                "since": kept.get("since") or _now(),
            }
        else:
            data["channels"].pop(channel_id, None)
        st.data[KEY] = data
    return _channels(data)


def _channels(data: dict[str, Any]) -> list[dict[str, Any]]:
    listed = [
        {"channel_id": channel_id, "name": kept["name"], "thumbnail": kept["thumbnail"]}
        for channel_id, kept in data["channels"].items()
    ]
    return sorted(listed, key=lambda channel: channel["name"].casefold())


def youtube_id(text: str) -> bool:
    return len(text) == 11 and all(c.isalnum() or c in "-_" for c in text)


def soundcloud_id(text: str) -> bool:
    """A SoundCloud track's id, as `youtube` takes one wherever a video's id is taken."""
    from musicorg.youtube import is_soundcloud  # (youtube is heavy; only needed here)

    return is_soundcloud(text)


def create_playlist(lib: Library, name: str) -> list[dict[str, Any]]:
    name = _name(name)
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        data["playlists"].append(
            {"id": "pl_" + secrets.token_hex(6), "name": name, "created_at": _now(),
             "track_ids": []}
        )  # fmt: skip
        st.data[KEY] = data
    return data["playlists"]


def rename_playlist(lib: Library, playlist_id: str, name: str) -> list[dict[str, Any]]:
    name = _name(name)
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        found = _find(data, playlist_id)
        found["name"], found["changed_at"] = name, _now()
        st.data[KEY] = data
    return data["playlists"]


def delete_playlist(lib: Library, playlist_id: str) -> dict[str, Any]:
    """Delete a playlist. Only the list goes: the songs in it are untouched. It's kept
    among the deleted ones, and `restore_playlist` puts it back. Returns `{playlists,
    deleted_playlists}`."""
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        _set_aside(data, _find(data, playlist_id), by="computer")
        st.data[KEY] = data
    return _lists(data)


def restore_playlist(lib: Library, playlist_id: str) -> dict[str, Any]:
    """Put a deleted playlist back (its Undo), as it was: its name, its songs in their
    order, and its id, so a paired device finds it under the id it knew. It goes at
    the end of the playlists, and counts as changed now: a device's older word that it
    was deleted doesn't take it away again. Returns `{playlists, deleted_playlists}`."""
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        kept = data["deleted_playlists"]
        found = next((p for p in kept if p["id"] == playlist_id), None)
        if found is None:
            raise NotFoundError("That playlist can't be put back any more.")
        kept.remove(found)
        back = {k: v for k, v in found.items() if k not in ("deleted_at", "by", "made")}
        data["playlists"].append({**back, "changed_at": _now()})
        data["devices"]["made"] += found["made"]
        st.data[KEY] = data
    return _lists(data)


def _lists(data: dict[str, Any]) -> dict[str, Any]:
    shown = _shown(data)
    return {"playlists": shown["playlists"], "deleted_playlists": shown["deleted_playlists"]}


def set_playlist_tracks(
    lib: Library, playlist_id: str, track_ids: list[str], *, was: list[str] | None = None
) -> list[dict[str, Any]]:
    """Replace a playlist's songs, in this order: adding, removing and reordering are
    all this one call. A song may be in a playlist more than once.

    `was`: the songs as they were when the change was made. One that has joined the
    playlist since (an imported song that arrived, a device's) is kept, at the end
    (2026-12-24: it dropped out, because whoever sent the list hadn't seen it yet)."""
    for track_id in track_ids:
        _check_id(track_id)
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        found = _find(data, playlist_id)
        known = set(track_ids).union(found["track_ids"] if was is None else was)
        joined = [track_id for track_id in found["track_ids"] if track_id not in known]
        found["track_ids"], found["changed_at"] = [*track_ids, *joined], _now()
        st.data[KEY] = data
    return data["playlists"]


def add_to_playlist(lib: Library, playlist_id: str, track_id: str) -> bool:
    """Put one song at the end of a playlist, unless it's in it already (a download
    that was asked for as part of a playlist joins it when it arrives). One in Deleted
    Items isn't gone: the song joins it there, and is in it when it's put back
    (2026-12-29). False, and nothing changes, if there's no such playlist any more."""
    _check_id(track_id)
    with state.edit(lib.paths.state_file) as st:
        data = _read(st.data)
        for found in data["playlists"] + data["deleted_playlists"]:
            if found["id"] == playlist_id:
                if track_id not in found["track_ids"]:
                    found["track_ids"].append(track_id)
                    found["changed_at"] = _now()
                    st.data[KEY] = data
                return True
    return False


# Songs with no lyrics of their own whose lyrics timed by ear (`heard`) the owner took away in
# Edit Details (2026-12-29: they were back at every play), each with the edit that did.
# Kept in state.json beside "listening": nothing in the song's own files changes, so the
# journal says nothing of it.
REFUSED_KEY = "lyrics_refused"


def refuse_lyrics(lib: Library, track_id: object, batch_id: str) -> None:
    """The song isn't given lyrics it hasn't got itself any more, until this edit is undone
    (`allow_lyrics`)."""
    if not isinstance(track_id, str) or not track_id or track_id in lyrics_refused(lib):
        return
    with state.edit(lib.paths.state_file) as st:
        st.data[REFUSED_KEY] = {**_refused(st.data), track_id: batch_id}


def allow_lyrics(lib: Library, batch_id: str) -> None:
    """An edit was undone: what it took away may be shown again. Nothing is written when it
    took nothing away."""
    if batch_id not in _refused(lib.load_state().data).values():
        return
    with state.edit(lib.paths.state_file) as st:
        kept = _refused(st.data)
        st.data[REFUSED_KEY] = {song: by for song, by in kept.items() if by != batch_id}


def lyrics_refused(lib: Library) -> set[str]:
    return set(_refused(lib.load_state().data))


def _refused(data: dict[str, Any]) -> dict[str, str]:
    raw = data.get(REFUSED_KEY)
    if not isinstance(raw, dict):
        return {}
    return {song: by for song, by in raw.items() if isinstance(by, str)}


# Songs already on their way when a playlist asked for them (2026-12-23: a song an
# imported playlist named that was already in the download queue never joined it). Kept
# in state.json beside "listening" until the song arrives: the newest, for two months.
WAITS_KEY = "playlist_waits"
WAITS_KEPT = 5000
WAIT_DAYS = 60


def wait_for(lib: Library, playlist_id: str, video_ids: list[str]) -> int:
    """These songs, on their way into the library, join this playlist when each arrives
    (`arrived`). How many are waiting for it now. A song already waiting for it is
    counted once."""
    for video_id in video_ids:
        if not isinstance(video_id, str) or not (youtube_id(video_id) or soundcloud_id(video_id)):
            raise UserError(f"{video_id!r} isn't a YouTube video id or a SoundCloud track's.")
    with state.edit(lib.paths.state_file) as st:
        _find(_read(st.data), playlist_id)  # says so if it's gone
        waits = _waits(st.data)
        there = {(w["playlist_id"], w["video_id"]) for w in waits}
        now = _now()
        for video_id in dict.fromkeys(video_ids):
            if (playlist_id, video_id) not in there:
                waits.append({"playlist_id": playlist_id, "video_id": video_id, "at": now})
        st.data[WAITS_KEY] = waits[-WAITS_KEPT:]
        return sum(1 for w in st.data[WAITS_KEY] if w["playlist_id"] == playlist_id)


def arrived(lib: Library, video_id: str, track_id: str) -> int:
    """A song has arrived in the library: it joins every playlist that was waiting for
    it, at the end, unless it's in it already. How many it joined. Nothing is written
    when nothing waits for it."""
    return arrived_all(lib, {video_id: track_id})


def arrived_all(lib: Library, here: dict[str, str]) -> int:
    """Songs that are in the library (each video id's track id): each joins every
    playlist waiting for it, one in Deleted Items too, in one save. How many joins were made
    or found made already. Nothing is written when nothing waits for any of them."""
    if not here or not any(w["video_id"] in here for w in _waits(lib.load_state().data)):
        return 0
    for track_id in here.values():
        _check_id(track_id)
    joined = 0
    with state.edit(lib.paths.state_file) as st:
        waits = _waits(st.data)
        wanted: dict[str, list[str]] = {}
        for w in waits:
            if w["video_id"] in here:
                wanted.setdefault(w["playlist_id"], []).append(here[w["video_id"]])
        if not wanted:
            return 0
        data = _read(st.data)
        for found in data["playlists"] + data["deleted_playlists"]:
            for track_id in dict.fromkeys(wanted.get(found["id"], [])):
                joined += 1
                if track_id not in found["track_ids"]:
                    found["track_ids"].append(track_id)
                    found["changed_at"] = _now()
        st.data[KEY] = data
        st.data[WAITS_KEY] = [w for w in waits if w["video_id"] not in here]
    return joined


def all_waiting(lib: Library) -> list[str]:
    """The video ids of the songs waiting to join any playlist."""
    return list(dict.fromkeys(w["video_id"] for w in _waits(lib.load_state().data)))


def waiting_for(lib: Library, playlist_id: str) -> int:
    """How many songs are waiting to join this playlist."""
    return sum(1 for w in _waits(lib.load_state().data) if w["playlist_id"] == playlist_id)


def _waits(data: dict[str, Any]) -> list[dict[str, str]]:
    """The songs waiting to join a playlist, well formed and less than two months old."""
    raw = data.get(WAITS_KEY)
    oldest = datetime.now(UTC) - timedelta(days=WAIT_DAYS)
    kept = []
    for w in raw if isinstance(raw, list) else []:
        if not isinstance(w, dict):
            continue
        when = _time(w.get("at"))
        if (
            isinstance(w.get("playlist_id"), str)
            and isinstance(w.get("video_id"), str)
            and when is not None
            and when >= oldest
        ):
            kept.append({"playlist_id": w["playlist_id"], "video_id": w["video_id"],
                         "at": w["at"]})  # fmt: skip
    return kept


def _find(data: dict[str, Any], playlist_id: str) -> dict[str, Any]:
    for playlist in data["playlists"]:
        if playlist["id"] == playlist_id:
            return playlist
    raise NotFoundError("That playlist doesn't exist any more.")


def tidy_name(name: str) -> str:
    """A playlist's name from elsewhere as one here is kept: its spaces single, and never too
    long."""
    return " ".join(name.split())[:MAX_NAME].strip() or "Playlist"


def _name(name: str) -> str:
    name = " ".join(name.split())
    if not name:
        raise UserError("A playlist needs a name.")
    if len(name) > MAX_NAME:
        raise UserError(f"That name is too long (the limit is {MAX_NAME} characters).")
    return name


def _check_id(track_id: object) -> None:
    if not isinstance(track_id, str) or not track_id or len(track_id) > 100:
        raise UserError("That isn't a song in the library.")


def _read(data: dict[str, Any]) -> dict[str, Any]:
    """state.json's "listening", keeping only what's well formed (a hand-edited or
    damaged entry is dropped rather than crashing the app)."""
    raw = data.get(KEY)
    raw = raw if isinstance(raw, dict) else {}
    favourites = raw.get("favourites")
    plays = raw.get("plays")
    playlists = raw.get("playlists")
    moved = raw.get("library")
    heard_ = raw.get("heard")
    channels = raw.get("channels")
    time = raw.get("listened")
    kept = [_playlist(p) for p in (playlists if isinstance(playlists, list) else [])
            if _is_playlist(p)]  # fmt: skip
    live = {p["id"] for p in kept}
    deleted = raw.get("deleted_playlists")
    return {
        "devices": _devices(raw.get("devices"), live),
        "deleted_playlists": [
            {
                **_playlist(p),
                "deleted_at": p["deleted_at"] if isinstance(p.get("deleted_at"), str) else None,
                "by": "device" if p.get("by") == "device" else "computer",
                "made": _notes(p.get("made"), {p["id"]}),
            }
            for p in (deleted if isinstance(deleted, list) else [])
            if _is_playlist(p) and p["id"] not in live
        ],
        "listened": {
            k: round(float(v), 1)
            for k, v in (time.items() if isinstance(time, dict) else [])
            if isinstance(k, str) and k and _countable(v)
        },
        "channels": {
            k: {
                "name": v["name"],
                "thumbnail": v.get("thumbnail") if isinstance(v.get("thumbnail"), str) else None,
                "since": v.get("since"),
            }
            for k, v in (channels.items() if isinstance(channels, dict) else [])
            if isinstance(k, str) and isinstance(v, dict) and isinstance(v.get("name"), str)
        },
        "heard": {
            k: {"count": v["count"], "last_heard": v.get("last_heard")}
            for k, v in (heard_.items() if isinstance(heard_, dict) else [])
            if isinstance(k, str) and isinstance(v, dict) and isinstance(v.get("count"), int)
        },
        "library": {
            k: {"since": v.get("since") if isinstance(v, dict) else None}
            for k, v in (moved.items() if isinstance(moved, dict) else [])
            if isinstance(k, str) and k
        },
        "favourites": {
            k: {"since": v.get("since") if isinstance(v, dict) else None}
            for k, v in (favourites.items() if isinstance(favourites, dict) else [])
            if isinstance(k, str) and k
        },
        "plays": {
            k: {"count": v["count"], "last_played": v.get("last_played")}
            for k, v in (plays.items() if isinstance(plays, dict) else [])
            if isinstance(k, str) and isinstance(v, dict) and isinstance(v.get("count"), int)
        },
        "playlists": kept,
    }


def _is_playlist(p: object) -> bool:
    return isinstance(p, dict) and isinstance(p.get("id"), str) and isinstance(p.get("name"), str)


def _playlist(p: dict[str, Any]) -> dict[str, Any]:
    """A playlist as it's kept, with only what's well formed."""
    return {
        "id": p["id"],
        "name": p["name"],
        "created_at": p.get("created_at"),
        "track_ids": [t for t in p.get("track_ids") or [] if isinstance(t, str)],
        **({"changed_at": p["changed_at"]} if isinstance(p.get("changed_at"), str) else {}),
    }


def _countable(value: object) -> bool:
    """A total of listening time that can be added to: a real number, not below zero,
    and not more than anyone could have listened (three hundred years)."""
    return isinstance(value, int | float) and not isinstance(value, bool) and 0 <= value <= 1e10


def _devices(raw: object, playlists: set[str]) -> dict[str, Any]:
    """What's kept about paired devices' changes, keeping only what's well formed. The
    note of a playlist a device made goes when the playlist does."""
    raw = raw if isinstance(raw, dict) else {}
    taken = raw.get("taken")
    return {
        "taken": [t for t in (taken if isinstance(taken, list) else []) if isinstance(t, str)],
        "made": _notes(raw.get("made"), playlists),
    }


def _notes(made: object, playlists: set[str]) -> list[dict[str, Any]]:
    """The notes of which device made which of these playlists, well formed only."""
    return [
        {
            "theirs": m["theirs"],
            "playlist": m["playlist"],
            **({"new": True} if m.get("new") is True else {}),
        }
        for m in (made if isinstance(made, list) else [])
        if isinstance(m, dict)
        and isinstance(m.get("theirs"), str)
        and isinstance(m.get("playlist"), str)
        and m["playlist"] in playlists
    ]


def _shown(data: dict[str, Any]) -> dict[str, Any]:
    recent = sorted(data["favourites"].items(), key=lambda kv: kv[1]["since"] or "", reverse=True)
    return {
        "favourites": [track_id for track_id, _ in recent],
        "plays": data["plays"],
        "listened": data["listened"],
        "playlists": data["playlists"],
        # The newest first, as the app lists them; a count stands in for the songs.
        "deleted_playlists": [
            {
                "id": p["id"],
                "name": p["name"],
                "songs": len(p["track_ids"]),
                "deleted_at": p["deleted_at"],
                "by": p["by"],
            }
            for p in reversed(data["deleted_playlists"])
        ],
        "library": sorted(data["library"]),
        "heard": sorted(data["heard"]),
    }


def _now() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
