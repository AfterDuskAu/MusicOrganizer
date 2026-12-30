"""A playlist saved as a file, for imports: the way in for Amazon Music, for the Mac's
Music app, and for Spotify without a sign-in.

Amazon Music has no way to read someone's playlists from outside and no export of its
own. What its listeners can do is have a service such as TuneMyMusic or Soundiiz save
a playlist as a file. This module reads such a file, and any other playlist file of
these kinds, whichever service it came from:

- **CSV** (or tab- or semicolon-separated): a header row, then a song a row. The columns
  are found by name, in any order: the song's (`Track name`, `Title`, `Song`, …), the
  artist's (`Artist name`, `Artist`, …), and if they're there the album's, the length
  (`Duration`: seconds, milliseconds or 3:45) and the playlist's (`Playlist name`).
  A file holding several playlists gives their names, and the songs of one of them.
- **Text**: a song a line, `Artist - Title`. A line with no " - " is a title alone.
- **M3U / M3U8**: `#EXTINF:215,Artist - Title` lines. Where a song has none, its file's
  name stands in ("Artist - Title.mp3"). Some players write "Title - Artist" instead;
  where the song's file is in a folder named after one of the two (the Music app keeps
  its songs in a folder for each artist), that one is the artist.
- **The Mac's Music app** (2026-12-23, the owner: "import music from imusic"): what its
  File → Library → Export Playlist and Export Library save. Its text file is a table of
  tabs in UTF-16 with the old Mac line ends (a lone carriage return), its columns Name,
  Artist, Album and Time; its M3U is as above; and its XML is a property list, which
  holds every playlist of a library (`_from_music_xml`): each is offered by its name,
  the library's own lists of everything (Music, Movies…) and folders left out but the
  whole library, offered last. Podcasts, films, TV episodes and audiobooks are left out.
- **Spotify's own "Download your data"** (2026-12-23): the zip Spotify sends, or a file
  from it (`_from_spotify`). Its playlists (`Playlist1.json`, each playlist by its
  name, a song saved from the owner's own files included), Liked Songs
  (`YourLibrary.json`), and what they've listened to (`StreamingHistory_music_0.json`,
  or the extended history's `Streaming_History_Audio_….json`) as one list, Most Played
  on Spotify: every song heard for 30 seconds or more, the longest listened to first.
  Nothing needs a sign-in or Premium. A zip is only read, member by member, and only
  those files of it.

The file is the owner's own, anywhere on their computer: it's opened read-only, never
changed, and nothing of where it was is kept (only its name, as the playlist's name
when the file doesn't give one). No header names were checked against a real export
from Amazon Music: the columns are looked for by every name such exports are known to
use, and a file with none of them says which it needs.

**The way out (2026-10-11): `export`** saves one of the library's own playlists as an
M3U8 file, where the owner chose, for another player to open: the songs' files by where
they are on this computer, in the playlist's order. It's an export the owner asked for,
so it's written by `fileops.write_export`, which never writes over a file and refuses
the library's own folders and the sources. The songs themselves are only named.
"""

from __future__ import annotations

import csv
import io
import json
import plistlib
import re
import threading
import unicodedata
import zipfile
from collections.abc import Iterable
from pathlib import Path, PurePosixPath, PureWindowsPath
from typing import Any
from urllib.parse import unquote, unquote_plus

from musicorg import fileops, listening, scan
from musicorg.errors import NotFoundError, UserError
from musicorg.index import open_index
from musicorg.library import Library
from musicorg.outside import whole_number

KINDS = (".csv", ".tsv", ".txt", ".m3u", ".m3u8", ".xml", ".json", ".zip")
MAX_BYTES = 5_000_000
# A whole library exported from the Music app, and Spotify's files, are far bigger than
# a playlist: about 3 KB a song in the one, and a year of listening in the other.
MAX_BYTES_OF = {".xml": 150_000_000, ".json": 60_000_000, ".zip": 200_000_000}
MAX_ZIP_READ = 300_000_000  # all the files read out of one zip, unpacked
MAX_TRACKS = 3000
# Column names, as `_column` spells them, the likeliest first.
TITLE_COLUMNS = ("track name", "track title", "song name", "song title", "title", "song",
                 "track", "name")  # fmt: skip
