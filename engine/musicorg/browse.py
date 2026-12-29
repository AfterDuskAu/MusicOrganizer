"""What the app shows (v0.2): the library's tracks with the details a screen needs, and
one track's lyrics. Read-only as far as the library goes: nothing here changes a file.

The details come from each file's tags (rule 1: files are the source of truth) and are
kept in the index beside the size and modified time they were read at, with whether the
song had a `.lrc` and its folder a cover when they were last looked at. **The list is
answered from the index, and the disk is looked at behind it** (2026-12-23: every song,
its `.lrc` and its cover were looked for on the disk before each answer, 5,400 looks for
the owner, 22 s on average on their busy disk, at each opening and after each song that
arrived, and everything else the app asked for waited). `tracks` looks only at the songs
with nothing kept yet and those the engine itself has changed since (`fileops`), so what
the engine does shows at once; `check`, on a thread of its own, looks at all of them, for
what was changed by hand. File → Refresh does that first, then asks for the list.

Paths in and out are relative to the library root with `/` separators, as in the index.

It is also where a library file is read for which version of a song it is (`versions_of`):
its version tag and what its title names, the title read by who named it (`owner_named`,
`read_title`). The video lookup, Discover's "already have", the lyrics lookup and `plan
tidy` all read a library title this way, so they can't disagree. `typed_titles` says which
titles the owner typed themselves in Edit Details (the journal remembers): such a title
is theirs, and the engine neither changes it back nor reads past it to the rip's name.
"""

from __future__ import annotations

import hashlib
import json
import logging
import os
import re
import stat
import threading
import time
import unicodedata
from collections import Counter
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import Any

from musicorg import fileops, listening, naming, tags
from musicorg.errors import AudioError, NotFoundError, OutsideLibraryError
from musicorg.index import Index
from musicorg.library import Library
from musicorg.normalize import Parsed, parse_filename, parse_owner_title, parse_title

log = logging.getLogger(__name__)

DETAILS_VERSION = 3  # raise it when `_details` gains a field, so old rows are read again
# Kept with a song's details, and no reason to read its tags again (2026-12-23): whether it
# had a `.lrc`, and its folder a cover, when they were last looked at; and `GONE`, only on a
# song whose file wasn't there: when that was first seen (Unix time). Details kept before
# that day have neither of the first two, and are looked at once more.
TIMED, FOLDER_COVER, GONE = "timed_lyrics", "folder_cover", "gone"
# What's kept about a file but isn't part of the `Track` shape the app is given.
NOT_SHOWN = ("v", "plain_lyrics", "cover_file", "lyrics_file", TIMED, FOLDER_COVER, GONE)
UNCONFIRMED = "unconfirmed"  # MUSICORG_MATCH of a rip copied in before it was identified
# MUSICORG_MATCH of a rip's copy whose names are the owner's (`owner_named`). No match
# tag at all says the same: an only copy the owner gave no fixes for.
OWNER_NAMED_MATCHES = frozenset({UNCONFIRMED, "manual"})


# A song isn't believed to have gone for good at once (2026-12-23): `Music/` or an artist's
# folder may only be away for a moment, renamed in the Finder or on a disk that's slow to
# come back, and every song in it would be offered, and downloaded, again.
AWAY_FOR_S = 20.0  # its whole folder missing at two looks this far apart: then it's gone
MISSED_LATELY_S = 600.0  # gone for less than this: looked for again soon (`Look.missing`)
STILL_OWNED_S = 86_400.0  # gone for less than this: still one of the owner's songs


