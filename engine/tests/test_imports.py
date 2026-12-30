"""imports (v0.3): a playlist from elsewhere, each song found on YouTube Music.

YouTube Music's answers are recordings or stand-ins, so nothing here reaches the network.
"""

from __future__ import annotations

import contextlib
import json
import os
import shutil
import sqlite3
from collections.abc import Iterator
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

import pytest
from index_support import candidate
from test_discover import own
from test_pipeline import (  # noqa: F401  (a fixture)
    album_lookups,
    jobs,
    music_files,
    run_queue,
    settings,
)
from test_rpc import (  # noqa: F401  (fixtures)
    Capture,
    code,
    opened,
    out,
    result,
    root,
    server,
    wait_job,
)

from musicorg import (
    config,
    imports,
    library,
    listening,
    pipeline,
    queue,
    rpc,
    scan,
    tags,
    tools,
    youtube,
)
from musicorg.errors import SignInError, UserError, YouTubeError, YouTubePausedError
from musicorg.index import open_index
from musicorg.library import Library
from musicorg.youtube import Candidate

JAZZ = "RDCLAK5uy_neriXH6JbZPr7Pf4LOi5bGQP-_lWRZXs4"  # a recorded playlist: 10 songs, 2 videos
VIDEO = "MUSIC_VIDEO_TYPE_OMV"


def find(lib: Library, *tracks: dict[str, Any]) -> list[dict[str, Any]]:
    with open_index(lib.paths, write=True) as index:
        return imports.find(lib, index, list(tracks))


def named(title: str, *artists: str, seconds: int | None = 200, **more: Any) -> dict[str, Any]:
    return {"title": title, "artists": list(artists), "duration_s": seconds, **more}


def from_youtube(found: Candidate) -> dict[str, Any]:
    return named(found.title, *found.artists, seconds=found.duration_s, candidate=found.to_dict())


@pytest.fixture
def searches(monkeypatch: pytest.MonkeyPatch) -> dict[str, list[Candidate]]:
    """YouTube Music's song search, answered from this dict by what the query has in it."""
    answers: dict[str, list[Candidate]] = {}
    asked: list[str] = []

    def search(query: str, limit: int = 10, **_: Any) -> list[Candidate]:
        asked.append(query)
        return [c for words, found in answers.items() if words in query.lower() for c in found]

    monkeypatch.setattr(youtube, "search_songs", search)
    answers["__asked__"] = asked  # type: ignore[assignment]
    return answers


# ---- the link ----------------------------------------------------------------------------


@pytest.mark.parametrize(
    "link",
    [
        "https://music.youtube.com/playlist?list=PLabc_DEF-123456789",
        "https://www.youtube.com/playlist?list=PLabc_DEF-123456789&si=whatever",
        "music.youtube.com/watch?v=melodyAAAAA&list=PLabc_DEF-123456789",
        "https://music.youtube.com/browse/VLPLabc_DEF-123456789",
        "  PLabc_DEF-123456789 ",
        "VLPLabc_DEF-123456789",
    ],
)
def test_a_playlists_link_in_any_of_its_shapes(link: str) -> None:
    assert imports.youtube_playlist_id(link) == "PLabc_DEF-123456789"


@pytest.mark.parametrize(
    ("link", "says"),
    [
        ("", "Paste a playlist's link"),
        ("https://open.spotify.com/playlist/37i9dQZF1DX", "isn't a YouTube"),
        ("https://music.youtube.com/watch?v=melodyAAAAA", "not a playlist"),
        ("https://music.youtube.com/playlist?list=LM", "only\nyou can open".replace("\n", " ")),
        ("not a link at all", "doesn't look like"),
    ],
)
def test_a_link_that_isnt_a_playlist_says_what_to_do(link: str, says: str) -> None:
    with pytest.raises(UserError, match=says):
        imports.youtube_playlist_id(link)


# ---- reading it --------------------------------------------------------------------------


def test_a_youtube_playlist_is_read_with_its_name_and_songs() -> None:
    found = imports.from_youtube(f"https://music.youtube.com/playlist?list={JAZZ}")
    assert found["source"] == "youtube" and found["name"]
    assert len(found["tracks"]) == 12
    first = found["tracks"][0]
    assert set(first) == {"title", "artists", "album", "duration_s", "is_explicit", "candidate"}
    assert first["candidate"]["video_id"] and first["artists"]
    assert first["candidate"]["title"] == first["title"]
    kinds = [track["candidate"]["video_type"] for track in found["tracks"]]
    assert kinds.count(youtube.OFFICIAL_AUDIO) == 10 and kinds.count(VIDEO) == 2


def test_a_playlist_youtube_wont_show(monkeypatch: pytest.MonkeyPatch) -> None:
    def refuse(live: Any) -> Any:
        raise KeyError("contents")  # what ytmusicapi does with a private playlist's page

    monkeypatch.delenv(youtube.REPLAY_ENV, raising=False)
    monkeypatch.setattr(youtube, "fetch_live", refuse)
    with pytest.raises(YouTubeError, match="Unlisted or Public"):
        youtube.playlist("PLabc_DEF-123456789")
    with pytest.raises(YouTubeError, match="isn't a playlist's id"):
        youtube.playlist("not an id!")


@pytest.mark.parametrize(
    ("listed", "whole", "more"),
    [
        (1100, 2400, True),  # what's read of a long one: a thousand, and the page it began with
        (1100, None, True),
        (1100, 1100, False),  # all of it, though it's as long as is ever read
        (40, 40, False),
        (40, 41, False),  # one nobody can play any more: there's nothing more to read
    ],
)
def test_a_playlist_longer_than_is_read_says_so(
    monkeypatch: pytest.MonkeyPatch, listed: int, whole: int | None, more: bool
) -> None:
    """2026-12-30: the first songs of a long one were counted as all of it, with nothing said."""
    monkeypatch.setattr(youtube, "_fetch", lambda kind, key, live: {
        "title": "Everything", "trackCount": whole,
        "tracks": [{"videoId": f"song{n:07d}", "title": f"Song {n}"} for n in range(listed)],
    })  # fmt: skip
    found = imports.from_youtube("https://music.youtube.com/playlist?list=PLabc_DEF-123456789")
    assert (len(found["tracks"]), found["more"]) == (listed, more)


# ---- finding the songs -------------------------------------------------------------------