ARTIST_COLUMNS = ("artist name s", "artist name", "artist names", "artists", "artist",
                  "track artist", "album artist")  # fmt: skip
ALBUM_COLUMNS = ("album name", "album title", "album")
LENGTH_COLUMNS = ("duration ms", "duration", "length", "time")
PLAYLIST_COLUMNS = ("playlist name", "playlist")
EXTINF = re.compile(r"#EXTINF:\s*(-?\d+(?:\.\d+)?)?[^,]*,(.*)")
CLOCK = re.compile(r"(?:(\d+):)?(\d{1,2}):(\d{2})(?:\.\d+)?")
TRACK_NUMBER = re.compile(r"^(?:\d+-)?\d{1,3}[ .]+")  # "01 Title", "1-01 Title"
# The Music app's own lists, which aren't playlists anyone made: a "Distinguished Kind"
# marks them (Music, Movies, TV Shows, Podcasts, Audiobooks, Purchased…).
MUSIC_XML_LEFT_OUT = ("Podcast", "Movie", "TV Show", "Audiobook", "iTunesU")
# Spotify's data export: which of a zip's files are read, by their names.
SPOTIFY_PLAYLISTS = re.compile(r"playlist\d*\.json", re.I)
SPOTIFY_LIBRARY = re.compile(r"yourlibrary\.json", re.I)
SPOTIFY_HISTORY = re.compile(
    r"(streaminghistory(_music)?_?\d*|streaming_history_audio.*|endsong_?\d*)\.json", re.I
)
HEARD_MS = 30_000  # Spotify counts a play from 30 seconds; the history keeps shorter ones too
FILE = "file"  # where a track of an M3U is, until its own id has been looked up by it
LIKED_SONGS = "Liked Songs"
MOST_PLAYED = "Most Played on Spotify"

# The last file read, kept while it hasn't changed: a whole library's XML takes seconds to
# read, and choosing another of its playlists reads the same file again.
_last: tuple[tuple[str, int, int], dict[str, list[dict[str, Any]]]] | None = None
_last_lock = threading.Lock()


def read(path: Path, playlist: str | None = None, lib: Library | None = None) -> dict[str, Any]:
    """The playlist in a file: `{name, tracks, more, playlists}`. `tracks` are import
    tracks (a title, artists, and the album and length if the file has them);
    `playlists` names every playlist in a file that holds several, else it's empty, and
    `playlist` chooses which of them (the first, if not given).

    An M3U names each song's file: one that's a song or a saved video of the library `lib`
    is that one, whatever it's called there, and has its id (`track_id`). (2026-12-30: a
    playlist saved from Bear Media and read back in downloaded its own saved videos as
    songs, and didn't find the owner's own unidentified rips.) Where a file is, is never in
    the answer."""
    path = Path(path)
    kind = path.suffix.lower()
    if kind not in KINDS:
        raise UserError(
            "That isn't a playlist file Bear Media reads. Choose a CSV, a text file "
            "(.txt), an M3U playlist, an XML file from the Music app, or Spotify's data "
            "(its zip, or a .json file from it)."
        )
    lists = _lists(path, kind)
    named = [name for name in lists if name]
    if playlist is not None and playlist not in lists:
        raise UserError("That file has no playlist of that name.")
    chosen = playlist if playlist is not None else next(iter(lists), "")
    tracks = lists.get(chosen, [])
    if not tracks:
        raise UserError("No songs could be read from that file.")
    return {
        "name": chosen or path.stem.strip() or "Imported Playlist",
        "tracks": _with_own_ids(tracks[:MAX_TRACKS], lib),
        "more": len(tracks) > MAX_TRACKS,
        "playlists": named if len(named) > 1 else [],
    }


