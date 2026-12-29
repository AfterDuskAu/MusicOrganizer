"""What comes from outside isn't always in the shape it should be (2026-12-29): one odd thing in a
plugin's or a website's answer is passed over, never a raw error, and never the rest of it lost."""

from __future__ import annotations

import copy
import dataclasses
import io
import json
import random
from collections.abc import Callable, Iterator
from typing import Any

import pytest

from musicorg import (
    addons,
    applemusic,
    deezer,
    fetch,
    imports,
    lastfm,
    lyrics,
    outside,
    rpc,
    spotify,
    tmdb,
    youtube,
)
from musicorg.errors import MusicOrgError, UserError

BASE = "https://x.test/manifest.json"
IN_BRACKETS = "https://[www.example.test]/playlist"  # Python's own reader stops at this


def test_a_shape_that_isnt_one_is_nothing() -> None:
    assert [outside.a_list(v) for v in ([1], None, 5, "ab", {})] == [[1], [], [], [], []]
    numbers = {"12": 12, " 7 ": 7, "²": None, "٣": None, "-1": None, "": None, "9" * 40: None}
    assert {said: outside.whole_number(said) for said in numbers} == numbers
    given = [3, "3", True, 3.5, None, 10**30, -2]
    assert [outside.a_whole_number(v) for v in given] == [3, 3, None, None, None, None, -2]
    lengths = [215_400, 0, -5, float("inf"), float("nan"), True, "9", 10**40]
    assert [outside.whole_seconds(v) for v in lengths] == [215, *[None] * 7]
    assert [outside.words(v) for v in (" a ", None, 5, ["a"])] == ["a", "", "", ""]
    assert outside.split_url("https://a.test/b?c").hostname == "a.test"
    assert outside.split_url(IN_BRACKETS).hostname is None


def test_a_number_the_app_couldnt_read_is_none_and_the_rest_arrives() -> None:
    out = io.BytesIO()
    rpc.Writer(out).send({"id": 1, "result": [{"rating": float("inf"), "name": "A"}, (1.5,)]})
    assert json.loads(out.getvalue()) == {"id": 1, "result": [{"rating": None, "name": "A"}, [1.5]]}


@pytest.mark.parametrize(
    "read",
    [
        addons.manifest_address,
        applemusic.parse_link,
        deezer.parse_link,
        imports.youtube_playlist_id,
        youtube.soundcloud_playlist_address,
        youtube.page_address,
        fetch.check_address,
    ],
    ids=lambda f: f"{f.__module__.rsplit('.', 1)[-1]}.{f.__name__}",
)
def test_a_link_that_isnt_one_is_refused_in_plain_words(read: Callable[[str], Any]) -> None:
    for link in (IN_BRACKETS, "https://[", "https://\u2100.test/"):
        with pytest.raises(UserError) as said:
            read(link)
        assert "IPv" not in str(said.value) and "netloc" not in str(said.value)


def plugin(name: str = "a.b") -> dict[str, Any]:
    return addons.read_manifest(f"https://{name}.test/manifest.json", {**MANIFEST, "id": name})


