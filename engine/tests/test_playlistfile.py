"""playlistfile: a playlist saved as a file (the way in for Amazon Music), for imports.

The files are written here, in the shapes export services give: no real export from
Amazon Music was at hand when this was written.
"""

from __future__ import annotations

import json
import plistlib
import zipfile
from pathlib import Path

import pytest
from test_rpc import Capture, code, opened, out, result, root, server  # noqa: F401  (fixtures)
from test_sharing import (  # noqa: F401
    OTHER,
    OTHER_ID,
    SONG,
    SONG_ID,
    VIDEO,
    VIDEO_ID,
    filled,
    snapshot,
)  # fmt: skip

from musicorg import imports, listening, playlistfile, rpc
from musicorg.errors import NotFoundError, UserError
from musicorg.index import open_index
from musicorg.library import Library


def saved(tmp_path: Path, name: str, text: str, encoding: str = "utf-8") -> Path:
    path = tmp_path / name
    path.write_bytes(text.encode(encoding))
    return path


def song(title: str, *artists: str, album: str | None = None, seconds: int | None = None) -> dict:
    return {"title": title, "artists": list(artists), "album": album, "duration_s": seconds,
            "is_explicit": None}  # fmt: skip


# ---- a table -----------------------------------------------------------------------------


def test_a_csv_with_the_columns_in_any_order_by_any_of_their_names(tmp_path: Path) -> None:
    path = saved(
        tmp_path,
        "My Amazon Playlist.csv",
        "Album,Artist name,Track name,ISRC,Duration\r\n"
        "Discovery,Daft Punk,One More Time,GBDUW0000053,5:20\r\n"
        '"Hello, World","Tyler, The Creator",Song; With a Semicolon,,215\r\n'
        ",,,,\r\n"
        "Greatest,Queen;David Bowie,Under Pressure,,248000\r\n",
    )
    read = playlistfile.read(path)
    assert read["name"] == "My Amazon Playlist" and read["more"] is False
    assert read["playlists"] == []
    assert read["tracks"] == [
        song("One More Time", "Daft Punk", album="Discovery", seconds=320),
        # A comma is part of the artist's name; a ";" in a title is the title's.
        song("Song; With a Semicolon", "Tyler, The Creator", album="Hello, World", seconds=215),
        song("Under Pressure", "Queen", "David Bowie", album="Greatest", seconds=248),
    ]


def test_spotifys_own_export_reads_too(tmp_path: Path) -> None:
    path = saved(
        tmp_path,
        "liked.csv",
        "Track URI,Track Name,Artist Name(s),Album Name,Duration (ms)\n"
        "spotify:track:x,Here,Alessia Cara,Know-It-All,199000\n",
    )
    assert playlistfile.read(path)["tracks"] == [
        song("Here", "Alessia Cara", album="Know-It-All", seconds=199)
    ]


@pytest.mark.parametrize(
    ("name", "text", "encoding"),
    [
        ("tabs.tsv", "Title\tArtist\nDéjà Vu\tBeyoncé\n", "utf-8"),
        ("semicolons.csv", "Title;Artist\nDéjà Vu;Beyoncé\n", "utf-8"),
        ("marked.csv", "\ufeffTitle,Artist\nDéjà Vu,Beyoncé\n", "utf-8"),
        ("sheet.txt", "Title\tArtist\r\nDéjà Vu\tBeyoncé\r\n", "utf-16"),
        ("old.csv", "Title,Artist\nDéjà Vu,Beyoncé\n", "cp1252"),
    ],
)
def test_however_the_table_was_saved(tmp_path: Path, name: str, text: str, encoding: str) -> None:
    assert playlistfile.read(saved(tmp_path, name, text, encoding))["tracks"] == [
        song("Déjà Vu", "Beyoncé")
    ]