def _with_own_ids(tracks: list[dict[str, Any]], lib: Library | None) -> list[dict[str, Any]]:
    """The tracks without the files they named, and with the library's own id for each whose
    file is one of its songs or saved videos."""
    ids: dict[str, str] = {}
    root = ""
    if lib is not None and any(track.get(FILE) for track in tracks):
        root = _composed(lib.root.as_posix()).rstrip("/") + "/"
        with open_index(lib.paths, write=False) as index:
            for row in index.library_tracks():
                if row["musicorg_id"]:
                    ids[_composed(row["rel_path"])] = row["musicorg_id"]
    found = []
    for track in tracks:
        named = _composed(track.get(FILE) or "")
        mine = ids.get(named.removeprefix(root)) if root and named.startswith(root) else None
        kept = {key: value for key, value in track.items() if key != FILE}
        found.append({**kept, "track_id": mine} if mine else kept)
    return found


def _composed(words: str) -> str:
    """A path's letters in one form: a Mac's disk and another program may write "é" in two."""
    return unicodedata.normalize("NFC", words)


def _lists(path: Path, kind: str) -> dict[str, list[dict[str, Any]]]:
    """Every playlist in the file, by name ("" for a file that names none), in the
    file's order. The file is opened read-only: it's the owner's, outside the library."""
    global _last
    try:
        found = path.stat()
        if found.st_size > MAX_BYTES_OF.get(kind, MAX_BYTES):
            most = MAX_BYTES_OF.get(kind, MAX_BYTES) // 1_000_000
            raise UserError(f"That file is too big to be a playlist (over {most} MB).")
        key = (str(path), found.st_size, found.st_mtime_ns)
        with _last_lock:
            if _last is not None and _last[0] == key:
                return _last[1]
        if kind == ".zip":
            lists = _from_zip(path)
        else:
            with path.open("rb") as handle:
                data = handle.read(MAX_BYTES_OF.get(kind, MAX_BYTES) + 1)
            lists = _from_bytes(data, kind)
    except OSError:
        raise UserError("That file couldn't be opened. Is it still where it was?") from None
    with _last_lock:
        _last = (key, lists)
    return lists


def _from_bytes(data: bytes, kind: str) -> dict[str, list[dict[str, Any]]]:
    if kind == ".xml":
        return _from_music_xml(data)
    if kind == ".json":
        return _from_spotify([("file.json", data)])
    text = _decoded(data)
    if kind in (".m3u", ".m3u8"):
        return {_m3u_name(text): _from_m3u(text)}
    if kind == ".txt" and not _has_header(text):
        return {"": _from_lines(text)}
    return _from_table(text, tab=kind == ".tsv")


def export(lib: Library, playlist_id: str, path: Path) -> dict[str, Any]:
    """Save a playlist of the library's as an M3U8 file at `path`, and say what was
    saved: `{path, songs, left_out}`. `path` is the file as written (with " (2)" in its
    name if that name was taken: nothing is ever written over), `songs` how many are in
    it, and `left_out` how many of the playlist's songs have no file in the library any
    more.

    Each song is two lines, as every player of such files reads them: its length in
    seconds with "Artist - Title", then its file, by its whole path on this computer
    (the file is outside the library, so a path from the library's folder would mean
    nothing to it). UTF-8, which is what the "8" of M3U8 says."""
    if path.suffix.lower() not in (".m3u8", ".m3u"):
        raise UserError("A playlist is saved as an .m3u8 file: give the file's name that ending.")
    found = next((p for p in listening.get(lib)["playlists"] if p["id"] == playlist_id), None)
    if found is None:
        raise NotFoundError("That playlist doesn't exist any more.")
    with open_index(lib.paths, write=False) as index:
        rows = index.library_tracks()
        sources = list(scan.source_folders(lib, index).values())
    files: dict[str, dict[str, Any]] = {}
    for row in rows:  # a saved video has an id of its own, and is in the playlist by it
        if row["musicorg_id"]:
            files.setdefault(row["musicorg_id"], row)
    lines = ["#EXTM3U", "#PLAYLIST:" + _one_line(found["name"])]
    songs = 0
    for track_id in found["track_ids"]:
        row = files.get(track_id)
        file = lib.root.joinpath(*row["rel_path"].split("/")) if row else None
        if row is None or file is None or not file.is_file():
            continue
        title = row["title"] or file.stem
        words = f"{row['artist']} - {title}" if row["artist"] else title
        length = round(row["duration_s"]) if row["duration_s"] else -1
        lines += [f"#EXTINF:{length},{_one_line(words)}", str(file)]
        songs += 1
    data = ("\n".join(lines) + "\n").encode("utf-8")
    written = fileops.write_export(lib, path, data, sources=sources, what="A playlist")
    return {"path": str(written), "songs": songs, "left_out": len(found["track_ids"]) - songs}