def test_songs_from_a_youtube_playlist_need_no_search(
    lib: Library, searches: dict[str, list[Candidate]]
) -> None:
    mine, new = (
        candidate("ownedAAAAAA", "Mine", ("Band",)),
        candidate("newBBBBBBBB", "New", ("Band",)),
    )
    own(lib, ("Mine", "Band", "ownedAAAAAA"), ("Elsewhere", "Other Band", None))
    # The owner's copy under another YouTube id, or from their own files, still counts.
    same = candidate("otherCCCCCC", "Elsewhere", ("Other Band",))
    found = find(lib, from_youtube(mine), from_youtube(new), from_youtube(same))
    assert [f["state"] for f in found] == ["owned", "found", "owned"]
    assert [found[0]["track_id"], found[2]["track_id"]] == ["t_0", "t_1"]
    assert found[1]["candidate"]["video_id"] == "newBBBBBBBB"
    assert searches["__asked__"] == []


def test_a_music_video_is_swapped_for_the_song(
    lib: Library, searches: dict[str, list[Candidate]]
) -> None:
    video = candidate("videoAAAAAA", "Tune", ("Band",), 251, video_type=VIDEO)
    searches["band tune"] = [
        candidate("liveBBBBBBB", "Tune (Live)", ("Band",), 251),
        candidate("songCCCCCCC", "Tune", ("Band",), 214),  # the song: another length
    ]
    (found,) = find(lib, from_youtube(video))
    assert found["state"] == "found" and found["candidate"]["video_id"] == "songCCCCCCC"
    # Nothing on YouTube Music is the song: it's not found, not the video itself.
    searches.clear()
    assert find(lib, from_youtube(video)) == [{"state": "not_found"}]


def saved_video(lib: Library, title: str, artist: str, video_id: str) -> str:
    """One saved video in the library's index. Returns its id."""
    with open_index(lib.paths, write=True) as index:
        index.put_library_tracks([{
            "rel_path": f"Music/Videos/{artist}/{title}.mp4", "musicorg_id": "v_0", "size": 0,
            "mtime_ns": 0, "title": title, "artist": artist, "album": None, "duration_s": 251.0,
            "source": "youtube_music", "source_id": video_id, "only_copy": 0, "origin_path": None,
            "details_json": "{}", "match": None,
        }])  # fmt: skip
    return "v_0"


def test_a_song_here_only_as_a_saved_video(
    lib: Library, searches: dict[str, list[Candidate]]
) -> None:
    """2026-12-30: it said "In your library", and was left out of the playlist, with nothing
    said: a saved video isn't the song, and had no id to put in it."""
    video = candidate("videoAAAAAA", "Tune", ("Band",), 251, video_type=VIDEO)
    mine = saved_video(lib, "Tune", "Band", "videoAAAAAA")
    # The song itself is on YouTube Music: it's downloaded, as for any other video's entry.
    searches["band tune"] = [candidate("songCCCCCCC", "Tune", ("Band",), 214)]
    (found,) = find(lib, from_youtube(video))
    assert (found["state"], found["candidate"]["video_id"]) == ("found", "songCCCCCCC")
    # Only something like it is there, or nothing: the video goes in the playlist.
    searches["band tune"] = [candidate("liveBBBBBBB", "Tune (Live)", ("Band",), 251)]
    assert find(lib, from_youtube(video)) == [{"state": "owned", "track_id": mine}]
    searches.clear()
    assert find(lib, from_youtube(video)) == [{"state": "owned", "track_id": mine}]
    # A track that is the song and was saved as a video is only ever here once.
    song = candidate("videoAAAAAA", "Tune", ("Band",), 251)
    assert find(lib, from_youtube(song)) == [{"state": "owned", "track_id": mine}]
    # The owner has the song too: that's the one.
    own(lib, ("Tune", "Band", "songCCCCCCC"))
    (found,) = find(lib, from_youtube(video))
    assert found == {"state": "owned", "track_id": "t_1"}


def test_a_line_that_names_its_own_file_here_is_that_song(lib: Library) -> None:
    mine = saved_video(lib, "Tune", "Band", "videoAAAAAA")
    found = find(lib, named("Whatever", "Whoever", track_id=mine))
    assert found == [{"state": "owned", "track_id": mine}]


def test_a_song_named_by_another_service(
    lib: Library, searches: dict[str, list[Candidate]]
) -> None:
    own(lib, ("Got It", "Band", None))
    searches["band certain"] = [candidate("certainAAAA", "Certain", ("Band",), 200)]
    searches["band longer"] = [candidate("longerBBBBB", "Longer", ("Band",), 260)]
    searches["band video only"] = [
        candidate("uploadCCCCC", "Video Only", ("Band",), 200, video_type=VIDEO)
    ]
    found = find(
        lib,
        named("Got It", "Band"),
        named("Certain", "Band"),
        named("Longer", "Band"),
        named("Video Only", "Band"),
        named("Nowhere", "Nobody"),
    )
    assert [f["state"] for f in found] == ["owned", "found", "unsure", "unsure", "not_found"]
    assert found[0] == {"state": "owned", "track_id": "t_0"}
    assert found[2]["why"] == "The length is different."
    assert found[3]["why"] == "It isn't youtube music's official audio.".capitalize()
    assert "why" not in found[1]
    asked = searches["__asked__"]
    assert not any("got it" in query.lower() for query in asked)  # owned: no search


def test_a_song_whose_playlist_gives_no_length(
    lib: Library, searches: dict[str, list[Candidate]]
) -> None:
    # A text file or Last.fm names a song and its artist, and nothing more.
    searches["band certain"] = [candidate("certainAAAA", "Certain", ("Band",), 200)]
    searches["band live one"] = [candidate("liveBBBBBBB", "Live One (Live)", ("Band",), 200)]
    searches["band video only"] = [
        candidate("uploadCCCCC", "Video Only", ("Band",), 200, video_type=VIDEO)
    ]
    found = find(
        lib,
        named("Certain", "Band", seconds=None),
        named("Live One", "Band", seconds=None),
        named("Video Only", "Band", seconds=None),
    )
    # The same artist, title and version of official audio is enough...
    assert found[0]["state"] == "found" and found[0]["candidate"]["video_id"] == "certainAAAA"
    # ...and anything less is still unsure, for its own reason: never "the length".
    assert [f["state"] for f in found[1:]] == ["unsure", "unsure"]
    assert found[1]["why"] == "It may be another version."
    assert found[2]["why"] == "It isn't youtube music's official audio.".capitalize()


