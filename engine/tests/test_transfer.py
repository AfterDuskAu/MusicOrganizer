"""A profile's export and import (2026-10-12): what an export holds and leaves out, where
it may be made, and what an import brings into a library."""

from __future__ import annotations

import json
import os
import shutil
import sqlite3
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

import pytest
from conftest import AudioFixtures

from musicorg import (
    addons,
    config,
    fileops,
    library,
    listening,
    naming,
    pipeline,
    scan,
    tags,
    tools,
    transfer,
)
from musicorg.errors import (
    FileOperationError,
    MusicOrgError,
    OutsideLibraryError,
    SourceReadError,
    UserError,
)
from musicorg.index import Index, open_index
from musicorg.library import Library


def song(lib: Library, audio: AudioFixtures, rel: str, title: str) -> str:
    """A tagged song in the library, indexed. Returns its MUSICORG_ID."""
    path = lib.paths.music / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(audio.melody_a_m4a, path)
    track_id = tags.new_track_id()
    tags.write_tags(path, tags.TrackTags(title=title, artist="Band", musicorg_id=track_id))
    with open_index(lib.paths, write=True) as index:
        scan.scan_library(lib, index)
    return track_id


@pytest.fixture
def filled(lib: Library, audio: AudioFixtures, app_home: Path) -> dict[str, Any]:
    """A library with two songs, a cover, a saved video's file, records, and a film and
    a video kept outside it."""
    first = song(lib, audio, "Band/Tunes (2020)/01 One.m4a", "One")
    second = song(lib, audio, "Band/Tunes (2020)/02 Two.m4a", "Two")
    (lib.paths.music / "Band/Tunes (2020)/cover.jpg").write_bytes(b"a cover")
    (lib.paths.music / "Band/Tunes (2020)/.DS_Store").write_bytes(b"junk")
    listening.set_favourite(lib, first, True)
    made = listening.create_playlist(lib, "Road Trip")[-1]["id"]
    listening.set_playlist_tracks(lib, made, [first, second])
    folders = config.media_folders()
    (folders["movies"] / "Series" / "A Show").mkdir(parents=True)
    (folders["movies"] / "A Film (2020).mp4").write_bytes(b"film" * 100)
    (folders["movies"] / "Series" / "A Show" / "A Show S01E01.mkv").write_bytes(b"episode")
    (folders["movies"] / "notes.txt").write_bytes(b"not a film")
    # A film from the Finder for adults (2026-10-17): never in an export.
    (folders["movies"] / naming.ADULT_DIR).mkdir()
    (folders["movies"] / naming.ADULT_DIR / "A Film for Adults.mp4").write_bytes(b"adults")
    folders["media"].mkdir(parents=True, exist_ok=True)
    (folders["media"] / "A Talk.mp4").write_bytes(b"talk")
    return {"ids": [first, second], "playlist": made}


def files_in(folder: Path) -> list[str]:
    return sorted(p.relative_to(folder).as_posix() for p in folder.rglob("*") if p.is_file())


def test_an_export_holds_what_was_ticked_and_says_so(
    lib: Library, filled: dict[str, Any], tmp_path: Path
) -> None:
    drive = tmp_path / "drive"
    drive.mkdir()
    ticks: list[tuple[int, int, str]] = []
    said = transfer.export_profile(
        lib, drive, parts=transfer.PARTS, profile="D", app={"look": "warm"},
        tick=lambda done, total, name: ticks.append((done, total, name)), today="2026-10-12",
    )  # fmt: skip
    folder = Path(said["folder"])
    assert folder == drive / "Bear Media Export D 2026-10-12"
    assert files_in(folder) == [
        "Movies/A Film (2020).mp4",
        "Movies/Series/A Show/A Show S01E01.mkv",
        "Music/Band/Tunes (2020)/01 One.m4a",
        "Music/Band/Tunes (2020)/02 Two.m4a",
        "Music/Band/Tunes (2020)/cover.jpg",
        "Videos/A Talk.mp4",
        "export.json",
        "records/state.json",
        "settings/addons.json",
        "settings/app.json",
    ]
    manifest = json.loads((folder / "export.json").read_text())
    assert (manifest["format"], manifest["profile"]) == (1, "D")
    assert manifest["parts"]["music"]["files"] == 3  # two songs and their cover
    assert manifest["parts"]["movies"]["files"] == 2 and manifest["parts"]["videos"]["files"] == 1
    assert manifest["left_out"][:2] == ["sign-ins", "paired devices"]
    # The copies are whole, and the library is as it was.
    original = lib.paths.music / "Band/Tunes (2020)/01 One.m4a"
    assert (folder / "Music/Band/Tunes (2020)/01 One.m4a").read_bytes() == original.read_bytes()
    assert json.loads((folder / "settings/app.json").read_text()) == {"look": "warm"}
    assert ticks[0][:2] == (0, 6) and ticks[-1] == (6, 6, "")
    # A second export the same day is a second folder: nothing is written into the first.
    again = transfer.export_profile(lib, drive, parts=["records"], profile="D", today="2026-10-12")
    assert Path(again["folder"]).name == "Bear Media Export D 2026-10-12 (2)"
    assert files_in(Path(again["folder"])) == ["export.json", "records/state.json"]


