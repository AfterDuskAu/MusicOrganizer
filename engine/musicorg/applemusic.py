"""Apple Music, for reading a public playlist or album by its link (imports). Never its
audio.

The owner, 2026-12-23: "import music from imusic", meaning Apple Music and the Mac's
Music app. Apple's own way in for an app (MusicKit) needs a paid Apple Developer
membership, which this project doesn't have. What anyone can do without one is open a
playlist's or an album's page on music.apple.com: the page is made on Apple's server
with the songs written into it, for search engines and for browsers without JavaScript.
This module reads that page, as a visitor would, with nothing signed in to and nothing
about the owner sent: no sign-in, no key, no cookie.

The links the owner pastes:

- a playlist's page: `https://music.apple.com/au/playlist/road-trip/pl.u-…` (a playlist
  someone shared: in the Music app, Share → Copy Link makes it public) or
  `…/playlist/todays-hits/pl.f4d1…` (one of Apple's own);
- an album's page: `https://music.apple.com/au/album/25/1544494115`, also with a song's
  `?i=…` after it (the album is read), and the old `itunes.apple.com/…/album/…/id…`;
- the country in the address matters: Apple numbers an album for each country, so the
  page is asked for in the link's own country (`us` when the link names none).

A playlist in someone's own library (`music.apple.com/library/…`) can only be opened
signed in: the owner is told to share it first, which gives it a public link.

**What the page holds**, checked on 2026-12-23 against Apple's playlists of 50 and of 100
songs and an album of 11: a `<script type="application/json"
id="serialized-server-data">`, whose `data[0].data.sections` are the page's parts. The
first part's one item is the header (`title`, `trackCount`, and an album's artist as
its first `subtitleLinks`); a part whose `itemKind` is `trackLockup` and whose `id`
starts with "track-list" holds the songs, each with `title`, `artistName`, `duration` in
milliseconds, `showExplicitBadge`, and in a playlist its album as the first
`tertiaryLinks`. Every song of those playlists was in the page. Should a longer one hold
fewer than its `trackCount`, the import says it's longer than was read. A playlist that
isn't there, or isn't public, is HTTP 404. Apple can change its pages: then this says
so in plain words, and the other ways in (the Music app, an exported file) still work.

Nothing here is written anywhere. In replay mode (`MUSICORG_REPLAY_DIR`, every test)
the network is never reached: `_http` refuses.
"""

from __future__ import annotations

import json
import os
import re
from typing import Any
from urllib.parse import urlsplit

from musicorg.errors import ReplayMissError, UserError

SITE = "https://music.apple.com"
PAGE_HOSTS = frozenset({"music.apple.com", "geo.music.apple.com", "embed.music.apple.com"})
OLD_HOSTS = frozenset({"itunes.apple.com"})
# "/au/playlist/road-trip/pl.u-AbC", "/playlist/pl.f4d1…", "/us/album/25/1544494115",
# "/us/album/25/id1544494115" (the old iTunes addresses).
PAGE_PATH = re.compile(
    r"/(?:(?P<store>[a-z]{2})/)?(?P<kind>playlist|album)/(?:[^/]+/)?"
    r"(?P<id>pl\.[A-Za-z0-9-]{6,100}|(?:id)?\d{1,20})/?",
    re.I,
)
SERVER_DATA = re.compile(
    r'<script[^>]*\bid="serialized-server-data"[^>]*>(.*?)</script>', re.S | re.I
)
TIMEOUT_S = 20
MAX_BYTES = 20_000_000  # a page of 100 songs is about 0.7 MB
USER_AGENT = "MusicOrganizer (https://github.com/AfterDuskAu/MusicOrganizer)"
REPLAY_ENV = "MUSICORG_REPLAY_DIR"


class AppleMusicError(UserError):
    """Apple Music's page said no, or couldn't be reached or read. For the owner."""


# ---- the only place the network is reached -----------------------------------------------


def _http(url: str) -> str | None:
    """A page of music.apple.com: its text, or None if Apple has no such page."""
    if os.environ.get(REPLAY_ENV):
        raise ReplayMissError(
            "Replay mode: Apple Music is never reached. Stand in for applemusic._http."
        )
    import requests

    try:
        with requests.get(
            url, headers={"User-Agent": USER_AGENT}, timeout=TIMEOUT_S, stream=True
        ) as response:
            # Followed redirects stay on Apple Music's own site.
            if (urlsplit(str(response.url)).hostname or "").lower() not in PAGE_HOSTS:
                raise AppleMusicError("Apple Music sent that link somewhere that isn't its own.")
            if response.status_code == 404:
                return None
            if response.status_code != 200:
                raise AppleMusicError(
                    f"Apple Music answered with an error (HTTP {response.status_code})."
                )
            data = response.raw.read(MAX_BYTES + 1, decode_content=True)
    except requests.exceptions.RequestException:
        raise AppleMusicError(
            "Apple Music couldn't be reached. Check the internet connection and try again."
        ) from None
    if len(data) > MAX_BYTES:
        raise AppleMusicError("That Apple Music page is too big to be a playlist's.")
    return data.decode("utf-8", errors="replace")