def _one_line(words: str) -> str:
    """Words for one line of a playlist file: a name with a line break in it would
    start a line of its own, and be read as a file."""
    return " ".join(words.split())


def _decoded(data: bytes) -> str:
    """The file's text, its lines ended the one way. Exports are UTF-8 (some with a mark
    at the start), UTF-16 when a spreadsheet or the Music app saved them as "Unicode
    text" (with or without the mark), or an older Windows encoding. The Music app ends
    its lines with a lone carriage return, as Macs did before macOS."""
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        text = data.decode("utf-16", errors="replace")
    elif len(data) >= 4 and data[1:4:2] == b"\x00\x00" and data[0:4:2] != b"\x00\x00":
        text = data.decode("utf-16-le", errors="replace")  # no mark: plain letters, then 0
    elif len(data) >= 4 and data[0:4:2] == b"\x00\x00" and data[1:4:2] != b"\x00\x00":
        text = data.decode("utf-16-be", errors="replace")
    else:
        try:
            text = data.decode("utf-8-sig")
        except UnicodeDecodeError:
            text = data.decode("cp1252", errors="replace")
    return text.replace("\r\n", "\n").replace("\r", "\n")


def _column(name: str) -> str:
    """A header as it's compared: "Artist Name(s)" and "artist_name_s" are the same."""
    return " ".join(re.sub(r"[^a-z0-9]+", " ", name.lower()).split())


def _name(name: str) -> str:
    """A song's or an artist's name as it's compared: case and punctuation aside, in any
    script ("米津玄師" stays itself; `_column` keeps only a to z and digits)."""
    folded = unicodedata.normalize("NFKC", name).casefold()
    return " ".join("".join(ch if ch.isalnum() else " " for ch in folded).split())


def _pick(header: list[str], wanted: tuple[str, ...]) -> int | None:
    for name in wanted:
        if name in header:
            return header.index(name)
    return None


def _dialect(first_line: str, tab: bool) -> str:
    if tab:
        return "\t"
    counts = {mark: first_line.count(mark) for mark in ("\t", ";", ",")}
    best = max(counts, key=lambda mark: counts[mark])
    return best if counts[best] else ","


def _has_header(text: str) -> bool:
    """Whether a .txt file is really a table: its first line names a title column and
    is separated like one."""
    first = text.lstrip().split("\n", 1)[0]
    mark = _dialect(first, tab=False)
    header = [_column(cell) for cell in next(csv.reader([first], delimiter=mark), [])]
    return len(header) > 1 and _pick(header, TITLE_COLUMNS) is not None