def test_a_file_of_several_playlists_gives_their_names_and_one_of_them(tmp_path: Path) -> None:
    path = saved(
        tmp_path,
        "everything.csv",
        "Track name,Artist name,Playlist name\n"
        "One,Band,Road Trip\nTwo,Band,Gym\nThree,Band,Road Trip\n",
    )
    first = playlistfile.read(path)
    assert first["playlists"] == ["Road Trip", "Gym"] and first["name"] == "Road Trip"
    assert [t["title"] for t in first["tracks"]] == ["One", "Three"]
    gym = playlistfile.read(path, "Gym")
    assert gym["name"] == "Gym" and [t["title"] for t in gym["tracks"]] == ["Two"]
    with pytest.raises(UserError, match="no playlist of that name"):
        playlistfile.read(path, "Sleep")


def test_one_named_playlist_gives_the_import_its_name(tmp_path: Path) -> None:
    path = saved(tmp_path, "export.csv", "Title,Artist,Playlist\nOne,Band,Road Trip\n")
    read = playlistfile.read(path)
    assert read["name"] == "Road Trip" and read["playlists"] == []


def test_a_table_with_no_song_column_says_what_it_needs(tmp_path: Path) -> None:
    with pytest.raises(UserError, match="Title or Track name"):
        playlistfile.read(saved(tmp_path, "odd.csv", "Artist,Album\nBand,Record\n"))


# ---- lines, and M3U ----------------------------------------------------------------------


def test_a_text_file_is_a_song_a_line(tmp_path: Path) -> None:
    path = saved(
        tmp_path,
        "road trip.txt",
        "# my list\n\nDaft Punk - One More Time\nJay-Z - 99 Problems\nJust A Title\n"
        "AC/DC - Back In Black - Live\n",
    )
    read = playlistfile.read(path)
    assert read["name"] == "road trip"
    assert read["tracks"] == [
        song("One More Time", "Daft Punk"),
        song("99 Problems", "Jay-Z"),  # a hyphen inside a name isn't the " - " between them
        song("Just A Title"),
        song("Back In Black - Live", "AC/DC"),
    ]


def test_an_m3u_playlist(tmp_path: Path) -> None:
    path = saved(
        tmp_path,
        "mix.m3u8",
        "#EXTM3U\n"
        "#EXTINF:320,Daft Punk - One More Time\n/Volumes/Music/01.mp3\n"
        "#EXTINF:-1,Queen - Under Pressure\nhttp://example.invalid/stream\n"
        "C:\\Music\\Alessia Cara - Here.mp3\n"
        "#EXTINF:200,\nsongs/Band - Named By Its File.m4a\n",
    )
    assert playlistfile.read(path)["tracks"] == [
        song("One More Time", "Daft Punk", seconds=320),
        song("Under Pressure", "Queen"),
        song("Here", "Alessia Cara"),
        song("Named By Its File", "Band", seconds=200),
    ]


# ---- what's refused ----------------------------------------------------------------------


