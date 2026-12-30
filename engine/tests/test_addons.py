"""Add-ons: reading a manifest, building addresses, and tidying answers. Real answers,
recorded on 2026-10-07 and trimmed, are replayed: the network is never reached."""

from __future__ import annotations

import json
import threading
import time
from contextlib import suppress
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from musicorg import addons, config
from musicorg.errors import ReplayMissError

FIXTURES = Path(__file__).parent / "fixtures" / "addons"
CHANNELS = "https://v3-channels.strem.io"
FILMS = "https://caching.stremio.net/publicdomainmovies.now.sh"
CINEMETA = "https://v3-cinemeta.strem.io"
KITSU = "https://anime-kitsu.strem.fun"

ANSWERS = {
    f"{CHANNELS}/manifest.json": "channels-manifest.json",
    f"{FILMS}/manifest.json": "publicdomain-manifest.json",
    f"{CINEMETA}/manifest.json": "cinemeta-manifest.json",
    f"{CHANNELS}/catalog/channel/top/genre=Gaming.json": "channels-top-gaming.json",
    f"{FILMS}/catalog/movie/publicdomainmovies.json": "publicdomain-catalog.json",
    f"{CHANNELS}/meta/channel/yt_id:UCX6OQ3DkcsbYNE6H8uQQuVA.json": "channels-meta.json",
    f"{FILMS}/stream/movie/tt0012349.json": "publicdomain-stream.json",
    f"{CINEMETA}/meta/movie/tt0012349.json": "cinemeta-meta.json",
    # Anime Kitsu, recorded 2026-10-08 and trimmed.
    f"{KITSU}/manifest.json": "kitsu-manifest.json",
    f"{KITSU}/catalog/anime/kitsu-anime-popular.json": "kitsu-popular.json",
    f"{KITSU}/meta/series/kitsu:1.json": "kitsu-meta.json",
}