def owners(
    lib: Library, rows: list[dict[str, Any]]
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """The songs of the index that are the owner's, and those that aren't any more: the index
    is a cache, and a song whose file has been gone for a day isn't theirs. One gone since
    is, still: at worst it isn't suggested for a day.

    The disk is asked only about the songs gone for longer, in case they're back. A look-up
    of new songs asks this of every one of the owner's songs, and asking the disk about them
    all took three and a half minutes on a busy spinning disk (the owner, 2026-12-21: "been
    over 30 seconds +, 1 minute ... no others loading"). A song deleted in the app has left
    the index already."""
    theirs: list[dict[str, Any]] = []
    gone: list[dict[str, Any]] = []
    for row in rows:
        since = (kept_details(row) or {}).get(GONE)
        owned = since is None or _lately(since, STILL_OWNED_S) or is_there(lib, row)
        (theirs if owned else gone).append(row)
    return theirs, gone


def not_gone(lib: Library, rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """The songs that are there after all, or whose whole folder isn't there now and that
    aren't known to have gone more than a day ago: they may be back in a moment (2026-12-24).
    For a rebuild, which would forget them, and nothing would look for them again; and for a
    song asked for (`songs_of`)."""
    found = []
    for row in rows:
        since = (kept_details(row) or {}).get(GONE)
        song = lib.root.joinpath(*row["rel_path"].split("/"))
        if is_there(lib, row) or (
            not _folder_there(song) and (since is None or _lately(since, STILL_OWNED_S))
        ):
            found.append(row)
    return found


def songs_of(lib: Library, index: Index, video_id: str) -> list[dict[str, Any]]:
    """The library's songs and saved videos from this video, without those deleted in the
    Finder: their rows stay (`GONE`), and a song asked for again was "already in the
    library" for good (2026-12-24). On a drive or in a folder that's away, they're still
    the library's (`not_gone`)."""
    return not_gone(lib, index.library_tracks_with_source_id(video_id))


def is_there(lib: Library, row: dict[str, Any]) -> bool:
    """Whether a song's file is on the disk now. One that can't be asked about is."""
    try:
        lib.root.joinpath(*row["rel_path"].split("/")).stat()
    except (FileNotFoundError, NotADirectoryError):
        return False
    except OSError:
        return True
    return True


def _lately(since: object, within_s: float) -> bool:
    return isinstance(since, int | float) and time.time() - since < within_s


# What was read from the journal, with the state of it that it was read from: reading all
# of it again for each look-up, and each lyrics job, took seconds.
_READ: dict[tuple[str, Path], tuple[object, Any]] = {}
_READING = threading.Lock()


def _from_journal[T](what: str, lib: Library, read: Callable[[], T]) -> T:
    key = (what, lib.paths.journal)
    with _READING:
        stamp = fileops.journal_stamp(lib)
        kept = _READ.get(key)
        if kept is None or kept[0] != stamp or not stamp:
            kept = _READ[key] = (stamp, read())
        return kept[1]


# How far through what the engine has changed (`fileops.changed_since`) each library's list
# has been told: a song changed since is looked at again by the next `tracks`.
_TOLD: dict[Path, int] = {}


def tracks(lib: Library, index: Index) -> list[dict[str, Any]]:
    """Every track in the index whose file is there, as the `Track` shape in
    docs/ENGINE_API.md. `index` must be writable: details read from a file are stored.

    From the index: on the disk, only the songs with nothing kept yet, those the engine has
    changed since the last answer, and those that had gone (they may be back) are looked at.
    What was changed by hand is found by `check`. A song that can't be looked at just now is
    listed as it was."""
    count, changed = fileops.changed_since(lib, _TOLD.get(lib.root, 0))
    touched = {_fold(path) for path in changed}
    found: list[dict[str, Any]] = []
    fresh: list[dict[str, Any]] = []
    folders = _Folders()
    for row in index.library_tracks():
        details = _kept(row)
        if details is None or GONE in details or _concerns(row["rel_path"], touched):
            seen = _seen(lib, row, folders)
            if seen is not None:
                details, now = seen
                if now is not None:
                    fresh.append(now)
        shown = _shown(row, details) if details is not None else None
        if shown is not None:
            found.append(shown)
    index.set_track_details(fresh)
    _TOLD[lib.root] = max(count, _TOLD.get(lib.root, 0))
    if fresh:
        log.info("browse: the details of %d songs kept anew", len(fresh))
    return found


@dataclass(frozen=True)
class Look:
    """What a look at the songs on the disk found: how many the list shows differently for
    it (0: nothing to say, however much was put right in what's kept), and whether any is
    `missing`, or was until lately, and should be looked for again soon."""

    changed: int
    missing: bool


# The folders whose songs a look found missing with them, by library, and when that was first
# seen (`time.monotonic`). Only `check` reads and changes it, and there's one at a time.
_AWAY: dict[Path, dict[str, float]] = {}


def check(
    lib: Library, index: Index, stop: Callable[[], bool], *, only_missing: bool = False
) -> Look | None:
    """Look at every song of the index on the disk, with its `.lrc` and its folder's cover,
    and keep what's found, for the next `tracks` and `owners`. None if `stop` ended it, which
    is asked before each song: nothing is kept then. With `only_missing`, only the songs an
    earlier look missed, or that nothing's kept of.

    A song is only taken as gone when its folder is there without it, or when the whole
    folder was missing at an earlier look too, `AWAY_FOR_S` ago or more. While `Music/`
    itself can't be read, nothing is kept at all.

    `index` is the caller's own connection, on its own thread. What a job of the queue
    changes meanwhile is left to the next `tracks`, which looks at it anyway: what was seen
    of it here may be from before."""
    count, _ = fileops.changed_since(lib)
    began, before = time.monotonic(), _AWAY.get(lib.root, {})
    if not _readable(lib.paths.music):
        return _nothing_kept(lib)
    folders = _Folders()
    away: dict[str, float] = {}
    missing = False
    fresh: list[dict[str, Any]] = []
    differ: set[str] = set()
    for row in index.library_tracks():
        if stop():
            return None
        folder, kept = row["rel_path"].rpartition("/")[0], _kept(row)
        if only_missing and kept is not None and GONE not in kept and folder not in before:
            continue
        seen = _seen(lib, row, folders)
        if seen is None and folder in folders.away:
            away[folder] = before.get(folder, began)
            missing = True
            if began - away[folder] >= AWAY_FOR_S:
                seen = _as_gone(row)
        if seen is None:
            continue  # it couldn't be looked at just now
        details, now = seen
        missing = missing or _lately(details.get(GONE), MISSED_LATELY_S)
        if now is None:
            continue  # it's as it was
        fresh.append(now)
        if _shown(row, details) != (None if kept is None else _shown(row, kept)):
            differ.add(row["rel_path"])
    _, changed = fileops.changed_since(lib, count)
    touched = {_fold(path) for path in changed}
    if stop():
        return None
    if not _readable(lib.paths.music):
        return _nothing_kept(lib)
    _AWAY[lib.root] = away
    stored = index.set_track_details(
        now for now in fresh if not _concerns(now["rel_path"], touched)
    )
    return Look(len(differ & stored), missing)


def _nothing_kept(lib: Library) -> Look:
    log.info("browse: the Music folder can't be read just now: its songs are left as they were")
    _AWAY.pop(lib.root, None)
    return Look(0, missing=True)


def _readable(folder: Path) -> bool:
    try:
        with os.scandir(folder):
            return True
    except OSError:
        return False


def kept_details(row: dict[str, Any]) -> dict[str, Any] | None:
    """The details kept with a row of the index's library table, whatever has become of its
    file since. None when nothing's kept yet."""
    try:
        details = json.loads(row.get("details_json") or "null")
    except ValueError:
        return None
    return details if isinstance(details, dict) else None


def _kept(row: dict[str, Any]) -> dict[str, Any] | None:
    """What the index says of a song, when that's all the list needs: its details with what
    was seen beside it, or that its file has gone. None if the song must be looked at."""
    details = kept_details(row)
    if details is None or GONE in details:
        return details
    whole = details.get("v") == DETAILS_VERSION and all(
        isinstance(details.get(name), bool) for name in (TIMED, FOLDER_COVER)
    )
    return details if whole else None


class _Folders:
    """What one look has seen of the songs' folders."""

    def __init__(self) -> None:
        self.covers: dict[Path, bool | None] = {}  # whether each has a cover (`_is_file`)
        self.away: set[str] = set()  # those that weren't there, where a song was looked for

    def cover(self, folder: Path) -> bool | None:
        if folder not in self.covers:
            self.covers[folder] = _is_file(folder / naming.COVER_NAME)
        return self.covers[folder]


type _Seen = tuple[dict[str, Any], dict[str, Any] | None]


def _seen(lib: Library, row: dict[str, Any], folders: _Folders) -> _Seen | None:
    """A song of the index as it is on the disk now: its details, and what to store of them
    (`Index.set_track_details`), or None there if that's what the index has, or if it isn't
    sure enough to keep. None if the song can't be looked at now, or its whole folder is
    away (then it's in `folders.away`), unless it had gone already."""
    rel = row["rel_path"]
    path = lib.root.joinpath(*rel.split("/"))
    before = kept_details(row) or {}
    now = {name: row[name] for name in ("size", "mtime_ns", "title", "artist", "album")}
    sure = True
    try:
        info = path.stat()
        details = _stored(row, info.st_size, info.st_mtime_ns)
        if details is None:
            details = _details(path, video=naming.is_video_path(rel))
            if details["v"] is None:  # not just now: as it was, and read again next time
                sure = False
                details = before if before.get("v") == DETAILS_VERSION else details
            else:
                now = {name: details[name] for name in ("title", "artist", "album")}
                now |= {"size": info.st_size, "mtime_ns": info.st_mtime_ns}
        beside = {TIMED: _is_file(path.with_suffix(".lrc")),
                  FOLDER_COVER: folders.cover(path.parent)}  # fmt: skip
        if any(before.get(name) is True and there is False for name, there in beside.items()):
            path.stat()  # taken away, or did the whole folder go just then?
    except (FileNotFoundError, NotADirectoryError, NotFoundError):
        if GONE in before:
            return before, None
        if _folder_there(path):
            return _as_gone(row)
        folders.away.add(rel.rpartition("/")[0])
        return None
    except OSError as exc:
        log.info("browse: a song couldn't be looked at: %s", exc)
        return None
    details = {name: value for name, value in details.items() if name != GONE}
    for name, there in beside.items():
        if there is None:  # it couldn't be asked just now: as it was, when that's known
            sure = sure and isinstance(before.get(name), bool)
            there = before.get(name) is True
        details[name] = there
    return _to_store(row, now, details) if sure else (details, None)


def _as_gone(row: dict[str, Any]) -> _Seen:
    """A song whose file isn't there, with when that was first seen."""
    before = kept_details(row) or {}
    now = {name: row[name] for name in ("size", "mtime_ns", "title", "artist", "album")}
    return _to_store(row, now, {GONE: int(time.time()), **before})


def _to_store(row: dict[str, Any], now: dict[str, Any], details: dict[str, Any]) -> _Seen:
    text = json.dumps(details, ensure_ascii=False)
    was = (row["size"], row["mtime_ns"], row.get("details_json"))
    if (now["size"], now["mtime_ns"], text) == was:
        return details, None
    return details, {"rel_path": row["rel_path"], **now, "details_json": text, "was": was}


def _folder_there(song: Path) -> bool:
    """Whether the folder of a song that wasn't found is there, still without it."""
    try:
        song.parent.stat()
    except OSError:
        return False
    return _is_file(song) is False


def _is_file(path: Path) -> bool | None:
    """Whether there's such a file. None when the disk can't say just now: only one that
    really isn't there counts as none."""
    try:
        return stat.S_ISREG(path.stat().st_mode)
    except (FileNotFoundError, NotADirectoryError):
        return False
    except OSError:
        return None


def _shown(row: dict[str, Any], details: dict[str, Any]) -> dict[str, Any] | None:
    """A song as the app is given it (`Track`), from its row and its details alone. None for
    one whose file has gone: it just isn't shown."""
    if GONE in details:
        return None
    rel = row["rel_path"]
    folder, _, name = rel.rpartition("/")
    video = naming.is_video_path(rel)
    # A video's cover is its own picture, inside the file; the folder has none. Nor is the
    # folder's a song's with no album: the first one's picture was shown for every such song
    # by the same artist (2026-12-28). One with no picture inside still shows it.
    beside = details[FOLDER_COVER] and not video
    if beside and details.get("cover_file"):
        beside = naming.shares_cover(PurePosixPath(folder).name)
    return {
        "track_id": row["musicorg_id"],
        "path": rel,
        **{k: v for k, v in details.items() if k not in NOT_SHOWN},
        "title": details["title"] or PurePosixPath(name).stem,
        "duration_s": row["duration_s"],
        "only_copy": bool(row["only_copy"]),
        "source": row["source"],
        "source_id": row["source_id"],
        "video": video,
        "height": details.get("height") if video else None,
        "cover": f"{folder}/{naming.COVER_NAME}" if beside else None,
        "lyrics": "synced" if details[TIMED] else "plain" if details["plain_lyrics"] else "none",
    }


def _concerns(rel: str, touched: set[str]) -> bool:
    """Whether any of these changed files (`_fold`ed) is this song, its `.lrc` or its
    folder's cover."""
    if not touched:
        return False
    folder, _, name = rel.rpartition("/")
    beside = (name, f"{PurePosixPath(name).stem}.lrc", naming.COVER_NAME)
    return any(_fold(f"{folder}/{one}") in touched for one in beside)


def _fold(path: str) -> str:
    return unicodedata.normalize("NFC", path).casefold()


def lyrics(lib: Library, rel_path: str) -> dict[str, str | None]:
    """A track's lyrics: `synced` is the text of its `.lrc`, `plain` the lyrics in its
    tags. Either may be None."""
    path = track_path(lib, rel_path)
    lrc = path.with_suffix(".lrc")
    synced = lrc.read_text(encoding="utf-8", errors="replace") if lrc.is_file() else None
    plain = tags.read_tags(path).lyrics
    return {"synced": synced, "plain": plain if isinstance(plain, str) else None}


def owner_named(source: object, match: object) -> bool:
    """Whether a library file's title is one the owner named, not one YouTube Music gave:
    a copy of their own rip that is still unconfirmed, or kept as an only copy (with
    their fixes: `manual`; without: no match tag at all). `source` and `match` are the
    file's MUSICORG_SOURCE and MUSICORG_MATCH.

    It decides how the title is read (`read_title`). A copy with official details
    (`auto_details`, `user_details`), a replacement (`auto_exact`, `user_confirmed`)
    and a download all carry YouTube Music's own title."""
    return source == "rip_copy" and (match is None or match in OWNER_NAMED_MATCHES)


def read_title(title: str, *, owner: bool) -> Parsed:
    """A library title, parsed for its clean title and the versions it names. A title
    the owner named (`owner`) is read with the reader that knows their mark for a remix:
    "Lost Boy R" is the song "Lost Boy", a remix. An official title never is: YouTube
    Music doesn't write that mark, and a title that happens to end in " R" isn't one."""
    return parse_owner_title(title) if owner else parse_title(title)


def rip_stem(origin_path: str) -> str:
    """The file name, without its extension, of the rip a copy came from. The path may
    have been written on another system, so both kinds of slash count."""
    name = re.split(r"[\\/]", origin_path)[-1]
    return name.rsplit(".", 1)[0] if "." in name else name


def typed_titles(lib: Library) -> dict[str, set[str]]:
    """The titles the owner typed themselves in Edit Details, by the song's MUSICORG_ID.

    Read from the journal: an `edit` batch's tag write that changed the title. An edit
    that was undone doesn't count. Needs no lock, and reads no library file.

    Why it's needed: a copy made before 2026-10-04 got its rip's title with the version
    left out ("Eyes On Fire" for the rip "Eyes On Fire R"), and `plan tidy` puts the
    version back. An owner who takes the R off by hand ends up with the very same title
    and tags. Only the journal can tell the two apart, and a title the owner typed
    stays as they typed it."""
    found = _from_journal("titles", lib, lambda: _typed_titles(lib))
    return {track_id: set(titles) for track_id, titles in found.items()}


def _typed_titles(lib: Library) -> dict[str, set[str]]:
    typed: dict[str, set[str]] = {}
    journal = fileops.read_edits(lib)
    for record in journal.values():
        if record.kind != "edit":
            continue
        undone = {
            op.intent.get("undoes")
            for other in record.undone_by
            for op in journal[other].ops
            if op.status == "done"
        }
        for op in record.ops:
            if op.op != "write_tags" or op.status != "done" or op.op_id in undone:
                continue
            before, after = op.intent.get("before") or {}, op.intent.get("after") or {}
            title, track_id = after.get("title"), after.get("musicorg_id")
            if (
                isinstance(title, str)
                and isinstance(track_id, str)
                and title != before.get("title")
            ):
                typed.setdefault(track_id, set()).add(title)
    return typed


def owner_lyrics(lib: Library) -> set[str]:
    """The songs whose lyrics the owner set by hand in Edit Details (typed, pasted, or
    taken away), by MUSICORG_ID. Read from the journal as `typed_titles` is: an `edit`
    batch that changed a song's lyrics tag, or wrote or set aside its `.lrc`, and wasn't
    undone. A lyrics plan leaves these songs alone (2026-12-07): what the owner put
    right by hand is never looked up again over them.

    And the ones whose lyrics timed by ear they took away, which the journal says nothing
    of (`listening.refuse_lyrics`)."""
    found = set(_from_journal("lyrics", lib, lambda: _owner_lyrics(lib)))
    return found | listening.lyrics_refused(lib)


def _owner_lyrics(lib: Library) -> set[str]:
    owned: set[str] = set()
    journal = fileops.read_edits(lib)
    for record in journal.values():
        if record.kind != "edit":
            continue
        undone = {
            op.intent.get("undoes")
            for other in record.undone_by
            for op in journal[other].ops
            if op.status == "done"
        }
        done = [op for op in record.ops if op.status == "done" and op.op_id not in undone]
        timed = set()
        for op in done:
            side = op.intent.get("dst" if op.op == "write_sidecar" else "src")
            if op.op in ("write_sidecar", "supersede") and isinstance(side, str):
                if side.casefold().endswith(".lrc"):
                    timed.add(PurePosixPath(side).with_suffix(""))
        for op in done:
            if op.op != "write_tags":
                continue
            before, after = op.intent.get("before") or {}, op.intent.get("after") or {}
            track_id, where = after.get("musicorg_id"), op.intent.get("path")
            if not isinstance(track_id, str):
                continue
            if after.get("lyrics") != before.get("lyrics") or (
                isinstance(where, str) and PurePosixPath(where).with_suffix("") in timed
            ):
                owned.add(track_id)
    return owned


def owner_covers(lib: Library) -> set[str]:
    """The songs whose cover the owner chose by hand in Edit Details, by MUSICORG_ID: an `edit`
    batch that changed the picture in the file and wasn't undone. Find Missing Covers leaves
    them alone (2026-12-25): one that isn't square isn't a converter's video frame."""
    return set(_from_journal("covers", lib, lambda: _owner_covers(lib)))


def _owner_covers(lib: Library) -> set[str]:
    chosen: set[str] = set()
    journal = fileops.read_edits(lib)
    for record in journal.values():
        if record.kind != "edit":
            continue
        undone = {
            op.intent.get("undoes")
            for other in record.undone_by
            for op in journal[other].ops
            if op.status == "done"
        }
        for op in record.ops:
            if op.op != "write_tags" or op.status != "done" or op.op_id in undone:
                continue
            before, after = op.intent.get("before") or {}, op.intent.get("after") or {}
            track_id = after.get("musicorg_id")
            if isinstance(track_id, str) and after.get("cover") != before.get("cover"):
                chosen.add(track_id)
    return chosen


def typed_by_owner(typed: dict[str, set[str]], track_id: object, title: object) -> bool:
    """Whether this song's title is one the owner typed in Edit Details (`typed` is
    `typed_titles`' answer)."""
    return isinstance(track_id, str) and isinstance(title, str) and title in typed.get(track_id, ())


def versions_of(found: tags.TrackTags, lib: Library | None = None) -> tuple[str, ...]:
    """What a library file's own tags say about which version of a song it is ("remix",
    "remix:somebody", "live"…): its version tag, and what its title names
    (`read_title`).

    A copy that is still unconfirmed, with no version tag and a title that names no
    version, is read by the name of the rip it came from instead. That covers a copy
    made before 2026-10-04, whose title lost the version its rip names until `plan tidy`
    puts it back, and a copy whose rip's name was too hard to read to trust (it keeps
    the rip's own title and gets no version tag). No other copy is read that way: once
    a song is found, or its file says which version it is, the rip's old name says
    nothing more about it.

    Nor does it once the owner has typed the title themselves (with `lib`, so the
    journal can be asked: `typed_titles`). Taking the R off "Cooler Than Me R" in Edit
    Details says it isn't a remix, and the rip's name mustn't say otherwise."""
    tokens = list(found.version) if isinstance(found.version, list) else []
    if isinstance(found.title, str) and found.title:
        owner = owner_named(found.source, found.match)
        tokens += read_title(found.title, owner=owner).version_tokens
    origin = found.origin_path
    if found.match == UNCONFIRMED and not tokens and isinstance(origin, str) and origin:
        named = parse_filename(rip_stem(origin)).version_tokens
        # The journal is read only when it matters: the rip names a version the file
        # doesn't.
        if named and not (
            lib is not None and typed_by_owner(typed_titles(lib), found.musicorg_id, found.title)
        ):
            tokens += named
    return tuple(dict.fromkeys(tokens))


def version_tokens(lib: Library, rel_path: str) -> tuple[str, ...]:
    """Which version of a song a library file is, as `versions_of` reads its tags."""
    return versions_of(tags.read_tags(track_path(lib, rel_path)), lib)


def row_match(row: dict[str, Any]) -> str | None:
    """A library track's MUSICORG_MATCH, as the index knows it: from the details read
    off the file's own tags when the row has them, else from its `match` column. The
    column was added on 2026-10-01 and is empty on rows written before that, whatever
    their tags say; the details hold what the tags said."""
    details = kept_details(row) or {}
    found = details["match"] if "match" in details else row.get("match")
    return found if isinstance(found, str) and found else None


def artist_genre(index: Index, artists: tuple[str, ...] | list[str]) -> str | None:
    """The genre the owner's own songs by these artists are tagged with: the commonest
    one, counting only songs that came from the owner's files (a downloaded song's
    genre may itself have been worked out this way). None if they have none. It's what
    a newly downloaded song by the artist is filed under."""
    from musicorg.youtube import artist_key

    wanted = {key for key in (artist_key(name) for name in artists) if key}
    if not wanted:
        return None
    found: Counter[str] = Counter()
    for row in index.library_tracks():
        if row["source"] in tags.DOWNLOAD_SOURCES and row.get("match") is None:
            continue  # a download
        credit = f" {artist_key(row.get('artist') or '')} "
        if not any(f" {key} " in credit for key in wanted):
            continue
        try:
            details = json.loads(row.get("details_json") or "{}")
        except ValueError:
            continue
        genre = details.get("genre") if isinstance(details, dict) else None
        if isinstance(genre, str) and genre.strip():
            found[genre.strip()] += 1
    return max(found, key=lambda genre: (found[genre], genre)) if found else None


def track_path(lib: Library, rel_path: str) -> Path:
    """The audio file a library-relative path names. It must be inside Music/."""
    path = lib.root.joinpath(*rel_path.replace("\\", "/").split("/")).resolve()
    if not naming.is_within(path, lib.paths.music.resolve()):
        raise OutsideLibraryError("That file isn't in the library's Music folder.", rel_path)
    if not path.is_file() or not naming.is_audio_name(path.name):
        raise NotFoundError("That song isn't in the library any more.")
    return path


def details(
    row: dict[str, Any], path: Path, info: os.stat_result, *, video: bool = False
) -> dict[str, Any]:
    """What's known about one library file, for a caller that only reads (`sharing`): the
    index's details if the file hasn't changed since they were read, else read from the
    file now. Nothing is stored."""
    return _stored(row, info.st_size, info.st_mtime_ns) or _details(path, video=video)


def inside(path: Path, part: str) -> bytes | None:
    """A file's own cover (`part` "cover") or plain lyrics ("lyrics"), taken out of its
    tags: the very bytes `cover_file` and `lyrics_file` in its details measure. None if
    it has none."""
    found = tags.read_tags(path)
    if part == "cover":
        return found.cover if isinstance(found.cover, bytes) else None
    words = found.lyrics
    return words.encode("utf-8") if isinstance(words, str) and words else None


def _measured(data: bytes, kind: str) -> dict[str, Any]:
    """Something inside a file's tags, as the file it would be if taken out: how many
    bytes, a version that changes when they do, and what kind of file."""
    return {"size": len(data), "version": hashlib.sha256(data).hexdigest()[:16], "type": kind}


def _stored(row: dict[str, Any], size: int, mtime_ns: int) -> dict[str, Any] | None:
    if (row["size"], row["mtime_ns"]) != (size, mtime_ns):
        return None
    details = kept_details(row)
    return details if details is not None and details.get("v") == DETAILS_VERSION else None


def _details(path: Path, *, video: bool = False) -> dict[str, Any]:
    """What a song's file says. Its `v` is None when its tags couldn't be read, so that
    nothing keeps them (2026-12-25: a disk's error while a song was read left it with no
    name and no artist until its file changed)."""
    found = tags.read_tags(path)
    read = not any(tags.NOT_READ in warning for warning in found.warnings)
    height = None
    if video:
        try:
            height = tags.probe(path).height
        except (AudioError, NotFoundError):
            height = None

    def text(value: object) -> str | None:
        return value if isinstance(value, str) and value else None

    def number(value: object) -> int | None:
        return value if isinstance(value, int) and not isinstance(value, bool) else None

    return {
        "v": DETAILS_VERSION if read else None,
        "title": text(found.title),
        "artist": text(found.artist),
        "album_artist": text(found.album_artist),
        "album": text(found.album),
        "year": number(found.year),
        "track": number(found.track),
        "disc": number(found.disc),
        "genre": text(found.genre),
        "explicit": found.explicit is True,
        "match": text(found.match),
        "acquired": text(found.acquired),
        "format": text(found.source_format),
        "bitrate_kbps": number(found.source_bitrate),
        "embedded_cover": isinstance(found.cover, bytes),
        "plain_lyrics": text(found.lyrics) is not None,
        # The cover and the plain lyrics inside the file, measured, so that they can be
        # listed as files of their own without opening the song again (`sharing`).
        "cover_file": _measured(found.cover, "png" if found.cover_mime == tags.PNG else "jpg")
        if isinstance(found.cover, bytes) and found.cover
        else None,
        "lyrics_file": _measured(found.lyrics.encode("utf-8"), "txt")
        if text(found.lyrics) is not None
        else None,
        **({"height": height} if video else {}),  # only a video's row carries it
    }