def test_what_cant_be_a_playlist_file(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    with pytest.raises(UserError, match="CSV"):
        playlistfile.read(saved(tmp_path, "songs.xlsx", "x"))
    with pytest.raises(UserError, match="couldn't be opened"):
        playlistfile.read(tmp_path / "gone.csv")
    with pytest.raises(UserError, match="No songs"):
        playlistfile.read(saved(tmp_path, "empty.csv", "Title,Artist\n"))
    with pytest.raises(UserError, match="No songs"):
        playlistfile.read(saved(tmp_path, "empty.txt", "\n# nothing\n"))
    monkeypatch.setattr(playlistfile, "MAX_BYTES", 10)
    with pytest.raises(UserError, match="too big"):
        playlistfile.read(saved(tmp_path, "big.csv", "Title,Artist\nOne,Band\n"))


def test_a_long_file_is_cut_and_says_so(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(playlistfile, "MAX_TRACKS", 2)
    read = playlistfile.read(saved(tmp_path, "long.txt", "A - 1\nA - 2\nA - 3\n"))
    assert len(read["tracks"]) == 2 and read["more"] is True


def test_the_file_is_only_read(tmp_path: Path) -> None:
    path = saved(tmp_path, "list.csv", "Title,Artist\nHere,Alessia Cara\n")
    before = (
        path.read_bytes(),
        path.stat().st_mtime_ns,
        sorted(p.name for p in tmp_path.iterdir()),
    )
    playlistfile.read(path)
    assert before == (
        path.read_bytes(), path.stat().st_mtime_ns, sorted(p.name for p in tmp_path.iterdir()),
    )  # fmt: skip


# ---- the Mac's Music app (2026-12-23) -----------------------------------------------------

MUSIC_TEXT_HEADER = (
    "Name\tArtist\tComposer\tAlbum\tGrouping\tWork\tMovement Number\tMovement Count\t"
    "Movement Name\tGenre\tSize\tTime\tDisc Number\tDisc Count\tTrack Number\tTrack Count\t"
    "Year\tDate Modified\tDate Added\tBit Rate\tSample Rate\tVolume Adjustment\tKind\t"
    "Equaliser\tComments\tPlays\tLast Played\tSkips\tLast Skipped\tMy Rating\tLocation"
)


def music_text_row(title: str, artist: str, album: str, seconds: int) -> str:
    cells = [title, artist, "", album, "", "", "", "", "", "Pop", "7000000", str(seconds), "1",
             "1", "3", "12", "2015", "", "", "256", "44100", "", "AAC audio file", "", "", "5",
             "", "", "", "", "Macintosh HD:Users:someone:Music:song.m4a"]  # fmt: skip
    return "\t".join(cells)


@pytest.mark.parametrize("mark", [b"\xff\xfe", b""])
def test_the_music_apps_text_export(tmp_path: Path, mark: bytes) -> None:
    # File → Library → Export Playlist → Unicode Text: tabs, UTF-16, and a lone carriage
    # return at each line's end, as Macs wrote before macOS (it once broke the reader).
    text = "\r".join(
        [MUSIC_TEXT_HEADER, music_text_row("Hello", "Adele", "25", 295),
         music_text_row("Déjà Vu", "Beyoncé", "B'Day", 240), ""]
    )  # fmt: skip
    path = tmp_path / "Road Trip.txt"
    path.write_bytes(mark + text.encode("utf-16-le"))
    read = playlistfile.read(path)
    assert read["name"] == "Road Trip"
    assert read["tracks"] == [
        song("Hello", "Adele", album="25", seconds=295),
        song("Déjà Vu", "Beyoncé", album="B'Day", seconds=240),
    ]


def test_an_m3u_that_names_the_title_first_is_told_apart_by_its_files(tmp_path: Path) -> None:
    path = saved(
        tmp_path,
        "Mixed.m3u8",
        "#EXTM3U\n"
        # "Title - Artist", the artist's folder above the album's: the Music app's way.
        "#EXTINF:431,Hey Jude - Remastered 2015 - The Beatles\n"
        "/Users/someone/Music/Music/Media.localized/Music/The Beatles/1/21 Hey Jude - "
        "Remastered 2015.m4a\n"
        # The file named after the title, the artist nowhere in its folders.
        "#EXTINF:200,Clocks - Coldplay\n"
        "file:///Volumes/Rips/Mix/03%20Clocks.mp3\n"
        # "Artist - Title" stays as it was.
        "#EXTINF:320,Daft Punk - One More Time\n"
        "C:\\Music\\Daft Punk\\Discovery\\01 One More Time.m4a\n"
        # A single's album is named as the song is: that folder isn't its artist's (2026-12-30).
        "#EXTINF:167,Kid Cudi feat. MGMT - Pursuit of Happiness\n"
        "/Volumes/Rips/Kid Cudi/Pursuit of Happiness/01 Pursuit of Happiness.m4a\n"
        # Nothing to tell by: "Artist - Title", as every other player writes it.
        "#EXTINF:215,Alessia Cara - Here\n"
        "song.mp3\n",
    )
    assert playlistfile.read(path)["tracks"] == [
        song("Hey Jude - Remastered 2015", "The Beatles", seconds=431),
        song("Clocks", "Coldplay", seconds=200),
        song("One More Time", "Daft Punk", seconds=320),
        song("Pursuit of Happiness", "Kid Cudi feat. MGMT", seconds=167),
        song("Here", "Alessia Cara", seconds=215),
    ]


def test_a_file_address_is_a_file_however_its_written(tmp_path: Path) -> None:
    """2026-12-29: "[2019] Album" was taken for a server's address, and the song left out
    with nothing said; "Track #1" ended at its #."""
    path = saved(tmp_path, "Loose.m3u8",
                 "#EXTM3U\nfile://[2019] Album/A - One.mp3\nfile:///Rips/B - Track #1.mp3\n"
                 "file://localhost/Rips/C%20-%20Two.mp3\n")  # fmt: skip
    assert playlistfile.read(path)["tracks"] == [
        song("One", "A"),
        song("Track #1", "B"),
        song("Two", "C"),
    ]


def music_library(**more: object) -> bytes:
    tracks = {
        "11": {"Track ID": 11, "Name": "Hello", "Artist": "Adele", "Album": "25",
               "Total Time": 295000, "Kind": "Apple Music AAC audio file"},
        "12": {"Track ID": 12, "Name": "Episode 4", "Artist": "A Podcast", "Podcast": True},
        "13": {"Track ID": 13, "Name": "Lose  Yourself", "Artist": "Eminem", "Explicit": True,
               "Total Time": 326000},
        "14": {"Track ID": 14, "Name": "Clean Song", "Artist": "Band", "Clean": True},
        "15": {"Track ID": 15, "Name": "A Film", "Artist": "Studio", "Movie": True},
        "16": {"Track ID": 16, "Name": "Chapter 1", "Kind": "Audiobook"},
        "17": {"Track ID": 17, "Artist": "No Name"},
    }  # fmt: skip

    def items(*ids: int) -> list[dict[str, int]]:
        return [{"Track ID": one} for one in ids]

    playlists = [
        {"Name": "Library", "Master": True, "Playlist Items": items(11, 12, 13, 14, 15, 16, 17)},
        {"Name": "Music", "Distinguished Kind": 4, "Playlist Items": items(11, 13, 14)},
        {"Name": "Podcasts", "Distinguished Kind": 10, "Playlist Items": items(12)},
        {"Name": "Old Stuff", "Folder": True, "Playlist Items": items(11, 13)},
        {"Name": "Gym", "Playlist Items": items(13, 11, 99)},
        {"Name": "Top 25 Most Played", "Smart Info": b"x", "Playlist Items": items(14)},
        {"Name": "Only Podcasts", "Playlist Items": items(12)},
        {"Name": "Gym", "Playlist Items": items(14)},
    ]
    return plistlib.dumps({"Major Version": 1, "Tracks": tracks, "Playlists": playlists, **more})


def test_the_music_apps_library_export(tmp_path: Path) -> None:
    path = tmp_path / "Library.xml"
    path.write_bytes(music_library())
    read = playlistfile.read(path)
    # Playlists anyone made, in order (a smart one too), a second of the same name told
    # apart; the app's own lists, folders and lists of nothing but podcasts left out;
    # the whole library last.
    assert read["playlists"] == ["Gym", "Top 25 Most Played", "Gym (2)", "Library"]
    assert read["name"] == "Gym"
    explicit = song("Lose Yourself", "Eminem", seconds=326) | {"is_explicit": True}
    assert read["tracks"] == [explicit, song("Hello", "Adele", album="25", seconds=295)]
    clean = song("Clean Song", "Band") | {"is_explicit": False}
    assert playlistfile.read(path, "Gym (2)")["tracks"] == [clean]
    # Podcasts, films, audiobooks and a track with no name aren't songs.
    whole = playlistfile.read(path, "Library")["tracks"]
    assert [t["title"] for t in whole] == ["Hello", "Lose Yourself", "Clean Song"]
    # Nothing of where the songs' files are comes with them.
    assert "Location" not in str(read) and "Users" not in str(read)


def test_one_playlist_exported_from_the_music_app(tmp_path: Path) -> None:
    data = plistlib.dumps({
        "Tracks": {"7": {"Track ID": 7, "Name": "Here", "Artist": "Alessia Cara"}},
        "Playlists": [{"Name": "Road Trip", "Playlist Items": [{"Track ID": 7}]}],
    })  # fmt: skip
    path = tmp_path / "Road Trip.xml"
    path.write_bytes(data)
    read = playlistfile.read(path)
    assert read["name"] == "Road Trip" and read["playlists"] == []
    assert read["tracks"] == [song("Here", "Alessia Cara")]


def test_an_xml_file_that_isnt_the_music_apps(tmp_path: Path) -> None:
    with pytest.raises(UserError, match="couldn't be read"):
        playlistfile.read(saved(tmp_path, "page.xml", "<html><body>no</body></html>"))
    with pytest.raises(UserError, match="isn't one the Music app saved"):
        playlistfile.read(saved(tmp_path, "other.xml", plistlib.dumps({"a": 1}).decode()))


# ---- Spotify's own data export (2026-12-23) --------------------------------------------------

LOCAL_URI = "spotify:local:Daft+Punk:Discovery:One+More+Time%3A+Live:320"
SPOTIFY_PLAYLISTS = {
    "playlists": [
        {
            "name": "Gym",
            "lastModifiedDate": "2026-11-01",
            "items": [
                {"track": {"trackName": "Lose Yourself", "artistName": "Eminem",
                           "albumName": "8 Mile", "trackUri": "spotify:track:aaa"},
                 "episode": None, "audiobook": None, "localTrack": None,
                 "addedDate": "2026-01-01"},
                # One of the owner's own files that Spotify played.
                {"track": None, "episode": None, "audiobook": None,
                 "localTrack": {"uri": LOCAL_URI},
                 "addedDate": "2026-01-02"},
                # A podcast's episode isn't a song.
                {"track": None, "episode": {"episodeName": "Ep 1", "showName": "A Show"},
                 "audiobook": None, "localTrack": None, "addedDate": "2026-01-03"},
            ],
        },
        {"name": "Nothing Here", "items": []},
    ]
}  # fmt: skip
SPOTIFY_LIBRARY = {
    "tracks": [
        {"artist": "Adele", "album": "25", "track": "Hello", "uri": "spotify:track:bbb"},
        {"artist": "", "album": "", "track": "", "uri": "spotify:track:ccc"},
    ],
    "albums": [{"artist": "Adele", "album": "25", "uri": "spotify:album:ddd"}],
}
SPOTIFY_HISTORY = [
    {"endTime": "2026-01-01 10:00", "artistName": "Adele", "trackName": "Hello",
     "msPlayed": 200000},
    {"endTime": "2026-01-01 10:05", "artistName": "Coldplay", "trackName": "Clocks",
     "msPlayed": 250000},
    {"endTime": "2026-01-02 10:00", "artistName": "adele", "trackName": "Hello",
     "msPlayed": 100000},
    {"endTime": "2026-01-03 10:00", "artistName": "Band", "trackName": "Skipped", "msPlayed": 9000},
]  # fmt: skip
SPOTIFY_EXTENDED = [
    {"ts": "2026-01-04T10:00:00Z", "master_metadata_track_name": "Clocks",
     "master_metadata_album_artist_name": "Coldplay",
     "master_metadata_album_album_name": "A Rush of Blood to the Head", "ms_played": 100000},
    {"ts": "2026-01-04T11:00:00Z", "master_metadata_track_name": None,
     "master_metadata_album_artist_name": None, "episode_name": "Ep 2", "ms_played": 900000},
]  # fmt: skip


def spotify_zip(tmp_path: Path, files: dict[str, object]) -> Path:
    path = tmp_path / "my_spotify_data.zip"
    with zipfile.ZipFile(path, "w") as zipped:
        for name, data in files.items():
            zipped.writestr(name, json.dumps(data))
    return path


def test_spotifys_download_your_data_zip(tmp_path: Path) -> None:
    path = spotify_zip(
        tmp_path,
        {
            "Spotify Account Data/YourLibrary.json": SPOTIFY_LIBRARY,
            "Spotify Account Data/StreamingHistory_music_0.json": SPOTIFY_HISTORY,
            "Spotify Account Data/Playlist1.json": SPOTIFY_PLAYLISTS,
            "Spotify Account Data/Userdata.json": {"username": "someone"},
            "__MACOSX/Spotify Account Data/._Playlist1.json": "junk",
        },
    )
    read = playlistfile.read(path)
    assert read["playlists"] == ["Gym", "Liked Songs", "Most Played on Spotify"]
    assert read["name"] == "Gym"
    assert read["tracks"] == [
        song("Lose Yourself", "Eminem", album="8 Mile"),
        song("One More Time: Live", "Daft Punk", album="Discovery", seconds=320),
    ]
    assert playlistfile.read(path, "Liked Songs")["tracks"] == [song("Hello", "Adele", album="25")]
    # Listened to longest first, a song's plays added together however its name was
    # written; one heard for under 30 seconds in all isn't counted.
    most = playlistfile.read(path, "Most Played on Spotify")["tracks"]
    assert [(t["title"], t["artists"]) for t in most] == [
        ("Hello", ["Adele"]),
        ("Clocks", ["Coldplay"]),
    ]
    assert "someone" not in str(read)


def test_most_played_keeps_songs_apart_in_any_script(tmp_path: Path) -> None:
    """Names in Japanese, Russian and the like are told apart (found by a second reader:
    they were all one song, their letters being none of a to z)."""

    def play(artist: str, title: str, ms: int) -> dict[str, object]:
        return {"endTime": "2026-01-01 10:00", "artistName": artist, "trackName": title,
                "msPlayed": ms}  # fmt: skip

    history = [
        play("米津玄師", "Lemon", 500000), play("YOASOBI", "夜に駆ける", 400000),
        play("YOASOBI", "群青", 300000), play("Кино", "Группа крови", 200000),
        play("米津玄師", "感電", 100000), play("кино", "группа  крови", 50000),
    ]  # fmt: skip
    path = saved(tmp_path, "StreamingHistory_music_0.json", json.dumps(history))
    most = playlistfile.read(path)["tracks"]
    assert [(t["title"], t["artists"]) for t in most] == [
        ("Lemon", ["米津玄師"]),
        ("夜に駆ける", ["YOASOBI"]),
        ("群青", ["YOASOBI"]),
        ("Группа крови", ["Кино"]),  # the same song written two ways: added together
        ("感電", ["米津玄師"]),
    ]


def test_one_file_from_spotifys_data(tmp_path: Path) -> None:
    path = saved(tmp_path, "Playlist1.json", json.dumps(SPOTIFY_PLAYLISTS))
    assert playlistfile.read(path)["name"] == "Gym"
    path = saved(tmp_path, "YourLibrary.json", json.dumps(SPOTIFY_LIBRARY))
    assert playlistfile.read(path)["name"] == "Liked Songs"
    # The extended history: a podcast's episode (no song's name) isn't counted.
    path = saved(tmp_path, "Streaming_History_Audio_2026_1.json", json.dumps(SPOTIFY_EXTENDED))
    read = playlistfile.read(path)
    assert read["name"] == "Most Played on Spotify"
    assert read["tracks"] == [song("Clocks", "Coldplay", album="A Rush of Blood to the Head")]


def test_what_isnt_spotifys_data(tmp_path: Path) -> None:
    with pytest.raises(UserError, match="isn't one of Spotify's"):
        playlistfile.read(saved(tmp_path, "other.json", json.dumps({"hello": 1})))
    with pytest.raises(UserError, match="isn't one of Spotify's"):
        playlistfile.read(saved(tmp_path, "broken.json", "{not json"))
    with pytest.raises(UserError, match="none of Spotify's files"):
        playlistfile.read(spotify_zip(tmp_path, {"Userdata.json": {"a": 1}}))
    with pytest.raises(UserError, match="zip couldn't be read"):
        playlistfile.read(saved(tmp_path, "fake.zip", "not a zip"))


def test_a_file_changed_since_it_was_read_is_read_again(tmp_path: Path) -> None:
    path = saved(tmp_path, "list.txt", "A - One\n")
    assert [t["title"] for t in playlistfile.read(path)["tracks"]] == ["One"]
    path.write_text("A - One\nA - Two\n", encoding="utf-8")
    assert [t["title"] for t in playlistfile.read(path)["tracks"]] == ["One", "Two"]


# ---- as an import, and over RPC ----------------------------------------------------------


def test_a_file_as_an_import(tmp_path: Path) -> None:
    path = saved(tmp_path, "Gym.csv", "Title,Artist\nHere,Alessia Cara\n")
    read = imports.from_file(str(path))
    assert read["source"] == "file" and read["name"] == "Gym"
    # Where the file was isn't in the answer: only its name, as the playlist's.
    assert str(tmp_path) not in str(read)
    for bad in ("", "  ", "Gym.csv"):
        with pytest.raises(UserError, match="Choose"):
            imports.from_file(bad)


def test_a_file_over_rpc(opened: rpc.Server, tmp_path: Path) -> None:  # noqa: F811
    path = saved(
        tmp_path, "all.csv", "Title,Artist,Playlist name\nOne,Band,Road Trip\nTwo,Band,Gym\n"
    )
    read = result(opened, "import.playlist", source="file", path=str(path))
    assert read["playlists"] == ["Road Trip", "Gym"] and read["name"] == "Road Trip"
    gym = result(opened, "import.playlist", source="file", path=str(path), playlist="Gym")
    assert [t["title"] for t in gym["tracks"]] == ["Two"]
    assert code(opened, "import.playlist", source="file") == rpc.INVALID_PARAMS
    assert code(opened, "import.playlist", source="file", path=str(tmp_path / "no.csv")) == (
        rpc.USER_ERROR
    )


# ---- the way out: a playlist of the library's, saved as a file (2026-10-11) ------------------


def test_a_playlist_of_the_librarys_is_saved_as_a_file(filled: Library, tmp_path: Path) -> None:  # noqa: F811
    (morning,) = listening.get(filled)["playlists"]
    before = snapshot(filled.root)
    wanted = tmp_path / "Morning.m3u8"
    saved = playlistfile.export(filled, morning["id"], wanted)
    # Three lines of the playlist have a file; the fourth song has gone from the library.
    assert saved == {"path": str(wanted), "songs": 3, "left_out": 1}
    song, other = (str(filled.root.joinpath(*rel.split("/"))) for rel in (SONG, OTHER))
    lines = wanted.read_text(encoding="utf-8").splitlines()
    assert lines[:2] == ["#EXTM3U", "#PLAYLIST:Morning"]
    assert lines[2].startswith("#EXTINF:") and lines[2].endswith(",Band - Song")
    assert int(lines[2][len("#EXTINF:") :].split(",")[0]) > 0  # its length, in seconds
    assert lines[3::2] == [song, other, song]  # the songs' own files, in the playlist's order
    assert lines[4].endswith(",Band feat. Guest - Other")
    assert len(lines) == 8 and wanted.read_bytes().endswith(b"\n")
    # It reads back as the playlist it is, by the reader that takes such files in.
    back = playlistfile.read(wanted)
    assert [(t["title"], t["artists"]) for t in back["tracks"]] == [
        ("Song", ["Band"]), ("Other", ["Band feat. Guest"]), ("Song", ["Band"]),
    ]  # fmt: skip

    # Saved again under the same name: a second file, and the first is as it was.
    first = wanted.read_bytes()
    again = playlistfile.export(filled, morning["id"], wanted)
    assert again["path"] == str(tmp_path / "Morning (2).m3u8")
    assert wanted.read_bytes() == first == (tmp_path / "Morning (2).m3u8").read_bytes()
    # Nothing in the library was written, moved or touched: the songs are only named.
    assert snapshot(filled.root) == before


def test_a_playlists_saved_videos_are_in_the_file_too(filled: Library, tmp_path: Path) -> None:  # noqa: F811
    """2026-12-29: they were counted as songs that aren't in the library any more."""
    (mix,) = [p for p in listening.create_playlist(filled, "Both") if p["name"] == "Both"]
    for track_id in (SONG_ID, VIDEO_ID):
        listening.add_to_playlist(filled, mix["id"], track_id)
    saved = playlistfile.export(filled, mix["id"], tmp_path / "Both.m3u8")
    assert (saved["songs"], saved["left_out"]) == (2, 0)
    lines = (tmp_path / "Both.m3u8").read_text(encoding="utf-8").splitlines()
    assert lines[3::2] == [str(filled.root.joinpath(*rel.split("/"))) for rel in (SONG, VIDEO)]


def test_a_playlist_saved_and_read_back_is_its_own_songs(filled: Library, tmp_path: Path) -> None:  # noqa: F811
    """2026-12-30: read back in, its saved videos were looked for as songs, to be downloaded,
    and so was a song the owner has under a name nothing else knows it by."""
    (mix,) = [p for p in listening.create_playlist(filled, "Both") if p["name"] == "Both"]
    for track_id in (SONG_ID, VIDEO_ID, OTHER_ID):
        listening.add_to_playlist(filled, mix["id"], track_id)
    playlistfile.export(filled, mix["id"], tmp_path / "Both.m3u8")
    second = playlistfile.export(filled, mix["id"], tmp_path / "Both.m3u8")["path"]
    assert second.endswith("Both (2).m3u8")
    read = imports.from_file(second, None, filled)
    assert read["name"] == "Both"  # what the playlist is called, not its second file
    assert [track.get("track_id") for track in read["tracks"]] == [SONG_ID, VIDEO_ID, OTHER_ID]
    with open_index(filled.paths, write=True) as index:
        found = imports.find(filled, index, read["tracks"])
    assert found == [{"state": "owned", "track_id": i} for i in (SONG_ID, VIDEO_ID, OTHER_ID)]
    # Where the files are is never in the answer; and with no library, or another's, a line is
    # a song by its name.
    assert str(filled.root) not in str(read)
    for other in (playlistfile.read(Path(second)), playlistfile.read(Path(second), None, None)):
        assert all("track_id" not in track for track in other["tracks"])
        assert str(filled.root) not in str(other)


def test_a_playlist_isnt_saved_where_it_mustnt_be(filled: Library, tmp_path: Path) -> None:  # noqa: F811
    (morning,) = listening.get(filled)["playlists"]
    before = snapshot(filled.root)
    with pytest.raises(UserError, match="A playlist can't be saved in .* inside the library"):
        playlistfile.export(filled, morning["id"], filled.paths.music / "Morning.m3u8")
    with pytest.raises(UserError, match="doesn't exist"):
        playlistfile.export(filled, morning["id"], tmp_path / "nowhere" / "Morning.m3u8")
    with pytest.raises(UserError, match=".m3u8"):
        playlistfile.export(filled, morning["id"], tmp_path / "Morning.mp3")
    with pytest.raises(NotFoundError):
        playlistfile.export(filled, "pl_gone", tmp_path / "Gone.m3u8")
    assert snapshot(filled.root) == before and list(tmp_path.glob("*.m3u8")) == []
    # A name with a line break in it can't start a line of its own in the file.
    listening.rename_playlist(filled, morning["id"], "Up\nearly")
    saved = playlistfile.export(filled, morning["id"], tmp_path / "Early.M3U8")
    assert "#PLAYLIST:Up early" in Path(saved["path"]).read_text(encoding="utf-8")


def test_the_app_asks_for_a_playlist_to_be_saved(
    opened: rpc.Server,  # noqa: F811
    root: Path,  # noqa: F811
    tmp_path: Path,
) -> None:
    (made,) = result(opened, "playlist.create", name="Mix")["playlists"]
    result(opened, "playlist.set_tracks", playlist_id=made["id"], track_ids=["t_1"])
    wanted = tmp_path / "Mix.m3u8"
    saved = result(opened, "playlist.export", playlist_id=made["id"], path=str(wanted))
    # The one song it names isn't in the library: the file is a playlist with none.
    assert saved == {"path": str(wanted), "songs": 0, "left_out": 1}
    assert wanted.read_text(encoding="utf-8") == "#EXTM3U\n#PLAYLIST:Mix\n"
    again = result(opened, "playlist.export", playlist_id=made["id"], path=str(wanted))
    assert again["path"] == str(tmp_path / "Mix (2).m3u8")
    assert code(opened, "playlist.export", playlist_id="pl_gone", path=str(wanted)) == rpc.NOT_FOUND
    assert code(opened, "playlist.export", playlist_id=made["id"]) == rpc.INVALID_PARAMS
    inside = str(root / "Music" / "Mix.m3u8")
    assert code(opened, "playlist.export", playlist_id=made["id"], path=inside) == rpc.USER_ERROR