def test_one_address_that_isnt_one_loses_nobodys_ways_to_play(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    good = {"url": "https://x.test/a.mp4", "name": "720p"}

    def answer(url: str) -> Any:
        return {"streams": [{"url": "http://[", "name": "?"}, good] if "one" in url else [good]}

    monkeypatch.setattr(addons, "_http", answer)
    found = addons.streams([plugin("one"), plugin("two")], "movie", "tt1")
    assert [len(source["streams"]) for source in found["sources"]] == [1, 1]
    assert found["problems"] == []


def test_half_an_emoji_is_a_question_mark_and_a_whole_one_stays() -> None:
    sent = b'{"a": ["x\\ud83d", "\\ud83d\\ude00"]}'
    assert outside.from_json(sent) == {"a": ["x?", "\U0001f600"]}
    assert outside.as_json({"a": "x\ud83d", "b": float("nan")}) == b'{"a": "x?", "b": null}'
    assert outside.whole_words({"plainLyrics": "la \ud83d"}) == {"plainLyrics": "la ?"}
    with pytest.raises(ValueError):
        outside.from_json(b"not JSON")


def test_a_plugins_lengths_and_episode_numbers_are_read_as_theyre_written() -> None:
    lengths = {
        "120 min": 120, "68": 68, "2h 5min": 125, "2 hr": 120, "1h30": 90, "1 Hour 2 Minutes": 62,
        "1 hour, 57 min": 117, "1h:57m": 117, "1 hr and 40 min": 100, "2h (120 min)": 120,
        "12 half-hour episodes": 12,
        "0 min": None, "soon": None, "": None,
    }  # fmt: skip
    assert {said: addons._minutes(said) for said in lengths} == lengths
    assert [addons._minutes(v) for v in (95, True, None, [])] == [95, None, None, None]
    one = {"id": "tt1:1:2", "season": "1", "episode": "02"}
    video = addons._video(one)
    assert video is not None and (video["season"], video["episode"]) == (1, 2)
    odd = addons._video({**one, "season": True, "episode": 10**30})
    assert odd is not None and (odd["season"], odd["episode"]) == (None, None)
    assert addons._year({"releaseInfo": True, "year": 2020}) == "2020"


# ---- every reader, given answers broken at random -----------------------------------------

ODD: list[Any] = [
    None, 0, -1, 3.5, 10**30, float("inf"), float("nan"), True, "", "-1", "²", "\x00", "a" * 3000,
    [], {}, [None], [[]], [{}], ["x", 1, None], {"id": 5}, "http://[", "2023-99-99",
]  # fmt: skip


def spots(node: Any, path: tuple[Any, ...] = ()) -> Iterator[tuple[Any, ...]]:
    """Every place in an answer."""
    yield path
    if isinstance(node, dict | list):
        for key in node if isinstance(node, dict) else range(len(node)):
            yield from spots(node[key], (*path, key))


def broken(rng: random.Random, good: Any) -> Any:
    """The same answer with a few of its places changed for something odd, or gone."""
    made = copy.deepcopy(good)
    for _ in range(rng.choice([1, 1, 2, 4])):
        path = rng.choice(list(spots(made)))
        if not path:
            continue
        at = made
        for key in path[:-1]:
            at = at[key]
        if rng.random() < 0.8:
            at[path[-1]] = copy.deepcopy(rng.choice(ODD))
        else:
            del at[path[-1]]
    return made


def kinds(node: Any, path: str = "") -> Iterator[tuple[str, str]]:
    """What kind of thing is at each place of what the app is given."""
    name = "whole" if isinstance(node, int) and abs(node) < 2**63 else type(node).__name__
    yield path, "bool" if isinstance(node, bool) else name
    if isinstance(node, dict):
        for key, one in node.items():
            yield from kinds(one, f"{path}.{key}")
    elif isinstance(node, list | tuple):
        for one in node:
            yield from kinds(one, path + "[]")


MANIFEST: dict[str, Any] = {
    "id": "a.b", "name": "Made Up", "version": "1.0.0", "description": "d",
    "types": ["movie", "series"], "idPrefixes": ["tt"], "behaviorHints": {"adult": False},
    "resources": ["catalog", "meta", "stream", {"name": "subtitles", "types": ["movie"]}],
    "catalogs": [{"type": "movie", "id": "top", "name": "Popular", "genres": ["Drama"],
                  "extra": [{"name": "genre", "options": ["Drama"]}, {"name": "search"}],
                  "extraSupported": ["search", "skip"], "extraRequired": []}],
}  # fmt: skip
META = {
    "id": "tt1", "type": "movie", "name": "A", "poster": "https://x.test/a.jpg", "year": 2020,
    "releaseInfo": "2020-2022", "runtime": "120 min", "genres": ["Drama"], "imdbRating": "7.5",
    "cast": ["B"], "director": ["C"], "released": "2020-01-02", "description": "d",
    "trailerStreams": [{"ytId": "abcdefghijk"}],
    "videos": [{"id": "tt1:1:1", "title": "One", "season": 1, "episode": 1, "overview": "o",
                "released": "2020-01-02", "thumbnail": "https://x.test/t.jpg"}],
}  # fmt: skip
STREAMS = {"streams": [
    {"name": "1080p", "title": "Film\n1.4 GB", "infoHash": "a" * 40, "fileIdx": 0,
     "sources": ["tracker:udp://t.test:80"], "behaviorHints": {"videoSize": 1000}},
    {"url": "https://x.test/a.mp4", "name": "720p", "behaviorHints": {"notWebReady": True}},
    {"ytId": "abcdefghijk"},
]}  # fmt: skip
PERSON = {
    "id": 9, "name": "P", "biography": "b", "profile_path": "/p.jpg", "character": "C",
    "job": "Director", "popularity": 3.5,
}  # fmt: skip
TITLE = {
    "id": 5, "media_type": "movie", "title": "T", "name": "T", "original_language": "en",
    "overview": "o", "release_date": "2020-01-02", "first_air_date": "2020-01-02",
    "poster_path": "/a.jpg", "backdrop_path": "/b.jpg", "genre_ids": [18], "vote_average": 7.5,
    "popularity": 2.0, "runtime": 120, "budget": 100, "revenue": 200, "character": "C",
    "imdb_id": "tt1", "external_ids": {"imdb_id": "tt1"}, "seasons": [{"season_number": 1}],
    "credits": {"cast": [PERSON], "crew": [PERSON]}, "created_by": [PERSON],
    "videos": {"results": [{"site": "YouTube", "key": "abcdefghijk", "type": "Trailer"}]},
}  # fmt: skip
TMDB = {
    **PERSON, **TITLE, "genres": [{"id": 18, "name": "Drama"}], "total_pages": 1,
    "results": [{**TITLE, "iso_3166_1": "AU", "rating": "M", "release_dates": [
        {"certification": "M", "type": 3, "release_date": "2020-01-02T00:00:00.000Z"}]}],
    "movie_results": [TITLE], "tv_results": [TITLE], "combined_credits": {"cast": [TITLE]},
    "season/1": {"episodes": [{"episode_number": 1, "season_number": 1, "name": "One",
                               "air_date": "2020-01-02", "still_path": "/s.jpg"}]},
}  # fmt: skip
SONG = {
    "id": 3, "title": "S", "name": "S", "duration": 200, "duration_ms": 200_000,
    "explicit": True, "explicit_lyrics": True, "artist": {"name": "A"}, "artists": [{"name": "A"}],
    "album": {"title": "B", "name": "B"}, "playcount": "5",
}  # fmt: skip
TITLES = [{"id": "tt1", "type": "movie"}, {"id": "tmdb:7", "type": "series"}]

TIMED = "[00:01.00] la\n[00:05.00] la la\n[01:10.00] lo\n[02:50.00] end"
RECORDS = [{"id": n, "trackName": "S", "artistName": "A", "albumName": "B", "duration": length,
            "instrumental": False, "plainLyrics": "la\nla la\nlo", "syncedLyrics": TIMED}
           for n, length in ((1, 200.0), (2, 260.0))]  # fmt: skip


def lyrics_found() -> dict[str, Any]:
    found = dataclasses.asdict(lyrics.find(lyrics.Query("S", "A", "B", 200.0)))
    return {**found, "note": None}  # why there are none, in words, when there are none


def lrclib(path: str, answer: Any) -> Any:
    """A search's records, or the first alone where one song's is asked for."""
    one = answer[0] if isinstance(answer, list) and answer else None
    return lyrics.slim(answer if "search" in path else one)


READERS: dict[str, tuple[Any, Any, Callable[[], Any]]] = {
    "a plugin's list": (addons, {"metas": [META], "hasMore": True}, lambda: [
        addons.catalog(plugin(), "movie", "top"), addons.search([plugin()], "movie", "a")]),
    "a plugin's page": (addons, {"meta": META}, lambda: addons.meta(plugin(), "movie", "tt1")),
    "a plugin's ways": (addons, STREAMS, lambda: addons.streams([plugin()], "movie", "tt1")),
    "a plugin's subtitles": (
        addons, {"subtitles": [{"id": "1", "url": "https://x.test/a.srt", "lang": "eng"}]},
        lambda: addons.subtitles_for([plugin()], "movie", "tt1", ["en", "eng"])),
    "tmdb facts": (tmdb, TMDB, lambda: tmdb.facts(TITLES, ["language", "rating", "days"])),
    "tmdb lists": (tmdb, TMDB, lambda: [
        tmdb.catalog("movie", "popular"), tmdb.search("series", "t"),
        tmdb.recommendations("movie", "tt1")]),
    "tmdb pages": (tmdb, TMDB, lambda: [
        tmdb.details("movie", "tt1"), tmdb.episodes("series", "tt1"), tmdb.person(9)]),
    "tmdb calendar": (tmdb, TMDB, lambda: tmdb.releases(2020, 1)),
    "deezer": (deezer, {"title": "T", "data": [SONG]}, lambda: deezer.playlist(
        "https://www.deezer.com/playlist/1", pause=lambda s: None)),
    "last.fm": (lastfm, {"lovedtracks": {"@attr": {"totalPages": "1"}, "track": [SONG]}},
                lambda: lastfm.playlist("loved", pause=lambda s: None)),
    "lyrics": (lyrics, RECORDS, lyrics_found),
    "spotify": (spotify, {"name": "T", "items": [
        {"id": "p", "name": "T", "tracks": {"total": 3}, "track": SONG}]},
        lambda: [spotify.playlists(pause=lambda s: None),
                 spotify.playlist("a" * 22, pause=lambda s: None)]),
}  # fmt: skip


@pytest.mark.parametrize("reader", READERS)
def test_an_answer_broken_anywhere_is_read_for_what_it_still_says(
    reader: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    module, good, ask = READERS[reader]
    monkeypatch.setattr(tmdb, "_saved", lambda: "k" * 32)
    monkeypatch.setattr(lastfm, "_saved", lambda: ("u", "k" * 32))
    monkeypatch.setattr(spotify, "_access_token", lambda: "t")

    asked: list[int] = []

    def given(answer: Any) -> Any:
        said: dict[Any, Callable[..., Any]] = {
            tmdb: lambda *_: (200, answer), lastfm: lambda *_: (200, answer),
            spotify: lambda *_, **__: (200, answer, {}),
            lyrics: lambda path, *_: lrclib(path, answer),
        }  # fmt: skip
        tmdb._forget_answers()
        tmdb._facts_read = True  # (what the last round kept on the disk isn't its answer)
        says = said.get(module, lambda *_, **__: answer)

        def heard(*args: Any, **more: Any) -> Any:
            asked[-1] += 1
            return says(*args, **more)

        asked.append(0)
        monkeypatch.setattr(module, "_call" if module is lyrics else "_http", heard)
        return outside.sayable(ask())

    right: dict[str, set[str]] = {}
    for path, kind in kinds(given(good)):
        right.setdefault(path, set()).add(kind)
    rng = random.Random(20261229)
    for _ in range(400 if module is tmdb else 800):
        try:
            found = given(broken(rng, good))
        except MusicOrgError:
            continue  # said in plain words
        for path, kind in kinds(found):
            # Nothing there is fine; another kind of thing there, and the app loses the lot.
            assert kind in ("NoneType", *right.get(path, {kind})), (path, kind)
    # Asked each time: an answer kept from the time before would try nothing.
    assert min(asked) > 0
