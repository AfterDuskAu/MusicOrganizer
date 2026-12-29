"""A profile taken to a drive, and brought back (2026-10-12).

The owner's yes to a rule change (CLAUDE.md, rule 2): "Export / Import under Profile",
for moving to another computer, or keeping a copy. An **export** is one new folder, in a
place the owner chose, holding what they ticked:

    export.json                 what's inside (written last: an export without it
                                didn't finish)
    Music/...                   the library's songs, covers and lyrics, as they lie
    Music/Videos/...            the saved music videos
    Videos/...                  the videos kept outside the library
    Movies/...                  the films kept (with Series/ and Anime/; never 18+/)
    records/state.json          the library's own records
    settings/addons.json        the owner's add-ons that need no set-up of their own
    settings/app.json           what the app handed over of its own settings

**No sign-in is ever in an export:** not `accounts.json`, not the paired devices' keys,
and not an add-on whose address carries a set-up of its own (which can hold a key): those
are named in `export.json` as left out, to be set up again by hand.

An **import** reads an export (it's a source: only ever opened for reading) into the
library that's open. Songs come in through `fileops.copy_in`, in one journaled batch
that undo takes back; a song the library has already (the same `MUSICORG_ID`) is left
out, so importing twice adds nothing. Films and videos go where kept ones go
(`fileops.keep_media`). The records are taken only by a library that has none of its
own, so nobody's playlists or play counts are ever written over; and before any file
(2026-12-28: an import cut short at a film, a song played before it was tried again, and
the library had plays of its own by then, so the playlists never came). So are the add-ons
and the app's settings, with the Watchlist and what's watched in them (2026-12-29: a full
disk at a film, or one film that couldn't be read, and they never came, with nothing said):
an import that stops says what it had brought (`ImportStoppedError`). A file of the export
that can't be read is passed over and named, and nothing is begun without room for it.

Everything written goes through `fileops` (the export by `make_export_folder` and
`export_file`), `state` and `config`: this module writes nothing itself.
"""

from __future__ import annotations

import json
import logging
import re
import sqlite3
import threading
import unicodedata
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path, PurePosixPath
from typing import Any

from musicorg import addons, config, fileops, listening, naming, scan, state, tags, tools
from musicorg.errors import (
    IntegrityError,
    MusicOrgError,
    OutsideLibraryError,
    SourceChangedError,
    SourceReadError,
    UserError,
)
from musicorg.index import open_index
from musicorg.library import Library
from musicorg.outside import split_url

log = logging.getLogger(__name__)

FORMAT = 1
PARTS = ("music", "videos", "movies", "records", "settings")
# What's left out of every export, said in its own words in `export.json`.
LEFT_OUT = ("sign-ins", "paired devices")
VIDEO_ENDINGS = naming.KEPT_VIDEO_ENDINGS  # the same kinds the Movies folder lists
AUDIO_ENDINGS = frozenset({".m4a", ".mp3", ".flac", ".ogg", ".opus"})
# The trouble is this one file of the export's: the ones after it are brought all the same.
ITS_OWN = (SourceReadError, SourceChangedError, IntegrityError)


class ImportStoppedError(UserError):
    """An import that stopped part way, with what it had brought (`summary`)."""

    def __init__(self, message: str, summary: dict[str, Any]) -> None:
        super().__init__(message)
        self.summary = summary


# (how many are done, of how many, the one in hand)
Tick = Callable[[int, int, str], None]
File = tuple[Path, PurePosixPath]


def _files(folder: Path, *, leaving_out: Iterable[Path] = ()) -> list[File]:
    """Every file under a folder that isn't junk, with its path inside it, but for what's
    in the folders `leaving_out`."""
    if not folder.is_dir():
        return []
    skips = [other.resolve() for other in leaving_out]
    found: list[File] = []
    for path in sorted(folder.rglob("*")):
        if not path.is_file() or path.is_symlink() or naming.is_junk(path.name):
            continue
        if any(part.startswith(".") for part in path.relative_to(folder).parts):
            continue  # a hidden file or folder (a temp file of a copy under way)
        if any(naming.is_within(path.resolve(), skip) for skip in skips):
            continue
        found.append((path, PurePosixPath(path.relative_to(folder).as_posix())))
    return found


def _is_saved_video(rel: PurePosixPath) -> bool:
    return bool(rel.parts) and rel.parts[0] == naming.VIDEOS_DIR