def test_a_song_already_waiting_to_download(
    lib: Library, searches: dict[str, list[Candidate]], monkeypatch: pytest.MonkeyPatch
) -> None:
    new = candidate("newBBBBBBBB", "New", ("Band",))
    monkeypatch.setattr(youtube, "get_track", lambda video_id: new)
    with open_index(lib.paths, write=True) as index:
        pipeline.apply(lib, index, pipeline.plan_download(lib, index, ["newBBBBBBBB"]).plan_id)
    assert queue.downloads(lib.paths)[0]["state"] == "queued"
    (found,) = find(lib, from_youtube(new))
    assert found["state"] == "queued" and found["candidate"]["video_id"] == "newBBBBBBBB"


def test_a_song_whose_download_failed_isnt_on_its_way(
    lib: Library, searches: dict[str, list[Candidate]], monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-28: it was said to be on its way already, and was left out of the download, so
    it never came. Asked for again, it takes the failed one's place in Downloads."""
    new = candidate("newBBBBBBBB", "New", ("Band",))
    monkeypatch.setattr(youtube, "get_track", lambda video_id: new)

    def ask() -> None:
        with open_index(lib.paths, write=True) as index:
            pipeline.apply(lib, index, pipeline.plan_download(lib, index, ["newBBBBBBBB"]).plan_id)

    for ended in ("failed", "needs_review"):
        ask()
        (row,) = queue.downloads(lib.paths)
        with sqlite3.connect(lib.paths.queue_file) as db:
            db.execute("UPDATE jobs SET state = ? WHERE id = ?", (ended, row["job_id"]))
        assert [r["state"] for r in queue.downloads(lib.paths)] == [ended]
        (found,) = find(lib, from_youtube(new))
        assert found["state"] == "found"
    ask()
    assert [r["state"] for r in queue.downloads(lib.paths)] == ["queued"]


def test_a_song_whose_search_cant_be_read_doesnt_end_the_import(
    lib: Library, searches: dict[str, list[Candidate]], monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-28: one odd answer ended it, and Carry On began at the same song each time.
    Three in a row are the service's own trouble, and end it as before."""
    searches["band fine"] = [candidate("fineAAAAAAA", "Fine", ("Band",), 200)]
    answered = youtube.search_songs

    def search(query: str, limit: int = 10, **more: Any) -> list[Candidate]:
        if "odd" in query.lower():
            raise YouTubeError("YouTube Music's answer couldn't be read.")
        return answered(query, limit, **more)

    monkeypatch.setattr(youtube, "search_songs", search)
    odd, fine = named("Odd", "Band"), named("Fine", "Band")
    found = find(lib, odd, fine, odd, odd, fine)
    assert [f["state"] for f in found] == ["not_found", "found", "not_found", "not_found", "found"]
    assert found[0]["unread"] is True and "couldn't be read just now" in found[0]["why"]
    with pytest.raises(YouTubeError):
        find(lib, fine, odd, odd, odd, fine)

    def refused(query: str, limit: int = 10, **_: Any) -> list[Candidate]:
        raise YouTubePausedError("Resting until 3:10am.", datetime.now(UTC))

    monkeypatch.setattr(youtube, "search_songs", refused)
    with pytest.raises(YouTubePausedError):  # a refusal is for the whole import
        find(lib, odd)


def test_what_isnt_a_song_is_refused(lib: Library) -> None:
    for bad in ({}, {"title": ""}, {"title": "X", "artists": "Band"},
                {"title": "X", "artists": [], "candidate": {"title": "X"}}):  # fmt: skip
        with pytest.raises(UserError):
            find(lib, bad)
    with pytest.raises(UserError, match="too many"):
        find(lib, *[named(f"Song {n}", "Band") for n in range(imports.FIND_AT_ONCE + 1)])


# ---- over RPC ----------------------------------------------------------------------------


def test_a_playlist_played_in_a_childs_profile_has_only_clean_songs(
    opened: rpc.Server,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """2026-12-28: Music Finder's Playlists had every explicit song of one, to play and download."""
    read = result(opened, "import.playlist", source="youtube", link=JAZZ)
    marks = [True, False, None, *[False] * 9]
    for track, mark in zip(read["tracks"], marks, strict=True):
        track["candidate"]["is_explicit"] = mark
    names = [t["title"] for t in read["tracks"]]
    monkeypatch.setattr(imports, "from_youtube", lambda link: read)

    def played(**more: Any) -> dict[str, Any]:
        return result(opened, "import.playlist", source="youtube", link=JAZZ, **more)

    assert played(to_play=True) == read  # anyone else's is as it was
    result(opened, "kids.set", on=True)
    assert played() == read  # to import: each song's clean version is looked for (`import.find`)
    clean = played(to_play=True)
    assert [t["title"] for t in clean["tracks"]] == names[1:2] + names[3:]
    assert all(set(t["candidate"]) == set(read["tracks"][0]["candidate"]) for t in clean["tracks"])
    assert names[0] in clean["kids_note"] and "isn't marked clean" in clean["kids_note"]
    result(opened, "kids.set", on=True, allow_explicit=True)
    allowed = played(to_play=True)
    assert [t["title"] for t in allowed["tracks"]] == names
    assert allowed["tracks"][0]["candidate"]["only_explicit"] is True


def test_import_over_rpc(opened: rpc.Server, out: Capture) -> None:  # noqa: F811
    read = result(opened, "import.playlist", source="youtube", link=JAZZ)
    assert len(read["tracks"]) == 12
    songs = [t for t in read["tracks"] if t["candidate"]["video_type"] == youtube.OFFICIAL_AUDIO]
    found = result(opened, "import.find", tracks=songs[:3], token="page")["found"]
    assert [f["state"] for f in found] == ["found"] * 3
    assert [note["done"] for note in out.notes("import.progress")] == [1, 2, 3]
    # Each is told as it's found, so the page has it even if the finding is stopped (2026-12-25).
    assert out.notes("import.progress")[0] == {"token": "page", "done": 1, "of": 3,
                                               "found": found[0]}  # fmt: skip
    assert [note["found"] for note in out.notes("import.progress")] == found
    assert code(opened, "import.playlist", source="spotify", link=JAZZ) == rpc.INVALID_PARAMS
    assert code(opened, "import.playlist", source="youtube", link="nonsense here") == rpc.USER_ERROR
    assert code(opened, "import.find") == rpc.INVALID_PARAMS


def test_a_playlists_name_is_tidied_as_one_here_is(
    opened: rpc.Server,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """2026-12-30: the app looks for a playlist here of the import's name, and one with two
    spaces together was made a second time at every press."""
    given = ["Road  Trip\u00a0", "   ", "x" * 300]
    monkeypatch.setattr(imports, "from_youtube", lambda link: {
        "source": "youtube", "name": given[0], "tracks": [], "more": False,
    })  # fmt: skip

    def read() -> str:
        return result(opened, "import.playlist", source="youtube", link=JAZZ)["name"]

    assert read() == "Road Trip"
    made = result(opened, "playlist.create", name=read())["playlists"]
    assert [p["name"] for p in made] == ["Road Trip"]  # the one the app finds next time
    given.pop(0)
    assert read() == "Playlist"
    given.pop(0)
    assert read() == "x" * listening.MAX_NAME


def test_the_computer_is_kept_awake_while_songs_are_looked_for(
    opened: rpc.Server,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """2026-12-30: a long playlist, or a folder of songs, takes hours, and a Mac left to it
    slept through them."""
    kept: list[str] = []

    @contextlib.contextmanager
    def awake() -> Iterator[None]:
        kept.append("awake")
        yield
        kept.append("let go")

    monkeypatch.setattr(tools, "keep_awake", awake)
    seen: list[list[str]] = []
    monkeypatch.setattr(imports, "find", lambda *a, **k: seen.append(list(kept)) or [])
    result(opened, "import.find", tracks=[named("Tune", "Band")])
    assert seen == [["awake"]] and kept == ["awake", "let go"]

    # A job of its own (a folder read, a scan): for as long as it works, and no longer.
    kept.clear()
    opened._start_job("import", lambda progress: seen.append(list(kept)) or {})
    wait_job(opened)
    assert seen[-1] == ["awake"] and kept == ["awake", "let go"]


# ---- the owner's own YouTube playlists, with their sign-in (2026-12-23) ------------------
#
# yt-dlp reads the browser's own sign-in; here its answers are made up, in the shape it
# gives a flat listing (checked against yt-dlp 2026.09.27's YoutubeTab reader).

MINE = "PLmine_0000000000000001"


def recorded(folder: Path, kind: str, key: str, response: Any) -> None:
    path = youtube.recording_path(folder, kind, key)
    path.parent.mkdir(parents=True, exist_ok=True)
    record = {"kind": kind, "key": key, "response": response}
    path.write_text(json.dumps(record), encoding="utf-8")


@pytest.fixture
def signed_in(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> Path:
    folder = tmp_path / "recordings"
    monkeypatch.setenv("MUSICORG_REPLAY_DIR", str(folder))
    monkeypatch.setattr(config, "youtube_sign_in", lambda: {"browser": "brave"})
    recorded(folder, "account-playlists", "feed", {"entries": [
        {"id": "LL", "title": "Liked videos"}, {"id": "WL", "title": "Watch later"},
        {"id": MINE, "title": " Road  trip "}, {"id": "LM", "title": "Liked music"},
        {"id": MINE, "title": "the same again"}, {"id": "not an id!", "title": "x"},
    ]})  # fmt: skip
    videos = [
        {"id": "songAAAAAAA", "title": "Tune", "channel": "Band - Topic", "duration": 201.6},
        {"id": "uploadBBBBB", "title": "Other Band - Hit (Official Video)",
         "channel": "OtherBandVEVO", "duration": 240},
        {"id": "goneCCCCCCC", "title": "[Private video]", "channel": None},
        {"id": "short", "title": "not a video id"},
    ]  # fmt: skip
    recorded(folder, "account-playlist", "LM", {"title": "Liked music", "entries": videos})
    recorded(folder, "account-playlist", MINE, {"title": "Road trip", "entries": videos[:1]})
    return folder


def test_the_owners_youtube_playlists_liked_music_first(signed_in: Path) -> None:
    assert imports.youtube_playlists() == [
        {"id": "LM", "name": "Liked Music", "owner": None, "total": None, "readable": True},
        {"id": MINE, "name": "Road trip", "owner": None, "total": None, "readable": True},
    ]


def test_liked_music_is_read_with_the_sign_in(signed_in: Path) -> None:
    for link in ("https://music.youtube.com/playlist?list=LM", "LM", "VLLM"):
        found = imports.from_youtube(link)
        assert (found["source"], found["name"], found["more"]) == ("youtube", "Liked Music", False)
    tune, hit = found["tracks"]  # a private or deleted video, and what isn't one, left out
    assert (tune["title"], tune["artists"], tune["duration_s"]) == ("Tune", ["Band"], 202)
    assert tune["candidate"]["video_id"] == "songAAAAAAA"
    assert hit["artists"] == ["Other Band"] and hit["title"].startswith("Hit")
    assert hit["duration_s"] is None  # a music video's length isn't its song's
    road = imports.from_youtube_account(MINE)
    assert (road["name"], len(road["tracks"])) == ("Road trip", 1)


def test_a_private_playlist_is_read_with_the_sign_in(
    signed_in: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def private(playlist_id: str) -> Any:
        raise YouTubeError("Set it to Unlisted or Public")

    monkeypatch.setattr(youtube, "playlist", private)
    found = imports.from_youtube(f"https://www.youtube.com/playlist?list={MINE}")
    assert found["name"] == "Road trip"


def test_a_playlist_neither_way_shows_says_the_first_reason(
    signed_in: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Not the owner's either: what the public read said is the real reason, not a word
    about the sign-in (found by a second reader)."""

    def gone(playlist_id: str) -> Any:
        raise YouTubeError("That playlist doesn't exist.")

    def not_mine(browser: str, playlist_id: str) -> Any:
        raise YouTubeError("YouTube wouldn't show that list with your sign-in.")

    monkeypatch.setattr(youtube, "playlist", gone)
    monkeypatch.setattr(youtube, "account_playlist", not_mine)
    with pytest.raises(YouTubeError, match="doesn't exist"):
        imports.from_youtube(
            "https://www.youtube.com/playlist?list=PLnotthereAAAAAAAAAAAAAAAAAAAAAAAA"
        )


def test_without_the_sign_in_the_owners_own_lists_say_how(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(config, "youtube_sign_in", lambda: None)
    with pytest.raises(UserError, match="Settings → Plugins → Downloads"):
        imports.from_youtube("https://music.youtube.com/playlist?list=LM")
    with pytest.raises(SignInError, match="isn't set up"):
        imports.youtube_playlists()
    with pytest.raises(SignInError):
        imports.from_youtube_account(MINE)


def test_a_browser_that_isnt_one_is_never_read(monkeypatch: pytest.MonkeyPatch) -> None:
    with pytest.raises(SignInError):
        youtube.account_playlists("../../somewhere")


def test_the_owners_youtube_playlists_over_rpc(
    signed_in: Path,
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
) -> None:
    listed = result(opened, "import.playlists", source="youtube")["playlists"]
    assert [p["id"] for p in listed] == ["LM", MINE]
    read = result(opened, "import.playlist", source="youtube", playlist_id=MINE)
    assert read["name"] == "Road trip"


# ---- a SoundCloud playlist (2026-12-23) --------------------------------------------------

EP = "https://soundcloud.com/the-concept-band/sets/the-royal-concept-ep"


def test_a_soundcloud_playlist_over_rpc(opened: rpc.Server, out: Capture) -> None:  # noqa: F811
    read = result(opened, "import.playlist", source="soundcloud", link=EP, token="sc")
    assert (read["source"], read["name"], len(read["tracks"])) == (
        "soundcloud", "The Royal Concept EP", 6,
    )  # fmt: skip
    assert [n["done"] for n in out.notes("import.progress")] == [1, 2, 3, 4, 5, 6]
    assert code(opened, "import.playlist", source="soundcloud", link="nope") == rpc.USER_ERROR


def soundcloud_track(title: str, number: str, *, locked: bool = False) -> dict[str, Any]:
    track = named(title, "The Royal Concept", seconds=205)
    if not locked:
        track["candidate"] = Candidate(
            f"sc:{number}", f"The Royal Concept - {title}", ("The Royal Concept",),
            duration_s=205,
        ).to_dict()  # fmt: skip
    return track


def test_a_soundcloud_track_is_taken_unless_the_song_is_found_for_certain(
    lib: Library, searches: dict[str, list[Candidate]]
) -> None:
    searches["the royal concept gimme twice"] = [
        candidate("gimmeAAAAAA", "Gimme Twice", ("The Royal Concept",), 205)
    ]
    searches["the royal concept knocked up"] = [
        candidate("knockBBBBBB", "Knocked Up (Live)", ("The Royal Concept",), 205)
    ]
    found = find(
        lib,
        soundcloud_track("Gimme Twice", "1"),  # the song on YouTube Music: that's taken
        soundcloud_track("Knocked Up", "2"),  # only unsure there: SoundCloud's own
        soundcloud_track("D-D-Dance", "3"),  # nothing there: SoundCloud's own
        soundcloud_track("In The End", "4", locked=True),  # locked, and nothing there
    )
    assert [f["state"] for f in found] == ["found", "found", "found", "not_found"]
    assert [f.get("candidate", {}).get("video_id") for f in found] == [
        "gimmeAAAAAA", "sc:2", "sc:3", None,
    ]  # fmt: skip


def test_a_soundcloud_track_the_owner_has_by_its_own_name(lib: Library) -> None:
    own(lib, ("Gimme Twice", "The Royal Concept", None))
    (found,) = find(lib, soundcloud_track("Gimme Twice", "1"))
    assert found == {"state": "owned", "track_id": "t_0"}


# ---- songs already on their way join the playlist when they arrive (2026-12-23) ---------


def test_songs_on_their_way_join_the_playlist_when_they_arrive(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    new = candidate("newBBBBBBBB", "New", ("Band",))
    monkeypatch.setattr(youtube, "get_track", lambda video_id: new)
    (listed,) = listening.create_playlist(lib, "Imported")
    with open_index(lib.paths, write=True) as index:
        plan = pipeline.plan_download(lib, index, ["newBBBBBBBB"])  # asked for by Discover
        pipeline.apply(lib, index, plan.plan_id)
    assert listening.wait_for(lib, listed["id"], ["newBBBBBBBB", "newBBBBBBBB"]) == 1
    assert listening.wait_for(lib, listed["id"], ["newBBBBBBBB"]) == 1  # counted once
    # The download arrives (as its job does, once the song is tagged and in the library).
    op = plan.operations[0]
    pipeline._join_playlist(lib, op, "t_new")
    (after,) = listening.get(lib)["playlists"]
    assert after["track_ids"] == ["t_new"]
    assert "playlist_waits" in lib.load_state().data and not listening._waits(lib.load_state().data)
    pipeline._join_playlist(lib, op, "t_new")  # nothing waits now: nothing changes
    assert listening.get(lib)["playlists"][0]["track_ids"] == ["t_new"]
    with pytest.raises(UserError):
        listening.wait_for(lib, listed["id"], ["not a video"])


def test_a_download_plan_made_before_songs_could_wait_still_joins_its_playlist(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Plans written before 2026-12-23 (the owner's of 21 Dec, waiting to be applied) are
    saved as they were then: a song's op names its video and, for an import, its playlist.
    Applied now, the song joins that playlist as it did, and nothing else changes."""
    new = candidate("newBBBBBBBB", "New", ("Band",))
    monkeypatch.setattr(youtube, "get_track", lambda video_id: new)
    (listed,) = listening.create_playlist(lib, "Imported")
    with open_index(lib.paths, write=True) as index:
        plan = pipeline.plan_download(lib, index, ["newBBBBBBBB"], playlist_id=listed["id"])
    # The plan as it lies on the disk, read back as an old one is.
    saved = json.loads((lib.paths.plans / f"{plan.plan_id}.json").read_text(encoding="utf-8"))
    (op,) = saved["operations"]
    assert {"video_id", "playlist_id"} <= set(op["params"])
    old = pipeline.fileops.load_plan(lib, plan.plan_id)
    with open_index(lib.paths, write=True) as index:
        pipeline.apply(lib, index, plan.plan_id)
    before = lib.paths.state_file.read_bytes()
    pipeline._join_playlist(lib, old.operations[0], "t_new")
    assert listening.get(lib)["playlists"][0]["track_ids"] == ["t_new"]
    assert "playlist_waits" not in lib.load_state().data  # nothing waited: nothing written
    # An op with neither (an adopt's, a share's) and a song with no id change nothing.
    after = lib.paths.state_file.read_bytes()
    assert after != before
    bare = pipeline.fileops.PlanOp(action=op["action"])
    pipeline._join_playlist(lib, bare, "t_new")
    pipeline._join_playlist(lib, old.operations[0], None)
    assert lib.paths.state_file.read_bytes() == after


def test_songs_already_here_join_every_playlist_waiting_in_one_save(lib: Library) -> None:
    one = listening.create_playlist(lib, "One")[0]
    two = next(p for p in listening.create_playlist(lib, "Two") if p["name"] == "Two")
    listening.wait_for(lib, one["id"], ["newBBBBBBBB", "newCCCCCCCC"])
    listening.wait_for(lib, two["id"], ["newBBBBBBBB"])
    assert listening.waiting_for(lib, one["id"]) == 2
    assert listening.arrived_all(lib, {"newBBBBBBBB": "t_b", "newDDDDDDDD": "t_d"}) == 2
    lists = {p["name"]: p["track_ids"] for p in listening.get(lib)["playlists"]}
    assert lists == {"One": ["t_b"], "Two": ["t_b"]}
    assert (listening.waiting_for(lib, one["id"]), listening.waiting_for(lib, two["id"])) == (1, 0)
    assert listening.arrived_all(lib, {}) == 0


def test_a_wait_older_than_two_months_is_let_go(lib: Library) -> None:
    (listed,) = listening.create_playlist(lib, "Imported")
    listening.wait_for(lib, listed["id"], ["newBBBBBBBB"])
    with listening.state.edit(lib.paths.state_file) as st:
        st.data["playlist_waits"][0]["at"] = "2026-01-01T00:00:00Z"
        st.data["playlist_waits"].append({"playlist_id": 5, "video_id": None})  # damaged
    assert listening.arrived(lib, "newBBBBBBBB", "t_new") == 0
    assert listening.get(lib)["playlists"][0]["track_ids"] == []


def test_songs_on_their_way_over_rpc(opened: rpc.Server, out: Capture) -> None:  # noqa: F811
    lib = opened._library()
    own(lib, ("Here", "Band", "hereAAAAAAA"))
    (listed,) = listening.create_playlist(lib, "Imported")
    answer = result(
        opened, "playlist.add_arriving", playlist_id=listed["id"],
        video_ids=["hereAAAAAAA", "comingBBBBB"],
    )  # fmt: skip
    assert (answer["added"], answer["waiting"]) == (1, 1)
    assert answer["playlists"][0]["track_ids"] == ["t_0"]  # arrived already: in at once
    gone = {"playlist_id": "nope", "video_ids": ["comingBBBBB"]}
    assert code(opened, "playlist.add_arriving", **gone) == rpc.NOT_FOUND
    bad = {"playlist_id": listed["id"], "video_ids": [5]}
    assert code(opened, "playlist.add_arriving", **bad) == rpc.INVALID_PARAMS


def test_songs_that_arrived_unsaid_join_as_the_library_opens(
    server: rpc.Server,  # noqa: F811
    root: Path,  # noqa: F811
) -> None:
    """2026-12-24: one downloaded by an older version, or put in place as the engine stopped,
    was in the library and never joined the playlist waiting for it."""
    with library.open(root, write=True) as lib:
        own(lib, ("Here", "Band", "hereAAAAAAA"))
        (listed,) = listening.create_playlist(lib, "Imported")
        listening.wait_for(lib, listed["id"], ["hereAAAAAAA", "comingBBBBB"])
    result(server, "engine.hello", client="pytest", client_version="1")
    result(server, "library.open", root=str(root))
    lib = server._library()
    assert listening.get(lib)["playlists"][0]["track_ids"] == ["t_0"]
    assert listening.waiting_for(lib, listed["id"]) == 1


# ---- a folder of songs copied in (2026-12-23) --------------------------------------------


def folders(tmp_path: Path, samples: dict[str, Path]) -> tuple[Path, Path]:
    """The Music app's folder of songs, and a folder of old rips already read."""
    mine = tmp_path / "Music app" / "Band" / "Tunes"
    mine.mkdir(parents=True)
    shutil.copyfile(samples["mp3"], mine / "Band - Melody.mp3")
    shutil.copyfile(samples["m4a"], mine / "Nobody - Rare Song.m4a")
    old = tmp_path / "Old rips"
    old.mkdir()
    shutil.copyfile(samples["mp3"], old / "Someone - Waiting.mp3")
    return tmp_path / "Music app", old


def test_a_folder_of_songs_is_copied_in_and_no_other(
    lib: Library,
    tmp_path: Path,
    samples: dict[str, Path],
    searches: dict[str, list[Candidate]],
    album_lookups: list[tuple[str, str]],  # noqa: F811
) -> None:
    mine, old = folders(tmp_path, samples)
    before = sorted(p.read_bytes() for p in mine.rglob("*.*"))
    searches["band melody"] = [candidate("melodyAAAAA", "Melody", ("Band",), 3, album="Tunes")]
    told: list[tuple[int, int, str]] = []
    with open_index(lib.paths, write=True) as index:
        scan.add_source(lib, index, old)  # read before: its rip waits in Review
        scan.scan(lib, index)
        (waiting,) = index.items_in_states(["new"])
        waiting["state"] = "review"
        index.put_items([waiting])
        found = imports.copy_in_folder(lib, index, mine, progress=lambda *said: told.append(said))
        assert (found["songs"], found["looked_for"]) == (2, 2)
        summary = found["summary"]
        assert (summary["with_details"], summary["unconfirmed"], summary["operations"]) == (
            1, 1, 2,
        )  # fmt: skip
        assert any(m.startswith("Reading") for *_, m in told)
        assert any(m.startswith("Finding each song") for *_, m in told)
        pipeline.apply(lib, index, found["plan_id"])
    run_queue(lib)
    assert music_files(lib) == ["Band/Tunes (2020)/03 Melody.mp3", "Nobody/Unsorted/Rare Song.m4a"]
    rare = tags.read_tags(lib.paths.music / "Nobody" / "Unsorted" / "Rare Song.m4a")
    assert rare.match == "unconfirmed"  # it waits in Review, playable now
    assert sorted(p.read_bytes() for p in mine.rglob("*.*")) == before  # only ever read
    assert not list((lib.root / "Reports").glob("auto-sample*"))  # no listening sample

    # Again: nothing new to look for, and nothing is copied twice.
    with open_index(lib.paths, write=True) as index:
        again = imports.copy_in_folder(lib, index, mine)
    assert again["looked_for"] == 0 and again["summary"]["operations"] == 0
    # Both are accounted for: the one with its details, and the one that waits in Review.
    assert (found["already"], again["already"]) == (0, 1)
    assert again["summary"]["skipped"] == {"already_in_library": 1}


def test_a_folder_inside_one_already_read_says_which(
    lib: Library, tmp_path: Path, samples: dict[str, Path]
) -> None:
    mine, old = folders(tmp_path, samples)
    with open_index(lib.paths, write=True) as index:
        scan.add_source(lib, index, mine)
        with pytest.raises(UserError, match="which holds this folder"):
            imports.copy_in_folder(lib, index, mine / "Band")
        with pytest.raises(UserError, match="This folder holds"):
            imports.copy_in_folder(lib, index, tmp_path)
        with pytest.raises(UserError, match="doesn't exist"):
            imports.copy_in_folder(lib, index, tmp_path / "nowhere")
        with pytest.raises(UserError, match="inside the library"):
            imports.copy_in_folder(lib, index, lib.paths.music)


def test_another_library_is_refused_and_its_music_folder_taken(
    lib: Library, tmp_path: Path, samples: dict[str, Path]
) -> None:
    # Another profile's library: its _Replaced/ and _Staging/ would be read as songs.
    other = tmp_path / "Music Kids"
    (other / ".musicorg").mkdir(parents=True)
    (other / "Music").mkdir()
    (other / "_Replaced").mkdir()
    shutil.copyfile(samples["mp3"], other / "_Replaced" / "Old Copy.mp3")
    with open_index(lib.paths, write=True) as index:
        with pytest.raises(UserError, match="library of its own.*choose the Music folder"):
            imports.copy_in_folder(lib, index, other)
        assert imports._source_for(lib, index, other / "Music")


def test_a_drive_pulled_out_while_copying_leaves_the_songs_found(
    lib: Library,
    tmp_path: Path,
    samples: dict[str, Path],
    searches: dict[str, list[Candidate]],
    album_lookups: list[tuple[str, str]],  # noqa: F811
) -> None:
    mine, _ = folders(tmp_path, samples)
    searches["band melody"] = [candidate("melodyAAAAA", "Melody", ("Band",), 3, album="Tunes")]
    with open_index(lib.paths, write=True) as index:
        found = imports.copy_in_folder(lib, index, mine)
        pipeline.apply(lib, index, found["plan_id"])
    mine.rename(tmp_path / "away")  # pulled out before the queue copied anything
    run_queue(lib)
    assert music_files(lib) == []
    waiting = jobs(lib)
    assert {job["state"] for job in waiting} == {"queued"}  # to try again, not failed
    assert all("isn't there now" in str(job["last_error"]) for job in waiting)
    with open_index(lib.paths, write=True) as index:
        assert "review" not in {item["state"] for item in index.items()}  # still found
    (tmp_path / "away").rename(mine)  # back: the songs come in by themselves
    # When the queue tries again of its own accord, not by its clock being thought ahead.
    due = max(datetime.fromisoformat(str(job["next_attempt_at"])) for job in waiting)
    later = [due + timedelta(seconds=1)]

    def sleep(seconds: float) -> None:
        later[0] += timedelta(seconds=seconds)

    clock = queue.Clock(now=lambda: later[0], sleep=sleep, uniform=lambda a, b: a)
    queue.run(lib, clock=clock, config=settings())
    assert music_files(lib) == ["Band/Tunes (2020)/03 Melody.mp3", "Nobody/Unsorted/Rare Song.m4a"]


def test_a_folder_gone_before_its_read_says_so(
    lib: Library, tmp_path: Path, samples: dict[str, Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    mine, _ = folders(tmp_path, samples)
    chosen = imports._source_for

    def taken_away(lib: Library, index: Any, given: Path) -> str:
        found = chosen(lib, index, given)
        mine.rename(tmp_path / "elsewhere")  # the drive pulled out
        return found

    monkeypatch.setattr(imports, "_source_for", taken_away)
    with open_index(lib.paths, write=True) as index:
        with pytest.raises(UserError, match="can't be reached now.*connected"):
            imports.copy_in_folder(lib, index, mine)


def test_a_song_that_couldnt_be_read_is_read_again(
    lib: Library, tmp_path: Path, samples: dict[str, Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    rips = tmp_path / "rips"
    rips.mkdir()
    shutil.copyfile(samples["mp3"], rips / "Band - Song.mp3")
    (rips / "Broken - Song.mp3").write_bytes(b"not audio at all" * 64)
    analyse = scan._analyse

    def going_away(job: Any) -> dict[str, Any]:  # the drive went as the song was read
        item = analyse(job)
        return {**item, "flags_json": [scan.FLAG_UNREADABLE]}

    with open_index(lib.paths, write=True) as index:
        scan.add_source(lib, index, rips)
        with monkeypatch.context() as patched:
            patched.setattr(scan, "_analyse", going_away)
            first = scan.scan(lib, index)
        assert (first.new, first.unreadable) == (2, 2)
        broken = next(i for i in index.items() if i["rel_path"].startswith("Broken"))
        broken["state"] = "review"
        index.put_items([broken])
        # Unchanged, but read again: the song now reads; the broken file stays as it was.
        again = scan.scan(lib, index)
        assert (again.changed, again.unchanged, again.unreadable) == (1, 1, 1)
        states = {i["rel_path"]: i["state"] for i in index.items()}
        assert states["Broken - Song.mp3"] == "review"  # not put back to new each time


def test_a_folder_that_cant_be_looked_at_keeps_its_songs(
    lib: Library, tmp_path: Path, samples: dict[str, Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    import contextlib
    import errno
    import os

    rips = tmp_path / "rips"
    (rips / "Band").mkdir(parents=True)
    shutil.copyfile(samples["mp3"], rips / "Band" / "Band - Song.mp3")
    shutil.copyfile(samples["mp3"], rips / "Loose - Song.mp3")
    with open_index(lib.paths, write=True) as index:
        scan.add_source(lib, index, rips)
        scan.scan(lib, index)
        assert len(index.items()) == 2

    class Away:  # on a drive going away: listed, but it can't be looked at
        def __init__(self, entry: os.DirEntry[str]) -> None:
            self.name, self.path = entry.name, entry.path
            self.folder = entry.is_dir()

        def is_dir(self, **_: Any) -> bool:
            return self.folder

        def is_symlink(self) -> bool:
            return False

        def is_junction(self) -> bool:
            return False

        def stat(self, **_: Any) -> os.stat_result:
            raise OSError(errno.EIO, "Input/output error")

    listing = os.scandir

    @contextlib.contextmanager
    def scandir(folder: Any) -> Any:
        with listing(folder) as found:
            yield [Away(e) if e.name in ("Band", "Loose - Song.mp3") else e for e in found]

    with open_index(lib.paths, write=True) as index:
        with monkeypatch.context() as patched:
            patched.setattr(scan.os, "scandir", scandir)
            read = scan.scan(lib, index)
        assert (read.gone, read.unreadable_folders) == (0, ["Band"])  # the folder is named
        assert len(index.items()) == 2  # neither taken for gone


def test_a_childs_import_finds_the_clean_version(
    lib: Library, searches: dict[str, list[Candidate]]
) -> None:
    loud = candidate("loudAAAAAAA", "Tune", ("Band",), 200, explicit=True)
    clean = candidate("cleanBBBBBB", "Tune", ("Band",), 200)
    searches["band tune"] = [loud, clean]
    songs = [
        named("Tune", "Band"),  # a playlist that says nothing of it
        named("Tune", "Band", is_explicit=True),  # Spotify's, Deezer's, Apple's mark
        from_youtube(loud),  # a YouTube Music playlist's own explicit song
    ]
    with open_index(lib.paths, write=True) as index:
        grown = imports.find(lib, index, songs)
        child = imports.find(lib, index, songs, prefer_explicit=False)
    assert [one["candidate"]["video_id"] for one in grown] == ["loudAAAAAAA"] * 3
    assert [one["candidate"]["video_id"] for one in child] == ["cleanBBBBBB"] * 3


def test_a_folder_with_two_names_is_still_inside_the_library(lib: Library, tmp_path: Path) -> None:
    # macOS's /System/Volumes/Data/Users/... is /Users/..., and resolving doesn't say so:
    # a link, left unresolved, is a folder's second name in the same way.
    other_name = tmp_path / "another name"
    try:
        other_name.symlink_to(lib.root, target_is_directory=True)
    except OSError:
        pytest.skip("links can't be made here")
    assert not scan.naming.is_within(other_name / "Music", lib.root)
    assert scan.inside(other_name / "Music", lib.root)
    assert not scan.inside(tmp_path, lib.root)
    assert not scan.inside(other_name / "Music", tmp_path / "nowhere")
    assert scan.same_folder(other_name, lib.root)
    assert not scan.same_folder(other_name / "Music", lib.root)
    assert not scan.same_folder(tmp_path / "nowhere", tmp_path / "nowhere")
    # A disk with no ids for its files says 0 for every one: that's no proof of anything.
    unknown = os.stat_result((0o40755, 0, 7, 1, 0, 0, 0, 0, 0, 0))
    assert not scan._same(unknown, unknown)


def test_the_same_folder_named_in_another_case_is_the_same_source(
    lib: Library, tmp_path: Path, samples: dict[str, Path]
) -> None:
    mine, _ = folders(tmp_path, samples)
    shouted = mine.parent / mine.name.upper()
    if not shouted.is_dir():
        pytest.skip("this disk tells names apart by their case")
    with open_index(lib.paths, write=True) as index:
        known = scan.add_source(lib, index, mine)["id"]
        assert imports._source_for(lib, index, shouted) == known


def test_a_folder_copied_in_over_rpc(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
    tmp_path: Path,
    samples: dict[str, Path],
    searches: dict[str, list[Candidate]],
) -> None:
    mine, _ = folders(tmp_path, samples)
    assert "job_id" in result(opened, "import.folder", path=str(mine))
    wait_job(opened)
    (finished,) = out.notes("job.finished")
    assert finished["ok"] is True and finished["summary"]["songs"] == 2
    assert finished["summary"]["plan_id"].startswith("p_")
    assert code(opened, "import.folder") == rpc.INVALID_PARAMS


def test_a_copied_folder_says_how_it_ended(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
    tmp_path: Path,
    samples: dict[str, Path],
    searches: dict[str, list[Candidate]],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """2026-12-24: once they were "being copied", nothing said how it went."""
    assert result(opened, "queue.copied") == {
        "batch_id": None, "copied": 0, "waiting": 0, "held": None, "failed": 0, "problems": [],
        "folder": None,
    }  # fmt: skip
    mine, _ = folders(tmp_path, samples)
    started: list[bool] = []
    monkeypatch.setattr(opened, "start_queue", lambda: started.append(True))
    result(opened, "import.folder", path=str(mine))
    wait_job(opened)
    summary = out.notes("job.finished")[0]["summary"]
    assert summary["room_mb"] == 499_000  # the drive's 500 GB, but the last one
    batch_id = result(opened, "plan.apply", plan_id=summary["plan_id"])["batch_id"]
    assert started
    here = result(opened, "queue.copied", batch_id=batch_id)
    assert (here["copied"], here["waiting"], here["held"]) == (0, 2, None)
    assert here["folder"] == str(mine.resolve())

    lib = opened.lib
    assert lib is not None
    monkeypatch.setattr(queue, "_free_bytes", lambda _: 10**8)
    full = result(opened, "queue.copied")
    assert full["waiting"] == 2 and "0.1 GB free" in full["held"]
    monkeypatch.setattr(queue, "_free_bytes", lambda _: 500 * 1000**3)

    (mine / "Band" / "Tunes" / "Nobody - Rare Song.m4a").unlink()  # gone since it was read
    run_queue(lib)
    ended = result(opened, "queue.copied")  # the newest one, with no batch given
    assert (ended["batch_id"], ended["copied"], ended["waiting"]) == (batch_id, 1, 0)
    (problem,) = ended["problems"]
    assert (ended["failed"], problem["name"]) == (1, "Nobody - Rare Song.m4a")
    assert "changed" in problem["message"] or "isn't there" in problem["message"]
    assert ended["folder"] == str(mine.resolve())


def test_songs_the_library_has_arent_counted_as_copied(
    lib: Library,
    tmp_path: Path,
    samples: dict[str, Path],
    searches: dict[str, list[Candidate]],
    album_lookups: list[tuple[str, str]],  # noqa: F811
) -> None:
    mine, _ = folders(tmp_path, samples)
    twin = mine / "Band" / "Tunes" / "Band - Melody.m4a"  # the same song, a second file
    shutil.move(mine / "Band" / "Tunes" / "Nobody - Rare Song.m4a", twin)
    searches["band melody"] = [candidate("melodyAAAAA", "Melody", ("Band",), 3, album="Tunes")]
    with open_index(lib.paths, write=True) as index:
        found = imports.copy_in_folder(lib, index, mine)
        assert (found["summary"]["with_details"], found["summary"]["duplicates"]) == (1, 1)
        pipeline.apply(lib, index, found["plan_id"])
    run_queue(lib)
    stands = queue.copied(lib.paths)
    assert (stands["copied"], stands["waiting"], stands["failed"]) == (1, 0, 0)


def test_the_list_hears_of_songs_copied_in_as_they_arrive(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
    tmp_path: Path,
    samples: dict[str, Path],
    searches: dict[str, list[Candidate]],
) -> None:
    """Told once at the start and again when the run ends, not only at its end: two notes
    where a folder of thousands gave one, hours on."""
    mine, _ = folders(tmp_path, samples)
    result(opened, "import.folder", path=str(mine))
    wait_job(opened)
    before = len(out.notes("library.changed"))
    result(opened, "plan.apply", plan_id=out.notes("job.finished")[0]["summary"]["plan_id"])
    thread = opened._queue_thread
    if thread is not None:
        thread.join(30)
    told = out.notes("library.changed")[before:]
    assert [note["tracks_changed"] for note in told] == [1, 2]