def _from_table(text: str, *, tab: bool) -> dict[str, list[dict[str, Any]]]:
    """Songs by playlist name ("" for a file that names none), in the file's order."""
    body = text.lstrip()
    mark = _dialect(body.split("\n", 1)[0], tab)
    rows = csv.reader(io.StringIO(body, newline=""), delimiter=mark)
    try:
        header = [_column(cell) for cell in next(rows, [])]
        title_at = _pick(header, TITLE_COLUMNS)
        if title_at is None:
            raise UserError(
                "That file has no column for the songs' names. Its first row should name "
                "the columns, with one called Title or Track name, and one called Artist."
            )
        artist_at = _pick(header, ARTIST_COLUMNS)
        album_at = _pick(header, ALBUM_COLUMNS)
        length_at = _pick(header, LENGTH_COLUMNS)
        in_ms = length_at is not None and header[length_at].endswith("ms")
        playlist_at = _pick(header, PLAYLIST_COLUMNS)
        lists: dict[str, list[dict[str, Any]]] = {}
        for row in rows:
            title = _cell(row, title_at)
            if not title:
                continue
            lists.setdefault(_cell(row, playlist_at), []).append(
                _track(
                    title,
                    _cell(row, artist_at),
                    _cell(row, album_at),
                    _seconds(_cell(row, length_at), in_ms),
                )
            )
    except csv.Error:
        raise UserError("That file couldn't be read as a table of songs.") from None
    return lists


def _cell(row: list[str], at: int | None) -> str:
    return row[at].strip() if at is not None and at < len(row) else ""


def _from_lines(text: str) -> list[dict[str, Any]]:
    """A song a line: "Artist - Title"."""
    tracks = []
    for line in text.splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            tracks.append(_named(line, None))
    return tracks


def _m3u_name(text: str) -> str:
    """The playlist's own name, if its file says it (#PLAYLIST:, as `export` writes it): a
    second copy saved as "Morning (2)" is still Morning."""
    for line in text.splitlines():
        if line.strip().upper().startswith("#PLAYLIST:"):
            return " ".join(line.strip()[len("#PLAYLIST:") :].split())
    return ""


def _from_m3u(text: str) -> list[dict[str, Any]]:
    tracks = []
    waiting: tuple[str, int | None] | None = None  # an #EXTINF line's song, until its file's line
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        info = EXTINF.fullmatch(line)
        if info is not None:
            length = round(float(info.group(1))) if info.group(1) else None
            waiting = (info.group(2).strip(), length if length and length > 0 else None)
            continue
        if line.startswith("#"):
            continue
        pure = _file_of(line)
        if waiting is not None and waiting[0]:
            tracks.append({**_named(*waiting, file=pure), FILE: pure.as_posix()})
        elif pure.stem:
            # The file's own name, without its folders: "Artist - Title.mp3".
            named = _named(pure.stem, waiting[1] if waiting else None)
            tracks.append({**named, FILE: pure.as_posix()})
        waiting = None
    return tracks


def _file_of(line: str) -> PurePosixPath | PureWindowsPath:
    """A playlist line's file, as a path to read names from (never opened): a path on a
    Mac, on Windows, or a file:// address."""
    if line.lower().startswith("file://"):
        # (Not as a web address: "[2019] Album" is no server, "Track #1" no place on a page.)
        line = unquote(re.sub(r"^file://(?:localhost)?", "", line, flags=re.I))
    return PureWindowsPath(line) if "\\" in line else PurePosixPath(line)


def _named(
    words: str, length: int | None, file: PurePosixPath | PureWindowsPath | None = None
) -> dict[str, Any]:
    """A song from "Artist - Title"; words with no " - " are a title alone. With the
    song's file, "Title - Artist" is told apart: the artist is the side its file's
    folders are named after, or the title the side its file is named after."""
    artist, dash, title = words.partition(" - ")
    if not dash or not title.strip():
        return _track(words.strip(), "", "", length)
    if file is not None:
        first, _, last = words.rpartition(" - ")  # a title may have " - " in it too
        if _title_first(first, last, file):
            return _track(first.strip(), last.strip(), "", length)
    return _track(title.strip(), artist.strip(), "", length)


def _title_first(first: str, last: str, file: PurePosixPath | PureWindowsPath) -> bool:
    """Whether "first - last" is a title and then its artist, by the song's file: the
    Music app keeps a song as `<Artist>/<Album>/<01 Title>.m4a`."""
    folders = {_name(part) for part in file.parts[:-1]}
    name = _name(TRACK_NUMBER.sub("", file.stem))
    one, other = _name(first), _name(last)
    if not one or not other or one == other:
        return False
    if name == other and name != one:
        return False  # its file is named after the title, whatever its album is called (2026-12-30)
    if other in folders and one not in folders:
        return True
    return name == one and name != other