def _videos_only(files: Iterable[File]) -> list[File]:
    return [(path, rel) for path, rel in files if path.suffix.lower() in VIDEO_ENDINGS]


def gather(lib: Library) -> dict[str, list[File]]:
    """The files each part of an export would hold, with their paths in the export."""
    in_music = _files(lib.paths.music)
    folders = config.media_folders()
    movies, media = folders["movies"], folders["media"]
    # Never the films for adults (2026-10-17): they're only ever listed on the Mac's own 18+
    # page, and an export may be made from a child's profile. Not as videos either, where the
    # videos folder is the Movies folder or holds it (2026-12-29).
    adult = movies / naming.ADULT_DIR
    not_films, not_videos = [adult, media], [adult]
    top, videos_top = movies.resolve(), media.resolve()
    if top != videos_top and naming.is_within(top, videos_top):
        # The Movies folder is in the videos folder: what's in it goes as films, once.
        not_films, not_videos = [adult], [adult, movies]
    return {
        "music": [
            (path, PurePosixPath(naming.MUSIC_DIR) / rel)
            for path, rel in in_music
            if not _is_saved_video(rel)
        ],
        "videos": [
            (path, PurePosixPath(naming.MUSIC_DIR) / rel)
            for path, rel in in_music
            if _is_saved_video(rel)
        ]
        + [
            (path, PurePosixPath("Videos") / rel)
            for path, rel in _videos_only(_files(media, leaving_out=not_videos))
        ],
        "movies": [
            (path, PurePosixPath("Movies") / rel)
            for path, rel in _videos_only(_files(movies, leaving_out=not_films))
        ],
    }


def contents(lib: Library) -> dict[str, Any]:
    """What a profile has to export, part by part: how many files and how big, for the
    app's tick-boxes. Nothing is written."""
    found = gather(lib)
    parts: dict[str, Any] = {
        name: {"files": len(files), "bytes": sum(path.stat().st_size for path, _ in files)}
        for name, files in found.items()
    }
    shown = listening.get(lib)
    parts["records"] = {
        "favourites": len(shown.get("favourites") or []),
        "playlists": len(shown.get("playlists") or []),
    }
    plain, own = _addons_to_export()
    parts["settings"] = {
        "addons": len(plain),
        "addons_left_out": [str(one["name"]) for one in own],
    }
    return {"parts": parts}


def _addons_to_export() -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """The owner's add-ons, in two lots: the ones whose address is the add-on's plain one
    (exported), and the ones set up their own way, whose address carries that set-up and
    may hold a key (left out, and named). In a child's profile, one for adults only is in
    neither: that profile is never told of it (2026-12-24)."""
    plain: list[dict[str, Any]] = []
    own: list[dict[str, Any]] = []
    for one in config.load_addons() or []:
        address = one.get("address")
        if not isinstance(address, str) or (addons.for_child() and addons.is_adult(one)):
            continue
        parts = split_url(address)
        is_plain = parts.path.strip("/") == "manifest.json" and not parts.query
        # A plain one goes as the engine keeps it (what its manifest said: nothing in
        # it is the owner's); of the other kind only the name is ever written down.
        (plain if is_plain else own).append(
            dict(one) if is_plain else {"name": str(one.get("name") or "an add-on")}
        )
    return plain, own


def _forbidden(lib: Library) -> list[Path]:
    """Where an export may never be made: the library itself, and every source folder."""
    banned = [lib.root]
    for source in state.sources(lib.load_state().data).values():
        path = source.get("path")
        if isinstance(path, str) and path:
            banned.append(Path(path))
    return banned


def _today() -> str:
    """This computer's own day (2026-12-30: London's until then, in the morning still yesterday)."""
    return datetime.now().date().isoformat()