# ---- which playlist ----------------------------------------------------------------------


def parse_link(link: str) -> tuple[str, str, str]:
    """(the country, `playlist` or `album`, its id) for a link the owner pasted."""
    text = link.strip()
    if not text:
        raise AppleMusicError("Paste a playlist's link first.")
    url = urlsplit(text if "://" in text else "https://" + text)
    host = (url.hostname or "").lower()
    if host not in PAGE_HOSTS | OLD_HOSTS:
        raise AppleMusicError("That isn't an Apple Music link.")
    if re.match(r"/(?:[a-z]{2}/)?library/", url.path, re.I):
        raise AppleMusicError(
            "That's a playlist in your own library, which only you can open, signed in. In "
            "the Music app, choose the playlist's ··· → Share → Copy Link: that gives it a "
            "public link. Or choose it under From the Music App."
        )
    found = PAGE_PATH.fullmatch(url.path)
    if found is None:
        raise AppleMusicError(
            "That link is to a song, an artist or a page, not a playlist or an album. Open "
            "the playlist, then ··· → Share → Copy Link."
        )
    store = (found.group("store") or "us").lower()
    return store, found.group("kind").lower(), found.group("id").removeprefix("id")


# ---- reading it --------------------------------------------------------------------------


def playlist(link: str) -> dict[str, Any]:
    """A public playlist or album as an import: `{name, tracks, more}`, each track a
    title, its artists, its album and length, and whether Apple marks it explicit. One
    request."""
    store, kind, item = parse_link(link)
    page = _http(f"{SITE}/{store}/{kind}/{item}")
    if page is None:
        raise AppleMusicError(
            f"Apple Music has no {kind} at that link in this country, or it isn't public. "
            "A playlist of your own can be read once it's shared (··· → Share → Copy Link)."
        )
    sections = _sections(page)
    header = _first_item(sections[0]) if sections else None
    if header is None:
        raise AppleMusicError(_CHANGED)
    name = _text(header.get("title")) or ("Album" if kind == "album" else "Playlist")
    album = name if kind == "album" else None
    album_artist = _first_title(header.get("subtitleLinks")) if kind == "album" else None
    tracks = [
        song
        for section in sections
        if section.get("itemKind") == "trackLockup"
        and str(section.get("id") or "").startswith("track-list")
        for song in (_song(raw, album, album_artist) for raw in _items(section))
        if song is not None
    ]
    if not tracks:
        raise AppleMusicError(f"No songs could be read from that {kind}'s page.")
    count = header.get("trackCount")
    more = isinstance(count, int) and not isinstance(count, bool) and count > len(tracks)
    return {"name": name, "tracks": tracks, "more": more}


_CHANGED = (
    "Apple Music's page couldn't be read: Apple may have changed how its pages are made. "
    "Choose the playlist under From the Music App, or export it from the Music app as a "
    "file, instead."
)


def _sections(page: str) -> list[dict[str, Any]]:
    found = SERVER_DATA.search(page)
    if found is None:
        raise AppleMusicError(_CHANGED)
    try:
        data = json.loads(found.group(1))
        sections = data["data"][0]["data"]["sections"]
    except (ValueError, KeyError, IndexError, TypeError):
        raise AppleMusicError(_CHANGED) from None
    if not isinstance(sections, list):
        raise AppleMusicError(_CHANGED)
    return [section for section in sections if isinstance(section, dict)]


def _items(section: dict[str, Any]) -> list[dict[str, Any]]:
    items = section.get("items")
    return [item for item in items if isinstance(item, dict)] if isinstance(items, list) else []


def _first_item(section: dict[str, Any]) -> dict[str, Any] | None:
    items = _items(section)
    return items[0] if items else None


def _text(value: Any) -> str:
    return " ".join(value.split()) if isinstance(value, str) else ""


def _first_title(links: Any) -> str | None:
    """The words of a list's first link: an album's artist, a song's album."""
    if isinstance(links, list) and links and isinstance(links[0], dict):
        return _text(links[0].get("title")) or None
    return None


def _song(
    raw: dict[str, Any], album: str | None, album_artist: str | None
) -> dict[str, Any] | None:
    title = _text(raw.get("title"))
    if not title:
        return None
    artist = _text(raw.get("artistName")) or _first_title(raw.get("subtitleLinks")) or album_artist
    duration = raw.get("duration")
    seconds = (
        round(duration / 1000)
        if isinstance(duration, int | float) and not isinstance(duration, bool) and duration > 0
        else None
    )
    return {
        "title": title,
        # Apple writes several artists as one name ("Calvin Harris & Dua Lipa"): the song
        # is looked for by it as it stands.
        "artists": [artist] if artist else [],
        "album": album or _first_title(raw.get("tertiaryLinks")),
        "duration_s": seconds,
        # Apple marks an explicit song; no mark doesn't say the song is clean.
        "is_explicit": True if raw.get("showExplicitBadge") is True else None,
    }