def _from_music_xml(data: bytes) -> dict[str, list[dict[str, Any]]]:
    """The playlists in an XML file the Music app saved (Export Playlist, or Export
    Library for every one): a property list of `Tracks`, by their ids, and `Playlists`,
    each naming its tracks by id. Playlists anyone made come first, in the file's order,
    a smart playlist among them; the app's own lists and folders are left out, but for
    the whole library ("Library"), offered last."""
    try:
        plist = plistlib.loads(data)
    except Exception:  # plistlib raises several kinds, all meaning the same here
        raise UserError(
            "That XML file couldn't be read. Save it again from the Music app: File → "
            "Library → Export Playlist (or Export Library), with the format XML."
        ) from None
    if not isinstance(plist, dict) or not isinstance(plist.get("Playlists"), list):
        raise UserError("That XML file isn't one the Music app saved: it has no playlists in it.")
    known = plist.get("Tracks") if isinstance(plist.get("Tracks"), dict) else {}
    songs: dict[str, dict[str, Any]] = {}
    for key, raw in known.items():
        song = _music_xml_song(raw)
        if song is not None:
            songs[str(key)] = song
    made: list[tuple[str, list[dict[str, Any]]]] = []
    whole: tuple[str, list[dict[str, Any]]] | None = None
    for raw in plist["Playlists"]:
        if not isinstance(raw, dict) or raw.get("Folder"):
            continue
        name = raw.get("Name") if isinstance(raw.get("Name"), str) else ""
        items = raw.get("Playlist Items") if isinstance(raw.get("Playlist Items"), list) else []
        tracks = [
            songs[str(item.get("Track ID"))]
            for item in items
            if isinstance(item, dict) and str(item.get("Track ID")) in songs
        ]
        if raw.get("Master"):
            whole = (" ".join(name.split()) or "Library", tracks)
        elif "Distinguished Kind" not in raw and tracks:
            made.append((" ".join(name.split()) or "Playlist", tracks))
    if whole is not None and whole[1]:
        made.append(whole)
    if not made and songs:  # an export of one playlist whose list was left empty
        made.append(("Library", list(songs.values())))
    return _unique(made)


def _music_xml_song(raw: Any) -> dict[str, Any] | None:
    """One of the Music app's tracks, if it's music: a song or a music video."""
    if not isinstance(raw, dict) or any(raw.get(left) for left in MUSIC_XML_LEFT_OUT):
        return None
    kind = raw.get("Kind") if isinstance(raw.get("Kind"), str) else ""
    if "book" in kind.lower() or "voice memo" in kind.lower():
        return None
    title = raw.get("Name")
    if not isinstance(title, str) or not title.strip():
        return None
    artist = raw.get("Artist") if isinstance(raw.get("Artist"), str) else ""
    album = raw.get("Album") if isinstance(raw.get("Album"), str) else ""
    total = raw.get("Total Time")
    length = (
        round(total / 1000)
        if isinstance(total, int) and not isinstance(total, bool) and total > 0
        else None
    )
    song = _track(" ".join(title.split()), artist.strip(), album.strip(), length)
    # The Music app marks a song Explicit, or Clean for the clean version of one.
    if raw.get("Explicit") is True:
        song["is_explicit"] = True
    elif raw.get("Clean") is True:
        song["is_explicit"] = False
    return song