def export_profile(
    lib: Library,
    parent: Path,
    *,
    parts: Iterable[str],
    profile: str,
    app: dict[str, Any] | None = None,
    tick: Tick | None = None,
    today: str | None = None,
) -> dict[str, Any]:
    """Write an export of the open library into a new folder inside `parent`, and say
    what went into it. `parts` are the ones ticked (`PARTS`); `app` is what the app
    hands over of its own settings and records, kept as it's given."""
    wanted = _parts(parts)
    forbidden = _forbidden(lib)
    day = today or _today()
    name = f"Bear Media Export {' '.join(profile.split()) or 'Profile'} {day}"
    found = gather(lib)
    todo: list[tuple[str, Path, PurePosixPath]] = [
        (part, path, rel) for part in ("music", "videos", "movies") if part in wanted
        for path, rel in found[part]
    ]  # fmt: skip
    size = sum(path.stat().st_size for _, path, _ in todo)
    if not tools.room_in(Path(parent).expanduser(), size):
        raise UserError(
            f"There isn't room for that there: it takes about {_said_size(size)}, with a "
            "gigabyte to spare. Choose another drive, or take less of the profile."
        )
    folder = fileops.make_export_folder(Path(parent), name, forbidden=forbidden)
    try:
        return _export(
            lib, folder, todo, wanted, forbidden=forbidden, profile=profile, app=app, tick=tick
        )
    except (MusicOrgError, OSError) as exc:
        # Said of the folder too: what's in it looks like an export, and isn't one.
        raise UserError(
            f"{str(exc).rstrip('.')}. The folder it was making, “{folder.name}”, isn't a whole "
            "export: delete it, and export again."
        ) from exc


def _said_size(size: int) -> str:
    return f"{size / 1e9:,.1f} GB" if size >= 1e8 else f"{max(1, round(size / 1e6))} MB"


def _export(
    lib: Library,
    folder: Path,
    todo: list[tuple[str, Path, PurePosixPath]],
    wanted: set[str],
    *,
    forbidden: list[Path],
    profile: str,
    app: dict[str, Any] | None,
    tick: Tick | None,
) -> dict[str, Any]:
    """Fill an export's new folder: its files, its records and settings, and last of all the
    note that says it's a whole one."""
    summary: dict[str, Any] = {part: {"files": 0, "bytes": 0} for part in wanted}
    for done, (part, path, rel) in enumerate(todo):
        if tick is not None:
            tick(done, len(todo), path.name)
        fileops.export_file(path, folder, rel, forbidden=forbidden)
        summary[part]["files"] += 1
        summary[part]["bytes"] += path.stat().st_size
    left_out: list[str] = list(LEFT_OUT)
    if "records" in wanted:
        records = lib.paths.state_file
        if records.is_file():
            fileops.export_file(records, folder, "records/state.json", forbidden=forbidden)
            summary["records"] = {"files": 1, "bytes": records.stat().st_size}
    if "settings" in wanted:
        plain, own = _addons_to_export()
        fileops.export_file(
            _json({"addons": plain}), folder, "settings/addons.json", forbidden=forbidden
        )
        if app is not None:
            fileops.export_file(_json(app), folder, "settings/app.json", forbidden=forbidden)
        summary["settings"] = {"addons": len(plain), "app": app is not None}
        left_out += [f"the add-on {one['name']} (set up again by its own address)" for one in own]
    manifest = {
        "format": FORMAT,
        "made": datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "profile": profile,
        "parts": summary,
        "left_out": left_out,
    }
    # Last: an export with this in it is a whole one.
    fileops.export_file(_json(manifest), folder, fileops.EXPORT_MARK, forbidden=forbidden)
    if tick is not None:
        tick(len(todo), len(todo), "")
    log.info("Exported %s to a folder named %s", ", ".join(sorted(wanted)), folder.name)
    return {"folder": str(folder), **manifest}


def _json(data: Any) -> bytes:
    return (json.dumps(data, indent=1, ensure_ascii=False) + "\n").encode("utf-8")


def _parts(parts: Iterable[str]) -> set[str]:
    wanted = set(parts)
    if not wanted or not wanted <= set(PARTS):
        raise UserError(f"Choose what to take: any of {', '.join(PARTS)}.")
    return wanted


def read_export(folder: Path) -> dict[str, Any]:
    """An export's own account of itself (`export.json`), or UserError when the folder
    isn't an export, didn't finish, or is of a kind this version can't read."""
    mark = Path(folder) / fileops.EXPORT_MARK
    try:
        found = json.loads(mark.read_text(encoding="utf-8"))
    except FileNotFoundError:
        if not Path(folder).is_dir():
            raise UserError(
                f"{Path(folder).name} can't be found. Is the drive it's on still connected?"
            ) from None
        raise UserError(
            f"{Path(folder).name} isn't a Bear Media export (or one that didn't "
            "finish): it has no export.json. Choose the folder an export made."
        ) from None
    except (OSError, ValueError) as exc:
        raise UserError(f"The export's export.json can't be read: {exc}.") from exc
    if not isinstance(found, dict) or found.get("format") != FORMAT:
        raise UserError(
            "That export was made by a newer Bear Media than this one, and can't be "
            "read here. Update the app first."
        )
    return found


