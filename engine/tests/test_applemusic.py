"""applemusic: a public Apple Music playlist or album, read by its link (2026-12-23).

Apple is never reached: `applemusic._http` is stood in for by two pages recorded from
music.apple.com on 2026-12-23 (`fixtures/applemusic/`), cut down to the data the page
carries for its own player: "Today's Hits" (the first 4 of its 50 songs) and Adele's
album "25" (all 11).
"""

from __future__ import annotations

from pathlib import Path

import pytest
from test_rpc import Capture, code, opened, out, result, root, server  # noqa: F401  (fixtures)

from musicorg import applemusic, imports, rpc
from musicorg.errors import ReplayMissError

FIXTURES = Path(__file__).parent / "fixtures" / "applemusic"
PLAYLIST = "https://music.apple.com/au/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb"
ALBUM = "https://music.apple.com/us/album/25/1544494115"


def page(name: str) -> str:
    return (FIXTURES / name).read_text(encoding="utf-8")


@pytest.fixture
def pages(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """Answers `applemusic._http` from the recordings; anything else is a 404."""
    asked: list[str] = []
    known = {
        "/au/playlist/pl.f4d106fed2bd41149aaacabb233eb5eb": page("playlist-todays-hits.html"),
        "/us/album/1544494115": page("album-25.html"),
    }

    def answer(url: str) -> str | None:
        asked.append(url)
        assert url.startswith(applemusic.SITE)
        return known.get(url.removeprefix(applemusic.SITE))

    monkeypatch.setattr(applemusic, "_http", answer)
    return asked


@pytest.mark.parametrize(
    ("link", "found"),
    [
        (PLAYLIST, ("au", "playlist", "pl.f4d106fed2bd41149aaacabb233eb5eb")),
        (ALBUM, ("us", "album", "1544494115")),
        ("music.apple.com/gb/album/1544494115?i=1544494116", ("gb", "album", "1544494115")),
        ("https://music.apple.com/album/25/id1544494115", ("us", "album", "1544494115")),
        ("https://itunes.apple.com/au/album/id1544494115", ("au", "album", "1544494115")),
        ("https://geo.music.apple.com/US/playlist/pl.u-abc123", ("us", "playlist", "pl.u-abc123")),
    ],
)
def test_a_links_playlist_or_album(link: str, found: tuple[str, str, str]) -> None:
    assert applemusic.parse_link(link) == found


@pytest.mark.parametrize(
    ("link", "says"),
    [
        ("", "Paste a playlist's link"),
        ("https://open.spotify.com/playlist/37i9dQZF1DX", "isn't an Apple Music link"),
        ("https://music.apple.com/library/playlist/p.abc123", "only you can open"),
        ("https://music.apple.com/au/artist/adele/262836961", "not a playlist or an album"),
        ("https://music.apple.com/au/song/hello/1544494116", "not a playlist or an album"),
    ],
)
def test_a_link_that_isnt_a_playlist_says_what_to_do(link: str, says: str) -> None:
    with pytest.raises(applemusic.AppleMusicError, match=says):
        applemusic.parse_link(link)


def test_a_playlist_is_read_with_its_name_and_songs(pages: list[str]) -> None:
    found = applemusic.playlist(PLAYLIST)
    assert found["name"] == "Today’s Hits"
    assert found["more"] is True  # 4 of its 50 were on the recorded page
    first, second = found["tracks"][:2]
    assert first["title"] == "Housewife" and first["artists"] == ["Tate McRae"]
    assert first["duration_s"] == 209 and first["is_explicit"] is None  # no mark: not "clean"
    assert second["is_explicit"] is True
    assert [t["title"] for t in found["tracks"]] == [
        "Housewife", "Nicole Kidman", "Stop The Wedding!", "White Keys",
    ]  # fmt: skip
    assert pages == [f"{applemusic.SITE}/au/playlist/pl.f4d106fed2bd41149aaacabb233eb5eb"]


def test_an_album_is_read_with_the_album_on_every_song(pages: list[str]) -> None:
    found = applemusic.playlist(ALBUM)
    assert (found["name"], found["more"], len(found["tracks"])) == ("25", False, 11)
    assert {t["album"] for t in found["tracks"]} == {"25"}
    assert {tuple(t["artists"]) for t in found["tracks"]} == {("Adele",)}
    assert found["tracks"][0]["title"] == "Hello"


def test_a_page_apple_doesnt_have(pages: list[str]) -> None:
    with pytest.raises(applemusic.AppleMusicError, match="no album at that link"):
        applemusic.playlist("https://music.apple.com/au/album/25/1544494115")


def test_a_page_made_another_way_says_so(monkeypatch: pytest.MonkeyPatch) -> None:
    for answer in ("<html>nothing for a player here</html>",
                   '<script type="application/json" id="serialized-server-data">{"x":1}'
                   "</script>"):  # fmt: skip
        monkeypatch.setattr(applemusic, "_http", lambda url, said=answer: said)
        with pytest.raises(applemusic.AppleMusicError, match="Apple may have changed"):
            applemusic.playlist(ALBUM)


def test_the_network_is_never_reached_in_tests() -> None:
    with pytest.raises(ReplayMissError):
        applemusic._http(f"{applemusic.SITE}/us/album/1544494115")


def test_an_apple_music_import_over_rpc(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
    pages: list[str],
) -> None:
    read = result(opened, "import.playlist", source="apple_music", link=ALBUM)
    assert read["source"] == "apple_music" and len(read["tracks"]) == 11
    assert imports.from_apple_music(PLAYLIST)["name"] == "Today’s Hits"
    assert code(opened, "import.playlist", source="apple_music") == rpc.INVALID_PARAMS
    assert code(opened, "import.playlist", source="apple_music", link="nope") == rpc.USER_ERROR