def _from_zip(path: Path) -> dict[str, list[dict[str, Any]]]:
    """Spotify's "Download your data", as Spotify sends it: the files of it that hold
    songs are read out of the zip (never unpacked onto the disk)."""
    try:
        with zipfile.ZipFile(path) as zipped:  # read-only
            wanted = [
                info
                for info in zipped.infolist()
                if not info.is_dir()
                and not info.filename.startswith("__MACOSX/")
                and _spotify_file(PurePosixPath(info.filename).name)
            ]
            if sum(info.file_size for info in wanted) > MAX_ZIP_READ:
                raise UserError("That zip holds too much to read as playlists.")
            files = []
            for info in sorted(wanted, key=lambda one: _file_order(one.filename)):
                if info.file_size > MAX_BYTES_OF[".json"]:
                    continue  # one file this big is no playlist
                with zipped.open(info) as member:
                    files.append((PurePosixPath(info.filename).name, member.read()))
    except (zipfile.BadZipFile, zipfile.LargeZipFile, NotImplementedError, RuntimeError):
        raise UserError("That zip couldn't be read.") from None
    if not files:
        raise UserError(
            "That zip has none of Spotify's files with songs in it (Playlist1.json, "
            "YourLibrary.json, StreamingHistory…). Choose the zip Spotify sent for "
            '"Download your data", or a .json file from it.'
        )
    return _from_spotify(files)


def _spotify_file(name: str) -> bool:
    return any(
        kind.fullmatch(name) for kind in (SPOTIFY_PLAYLISTS, SPOTIFY_LIBRARY, SPOTIFY_HISTORY)
    )


def _file_order(name: str) -> tuple[int, str]:
    """Playlists first, then Liked Songs, then the history; Playlist2 after Playlist1."""
    base = PurePosixPath(name).name
    rank = 0 if SPOTIFY_PLAYLISTS.fullmatch(base) else 1 if SPOTIFY_LIBRARY.fullmatch(base) else 2
    number = re.search(r"\d+", base)
    return rank, f"{int(number.group()):06d}" if number else base.lower()


def _from_spotify(files: list[tuple[str, bytes]]) -> dict[str, list[dict[str, Any]]]:
    """Spotify's data export: its playlists, Liked Songs, and the songs listened to most,
    from whichever of its files were given."""
    made: list[tuple[str, list[dict[str, Any]]]] = []
    heard: dict[tuple[str, str], list[Any]] = {}  # song → [ms heard, title, artist, album]
    any_known = False
    for _file, data in files:
        try:
            parsed = json.loads(_decoded(data))
        except ValueError:
            continue
        if isinstance(parsed, dict) and isinstance(parsed.get("playlists"), list):
            any_known = True
            for raw in parsed["playlists"]:
                if isinstance(raw, dict):
                    name = raw.get("name") if isinstance(raw.get("name"), str) else ""
                    tracks = [t for t in map(_spotify_item, _listed(raw.get("items"))) if t]
                    if tracks:
                        made.append((" ".join(name.split()) or "Playlist", tracks))
        elif isinstance(parsed, dict) and isinstance(parsed.get("tracks"), list):
            any_known = True
            tracks = [t for t in map(_spotify_saved, parsed["tracks"]) if t]
            if tracks:
                made.append((LIKED_SONGS, tracks))
        elif isinstance(parsed, list):
            plays = [_spotify_play(entry) for entry in parsed]
            if any(play is not None for play in plays):
                any_known = True
            for play in plays:
                if play is None:
                    continue
                ms, title, artist, album = play
                tally = heard.setdefault((_name(artist), _name(title)), [0, title, artist, album])
                tally[0] += ms
    if not any_known:
        raise UserError(
            "That isn't one of Spotify's data files. Choose the zip Spotify sent for "
            '"Download your data", or Playlist1.json, YourLibrary.json or a '
            "StreamingHistory file from it."
        )
    most = sorted(heard.values(), key=lambda tally: -tally[0])
    tracks = [
        _track(title, artist, album, None) for ms, title, artist, album in most if ms >= HEARD_MS
    ]
    if tracks:
        made.append((MOST_PLAYED, tracks))
    return _unique(made)


def _listed(value: Any) -> Iterable[Any]:
    return value if isinstance(value, list) else []