def import_profile(
    lib: Library,
    folder: Path,
    *,
    parts: Iterable[str],
    dry_run: bool = False,
    tick: Tick | None = None,
    should_stop: Callable[[], bool] | None = None,
) -> dict[str, Any]:
    """Bring an export into the open library, or (`dry_run`) only say what would come.
    `should_stop` is asked before each song, and as each film is copied (the engine is
    stopping).
    The export is read and never changed. See the module's own words for the rules."""
    wanted = _parts(parts)
    folder = Path(folder).expanduser().absolute()
    manifest = read_export(folder)
    if naming.is_within(folder.resolve(), lib.root.resolve()):
        raise UserError("That export is inside this library's own folder, and can't be imported.")
    result: dict[str, Any] = {
        "profile": manifest.get("profile"),
        "made": manifest.get("made"),
        "dry_run": dry_run,
        "left_out": manifest.get("left_out") or [],
    }
    in_music = _files(folder / naming.MUSIC_DIR)
    library_files = [
        (path, rel)
        for path, rel in in_music
        if ("videos" if _is_saved_video(rel) else "music") in wanted
    ]
    songs = _songs_to_bring(lib, library_files)
    folders = config.media_folders()
    kept: list[tuple[Path, PurePosixPath, Path]] = []
    if "movies" in wanted:
        films = _files(folder / "Movies", leaving_out=[folder / "Movies" / naming.ADULT_DIR])
        kept += [(p, rel, folders["movies"]) for p, rel in _videos_only(films)]
    if "videos" in wanted:
        # An export made before 2026-12-29 may hold films for adults here too (`gather`).
        videos = _files(folder / "Videos", leaving_out=[folder / "Videos" / naming.ADULT_DIR])
        kept += [(p, rel, folders["media"]) for p, rel in _videos_only(videos)]
    films = _films_to_bring(kept)
    if not dry_run:
        _check_room(
            [(lib.paths.music, path) for path, _ in songs.tracks + songs.beside]
            + [(target.parent, path) for path, target in films]
        )
    if "records" in wanted:
        result["records"] = _take_records(lib, folder, dry_run=dry_run)
    if "settings" in wanted:
        result["addons"] = _take_addons(folder, dry_run=dry_run)
        result["app"] = _read_json(folder / "settings" / "app.json")
    unread: list[str] = []  # files of the export's that couldn't be read
    try:
        result.update(
            _bring_in(
                lib, folder, songs, unread, dry_run=dry_run, tick=tick, should_stop=should_stop
            )
        )
        result["films"] = {
            "brought": _keep(
                lib, folder, films, folders, unread, dry_run=dry_run, tick=tick,
                should_stop=should_stop,
            ),
            "already": len(kept) - len(films),
        }  # fmt: skip
    except (MusicOrgError, OSError, sqlite3.Error) as exc:
        raise ImportStoppedError(str(exc), {**result, "unread": unread}) from exc
    result["unread"] = unread
    return result


def _check_room(coming: list[tuple[Path, Path]]) -> None:
    """UserError when a disk hasn't the room for what's coming to it (each one's folder, and
    the file): what an export asks before it's begun (2026-12-29: an import filled the
    library's own disk, and stopped there)."""
    disks: dict[int, tuple[Path, int]] = {}
    for folder, path in coming:
        if config.on_disk_away(folder):
            continue  # the same: it isn't the start-up disk that's to take them
        try:
            disk, size = tools.disk_of(folder), path.stat().st_size
        except OSError:
            continue  # said when it's its turn
        first, so_far = disks.get(disk, (folder, 0))
        disks[disk] = (first, so_far + size)
    for folder, size in disks.values():
        if not tools.room_in(folder, size):
            raise UserError(
                f"There isn't room for that here: it takes about {_said_size(size)}, with a "
                "gigabyte to spare. Make some room, or take less of the export. Nothing has "
                "come in."
            )