@pytest.mark.skipif(not hasattr(time, "tzset"), reason="a clock's zone can't be set here")
@pytest.mark.parametrize("hours", [14, -12])  # at any moment, one of them isn't on London's day
def test_an_export_is_named_for_this_computers_day(
    monkeypatch: pytest.MonkeyPatch, hours: int
) -> None:
    monkeypatch.setenv("TZ", f"HERE{-hours}")
    time.tzset()
    try:
        here = datetime.now(timezone(timedelta(hours=hours))).date().isoformat()
        assert transfer._today() == here
    finally:
        monkeypatch.undo()
        time.tzset()


def test_an_export_takes_every_kind_of_film_the_movies_folder_keeps() -> None:
    # One list for both: a .3gp or .ogv film could be moved and put in the Trash, but was
    # left out of an export while each kept its own list.
    assert transfer.VIDEO_ENDINGS == fileops.MEDIA_TRASH_ENDINGS == naming.KEPT_VIDEO_ENDINGS
    assert {".3gp", ".ogv", ".mkv", ".mp4"} <= transfer.VIDEO_ENDINGS


def test_a_film_for_adults_isnt_exported_as_a_video_either(
    lib: Library, filled: dict[str, Any], tmp_path: Path
) -> None:
    """2026-12-29: with one folder chosen for both, or a videos folder that holds the Movies
    folder, the 18+ folder's films went as videos, from a child's profile too."""
    movies = config.media_folders()["movies"]
    (movies / "18+" / "Later").mkdir()
    (movies / "18+" / "Later" / "Another.mp4").write_bytes(b"adults")
    for folder, films, videos in (
        # One folder for both: everything else in it, once.
        (movies, [], ["A Film (2020).mp4", "Series/A Show/A Show S01E01.mkv", "Videos/A Talk.mp4"]),
        # The Movies folder inside it: its films go as films, and only so.
        (movies.parent, ["A Film (2020).mp4", "Series/A Show/A Show S01E01.mkv"], ["b.mp4"]),
    ):
        config.save_media_folder("media", folder)
        (movies.parent / "b.mp4").write_bytes(b"clip")
        found = transfer.gather(lib)
        assert sorted(
            rel.as_posix() for _, rel in found["movies"] if "Videos/" not in str(rel)
        ) == [f"Movies/{name}" for name in films]
        kept = [rel.as_posix() for _, rel in found["videos"]]
        assert sorted(name for name in kept if name.startswith("Videos/")) == [
            f"Videos/{name}" for name in videos
        ]
        assert "18+" not in "".join(rel.as_posix() for files in found.values() for _, rel in files)
    # Nor brought in from an export made before that.
    old = tmp_path / "Bear Media Export"
    (old / "Videos" / "18+").mkdir(parents=True)
    (old / "Videos" / "18+" / "A Film for Adults.mp4").write_bytes(b"adults")
    (old / "Videos" / "A Clip.mp4").write_bytes(b"clip")
    (old / "export.json").write_text(json.dumps({"format": 1, "parts": {"videos": {"files": 2}}}))
    (tmp_path / "clips").mkdir()
    config.save_media_folder("media", tmp_path / "clips")
    transfer.import_profile(lib, old, parts=["videos"])
    assert files_in(tmp_path / "clips") == ["A Clip.mp4"]