def _spotify_item(item: Any) -> dict[str, Any] | None:
    """One entry of a playlist in Playlist1.json: a song, a song from the owner's own
    files ("local"), or a podcast's episode or an audiobook (left out)."""
    if not isinstance(item, dict):
        return None
    track = item.get("track")
    if isinstance(track, dict) and isinstance(track.get("trackName"), str):
        return _named_parts(track.get("trackName"), track.get("artistName"), track.get("albumName"))
    local = item.get("localTrack")
    if isinstance(local, dict) and isinstance(local.get("uri"), str):
        return _spotify_local(local["uri"])
    return None


def _spotify_saved(entry: Any) -> dict[str, Any] | None:
    """One of the songs in YourLibrary.json: Liked Songs."""
    if not isinstance(entry, dict):
        return None
    uri = entry.get("uri") if isinstance(entry.get("uri"), str) else ""
    if uri.startswith("spotify:local:"):
        return _spotify_local(uri)
    return _named_parts(entry.get("track"), entry.get("artist"), entry.get("album"))


def _spotify_play(entry: Any) -> tuple[int, str, str, str] | None:
    """One play in the listening history: (milliseconds heard, title, artist, album). The
    account's history says `trackName`; the extended one `master_metadata_track_name`,
    which is null for a podcast's episode."""
    if not isinstance(entry, dict):
        return None
    title = entry.get("master_metadata_track_name", entry.get("trackName"))
    artist = entry.get("master_metadata_album_artist_name", entry.get("artistName"))
    album = entry.get("master_metadata_album_album_name")
    ms = entry.get("ms_played", entry.get("msPlayed"))
    if not isinstance(title, str) or not title.strip() or not isinstance(artist, str):
        return None
    if isinstance(ms, bool) or not isinstance(ms, int) or ms <= 0:
        return None
    return (
        ms,
        " ".join(title.split()),
        artist.strip(),
        album.strip() if isinstance(album, str) else "",
    )


def _named_parts(title: Any, artist: Any, album: Any) -> dict[str, Any] | None:
    if not isinstance(title, str) or not title.strip():
        return None
    return _track(
        " ".join(title.split()),
        artist.strip() if isinstance(artist, str) else "",
        album.strip() if isinstance(album, str) else "",
        None,
    )


def _spotify_local(uri: str) -> dict[str, Any] | None:
    """A song Spotify played from the owner's own files: "spotify:local:Artist:Album:
    Title:215", each part written as in a web address ("+" for a space)."""
    parts = uri.split(":")[2:]
    if len(parts) < 3:
        return None
    artist, album, title = (unquote_plus(part) for part in parts[:3])
    seconds = whole_number(parts[3]) if len(parts) > 3 else None
    found = _named_parts(title, artist, album)
    if found is not None and seconds:
        found["duration_s"] = seconds
    return found


def _unique(made: list[tuple[str, list[dict[str, Any]]]]) -> dict[str, list[dict[str, Any]]]:
    """Playlists by name, a name a second playlist has too given " (2)", as everywhere."""
    lists: dict[str, list[dict[str, Any]]] = {}
    for name, tracks in made:
        wanted, number = name, 2
        while wanted in lists:
            wanted, number = f"{name} ({number})", number + 1
        lists[wanted] = tracks
    return lists


def _track(title: str, artist: str, album: str, length: int | None) -> dict[str, Any]:
    # Several artists are separated by ";" in these exports. A comma isn't split on:
    # it's inside some artists' names.
    artists = [name.strip() for name in artist.split(";") if name.strip()]
    return {
        "title": title,
        "artists": artists,
        "album": album or None,
        "duration_s": length,
        "is_explicit": None,
    }


def _seconds(text: str, in_ms: bool) -> int | None:
    """A length as these files write it: 215, 215000 (milliseconds) or 3:35."""
    if not text:
        return None
    clock = CLOCK.fullmatch(text)
    if clock is not None:
        hours, minutes, seconds = (int(part or 0) for part in clock.groups())
        return hours * 3600 + minutes * 60 + seconds or None
    try:
        number = float(text)
    except ValueError:
        return None
    if in_ms or number > 20_000:  # nothing is 20,000 seconds long: it's milliseconds
        number /= 1000
    return round(number) if number > 0 else None