def _still_there(export: Path) -> None:
    """UserError when it's the export itself that has gone, and not one file of it that
    can't be read."""
    if not (export / fileops.EXPORT_MARK).is_file():
        raise UserError(
            "The export can't be read any more: is its drive still connected? What had come in "
            "is here. Import it again for the rest."
        )


@dataclass
class _Songs:
    """What an import has to do with the songs of an export."""

    tracks: list[File] = field(default_factory=list)
    beside: list[File] = field(default_factory=list)  # covers and lyrics
    unlisted: list[Path] = field(default_factory=list)  # here, from one cut short, in no list
    already: int = 0


def _songs_to_bring(lib: Library, files: list[File]) -> _Songs:
    """Which songs and saved videos of an export the library hasn't got, by their
    `MUSICORG_ID`, with the covers and lyrics beside them. Nothing is written."""
    with open_index(lib.paths, write=False) as index:
        have = {row.get("musicorg_id") for row in index.library_tracks()}
    found = _Songs()
    for path, rel in files:
        if path.suffix.lower() not in AUDIO_ENDINGS | VIDEO_ENDINGS:
            # A cover or lyrics file comes only where nothing of that name is there yet.
            if not (lib.paths.music / rel).exists():
                found.beside.append((path, rel))
            continue
        try:
            track_id = tags.read_tags(path).musicorg_id
        except (MusicOrgError, OSError):
            track_id = None
        if track_id is not None and track_id in have:
            found.already += 1
        elif _came_in_before(lib.paths.music / rel, path, track_id):
            found.already += 1
            found.unlisted.append(lib.paths.music / rel)
        else:
            found.tracks.append((path, rel))
    return found


def _bring_in(
    lib: Library,
    export: Path,
    songs: _Songs,
    unread: list[str],
    *,
    dry_run: bool,
    tick: Tick | None,
    should_stop: Callable[[], bool] | None = None,
) -> dict[str, Any]:
    """Songs and saved videos into `Music/`, with the covers and lyrics beside them. Each is
    in the library's list as it lands (2026-12-28: they were put there after the last one, so
    an import cut short left songs no list showed, and the next brought every one of them in
    again). One that can't be read is passed over, and named in `unread`."""
    tracks, beside, unlisted = songs.tracks, songs.beside, songs.unlisted
    brought = {"brought": len(tracks), "already": songs.already, "beside": len(beside)}
    summary: dict[str, Any] = {"songs": brought}
    if dry_run or not (tracks or beside or unlisted):
        return summary
    with open_index(lib.paths, write=True) as index:
        index.put_library_tracks(
            scan.song_row(lib, path) for path in unlisted if scan.lists(lib, path)
        )
        if not (tracks or beside):
            return summary
        with fileops.batch(lib, "import") as batch:
            todo, came = tracks + beside, 0  # how many songs landed
            for done, (path, rel) in enumerate(todo):
                if tick is not None:
                    tick(done, len(todo), path.name)
                try:
                    if should_stop is not None and should_stop():
                        raise UserError("The import was stopped.")
                    final = fileops.copy_in(batch, path, rel)
                    if scan.lists(lib, final):
                        index.put_library_tracks([scan.song_row(lib, final)])
                    came += done < len(tracks)
                except ITS_OWN:
                    _still_there(export)
                    log.warning("%s couldn't be read, and was left out", path, exc_info=True)
                    unread.append(path.name)
                    brought["brought" if done < len(tracks) else "beside"] -= 1
                except (MusicOrgError, OSError, sqlite3.Error) as exc:
                    if done == 0 or (tracks and came == 0):
                        raise
                    why = str(exc).rstrip(".")
                    raise UserError(f"{why}. {_part_in(came, len(tracks))}") from exc
            summary["batch_id"] = batch.batch_id
    return summary


def _came_in_before(here: Path, path: Path, track_id: str | None) -> bool:
    """Whether the song at this place in the library, which its index doesn't know, is this
    one of the export's: by its `MUSICORG_ID`, or, with none, by its size."""
    if not here.is_file():
        return False
    if track_id is None:
        return here.stat().st_size == path.stat().st_size
    try:
        return tags.read_tags(here).musicorg_id == track_id
    except MusicOrgError:
        return False