def test_no_sign_in_is_ever_in_an_export(
    lib: Library, filled: dict[str, Any], tmp_path: Path
) -> None:
    secret = "k" + "9" * 30  # a made-up key, as an add-on's own set-up carries one
    plain = {"id": "a.plain", "name": "Plain", "address": "https://plain.invalid/manifest.json",
             "version": "1", "types": ["movie"]}  # fmt: skip
    own = {"id": "a.own", "name": "Set Up", "version": "1", "types": ["movie"],
           "address": f"https://own.invalid/{secret}/manifest.json"}  # fmt: skip
    config.save_addons([plain, own], offered=[])
    config.accounts_path().parent.mkdir(parents=True, exist_ok=True)
    config.accounts_path().write_text(json.dumps({"spotify": {"refresh_token": secret}}))
    assert transfer.contents(lib)["parts"]["settings"] == {
        "addons": 1, "addons_left_out": ["Set Up"],
    }  # fmt: skip
    drive = tmp_path / "drive"
    drive.mkdir()
    said = transfer.export_profile(lib, drive, parts=transfer.PARTS, profile="D")
    folder = Path(said["folder"])
    everything = b"".join(p.read_bytes() for p in folder.rglob("*") if p.is_file())
    assert secret.encode() not in everything
    assert json.loads((folder / "settings/addons.json").read_text())["addons"] == [plain]
    assert "the add-on Set Up (set up again by its own address)" in said["left_out"]
    assert not any("accounts" in name or "devices" in name for name in files_in(folder))


def test_a_childs_export_never_names_an_add_on_for_adults(
    lib: Library, filled: dict[str, Any], tmp_path: Path
) -> None:
    made = [
        {"id": f"a.{name}", "name": name, "version": "1", "types": ["movie"], "adult": adult,
         "address": f"https://x.invalid/{path}manifest.json"}
        for name, adult, path in (("Films", False, ""), ("Grown", True, ""), ("Own", False, "k/"),
                                  ("Grown Own", True, "k/"))
    ]  # fmt: skip
    config.save_addons(made, offered=[])
    drive = tmp_path / "drive"
    drive.mkdir()
    addons.set_for_child(True)
    try:
        assert transfer.contents(lib)["parts"]["settings"] == {
            "addons": 1, "addons_left_out": ["Own"],
        }  # fmt: skip
        said = transfer.export_profile(lib, drive, parts=["settings"], profile="K")
    finally:
        addons.set_for_child(False)
    written = "".join(p.read_text() for p in Path(said["folder"]).rglob("*") if p.is_file())
    assert "Films" in written and "Grown" not in written
    assert transfer.contents(lib)["parts"]["settings"]["addons"] == 2  # anyone else's: as ever


def test_an_import_stopped_as_a_film_is_copied_leaves_nothing_behind(
    exported: Path, tmp_path: Path, app_home: Path
) -> None:
    folders = config.media_folders()
    shutil.rmtree(folders["movies"])
    folders["movies"].mkdir()
    other = another_library(tmp_path)
    try:
        with pytest.raises(MusicOrgError, match="was stopped"):
            transfer.import_profile(other, exported, parts=["movies"], should_stop=lambda: True)
    finally:
        other.close()
    assert files_in(folders["movies"]) == []


def test_an_export_is_never_made_inside_the_library_or_a_missing_folder(
    lib: Library, filled: dict[str, Any], tmp_path: Path
) -> None:
    for inside in (lib.root, lib.paths.music, lib.paths.reports):
        inside.mkdir(exist_ok=True)
        with pytest.raises(UserError):
            transfer.export_profile(lib, inside, parts=["records"], profile="D")
    with pytest.raises(UserError):
        transfer.export_profile(lib, tmp_path / "nowhere", parts=["records"], profile="D")
    with pytest.raises(UserError):
        transfer.export_profile(lib, tmp_path, parts=["everything"], profile="D")
    assert [p.name for p in lib.root.iterdir() if "Export" in p.name] == []


