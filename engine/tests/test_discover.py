"""discover (v0.4): picks the owner doesn't have, found from the songs they do have.

YouTube Music's answers are recordings (fixtures/ytm/radio, artists, artist-radio, genre,
playlist), so nothing here reaches the network.
"""

from __future__ import annotations

import json
import time
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import pytest
from test_rpc import Capture, code, opened, out, result, root, server  # noqa: F401  (fixtures)

from musicorg import (
    browse,
    discover,
    fileops,
    lastfm,
    listening,
    pipeline,
    rpc,
    state,
    youtube,
)
from musicorg.discover import Seed
from musicorg.errors import NotFoundError, UserError, YouTubeError
from musicorg.index import open_index
from musicorg.library import Library
from musicorg.youtube import OFFICIAL_AUDIO, Candidate

# Four songs whose radios are recorded.
NUMB = ("Numb", "Linkin Park", "5qZQEq_C3vc")
IN_THE_END = ("In the End", "Linkin Park", "BLZWkjBXfN8")
BRING_ME = ("Bring Me To Life", "Evanescence", "-eGM0IJc70Y")
TEEN_SPIRIT = ("Smells Like Teen Spirit", "Nirvana", "ljUtuoFt-8c")
FOUR = (NUMB, IN_THE_END, BRING_ME, TEEN_SPIRIT)


def own(lib: Library, *songs: tuple[str, str, str | None], genre: str | None = None) -> list[str]:
    """Put songs in the library's index (and an empty file for each). Returns their ids."""
    with open_index(lib.paths, write=True) as index:
        start = len(index.library_tracks())
        rows = []
        for n, (title, artist, video_id) in enumerate(songs, start):
            rel = f"Music/{artist}/{title}.m4a"
            path = lib.root.joinpath(*rel.split("/"))
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"")
            rows.append({
                "rel_path": rel, "musicorg_id": f"t_{n}", "size": 0, "mtime_ns": 0,
                "title": title, "artist": artist, "album": None, "duration_s": 200.0,
                "source": "youtube_music" if video_id else "rip_copy", "source_id": video_id,
                "only_copy": 0, "origin_path": None,
                "details_json": json.dumps({"genre": genre}), "match": None,
            })  # fmt: skip
        index.put_library_tracks(rows)
    return [row["musicorg_id"] for row in rows]


def suggest(lib: Library, *seeds: Seed, count: int = 10, shuffle: str = "t") -> dict[str, Any]:
    with open_index(lib.paths, write=True) as index:
        return discover.suggest(lib, index, list(seeds), count, shuffle=shuffle)


def ids(found: dict[str, Any]) -> list[str]:
    return [pick["video_id"] for pick in found["picks"]]


# ---- from the owner's songs ----------------------------------------------------------------


def test_picks_from_the_whole_library(lib: Library) -> None:
    own(lib, *FOUR)
    found = suggest(lib, Seed("library"))
    picks = found["picks"]
    assert len(picks) == 10 and found["wanted"] == 10 and found["note"] is None
    assert found["radios"] == 4
    assert found["seeds"] == [{"kind": "library", "label": "your library", "radios": 4}]
    assert not {song[2] for song in FOUR} & set(ids(found))  # nothing the owner has
    assert all(pick["is_official_audio"] for pick in picks)
    assert len(set(ids(found))) == 10
    # A song on several of the radios comes first, and says so.
    assert [pick["hits"] for pick in picks] == sorted((p["hits"] for p in picks), reverse=True)
    assert picks[0]["hits"] >= 2
    assert picks[0]["why"] == f"On the radio for {picks[0]['hits']} of your songs"
    # Every pick has what a card shows.
    for pick in picks:
        assert pick["title"] and pick["artists"] and pick["why"] and pick["duration_s"]
    assert suggest(lib, Seed("library")) == found  # the same again: the answers are kept


def test_show_more_never_picks_what_is_already_shown(lib: Library) -> None:
    own(lib, *FOUR)
    first = suggest(lib, Seed("library"), count=10)
    with open_index(lib.paths, write=True) as index:
        more = discover.suggest(lib, index, [Seed("library")], 10, shuffle="t", exclude=ids(first))
    assert more["picks"] and not set(ids(more)) & set(ids(first))
    assert len(set(ids(more))) == len(ids(more))


def test_what_is_never_suggested(lib: Library) -> None:
    own(lib, *FOUR)
    with open_index(lib.paths, write=True) as index:
        before = discover.suggest(lib, index, [Seed("library")], 30)["picks"]
        mine, turned_down, waiting = before[0], before[1], before[2]
        # 1. A song the owner has under its name alone (a rip not identified yet).
        index.put_library_tracks([{
            "rel_path": "Music/Rips/one.mp3", "musicorg_id": "t_rip", "size": 0, "mtime_ns": 0,
            "title": mine["title"], "artist": mine["artists"][0], "album": None,
            "duration_s": 200.0, "source": "rip_copy", "source_id": None, "only_copy": 0,
            "origin_path": None, "details_json": None, "match": "unconfirmed",
        }])  # fmt: skip
        rip = lib.root / "Music" / "Rips" / "one.mp3"
        rip.parent.mkdir(parents=True)
        rip.write_bytes(b"")
        # 2. A candidate the owner rejected in review.
        with state.edit(lib.paths.state_file) as st:
            st.data["rejected"] = {"i_0123456789abcdef": [turned_down["video_id"]]}
        # 3. A song already waiting in the download queue.
        plan = pipeline.plan_download(lib, index, [waiting["video_id"]], known=[waiting])
        pipeline.apply(lib, index, plan.plan_id)
        after = discover.suggest(lib, index, [Seed("library")], 30)
    left_out = {mine["video_id"], turned_down["video_id"], waiting["video_id"]}
    assert not left_out & set(ids(after))
    assert left_out <= {pick["video_id"] for pick in before}


def test_a_look_up_never_waits_for_the_disk(lib: Library, monkeypatch: pytest.MonkeyPatch) -> None:
    """The owner, 2026-12-21: What's New took minutes on a busy disk, which was asked about
    every song each time; from then until 2026-12-23, once an hour."""
    own(lib, *FOUR)
    asked: list[Path] = []
    real = Path.stat
    monkeypatch.setattr(Path, "stat", lambda self, **m: (asked.append(self), real(self, **m))[1])
    suggest(lib, Seed("library"), count=5)
    hours = time.monotonic() + 7200
    monkeypatch.setattr(time, "monotonic", lambda: hours)
    suggest(lib, Seed("library"), count=5)
    assert not [p for p in asked if p.suffix == ".m4a"]