def _part_in(came: int, songs: int) -> str:
    """What an import that stopped part way had brought."""
    which = f"{came} of its {songs} songs" if came < songs else "Its songs"
    return f"{which} had come in, and are in your library. Import it again for the rest."


def _films_to_bring(
    files: list[tuple[Path, PurePosixPath, Path]],
) -> list[tuple[Path, Path]]:
    """Which films and videos of an export aren't in the folders kept ones go in, and where
    each goes. One there already is left: of the same size, by its name as it's kept there,
    a "(2)" after it or not (2026-12-29: one whose name was taken by another film came in
    again as "(2)", "(3)" and so on at every import, and so did one with a "?" in it)."""
    todo: list[tuple[Path, Path]] = []
    for path, rel, root in files:
        target = root / Path(*rel.parts)
        if not _is_kept(target, path):
            todo.append((path, target))
    return todo


def _nfc(name: str) -> str:
    return unicodedata.normalize("NFC", name)


def _is_kept(target: Path, path: Path) -> bool:
    try:
        size = path.stat().st_size
        plain, stem = _nfc(target.stem), naming.safe_component(target.stem)
        names = re.compile(
            f"({re.escape(plain)}|{re.escape(stem)}( \\(\\d+\\))?){re.escape(target.suffix)}",
            re.IGNORECASE,
        )
        return any(
            names.fullmatch(_nfc(one.name)) and one.is_file() and one.stat().st_size == size
            for one in (target.parent.iterdir() if target.parent.is_dir() else ())
        )
    except OSError:
        return False


def _keep(
    lib: Library,
    export: Path,
    todo: list[tuple[Path, Path]],
    folders: dict[str, Path],
    unread: list[str],
    *,
    dry_run: bool,
    tick: Tick | None = None,
    should_stop: Callable[[], bool] | None = None,
) -> int:
    """Films and videos back into the folders kept ones go in, and how many came. One that
    can't be read is passed over, and named in `unread`."""
    if dry_run:
        return len(todo)
    came = 0
    for done, (path, target) in enumerate(todo):
        if tick is not None:  # (2026-12-24: the last song's name stood there all the while)
            tick(done, len(todo), path.name)
        try:
            fileops.keep_media(
                path, target.parent, target.name, cache=export,
                allowed=[folders["movies"], folders["media"]], forbidden=[lib.root],
                should_stop=should_stop,
            )  # fmt: skip
            came += 1
        except (*ITS_OWN, OutsideLibraryError) as exc:
            if isinstance(exc, OutsideLibraryError) and path.is_file():
                raise  # its folder isn't one that films go in; not that the film has gone
            _still_there(export)
            log.warning("%s couldn't be read, and was left out", path, exc_info=True)
            unread.append(path.name)
        except (MusicOrgError, OSError) as exc:
            why = str(exc).rstrip(".")
            raise UserError(
                f"{why}. {came} of its {len(todo)} films and videos had come in. Import it "
                "again for the rest."
            ) from exc
    return came


def _read_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def _has_records(shown: dict[str, Any]) -> bool:
    return any(shown.get(key) for key in ("favourites", "plays", "listened", "playlists"))


def _came_from(theirs: dict[str, Any], mine: dict[str, Any]) -> bool:
    """Whether these records of the library's were an export's: every playlist of it is here
    (or was, and is in Deleted Items), with every song it had played or listened to. With
    none of those in it, its favourites."""
    names = {one["id"] for key in ("playlists", "deleted_playlists") for one in mine[key]}
    lists = theirs.get("playlists")
    listed = (
        {p.get("id") for p in lists if isinstance(p, dict)} if isinstance(lists, list) else set()
    )
    pairs = [(listed, names)]
    for key in ("plays", "listened"):
        had = theirs.get(key)
        pairs.append((set(had) if isinstance(had, dict) else set(), set(mine[key])))
    if not any(had for had, _ in pairs):
        hearts = theirs.get("favourites")
        pairs = [(set(hearts) if isinstance(hearts, dict) else set(), set(mine["favourites"]))]
    return any(had for had, _ in pairs) and all(had <= here for had, here in pairs)