def test_export_file_keeps_to_its_folder_and_never_writes_over(
    tmp_path: Path, lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = fileops.make_export_folder(tmp_path, "An Export", forbidden=[lib.root])
    source = tmp_path / "song.m4a"
    source.write_bytes(b"sound")
    first = fileops.export_file(source, root, "Music/A/song.m4a", forbidden=[lib.root])
    second = fileops.export_file(b"other", root, "Music/A/song.m4a", forbidden=[lib.root])
    assert (first.name, second.name) == ("song.m4a", "song (2).m4a")
    assert (first.read_bytes(), second.read_bytes()) == (b"sound", b"other")
    assert source.read_bytes() == b"sound"  # the original is only read
    for bad in ("../outside.m4a", "/etc/outside", "Music/../../outside"):
        with pytest.raises(OutsideLibraryError):
            fileops.export_file(source, root, bad, forbidden=[lib.root])
    with pytest.raises(UserError):
        fileops.export_file(source, lib.paths.music, "x.m4a", forbidden=[lib.root])
    for missing in (tmp_path / "gone.m4a", tmp_path):  # nothing there, and a folder
        with pytest.raises(UserError):
            fileops.export_file(missing, root, "Music/B/x.m4a", forbidden=[lib.root])
    assert not (root / "Music" / "B").exists()

    # A copy that fails part way leaves nothing behind: no half file, no temp file.
    def fails(src: Path, dst: Path) -> None:
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(fileops, "_replace", fails)
    with pytest.raises(FileOperationError, match="No space left"):
        fileops.export_file(source, root, "Music/A/full.m4a", forbidden=[lib.root])
    assert sorted(p.name for p in root.rglob("*") if p.is_file()) == ["song (2).m4a", "song.m4a"]
    assert not list(tmp_path.glob("outside*"))


@pytest.fixture
def exported(lib: Library, filled: dict[str, Any], tmp_path: Path) -> Path:
    drive = tmp_path / "drive"
    drive.mkdir()
    said = transfer.export_profile(lib, drive, parts=transfer.PARTS, profile="D", app={"a": 1})
    return Path(said["folder"])


def another_library(tmp_path: Path) -> Library:
    root = tmp_path / "second library"
    library.init(root)
    return library.open(root, write=True, command="test")


def test_an_import_brings_an_export_into_another_library(
    exported: Path, filled: dict[str, Any], tmp_path: Path, app_home: Path
) -> None:
    folders = config.media_folders()
    shutil.rmtree(folders["movies"])  # another computer: nothing kept on it yet
    folders["movies"].mkdir()
    before = files_in(exported)
    other = another_library(tmp_path)
    try:
        would = transfer.import_profile(other, exported, parts=transfer.PARTS, dry_run=True)
        assert would["songs"] == {"brought": 2, "already": 0, "beside": 1}
        assert would["films"] == {"brought": 3, "already": 0} and would["records"] == "taken"
        assert files_in(other.paths.music) == []  # a dry run writes nothing

        ticks: list[tuple[int, int, str]] = []
        said = transfer.import_profile(
            other, exported, parts=transfer.PARTS, tick=lambda *now: ticks.append(now)
        )
        # The films are told of as they come too (2026-12-24: the last song's name stood there).
        assert ticks[-3:] == [
            (0, 3, "A Film (2020).mp4"), (1, 3, "A Show S01E01.mkv"), (2, 3, "A Talk.mp4"),
        ]  # fmt: skip
        assert files_in(other.paths.music) == [
            "Band/Tunes (2020)/01 One.m4a", "Band/Tunes (2020)/02 Two.m4a",
            "Band/Tunes (2020)/cover.jpg",
        ]  # fmt: skip
        with open_index(other.paths, write=False) as index:
            assert sorted(row["musicorg_id"] for row in index.library_tracks()) == sorted(
                filled["ids"]
            )
        # The records came with it: the heart, and the playlist with its songs.
        shown = listening.get(other)
        assert shown["favourites"] == [filled["ids"][0]]
        assert [(p["name"], p["track_ids"]) for p in shown["playlists"]] == [
            ("Road Trip", filled["ids"])
        ]
        # Films and videos went where kept ones go, with a series in its folder.
        assert files_in(folders["movies"]) == [
            "A Film (2020).mp4", "Series/A Show/A Show S01E01.mkv", "Videos/A Talk.mp4",
        ]  # fmt: skip
        assert (said["records"], said["app"], said["profile"]) == ("taken", {"a": 1}, "D")

        # Brought in again, nothing is added: every song and film is here already, and
        # the library has records of its own now.
        again = transfer.import_profile(other, exported, parts=transfer.PARTS)
        assert again["songs"] == {"brought": 0, "already": 2, "beside": 0}
        assert again["films"] == {"brought": 0, "already": 3} and again["records"] == "here"
        assert len(files_in(other.paths.music)) == 3

        # The songs came in one batch, and undo takes them back out.
        pipeline.undo(other, said["batch_id"])
        assert [f for f in files_in(other.paths.music) if f.endswith(".m4a")] == []
    finally:
        other.close()
    assert files_in(exported) == before  # the export itself was only read


def songs_here(lib: Library) -> list[str]:
    return [name for name in files_in(lib.paths.music) if name.endswith(".m4a")]


def test_an_import_stopped_part_way_goes_on_where_it_was(
    exported: Path, filled: dict[str, Any], tmp_path: Path
) -> None:
    """2026-12-28: the songs were put in the library's list after the last one had come, so
    an import cut short left songs no list showed, and the next brought them in twice."""
    other = another_library(tmp_path)
    asked = iter([False, True])
    try:
        with pytest.raises(UserError, match="1 of its 2 songs had come in") as said:
            transfer.import_profile(
                other, exported, parts=["music"], should_stop=lambda: next(asked)
            )
        assert "Import it again" in str(said.value) and ".." not in str(said.value)
        with open_index(other.paths, write=False) as index:
            assert [row["musicorg_id"] for row in index.library_tracks()] == filled["ids"][:1]

        again = transfer.import_profile(other, exported, parts=["music"])
        assert again["songs"] == {"brought": 1, "already": 1, "beside": 1}
        assert songs_here(other) == [
            "Band/Tunes (2020)/01 One.m4a", "Band/Tunes (2020)/02 Two.m4a",
        ]  # fmt: skip
        with open_index(other.paths, write=False) as index:
            assert [row["musicorg_id"] for row in index.library_tracks()] == filled["ids"]
    finally:
        other.close()


def test_an_import_lists_what_a_scan_of_the_library_does(
    exported: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Files put in the library's folder by hand: a WAV is listed, a film isn't. And an index
    that can't be written (a full disk) ends it with how many had come in."""
    folder = exported / "Music" / "Band" / "Tunes (2020)"
    (folder / "by hand.wav").write_bytes(b"RIFF")
    (folder / "a film.mov").write_bytes(b"film")
    other = another_library(tmp_path)
    try:
        transfer.import_profile(other, exported, parts=["music"])
        with open_index(other.paths, write=True) as index:
            as_it_was = {row["rel_path"] for row in index.library_tracks()}
            index.remove_library_tracks(sorted(as_it_was))
            scan.scan_library(other, index)
            assert {row["rel_path"] for row in index.library_tracks()} == as_it_was
        assert "Music/Band/Tunes (2020)/by hand.wav" in as_it_was and len(as_it_was) == 3
    finally:
        other.close()

    (tmp_path / "third").mkdir()
    third = another_library(tmp_path / "third")
    try:
        put, puts = Index.put_library_tracks, []

        def full(self: Index, tracks: Any) -> None:
            puts.append(tracks)
            if len(puts) == 3:  # none left in no list, the first song, the second
                raise sqlite3.OperationalError("database or disk is full")
            put(self, tracks)

        monkeypatch.setattr(Index, "put_library_tracks", full)
        with pytest.raises(UserError, match="disk is full. 1 of its 3 songs had come in"):
            transfer.import_profile(third, exported, parts=["music"])
    finally:
        third.close()


def test_songs_an_import_left_in_no_list_are_known_for_what_they_are(
    exported: Path, filled: dict[str, Any], tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The engine stopped outright (or an import from before 2026-12-28 did): the songs are
    in the folder and in no list. They're listed, not brought in beside themselves."""
    other = another_library(tmp_path)
    try:
        transfer.import_profile(other, exported, parts=["music"])
        with open_index(other.paths, write=True) as index:
            index.remove_library_tracks([row["rel_path"] for row in index.library_tracks()])
        would = transfer.import_profile(other, exported, parts=["music"], dry_run=True)
        assert would["songs"] == {"brought": 0, "already": 2, "beside": 0}
        with open_index(other.paths, write=False) as index:
            assert index.library_tracks() == []  # a dry run changes nothing

        said = transfer.import_profile(other, exported, parts=["music"])
        assert said["songs"] == {"brought": 0, "already": 2, "beside": 0}
        assert len(songs_here(other)) == 2
        with open_index(other.paths, write=False) as index:
            assert [row["musicorg_id"] for row in index.library_tracks()] == filled["ids"]

        # Another song at the same place isn't taken for it: both are kept.
        mine = other.paths.music / "Band/Tunes (2020)/02 Two.m4a"
        tags.write_tags(mine, tags.TrackTags(musicorg_id=tags.new_track_id()))
        with open_index(other.paths, write=True) as index:
            index.put_library_tracks([scan.song_row(other, mine)])
        said = transfer.import_profile(other, exported, parts=["music"])
        assert said["songs"] == {"brought": 1, "already": 1, "beside": 0}
        assert "Band/Tunes (2020)/02 Two (2).m4a" in songs_here(other)
    finally:
        other.close()


def test_an_import_cut_short_at_a_film_has_its_playlists(
    exported: Path, filled: dict[str, Any], tmp_path: Path, app_home: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    """2026-12-28: they came after the films, so with one that couldn't be copied, a song
    played before the import was tried again, and the library had plays of its own."""
    folders = config.media_folders()
    shutil.rmtree(folders["movies"])
    folders["movies"].mkdir()
    keep = fileops.keep_media

    def full(*args: Any, **kw: Any) -> Path:
        raise FileOperationError("The disk is full.")

    other = another_library(tmp_path)
    try:
        monkeypatch.setattr(fileops, "keep_media", full)
        with pytest.raises(MusicOrgError, match="disk is full"):
            transfer.import_profile(other, exported, parts=transfer.PARTS)
        listening.played(other, filled["ids"][1])
        monkeypatch.setattr(fileops, "keep_media", keep)
        said = transfer.import_profile(other, exported, parts=transfer.PARTS)
        assert said["records"] == "here" and said["films"]["brought"] == 3
        shown = listening.get(other)
        assert [p["name"] for p in shown["playlists"]] == ["Road Trip"]
        assert shown["favourites"] == [filled["ids"][0]]
    finally:
        other.close()


def test_an_import_that_stops_has_brought_everything_that_isnt_a_file(
    exported: Path, tmp_path: Path, app_home: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-29: a full disk at a film, and the plugins, the Watchlist and what's watched
    never came, with nothing said of them."""
    (exported / "settings" / "addons.json").write_text(
        json.dumps(
            {"addons": [{"address": "https://a.test/manifest.json", "id": "a", "name": "A"}]}
        )
    )
    config.save_addons([])
    folders = config.media_folders()
    shutil.rmtree(folders["movies"])
    folders["movies"].mkdir()
    keep, left = fileops.keep_media, [1]

    def full(*args: Any, **kw: Any) -> Path:
        if not left:
            raise FileOperationError("Couldn't keep it: No space left on device.")
        left.pop()
        return keep(*args, **kw)

    monkeypatch.setattr(fileops, "keep_media", full)
    other = another_library(tmp_path)
    try:
        runner = transfer.Runner()
        runner.start(
            "import",
            lambda tick: transfer.import_profile(other, exported, parts=transfer.PARTS, tick=tick),
        )
        runner.wait(60)
        last = runner.status()["last"]
    finally:
        other.close()
    assert last is not None and last["ok"] is False
    assert "1 of its 3 films and videos had come in" in last["message"]
    came = last["summary"]
    assert (came["app"], came["addons"], came["records"]) == ({"a": 1}, 1, "taken")
    assert came["songs"]["brought"] == 2 and "films" not in came
    assert [one["name"] for one in config.load_addons() or []] == ["A"]


def test_a_file_of_an_export_that_cant_be_read_is_passed_over_and_named(
    exported: Path, tmp_path: Path, app_home: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-29: every import of it stopped there, and what came after never came."""
    folders = config.media_folders()
    shutil.rmtree(folders["movies"])
    folders["movies"].mkdir()
    read, bad = fileops._read_part, ("01 One.m4a", "A Film (2020).mp4")

    def damaged(file: Any, src: Path, size: int) -> bytes:
        if src.name in bad:
            raise SourceReadError(f"{src.name} couldn't be read: Input/output error.")
        return read(file, src, size)

    monkeypatch.setattr(fileops, "_read_part", damaged)
    other = another_library(tmp_path)
    try:
        said = transfer.import_profile(other, exported, parts=transfer.PARTS)
        assert said["unread"] == list(bad)
        assert said["songs"] == {"brought": 1, "already": 0, "beside": 1}
        assert said["films"] == {"brought": 2, "already": 0} and said["app"] == {"a": 1}
        assert songs_here(other) == ["Band/Tunes (2020)/02 Two.m4a"]
        assert files_in(folders["movies"]) == [
            "Series/A Show/A Show S01E01.mkv", "Videos/A Talk.mp4",
        ]  # fmt: skip
        # The whole drive gone is another thing: it stops, and says so.
        (exported / fileops.EXPORT_MARK).unlink()
        with pytest.raises(UserError, match="drive still connected"):
            transfer._keep(
                other, exported, [(exported / "Movies" / bad[1], folders["movies"] / bad[1])],
                folders, [], dry_run=False,
            )  # fmt: skip
    finally:
        other.close()


def test_a_file_that_cant_be_opened_is_told_from_a_place_that_cant_be_written(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    with pytest.raises(SourceReadError, match="nowhere.mp4 couldn't be read"):
        fileops._reading(tmp_path / "nowhere.mp4")

    class Bad:
        def read(self, size: int) -> bytes:
            raise OSError(5, "Input/output error")

    with pytest.raises(SourceReadError, match="A.mp4 couldn't be read: Input/output error"):
        fileops._read_part(Bad(), tmp_path / "A.mp4", 10)  # type: ignore[arg-type]


def test_an_import_that_wouldnt_fit_isnt_begun(
    exported: Path, tmp_path: Path, app_home: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    folders = config.media_folders()
    shutil.rmtree(folders["movies"])
    folders["movies"].mkdir()
    usage = shutil.disk_usage(tmp_path)
    monkeypatch.setattr(tools.shutil, "disk_usage", lambda path: usage._replace(free=10**9))
    other = another_library(tmp_path)
    try:
        with pytest.raises(UserError, match="isn't room for that here.*Nothing has come in"):
            transfer.import_profile(other, exported, parts=transfer.PARTS)
        assert files_in(other.paths.music) == [] and files_in(folders["movies"]) == []
        assert listening.get(other)["playlists"] == []
        # What has no files needs no room, and what would come is still said.
        assert transfer.import_profile(other, exported, parts=["records"])["records"] == "taken"
        transfer.import_profile(other, exported, parts=transfer.PARTS, dry_run=True)
    finally:
        other.close()


def test_films_whose_disk_is_away_need_no_room_here(
    exported: Path, tmp_path: Path, app_home: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-29: they were counted against the Mac's own disk, and nothing at all came."""
    away = Path("/Volumes/No Such Disk/Movies")
    looked: list[Path] = []

    def room_in(folder: Path, size: int) -> bool:
        looked.append(folder)
        return size < 1000

    monkeypatch.setattr(tools, "room_in", room_in)
    big = tmp_path / "A Big Film.mp4"
    big.write_bytes(b"x" * 5000)
    transfer._check_room([(tmp_path, tmp_path / "gone"), (away, big)])
    assert looked == []
    with pytest.raises(UserError, match="isn't room for that here"):
        transfer._check_room([(tmp_path, big)])


def test_an_import_that_stops_counts_only_the_songs_that_came(
    exported: Path, tmp_path: Path, app_home: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-29: one that couldn't be read was counted among them."""
    read, copy = fileops._read_part, fileops.copy_in

    def damaged(file: Any, src: Path, size: int) -> bytes:
        if src.name == "01 One.m4a":
            raise SourceReadError(f"{src.name} couldn't be read: Input/output error.")
        return read(file, src, size)

    def full(batch: Any, src: Path, rel: Any) -> Path:
        if src.suffix != ".m4a":
            raise OSError(28, "No space left on device")
        return copy(batch, src, rel)

    monkeypatch.setattr(fileops, "_read_part", damaged)
    monkeypatch.setattr(fileops, "copy_in", full)
    other = another_library(tmp_path)
    try:
        with pytest.raises(
            transfer.ImportStoppedError, match="1 of its 2 songs had come in"
        ) as why:
            transfer.import_profile(other, exported, parts=["music"])
        assert why.value.summary["unread"] == ["01 One.m4a"]
    finally:
        other.close()


def test_an_export_whose_drive_is_away_isnt_said_to_be_no_export(tmp_path: Path) -> None:
    with pytest.raises(UserError, match="drive it's on still connected"):
        transfer.read_export(tmp_path / "Unplugged" / "Export")
    with pytest.raises(UserError, match="isn't a Bear Media export"):
        transfer.read_export(tmp_path)


def test_a_film_whose_name_was_taken_isnt_brought_in_again_and_again(
    exported: Path, tmp_path: Path, app_home: Path
) -> None:
    """2026-12-29: it landed as "(2)", and the next import looked only at the plain name."""
    folders = config.media_folders()
    shutil.rmtree(folders["movies"])
    folders["movies"].mkdir()
    (folders["movies"] / "A Film (2020).mp4").write_bytes(b"another film of that name")
    who = "Who_.mp4" if os.name == "nt" else "Who?.mp4"  # (Windows has no such name)
    (exported / "Movies" / who).write_bytes(b"who")
    other = another_library(tmp_path)
    try:
        first = transfer.import_profile(other, exported, parts=["movies"])
        assert first["films"]["brought"] == 3
        there = files_in(folders["movies"])
        assert "A Film (2020) (2).mp4" in there and "Who_.mp4" in there
        again = transfer.import_profile(other, exported, parts=["movies"])
        assert again["films"] == {"brought": 0, "already": 3}
        assert files_in(folders["movies"]) == there
    finally:
        other.close()


def test_the_channels_a_library_follows_stay_when_an_exports_records_come(
    exported: Path, tmp_path: Path
) -> None:
    """2026-12-29: a library with no song hearted, played or listed was taken for one with
    nothing of its own, and the channels it follows went."""
    mine, both, theirs = ("UC" + letter * 22 for letter in "abc")
    note = exported / "records" / "state.json"
    kept = json.loads(note.read_text())
    kept[listening.KEY]["channels"] = {
        theirs: {"name": "Theirs", "since": "2026-01-01T00:00:00Z"},
        both: {"name": "An old name", "since": "2026-01-01T00:00:00Z"},
    }
    note.write_text(json.dumps(kept))
    other = another_library(tmp_path)
    try:
        listening.follow(other, mine, True, name="Mine")
        listening.follow(other, both, True, name="Both")
        said = transfer.import_profile(other, exported, parts=["records"])
        assert said["records"] == "taken"
        names = {one["name"] for one in listening.followed(other)}
        assert names == {"Mine", "Both", "Theirs"}
        assert [p["name"] for p in listening.get(other)["playlists"]] == ["Road Trip"]
    finally:
        other.close()


def test_an_export_that_wouldnt_fit_isnt_begun(
    lib: Library, filled: dict[str, Any], tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    drive = tmp_path / "drive"
    drive.mkdir()
    usage = shutil.disk_usage(drive)
    monkeypatch.setattr(tools.shutil, "disk_usage", lambda path: usage._replace(free=10**9))
    with pytest.raises(UserError, match="isn't room"):
        transfer.export_profile(lib, drive, parts=transfer.PARTS, profile="D")
    assert list(drive.iterdir()) == []


def test_an_export_that_fails_part_way_says_its_folder_isnt_one(
    lib: Library, filled: dict[str, Any], tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    drive = tmp_path / "drive"
    drive.mkdir()
    write, left = fileops.export_file, [1]

    def pulled_out(*args: Any, **kw: Any) -> Path:
        if not left:
            raise FileOperationError("Couldn't write there: no such device.")
        left.pop()
        return write(*args, **kw)

    monkeypatch.setattr(fileops, "export_file", pulled_out)
    with pytest.raises(UserError, match="no such device. The folder .*isn't a whole export"):
        transfer.export_profile(lib, drive, parts=["music"], profile="D", today="2026-10-12")
    (folder,) = drive.iterdir()
    assert not (folder / fileops.EXPORT_MARK).exists()


def test_a_library_with_records_of_its_own_keeps_them(
    exported: Path, tmp_path: Path, audio: AudioFixtures
) -> None:
    other = another_library(tmp_path)
    try:
        mine = song(other, audio, "Mine/Own.m4a", "Own")
        listening.set_favourite(other, mine, True)
        said = transfer.import_profile(other, exported, parts=["records"])
        assert said["records"] == "kept_own"
        assert listening.get(other)["favourites"] == [mine]
        assert listening.get(other)["playlists"] == []
    finally:
        other.close()


def test_only_a_whole_export_of_this_kind_is_read(
    exported: Path, tmp_path: Path, lib: Library
) -> None:
    with pytest.raises(UserError, match="isn't a Bear Media export"):
        transfer.import_profile(lib, tmp_path, parts=["music"])
    (exported / "export.json").write_text(json.dumps({"format": 99}))
    with pytest.raises(UserError, match="newer Bear Media"):
        transfer.import_profile(lib, exported, parts=["music"])


def test_one_export_or_import_at_a_time_with_how_far_it_has_got() -> None:
    import threading

    runner = transfer.Runner()
    assert runner.status() == {"working": None, "last": None}
    told, go, ended = threading.Event(), threading.Event(), []

    def work(tick: transfer.Tick) -> dict[str, Any]:
        tick(1, 4, "a song.m4a")
        told.set()
        go.wait(60)
        return {"folder": "somewhere"}

    runner.start("export", work, finished=ended.append)
    with pytest.raises(UserError, match="under way already"):
        runner.start("import", work)
    assert told.wait(60)  # its thread may not have begun yet, on a busy computer
    assert runner.status()["working"] == {
        "kind": "export",
        "done": 1,
        "total": 4,
        "name": "a song.m4a",
    }
    go.set()
    runner.wait(5)
    done = {"kind": "export", "ok": True, "summary": {"folder": "somewhere"}}
    assert runner.status() == {"working": None, "last": done} and ended == [done]

    def fails(tick: transfer.Tick) -> dict[str, Any]:
        raise UserError("That folder isn't there.")

    runner.start("import", fails)
    runner.wait(5)
    assert runner.status()["last"] == {
        "kind": "import", "ok": False, "message": "That folder isn't there.",
    }  # fmt: skip