def test_a_song_whose_file_has_gone_is_not_the_owners(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    own(lib, *FOUR)
    before = suggest(lib, Seed("library"), count=40)
    assert "Numb" not in [pick["title"] for pick in before["picks"]]
    (lib.root / "Music" / "Linkin Park" / "Numb.m4a").unlink()
    # (The files are empty here, so their names stand in for their tags.)
    monkeypatch.setattr(browse, "_details", lambda path, *, video: {
        "v": browse.DETAILS_VERSION, "title": path.stem, "artist": path.parent.name,
        "album": None, "plain_lyrics": False})  # fmt: skip
    with open_index(lib.paths, write=True) as index:
        browse.check(lib, index, lambda: False)  # the disk, looked at behind the list
    monkeypatch.setattr(browse, "STILL_OWNED_S", 0.0)  # a day later
    after = suggest(lib, Seed("library"), count=40)
    assert after["radios"] == 3  # nothing starts from it any more
    assert "Numb" in [pick["title"] for pick in after["picks"]]  # it's on the other radios


def test_what_the_owner_has_is_read_again_only_once_it_changes(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23: every look-up went through all the owner's titles again."""
    own(lib, NUMB)
    with fileops.batch(lib, "edit"):  # something in the journal
        pass
    made: list[int] = []
    real = discover.Owned
    monkeypatch.setattr(
        discover, "Owned", lambda rows, typed: (made.append(len(rows)), real(rows, typed))[1]
    )

    def owned() -> discover.Owned:
        with open_index(lib.paths, write=True) as index:
            return discover.owned_songs(lib, index)[1]

    first = owned()
    assert owned() is first and made == [1]
    own(lib, IN_THE_END)  # a song that arrived
    assert IN_THE_END[2] in owned().ids and made == [1, 2]
    with fileops.batch(lib, "edit"):  # the journal: a title typed in Edit Details, perhaps
        pass
    owned()
    assert made == [1, 2, 2]


def test_a_song_gone_a_moment_ago_is_still_the_owners(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23 (the second reader): with the artist's folder away for a moment, the owner
    had none of its songs, so they could be offered, and downloaded, again."""
    own(lib, *FOUR)

    def look() -> None:
        with open_index(lib.paths, write=True) as index:
            browse.check(lib, index, lambda: False)

    def has() -> bool:
        with open_index(lib.paths, write=True) as index:
            rows, owned = discover.owned_songs(lib, index)
            assert len(rows) == (len(FOUR) if owned.ids else 0)
            return IN_THE_END[2] in owned.ids

    monkeypatch.setattr(browse, "AWAY_FOR_S", 0.0)
    music, away = lib.paths.music, lib.paths.music.with_name("Away")
    folders = [one for one in music.iterdir() if one.is_dir()]
    away.mkdir()
    for folder in folders:
        folder.rename(away / folder.name)
    look()
    look()
    with open_index(lib.paths, write=True) as index:
        assert browse.tracks(lib, index) == []  # they've gone, as far as the list goes
    assert has()
    discover._OWNED.clear()  # the next engine
    assert has()
    found = suggest(lib, Seed("library"), count=5)
    assert not {pick["title"] for pick in found["picks"]} & {title for title, *_ in FOUR}
    # A day on, they aren't; but the moment they're back they are, before any look.
    monkeypatch.setattr(browse, "STILL_OWNED_S", 0.0)
    discover._OWNED.clear()
    assert not has()
    for folder in folders:
        (away / folder.name).rename(folder)
    assert has()


def test_a_starting_song_known_only_by_name_is_looked_up(lib: Library) -> None:
    own(lib, ("Numb", "Linkin Park", None))
    found = suggest(lib, Seed("library"), count=5)
    assert found["radios"] == 1 and len(found["picks"]) == 5
    assert "Numb" not in [pick["title"] for pick in found["picks"]]
    assert found["picks"][0]["why"].startswith(("Like “Numb” by Linkin Park", "You have"))


def test_most_played(lib: Library) -> None:
    numb, in_the_end, bring_me, _ = own(lib, *FOUR)
    with pytest.raises(UserError, match="Nothing has been played yet"):
        suggest(lib, Seed("most_played"))
    for track_id, times in ((bring_me, 3), (numb, 1)):
        for _ in range(times):
            listening.played(lib, track_id)
    found = suggest(lib, Seed("most_played"), count=5)
    assert found["seeds"] == [{"kind": "most_played", "label": "your most played", "radios": 2}]
    whys = {pick["why"] for pick in found["picks"]}
    assert "On the radio for 2 of your most played songs" in whys
    assert in_the_end  # never played, so nothing starts from it
    assert not [w for w in whys if "In the End" in w]


def test_a_playlist(lib: Library) -> None:
    track_ids = own(lib, *FOUR)
    (made,) = listening.create_playlist(lib, "Road Trip")
    with pytest.raises(UserError, match="“Road Trip” has no songs yet"):
        suggest(lib, Seed("playlist", made["id"]))
    listening.set_playlist_tracks(lib, made["id"], [track_ids[0], track_ids[2], "t_gone"])
    found = suggest(lib, Seed("playlist", made["id"]), count=5)
    assert found["seeds"] == [{"kind": "playlist", "label": "Road Trip", "radios": 2}]
    assert "On the radio for 2 songs in Road Trip" in {pick["why"] for pick in found["picks"]}
    with pytest.raises(NotFoundError):
        suggest(lib, Seed("playlist", "pl_nothing"))


# ---- several starting points together -------------------------------------------------------


def test_starting_points_together_share_the_radios(
    lib: Library, radios: dict[str, list[Candidate]]
) -> None:
    track_ids = own(lib, ("A", "One", "startAAAAAA"), ("B", "Two", "startBBBBBB"))
    own(lib, ("C", "Three", "startCCCCCC"), ("D", "Four", "startDDDDDD"), genre="Rock")
    own(lib, ("E", "Five", "startEEEEEE"), ("F", "Six", "startFFFFFF"), genre="Rock")
    (made,) = listening.create_playlist(lib, "Road Trip")
    listening.set_playlist_tracks(lib, made["id"], track_ids)
    both, mine, theirs = song(1, "On Both"), song(2, "Playlist Only", "X"), song(3, "Rock", "Y")
    radios["startAAAAAA"] = radios["startBBBBBB"] = [both, mine]
    for start in ("startCCCCCC", "startDDDDDD", "startEEEEEE", "startFFFFFF"):
        radios[start] = [theirs, both]
    found = suggest(lib, Seed("playlist", made["id"]), Seed("genre", "rock"), count=10)
    assert [(s["kind"], s["label"]) for s in found["seeds"]] == [
        ("playlist", "Road Trip"), ("genre", "rock"),
    ]  # fmt: skip
    assert sum(s["radios"] for s in found["seeds"]) == 6
    whys = {pick["title"]: pick["why"] for pick in found["picks"]}
    # A song on the radios of both comes first, and says so.
    assert found["picks"][0]["title"] == "On Both"
    assert whys["On Both"] == "On the radio for both Road Trip and rock songs"
    assert whys["Playlist Only"] == "On the radio for 2 songs in Road Trip"
    assert whys["Rock"] == "On the radio for 4 rock songs"
    # The same starting point twice is one.
    again = suggest(lib, Seed("genre", "rock"), Seed("genre", "rock"), count=10)
    assert [s["kind"] for s in again["seeds"]] == ["genre"]


# ---- an artist -----------------------------------------------------------------------------


def test_an_artist_and_bands_like_them(lib: Library) -> None:
    found = suggest(lib, Seed("artist", "linkin park"), count=12)
    assert found["seeds"] == [{"kind": "artist", "label": "Linkin Park", "radios": 4}]
    picks = found["picks"]
    assert len(picks) == 12
    assert {pick["why"] for pick in picks} == {"By Linkin Park", "Similar to Linkin Park"}
    own_songs = [pick for pick in picks if "Linkin Park" in pick["artists"]]
    assert all(pick["why"] == "By Linkin Park" for pick in own_songs)
    assert 2 <= len(own_songs) < 12  # their songs, and other bands'


def test_the_owners_top_artist(lib: Library) -> None:
    numb, _, bring_me, _ = own(lib, *FOUR)
    # Nothing played yet: the artist with the most songs.
    assert suggest(lib, Seed("top_artist"), count=5)["seeds"][0]["label"] == "Linkin Park"
    assert discover._top_artist(
        [{"artist": "Evanescence", "musicorg_id": bring_me}, {"artist": "Linkin Park",
         "musicorg_id": numb}, {"artist": "linkin park", "musicorg_id": "t_x"}],
        {bring_me: {"count": 4}, numb: {"count": 1}},
    ) == "Evanescence"  # fmt: skip


def test_an_artist_youtube_music_does_not_know(lib: Library) -> None:
    with pytest.raises(UserError, match="doesn't know an artist called “Zzyzx Qwfp Band”"):
        suggest(lib, Seed("artist", "Zzyzx Qwfp Band"))
    # With another seed beside it, the picks still come and the note says what's missing.
    own(lib, *FOUR)
    found = suggest(lib, Seed("artist", "Zzyzx Qwfp Band"), Seed("library"), count=5)
    assert len(found["picks"]) == 5
    assert "Zzyzx Qwfp Band" in found["note"]


# ---- a genre -------------------------------------------------------------------------------


def test_a_genre_starts_from_the_owners_songs_of_it(lib: Library) -> None:
    own(lib, NUMB, IN_THE_END, genre="Alternative Rock")
    own(lib, BRING_ME, genre="Rock/Pop")
    own(lib, TEEN_SPIRIT, genre="rock")
    own(lib, ("Something", "Somebody", "abcdefghijk"), genre="Jazz")
    # No playlist is asked for (there's no recording of one for "rock": it would fail).
    found = suggest(lib, Seed("genre", "Rock"), count=8)
    assert found["seeds"] == [{"kind": "genre", "label": "Rock", "radios": 4}]
    assert found["picks"][0]["why"].startswith("On the radio for ")
    assert found["picks"][0]["why"].endswith(" Rock songs")


def test_a_genre_the_owner_has_none_of_comes_from_youtube_music(lib: Library) -> None:
    found = suggest(lib, Seed("genre", "jazz"), count=8)
    assert found["seeds"] == [{"kind": "genre", "label": "jazz", "radios": 4}]
    assert len(found["picks"]) == 8
    assert all(pick["is_official_audio"] for pick in found["picks"])
    whys = [pick["why"] for pick in found["picks"]]
    assert all(
        why.startswith(("On the radio for ", "Like “", "On YouTube Music's “Cozy Jazz”"))
        for why in whys
    )


# ---- the genre a pick is found under ----------------------------------------------------------


def test_a_pick_carries_the_genre_it_was_found_under(lib: Library) -> None:
    own(lib, NUMB, IN_THE_END, genre="Alternative Rock")
    own(lib, BRING_ME, genre="Rock/Pop")
    own(lib, TEEN_SPIRIT, genre="rock")
    # From the owner's songs: the tag of the song whose radio the pick was nearest the top of.
    found = suggest(lib, Seed("library"), count=30)
    genres = {pick["genre"] for pick in found["picks"]}
    assert genres <= {"Alternative Rock", "Rock/Pop", "rock"} and "Alternative Rock" in genres
    # A genre that was asked for: every pick is filed under it, spelled as the owner's
    # own files spell it (the commonest of their tags that mean it).
    asked = suggest(lib, Seed("genre", "rock"), count=10)
    assert {pick["genre"] for pick in asked["picks"]} == {"Alternative Rock"}
    # A genre the owner has none of: as typed, with capitals.
    assert {pick["genre"] for pick in suggest(lib, Seed("genre", "jazz"), count=5)["picks"]} == {
        "Jazz"
    }
    assert discover._spelled("r&b", []) == "R&B" and discover._spelled("EDM", []) == "EDM"
    # An artist says nothing about genre.
    by_artist = suggest(lib, Seed("artist", "linkin park"), count=5)
    assert {pick["genre"] for pick in by_artist["picks"]} == {None}


# ---- whatever the owner typed (the guided mode) ----------------------------------------------


def test_typed_words_are_worked_out_to_be_a_genre_or_an_artist(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    # A kind of music by name: a genre, without asking whether an artist is called that.
    assert suggest(lib, Seed("typed", "Jazz"), count=5)["seeds"] == [
        {"kind": "genre", "label": "Jazz", "radios": 4}
    ]
    # An artist YouTube Music has by exactly that name.
    found = suggest(lib, Seed("typed", "linkin park"), count=5)
    assert found["seeds"] == [{"kind": "artist", "label": "Linkin Park", "radios": 4}]
    assert {pick["why"] for pick in found["picks"]} <= {"By Linkin Park", "Similar to Linkin Park"}
    # Neither: it says so, and what to try.
    monkeypatch.setattr(youtube, "genre_playlist", lambda name, cache=None: None)
    with pytest.raises(UserError, match="no artist and no playlist of its own called"):
        suggest(lib, Seed("typed", "Zzyzx Qwfp Band"))
    assert Seed.from_dict({"kind": "typed", "name": " hip hop "}) == Seed("typed", "hip hop")
    with pytest.raises(UserError):
        Seed.from_dict({"kind": "typed"})


def test_typed_words_the_owner_has_songs_tagged_with_are_a_genre(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    # "Alternative Rock" isn't on the list of names genres go by, but it's the owner's
    # own tag: their songs of it are where it starts, and nothing is searched for.
    own(lib, *FOUR, genre="Alternative Rock")
    monkeypatch.setattr(youtube, "artist_radio", lambda *a, **kw: pytest.fail("not an artist"))
    found = suggest(lib, Seed("typed", "alternative rock"), count=5)
    assert found["seeds"] == [{"kind": "genre", "label": "alternative rock", "radios": 4}]


@pytest.mark.parametrize(
    ("tag", "wanted", "same"),
    [
        ("Hip-Hop/Rap", "hip hop", True),
        ("Rap", "Hip-Hop", True),
        ("Gangsta Rap", "hip hop", True),
        ("R&B", "rnb", True),
        ("R & B", "R&B", True),
        ("Electronica/Dance", "electronic", True),
        ("Alternative & Punk", "punk", True),
        ("Pop", "hip hop", False),
        ("Poprock", "pop", False),
        ("", "pop", False),
        ("Pop", "", False),
    ],
)
def test_genre_tags(tag: str, wanted: str, same: bool) -> None:
    assert discover._is_genre(tag, wanted) is same


# ---- ranking, with made-up radios ------------------------------------------------------------


def song(n: int, title: str | None = None, artist: str = "Band", **more: Any) -> Candidate:
    kind = more.pop("video_type", OFFICIAL_AUDIO)
    return Candidate(video_id=f"vid{n:08d}", title=title or f"Song {n}", artists=(artist,),
                     duration_s=200, video_type=kind, **more)  # fmt: skip


@pytest.fixture
def radios(monkeypatch: pytest.MonkeyPatch) -> dict[str, list[Candidate]]:
    """Made-up radios by starting id, in place of YouTube Music's."""
    made: dict[str, list[Candidate]] = {}
    monkeypatch.setattr(youtube, "radio", lambda video_id, cache=None: made[video_id])
    return made


def test_ranking(lib: Library, radios: dict[str, list[Candidate]]) -> None:
    own(
        lib,
        ("A", "Owned One", "startAAAAAA"),
        ("B", "Owned Two", "startBBBBBB"),
        ("C", "Mine", "startCCCCCC"),
        ("D", "Mine", "startDDDDDD"),
        ("E", "Mine", None),
    )
    twice = song(1, "On Both")
    first, second = song(2, "First Of A", "Band Two"), song(3, "Second Of A", "Band Three")
    liked = song(4, "By An Artist I Have", "Mine")
    live = song(5, "A (Live)", "Owned One")
    radios["startAAAAAA"] = [first, second, twice, live, song(6, "A", "Owned One")]
    radios["startBBBBBB"] = [song(7, "On Both (Remastered 2011)"), liked,
                             song(8, "A Video", video_type=youtube.OFFICIAL_VIDEO)]  # fmt: skip
    radios["startCCCCCC"] = radios["startDDDDDD"] = []
    found = suggest(lib, Seed("library"), count=10)
    assert [pick["title"] for pick in found["picks"]] == [
        "On Both",  # on two radios; its remaster is the same song, once
        "By An Artist I Have",  # the owner has three by them
        "First Of A",
        "Second Of A",
        "A (Live)",  # a different recording from the "A" the owner has
    ]
    assert found["picks"][0]["hits"] == 2
    assert found["picks"][0]["video_id"] == twice.video_id
    assert found["note"] == (
        "Found 5 new songs, not 10: that's all these radios had that you don't have already."
    )
    whys = {pick["title"]: pick["why"] for pick in found["picks"]}
    assert whys["First Of A"] == "Like “A” by Owned One"
    assert whys["By An Artist I Have"] == "Like “B” by Owned Two"  # three isn't "a lot"


def test_one_artist_does_not_fill_the_page() -> None:
    def entry(n: int, artist: str) -> discover._Found:
        return discover._Found(song(n, artist=artist), n)

    ranked = [entry(n, "Prolific") for n in range(6)] + [entry(9, "Other"), entry(10, "The Other")]
    picks = discover._spread(ranked, 4, set())
    assert [p.candidate.artists[0] for p in picks] == ["Prolific", "Prolific", "Other", "The Other"]
    # With room left, the rest of theirs come in after all.
    assert len(discover._spread(ranked, 7, set())) == 7
    # An artist asked for by name isn't held back.
    named = discover._spread(ranked, 4, {"prolific"})
    assert [p.candidate.artists[0] for p in named] == ["Prolific"] * 4


def test_a_radio_that_fails_is_left_out(lib: Library, monkeypatch: pytest.MonkeyPatch) -> None:
    own(lib, ("A", "One", "startAAAAAA"), ("B", "Two", "startBBBBBB"))

    def radio(video_id: str, cache: object = None) -> list[Candidate]:
        if video_id == "startAAAAAA":
            raise KeyError("navigationEndpoint")  # ytmusicapi couldn't read the answer
        return [song(1), song(2)]

    monkeypatch.setattr(youtube, "radio", radio)
    found = suggest(lib, Seed("library"), count=2)
    assert found["radios"] == 1 and len(found["picks"]) == 2

    def refused(video_id: str, cache: object = None) -> list[Candidate]:
        raise youtube.paused_error(datetime.now(UTC))

    monkeypatch.setattr(youtube, "radio", refused)
    with pytest.raises(youtube.YouTubePausedError):  # a slow-down stops the whole request
        suggest(lib, Seed("library"), count=2)


def test_answers_that_cant_be_read_end_it_soon(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-28: every starting song was asked about, for up to 25 minutes, and then it was said
    that none of them could be found."""
    own(lib, *[(f"Band {n}", f"One {n}", f"start{n:06d}") for n in range(30)])
    asked: list[str] = []

    def radio(video_id: str, cache: object = None) -> list[Candidate]:
        asked.append(video_id)
        if len(asked) <= answers:
            return [song(len(asked))]
        raise KeyError("navigationEndpoint")

    monkeypatch.setattr(youtube, "radio", radio)
    answers = 0
    with pytest.raises(UserError, match="didn't answer as it should"):
        suggest(lib, Seed("library"))
    assert len(asked) == discover.MOST_FAILURES
    # Part way: what was found is given, and why there's no more.
    asked.clear()
    answers = 5
    found = suggest(lib, Seed("library"))
    assert len(asked) == answers + discover.MOST_FAILURES and len(found["picks"]) == 5
    assert "stopped answering part way" in found["note"] and "all these radios" not in found["note"]


def test_an_answer_that_cant_be_read_isnt_none_found(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-28: from one artist, or words typed, one failure was all there was to ask, and it
    was said that there's no such artist, or that no song could be found."""

    def unread(*_: object, **__: object) -> None:
        raise KeyError("navigationEndpoint")

    for name in ("radio", "artist_radio", "genre_playlist"):
        monkeypatch.setattr(youtube, name, unread)
    own(lib, ("A", "One", "startAAAAAA"))
    for seed in (
        Seed("library"), Seed("artist", "X"), Seed("typed", "Zzyzx"), Seed("genre", "Zydeco"),
    ):  # fmt: skip
        with pytest.raises(UserError, match="didn't answer as it should"):
            suggest(lib, seed)
    # Asked and answered: there really is none.
    monkeypatch.setattr(youtube, "artist_radio", lambda *_, **__: None)
    monkeypatch.setattr(youtube, "genre_playlist", lambda *_, **__: None)
    with pytest.raises(UserError, match="no artist and no playlist"):
        suggest(lib, Seed("typed", "Zzyzx"))


def test_a_childs_picks_are_the_clean_versions(
    lib: Library, radios: dict[str, list[Candidate]]
) -> None:
    own(lib, ("A", "One", "startAAAAAA"))
    radios["startAAAAAA"] = [
        song(1, "Tune", "Band", is_explicit=True),
        song(2, "Tune", "Band", is_explicit=False),
        song(3, "Other", "Band", is_explicit=False),
        song(4, "Other", "Band", is_explicit=True),
    ]
    assert ids(suggest(lib, Seed("library"))) == ["vid00000001", "vid00000003"]
    with open_index(lib.paths, write=True) as index:
        clean = discover.suggest(lib, index, [Seed("library")], 10, shuffle="t", clean_first=True)
    assert ids(clean) == ["vid00000002", "vid00000003"]


def test_progress_is_reported(lib: Library, radios: dict[str, list[Candidate]]) -> None:
    own(lib, ("A", "One", "startAAAAAA"), ("B", "Two", "startBBBBBB"))
    radios["startAAAAAA"] = radios["startBBBBBB"] = [song(1)]
    steps: list[tuple[int, int]] = []
    with open_index(lib.paths, write=True) as index:
        discover.suggest(
            lib, index, [Seed("library")], 5, progress=lambda a, b: steps.append((a, b))
        )
    assert steps == [(1, 4), (2, 4)]


# ---- from Last.fm ---------------------------------------------------------------------------


def played(title: str, artist: str, plays: int) -> dict[str, Any]:
    return {"title": title, "artists": [artist], "album": None, "duration_s": 200,
            "is_explicit": None, "plays": plays}  # fmt: skip


def test_most_played_on_lastfm(
    lib: Library, radios: dict[str, list[Candidate]], monkeypatch: pytest.MonkeyPatch
) -> None:
    own(lib, ("Mine", "Owned One", "startAAAAAA"))
    periods: list[str] = []

    def top(period: str = "overall", limit: int = 50, **_: Any) -> tuple[list[Any], bool]:
        periods.append(period)
        if period != "overall":
            return [played("Mine", "Owned One", 3)], False  # too little lately to go on
        return [played("Mine", "Owned One", 30), played("Heard Elsewhere", "Far Band", 20),
                played("Nowhere", "Nobody", 9)], False  # fmt: skip

    monkeypatch.setattr(lastfm, "top_tracks", top)
    elsewhere = song(20, "Heard Elsewhere", "Far Band")
    searched: list[str] = []

    def search(query: str, limit: int = 10, **_: Any) -> list[Candidate]:
        searched.append(query)
        return [elsewhere] if "Heard Elsewhere" in query else []

    monkeypatch.setattr(youtube, "search_songs", search)
    radios["startAAAAAA"] = [song(1, "Near Mine")]
    radios[elsewhere.video_id] = [elsewhere, song(2, "Near Elsewhere"), song(1, "Near Mine")]

    found = suggest(lib, Seed("lastfm"), count=10)
    assert periods == ["6month", "overall"]
    assert found["seeds"] == [{"kind": "lastfm", "label": "your Last.fm", "radios": 2}]
    # The owner's own copy needed no search; a song nobody has on YouTube Music is skipped.
    assert sorted(searched) == ["Far Band Heard Elsewhere", "Nobody Nowhere"]
    whys = {pick["title"]: pick["why"] for pick in found["picks"]}
    assert whys == {
        "Near Mine": "On the radio for 2 of your most played on Last.fm",
        # Much played there, and not in the library: a pick in its own right.
        "Heard Elsewhere": "One of your most played on Last.fm",
        "Near Elsewhere": "Like “Heard Elsewhere” by Far Band",
    }
    assert found["picks"][0]["title"] == "Near Mine"


def test_lastfm_that_isnt_set_up_or_wont_answer(
    lib: Library, radios: dict[str, list[Candidate]], monkeypatch: pytest.MonkeyPatch
) -> None:
    with pytest.raises(UserError, match="Last.fm isn't set up yet"):
        suggest(lib, Seed("lastfm"))
    # With another starting point, that one still counts, and the note says what happened.
    own(lib, ("A", "One", "startAAAAAA"))
    radios["startAAAAAA"] = [song(1)]
    found = suggest(lib, Seed("lastfm"), Seed("library"), count=1)
    assert len(found["picks"]) == 1 and "Last.fm isn't set up yet" in found["note"]
    monkeypatch.setattr(lastfm, "top_tracks", lambda *a, **k: ([], False))
    with pytest.raises(UserError, match="no plays for you yet"):
        suggest(lib, Seed("lastfm"))
    assert Seed.from_dict({"kind": "lastfm", "name": "ignored"}) == Seed("lastfm")


# ---- what's asked for -----------------------------------------------------------------------


def test_what_can_be_asked_for(lib: Library) -> None:
    with pytest.raises(UserError, match="Choose where to start from"):
        suggest(lib)
    with pytest.raises(UserError, match="no songs yet"):
        suggest(lib, Seed("library"))
    own(lib, *FOUR)
    for count in (0, 501, True, "10"):
        with pytest.raises(UserError, match="1 to 500"):
            suggest(lib, Seed("library"), count=count)  # type: ignore[arg-type]
    with pytest.raises(UserError, match="too many starting points"):
        suggest(lib, *[Seed("artist", f"Band {n}") for n in range(9)])
    assert Seed.from_dict({"kind": "artist", "name": " Linkin Park "}) == Seed(
        "artist", "Linkin Park"
    )
    assert Seed.from_dict({"kind": "playlist", "playlist_id": "pl_1"}) == Seed("playlist", "pl_1")
    assert Seed.from_dict({"kind": "library", "name": "ignored"}) == Seed("library")
    for bad in ({"kind": "mood"}, {"kind": "artist"}, {"kind": "genre", "name": " "},
                {"kind": "playlist", "name": "Road Trip"}, "library", None):  # fmt: skip
        with pytest.raises(UserError):
            Seed.from_dict(bad)


# ---- over JSON-RPC --------------------------------------------------------------------------


def test_rpc_suggest(opened: rpc.Server, out: Capture) -> None:  # noqa: F811
    assert opened.lib is not None
    own(opened.lib, *FOUR)
    found = result(opened, "discover.suggest", seeds=[{"kind": "library"}], count=6,
                   shuffle="t", token="page-1")  # fmt: skip
    assert len(found["picks"]) == 6 and found["radios"] == 4
    assert set(found["picks"][0]) >= {"video_id", "title", "artists", "album", "duration_s",
                                      "thumbnail", "why", "hits"}  # fmt: skip
    assert out.notes("discover.progress") == [
        {"token": "page-1", "done": n, "of": 4} for n in (1, 2, 3, 4)
    ]
    assert "discover.suggest" in rpc.SLOW_METHODS

    assert code(opened, "discover.suggest", count=5) == rpc.INVALID_PARAMS
    assert code(opened, "discover.suggest", seeds=[{"kind": "mood"}]) == rpc.USER_ERROR
    assert code(opened, "discover.suggest", seeds=[{"kind": "library"}], count=0) == rpc.USER_ERROR
    assert code(opened, "discover.suggest", seeds=[{"kind": "playlist", "playlist_id": "pl_x"}]) \
        == rpc.NOT_FOUND  # fmt: skip


def test_rpc_a_plan_for_picks_asks_youtube_nothing(opened: rpc.Server) -> None:  # noqa: F811
    assert opened.lib is not None
    own(opened.lib, *FOUR)
    picks = result(opened, "discover.suggest", seeds=[{"kind": "library"}], count=3)["picks"]
    wanted = [pick["video_id"] for pick in picks]
    # There are no recordings of these three as single tracks: a lookup would fail.
    plan = result(opened, "plan.create", kind="download",
                  options={"video_ids": wanted, "candidates": picks})  # fmt: skip
    assert plan["summary"]["downloads"] == 3 and plan["summary"]["est_minutes"] >= 1
    ops = result(opened, "plan.get", plan_id=plan["plan_id"])["plan"]["operations"]
    assert [op["params"]["video_id"] for op in ops] == wanted
    assert ops[0]["params"]["candidate"]["title"] == picks[0]["title"]
    assert all("genre" not in op["params"] for op in ops)  # these songs have no genre tag
    # A pick's genre goes into the plan (and from there into the song's tag).
    tagged = [{**picks[0], "genre": "  Hip  Hop "}, {**picks[1], "genre": 7},
              {**picks[2], "genre": "x" * 61}]  # fmt: skip
    plan = result(opened, "plan.create", kind="download",
                  options={"video_ids": wanted, "candidates": tagged})  # fmt: skip
    ops = result(opened, "plan.get", plan_id=plan["plan_id"])["plan"]["operations"]
    assert [op["params"].get("genre") for op in ops] == ["Hip Hop", None, None]
    bad = {"video_ids": wanted, "candidates": ["nonsense"]}
    assert code(opened, "plan.create", kind="download", options=bad) == rpc.USER_ERROR


def test_which_of_the_owners_songs_a_track_is(lib: Library) -> None:
    own(lib, NUMB, ("Their Own Rip", "Band", None))
    with open_index(lib.paths, write=False) as index:
        owned = discover.Owned(index.library_tracks())
    by_id = Candidate(NUMB[2], "Numb (Official Video)", ("Somebody Else",))
    by_name = Candidate("anotherIDxx", "Their Own Rip", ("Band",))
    remix = Candidate("remixIDxxxx", "Their Own Rip (Club Remix)", ("Band",))
    assert [owned.track_id(c) for c in (by_id, by_name, remix)] == ["t_0", "t_1", None]
    assert [owned.has(c) for c in (by_id, by_name, remix)] == [True, True, False]


# ---- which version of a song the owner has (2026-10-04) ---------------------------------


def copy_row(title: str, match: str | None, rip: str | None = None, **more: Any) -> dict[str, Any]:
    """The index's row for a copy of one of the owner's rips, by Band."""
    return {
        "rel_path": f"Music/Band/Unsorted/{title}.mp3", "musicorg_id": "t_copy", "title": title,
        "artist": "Band", "source": "rip_copy", "source_id": None, "origin_path": rip,
        "match": match, "details_json": None, **more,
    }  # fmt: skip


def has(row: dict[str, Any], title: str) -> bool:
    return discover.Owned([row]).has(Candidate("someVideoID", title, ("Band",)))


def test_owning_a_remix_is_not_owning_the_original() -> None:
    """A copy keeps the name the owner had on it, "Melody R": their remix of "Melody".
    The original can still be suggested, and the remix isn't offered again."""
    mine = copy_row("Melody R", "unconfirmed", "/rips/Band - Melody R.mp3")
    assert not has(mine, "Melody")
    assert has(mine, "Melody (Remix)")
    assert discover.Owned([mine]).track_id(Candidate("x", "Melody - Remix", ("Band",))) == "t_copy"
    # The same for a title the owner typed for an only copy, with or without their fixes.
    assert not has(copy_row("Melody R", "manual"), "Melody")
    assert not has(copy_row("Melody R", None), "Melody")
    # A named remix is that remix, not any other.
    named = copy_row("Melody (Somebody Remix)", "unconfirmed", "/rips/Melody R.mp3")
    assert has(named, "Melody (Somebody Remix)")
    assert not has(named, "Melody") and not has(named, "Melody (Remix)")


def test_a_found_song_is_not_read_by_its_rips_old_name() -> None:
    """The owner chose the plain official track for the rip "Melody R": it's the
    original they have, and no remix. The rip's name used to say otherwise for ever."""
    rip = "/rips/Band - Melody R.mp3"
    for match in ("auto_details", "user_details"):
        found = copy_row("Melody", match, rip, source_id="officialID1")
        assert has(found, "Melody") and not has(found, "Melody (Remix)"), match
    # The index's own `match` can be empty on an old row: what its tags said counts.
    old_row = copy_row("Melody", None, rip, details_json=json.dumps({"match": "auto_details"}))
    assert has(old_row, "Melody") and not has(old_row, "Melody (Remix)")
    # Decided as an only copy, under the name the owner gave it.
    assert not has(copy_row("Melody", "manual", rip), "Melody (Remix)")
    assert not has(copy_row("Melody", None, rip), "Melody (Remix)")
    # An official title that ends in " R" isn't the owner's mark for a remix.
    vitamin = copy_row("Vitamin R", "user_details", "/rips/Vitamin R.mp3")
    assert has(vitamin, "Vitamin R") and not has(vitamin, "Vitamin (Remix)")


def test_a_copy_still_waiting_is_read_by_its_rips_name_until_it_names_its_version() -> None:
    """A copy made before 2026-10-04 is titled "Melody" though its rip is "Melody R":
    until `plan tidy` puts the name right, the rip's name still counts."""
    rip = "/rips/Band - Melody R.mp3"
    old = copy_row("Melody", "unconfirmed", rip)
    assert has(old, "Melody (Remix)")
    # A rip's name can also say who it's by when the copy's own tags don't.
    untitled = copy_row("track 07", "unconfirmed", "C:\\Rips\\Band - Melody.mp3", artist="")
    assert has(untitled, "Melody")
    # Once its title names its version, that is all it is.
    live = copy_row("Melody (Live)", "unconfirmed", rip)
    assert has(live, "Melody (Live)") and not has(live, "Melody (Remix)")


def test_a_title_the_owner_typed_is_not_read_past_to_the_rips_name() -> None:
    """The owner took the R off in Edit Details: "Melody", with no version tag, from the
    rip "Melody R". A copy made before 2026-10-04 looks the same; the journal says which
    this is (`browse.typed_titles`), and a title the owner typed is all the song is."""
    row = copy_row("Melody", "unconfirmed", "/rips/Band - Melody R.mp3")
    remix = Candidate("someVideoID", "Melody (Remix)", ("Band",))
    asked: list[int] = []

    def typed(found: dict[str, set[str]]) -> Any:
        def ask() -> dict[str, set[str]]:
            asked.append(1)
            return found

        return ask

    theirs = discover.Owned([row, row], typed({"t_copy": {"Melody"}}))
    assert not theirs.has(remix) and theirs.has(Candidate("someVideoID", "Melody", ("Band",)))
    assert asked == [1]  # the journal is read once, however many copies there are
    # Somebody else's title, or another title of this song: the rip's name still counts.
    assert discover.Owned([row], typed({"t_other": {"Melody"}})).has(remix)
    assert discover.Owned([row], typed({"t_copy": {"Tune"}})).has(remix)
    # And it isn't read at all when no copy's rip names a version its file doesn't.
    asked.clear()
    rows = [
        copy_row("Melody R", "unconfirmed", "/rips/Band - Melody R.mp3"),
        copy_row("Song", "unconfirmed", "/rips/Band - Song.mp3"),
        copy_row("Melody", "user_details", "/rips/Band - Melody R.mp3"),
    ]
    discover.Owned(rows, typed({}))
    assert asked == []


# ---- covers and remixes, and playlists around the owner's songs (2026-10-08) --------------


@pytest.fixture
def searches(monkeypatch: pytest.MonkeyPatch) -> dict[str, list[Candidate]]:
    """Made-up song searches by the words asked, in place of YouTube Music's."""
    made: dict[str, list[Candidate]] = {}
    asked: list[str] = []

    def search(query: str, limit: int = 10, cache: Any = None, refresh: bool = False) -> Any:
        asked.append(query)
        return made.get(query, [])

    monkeypatch.setattr(youtube, "search_songs", search)
    made["asked"] = asked  # type: ignore[assignment]
    return made


def remixes(lib: Library, **more: Any) -> dict[str, Any]:
    with open_index(lib.paths, write=True) as index:
        return discover.remixes(lib, index, more.pop("count", 10), **more)


def test_remixes_and_covers_of_the_owners_songs(
    lib: Library, searches: dict[str, list[Candidate]]
) -> None:
    own(lib, ("Melody", "Band", None), ("Melody (Night Remix)", "Band", "vidOwned001"))
    searches["Melody Band remix"] = [
        song(1, "Melody (Sun Remix)", "Band"),
        song(2, "Melody (Night Remix)", "Band"),  # the owner has this one
        song(3, "Melody", "Band"),  # the song itself isn't a remix of it
        song(4, "Other Tune (Sun Remix)", "Band"),  # another song's remix
        song(5, "Melody (Sky Remix)", "Band", video_type="MUSIC_VIDEO_TYPE_UGC"),
        song(6, "Melody (Sun Remix)", "Band"),  # the same remix again
        song(7, "Melody (Moon Bootleg)", "Band"),
    ]
    searches["Melody cover"] = [
        song(8, "Melody (Cover)", "Someone Else"),
        song(9, "Melody", "Someone Else"),  # the same name, maybe another song: left
    ]
    found = remixes(lib)
    assert ids(found) == ["vid00000001", "vid00000007", "vid00000008"]
    assert [pick["why"] for pick in found["picks"]] == [
        "A remix of “Melody” by Band", "A remix of “Melody” by Band",
        "A cover of “Melody” by Band",
    ]  # fmt: skip
    # The owner's two copies are one song to start from: two searches, not four.
    assert searches["asked"] == ["Melody Band remix", "Melody cover"]
    assert (found["wanted"], found["radios"], found["note"]) == (10, 2, None)
    # Show More leaves out what's on the page, and only as many as asked for come back.
    assert ids(remixes(lib, exclude=["vid00000001"])) == ["vid00000007", "vid00000008"]
    assert ids(remixes(lib, count=1)) == ["vid00000001"]


def test_remixes_with_nothing_to_find(lib: Library, searches: dict[str, list[Candidate]]) -> None:
    with pytest.raises(UserError):
        remixes(lib)  # no songs at all
    own(lib, ("Melody", "Band", None))
    found = remixes(lib)
    assert found["picks"] == [] and "No remixes or covers" in found["note"]
    with pytest.raises(UserError):
        remixes(lib, count=0)


def test_remix_searches_are_limited_and_a_failure_is_left_out(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    own(lib, *[(f"Tune {n}", f"Band {n}", None) for n in range(20)])
    asked: list[str] = []

    def search(query: str, limit: int = 10, cache: Any = None, refresh: bool = False) -> Any:
        asked.append(query)
        if len(asked) == 1:
            raise YouTubeError("no answer")
        return []

    monkeypatch.setattr(youtube, "search_songs", search)
    heard: list[tuple[int, int, list[Any]]] = []
    found = remixes(lib, progress=lambda *told: heard.append(told))
    assert len(asked) == discover.MAX_REMIX_SEARCHES == found["radios"]
    most = discover.MAX_REMIX_SEARCHES
    assert heard == [(n, most, []) for n in range(1, most + 1)]
    assert "didn't answer" in found["note"]


def test_remixes_no_search_could_find(lib: Library, monkeypatch: pytest.MonkeyPatch) -> None:
    own(lib, *[(f"Tune {n}", f"Band {n}", None) for n in range(20)])
    asked: list[str] = []

    def search(query: str, limit: int = 10, cache: Any = None, refresh: bool = False) -> Any:
        asked.append(query)
        raise YouTubeError("no answer")

    monkeypatch.setattr(youtube, "search_songs", search)
    monkeypatch.setattr(youtube, "search_playlists", search)
    with pytest.raises(UserError, match="didn't answer as it should"):  # not "none were found"
        remixes(lib)
    assert len(asked) == discover.MOST_FAILURES
    with pytest.raises(UserError, match="didn't answer as it should"):
        with open_index(lib.paths, write=True) as index:
            discover.playlists(lib, index)


def test_a_childs_remix_is_the_clean_one(
    lib: Library, searches: dict[str, list[Candidate]]
) -> None:
    own(lib, ("Melody", "Band", None))
    searches["Melody Band remix"] = [
        song(1, "Melody (Sun Remix)", "Band", is_explicit=True),
        song(2, "Melody (Sun Remix)", "Band", is_explicit=False),
    ]
    assert ids(remixes(lib)) == ["vid00000001"]
    assert ids(remixes(lib, clean_first=True)) == ["vid00000002"]


def test_remixes_are_told_of_as_each_search_finds_them(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
    searches: dict[str, list[Candidate]],
) -> None:
    """2026-12-23: the page had nothing on it until the last search, half a minute on."""
    lib = opened._library()
    own(lib, ("Melody", "Band", None))
    searches["Melody Band remix"] = [
        song(1, "Melody (Sun Remix)", "Band", is_explicit=False),
        song(2, "Melody (Moon Remix)", "Band", is_explicit=True),
    ]
    searches["Melody cover"] = [song(3, "Melody (Cover)", "Someone", is_explicit=False)]

    def told() -> list[dict[str, Any]]:
        notes = out.notes("discover.progress")
        out.data.clear()
        return notes

    found = result(opened, "discover.remixes", count=10, token="t")
    first, second = told()
    assert (first["token"], first["done"], ids(first)) == ("t", 1, ["vid00000001", "vid00000002"])
    assert (second["done"], ids(second)) == (2, ["vid00000003"])
    assert first["picks"] + second["picks"] == found["picks"]
    # No more than were asked for, and a search that gave none says only how far it is.
    found = result(opened, "discover.remixes", count=1, token="t")
    first, second = told()
    assert first["picks"] == found["picks"] and "picks" not in second
    # A child's page never has an explicit one on it meanwhile. One with no clean version may
    # be let through, which only the whole answer can tell; the Moon Remix has one, by then.
    searches["Melody cover"] = [
        song(3, "Melody (Cover)", "Someone", is_explicit=False),
        song(4, "Melody (Cover)", "Another", is_explicit=True),
    ]
    for allowed, last in ((False, []), (True, ["vid00000004"])):
        result(opened, "kids.set", on=True, allow_explicit=allowed)
        found = result(opened, "discover.remixes", count=10, token="t")
        assert [ids(note) for note in told()] == [["vid00000001"], ["vid00000003"]]
        assert sorted(ids(found)) == sorted(["vid00000001", "vid00000003", *last])


def test_playlists_around_what_the_owner_plays(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    made = own(lib, ("Melody", "Band", None), ("Anthem", "Group", None))
    listening.played(lib, made[0])

    def search(query: str, limit: int = 20, cache: Any = None) -> list[dict[str, Any]]:
        name = query.split()[0]
        return [
            {"playlist_id": f"PL{name}{n}", "title": f"{name} list {n}", "author": "Someone",
             "thumbnail": None}
            for n in range(6)
        ] + [
            {"playlist_id": "PLshared", "title": "Both", "author": None, "thumbnail": None}
        ]  # fmt: skip

    monkeypatch.setattr(youtube, "search_playlists", search)
    with open_index(lib.paths, write=True) as index:
        found = discover.playlists(lib, index, 6, shuffle="a")
        again = discover.playlists(lib, index, 6, shuffle="a")
        more = discover.playlists(
            lib, index, 6, shuffle="a", exclude=[p["playlist_id"] for p in found["playlists"]]
        )
        with pytest.raises(UserError):
            discover.playlists(lib, index, 0)
    shown = [p["playlist_id"] for p in found["playlists"]]
    assert found == again and found["note"] is None  # the same word, the same page
    # A few from each song, in turn: neither song fills the page.
    assert len(shown) == 6 and len(set(shown)) == 6
    assert sum(p.startswith("PLBand") for p in shown) == 3
    assert {p["why"] for p in found["playlists"]} == {
        "For “Melody” by Band",
        "For “Anthem” by Group",
    }
    # More: none of what's already shown.
    assert not set(shown) & {p["playlist_id"] for p in more["playlists"]}


def test_a_playlist_search_is_read_as_youtube_music_gives_it(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # The shape ytmusicapi gave on 2026-10-08, with made-up names.
    response = [
        {"category": "Community playlists", "resultType": "playlist", "title": " Band best songs ",
         "itemCount": None, "author": "A Listener", "browseId": "VLPL" + "a1B2" * 4,
         "thumbnails": [{"url": "https://example.invalid/s.jpg", "width": 192, "height": 192},
                        {"url": "https://example.invalid/l.jpg", "width": 1200, "height": 1200}]},
        {"resultType": "playlist", "title": "No id", "author": "x", "browseId": None},
        {"resultType": "playlist", "title": "", "browseId": "VLPLempty"},
        "not a result",
    ]  # fmt: skip
    path = youtube.recording_path(tmp_path, "playlists", youtube.query_key("Band Melody"))
    path.parent.mkdir(parents=True)
    path.write_text(json.dumps({"kind": "playlists", "key": youtube.query_key("Band Melody"),
                                "response": response}), encoding="utf-8")  # fmt: skip
    monkeypatch.setenv(youtube.REPLAY_ENV, str(tmp_path))
    assert youtube.search_playlists("Band Melody") == [
        {"playlist_id": "PL" + "a1B2" * 4, "title": "Band best songs", "author": "A Listener",
         "thumbnail": "https://example.invalid/l.jpg"}
    ]  # fmt: skip
    assert youtube.search_playlists("  ") == []


def test_playlists_always_start_from_what_was_played_last(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    made = own(lib, *[(f"Tune {n}", f"Band {n}", None) for n in range(30)])
    asked: list[str] = []

    def search(query: str, limit: int = 20, cache: Any = None) -> list[dict[str, Any]]:
        asked.append(query)
        return []

    monkeypatch.setattr(youtube, "search_playlists", search)
    listening.played(lib, made[17])
    listening.played(lib, made[4])
    with open_index(lib.paths, write=True) as index:
        for word in ("a", "b", "c"):
            asked.clear()
            discover.playlists(lib, index, shuffle=word)
            # (Both were played within the same second here, so either may be first.)
            assert sorted(asked[:2]) == ["Band 17 Tune 17", "Band 4 Tune 4"], word
            assert len(asked) == discover.MAX_PLAYLIST_SEARCHES == len(set(asked))