def _take_records(lib: Library, folder: Path, *, dry_run: bool) -> str:
    """The export's favourites, play counts, listening time, playlists and followed
    channels: taken whole by a library that has none of its own (`taken`), and left
    alone by one that has (`kept_own`), so nothing is ever written over. What such a library
    may have all the same, the channels it follows and its deleted playlists among them, is
    kept beside what comes (2026-12-29: it went, with nothing said). One that has them
    from this export already, by an import before, is said so (`here`). `none`: the export
    has no records."""
    found = _read_json(folder / "records" / "state.json")
    theirs = found.get(listening.KEY) if isinstance(found, dict) else None
    if not isinstance(theirs, dict):
        return "none"
    mine = listening.get(lib)
    if _has_records(mine):
        return "here" if _came_from(theirs, mine) else "kept_own"
    if not dry_run:
        with state.edit(lib.paths.state_file) as st:
            st.data[listening.KEY] = _joined(st.data.get(listening.KEY), theirs)
    return "taken"


def _joined(mine: Any, theirs: dict[str, Any]) -> dict[str, Any]:
    """The export's records with the library's own beside them: of one thing both have, the
    library's."""
    both = dict(theirs)
    for key, kept in (mine if isinstance(mine, dict) else {}).items():
        given = theirs.get(key)
        if isinstance(kept, dict) and isinstance(given, dict):
            both[key] = {**given, **kept}
        elif isinstance(kept, list) and isinstance(given, list):
            ids = {one.get("id") for one in kept if isinstance(one, dict)}
            both[key] = kept + [
                one for one in given if not (isinstance(one, dict) and one.get("id") in ids)
            ]
        else:
            both[key] = kept
    return both


def _take_addons(folder: Path, *, dry_run: bool) -> int:
    """The export's add-ons the owner doesn't have yet, added to the end of their list
    as the export recorded them (what each one's manifest said). How many. A list never
    kept on this computer yet (the app hasn't put its own few in it) is left to the app."""
    found = _read_json(folder / "settings" / "addons.json")
    listed = found.get("addons") if isinstance(found, dict) else None
    current = config.load_addons()
    have = {one.get("address") for one in current or []}
    new = [
        dict(one)
        for one in (listed if isinstance(listed, list) else [])
        if isinstance(one, dict)
        and all(isinstance(one.get(key), str) for key in ("address", "id", "name"))
        and one["address"].startswith(("https://", "http://"))
        and one["address"] not in have
    ]
    if new and not dry_run and current is not None:
        config.save_addons(current + new)
    return len(new) if current is not None else 0


class Runner:
    """One export or import at a time, under way on a thread of its own, with how far
    it has got for the app to show. (A library of a few thousand songs is minutes of
    copying: the app can't wait on one answer for it.)"""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._thread: threading.Thread | None = None
        self._working: dict[str, Any] | None = None
        self._last: dict[str, Any] | None = None

    def start(
        self,
        kind: str,
        work: Callable[[Tick], dict[str, Any]],
        finished: Callable[[dict[str, Any]], None] | None = None,
    ) -> None:
        """Begin `work` (an export or an import, given what to call with its progress).
        UserError if one is under way already."""
        with self._lock:
            if self._thread is not None and self._thread.is_alive():
                raise UserError("An export or an import is under way already. Wait for it to end.")
            self._working = {"kind": kind, "done": 0, "total": 0, "name": ""}

            def tick(done: int, total: int, name: str) -> None:
                with self._lock:
                    self._working = {"kind": kind, "done": done, "total": total, "name": name}

            def run() -> None:
                try:
                    ended: dict[str, Any] = {"kind": kind, "ok": True, "summary": work(tick)}
                except ImportStoppedError as exc:  # what it had brought is told of too
                    ended = {
                        "kind": kind, "ok": False, "message": str(exc), "summary": exc.summary,
                    }  # fmt: skip
                except MusicOrgError as exc:
                    ended = {"kind": kind, "ok": False, "message": str(exc)}
                except Exception as exc:  # a fault of ours: said, not swallowed
                    log.exception("The %s stopped", kind)
                    ended = {"kind": kind, "ok": False, "message": f"The {kind} stopped: {exc}"}
                with self._lock:
                    self._working, self._last = None, ended
                if finished is not None:
                    finished(ended)

            self._thread = threading.Thread(target=run, name=f"profile-{kind}", daemon=True)
            self._thread.start()

    def status(self) -> dict[str, Any]:
        with self._lock:
            return {"working": self._working, "last": self._last}

    def wait(self, timeout: float | None = None) -> None:
        thread = self._thread
        if thread is not None:
            thread.join(timeout)