@pytest.fixture
def asked(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """Stand in for the network with the recorded answers; gives the addresses asked."""
    seen: list[str] = []

    def answer(url: str) -> Any:
        seen.append(url)
        if url not in ANSWERS:
            raise addons.AddonError(f"Not recorded: {url}")
        # (A path that's already whole, a test's own made-up answer, is read as it is.)
        return json.loads((FIXTURES / ANSWERS[url]).read_text(encoding="utf-8"))

    monkeypatch.setattr(addons, "_http", answer)
    return seen


def test_the_network_is_never_reached_in_tests() -> None:
    with pytest.raises(ReplayMissError):
        addons.load(f"{CHANNELS}/manifest.json")


def test_an_address_as_the_owner_pastes_it() -> None:
    assert addons.manifest_address(" stremio://example.org/a/manifest.json ") == (
        "https://example.org/a/manifest.json"
    )
    for wrong in ("", "example.org/manifest.json", "ftp://example.org/manifest.json",
                  "https://example.org/", "https://example.org/manifest.json.txt"):  # fmt: skip
        with pytest.raises(addons.AddonError):
            addons.manifest_address(wrong)
    # Settings kept in the path stay: only the last /manifest.json is cut.
    assert addons.base_of("https://example.org/quality=hd|x/manifest.json") == (
        "https://example.org/quality=hd|x"
    )


def test_an_address_is_built_the_same_way_every_time() -> None:
    assert addons.build_url("https://a.example/", "catalog", "movie", "top") == (
        "https://a.example/catalog/movie/top.json"
    )
    assert (
        addons.build_url(
            "https://a.example", "catalog", "movie", "top", {"search": "tom & jerry", "skip": "20"}
        )
        == "https://a.example/catalog/movie/top/search=tom%20%26%20jerry&skip=20.json"
    )
    assert addons.build_url("https://a.example", "meta", "channel", "yt_id:AB/c") == (
        "https://a.example/meta/channel/yt_id:AB%2Fc.json"
    )


def test_a_manifest_is_read_into_one_shape(asked: list[str]) -> None:
    channels = addons.load(f"{CHANNELS}/manifest.json")
    assert channels["base"] == CHANNELS and channels["types"] == ["channel"]
    assert [r["name"] for r in channels["resources"]] == ["catalog", "meta"]
    assert channels["resources"][0]["id_prefixes"] == ["yt_id:"]
    top = channels["catalogs"][0]
    genre = next(e for e in top["extra"] if e["name"] == "genre")
    assert "Gaming" in genre["options"] and "Sports" in genre["options"]
    videos = channels["catalogs"][1]
    assert videos["extra"] == [{"name": "search", "required": True, "options": []}]


def test_resources_may_be_words_or_objects() -> None:
    raw = {
        "id": "x", "name": "X", "version": "1", "types": ["movie"], "idPrefixes": ["tt"],
        "resources": ["catalog", {"name": "stream", "types": ["series"], "idPrefixes": ["kitsu:"]}],
        "catalogs": [{"type": "movie", "id": "old", "extraSupported": ["search", "skip"],
                      "extraRequired": ["search"], "genres": ["Drama"]}],
    }  # fmt: skip
    addon = addons.read_manifest("https://x.example/manifest.json", raw)
    assert addons.supports(addon, "catalog", "movie")
    assert not addons.supports(addon, "stream", "movie", "tt1")
    assert addons.supports(addon, "stream", "series", "kitsu:5")
    assert not addons.supports(addon, "stream", "series", "tt5")
    assert not addons.supports(addon, "meta", "movie")
    assert addon["catalogs"][0]["extra"] == [
        {"name": "search", "required": True, "options": []},
        {"name": "skip", "required": False, "options": []},
        {"name": "genre", "required": False, "options": ["Drama"]},
    ]


@pytest.mark.parametrize("missing", ["id", "name", "version", "resources", "types"])
def test_a_manifest_without_what_it_must_have_is_refused(missing: str) -> None:
    raw = {"id": "x", "name": "X", "version": "1", "types": [], "resources": []}
    del raw[missing]
    with pytest.raises(addons.AddonError):
        addons.read_manifest("https://x.example/manifest.json", raw)


def test_a_list_of_channels_by_genre(asked: list[str]) -> None:
    channels = addons.load(f"{CHANNELS}/manifest.json")
    page = addons.catalog(channels, "channel", "top", genre="Gaming")
    assert asked[-1] == f"{CHANNELS}/catalog/channel/top/genre=Gaming.json"
    first = page["items"][0]
    assert first["id"].startswith("yt_id:") and first["type"] == "channel"
    assert first["poster_shape"] == "square" and first["poster"].startswith("https://")
    assert page["more"] is True  # the add-on said so


def test_only_what_a_list_takes_is_asked(asked: list[str]) -> None:
    channels = addons.load(f"{CHANNELS}/manifest.json")
    before = len(asked)
    with pytest.raises(addons.AddonError, match="genre"):
        addons.catalog(channels, "channel", "videos", search="x", genre="Gaming")  # no genres there
    with pytest.raises(addons.AddonError, match="needs a search"):
        addons.catalog(channels, "channel", "videos")
    with pytest.raises(addons.AddonError):
        addons.catalog(channels, "movie", "top")  # no lists of films there
    with pytest.raises(addons.AddonError):
        addons.catalog(channels, "channel", "nope")
    assert len(asked) == before  # nothing pointless was sent


def test_a_list_of_films(asked: list[str]) -> None:
    films = addons.load(f"{FILMS}/manifest.json")
    page = addons.catalog(films, "movie", "publicdomainmovies")
    kid = page["items"][0]
    assert (kid["id"], kid["name"]) == ("tt0012349", "The Kid")
    assert (kid["year"], kid["rating"]) == ("1921", 8.3)
    assert kid["genres"] == ["Comedy", "Drama", "Family"] and kid["poster_shape"] == "poster"
    assert page["more"] is True  # it has pages, and this one wasn't empty


def test_a_list_saying_no_more_on_a_page_with_films_is_asked_for_the_next(
    asked: list[str], monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-11-09: Cinemeta's Popular said "hasMore": false on its first page of 48, with
    more pages after it, and every Finder's Popular ended at 48 films. "More" is believed;
    "no more" isn't taken at its word while a page has films on it."""
    films = addons.load(f"{FILMS}/manifest.json")
    answers = iter(
        [
            {**titles(("tt1", "One"), ("tt2", "Two")), "hasMore": False},
            {**titles(("tt3", "Three")), "hasMore": True},
            {**titles(), "hasMore": False},
        ]
    )
    monkeypatch.setattr(addons, "_http", lambda url: next(answers))
    assert addons.catalog(films, "movie", "publicdomainmovies")["more"] is True
    assert addons.catalog(films, "movie", "publicdomainmovies", skip=2)["more"] is True
    assert addons.catalog(films, "movie", "publicdomainmovies", skip=3)["more"] is False


def test_a_channels_details_and_its_videos(asked: list[str]) -> None:
    channels = addons.load(f"{CHANNELS}/manifest.json")
    found = addons.meta(channels, "channel", "yt_id:UCX6OQ3DkcsbYNE6H8uQQuVA")
    assert found["name"] == "MrBeast" and len(found["videos"]) == 3
    released = [v["released"] for v in found["videos"]]
    assert released == sorted(released, reverse=True)  # newest first
    for video in found["videos"]:
        assert video["id"].endswith(":" + video["video_id"]) and len(video["video_id"]) == 11
    with pytest.raises(addons.AddonError):
        addons.meta(channels, "channel", "tt0012349")  # not one of its ids: nothing asked


def test_a_films_details(asked: list[str]) -> None:
    cinemeta = addons.load(f"{CINEMETA}/manifest.json")
    kid = addons.meta(cinemeta, "movie", "tt0012349")
    assert (kid["name"], kid["year"]) == ("The Kid", "1921")
    assert (kid["runtime_min"], kid["rating"]) == (68, 8.2)
    assert kid["cast"][0] == "Charles Chaplin" and kid["directors"] == ["Charles Chaplin"]
    assert kid["trailer_video_id"] == "O5WXokyub-4" and kid["background"].startswith("https://")
    assert kid["videos"] == []


def test_streams_come_only_from_add_ons_that_offer_them(asked: list[str]) -> None:
    mine = [addons.load(f"{base}/manifest.json") for base in (CINEMETA, CHANNELS, FILMS)]
    before = len(asked)
    found = addons.streams(mine, "movie", "tt0012349")
    assert asked[before:] == [f"{FILMS}/stream/movie/tt0012349.json"]  # one question, not three
    assert found["problems"] == []
    (source,) = found["sources"]
    assert source["addon"] == "Public Domain Movies"
    (stream,) = source["streams"]
    assert stream["kind"] == "torrent" and stream["quality"] == "1080p"
    assert stream["info_hash"] == "5d640678eae57c72c0d096904fd7d7405ece6653"
    assert stream["file_index"] == 1 and stream["trackers"] == []
    # Its size as a figure, from the "💾 859.37 MB" the add-on writes: the film's file
    # is that many bytes to within the rounding of what was written.
    assert abs(stream["size"] - 901_115_781) < 6_000
    # Everything a way to play carries, and no more: nothing says how many have it.
    assert set(stream) == {"kind", "name", "title", "quality", "size", "url", "video_id",
                           "info_hash", "file_index", "trackers"}  # fmt: skip


def test_an_add_on_that_fails_is_named_and_the_rest_still_answer(asked: list[str]) -> None:
    films = addons.load(f"{FILMS}/manifest.json")
    found = addons.streams([films], "movie", "tt9999999")  # not recorded: it "fails"
    assert found["sources"] == []
    assert found["problems"][0]["addon"] == "Public Domain Movies"


def test_each_kind_of_stream() -> None:
    read = addons._stream
    assert read({"url": "https://v.example/a.mp4", "name": "720p"})["kind"] == "url"
    special = {"url": "https://v.example/a.mkv", "behaviorHints": {"notWebReady": True}}
    assert read(special)["kind"] == "url_special"
    assert read({"ytId": "O5WXokyub-4"})["video_id"] == "O5WXokyub-4"
    torrent = read({"infoHash": "AB" * 20, "sources": ["tracker:udp://t.example:80", "dht:x"]})
    assert torrent["info_hash"] == "ab" * 20 and torrent["trackers"] == ["udp://t.example:80"]
    assert torrent["file_index"] is None
    for unknown in ({"externalUrl": "https://x.example"}, {"url": "magnet:?xt=1"},
                    {"infoHash": "short"}, {"ytId": "bad id"}, "text"):  # fmt: skip
        assert read(unknown) is None


def test_what_a_stream_says_its_size_is() -> None:
    size = addons.size_of
    mb, gb = 1024**2, 1024**3
    assert size(None, "1080p", "💾 859.37 MB") == round(859.37 * mb)
    assert size({}, "Film 2160p HDR 14.2 GB") == round(14.2 * gb)
    assert size(None, "1,4 GB") == round(1.4 * gb)  # a comma for the point
    assert size(None, "700MiB") == 700 * mb and size(None, "512 kb") == 512 * 1024
    assert size(None, "2 TB") == 2 * 1024**4
    # The add-on's own figure, in the protocol's field for it, comes before its words.
    assert size({"videoSize": 901_115_781}, "💾 859.37 MB") == 901_115_781
    for odd in (0, -5, True, "901115781", 1.5, None, [1], 1024**5 + 1):
        assert size({"videoSize": odd}, "💾 2 GB") == 2 * gb
    assert size("not hints", "💾 2 GB") == 2 * gb
    # What isn't a size isn't read as one.
    for words in ("1080p", "5 Mbps", "DD5.1", "10bit x265", "v1.2GB", "", None, "GB", "0 MB"):
        assert size(None, words) is None, words
    assert size(None, "DD5.1 2.3 GB") == round(2.3 * gb)
    assert size(None, "9999999 TB") is None  # nobody's film
    # Every kind of stream carries it, or None when nothing says.
    read = addons._stream
    assert read({"url": "https://v.example/a.mp4", "name": "720p 350 MB"})["size"] == 350 * mb
    assert read({"ytId": "O5WXokyub-4"})["size"] is None
    hinted = read({"infoHash": "ab" * 20, "behaviorHints": {"videoSize": 123_456_789}})
    assert hinted["size"] == 123_456_789


def test_an_answer_in_another_shape_isnt_read(
    asked: list[str], monkeypatch: pytest.MonkeyPatch
) -> None:
    # A way to play is what the protocol says it is. A list of torrents under another
    # name, with counts of who has each, isn't an add-on's answer: nothing is made of it.
    films = addons.load(f"{FILMS}/manifest.json")
    other = {"torrents": [{"hash": "ab" * 20, "quality": "1080p", "size": "1.4 GB",
                           "seeds": 12, "peers": 3}]}  # fmt: skip
    monkeypatch.setattr(addons, "_http", lambda url: other)
    found = addons.streams([films], "movie", "tt0012349")
    assert (found["sources"], found["problems"]) == ([], [])
    assert addons._stream(other["torrents"][0]) is None


def test_what_a_stream_says_its_picture_is() -> None:
    assert addons.quality_of("Torrentless", "Film 2160p HDR") == "4k"
    assert addons.quality_of("1080p WEB-DL") == "1080p"
    assert addons.quality_of("1080p TeleSync") == "cam"  # filmed off a screen, whatever its size
    assert addons.quality_of("HDCAM") == "cam"
    assert addons.quality_of("💾 859.37 MB") is None
    assert addons.quality_of(None, None) is None


def test_the_owners_list_starts_with_the_apps_own_and_is_kept(asked: list[str]) -> None:
    assert config.load_addons() is None
    first = addons.listed()
    assert [one["name"] for one in first] == [
        "Cinemeta", "YouTube", "Public Domain Movies", "Anime Kitsu"]  # fmt: skip
    before = len(asked)
    assert addons.listed() == first and len(asked) == before  # kept: not fetched again

    assert [one["id"] for one in addons.remove("com.linvo.cinemeta")] == [
        "com.linvo.stremiochannels", "org.stremio.pubdomainmovies",
        "community.anime.kitsu"]  # fmt: skip
    again = addons.add(f"stremio://{CINEMETA.removeprefix('https://')}/manifest.json")
    assert [one["name"] for one in again] == [
        "YouTube", "Public Domain Movies", "Anime Kitsu", "Cinemeta"]  # fmt: skip
    assert len(addons.add(f"{CINEMETA}/manifest.json")) == 4  # the same one isn't listed twice
    with pytest.raises(addons.AddonError):
        addons.named("gone")

    # Put in another order, and the order is kept.
    order = ["org.stremio.pubdomainmovies", "com.linvo.cinemeta", "com.linvo.stremiochannels",
             "community.anime.kitsu"]  # fmt: skip
    assert [one["id"] for one in addons.reorder(order)] == order
    assert [one["id"] for one in addons.listed()] == order
    for wrong in (order[:2], [*order, "another"], [order[0], order[0], order[1]]):
        with pytest.raises(addons.AddonError):
            addons.reorder(wrong)
    # One of the app's own that was removed is put back, after the others.
    addons.remove("com.linvo.cinemeta")
    assert [one["id"] for one in addons.restore()] == [order[0], order[2], order[3], order[1]]
    before = len(asked)
    assert len(addons.restore()) == 4 and len(asked) == before  # nothing missing: nothing asked

    # Details come from the first add-on in the list that has them for that id.
    assert addons.details("movie", "tt0012349")["name"] == "The Kid"
    with pytest.raises(addons.AddonError):
        addons.details("movie", "xx1")


def test_details_none_has_arent_details_that_couldnt_be_asked_for(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """2026-12-28, as the video apps: only when each add-on asked answered that it has none are
    TMDB's episodes shown as the series' own. One that didn't answer may well have it, and TMDB
    numbers some series otherwise."""
    says: dict[str, Any] = {}

    class Answer:
        def __init__(self, status: int, body: Any) -> None:
            self.status_code, self.body = status, body

        def json(self) -> Any:
            return self.body

    class Session:
        def get(self, url: str, **_: Any) -> Answer:
            return Answer(*says[url[8:].split(".")[0]])

    def made(name: str) -> dict[str, Any]:
        offers = {"name": "meta", "types": ["series"], "id_prefixes": ["tt"]}
        return {**streaming(name, f"https://{name.lower()}.invalid"), "resources": [offers]}

    monkeypatch.delenv(addons.REPLAY_ENV, raising=False)
    monkeypatch.setattr(addons, "_session", Session)
    monkeypatch.setattr(addons, "_slow_until", {})
    monkeypatch.setattr(addons, "kept_to", lambda _adult: [made("One"), made("Two")])

    def refused(
        one: tuple[int, Any], two: tuple[int, Any], item_id: str = "tt1"
    ) -> tuple[bool, str]:
        says.update(one=one, two=two)
        with pytest.raises(addons.AddonError) as told:
            addons.details("series", item_id)
        return told.value.has_none, told.value.message

    none = (True, "None of your add-ons has details for that.")
    assert refused((404, None), (200, {"meta": None})) == none
    assert refused((410, None), (200, {})) == none
    assert refused((404, None), (404, None), "other:1") == none  # not an id either of them knows
    # One of them down: its own trouble is told, whichever of the two it is.
    down = (False, "one.invalid answered with an error (HTTP 503).")
    assert refused((503, None), (404, None)) == down
    assert refused((404, None), (503, None)) == (False, down[1].replace("one", "two"))
    # And one that has it is enough.
    says.update(
        one=(503, None), two=(200, {"meta": {"id": "tt1", "type": "series", "name": "Made Up"}})
    )
    assert addons.details("series", "tt1")["name"] == "Made Up"

    # One with the series' name and no episode of it doesn't stand for the one that has them.
    def has(name: str, *episodes: int) -> tuple[int, Any]:
        videos = [{"id": f"tt1:1:{n}", "season": 1, "episode": n} for n in episodes]
        meta = {"id": "tt1", "type": "series", "name": name, "videos": videos}
        return 200, {"meta": meta}

    def read(one: tuple[int, Any], two: tuple[int, Any]) -> tuple[str, int, bool | None]:
        says.update(one=one, two=two)
        found = addons.details("series", "tt1")
        return found["name"], len(found["videos"]), found.get("episodes_unasked")

    assert read(has("Bare"), has("Full", 1, 2)) == ("Bare", 2, None)
    assert read(has("Full", 1, 2), (503, None)) == ("Full", 2, None)
    # None listed, and whether that's all there is to know.
    assert read(has("Bare"), has("Bare too")) == ("Bare", 0, False)
    assert read(has("Bare"), (404, None)) == ("Bare", 0, False)
    assert read((503, None), has("Bare")) == ("Bare", 0, True)
    assert read(has("Bare"), (503, None)) == ("Bare", 0, True)
    # One that has been gone for a week is asked, and holds nothing up when it doesn't answer.
    silent = addons.details("series", "tt1", gone=["org.two"])
    assert (silent["name"], silent["episodes_unasked"]) == ("Bare", False)
    says.update(one=(404, None))
    with pytest.raises(addons.AddonError) as told:
        addons.details("series", "tt1", gone=["org.two"])
    assert told.value.has_none
    says.update(two=has("Back", 1))
    assert addons.details("series", "tt1", gone=["org.two"])["name"] == "Back"


def test_one_add_on_set_up_two_ways_is_kept_as_two(monkeypatch: pytest.MonkeyPatch) -> None:
    # A made-up add-on that keeps its settings in its address: the same id and the same
    # name at every address, and each address answers in its own way.
    home = "https://addon.example"
    made = {"id": "org.example.films", "name": "Example", "version": "1.0.0",
            "resources": ["stream"], "types": ["movie"], "idPrefixes": ["tt"]}  # fmt: skip
    answers: dict[str, Any] = {
        f"{home}/size=1080p/manifest.json": made,
        f"{home}/size=720p/manifest.json": {**made, "version": "1.0.1"},
        f"{home}/size=480p/manifest.json": made,
        f"{home}/size=1080p/stream/movie/tt1.json": {
            "streams": [{"infoHash": "ab" * 20, "name": "1080p"}]},
        f"{home}/size=720p/stream/movie/tt1.json": {
            "streams": [{"infoHash": "cd" * 20, "name": "720p"}]},
        f"{home}/size=480p/stream/movie/tt1.json": {"streams": []},
    }  # fmt: skip

    def answer(url: str) -> Any:
        url = url.replace("ADDON.example", "addon.example")  # a name is found in any capitals
        if url not in answers:
            raise addons.AddonError(f"Not made up: {url}")
        return answers[url]

    monkeypatch.setattr(addons, "_http", answer)
    config.save_addons([], offered=list(addons.STARTING))  # an empty list of the owner's own

    first = addons.add(f"{home}/size=1080p/manifest.json")
    both = addons.add(f"{home}/size=720p/manifest.json")
    # Both are there: the second didn't take the first's place.
    assert [one["base"] for one in both] == [f"{home}/size=1080p", f"{home}/size=720p"]
    assert [one["name"] for one in both] == ["Example", "Example (2)"]
    one_id, two_id = (one["id"] for one in both)
    assert one_id == first[0]["id"] == "org.example.films"  # the first keeps the manifest's id
    assert two_id.startswith("org.example.films@") and two_id != one_id

    # Each is asked at its own address, and says which it is.
    found = addons.streams(both, "movie", "tt1")
    assert [(s["addon_id"], s["addon"], s["streams"][0]["quality"]) for s in found["sources"]] == [
        (one_id, "Example", "1080p"), (two_id, "Example (2)", "720p"),
    ]  # fmt: skip

    # The same address again is read afresh in its place: not a third, and what the list
    # knows it by doesn't change. However it's written.
    again = addons.add("stremio://ADDON.example/size=720p/manifest.json")
    assert [(one["id"], one["name"]) for one in again] == [
        (one_id, "Example"),
        (two_id, "Example (2)"),
    ]
    assert again[1]["version"] == "1.0.1"
    assert addons.add(f"{home}/size=1080p/manifest.json")[0]["id"] == one_id
    assert len(addons.listed()) == 2
    # A third is the third.
    third = addons.add(f"{home}/size=480p/manifest.json")
    assert [one["name"] for one in third] == ["Example", "Example (2)", "Example (3)"]
    assert len({one["id"] for one in third}) == 3

    # Each is its own to mark, move and remove.
    addons.mark_adult(two_id, True)
    assert [addons.is_adult(one) for one in addons.listed()] == [False, True, False]
    kept = addons.add(f"{home}/size=720p/manifest.json")  # read afresh, the mark stays its own
    assert [addons.is_adult(one) for one in kept] == [False, True, False]
    order = [third[2]["id"], two_id, one_id]
    assert [one["id"] for one in addons.reorder(order)] == order
    left = addons.remove(one_id)
    assert [one["name"] for one in left] == ["Example (3)", "Example (2)"]
    # Taken out and added again, the second has the id it had: it's made from its address.
    addons.remove(two_id)
    back = addons.add(f"{home}/size=1080p/manifest.json")  # the manifest's own id is free again…
    assert back[-1]["id"] == "org.example.films" and back[-1]["name"] == "Example"
    assert (
        addons.add(f"{home}/size=720p/manifest.json")[-1]["id"] == two_id
    )  # …and this one's is its own


def test_a_starting_add_on_that_cant_be_reached_is_tried_again_next_time(
    monkeypatch: pytest.MonkeyPatch, asked: list[str]
) -> None:
    monkeypatch.delitem(ANSWERS, f"{CHANNELS}/manifest.json")
    three = ["Cinemeta", "Public Domain Movies", "Anime Kitsu"]
    assert [one["name"] for one in addons.listed()] == three
    # What answered is kept (2026-12-24: nothing was, and every list and page read all four
    # again first), and the one that didn't is asked again a few minutes later, not each time.
    assert config.addons_offered() == [one for one in addons.STARTING if CHANNELS not in one]
    assert addons.unread() == ["channel"]  # so a page doesn't say nobody has its lists
    asked.clear()
    assert [one["name"] for one in addons.listed()] == three and asked == []
    monkeypatch.setitem(ANSWERS, f"{CHANNELS}/manifest.json", "channels-manifest.json")
    assert [one["name"] for one in addons.listed()] == three and asked == []
    # …unless the owner clicks Try Again.
    assert [one["name"] for one in addons.listed(again=True)] == [*three, "YouTube"]
    assert asked == [f"{CHANNELS}/manifest.json"]
    assert addons.unread() == []
    assert sorted(config.addons_offered() or []) == sorted(addons.STARTING)


def test_with_no_starting_add_on_answering_nothing_is_kept(
    monkeypatch: pytest.MonkeyPatch, asked: list[str]
) -> None:
    """The computer is offline: they're all asked again the next time, not minutes later."""
    answers = dict(ANSWERS)
    ANSWERS.clear()
    try:
        assert addons.listed() == [] and config.load_addons() is None
        assert addons.unread() == ["anime", "channel", "movie", "series"]
    finally:
        ANSWERS.update(answers)
    assert len(addons.listed()) == len(addons.STARTING)


def test_one_added_before_any_of_the_apps_own_was_read_doesnt_keep_them_out(
    monkeypatch: pytest.MonkeyPatch, asked: list[str], tmp_path: Path
) -> None:
    """A first start offline, then a plugin of the owner's added: the app's own three were taken
    as given already, and never came (2026-12-28)."""
    mine = tmp_path / "mine.json"
    manifest = {"id": "org.mine", "name": "Mine", "version": "1", "types": ["movie"],
                "resources": ["stream"], "catalogs": []}  # fmt: skip
    mine.write_text(json.dumps(manifest), encoding="utf-8")
    with monkeypatch.context() as offline:
        for address in addons.STARTING:
            offline.delitem(ANSWERS, address)
        offline.setitem(ANSWERS, "https://mine.invalid/manifest.json", str(mine))
        added = addons.add("https://mine.invalid/manifest.json")
        assert [one["name"] for one in added] == ["Mine"]
        assert addons.unread() == ["anime", "channel", "movie", "series"]
    assert [one["name"] for one in addons.listed(again=True)] == [
        "Mine", "Cinemeta", "YouTube", "Public Domain Movies", "Anime Kitsu",
    ]  # fmt: skip
    assert addons.unread() == []


def test_a_list_changed_while_one_couldnt_be_read_is_given_as_it_is_now(
    monkeypatch: pytest.MonkeyPatch, asked: list[str]
) -> None:
    """Try Again on one that isn't answering takes seconds: the owner took the others out
    meanwhile, and the answer brought them back on the page."""
    monkeypatch.delitem(ANSWERS, f"{CHANNELS}/manifest.json")
    addons.listed()
    real = addons._http

    def slowly(url: str) -> Any:
        if url.startswith(CHANNELS):
            for one in config.load_addons() or []:
                addons.remove(one["id"])
        return real(url)

    monkeypatch.setattr(addons, "_http", slowly)
    asked.clear()
    assert addons.listed(again=True) == []
    assert asked == [f"{CHANNELS}/manifest.json"]  # taking one out didn't wait for it too


def test_a_change_made_while_one_is_read_is_kept(
    monkeypatch: pytest.MonkeyPatch, asked: list[str]
) -> None:
    """Restore reads the add-ons it puts back, which can take seconds: one the owner removed
    meanwhile came back."""
    addons.listed()
    addons.remove("community.anime.kitsu")
    real = addons._http

    def slowly(url: str) -> Any:
        if url.startswith(KITSU):
            addons.remove("com.linvo.stremiochannels")  # on the app's page, meanwhile
        return real(url)

    monkeypatch.setattr(addons, "_http", slowly)
    names = [one["name"] for one in addons.restore()]
    assert names == ["Cinemeta", "Public Domain Movies", "Anime Kitsu"]
    assert [one["name"] for one in addons.listed()] == names


# ---- a list by two genres (2026-10-08; read side by side and at once since 2026-11-11) -------

# A made-up add-on whose list comes a few titles a page, by genre.
BY_GENRE: dict[str, Any] = {
    "name": "Films", "base": "https://example.invalid", "types": ["movie"],
    "resources": [{"name": "catalog", "types": ["movie"], "id_prefixes": []}],
    "catalogs": [{"type": "movie", "id": "top", "name": None, "extra": [
        {"name": "genre", "required": False, "options": ["Crime", "Documentary", "War"]},
        {"name": "skip", "required": False, "options": []}]}],
}  # fmt: skip


def film(number: int, *genres: str) -> dict[str, object]:
    return {"id": f"tt{number}", "name": f"Film {number}", "genres": list(genres)}


def page(genre: str, skip: int = 0) -> str:
    """The address of a page of one genre's list of the made-up add-on."""
    skipped = f"&skip={skip}" if skip else ""
    return f"https://example.invalid/catalog/movie/top/genre={genre}{skipped}.json"


@pytest.fixture
def pages(monkeypatch: pytest.MonkeyPatch) -> tuple[dict[str, Any], list[str]]:
    """Stand in for the network with made-up pages: (the answers by address, the addresses
    asked). Pages are asked several at once now, so what's asked is noted under a lock. A
    page that fails is asked again at once, not after half a second."""
    answers: dict[str, Any] = {}
    seen: list[str] = []
    noting = threading.Lock()

    def answer(url: str) -> Any:
        with noting:
            seen.append(url)
        if url not in answers:
            raise addons.AddonError(f"Not recorded: {url}")
        return answers[url]

    monkeypatch.setattr(addons, "_http", answer)
    monkeypatch.setattr(addons, "ALSO_RETRY_S", 0)
    return answers, seen


def test_a_list_by_two_genres_keeps_only_what_has_both(
    pages: tuple[dict[str, Any], list[str]],
) -> None:
    answers, seen = pages
    answers.update({
        # The Crime list has nothing with Documentary near its top; the Documentary list has.
        page("Crime"): {"metas": [film(7, "Crime"), film(8, "Crime", "Drama"), film(9, "Crime")]},
        page("Documentary"): {"metas": [
            film(1, "Documentary"), film(2, "Documentary", "Crime"), film(3, "Documentary")]},
        # In a genre's list counts as that genre, said or not (Cinemeta does this).
        page("Documentary", 3): {"metas": [
            film(4, "crime", "History"), film(5, "Documentary", "War")]},
        page("Documentary", 6): {"metas": []},
    })  # fmt: skip
    # Whichever genre is first: the Documentary list is the one with both near its top.
    for first, second in (("Crime", "Documentary"), ("Documentary", "Crime")):
        found = addons.catalog(BY_GENRE, "movie", "top", genre=first, also=[second])
        assert [item["id"] for item in found["items"]] == ["tt2"], first
        assert (found["more"], found["next_skip"]) == (True, 3)
        assert found["reading"] == {"genre": "Documentary", "step": 3}
        # The two first pages were asked at once, and nothing else.
        assert set(seen[-2:]) == {page("Crime"), page("Documentary")}
    seen.clear()
    after = addons.catalog(
        BY_GENRE, "movie", "top", genre="Crime", skip=3, also=["Documentary"],
        reading={"genre": "Documentary", "step": 3},
    )  # fmt: skip
    assert [item["id"] for item in after["items"]] == ["tt4"]
    assert after["more"] is False  # the list ended
    # Only the Documentary list, eight pages at once, three apart.
    assert set(seen) == {page("Documentary", n * 3) for n in range(1, 9)}

    # One genre, as before: one page, and where the next begins.
    plain = addons.catalog(BY_GENRE, "movie", "top", genre="Documentary")
    assert len(plain["items"]) == 3 and plain["next_skip"] == 3
    assert plain["reading"] is None
    # A second genre needs a first.
    with pytest.raises(addons.AddonError):
        addons.catalog(BY_GENRE, "movie", "top", also=["Crime"])


def test_two_genres_with_nothing_for_a_while_say_no_more_or_look_further(
    pages: tuple[dict[str, Any], list[str]],
) -> None:
    answers, seen = pages
    # Nothing with both in either list, for longer than one answer reads.
    for genre in ("Crime", "War"):
        for n in range(30):
            answers[page(genre, n * 3)] = {"metas": [film(n * 10 + k, genre) for k in (1, 2, 3)]}
    dry = addons.catalog(BY_GENRE, "movie", "top", genre="Crime", also=["War"])
    assert dry["items"] == []
    assert dry["more"] is True  # nothing for a while: there may be further down
    # Eight pages of each list, side by side; still neither chosen.
    assert len(seen) == 16
    assert dry["next_skip"] == 24
    assert dry["reading"] == {"genre": None, "step": 3}
    # Looked further: from where both got to, both again.
    seen.clear()
    further = addons.catalog(
        BY_GENRE, "movie", "top", genre="Crime", skip=dry["next_skip"], also=["War"],
        reading=dry["reading"],
    )  # fmt: skip
    assert len(seen) == 16
    assert page("War", 24) in seen and page("Crime", 45) in seen
    assert further["next_skip"] == 48

    # Both lists at their end with nothing: no more, so it's said there's none. (The engine
    # doesn't believe an add-on's "no more" on a page with something on it, 2026-11-09: the
    # War list's end is the empty page after it.)
    answers.clear()
    answers.update({
        page("Crime"): {"metas": [film(1, "Crime")]},
        page("War"): {"metas": [film(2, "War")], "hasMore": False},
        page("Crime", 1): {"metas": []},
        page("War", 1): {"metas": []},
    })  # fmt: skip
    none = addons.catalog(BY_GENRE, "movie", "top", genre="Crime", also=["War"])
    assert none["items"] == []
    assert none["more"] is False


def test_two_genres_keep_what_was_found_when_a_page_fails(
    pages: tuple[dict[str, Any], list[str]],
) -> None:
    answers, seen = pages
    answers.update({
        page("Crime"): {"metas": [film(1, "Crime"), film(2, "Crime")]},
        page("War"): {"metas": [film(3, "War"), film(4, "War")]},
    })  # fmt: skip
    for n in (2, 4, 8):
        answers[page("Crime", n)] = {"metas": [film(10 + n, "Crime"), film(11 + n, "Crime")]}
    answers[page("Crime", 4)] = {"metas": [film(20, "Crime", "War"), film(21, "Crime")]}
    # Crime's page at 6 can't be had (twice): what came before it is kept, and the next
    # answer begins there.
    first = addons.catalog(BY_GENRE, "movie", "top", genre="Crime", also=["War"])
    assert [item["id"] for item in first["items"]] == ["tt20"]
    assert (first["more"], first["next_skip"]) == (True, 6)
    assert first["reading"]["genre"] == "Crime"
    assert seen.count(page("Crime", 6)) == 2  # asked a second time

    # Nothing found, and a page failed: that's said, not "nothing with both".
    with pytest.raises(addons.AddonError, match="Not recorded"):
        addons.catalog(
            BY_GENRE, "movie", "top", genre="Crime", skip=6, also=["War"],
            reading={"genre": "Crime", "step": 2},
        )  # fmt: skip


# ---- a search of every add-on (the owner, 2026-10-13) ---------------------------------------


def searchable(name: str, base: str, *, pages: bool = False) -> dict[str, Any]:
    extra = [{"name": "search", "required": False, "options": []}]
    if pages:
        extra.append({"name": "skip", "required": False, "options": []})
    return {
        "id": f"org.{name.lower()}", "name": name, "base": base, "types": ["movie"],
        "resources": [{"name": "catalog", "types": ["movie"], "id_prefixes": []}],
        "catalogs": [
            # A list that must be asked by genre can't be searched, and isn't asked.
            {"type": "movie", "id": "year", "name": None,
             "extra": [{"name": "genre", "required": True, "options": []}]},
            {"type": "movie", "id": "top", "name": None, "extra": extra},
        ],
    }  # fmt: skip


def titles(*named: tuple[str, str]) -> dict[str, Any]:
    return {"metas": [{"id": i, "type": "movie", "name": name} for i, name in named]}


def test_a_search_asks_every_add_on_and_puts_the_answers_together(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    seen: list[str] = []
    answers = {
        "https://one.invalid/catalog/movie/top/search=avengers.json": titles(
            ("tt1", "The Avengers"), ("tt2", "Avengers: Endgame"), ("tt9", "Thunderbolts*")
        ),
        # Asked again more widely: a title there was no room for, and ones unlike it.
        "https://one.invalid/catalog/movie/top/search=the%20avengers.json": titles(
            ("tt1", "The Avengers"), ("tt3", "Ultimate Avengers"), ("tt8", "The Avenger")
        ),
        "https://two.invalid/catalog/movie/top/search=avengers.json": titles(
            ("tt2", "Avengers: Endgame"), ("tt4", "Next Avengers")
        ),
        "https://two.invalid/catalog/movie/top/search=the%20avengers.json": titles(),
    }

    def http(url: str) -> Any:
        seen.append(url)
        if url not in answers:
            raise addons.AddonError("It didn't answer.")
        return answers[url]

    monkeypatch.setattr(addons, "_http", http)
    owned = [searchable("One", "https://one.invalid"), searchable("Two", "https://two.invalid"),
             searchable("Three", "https://three.invalid")]  # fmt: skip
    found = addons.search(owned, "movie", "  avengers ")
    # Each title once, in the add-ons' order; what an add-on's own answer holds is kept
    # as it is (it knows why), and of the wider asking only titles with the word in.
    assert [(item["id"], item["name"]) for item in found["items"]] == [
        ("tt1", "The Avengers"), ("tt2", "Avengers: Endgame"), ("tt9", "Thunderbolts*"),
        ("tt3", "Ultimate Avengers"), ("tt4", "Next Avengers"),
    ]  # fmt: skip
    # One that failed is named, and the others still answered.
    assert found["problems"] == [{"addon": "Three", "message": "It didn't answer."}]
    assert not any("/year" in url for url in seen)
    with pytest.raises(addons.AddonError):
        addons.search(owned, "movie", "   ")
    # Nothing that offers this kind: nothing is asked, and nothing is found.
    seen.clear()
    assert addons.search(owned, "series", "avengers") == {
        "items": [], "problems": [], "asked": [],
    }  # fmt: skip
    assert seen == []


def test_a_searchs_pages_are_read_until_nothing_new_comes(monkeypatch: pytest.MonkeyPatch) -> None:
    seen: list[str] = []

    def http(url: str) -> Any:
        seen.append(url.rsplit("/", 1)[1])
        if "skip=" in url:  # this add-on takes no notice of skip: the same again
            return {**titles(("tt1", "Avengers One"), ("tt2", "Avengers Two")), "hasMore": True}
        if "the%20" in url:
            return titles()
        return {**titles(("tt1", "Avengers One"), ("tt2", "Avengers Two")), "hasMore": True}

    monkeypatch.setattr(addons, "_http", http)
    found = addons.search(
        [searchable("One", "https://one.invalid", pages=True)], "movie", "avengers"
    )
    assert [item["id"] for item in found["items"]] == ["tt1", "tt2"]
    # The second page brought nothing new, so there was no third.
    assert seen == [
        "search=avengers.json",
        "search=avengers&skip=2.json",
        "search=the%20avengers.json",
    ]
    # A search that starts with "the" isn't asked a second way.
    seen.clear()
    addons.search([searchable("One", "https://one.invalid")], "movie", "The Avengers")
    assert seen == ["search=The%20Avengers.json"]


def streaming(name: str, base: str) -> dict[str, Any]:
    return {"id": f"org.{name.lower()}", "name": name, "base": base, "types": ["movie"],
            "resources": [{"name": "stream", "types": ["movie"], "id_prefixes": ["tt"]}],
            "catalogs": []}  # fmt: skip


def test_every_add_on_is_asked_at_once_and_answers_in_the_owners_order(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """2026-12-23: the add-ons were asked one after another, so a film's ways to play waited
    for every add-on's time added up, eight seconds more for each one that was down. Now
    they're asked at once: the wait is the slowest one's, and the ways are in the owner's
    order however they arrive, one that fails still named."""
    together, most = [0], [0]
    lock = threading.Lock()

    def http(url: str) -> Any:
        with lock:
            together[0] += 1
            most[0] = max(most[0], together[0])
        try:
            # The first in the owner's list answers last.
            time.sleep({"one": 1.0, "two": 0.6, "three": 0.3, "four": 0.8}[url[8:].split(".")[0]])
            if url.startswith("https://three."):
                raise addons.AddonError("three.invalid couldn't be reached.")
            return {"streams": [{"url": f"{url[:20]}/film.mp4", "name": "1080p"}]}
        finally:
            with lock:
                together[0] -= 1

    monkeypatch.setattr(addons, "_http", http)
    mine = [streaming(name, f"https://{name.lower()}.invalid")
            for name in ("One", "Two", "Three", "Four")]  # fmt: skip
    began = time.monotonic()
    found = addons.streams(mine, "movie", "tt0012349")
    took = time.monotonic() - began
    assert [source["addon"] for source in found["sources"]] == ["One", "Two", "Four"]
    assert found["problems"] == [
        {"addon": "Three", "message": "three.invalid couldn't be reached."}
    ]
    assert most[0] == 4 and took < 1.8, took  # one after another: 2.7 s


def test_an_answer_says_who_was_asked_and_who_answered(monkeypatch: pytest.MonkeyPatch) -> None:
    """2026-12-25: for the app to name an add-on that has gone quiet. One that hasn't what was
    asked for, and says so with an HTTP 404, has answered; one that's down hasn't."""
    import requests

    class Answer:
        def __init__(self, status: int, body: Any = None) -> None:
            self.status_code, self.body = status, body

        def json(self) -> Any:
            if self.body is None:
                raise ValueError("not JSON")
            return self.body

    class Session:
        def get(self, url: str, **_: Any) -> Answer:
            host = url[8:].split(".")[0]
            if host == "down":
                raise requests.exceptions.ConnectionError()
            if host == "slow":
                raise requests.exceptions.ReadTimeout()
            if host == "hasnt":
                return Answer(404)
            if host == "broken":
                return Answer(503)
            if host == "parked":
                return Answer(200)  # a web page, not an answer
            return Answer(200, {"streams": [], "metas": []})

    monkeypatch.delenv(addons.REPLAY_ENV, raising=False)
    monkeypatch.setattr(addons, "_session", Session)
    monkeypatch.setattr(addons, "_slow_until", {})
    names = ("Fine", "Hasnt", "Down", "Slow", "Broken", "Parked")
    heard = {"org.fine": True, "org.hasnt": True, "org.down": False, "org.slow": False,
             "org.broken": False, "org.parked": False}  # fmt: skip
    mine = [streaming(name, f"https://{name.lower()}.invalid") for name in names]
    found = addons.streams(mine, "movie", "tt0012349")
    asked = found["asked"]
    assert {one["addon_id"]: one["answered"] for one in asked} == heard
    # The one that answered that it has none isn't one that failed: there's nothing to try again.
    assert [one["addon"] for one in found["problems"]] == ["Down", "Slow", "Broken", "Parked"]
    owned = [searchable(name, f"https://{name.lower()}.invalid") for name in names]
    addons._slow_until.clear()  # (the slow one is asked in full, as the first time)
    looked = addons.search(owned, "movie", "avengers")
    asked = looked["asked"]
    assert [one["answered"] for one in asked] == list(heard.values())
    assert [one["addon"] for one in looked["problems"]] == ["Down", "Slow", "Broken", "Parked"]
    assert [one["addon_id"] for one in asked] == [addon["id"] for addon in owned]
    # Given only the short time and late again, it's neither: it wasn't given its time to answer.
    # One that couldn't be reached at all still hasn't answered.
    addons._slow_until["down.invalid"] = addons._slow_until["slow.invalid"]
    heard.pop("org.slow")
    for again in (addons.streams(mine, "movie", "tt1"), addons.search(owned, "movie", "avengers")):
        assert {one["addon_id"]: one["answered"] for one in again["asked"]} == heard
        assert "Slow" in [one["addon"] for one in again["problems"]]  # the page still says so
    # Try Again pressed (`addon.streams`'s `again`): given its whole time, it's asked in full.
    addons.ask_in_full()
    asked = addons.streams(mine, "movie", "tt1")["asked"]
    assert {"addon_id": "org.slow", "answered": False} in asked


def test_each_add_ons_ways_to_play_are_heard_as_they_come(monkeypatch: pytest.MonkeyPatch) -> None:
    """2026-12-24: a film's ways to play as each add-on answers, enough of each to put it where
    the whole answer will have it."""

    def http(url: str) -> Any:
        host = url[8:].split(".")[0]
        time.sleep({"one": 0.6, "two": 0.0, "three": 0.3, "four": 0.15}[host])
        if host == "three":
            raise addons.AddonError("three.invalid took too long to answer.")
        if host == "four":
            return {"streams": []}
        return {"streams": [{"url": f"{url[:20]}/film.mp4", "name": "1080p"}]}

    monkeypatch.setattr(addons, "_http", http)
    mine = [streaming(name, f"https://{name.lower()}.invalid")
            for name in ("One", "Two", "Three", "Four")]  # fmt: skip
    asked_first = {**mine[0], "resources": []}  # one that has no ways to play isn't counted
    heard: list[dict[str, Any]] = []
    whole = addons.streams([asked_first, *mine], "movie", "tt0012349", heard.append)
    assert [(one["place"], one["of"]) for one in heard] == [(1, 4), (3, 4), (2, 4), (0, 4)]
    in_order = sorted(heard, key=lambda one: one["place"])
    assert [one["source"] for one in in_order if one["source"]] == whole["sources"]
    assert [one["problem"] for one in in_order if one["problem"]] == whole["problems"]
    assert in_order[3]["source"] is None and in_order[3]["problem"] is None  # it has nothing
    # And the answer is what it is when nobody listens.
    assert addons.streams([asked_first, *mine], "movie", "tt0012349") == whole


def test_an_add_on_that_took_too_long_is_given_less_time_for_a_while(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    import requests

    class Session:
        def __init__(self) -> None:
            self.given: list[tuple[str, float]] = []
            self.down = True

        def get(self, url: str, *, timeout: float, headers: dict[str, str]) -> Any:
            self.given.append((url[8:].split(".")[0], timeout))
            if self.down and url.startswith("https://down."):
                raise requests.exceptions.ReadTimeout
            return SimpleNamespace(status_code=200, json=lambda: {})

    session, clock = Session(), [1000.0]
    monkeypatch.delenv(addons.REPLAY_ENV, raising=False)  # (nothing is reached: the stand-in)
    monkeypatch.setattr(addons, "_session", lambda: session)
    monkeypatch.setattr(addons, "_slow_until", {})
    monkeypatch.setattr(addons, "time", SimpleNamespace(monotonic=lambda: clock[0]))

    def ask(host: str) -> None:
        with suppress(addons.AddonError):
            addons._http(f"https://{host}.invalid/stream/movie/tt1.json")

    for host in ("down", "fine", "down", "fine"):
        ask(host)
    assert session.given == [("down", 8), ("fine", 8), ("down", 2), ("fine", 8)]
    # Asked in full again once the few minutes are over, however often it was asked meanwhile.
    session.given.clear()
    clock[0] += addons.SLOW_FOR_S - 1
    ask("down")
    clock[0] += 2
    ask("down")
    assert session.given == [("down", 2), ("down", 8)]
    # One that answers is believed at once.
    session.down = False
    ask("down")
    ask("down")
    assert session.given[2:] == [("down", 2), ("down", 8)]


def test_a_rating_that_isnt_a_number_is_no_rating() -> None:
    for wrong in ("NaN", float("nan"), "inf", float("-inf"), "N/A", "", None, [], "7,1"):
        assert addons._rating(wrong) is None
    assert addons._rating("7.1") == 7.1


def test_a_search_asks_every_add_on_at_once(monkeypatch: pytest.MonkeyPatch) -> None:
    """The same for a search, each add-on's own pages still one after another."""
    asked: list[str] = []

    def http(url: str) -> Any:
        asked.append(url)
        host = url[8:].split(".")[0]
        time.sleep({"one": 0.6, "two": 0.3, "three": 0.5}[host])
        if host == "three":
            raise addons.AddonError("It didn't answer.")
        if "the%20" in url:
            return titles((f"{host}-wide", "The Avengers Again"), (f"{host}-x", "Other"))
        return titles((f"{host}-1", "Avengers"), ("shared", "Avengers: Shared"))

    monkeypatch.setattr(addons, "_http", http)
    owned = [
        searchable(name, f"https://{name.lower()}.invalid") for name in ("One", "Two", "Three")
    ]
    began = time.monotonic()
    found = addons.search(owned, "movie", "avengers")
    took = time.monotonic() - began
    assert [item["id"] for item in found["items"]] == [
        "one-1", "shared", "one-wide", "two-1", "two-wide",
    ]  # fmt: skip
    assert found["problems"] == [{"addon": "Three", "message": "It didn't answer."}]
    assert len(asked) == 5 and took < 1.8, took  # one after another: 2.3 s


def test_a_slow_search_is_asked_nothing_more_after_a_while(monkeypatch: pytest.MonkeyPatch) -> None:
    """2026-12-30: an add-on that takes seven seconds for each of its answers held a search up for
    half a minute, page after page and then the wider question. What it gave counts, and the slow
    one hasn't failed."""
    clock = [100.0]
    asked: list[str] = []

    def http(url: str) -> Any:
        asked.append(url)
        clock[0] += 7.0
        return titles(*((f"tt{len(asked)}{n}", f"Avengers {len(asked)}{n}") for n in range(100)))

    monkeypatch.setattr(addons, "_http", http)
    monkeypatch.setattr(addons, "time", SimpleNamespace(monotonic=lambda: clock[0]))
    slow = searchable("Slow", "https://slow.invalid", pages=True)
    found = addons.search([slow], "movie", "avengers")
    assert len(asked) == 2 and not any("the%20" in url for url in asked), asked
    assert len(found["items"]) == 200 and found["problems"] == []
    # A quick one is asked everything, as ever.
    asked.clear()
    monkeypatch.setattr(addons, "time", SimpleNamespace(monotonic=lambda: 100.0))
    addons.search([slow], "movie", "avengers")
    assert len(asked) == addons.SEARCH_PAGES + 1 and "the%20" in asked[-1]


def test_an_add_on_that_must_be_set_up_first_says_so(monkeypatch: pytest.MonkeyPatch) -> None:
    """2026-12-30: it was added as if it were ready, and nothing ever said why it had nothing."""
    manifest = {
        "id": "org.test.setup", "name": "Setup", "version": "1.0.0", "types": ["movie"],
        "resources": ["stream"], "catalogs": [], "behaviorHints": {"configurationRequired": True},
    }  # fmt: skip
    monkeypatch.setattr(addons, "_http", lambda url: manifest)
    monkeypatch.setattr(addons, "_starting", lambda due: {})
    before = addons.listed()
    with pytest.raises(addons.AddonError) as said:
        addons.add("stremio://setup.invalid/manifest.json")
    assert said.value.message == (
        "Setup has to be set up on its own page first. Open https://setup.invalid/configure "
        "in a browser, then paste the address it gives you here."
    )
    assert addons.listed() == before
    # Set up: what was chosen is in its address, whatever its manifest still says.
    added = addons.add("https://setup.invalid/quality=1080p/manifest.json")
    assert [one["name"] for one in added][-1] == "Setup"
    assert addons.add("https://setup.invalid/manifest.json?quality=720p")
    # One that only can be set up is ready as it is.
    manifest["behaviorHints"] = {"configurable": True, "configurationRequired": False}
    assert addons.add("https://setup.invalid/manifest.json")


# ---- anime (the owner, 2026-10-08) ---------------------------------------------------------


def test_anime_lists_and_details(asked: list[str]) -> None:
    kitsu = addons.named("community.anime.kitsu")
    lists = [c for c in kitsu["catalogs"] if c["type"] == "anime"]
    assert "kitsu-anime-popular" in [c["id"] for c in lists]
    # Its lists are by genre, without the adults-only ones (this is a family's app).
    genres = {g for c in lists for e in c["extra"] if e["name"] == "genre" for g in e["options"]}
    assert {"Action", "Comedy", "Drama"} <= genres
    assert not {g.lower() for g in genres} & addons.ADULT_GENRES
    # Nothing to play comes from it: lists and details only.
    assert not addons.supports(kitsu, "stream", "series", "kitsu:1")

    found = addons.catalog(kitsu, "anime", "kitsu-anime-popular")
    assert len(found["items"]) == 3
    first = found["items"][0]
    assert first["id"].startswith("kitsu:") and first["type"] == "series" and first["name"]
    # What's in the list is a series like any other: its details, with episodes, come
    # from this add-on (the film-details one doesn't know these ids).
    about = addons.details("series", "kitsu:1")
    assert about["name"] == "Cowboy Bebop"
    assert [(v["season"], v["episode"]) for v in about["videos"]] == [(1, 1), (1, 2)]


def test_a_list_kept_before_gets_the_new_starting_add_on_once(asked: list[str]) -> None:
    # A list from before Anime Kitsu was one of the app's own, with one of the first
    # three taken out by the owner.
    kept = [addons.load(f"{CHANNELS}/manifest.json"), addons.load(f"{FILMS}/manifest.json")]
    config.save_addons(kept)
    assert config.addons_offered() is None
    names = [one["name"] for one in addons.listed()]
    assert names == ["YouTube", "Public Domain Movies", "Anime Kitsu"]  # Cinemeta stays out
    assert config.addons_offered() == list(addons.STARTING)
    before = len(asked)
    assert [one["name"] for one in addons.listed()] == names and len(asked) == before
    # Taken out by the owner, it isn't put back by itself; other changes keep the note.
    addons.remove("community.anime.kitsu")
    addons.reorder(["org.stremio.pubdomainmovies", "com.linvo.stremiochannels"])
    assert [one["name"] for one in addons.listed()] == ["Public Domain Movies", "YouTube"]
    assert config.addons_offered() == list(addons.STARTING)


def test_a_new_starting_add_on_that_cant_be_reached_is_tried_next_time(
    monkeypatch: pytest.MonkeyPatch, asked: list[str]
) -> None:
    config.save_addons([addons.load(f"{CINEMETA}/manifest.json")])
    answer = ANSWERS[f"{KITSU}/manifest.json"]
    monkeypatch.delitem(ANSWERS, f"{KITSU}/manifest.json")
    assert [one["name"] for one in addons.listed()] == ["Cinemeta"]
    assert config.addons_offered() is None  # not given one yet
    assert addons.unread() == ["anime"]  # the first three, one taken out, had been
    asked.clear()
    assert [one["name"] for one in addons.listed()] == ["Cinemeta"] and asked == []
    monkeypatch.setitem(ANSWERS, f"{KITSU}/manifest.json", answer)
    monkeypatch.setattr(addons, "STARTING_AGAIN_S", 0.0)
    assert [one["name"] for one in addons.listed()] == ["Cinemeta", "Anime Kitsu"]


# ---- each read again once a week (2026-12-30) ------------------------------------------------


def by_year(*years: str, **more: Any) -> dict[str, Any]:
    """A made-up add-on with a list by year, the newest first."""
    return {
        "id": "invalid.example.years", "name": "Years", "version": "1.0.0",
        "resources": ["catalog"], "types": ["movie"],
        "catalogs": [{"type": "movie", "id": "year", "name": "New",
                      "extra": [{"name": "genre", "options": list(years), "isRequired": True}]}],
        **more,
    }  # fmt: skip


def test_a_new_year_in_a_plugins_list_is_seen(monkeypatch: pytest.MonkeyPatch) -> None:
    """What an add-on has was read when it was added and never again: in January, New was 2026's."""
    years, other = "https://years.example.invalid", "https://other.example.invalid"
    says: dict[str, Any] = {
        f"{years}/manifest.json": by_year("2026", "2025"),
        f"{other}/manifest.json": by_year("2026", id="invalid.example.other", name="Other"),
    }

    def answer(url: str) -> Any:
        if says.get(url) is None:
            raise addons.AddonError("Couldn't be reached.")
        return says[url]

    monkeypatch.setattr(addons, "_http", answer)
    config.save_addons([], offered=list(addons.STARTING))
    addons.add(f"{years}/manifest.json")
    addons.add(f"{other}/manifest.json")
    addons.mark_adult("invalid.example.years", True)

    def genres() -> dict[str, list[str]]:
        return {
            one["id"]: next(
                e["options"] for e in one["catalogs"][0]["extra"] if e["name"] == "genre"
            )
            for one in addons.listed()
        }

    # The new year comes to one, with a new id and name of its own too; the other can't be reached.
    says[f"{years}/manifest.json"] = by_year(
        "2027", "2026", id="invalid.example.renamed", name="By Year"
    )
    says[f"{other}/manifest.json"] = None
    given, answered = addons.read_again()
    assert answered == 1 and given == addons.listed()
    # In its place, by the id the list knows it by, and still for adults only by the owner's mark.
    assert genres() == {
        "invalid.example.years": ["2027", "2026"],
        "invalid.example.other": ["2026"],
    }
    assert [one["name"] for one in given] == ["By Year", "Other"]
    assert [addons.is_adult(one) for one in given] == [True, False]
    # A child's profile isn't given that one, and it's read again all the same.
    says[f"{years}/manifest.json"] = by_year("2028")
    monkeypatch.setattr(addons, "_for_child", True)
    given, answered = addons.read_again()
    assert [one["id"] for one in given] == ["invalid.example.other"] and answered == 1
    monkeypatch.setattr(addons, "_for_child", False)
    assert genres()["invalid.example.years"] == ["2028"]
    # None reached: nothing changes, and nobody answered.
    says.clear()
    assert addons.read_again() == (addons.listed(), 0)


def test_not_adults_only_is_kept_when_its_read_again(monkeypatch: pytest.MonkeyPatch) -> None:
    """The weekly reading took the plugin's own word again: gone from every page, nothing said."""
    films = "https://years.example.invalid/manifest.json"
    monkeypatch.setattr(addons, "_http", lambda url: by_year("2026", behaviorHints={"adult": True}))
    config.save_addons([], offered=list(addons.STARTING))
    addons.add(films)
    assert addons.is_adult(addons.listed()[0])  # by its own word
    addons.mark_adult("invalid.example.years", False)
    for read in (addons.read_again, addons.read_again, lambda: addons.add(films)):
        read()
        assert not addons.is_adult(addons.listed()[0])
    # Marked again it's for adults only, and one taken out and added again is by its own word.
    addons.mark_adult("invalid.example.years", True)
    addons.read_again()
    assert addons.is_adult(addons.listed()[0])
    addons.mark_adult("invalid.example.years", False)
    addons.remove("invalid.example.years")
    addons.add(films)
    assert addons.is_adult(addons.listed()[0])


def test_one_taken_out_while_theyre_read_again_stays_out(monkeypatch: pytest.MonkeyPatch) -> None:
    years, other = "https://years.example.invalid", "https://other.example.invalid"

    def answer(url: str) -> Any:
        if reading and url.startswith(other):
            config.save_addons([one for one in kept if one["id"] != "invalid.example.years"])
        named = {} if url.startswith(years) else {"id": "invalid.example.other", "name": "Other"}
        return by_year("2027" if reading else "2026", **named)

    reading = False
    monkeypatch.setattr(addons, "_http", answer)
    monkeypatch.setattr(addons, "ADDONS_AT_ONCE", 1)
    config.save_addons([], offered=list(addons.STARTING))
    addons.add(f"{years}/manifest.json")
    kept = addons.add(f"{other}/manifest.json")
    reading = True
    given, _ = addons.read_again()
    assert [one["id"] for one in given] == ["invalid.example.other"] and given == addons.listed()
    assert "2027" in str(given)


# ---- add-ons for adults only (the owner, 2026-10-08) ---------------------------------------

GROWN = "https://adults.example.invalid/x"


def grown_manifest(**more: Any) -> dict[str, Any]:
    """A made-up add-on that says it's for adults only. No real one is tested against."""
    return {
        "id": "invalid.example.grown", "name": "Grown-ups", "version": "1.0.0",
        "resources": ["catalog", "meta", "stream"], "types": ["movie"],
        "catalogs": [{"type": "movie", "id": "new", "name": "New",
                      "extra": [{"name": "genre", "options": ["Ecchi", "Other"]}]}],
        "behaviorHints": {"adult": True}, **more,
    }  # fmt: skip


@pytest.fixture
def grown(asked: list[str], monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> list[str]:
    path = tmp_path / "grown-manifest.json"
    path.write_text(json.dumps(grown_manifest()), encoding="utf-8")
    monkeypatch.setitem(ANSWERS, f"{GROWN}/manifest.json", str(path))
    return asked


def test_an_adults_only_add_on_says_so_and_keeps_its_own_genres(grown: list[str]) -> None:
    added = addons.add(f"{GROWN}/manifest.json")[-1]
    assert added["adult"] is True
    # Its lists are its own business: the genres taken off other add-ons' lists stay.
    assert added["catalogs"][0]["extra"][0]["options"] == ["Ecchi", "Other"]
    # The app's own aren't, and nor is an add-on kept before the flag existed.
    assert [one["adult"] for one in addons.listed()[:4]] == [False] * 4
    assert addons.is_adult({"id": "old"}) is False


def test_a_childs_profile_never_sees_an_adults_only_add_on(grown: list[str]) -> None:
    addons.add(f"{GROWN}/manifest.json")
    addons.set_for_child(True)
    names = [one["name"] for one in addons.listed()]
    assert "Grown-ups" not in names and len(names) == 4
    # Nothing can be asked of it there: it isn't in the list at all.
    with pytest.raises(addons.AddonError):
        addons.named("invalid.example.grown")
    assert all(
        s["addon"] != "Grown-ups" for s in addons.streams(addons.listed(), "movie", "x1")["sources"]
    )
    # Nor added, nor its mark changed.
    with pytest.raises(addons.AddonError, match="adults only"):
        addons.add(f"{GROWN}/manifest.json")
    with pytest.raises(addons.AddonError):
        addons.mark_adult("com.linvo.cinemeta", True)

    # Changes made in the child's profile leave it where it was, unseen.
    addons.remove("invalid.example.grown")  # can't be seen, so can't be removed
    order = [one["id"] for one in addons.listed()][::-1]
    assert [one["id"] for one in addons.reorder(order)] == order
    addons.remove("com.linvo.cinemeta")
    assert len(addons.restore()) == 4
    addons.set_for_child(False)
    assert [one["id"] for one in addons.listed()][:3] == order[:3]
    assert "invalid.example.grown" in [one["id"] for one in addons.listed()]


def test_the_owner_can_mark_an_add_on_as_adults_only(grown: list[str]) -> None:
    marked = addons.mark_adult("org.stremio.pubdomainmovies", True)
    assert [one["adult"] for one in marked] == [False, False, True, False]
    # Read afresh, it keeps the owner's mark, though it doesn't say so itself.
    again = addons.add(f"{FILMS}/manifest.json")
    assert next(o for o in again if o["id"] == "org.stremio.pubdomainmovies")["adult"] is True
    assert not any(o["adult"] for o in addons.mark_adult("org.stremio.pubdomainmovies", False))
    with pytest.raises(addons.AddonError):
        addons.mark_adult("gone", True)


def test_each_side_of_the_fence_answers_only_its_own_pages(
    grown: list[str], monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    addons.add(f"{GROWN}/manifest.json")
    for name, answer in (
        ("stream/movie/tt0012349.json", {"streams": [{"url": "https://adults.example.invalid/v.mp4"}]}),
        ("meta/movie/tt0012349.json",
         {"meta": {"id": "tt0012349", "type": "movie", "name": "Not The Kid"}}),
    ):  # fmt: skip
        path = tmp_path / name.replace("/", "-")
        path.write_text(json.dumps(answer), encoding="utf-8")
        monkeypatch.setitem(ANSWERS, f"{GROWN}/{name}", str(path))
    # An ordinary film's page: never anything from the add-on for adults, though it
    # says it has ways to play that film.
    usual = addons.streams(addons.kept_to(False), "movie", "tt0012349")
    assert [s["addon"] for s in usual["sources"]] == ["Public Domain Movies"]
    assert addons.details("movie", "tt0012349")["name"] == "The Kid"
    # The Finder for adults: only from it.
    theirs = addons.streams(addons.kept_to(True), "movie", "tt0012349")
    assert [s["addon"] for s in theirs["sources"]] == ["Grown-ups"]
    assert addons.details("movie", "tt0012349", adult=True)["name"] == "Not The Kid"
    # An add-on named from the wrong side isn't asked.
    with pytest.raises(addons.AddonError):
        addons.details("movie", "tt0012349", "invalid.example.grown")
    with pytest.raises(addons.AddonError):
        addons.details("movie", "tt0012349", "com.linvo.cinemeta", adult=True)
    # In a child's profile that side is empty.
    addons.set_for_child(True)
    assert addons.kept_to(True) == []
