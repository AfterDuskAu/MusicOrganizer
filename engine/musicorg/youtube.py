"""The one gate to YouTube (CLAUDE.md rule 8).

- `search_songs(query)`: YouTube Music's "songs" search, as `Candidate`s.
- `get_track(video_id)`: one track, for a link the owner pastes (step 07).
- `get_album(browse_id)` and `find_track(album, ...)`: album artist, year and track
  numbers for downloads (step 09a).
- `download_audio(video_id, dest_dir)`: format 140 through yt-dlp (step 09a). Only the
  queue calls it (rule 8: downloads happen only through the throttled queue).
- `stream(video_id)`, `find_video(title, artist)` and `video(video_id)`: where the app can
  play a song, or its official video, from right now (v0.2). Nothing is downloaded.
- `download_video(video_id, dest_dir, height=...)`: a video as one MP4, its picture
  joined to the format-140 sound without converting either (v0.2). Queue only, like
  `download_audio`.
- `radio(video_id)`, `artist_radio(name)` and `genre_playlist(name)`: songs like a song,
  like an artist, and of a genre, for Discover (v0.4). Lookups only.

Every request goes through one rate limiter per process (`limiter()`): at most one
request per 1.5 s (±0.5 s jitter), exponential backoff when YouTube refuses (HTTP 429)
or the connection fails, and after 3 such failures in a row a `YouTubePausedError`.
A song or video about to be played (`stream`, `video`) takes the limiter's next turn,
ahead of a batch of look-ups already in line; the pace itself is the same for all.

**Replay mode:** with MUSICORG_REPLAY_DIR set, answers come only from responses recorded
there (scripts/record_ytm.py writes them), and a request with no recording raises
`ReplayMissError`. Tests always run in replay mode, so they never reach the network.

Facts from the recorded responses (ytmusicapi 1.12.3), which the code relies on:
- Song search results carry `videoId`, `title`, `artists[].name`, `album.name`/`.id`,
  `duration_seconds`, `isExplicit`, `videoType` and `thumbnails`. Official audio tracks
  are `MUSIC_VIDEO_TYPE_ATV`. `limit` is a minimum: 20 results come back for 10.
- `get_watch_playlist` tracks have `length` ("3:55"), not `duration_seconds`, and no
  `isExplicit`.
- An album's tracks can carry *different* videoIds from the ones search gives for the
  same songs (often the music video, `MUSIC_VIDEO_TYPE_OMV`), so `find_track` falls back
  to the title and duration. There's no disc number.
- A song's radio (`get_watch_playlist(videoId, radio=True)`) is about 50 tracks, the
  song itself first, nearly all official audio. An artist's radio (the `radioId` an
  "artists" search result carries, as a `playlistId`) is about 100, a quarter of them the
  artist's own. `get_mood_playlists` fails on every genre page (a KeyError inside
  ytmusicapi), so a genre is found by searching "featured_playlists"; those playlists
  are mostly music videos, not official audio.
"""

from __future__ import annotations

import hashlib
import ipaddress
import json
import logging
import os
import random
import re
import sys
import threading
import time
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from dataclasses import asdict, dataclass, replace
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any, Protocol, TypeVar
from urllib.parse import quote

from musicorg import tools
from musicorg.config import app_dirs, ensure_app_dir
from musicorg.errors import (
    DownloadError,
    FormatUnavailableError,
    OfflineError,
    PictureServerError,
    ReplayMissError,
    SignInError,
    ToolMissingError,
    VideoUnavailableError,
    YouTubeError,
    YouTubePausedError,
    YouTubeRefusedError,
)
from musicorg.naming import STAGING_DIR
from musicorg.normalize import (
    SOFT_VERSION_KINDS,
    Parsed,
    compare_key,
    parse_title,
    render_versions,
    upload_name,
)
from musicorg.outside import split_url

log = logging.getLogger(__name__)

REPLAY_ENV = "MUSICORG_REPLAY_DIR"
OFFICIAL_AUDIO = "MUSIC_VIDEO_TYPE_ATV"
OFFICIAL_VIDEO = "MUSIC_VIDEO_TYPE_OMV"
SEARCH_CACHE_DAYS = 30
RADIO_CACHE_DAYS = 7  # a radio changes from day to day; a week keeps the picks steady
RADIO_SONGS = 50
ARTIST_RADIO_SONGS = 100
GENRE_PLAYLIST_SONGS = 100

MIN_INTERVAL_S = 1.5
JITTER_S = 0.5
MAX_FAILURES = 3  # in a row, then pause
BACKOFF_S = 5.0  # after the first failure; doubles after each further one
PAUSE = timedelta(minutes=30)
# The internet can't be reached (2026-12-23): after `MAX_FAILURES` such requests in a row,
# nothing is sent for this long, and nothing is paused.
OFFLINE_HOLD = timedelta(seconds=15)
# What only this computer's own connection says: a name that can't be looked up, a network
# that can't be reached. Never a refusal or a dropped connection, which the service can
# cause, and which still count as it slowing us down. As requests, urllib3 and yt-dlp say
# them on macOS, Linux and Windows (made on this Mac with look-ups failing and the network
# unreachable, 2026-12-23).
OFFLINE_SIGNS = (
    "failed to resolve", "name resolution", "nodename nor servname", "name or service not known",
    "getaddrinfo", "no address associated with hostname", "network is unreachable",
    "no route to host", "network is down", "unreachable network", "unreachable host",
    "internet connection appears to be offline",
)  # fmt: skip

T = TypeVar("T")


# ---- what comes back -------------------------------------------------------------------


@dataclass(frozen=True)
class Candidate:
    """A YouTube Music track that might be a rip's official version."""

    video_id: str
    title: str
    artists: tuple[str, ...]
    album: str | None = None
    album_browse_id: str | None = None
    duration_s: int | None = None
    is_explicit: bool | None = None  # None: YouTube Music didn't say
    video_type: str | None = None
    year: str | None = None
    thumbnail: str | None = None  # the largest
    plays: str | None = None  # YouTube Music's own count, as it writes it ("497M"); search only

    @property
    def is_official_audio(self) -> bool:
        return self.video_type == OFFICIAL_AUDIO

    @property
    def link(self) -> str:
        return f"https://music.youtube.com/watch?v={self.video_id}"

    def to_dict(self) -> dict[str, Any]:
        data = asdict(self)
        data["artists"] = list(self.artists)
        data["is_official_audio"] = self.is_official_audio
        return data

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> Candidate:
        return cls(
            video_id=data["video_id"],
            title=data["title"],
            artists=tuple(data.get("artists") or ()),
            album=data.get("album"),
            album_browse_id=data.get("album_browse_id"),
            duration_s=data.get("duration_s"),
            is_explicit=data.get("is_explicit"),
            video_type=data.get("video_type"),
            year=data.get("year"),
            thumbnail=data.get("thumbnail"),
            plays=data.get("plays"),
        )


@dataclass(frozen=True)
class AlbumTrack:
    video_id: str | None
    title: str
    track_number: int | None
    duration_s: int | None
    is_explicit: bool | None
    video_type: str | None
    artists: tuple[str, ...] = ()  # its own: a soundtrack's songs aren't the album's artist's


@dataclass(frozen=True)
class Album:
    browse_id: str
    title: str
    artists: tuple[str, ...]
    year: str | None
    track_count: int | None
    is_explicit: bool | None
    tracks: tuple[AlbumTrack, ...]
    thumbnails: tuple[tuple[str, int, int], ...] = ()  # (url, width, height), smallest first


class SearchCache(Protocol):
    """Where raw search responses are kept (the library index's `search_cache`)."""

    def cached_search(self, key: str, *, max_age_days: float) -> Any | None: ...

    def put_search(self, key: str, response: Any) -> None: ...


# ---- the calls -------------------------------------------------------------------------


def query_key(query: str) -> str:
    """The form a search is cached and recorded under: `compare_key` of the query."""
    return compare_key(query)


def search_songs(
    query: str, limit: int = 10, *, cache: SearchCache | None = None, refresh: bool = False
) -> list[Candidate]:
    """YouTube Music's song search. A cached response younger than 30 days is used
    unless `refresh`; a fresh one is cached, but an empty one isn't, here or in any other
    search (2026-12-24: "nothing found" was believed for 30 days, whatever had caused it)."""
    key = query_key(query)
    raw = (
        None
        if refresh or cache is None
        else cache.cached_search(key, max_age_days=SEARCH_CACHE_DAYS)
    )
    if raw is None:
        raw = _fetch(
            "search", key, lambda client: client.search(query, filter="songs", limit=limit)
        )
        if cache is not None and raw:
            cache.put_search(key, raw)
    if not isinstance(raw, list):
        raise YouTubeError(f"YouTube Music's search for {query!r} gave an answer we can't read.")
    found = [c for c in (_from_search(r) for r in raw) if c is not None]
    return found[:limit]


def get_track(video_id: str) -> Candidate | None:
    """One track by its videoId, or None if YouTube Music doesn't have it. (It never has
    a SoundCloud track, and isn't asked about one.)"""
    from ytmusicapi.exceptions import YTMusicServerError

    if is_soundcloud(video_id):
        return None

    try:
        raw = _fetch(
            "watch", video_id, lambda client: client.get_watch_playlist(videoId=video_id, limit=1)
        )
    except YouTubeError as exc:
        # A video that doesn't exist: "No content returned by the server".
        if not isinstance(exc.__cause__, YTMusicServerError):
            raise
        log.info("get_track(%s): %s", video_id, exc.__cause__)
        return None
    tracks = raw.get("tracks") if isinstance(raw, dict) else None
    if not tracks:
        return None
    track = tracks[0]
    if track.get("videoId") != video_id:
        # YouTube Music answered with a different track (e.g. the video is gone).
        log.info("get_track(%s) returned %s instead", video_id, track.get("videoId"))
        return None
    return _from_track(track, duration=parse_length(track.get("length")))


ALBUM_KEEP = ("title", "artists", "year", "trackCount", "isExplicit", "thumbnails")
ALBUM_TRACK_KEEP = ("videoId", "title", "artists", "trackNumber", "duration_seconds", "duration",
                    "isExplicit", "videoType")  # fmt: skip


def get_album(
    browse_id: str, *, cache: SearchCache | None = None, own_artists: bool = False
) -> Album:
    """An album's details. With `cache` (the index), an answer younger than 30 days is
    reused, so a library with many songs from one album asks YouTube Music once (step
    09c). Only the fields the engine uses are kept (thumbnails too, for step 10's art).
    `own_artists`: each song's own are needed, so an answer kept without them (before
    2026-12-29) is asked for again."""
    key = f"album {browse_id}"
    raw = None if cache is None else cache.cached_search(key, max_age_days=SEARCH_CACHE_DAYS)
    if own_artists and isinstance(raw, dict) and isinstance(raw.get("tracks"), list):
        if not all("artists" in t for t in raw["tracks"] if isinstance(t, dict)):
            raw = None
    if raw is None:
        raw = _fetch("album", browse_id, lambda client: client.get_album(browse_id))
        if cache is not None and isinstance(raw, dict) and isinstance(raw.get("tracks"), list):
            kept = {k: raw.get(k) for k in ALBUM_KEEP}
            kept["tracks"] = [
                {k: t.get(k) for k in ALBUM_TRACK_KEEP}
                for t in raw["tracks"]
                if isinstance(t, dict)
            ]
            cache.put_search(key, kept)
    if not isinstance(raw, dict) or not isinstance(raw.get("tracks"), list):
        raise YouTubeError(f"YouTube Music's album {browse_id} gave an answer we can't read.")
    tracks = tuple(
        AlbumTrack(
            video_id=t.get("videoId"),
            title=t.get("title") or "",
            track_number=_int(t.get("trackNumber")),
            duration_s=_int(t.get("duration_seconds")) or parse_length(t.get("duration")),
            is_explicit=t.get("isExplicit") if isinstance(t.get("isExplicit"), bool) else None,
            video_type=t.get("videoType"),
            artists=_names(t.get("artists")),
        )
        for t in raw["tracks"]
        if isinstance(t, dict)
    )
    return Album(
        browse_id=browse_id,
        title=raw.get("title") or "",
        artists=_names(raw.get("artists")),
        year=str(raw["year"]) if raw.get("year") else None,
        track_count=_int(raw.get("trackCount")),
        is_explicit=raw.get("isExplicit") if isinstance(raw.get("isExplicit"), bool) else None,
        tracks=tracks,
        thumbnails=_thumbnails(raw.get("thumbnails")),
    )


def _thumbnails(raw: Any) -> tuple[tuple[str, int, int], ...]:
    found = [
        (str(t["url"]), _int(t.get("width")) or 0, _int(t.get("height")) or 0)
        for t in raw or []
        if isinstance(t, dict) and t.get("url")
    ]
    return tuple(sorted(found, key=lambda t: t[1] * t[2]))


# ---- lyrics and pictures (step 10) ------------------------------------------------------


def find_video(
    title: str,
    artist: str,
    *,
    versions: tuple[str, ...] = (),
    cache: SearchCache | None = None,
) -> Candidate | None:
    """The official music video YouTube Music has for a song, or None (v0.2). One
    "videos" search, cached for 30 days like a song search.

    Only a video YouTube Music itself marks as the artist's official one
    (`MUSIC_VIDEO_TYPE_OMV`) is taken, and only if it's the same song: the same title
    once "(Official Video)" and the like are set aside, the same version (a remix isn't
    the original), and an artist in common. Uploads by other people (lyric videos,
    fan edits: `MUSIC_VIDEO_TYPE_UGC`) are never taken, so plenty of songs have none.

    `versions` are version tokens known from somewhere other than the title ("remix",
    "remix:somebody", "slowed"): a rip named "Song R" can carry the plain title "Song"
    in its tags, and must not get the original's video. A remix by nobody in particular
    matches no video at all, since which remix it is can't be told.

    Checked against ytmusicapi 1.12.3: a "videos" result carries `resultType` "video",
    `videoId`, `title`, `artists[].name`, `videoType` and `duration_seconds`, and no
    album."""
    wanted = parse_title(title)
    hard = _hard_versions(wanted) | {
        v for v in versions if v.partition(":")[0] not in SOFT_VERSION_KINDS
    }
    extra = render_versions(sorted(hard - _hard_versions(wanted)))
    query = " ".join(part for part in (artist, title, extra) if part).strip()
    key = query_key(query)
    cache_key = f"videos {key}"
    raw = None if cache is None else cache.cached_search(cache_key, max_age_days=SEARCH_CACHE_DAYS)
    if raw is None:
        raw = _fetch("videos", key, lambda client: client.search(query, filter="videos", limit=10))
        if cache is not None and raw:
            cache.put_search(cache_key, raw)
    if not isinstance(raw, list):
        raise YouTubeError(f"YouTube Music's search for {query!r} gave an answer we can't read.")
    for result in raw:
        if not isinstance(result, dict) or result.get("videoType") != OFFICIAL_VIDEO:
            continue
        duration = _int(result.get("duration_seconds")) or parse_length(result.get("duration"))
        found = _from_track(result, duration=duration)
        if found is not None and _same_song(wanted, artist, found, hard):
            return found
    return None


def _same_song(
    wanted: Parsed, artist: str, found: Candidate, versions: set[str] | None = None
) -> bool:
    """`versions`: the song's hard version tokens, when more is known than its title says."""
    versions = _hard_versions(wanted) if versions is None else versions
    # "5 A.M." is "5AM": the spaces aren't part of a name.
    mine = compare_key(wanted.title).replace(" ", "")

    def is_it(name: str) -> bool:
        theirs = parse_title(name)
        same = mine == compare_key(theirs.title).replace(" ", "")
        return bool(mine) and same and versions == _hard_versions(theirs)

    credit = f" {artist_key(artist)} "
    keys = (_OWN_CHANNEL.sub("", artist_key(name)) for name in found.artists)
    if any(f" {key} " in credit for key in keys if key):
        bare = _without_artist(found.title, (artist, *found.artists))
        return is_it(found.title) or is_it(bare)
    # A remixer's own video of the remix, named for the artist. Without the remix it could
    # be anybody's cover: "Hello - Adele".
    bare = _without_artist(found.title, (artist,))
    return bool(versions) and bare != found.title and is_it(bare)


_OWN_CHANNEL = re.compile(r"(?: (?:official|vevo|music|channel|tv))+$")  # "Mr.Kitty Official"
_NAME_BREAK = re.compile(r"\s+[-–—|]+\s+|\s*:\s+")
_CREDITED = re.compile(r"(?i)\s+(?:feat|ft|featuring|with|x|and)\b\.?|\s*[&,]")


def _without_artist(title: str, artists: tuple[str, ...]) -> str:
    """A video's name without whose it is: "Lil Dicky - Molly feat. Brendon Urie (Official
    Video)" is "Molly feat. …". Many official videos are named so, and the whole of it was
    compared with the song's title, so the app said the song had no official video (found by
    the owner, 2026-12-21). Only the artist's own name is taken off, before the title or
    after it; anything else there stays, and keeps it another song."""
    theirs = {artist_key(name) for name in artists} - {""}

    def is_artist(part: str) -> bool:
        return artist_key(part) in theirs or artist_key(_CREDITED.split(part)[0]) in theirs

    found = _NAME_BREAK.search(title)
    if found is None:
        return title
    before, after = title[: found.start()], title[found.end() :]
    if is_artist(before) and after.strip():
        return after.strip()
    *_, last = _NAME_BREAK.finditer(title)
    bare = title[last.end() :]
    if artist_key(bare) in theirs and title[: last.start()].strip():
        return title[: last.start()].strip()
    return title


def artist_key(name: str) -> str:
    """An artist's name for comparing, without "the": the library may say "Notorious
    B.I.G." where YouTube Music says "The Notorious B.I.G."."""
    key = compare_key(name)
    return " ".join(word for word in key.split() if word != "the") or key


def _hard_versions(parsed: Parsed) -> set[str]:
    """The version words that make it a different recording ("remix", "live"), without
    the ones that don't ("remaster", "explicit")."""
    return {t for t in parsed.version_tokens if t.partition(":")[0] not in SOFT_VERSION_KINDS}


# ---- songs like a song, an artist or a genre (Discover, v0.4) ----------------------------

RADIO_TRACK_KEEP = ("videoId", "title", "artists", "album", "length", "duration",
                    "duration_seconds", "isExplicit", "videoType", "year", "thumbnail",
                    "thumbnails")  # fmt: skip


def trim_tracks(raw: Any) -> dict[str, Any]:
    """A watch playlist's or a playlist's answer, cut down to its tracks and the fields
    the engine reads: what's cached and what's recorded for tests."""
    tracks = raw.get("tracks") if isinstance(raw, dict) else None
    kept = [
        {key: track[key] for key in RADIO_TRACK_KEEP if track.get(key) is not None}
        for track in (tracks if isinstance(tracks, list) else [])
        if isinstance(track, dict)
    ]
    for track in kept:  # one picture each, the largest: a radio is 50 tracks
        for key in ("thumbnail", "thumbnails"):
            pictures = [t for t in track.get(key) or [] if isinstance(t, dict) and t.get("url")]
            if pictures:
                track[key] = [max(pictures, key=lambda t: t.get("width") or 0)]
    title = raw.get("title") if isinstance(raw, dict) else None
    return {"tracks": kept, **({"title": title} if isinstance(title, str) else {})}


def _tracks(raw: Any) -> list[Candidate]:
    found = []
    for track in trim_tracks(raw)["tracks"]:
        duration = _int(track.get("duration_seconds")) or parse_length(
            track.get("length") or track.get("duration")
        )
        candidate = _from_track(track, duration=duration)
        if candidate is not None:
            found.append(candidate)
    return found


def radio(video_id: str, *, cache: SearchCache | None = None) -> list[Candidate]:
    """YouTube Music's radio for a song: about 50 songs like it, in its order, the song
    itself first. One request; the answer is kept for a week."""
    key = f"radio {video_id}"
    raw = None if cache is None else cache.cached_search(key, max_age_days=RADIO_CACHE_DAYS)
    if raw is None:
        raw = trim_tracks(
            _fetch(
                "radio",
                video_id,
                lambda client: client.get_watch_playlist(
                    videoId=video_id, radio=True, limit=RADIO_SONGS
                ),
            )
        )
        if cache is not None:
            cache.put_search(key, raw)
    return _tracks(raw)


@dataclass(frozen=True)
class ArtistRadio:
    """An artist as YouTube Music names them, and the songs on their radio: their own
    and other artists' that their listeners play."""

    name: str
    tracks: tuple[Candidate, ...]


def artist_radio(name: str, *, cache: SearchCache | None = None) -> ArtistRadio | None:
    """The radio of the artist YouTube Music finds for `name`, or None if it finds no
    artist by that name. Two requests (the artist, then the radio); the artist is kept
    for 30 days and the radio for a week.

    Only an artist whose name is the one asked for is taken ("the" aside): a search for
    a name YouTube Music doesn't know returns other artists, and their radio would be a
    surprise."""
    wanted = artist_key(name)
    found = next(
        (
            r
            for r in _artist_search(name, cache)
            if isinstance(r.get("radioId"), str) and artist_key(r["artist"]) == wanted
        ),
        None,
    )
    if found is None:
        return None
    radio_id = found["radioId"]
    radio_key = f"artist radio {radio_id}"
    tracks = (
        None if cache is None else cache.cached_search(radio_key, max_age_days=RADIO_CACHE_DAYS)
    )
    if tracks is None:
        tracks = trim_tracks(
            _fetch(
                "artist-radio",
                radio_id,
                lambda client: client.get_watch_playlist(
                    playlistId=radio_id, limit=ARTIST_RADIO_SONGS
                ),
            )
        )
        if cache is not None:
            cache.put_search(radio_key, tracks)
    return ArtistRadio(name=found["artist"], tracks=tuple(_tracks(tracks)))


def _artist_search(name: str, cache: SearchCache | None) -> list[dict[str, Any]]:
    """The artists YouTube Music finds for a name, best first: each `{artist, browseId,
    radioId, thumbnails}` (one picture, the largest; an answer kept from before
    2026-10-03 has none). One request, kept for 30 days."""
    key = query_key(name)
    if not key:
        return []
    cache_key = f"artists {key}"
    raw = None if cache is None else cache.cached_search(cache_key, max_age_days=SEARCH_CACHE_DAYS)
    if raw is None:
        raw = _fetch("artists", key, lambda client: client.search(name, filter="artists", limit=5))
        raw = [
            {
                **{k: r.get(k) for k in ("artist", "browseId", "radioId")},
                "thumbnails": _largest_picture(r.get("thumbnails")),
            }
            for r in (raw if isinstance(raw, list) else [])
            if isinstance(r, dict)
        ]
        if cache is not None and raw:
            cache.put_search(cache_key, raw)
    return [
        r
        for r in (raw if isinstance(raw, list) else [])
        if isinstance(r, dict) and isinstance(r.get("artist"), str)
    ]


# ---- an artist's own page (the Artist page, 2026-10-03) ----------------------------------

ARTIST_ID = re.compile(r"[A-Za-z0-9_-]{10,60}")
ARTIST_PAGE_CACHE_DAYS = 7
ARTIST_PAGE_KEEP = ("name", "description", "subscribers", "monthlyListeners", "views")
RELEASE_KEEP = ("browseId", "title", "year", "type", "isExplicit")


@dataclass(frozen=True)
class Release:
    """An album, EP or single on an artist's page."""

    browse_id: str
    title: str
    year: str | None
    kind: str | None  # "Album", "EP", "Single", when YouTube Music says
    is_explicit: bool | None
    thumbnail: str | None

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass(frozen=True)
class RelatedArtist:
    """An artist YouTube Music lists as one "fans might also like"."""

    artist_id: str
    name: str
    # Their monthly audience, as YouTube Music writes it ("28.3M"). ytmusicapi calls the
    # field `subscribers`; the page itself says "monthly audience" (checked 2026-10-03).
    monthly_audience: str | None
    thumbnail: str | None

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass(frozen=True)
class ArtistPage:
    """An artist's page on YouTube Music: who they are, their best-known songs, their
    releases, and the artists their listeners also play. The counts are YouTube Music's
    own words ("25.4M", "22,614,775,651 views"). `monthly_audience` is what ytmusicapi
    calls `monthlyListeners`: the page says "170M monthly audience"."""

    artist_id: str
    name: str
    description: str | None
    subscribers: str | None
    monthly_audience: str | None
    views: str | None
    thumbnail: str | None
    songs: tuple[Candidate, ...]  # the five or so the page shows; no lengths
    songs_playlist_id: str | None  # every song of theirs, as a playlist (`playlist()`)
    albums: tuple[Release, ...]
    singles: tuple[Release, ...]
    related: tuple[RelatedArtist, ...]


def _largest_picture(pictures: Any) -> list[dict[str, Any]]:
    found = [t for t in (pictures or []) if isinstance(t, dict) and t.get("url")]
    return [max(found, key=lambda t: t.get("width") or 0)] if found else []


def search_artists(name: str, *, cache: SearchCache | None = None) -> list[RelatedArtist]:
    """The artists YouTube Music finds for what was typed, best first (the Artists page's
    search): each with their id, name and picture. The search gives no audience count.
    The same request `find_artist` makes, so looking one of them up afterwards by name
    asks nothing more."""
    listed = []
    for found in _artist_search(name, cache):
        if not isinstance(found.get("browseId"), str):
            continue
        pictures = _largest_picture(found.get("thumbnails"))
        listed.append(
            RelatedArtist(
                artist_id=found["browseId"],
                name=found["artist"],
                monthly_audience=None,
                thumbnail=pictures[0]["url"] if pictures else None,
            )
        )
    return listed


def find_artist(name: str, *, cache: SearchCache | None = None) -> tuple[str, str] | None:
    """(the artist's id, their name as YouTube Music spells it) for a name, or None if
    YouTube Music finds no artist at all. The artist of exactly that name ("the" aside)
    if there is one; otherwise the first one found, which is YouTube Music's best guess
    at a name typed loosely ("jayz"). One request, kept for 30 days."""
    found = [r for r in _artist_search(name, cache) if isinstance(r.get("browseId"), str)]
    wanted = artist_key(name)
    exact = next((r for r in found if artist_key(r["artist"]) == wanted), None)
    chosen = exact or (found[0] if found else None)
    return (chosen["browseId"], chosen["artist"]) if chosen else None


def trim_artist_page(raw: Any) -> dict[str, Any]:
    """An artist page's answer, cut down to what the engine reads: what's cached and
    what's recorded for tests. One picture each, the largest."""

    def picture(item: Any) -> list[dict[str, Any]]:
        found = [t for t in (item or []) if isinstance(t, dict) and t.get("url")]
        return [max(found, key=lambda t: t.get("width") or 0)] if found else []

    def section(name: str) -> dict[str, Any]:
        found = raw.get(name) if isinstance(raw.get(name), dict) else {}
        results = found.get("results")
        return {**found, "results": [r for r in results or [] if isinstance(r, dict)]}

    if not isinstance(raw, dict):
        return {}
    kept: dict[str, Any] = {k: raw.get(k) for k in ARTIST_PAGE_KEEP}
    kept["thumbnails"] = picture(raw.get("thumbnails"))
    songs = section("songs")
    kept["songs"] = {
        "browseId": songs.get("browseId"),
        "results": trim_tracks({"tracks": songs["results"]})["tracks"],
    }
    for name in ("albums", "singles"):
        kept[name] = {
            "results": [
                {**{k: r.get(k) for k in RELEASE_KEEP}, "thumbnails": picture(r.get("thumbnails"))}
                for r in section(name)["results"]
            ]
        }
    kept["related"] = {
        "results": [
            {
                **{k: r.get(k) for k in ("browseId", "title", "subscribers")},
                "thumbnails": picture(r.get("thumbnails")),
            }
            for r in section("related")["results"]
        ]
    }
    return kept


def artist_page(artist_id: str, *, cache: SearchCache | None = None) -> ArtistPage:
    """An artist's page by their id (from `find_artist`, or a related artist's). One
    request, kept for a week. Checked against ytmusicapi 1.12.3's `get_artist`: `name`,
    `description`, `subscribers`, `monthlyListeners`, `views`, `thumbnails`; `songs`
    (`browseId` of the playlist of all their songs, and `results`: five tracks, with no
    lengths); `albums` and `singles` (`results`: ten each, `browseId`, `title`, `year`,
    `type` on singles); `related` (`results`: `browseId`, `title`, `subscribers`)."""
    if not ARTIST_ID.fullmatch(artist_id):
        raise YouTubeError("That isn't an artist's id.")
    key = f"artist page {artist_id}"
    raw = None if cache is None else cache.cached_search(key, max_age_days=ARTIST_PAGE_CACHE_DAYS)
    if raw is None:
        try:
            raw = trim_artist_page(
                _fetch("artist-page", artist_id, lambda client: client.get_artist(artist_id))
            )
        except (YouTubeError, KeyError, IndexError, TypeError) as exc:
            # ytmusicapi reads a page that isn't an artist's and trips over what's missing.
            log.info("artist_page(%s): %s: %s", artist_id, type(exc).__name__, exc)
            raise YouTubeError("YouTube Music has no artist page for that.") from None
        if cache is not None and raw.get("name"):
            cache.put_search(key, raw)
    name = raw.get("name") if isinstance(raw, dict) else None
    if not isinstance(name, str) or not name:
        raise YouTubeError("YouTube Music's page for that artist gave an answer we can't read.")

    def text(key: str) -> str | None:
        value = raw.get(key)
        return value.strip() if isinstance(value, str) and value.strip() else None

    def largest(item: dict[str, Any]) -> str | None:
        found = [t for t in item.get("thumbnails") or [] if isinstance(t, dict) and t.get("url")]
        return max(found, key=lambda t: t.get("width") or 0)["url"] if found else None

    def results(section: str) -> list[dict[str, Any]]:
        found = raw.get(section) if isinstance(raw.get(section), dict) else {}
        return [r for r in found.get("results") or [] if isinstance(r, dict)]

    def releases(section: str) -> tuple[Release, ...]:
        return tuple(
            Release(
                browse_id=r["browseId"],
                title=r["title"],
                year=str(r["year"]) if r.get("year") else None,
                kind=r.get("type") if isinstance(r.get("type"), str) else None,
                is_explicit=r.get("isExplicit") if isinstance(r.get("isExplicit"), bool) else None,
                thumbnail=largest(r),
            )
            for r in results(section)
            if isinstance(r.get("browseId"), str) and isinstance(r.get("title"), str)
        )

    songs = raw.get("songs") if isinstance(raw.get("songs"), dict) else {}
    all_songs = songs.get("browseId")
    return ArtistPage(
        artist_id=artist_id,
        name=name,
        description=text("description"),
        subscribers=text("subscribers"),
        monthly_audience=text("monthlyListeners"),
        views=text("views"),
        thumbnail=largest(raw),
        songs=tuple(_tracks({"tracks": results("songs")})),
        songs_playlist_id=all_songs.removeprefix("VL")
        if isinstance(all_songs, str) and all_songs
        else None,
        albums=releases("albums"),
        singles=releases("singles"),
        related=tuple(
            RelatedArtist(
                artist_id=r["browseId"],
                name=r["title"],
                monthly_audience=r.get("subscribers")
                if isinstance(r.get("subscribers"), str)
                else None,
                thumbnail=largest(r),
            )
            for r in results("related")
            if isinstance(r.get("browseId"), str) and isinstance(r.get("title"), str)
        ),
    )


@dataclass(frozen=True)
class GenrePlaylist:
    """A playlist YouTube Music itself made for a genre. Its tracks are mostly music
    videos (`MUSIC_VIDEO_TYPE_OMV`), a few official audio."""

    title: str
    tracks: tuple[Candidate, ...]


def genre_playlist(name: str, *, cache: SearchCache | None = None) -> GenrePlaylist | None:
    """YouTube Music's own playlist for a genre ("hip hop", "indie"), or None if it has
    none. Two requests (the search, then the playlist), both kept for 30 days.

    Only a playlist by YouTube Music is taken, never a listener's (`_genre_choice`)."""
    key = query_key(name)
    if not key:
        return None
    cache_key = f"genre {key}"
    raw = None if cache is None else cache.cached_search(cache_key, max_age_days=SEARCH_CACHE_DAYS)
    if raw is None:
        raw = _fetch(
            "genre",
            key,
            lambda client: client.search(name, filter="featured_playlists", limit=20),
        )
        raw = [
            {k: r.get(k) for k in ("title", "browseId", "author")}
            for r in (raw if isinstance(raw, list) else [])
            if isinstance(r, dict)
        ]
        if cache is not None and raw:
            cache.put_search(cache_key, raw)
    found = _genre_choice(raw, key)
    if found is None:
        return None
    playlist_id = found["browseId"].removeprefix("VL")
    playlist_key = f"playlist {playlist_id}"
    tracks = (
        None if cache is None else cache.cached_search(playlist_key, max_age_days=SEARCH_CACHE_DAYS)
    )
    if tracks is None:
        tracks = trim_tracks(
            _fetch(
                "playlist",
                playlist_id,
                lambda client: client.get_playlist(playlist_id, limit=GENRE_PLAYLIST_SONGS),
            )
        )
        if cache is not None:
            cache.put_search(playlist_key, tracks)
    title = tracks.get("title") if isinstance(tracks, dict) else None
    return GenrePlaylist(
        title=title if isinstance(title, str) and title else str(found.get("title") or name),
        tracks=tuple(_tracks(tracks)),
    )


def search_playlists(
    query: str, limit: int = 20, *, cache: SearchCache | None = None
) -> list[dict[str, Any]]:
    """Playlists YouTube Music finds for some words (a song and its artist, say), best
    first: each `{playlist_id, title, author, thumbnail}`. Listeners' playlists and
    YouTube Music's own alike. One request, kept for 30 days.

    Checked against ytmusicapi 2026-10-08: a result has `title`, `author`, `browseId`
    (the playlist's id after "VL") and `thumbnails`; `itemCount` comes back empty."""
    key = query_key(query)
    if not key:
        return []
    cache_key = f"playlists {key}"
    raw = None if cache is None else cache.cached_search(cache_key, max_age_days=SEARCH_CACHE_DAYS)
    if raw is None:
        raw = _fetch(
            "playlists", key, lambda client: client.search(query, filter="playlists", limit=limit)
        )
        raw = [
            {
                **{k: r.get(k) for k in ("title", "author", "browseId")},
                "thumbnails": _largest_picture(r.get("thumbnails")),
            }
            for r in (raw if isinstance(raw, list) else [])
            if isinstance(r, dict)
        ]
        if cache is not None and raw:
            cache.put_search(cache_key, raw)
    found = []
    for r in raw if isinstance(raw, list) else []:
        if not isinstance(r, dict):
            continue
        title, browse_id = r.get("title"), r.get("browseId")
        if not (isinstance(title, str) and title.strip() and isinstance(browse_id, str)):
            continue
        playlist_id = browse_id.removeprefix("VL")
        if not PLAYLIST_ID.fullmatch(playlist_id):
            continue
        pictures = r.get("thumbnails")
        picture = pictures[0].get("url") if isinstance(pictures, list) and pictures else None
        author = r.get("author")
        found.append(
            {
                "playlist_id": playlist_id,
                "title": title.strip(),
                "author": author if isinstance(author, str) and author else None,
                "thumbnail": picture if isinstance(picture, str) else None,
            }
        )
    return found[:limit]


PLAYLIST_ID = re.compile(r"[A-Za-z0-9_-]{2,80}")
PLAYLIST_MOST = 1000  # songs read from one playlist (ten requests' worth)


@dataclass(frozen=True)
class Playlist:
    """A playlist as YouTube Music gives it to someone who isn't signed in: a public or
    an unlisted one. Its entries are songs (official audio), music videos, or uploads."""

    playlist_id: str
    title: str
    tracks: tuple[Candidate, ...]
    more: bool = False  # it's longer than was read (2026-12-30: that was never said)


def playlist(playlist_id: str, *, limit: int = PLAYLIST_MOST) -> Playlist:
    """Read a playlist by its id (v0.3 imports). Never cached: the owner's own playlist
    changes, and is asked for when they ask. A private one, or one that doesn't exist,
    is a plain error."""
    if not PLAYLIST_ID.fullmatch(playlist_id):
        raise YouTubeError("That isn't a playlist's id.")
    try:
        raw = _fetch(
            "playlist", playlist_id, lambda client: client.get_playlist(playlist_id, limit=limit)
        )
    except YouTubeError as exc:
        # ytmusicapi reads a page that isn't a playlist's and trips over what's missing.
        log.info("playlist(%s): %s", playlist_id, exc)
        raise YouTubeError(
            "YouTube Music wouldn't show that playlist. If it's private, set it to "
            "Unlisted or Public (the playlist's Edit menu) and try again."
        ) from None
    kept = trim_tracks(raw)
    title = kept.get("title")
    # `limit` is where the asking stops, a page further on at most; how long the whole list
    # is, is said at its head. (Songs of it nobody can play any more are in neither.)
    read = len(kept["tracks"])
    whole = _int(raw.get("trackCount")) if isinstance(raw, dict) else None
    more = read >= limit and (not whole or whole > read)
    return Playlist(
        playlist_id=playlist_id,
        title=title if isinstance(title, str) and title.strip() else "Playlist",
        tracks=tuple(_tracks(kept)),
        more=more,
    )


def _genre_choice(raw: Any, genre_key: str) -> dict[str, Any] | None:
    """Which of the playlists found is the genre's. The search returns all sorts ("Aussie
    Hip-Hop Golds", "Hip-Hop Christmas", "00s German Rap Essentials", in a different
    order each time), so: one named for the genre and its hits ("Hip Hop Hits 2024")
    first, then the shortest name with the genre in it, then whatever came first."""
    listed = [
        r
        for r in (raw if isinstance(raw, list) else [])
        if isinstance(r, dict)
        and isinstance(r.get("browseId"), str)
        and r.get("author") == "YouTube Music"
    ]
    named = [r for r in listed if f" {genre_key} " in f" {compare_key(r.get('title'))} "]
    hits = [r for r in named if " hits " in f" {compare_key(r.get('title'))} "]
    if hits:
        return hits[0]
    if named:
        return min(named, key=lambda r: len(str(r.get("title"))))
    return listed[0] if listed else None


def same_song(title: str, artist: str, found: Candidate) -> bool:
    """Whether a YouTube Music track is this song: the same title and version, and an
    artist in common."""
    return _same_song(parse_title(title), artist, found)


@dataclass(frozen=True)
class TrackLyrics:
    """YouTube Music's lyrics for one track: timed lines (milliseconds, text) when it has
    them, plain text otherwise. `source` is who supplied them, e.g. "Musixmatch"."""

    plain: str | None
    lines: tuple[tuple[int, str], ...] = ()
    source: str | None = None


def get_lyrics(video_id: str, *, cache: SearchCache | None = None) -> TrackLyrics | None:
    """The lyrics YouTube Music shows for a track, timed if it has them. None if it has
    none. Two requests (the watch playlist, then the lyrics), both cached for 30 days.
    Checked against ytmusicapi 1.12.3: `get_watch_playlist()["lyrics"]` is a browseId
    starting "MPLYt", and `get_lyrics(browseId, timestamps=True)` gives `hasTimestamps`,
    `source` and `lyrics` (text, or LyricLine objects with `text`, `start_time`,
    `end_time` in milliseconds). A SoundCloud track has none here, and isn't asked about."""
    if is_soundcloud(video_id):
        return None
    key = f"lyrics {video_id}"
    raw = None if cache is None else cache.cached_search(key, max_age_days=SEARCH_CACHE_DAYS)
    if raw is None:
        watch = _fetch(
            "watch", video_id, lambda client: client.get_watch_playlist(videoId=video_id, limit=1)
        )
        browse_id = watch.get("lyrics") if isinstance(watch, dict) else None
        raw = {"found": False}
        if isinstance(browse_id, str) and browse_id:
            found = _fetch(
                "lyrics",
                browse_id,
                lambda _client: _plain_lyrics(_timed_lyrics(browse_id)),
            )
            if isinstance(found, dict):
                raw = {"found": True, **found}
        if cache is not None:
            cache.put_search(key, raw)
    if not isinstance(raw, dict) or not raw.get("found"):
        return None
    source = str(raw.get("source") or "").removeprefix("Source: ").strip() or None
    body = raw.get("lyrics")
    if raw.get("hasTimestamps") and isinstance(body, list):
        lines = tuple(
            (int(line["start_time"]), str(line.get("text") or ""))
            for line in body
            if isinstance(line, dict) and isinstance(line.get("start_time"), int)
        )
        plain = "\n".join(text for _, text in lines).strip() or None
        return TrackLyrics(plain, lines, source) if lines else None
    if isinstance(body, str) and body.strip():
        return TrackLyrics(body.strip(), (), source)
    return None


def _plain_lyrics(found: Any) -> Any:
    """ytmusicapi's answer as plain JSON (its LyricLine objects become dicts), so it can
    be cached and recorded."""
    if not isinstance(found, dict):
        return None
    body = found.get("lyrics")
    if isinstance(body, list):
        body = [
            {"text": getattr(line, "text", None), "start_time": getattr(line, "start_time", None),
             "end_time": getattr(line, "end_time", None)}
            for line in body
        ]  # fmt: skip
    return {"lyrics": body, "source": found.get("source"),
            "hasTimestamps": bool(found.get("hasTimestamps"))}  # fmt: skip


IMAGE_MAX_BYTES = 15_000_000
IMAGE_TIMEOUT_S = 30
PICTURE_TRIES = 3  # a picture whose server is in trouble (HTTP 5xx), the limiter's gap apart
USER_AGENT = "MusicOrganizer (https://github.com/AfterDuskAu/MusicOrganizer)"
_SIZED = re.compile(r"=(?:w\d+-h\d+|s\d+)[^/]*$")


def sized_thumbnail(url: str, px: int) -> str:
    """A Google image URL asking for `px` × `px`. Checked live (2026-09-30): an album
    listed at 544 px comes at 1200 px when asked, and asking for more than the original
    (1425 px) returns the original, never an enlarged copy. Other URLs are unchanged."""
    if "googleusercontent.com" in url or "ggpht.com" in url:
        return _SIZED.sub(f"=w{px}-h{px}", url) if _SIZED.search(url) else f"{url}=w{px}-h{px}"
    return url


def fetch_image(url: str) -> bytes:
    """A picture from the web (album art, a page's thumbnail), through the rate limiter.
    Raises YouTubeError if it isn't an image or is implausibly large."""
    if not url.lower().startswith("https://"):
        raise YouTubeError(f"Only https:// pictures are fetched, not {url}.")
    replay = os.environ.get(REPLAY_ENV)
    if replay:
        import base64

        return base64.b64decode(read_recording(Path(replay), "image", url))

    def live() -> bytes:
        import requests

        response = requests.get(url, timeout=IMAGE_TIMEOUT_S, headers={"User-Agent": USER_AGENT})
        if response.status_code == 429:
            response.raise_for_status()  # a slow-down: the limiter backs off
        if response.status_code >= 500:
            raise PictureServerError(f"{url} answered HTTP {response.status_code}.")
        if response.status_code >= 400:
            raise YouTubeError(f"{url} answered HTTP {response.status_code}.")
        kind = response.headers.get("content-type", "")
        if not kind.startswith("image/"):
            raise YouTubeError(f"{url} isn't a picture ({kind or 'unknown type'}).")
        if len(response.content) > IMAGE_MAX_BYTES:
            raise YouTubeError(f"The picture at {url} is too large.")
        return response.content

    for _ in range(PICTURE_TRIES - 1):
        try:
            return limiter().call(live)
        except PictureServerError as exc:
            log.info("%s Asked again.", exc)
    return limiter().call(live)


def page_thumbnail(url: str) -> str | None:
    """The picture a web page offers for a track (SoundCloud, Bandcamp, YouTube and the
    other sites yt-dlp knows), without downloading anything. None if there isn't one."""
    replay = os.environ.get(REPLAY_ENV)
    if replay:
        return read_recording(Path(replay), "page", url)
    opts = {"quiet": True, "noprogress": True, "skip_download": True, "noplaylist": True,
            "logger": _YtDlpLog(), "socket_timeout": SOCKET_TIMEOUT_S,
            "cachedir": str(ensure_app_dir(app_dirs().cache) / "yt-dlp")}  # fmt: skip

    def live() -> Any:
        with _make_ydl(opts) as ydl:
            return ydl.extract_info(url, download=False)

    try:
        info = limiter().call(live)
    except (YouTubePausedError, OfflineError, ReplayMissError):
        raise
    except Exception as exc:
        raise YouTubeError(f"Couldn't read {url}: {_short_detail(str(exc))}") from exc
    if not isinstance(info, dict):
        return None
    thumbs = [t for t in info.get("thumbnails") or [] if isinstance(t, dict) and t.get("url")]
    best = max(thumbs, key=lambda t: (t.get("width") or 0) * (t.get("height") or 0), default=None)
    found = (best or {}).get("url") or info.get("thumbnail")
    return str(found) if found else None


def find_track(
    album: Album, *, video_id: str, title: str, duration_s: int | None
) -> tuple[int | None, int | None]:
    """(track number, track count) for a song on an album: by videoId, else by the one
    track with the same normalised title and a duration within 2 s. Never a guess: when
    neither finds exactly one, both are None and it's logged."""
    total = album.track_count or (len(album.tracks) or None)
    for track in album.tracks:
        if track.video_id == video_id and track.track_number:
            return track.track_number, total
    if duration_s is not None:
        key = compare_key(title)
        same = [
            t
            for t in album.tracks
            if t.track_number
            and compare_key(t.title) == key
            and t.duration_s is not None
            and abs(t.duration_s - duration_s) <= 2
        ]
        if len(same) == 1:
            return same[0].track_number, total
    log.info("Couldn't place %s (%r) on the album %s; no track number", video_id, title,
             album.browse_id)  # fmt: skip
    return None, None


# ---- downloads (step 09a) --------------------------------------------------------------

VIDEO_ID = re.compile(r"[A-Za-z0-9_-]{11}")
DOWNLOAD_FORMAT = "140"  # AAC in M4A, ~128 kbps. No fallback (CLAUDE.md rule 6).
# A video with dubbed sound tracks (found 2026-10-07, checked against yt-dlp 2026.08.19)
# has no format called "140": it has one format 140 for each language, named "140-0",
# "140-1" ... and yt-dlp's own ordering puts the original language first. For playing,
# and for a video kept outside the library, that one is format 140. ("140-drc" is the
# same sound with its loudness evened out, and isn't used.) What goes into the library
# is still asked for as plain "140".
ORIGINAL_SOUND = f"{DOWNLOAD_FORMAT}/bestaudio[format_id^={DOWNLOAD_FORMAT}-][format_id!*=drc]"
_ONE_LANGUAGE_OF_140 = re.compile(rf"{DOWNLOAD_FORMAT}-\d+")


# 256 kbps (the owner, 2026-12-07: "Build the 256 swap, including in settings, 128,256
# download preference"): format 141 is AAC in M4A at about 256 kbps, the library's own
# format at twice the rate. YouTube gives it only to a YouTube Music Premium account, and
# only for a song asked for at its YouTube Music address (yt-dlp 2026.09.27's own test
# notes). Never Opus (774), which would be a second format in the library; never a
# conversion. Rule 6 with the owner's word: 141 or 140 as delivered, nothing else.
PREMIUM_FORMAT = "141"
SONG_FORMATS = (DOWNLOAD_FORMAT, PREMIUM_FORMAT)
# The browsers on a Mac whose YouTube sign-in yt-dlp can read (`cookiesfrombrowser`,
# yt-dlp 2026.09.27's SUPPORTED_BROWSERS, those a Mac has).
PREMIUM_BROWSERS = ("safari", "chrome", "firefox", "edge", "brave", "chromium", "opera", "vivaldi")
_BROWSER_NAMES = {
    "safari": "Safari", "chrome": "Google Chrome", "firefox": "Firefox", "edge": "Microsoft Edge",
    "brave": "Brave", "chromium": "Chromium", "opera": "Opera", "vivaldi": "Vivaldi",
}  # fmt: skip


@dataclass(frozen=True)
class Premium:
    """A download made with the owner's YouTube Music Premium sign-in (2026-12-07).

    `browser` is the browser it's read from, by yt-dlp, each time: nothing of the sign-in
    is copied, kept or logged by the engine, and yt-dlp writes no cookies back (it saves
    cookies only to a `cookiefile`, which is never given). `only` is the 256 swap's: format
    141 or nothing, since a song that isn't offered at 256 stays as it is. Otherwise 141
    where it's offered, else 140, as a new song always came."""

    browser: str
    only: bool = False

    def options(self) -> dict[str, Any]:
        wanted = PREMIUM_FORMAT if self.only else f"{PREMIUM_FORMAT}/{DOWNLOAD_FORMAT}"
        return {"format": wanted, "cookiesfrombrowser": (self.browser,)}


def browser_name(browser: str) -> str:
    return _BROWSER_NAMES.get(browser, browser)


def is_format_140(format_id: object) -> bool:
    """Format 140 itself, or one language's format 140 of a video with dubbed sound."""
    text = str(format_id or "")
    return text == DOWNLOAD_FORMAT or _ONE_LANGUAGE_OF_140.fullmatch(text) is not None


SOCKET_TIMEOUT_S = 30

# What yt-dlp's error messages say, lower-cased, checked in this order.
# "rate-limited" and "try again later": what yt-dlp says when YouTube holds back an
# account or a session for up to an hour (yt-dlp 2026.09.27), more likely signed in.
_BOT_CHECK = "not a bot"  # the one of these a sign-in answers
_REFUSED = (
    _BOT_CHECK, "http error 429", "too many requests", "rate-limited", "try again later",
)  # fmt: skip
_UNAVAILABLE = (
    "confirm your age", "age-restricted", "age restricted", "inappropriate for some users",
    "private video", "video unavailable", "this video is unavailable",
    "this video is not available", "has been removed", "been terminated", "your country",
    "geo restrict", "members-only", "members only", "join this channel", "premieres in",
    "live event will begin", "copyright",
)  # fmt: skip
_FORMAT = ("requested format is not available",)
_EMPTY = ("downloaded file is empty",)
_NETWORK = (
    "http error 403", "http error 5", "timed out", "timeout", "connection", "unreachable",
    "name resolution", "getaddrinfo", "ssl", "incompleteread", "remote end closed",
    "unable to download",
)  # fmt: skip

ProgressHook = Callable[[int, int | None], None]


def download_audio(
    video_id: str,
    dest_dir: Path,
    *,
    progress: ProgressHook | None = None,
    premium: Premium | None = None,
) -> tuple[Path, dict[str, Any]]:
    """Download a video's audio as format 140 into `dest_dir` (a folder from
    `fileops.stage_dir`; yt-dlp writes nowhere else, `.part` files included). Returns the
    file and yt-dlp's info; the caller reads the delivered format from
    `info["format_id"]` and never assumes 140.

    Raises YouTubeRefusedError (the queue pauses), VideoUnavailableError (only this job),
    FormatUnavailableError (format 140 not offered), or DownloadError (`network` set for
    network-level failures). Goes through the shared rate limiter.

    A SoundCloud track (`sc:<number>`, 2026-10-12) comes as SoundCloud has it and is
    left in `dest_dir` as AAC in M4A, the library's one format: see `soundcloud_options`.

    With `premium` (2026-12-07) the song is asked for at its YouTube Music address with
    the owner's Premium sign-in: format 141 (256 kbps) where it's offered, else 140, or
    with `premium.only` 141 or nothing (FormatUnavailableError with the reason
    `format_256_unavailable`). When the sign-in can't be read, a new song comes at 128
    kbps as it always did, without it, and the log says why; the 256 swap's download
    (`premium.only`) raises SignInError instead. A SoundCloud track ignores it.

    Without `premium` nobody is signed in, unless the queue says to be
    (`own_requests(sign_in=...)`, 2026-12-26): then it's the same format 140, at the same
    address, with the owner's sign-in, and SignInError when that can't be read.
    """
    soundcloud = is_soundcloud(video_id)
    opts = download_options(Path(dest_dir), progress, deno=not soundcloud)
    if soundcloud:
        opts.update(soundcloud_options())
        return _download(video_id, Path(dest_dir), opts)
    if premium is None:
        return _download(video_id, Path(dest_dir), opts)
    try:
        return _download(video_id, Path(dest_dir), {**opts, **premium.options()}, premium=premium)
    except SignInError as exc:
        if premium.only:
            raise
        # Nothing was fetched yet: the sign-in is read before anything else.
        log.warning("Downloading %s at 128 kbps: %s", video_id, exc.message)
        return _download(video_id, Path(dest_dir), opts)


LINES = (50, 1920)  # the least and the most a picture may be asked for with


def is_picture_height(height: object) -> bool:
    """Whether a picture can be asked for by this height. A size is told by the picture's
    own number of lines, not by the name it goes by: a wide film's 1080p is 1920 across
    and 800 lines down, and an upright video's is 1080 across and 1920 down. (Until
    2026-12-24 only 144, 240, 360, 480, 720 and 1080 were taken, so the video of any song
    that wasn't exactly 16:9 could never be saved.)"""
    whole = isinstance(height, int) and not isinstance(height, bool)
    return whole and LINES[0] <= height <= LINES[1]


def download_video(
    video_id: str,
    dest_dir: Path,
    *,
    height: int,
    fps: int | None = None,
    at_most: bool = False,
    progress: ProgressHook | None = None,
) -> tuple[Path, dict[str, Any]]:
    """Download a video as one MP4 into `dest_dir` (a folder from `fileops.stage_dir`):
    its H.264 picture at exactly `height` (the faster frame rate if `fps` is above 30),
    joined to its format-140 sound. yt-dlp has ffmpeg join the two without converting
    either: a repackage, which rule 6 allows. There's no fallback: a size YouTube
    doesn't offer is FormatUnavailableError, and nothing else is fetched in its place.
    Above 1080 lines only an upright picture is taken, 1080 across at most.
    Returns the file and yt-dlp's info (`format_id` is like "137+140").

    `at_most` is for a video kept outside the library (gaming, news and the like, in
    Downloads): the largest H.264 picture up to `height`, since a channel's videos come
    in whatever sizes they were made. Still H.264 with format-140 sound, or nothing.

    The same errors, rate limiter and staging rule as `download_audio`."""
    if not is_picture_height(height):
        raise YouTubeError(f"{height!r} isn't a picture height.")
    pace = "[fps>30]" if fps is not None and fps > 30 else "[fps<=?30]"
    size = f"[height<={height}]" if at_most else f"[height={height}]"
    if height > 1080:
        size += "[width<=?1080]"
    picture = f"bestvideo[vcodec^=avc1][ext=mp4][protocol=https]{size}{pace}"
    opts = {
        **download_options(Path(dest_dir), progress),
        # A kept video may have dubbed sound: its original language's format 140.
        "format": "/".join(f"{picture}+{sound}" for sound in ORIGINAL_SOUND.split("/"))
        if at_most
        else f"{picture}+{DOWNLOAD_FORMAT}",
        "merge_output_format": "mp4",
    }
    try:
        return _download(video_id, Path(dest_dir), opts)
    except FormatUnavailableError:
        raise FormatUnavailableError(
            f"YouTube doesn't offer {video_id} as a {'picture up to ' if at_most else ''}"
            f"{height}p{'' if at_most else ' picture'} the library keeps "
            "(H.264 in MP4, with the usual sound). No other format is used."
        ) from None


def _download(
    video_id: str, dest: Path, opts: dict[str, Any], *, premium: Premium | None = None
) -> tuple[Path, dict[str, Any]]:
    url = _music_address(video_id) if premium is not None else _address(video_id)
    if not dest.is_dir() or STAGING_DIR not in dest.parts:
        raise ValueError(f"{dest} isn't a folder in _Staging (use fileops.stage_dir)")
    seen: dict[str, bool] = {}
    browser = premium.browser if premium is not None else _sign_in_for(video_id)
    if browser is not None:
        opts = {**opts, "cookiesfrombrowser": (browser,)}

    def run() -> Any:
        with _make_ydl(opts) as ydl:
            if browser is not None:
                _require_sign_in(ydl, browser)
            if premium is not None:
                _watch_for_premium(ydl, seen)
            return ydl.extract_info(url, download=True)

    try:
        info = limiter().call(run)
    except (YouTubePausedError, OfflineError, ReplayMissError, ToolMissingError, SignInError):
        raise
    except Exception as exc:
        problem = download_problem(video_id, exc, signed_in=browser is not None)
        if premium is not None and premium.only and isinstance(problem, FormatUnavailableError):
            problem = _not_at_256(video_id, seen.get("premium"))
        raise problem from exc
    if not isinstance(info, dict):
        raise DownloadError(f"The download of {video_id} gave an answer we can't read.")
    if not is_soundcloud(video_id) and browser is None:
        # A song that came: a click to play needn't wait out the ten minutes. (Signed in, it
        # says nothing of how someone who isn't is answered: 2026-12-26.)
        _answered()
    # The file is named by the id alone (a SoundCloud track's number, without "sc:").
    return _downloaded_file(info, dest, video_id.removeprefix(SOUNDCLOUD_PREFIX)), info


def download_options(
    dest: Path, progress: ProgressHook | None = None, *, deno: bool = True
) -> dict[str, Any]:
    """yt-dlp's options for one download (names checked against yt-dlp 2026.08.19)."""

    def hook(status: dict[str, Any]) -> None:
        if progress is not None and status.get("status") in ("downloading", "finished"):
            done = status.get("downloaded_bytes") or 0
            total = status.get("total_bytes") or status.get("total_bytes_estimate")
            progress(int(done), int(total) if total else None)

    return {
        **_base_options(deno=deno),
        "paths": {"home": str(dest), "temp": str(dest)},
        "outtmpl": {"default": "%(id)s.%(ext)s"},
        "ffmpeg_location": str(tools.require("ffmpeg")),
        "progress_hooks": [hook],
        "postprocessors": [],  # none; yt-dlp's own M4A container fix-up still runs
        "overwrites": False,
        # The file's time is when it was downloaded, not YouTube's Last-Modified date, so
        # a download kept in _Staging for 24 hours isn't cleaned up at once (step 09b).
        # Already off when yt-dlp is used from Python; said here so it stays off.
        "updatetime": False,
    }


def _base_options(*, deno: bool = True) -> dict[str, Any]:
    """What every yt-dlp call shares: format 140 only, deno, our cache folder, quiet.

    `deno`: YouTube needs it (yt-dlp works out a video's address with it). SoundCloud
    doesn't, and isn't made to wait on it or fail for want of it."""
    runtime = {"js_runtimes": {"deno": {"path": str(tools.require("deno"))}}} if deno else {}
    return {
        "format": DOWNLOAD_FORMAT,
        **runtime,
        "cachedir": str(ensure_app_dir(app_dirs().cache) / "yt-dlp"),
        "noplaylist": True,
        "quiet": True,
        "noprogress": True,
        "logger": _YtDlpLog(),
        "socket_timeout": SOCKET_TIMEOUT_S,
    }


@dataclass(frozen=True)
class Stream:
    """Where a video's audio can be played from right now, without saving it."""

    url: str
    headers: dict[str, str]  # what the player must send with its requests
    duration_s: float | None
    # Its thumbs-up count, which comes with the same answer at no extra cost (yt-dlp's
    # `like_count`); None when YouTube hides it.
    likes: int | None = None


@dataclass(frozen=True)
class VideoQuality:
    """One size of a video's picture, as an address to play it from (no sound in it)."""

    height: int  # 1080 for "1080p"
    fps: int
    url: str
    # For a long video's segmented picture (see `video`): what a playlist says of it.
    codec: str | None = None  # "avc1.64001F"
    kbps: float | None = None
    width: int | None = None

    @property
    def label(self) -> str:
        return f"{self.height}p{self.fps}" if self.fps > 30 else f"{self.height}p"


@dataclass(frozen=True)
class Video:
    """A video the app can play: its sound, and its picture in each size on offer."""

    video_id: str
    audio: Stream
    qualities: tuple[VideoQuality, ...]  # the sharpest first
    # A long video: `audio` and every quality are HLS playlists of six-second segments,
    # not whole files, and a picture needs a list written for it to be played (`relay`).
    segmented: bool = False
    sound_codec: str | None = None


def stream(video_id: str, *, fresh: bool = False) -> Stream:
    """The address of a video's format-140 audio, for the app to play (v0.2). Nothing is
    downloaded or written. The address is YouTube's and stops working after a few
    hours, so it's asked for when a song is played, through the shared rate limiter
    (taking its next turn: someone is waiting to hear it).

    A video asked about in the last five minutes isn't asked about again (see
    `_looked_up`): `fresh` says its address has stopped working, and asks anyway.

    Raises the same errors as `download_audio`.

    A long video's sound is given as its segmented (HLS) sound instead: see `video`."""
    info = _looked_up(video_id, fresh=fresh, first=True)
    if is_soundcloud(video_id):
        return _audio_of(video_id, info)
    long = _segmented(video_id, info)
    return long.audio if long is not None else _audio_of(video_id, info)


def video(video_id: str, *, fresh: bool = False) -> Video:
    """A video's sound and its picture sizes, for the app to play together (v0.2).
    Nothing is downloaded or written, and it's one request to YouTube, like `stream`
    (none, when `stream` has just asked about the same video: `fresh` as there).

    Only pictures Apple's player can show are listed: H.264 in MP4, served whole over
    https, which YouTube offers from 144p up to 1080p. Its 1440p and 4K pictures are
    VP9 or AV1 only (H.264 for some old videos), and aren't listed. The first is the
    sharpest, and the most a saved video may be, whatever the picture's shape. Checked
    against yt-dlp 2026.08.19: each entry of `formats` carries `vcodec` ("avc1.640028"),
    `acodec` ("none" for picture only), `ext`, `protocol` ("https" or "m3u8_native"),
    `width`, `height`, `fps`, `tbr` and `url`."""
    info = _looked_up(video_id, fresh=fresh, first=True)
    long = _segmented(video_id, info)
    if long is not None and long.qualities:
        return long
    best: dict[tuple[int, int], tuple[float, str]] = {}
    for found in info.get("formats") or []:
        if not isinstance(found, dict) or not _is_playable_picture(found):
            continue
        key = (int(found["height"]), round(float(found.get("fps") or 0)))
        rate = float(found.get("tbr") or 0)
        if key not in best or rate > best[key][0]:
            best[key] = (rate, found["url"])
    qualities = tuple(
        VideoQuality(height, fps, best[height, fps][1])
        for height, fps in sorted(best, reverse=True)
    )
    return Video(video_id, _audio_of(video_id, info), qualities)


# ---- videos of any kind, and channels (2026-10-07) --------------------------------------
#
# Video Finder searches all of YouTube, not only its music, and a channel's page lists
# what the channel has put up lately. Both are yt-dlp's "flat" listings: one request,
# nothing fetched for each video. Checked against yt-dlp 2026.08.19:
#
# - `ytsearch<N>:<words>` gives `entries`, each with `id`, `title`, `duration` (seconds),
#   `view_count`, `channel`, `channel_id` and `thumbnails` (`url`, `width`, `height`). A
#   search gives no date.
# - `https://www.youtube.com/channel/<id>/videos` gives the channel's `channel`,
#   `channel_follower_count`, `description` and `thumbnails` (its picture, and banners),
#   and `entries` newest first with `id`, `title`, `duration`, `view_count` and, when
#   asked with the extractor argument `youtubetab: approximate_date`, a `timestamp`
#   worked out from YouTube's "3 days ago" (so it's a day, not a minute).

CHANNEL_ID = re.compile(r"UC[A-Za-z0-9_-]{22}")
VIDEOS_MOST = 100


@dataclass(frozen=True)
class VideoResult:
    """A video as a list shows it."""

    video_id: str
    title: str
    channel: str | None
    channel_id: str | None
    duration_s: int | None
    views: int | None
    published: str | None  # the day it came out ("2026-10-01"), when YouTube said
    thumbnail: str | None

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass(frozen=True)
class Channel:
    channel_id: str
    name: str
    followers: int | None
    description: str | None
    thumbnail: str | None
    videos: tuple[VideoResult, ...]


VIDEOS_ONLY = "EgIQAQ%253D%253D"  # the search page's own filter for videos (its `sp`)


def search_videos(query: str, limit: int = 25) -> list[VideoResult]:
    """Videos of any kind that YouTube finds for these words, best first."""
    words = " ".join(query.split())
    if not words:
        raise YouTubeError("Type something to search for first.")
    limit = max(1, min(limit, VIDEOS_MOST))
    # The search page itself, with its "videos only" filter, rather than yt-dlp's
    # `ytsearchN:`: asked this way (and with `approximate_date`) each video comes with
    # the day it came out, worked out from "3 days ago" (checked 2026-10-07).
    url = f"https://www.youtube.com/results?search_query={quote(words)}&sp={VIDEOS_ONLY}"
    raw = _flat(
        "video-search", f"{limit} {words}", url, limit,
        {"youtubetab": {"approximate_date": [""]}},
    )  # fmt: skip
    return [v for v in (_video_result(e) for e in _entries(raw)) if v is not None]


UPLOAD = "MUSIC_VIDEO_TYPE_UGC"  # YouTube Music's own word for a video anyone put up
UPLOAD_LENGTH_S = (60, 900)  # shorter is a clip of a song, longer a set, an album or a loop
SAME_LENGTH_S = 2  # the same words at the same length: the same song, put up again
_NOT_THE_SONG = re.compile(
    r"\b(?:reaction|reacts?|reacting|review|tutorial|lesson|how to|full album|trailer|teaser|"
    r"\d+ ?hours?|slowed|reverb|sped up|nightcore|8d|karaoke|instrumental|behind the scenes)\b",
    re.IGNORECASE,
)


def _searched(text: str) -> list[str]:
    """The words of a search or a name, as they're compared: small letters, no accents,
    no marks, and none of the little words a name may or may not have."""
    return [w for w in compare_key(text).split() if w not in {"the", "a", "an", "and", "of"}]


def search_uploads(query: str, limit: int = 8) -> list[Candidate]:
    """Fans' mashups, remixes and bootlegs, and anything else that was only ever put up as
    a video (2026-12-21, the owner, of "Linkin Park / Slipknot / Eminem - Pulse of a
    Soldier": "why couldnt this song be found"). `search_songs` is the music service's
    list of releases, and a mashup made by a fan isn't one, however well known it is.

    Only videos whose name (or channel) has every word searched for, of a song's length,
    and that aren't about the song (a reaction, a lesson) unless that's what was typed.
    The same song put up again by others comes once: the first, best-named one. Each is
    named as the library would name it (`normalize.upload_name`)."""
    wanted = set(_searched(query))
    if not wanted:
        raise YouTubeError("Type something to search for first.")
    asked_for = {found.lower() for found in _NOT_THE_SONG.findall(query)}
    kept: list[tuple[VideoResult, Candidate]] = []
    for video in search_videos(query, 25):
        length = video.duration_s
        if length is None or not UPLOAD_LENGTH_S[0] <= length <= UPLOAD_LENGTH_S[1]:
            continue
        if not wanted <= set(_searched(f"{video.title} {video.channel or ''}")):
            continue
        if {w.lower() for w in _NOT_THE_SONG.findall(video.title)} - asked_for:
            continue
        if any(
            abs((other.duration_s or 0) - length) <= SAME_LENGTH_S
            and _same_upload(other.title, video.title, wanted)
            for other, _ in kept
        ):
            continue
        artists, title = upload_name(video.title, video.channel)
        kept.append((video, Candidate(
            video_id=video.video_id, title=title, artists=artists, duration_s=length,
            video_type=UPLOAD, thumbnail=video.thumbnail,
        )))  # fmt: skip
    return [candidate for _, candidate in kept[: max(1, limit)]]


def _same_upload(one: str, other: str, wanted: set[str]) -> bool:
    """Whether two uploads of one length are the same song put up twice: apart from what was
    searched for, their names agree too, or one says no more than that."""
    mine, theirs = set(_searched(one)) - wanted, set(_searched(other)) - wanted
    return 2 * len(mine & theirs) >= min(len(mine), len(theirs))


def channel_videos(channel_id: str, limit: int = 50) -> Channel:
    """A channel, and the videos it has put up most lately, newest first."""
    if not CHANNEL_ID.fullmatch(channel_id):
        raise YouTubeError("That isn't a channel's id.")
    limit = max(1, min(limit, VIDEOS_MOST))
    try:
        raw = _flat(
            "channel-videos",
            f"{limit} {channel_id}",
            f"https://www.youtube.com/channel/{channel_id}/videos",
            limit,
            {"youtubetab": {"approximate_date": [""]}},
        )
    except YouTubeError as exc:
        # yt-dlp's own words (2026.12.12, `youtube/_tab.py`). Until 2026-12-29 the owner was told to
        # check the internet connection, which nothing was wrong with.
        said = str(exc.__cause__ or "")
        if "does not have a videos tab" in said:
            raise YouTubeError(
                "This channel has only short videos or live ones, which aren't shown here."
            ) from exc
        if "channel/playlist does not exist" in said:
            raise YouTubeError("This channel isn't there any more.") from exc
        raise
    if not isinstance(raw, dict):
        raise YouTubeError("YouTube gave an answer for that channel that can't be read.")
    name = raw.get("channel") or raw.get("uploader")
    videos = tuple(
        replace(v, channel=v.channel or name, channel_id=v.channel_id or channel_id)
        for v in (_video_result(e) for e in _entries(raw))
        if v is not None
    )
    followers = raw.get("channel_follower_count")
    description = raw.get("description")
    return Channel(
        channel_id=channel_id,
        name=name if isinstance(name, str) and name else channel_id,
        followers=followers if isinstance(followers, int) else None,
        description=description if isinstance(description, str) and description else None,
        thumbnail=_square_picture(raw.get("thumbnails")),
        videos=videos,
    )


# YouTube's own filter for "channels only" on its search page (its `sp` value), as
# yt-dlp is given it. Checked 2026-10-07: the entries are then channels, each with
# `id` (UC…), `channel`, `channel_follower_count` and `thumbnails` whose `url` starts
# "//" with no scheme.
CHANNELS_ONLY = "EgIQAg%253D%253D"


def search_channels(query: str, limit: int = 24) -> list[dict[str, Any]]:
    """Channels YouTube finds for these words, best first: `[{channel_id, name,
    thumbnail, followers}]`. One request."""
    words = " ".join(query.split())
    if not words:
        raise YouTubeError("Type something to search for first.")
    limit = max(1, min(limit, VIDEOS_MOST))
    url = f"https://www.youtube.com/results?search_query={quote(words)}&sp={CHANNELS_ONLY}"
    found = []
    for entry in _entries(_flat("channel-search", f"{limit} {words}", url, limit)):
        channel_id = entry.get("id") if isinstance(entry, dict) else None
        name = entry.get("channel") or entry.get("title") if isinstance(entry, dict) else None
        if not isinstance(channel_id, str) or not CHANNEL_ID.fullmatch(channel_id):
            continue
        if not isinstance(name, str) or not name:
            continue
        followers = entry.get("channel_follower_count")
        picture = _widest_picture(entry.get("thumbnails"))
        if picture and picture.startswith("//"):
            picture = "https:" + picture
        found.append(
            {
                "channel_id": channel_id,
                "name": name,
                "thumbnail": picture,
                "followers": followers if isinstance(followers, int) else None,
            }
        )
    return found


def _flat(
    kind: str, key: str, url: str, most: int, extractor_args: dict[str, Any] | None = None
) -> Any:
    """One flat listing from yt-dlp, through the shared limiter; in replay mode, the
    answer recorded for it."""
    replay = os.environ.get(REPLAY_ENV)
    if replay:
        return read_recording(Path(replay), kind, key)
    opts = _base_options(deno=not kind.startswith("soundcloud"))
    del opts["format"]  # nothing is going to be played or fetched from this
    opts.update(extract_flat="in_playlist", playlistend=most, noplaylist=False, skip_download=True)
    if extractor_args:
        opts["extractor_args"] = extractor_args

    def run() -> Any:
        with _make_ydl(opts) as ydl:
            return ydl.sanitize_info(ydl.extract_info(url, download=False))

    try:
        return limiter().call(run)
    except (YouTubePausedError, OfflineError, ReplayMissError):
        raise
    except Exception as exc:
        log.info("A listing from YouTube failed: %s", exc)
        raise YouTubeError(
            "YouTube couldn't be asked just now. Check the internet connection and try again."
        ) from exc


def _entries(raw: Any) -> list[Any]:
    entries = raw.get("entries") if isinstance(raw, dict) else None
    return entries if isinstance(entries, list) else []


def _day_here(stamp: float) -> str:
    """The day a video was put up, on this computer's own calendar (2026-12-30: it was the day in
    London, so in Brisbane one put up before ten in the morning was a day early on the calendar).
    One known only to the day comes as that day's midnight in London: it's that day anywhere."""
    whole_day = stamp % 86400 == 0
    return datetime.fromtimestamp(stamp, UTC if whole_day else None).strftime("%Y-%m-%d")


def _video_result(entry: Any) -> VideoResult | None:
    if not isinstance(entry, dict):
        return None
    video_id, title = entry.get("id"), entry.get("title")
    if not isinstance(video_id, str) or not VIDEO_ID.fullmatch(video_id):
        return None  # a channel or a playlist among a search's results
    if not isinstance(title, str) or not title:
        return None
    stamp = entry.get("timestamp") or entry.get("release_timestamp")
    published = (
        _day_here(stamp)
        if isinstance(stamp, (int, float)) and not isinstance(stamp, bool)
        else None
    )
    duration, views = entry.get("duration"), entry.get("view_count")
    channel, channel_id = entry.get("channel") or entry.get("uploader"), entry.get("channel_id")
    return VideoResult(
        video_id=video_id,
        title=title,
        channel=channel if isinstance(channel, str) and channel else None,
        channel_id=channel_id if isinstance(channel_id, str) and channel_id else None,
        duration_s=round(duration) if isinstance(duration, (int, float)) else None,
        views=views if isinstance(views, int) and not isinstance(views, bool) else None,
        published=published,
        thumbnail=_list_picture(entry.get("thumbnails")),
    )


LIST_PICTURE_WIDTH = 320  # a list shows a video's picture about 130 points wide


def _list_picture(thumbnails: Any) -> str | None:
    """A video's picture for a line in a list: the smallest one that's still sharp
    there, not the widest (1280 across, a hundred times the pixels the line shows, and
    slow to fetch and draw for a page of them)."""
    found = _pictures(thumbnails)
    enough = [t for t in found if (t.get("width") or 0) >= LIST_PICTURE_WIDTH]
    if enough:
        return min(enough, key=lambda t: t["width"])["url"]
    return _widest_picture(thumbnails)


def _pictures(thumbnails: Any) -> list[dict[str, Any]]:
    return [
        t
        for t in (thumbnails if isinstance(thumbnails, list) else [])
        if isinstance(t, dict) and isinstance(t.get("url"), str)
    ]


def _widest_picture(thumbnails: Any) -> str | None:
    found = _pictures(thumbnails)
    return max(found, key=lambda t: t.get("width") or 0)["url"] if found else None


def _square_picture(thumbnails: Any) -> str | None:
    """A channel's own picture: the biggest square one (the others are its banners)."""
    square = [t for t in _pictures(thumbnails) if t.get("width") and t["width"] == t.get("height")]
    if square:
        return max(square, key=lambda t: t["width"])["url"]
    named = [t for t in _pictures(thumbnails) if t.get("id") == "avatar_uncropped"]
    return named[0]["url"] if named else None


# A video this long is played from YouTube's segmented formats (found 2026-10-07, checked
# against yt-dlp 2026.08.19). Apple's player has to read the whole of an ordinary file
# before it starts, and YouTube sends a large one slowly when asked for it whole (an hour
# of format 140 at about 32 KB/s), so a long video never started. Its HLS formats are
# six-second segments that start in a second or two: `protocol` is "m3u8_native", `url`
# a playlist; sound is format 234 (AAC-LC, about 128 kbps; 233 is the smaller HE-AAC),
# one for each language of a dubbed video ("234-20") with `language_preference` 10 on
# the original; pictures are 269, 229-232 and 270 (H.264, 144p to 1080p), with no sound
# in them. Ten minutes of format 140 is under 10 MB and still arrives at once.
LONG_S = 600
_SEGMENTED_SOUND = {"234": "mp4a.40.2", "233": "mp4a.40.5"}  # the better one first


def _segmented(video_id: str, info: dict[str, Any]) -> Video | None:
    """A long video's segmented sound and pictures, or None: it isn't long, or YouTube
    offers no segmented sound for it (it's then played the ordinary way, as before)."""
    length = info.get("duration")
    if not isinstance(length, int | float) or isinstance(length, bool) or length < LONG_S:
        return None
    formats = [
        f
        for f in info.get("formats") or []
        if isinstance(f, dict)
        and f.get("protocol") == "m3u8_native"
        and isinstance(f.get("url"), str)
        and f["url"].startswith("https://")
    ]
    sound: dict[str, Any] | None = None
    for number in _SEGMENTED_SOUND:
        offered = [f for f in formats if str(f.get("format_id") or "").split("-")[0] == number]
        if offered:
            sound = max(offered, key=lambda f: f.get("language_preference") or 0)
            break
    if sound is None:
        return None
    best: dict[tuple[int, int], dict[str, Any]] = {}
    for found in formats:
        codec = str(found.get("vcodec") or "")
        if not codec.startswith("avc1") or not _is_1080p_at_most(found):
            continue
        key = (int(found["height"]), round(float(found.get("fps") or 0)))
        if key not in best or float(found.get("tbr") or 0) > float(best[key].get("tbr") or 0):
            best[key] = found
    qualities = tuple(
        VideoQuality(
            height,
            fps,
            best[height, fps]["url"],
            codec=str(best[height, fps]["vcodec"]),
            kbps=float(best[height, fps].get("tbr") or 0) or None,
            width=best[height, fps].get("width")
            if isinstance(best[height, fps].get("width"), int)
            else None,
        )
        for height, fps in sorted(best, reverse=True)
    )
    headers = info.get("http_headers")
    likes = info.get("like_count")
    audio = Stream(
        url=sound["url"],
        headers={str(k): str(v) for k, v in headers.items()} if isinstance(headers, dict) else {},
        duration_s=float(length),
        likes=likes
        if isinstance(likes, int) and not isinstance(likes, bool) and likes >= 0
        else None,
    )
    number = str(sound.get("format_id") or "").split("-")[0]
    return Video(video_id, audio, qualities, segmented=True, sound_codec=_SEGMENTED_SOUND[number])


def _is_1080p_at_most(found: dict[str, Any]) -> bool:
    """No bigger than 1080p, by its own two sides: 1920 across and 1080 down, or 1080
    across and 1920 down for an upright one. yt-dlp gives `width` beside `height`."""
    height, width = found.get("height"), found.get("width")
    if not isinstance(height, int):
        return False
    if not isinstance(width, int):
        return height <= 1080
    return max(width, height) <= 1920 and min(width, height) <= 1080


def _is_playable_picture(found: dict[str, Any]) -> bool:
    address = found.get("url")
    return (
        str(found.get("vcodec") or "").startswith("avc1")
        and str(found.get("acodec") or "none") == "none"
        and found.get("ext") == "mp4"
        and found.get("protocol") == "https"
        and _is_1080p_at_most(found)
        and isinstance(address, str)
        and address.startswith("https://")
    )


def _look_up(video_id: str, *, first: bool = False) -> dict[str, Any]:
    """What YouTube says about a video right now (yt-dlp, nothing downloaded). `first`:
    someone is waiting to hear or see it, so it takes the rate limiter's next turn."""
    url = _address(video_id)
    soundcloud = is_soundcloud(video_id)
    # Made here, not inside the limiter: a helper that can't be found is said at once,
    # as itself, and isn't taken for YouTube turning a request away.
    opts = {
        **_base_options(deno=not soundcloud),
        "format": SOUNDCLOUD_PLAY if soundcloud else ORIGINAL_SOUND,
    }
    browser = _sign_in_for(video_id)
    if browser is not None:
        opts["cookiesfrombrowser"] = (browser,)

    def run() -> Any:
        if not soundcloud:
            _not_while_refused()  # refused while this one waited for its turn
        with _make_ydl(opts) as ydl:
            if browser is not None:
                _require_sign_in(ydl, browser)
            return ydl.extract_info(url, download=False)

    try:
        info = limiter().call(run, first=first)
    except (
        YouTubePausedError, YouTubeRefusedError, OfflineError, ReplayMissError, ToolMissingError,
        SignInError,
    ):  # fmt: skip
        raise
    except Exception as exc:
        problem = download_problem(video_id, exc, signed_in=browser is not None)
        if isinstance(problem, YouTubeRefusedError):
            if browser is None:
                _refused_now()  # (signed in, it says nothing of how a click is answered)
            if _queues_own():
                raise problem from exc  # in the queue's words, and whether to sign in
            raise _refusal(problem.wants_sign_in) from exc
        if not soundcloud and isinstance(problem, VideoUnavailableError | FormatUnavailableError):
            if browser is None:
                _answered()
        raise problem from exc
    if not isinstance(info, dict):
        raise DownloadError(f"YouTube gave no address to play {video_id} from.")
    if not soundcloud and browser is None:
        _answered()
    with _recent_lock:
        _recent[video_id, browser] = (time.monotonic(), info)
        for old in [k for k, (at, _) in _recent.items() if time.monotonic() - at > RECENT_S]:
            del _recent[old]
    return info


# A look-up YouTube refused ("Sign in to confirm you're not a bot") is remembered for ten
# minutes (2026-12-23: the owner clicked four songs, each a fresh request, each refused):
# the look-ups in them get the same answer at once, and nothing is sent. It's this internet
# connection that's refused, whichever the video, so asking about the next one only asks
# again. Never worked around (no other client, no trying in a loop; the owner's own sign-in
# answers it for downloads alone: 2026-12-26). Not kept from SoundCloud, nor from the queue,
# which has a rule of its own (`own_requests`).
REFUSED_FOR_S = 600.0
_refused_at: float | None = None
DOWNLOADS_REFUSED = (
    "YouTube asked us to slow down (it wants to check we're not a bot), so downloads "
    "are paused. They carry on by themselves later; nothing is lost."
)
# The service holding this computer back for asking too much (HTTP 429, or an account it
# has rate-limited): no sign-in answers that, only waiting does.
DOWNLOADS_SLOWED = (
    "YouTube asked us to slow down, so downloads are paused. They carry on by themselves "
    "later; nothing is lost."
)
# The check once more, with the owner's sign-in given (2026-12-26).
DOWNLOADS_REFUSED_SIGNED_IN = (
    "YouTube wanted to check we're not a bot even with your sign-in, so downloads are "
    "paused. They carry on by themselves later; nothing is lost."
)
PLAYING_REFUSED = (
    "YouTube wants to check we're not a bot, so it isn't giving out songs to play just now. "
    "It's about this internet connection, not this song. It lifts by itself, sometimes in "
    "minutes, sometimes overnight. Songs in your library play as ever."
)
_own_requests = threading.local()


@contextmanager
def own_requests(sign_in: str | None = None) -> Iterator[None]:
    """Within this (a job of the queue), a look-up is asked for whatever a click was
    answered a moment ago, and a refusal is said in the queue's words: the queue pauses by
    its own rule, which goes by what its own requests were told.

    `sign_in` (2026-12-26): the browser whose YouTube sign-in the job's downloads and
    look-ups are made with, read by yt-dlp each time as Premium's is (`Premium`): the
    service asked for it, and the owner has set one up. Only on this job's own thread, so
    nothing the owner clicks meanwhile is signed in."""
    before = getattr(_own_requests, "yes", False), getattr(_own_requests, "sign_in", None)
    _own_requests.yes, _own_requests.sign_in = True, sign_in
    try:
        yield
    finally:
        _own_requests.yes, _own_requests.sign_in = before


def _queues_own() -> bool:
    return bool(getattr(_own_requests, "yes", False))


def _sign_in_for(video_id: str) -> str | None:
    """The browser to sign in from for this video's request, when the queue has said to
    (`own_requests`). Never for a SoundCloud track: it isn't YouTube that's asked."""
    return None if is_soundcloud(video_id) else getattr(_own_requests, "sign_in", None)


def _refusal(wants_sign_in: bool = False) -> YouTubeRefusedError:
    """YouTube refusing a look-up, in the words of whoever wanted it."""
    said = DOWNLOADS_REFUSED if wants_sign_in else DOWNLOADS_SLOWED
    return YouTubeRefusedError(
        said if _queues_own() else PLAYING_REFUSED, wants_sign_in=wants_sign_in
    )


def _refused_now() -> None:
    global _refused_at
    _refused_at = time.monotonic()
    log.warning("YouTube refused a look-up: none is asked for in the next ten minutes")


def _answered() -> None:
    """YouTube answered about a video, so it isn't refusing us (any more)."""
    global _refused_at
    _refused_at = None


def _not_while_refused() -> None:
    """Raise the refusal of the last ten minutes again, if there was one."""
    at = _refused_at
    if at is None or _queues_own():
        return
    if time.monotonic() - at < REFUSED_FOR_S:
        raise YouTubeRefusedError(PLAYING_REFUSED, sent=False)


RECENT_S = 300.0
_recent: dict[tuple[str, str | None], tuple[float, dict[str, Any]]] = {}  # as `_under_way`
_recent_lock = threading.Lock()


def _looked_up_lately(video_id: str) -> dict[str, Any] | None:
    """What YouTube said about a video in the last five minutes, if it was asked. What it
    told the queue signed in is the queue's alone; the queue may use either."""
    with _recent_lock:
        both = _recent.get((video_id, _sign_in_for(video_id))), _recent.get((video_id, None))
    for found in both:
        if found is not None and time.monotonic() - found[0] <= RECENT_S:
            return found[1]
    return None


class _Asking:
    """A look-up that's under way, for anyone else who wants the same video."""

    def __init__(self) -> None:
        self.done = threading.Event()
        self.info: dict[str, Any] | None = None
        self.error: BaseException | None = None


# By the video and the browser it's signed in from, if it is (`own_requests`): a click never
# waits for the queue's signed-in answer, nor is told what became of the sign-in (2026-12-26).
_under_way: dict[tuple[str, str | None], _Asking] = {}


def _looked_up(video_id: str, *, fresh: bool = False, first: bool = False) -> dict[str, Any]:
    """What YouTube says about a video, asked once for everyone who wants it.

    One video is asked about from several places within moments: the app wants its sound
    (`stream`) and its picture (`video`) to play it, and the engine then wants its sound
    and captions to time the lyrics (`sources`). Each used to be a request of its own,
    one after the other behind the rate limiter, so a video played as itself waited for
    two look-ups before its picture showed. Now:

    - an answer of the last five minutes is used again (YouTube's addresses last hours),
      unless `fresh` says one of them has stopped working;
    - a look-up that's already under way is waited for, not made a second time;
    - for ten minutes after YouTube refused one, the refusal is given again, `fresh` or not
      (`_not_while_refused`).

    Fewer requests reach YouTube, never more."""
    if not fresh:
        lately = _looked_up_lately(video_id)
        if lately is not None:
            return lately
    if not is_soundcloud(video_id):
        _not_while_refused()
    wanted = video_id, _sign_in_for(video_id)
    with _recent_lock:
        asking = _under_way.get(wanted)
        mine = asking is None
        if asking is None:
            asking = _under_way[wanted] = _Asking()
    if not mine:
        asking.done.wait()
        if isinstance(asking.error, YouTubeRefusedError):
            if _queues_own() and not asking.error.sent:  # a click's, held back: ours isn't
                return _looked_up(video_id, fresh=fresh, first=first)
            raise _refusal(asking.error.wants_sign_in) from asking.error  # in this one's words
        if asking.error is not None:
            raise asking.error
        assert asking.info is not None
        return asking.info
    try:
        asking.info = _look_up(video_id, first=first)
        return asking.info
    except BaseException as exc:
        asking.error = exc
        raise
    finally:
        with _recent_lock:
            _under_way.pop(wanted, None)
        asking.done.set()


def _audio_of(video_id: str, info: dict[str, Any]) -> Stream:
    address = info.get("url")
    if not isinstance(address, str) or not address.startswith("https://"):
        raise DownloadError(f"YouTube gave no address to play {video_id} from.")
    if not is_soundcloud(video_id) and not is_format_140(info.get("format_id")):
        raise FormatUnavailableError(f"YouTube doesn't offer {video_id} in the format we play.")
    headers = info.get("http_headers")
    likes = info.get("like_count")
    return Stream(
        url=address,
        headers={str(k): str(v) for k, v in headers.items()} if isinstance(headers, dict) else {},
        duration_s=float(info["duration"])
        if isinstance(info.get("duration"), int | float)
        else None,
        likes=likes
        if isinstance(likes, int) and not isinstance(likes, bool) and likes >= 0
        else None,
    )


# ---- SoundCloud, the second place music comes from (the owner, 2026-10-12) ---------------
#
# yt-dlp reads SoundCloud as it reads YouTube (checked against 2026.09.27 on that day: a
# search by `scsearchN:`, a track by `api.soundcloud.com/tracks/<number>`), so it comes
# through this one gate and its limiter, with nothing new installed. A SoundCloud track's
# id here is "sc:" and its number, and wherever a video's id is taken (`stream`,
# `download_audio`, a download plan) one of those is taken too.

SOUNDCLOUD_PREFIX = "sc:"
SOUNDCLOUD_ID = re.compile(r"sc:[0-9]{1,20}")
# What's downloaded, best first: SoundCloud's own AAC where it has one, else its MP3.
# (Most tracks are offered as 128 kbps MP3 only; its "original file" needs a sign-in,
# and isn't taken.)
SOUNDCLOUD_SOUND = (
    "bestaudio[acodec^=mp4a]/bestaudio[acodec=aac]/"
    "bestaudio[acodec=mp3][protocol^=http]/bestaudio[acodec=mp3]"
)
# What's played: one file a player can read part by part (the MP3 over plain https), else
# whatever there is.
SOUNDCLOUD_PLAY = "bestaudio[acodec=mp3][protocol^=http]/bestaudio[protocol^=http]/bestaudio"
# An MP3 made into AAC is given a little more room than it had, so less is lost twice.
SOUNDCLOUD_KBPS = 160
SOUNDCLOUD_MOST = 50


def is_soundcloud(video_id: object) -> bool:
    """Whether this id is a SoundCloud track's ("sc:" and its number)."""
    return isinstance(video_id, str) and SOUNDCLOUD_ID.fullmatch(video_id) is not None


def _address(video_id: str) -> str:
    """Where yt-dlp finds a video, or a SoundCloud track, by its id."""
    if is_soundcloud(video_id):
        return f"https://api.soundcloud.com/tracks/{video_id.removeprefix(SOUNDCLOUD_PREFIX)}"
    if not isinstance(video_id, str) or not VIDEO_ID.fullmatch(video_id):
        raise YouTubeError(f"{video_id!r} isn't a YouTube video id.")
    return f"https://www.youtube.com/watch?v={video_id}"


def _music_address(video_id: str) -> str:
    """A song's YouTube Music address: format 141 is offered only there (2026-12-07)."""
    _address(video_id)  # the same check of the id
    return f"https://music.youtube.com/watch?v={video_id}"


# ---- the owner's YouTube sign-in (2026-12-07 for Premium; any account since 2026-12-26) --


def premium_check(browser: str, video_id: str) -> dict[str, Any]:
    """Whether `browser`'s YouTube sign-in gets songs, and at 256 kbps: yt-dlp reads the
    sign-in and looks at one song's formats at its YouTube Music address. Nothing is
    downloaded or written; it goes through the shared limiter (rule 8).

    Returns `premium` (whether YouTube saw Premium on the account; None if yt-dlp didn't
    say), and whether that song was offered as format 141 (`offers_256`) and as format 140
    (`offers_128`, 2026-12-26: what an ordinary account is for). Raises SignInError when
    there's no sign-in to read in that browser."""
    if browser not in PREMIUM_BROWSERS:
        raise SignInError(
            f"{browser!r} isn't a browser Bear Media can read a sign-in from. Choose one of: "
            + ", ".join(browser_name(b) for b in PREMIUM_BROWSERS)
            + "."
        )
    url = _music_address(video_id)
    opts = {**_base_options(), "cookiesfrombrowser": (browser,)}
    opts.pop("format")  # nothing is chosen: the formats offered are only looked at
    seen: dict[str, bool] = {}

    def run() -> Any:
        with _make_ydl(opts) as ydl:
            _require_sign_in(ydl, browser)
            _watch_for_premium(ydl, seen)
            return ydl.extract_info(url, download=False, process=False)

    try:
        info = limiter().call(run)
    except (YouTubePausedError, OfflineError, ReplayMissError, ToolMissingError, SignInError):
        raise
    except Exception as exc:
        problem = download_problem(video_id, exc, signed_in=True)
        if isinstance(problem, YouTubeRefusedError):
            raise YouTubeRefusedError(
                f"YouTube turned the sign-in from {browser_name(browser)} away just now: it "
                "wants us to wait. Nothing was changed. Try again later."
            ) from exc
        raise problem from exc
    formats = (info or {}).get("formats") if isinstance(info, dict) else None
    offered = [str(f.get("format_id")) for f in formats or [] if isinstance(f, dict)]
    return {
        "premium": seen.get("premium"),
        "offers_256": PREMIUM_FORMAT in offered,
        "offers_128": any(is_format_140(one) for one in offered),
    }


def _require_sign_in(ydl: Any, browser: str) -> None:
    """Refuse, in plain words, when the browser has no YouTube sign-in to read. yt-dlp
    reads the browser's cookies here, the first time they're needed."""
    name = browser_name(browser)
    try:
        signed_in = bool(ydl.get_info_extractor("Youtube").is_authenticated)
    except Exception as exc:
        # yt-dlp's words name the browser's own folders: never shown or answered, and
        # logged with every path left out (2026-12-24).
        detail = _short_detail(str(exc))
        log.warning(
            "Couldn't read the sign-in from %s: %s", name, re.sub(r'[~/][^\s"\']*', "…", detail)
        )
        if browser == "safari" and re.search(r"not permitted|permission", detail, re.I):
            hint = (
                " macOS keeps Safari's files private: allow Bear Media under System Settings "
                "→ Privacy & Security → Full Disk Access, or choose another browser."
            )
        elif re.search(r"could not find|no such file|not found", detail, re.I):
            hint = (
                f" There's no sign-in of {name}'s saved on this Mac: check that it's the "
                "browser you sign in to YouTube with, and that it has been opened."
            )
        else:
            hint = f" Check that {name} is the browser you sign in to YouTube with."
        raise SignInError(
            f"Bear Media couldn't read your YouTube sign-in from {name}.{hint}"
        ) from exc
    if not signed_in:
        keychain = ""
        if browser not in ("safari", "firefox"):
            # A Chromium browser's cookies are locked with a password in the Keychain; if
            # macOS's question is answered Deny, yt-dlp reads them as no sign-in at all.
            keychain = (
                f" If it is, macOS may have kept Bear Media from reading it: when it asks to "
                f'use "{name} Safe Storage" in your keychain, choose Always Allow.'
            )
        raise SignInError(
            f"{name} isn't signed in to YouTube. Open music.youtube.com in {name} and sign in "
            "(for songs at 256 kbps, with the account that has YouTube Music Premium), then "
            f"check again in Settings → Plugins → Downloads.{keychain}"
        )


def _without_home(text: str) -> str:
    """`text` with the owner's home folder said as "~", so no error shows their name."""
    home = str(Path.home())
    return text.replace(home, "~") if home not in ("", "/") else text


def _watch_for_premium(ydl: Any, seen: dict[str, bool]) -> None:
    """Note whether YouTube saw Premium on the sign-in. yt-dlp works it out from YouTube's
    own page and keeps it to itself (`_is_premium_subscriber`, yt-dlp 2026.09.27), so its
    check is wrapped. A yt-dlp without it leaves `seen` empty: then a song not offered at
    256 is only that song's problem."""
    try:
        extractor = ydl.get_info_extractor("Youtube")
        own = extractor._is_premium_subscriber
    except Exception:
        return
    if not callable(own):
        return

    def noted(initial_data: Any) -> Any:
        answer = own(initial_data)
        seen["premium"] = bool(answer)
        return answer

    extractor._is_premium_subscriber = noted


def _not_at_256(video_id: str, saw_premium: bool | None) -> Exception:
    """Format 141 wasn't offered. Always this song's problem: yt-dlp's own reading of
    Premium (YouTube's logo on the page) misses an account with YouTube Music Premium
    alone, so it's only said, never acted on. Songs in a row not offered at 256 hold the
    swap instead (`queue.SWAP_MISSES_TO_HOLD`)."""
    hint = " (YouTube didn't show Premium on the account signed in)" if saw_premium is False else ""
    return FormatUnavailableError(
        f"YouTube Music didn't offer {video_id} at 256 kbps (format 141){hint}. It stays as "
        "it is; no other format is used.",
        reason="format_256_unavailable",
    )


def soundcloud_options() -> dict[str, Any]:
    """What a SoundCloud download adds to `download_options`: its sound as SoundCloud
    has it, then **made into AAC in M4A, the one format the library keeps** (the owner,
    2026-10-12: "provide a converter so all songs end up as the same format"; contract
    rule 6's exception). yt-dlp does it itself with ffmpeg, in the staging folder it was
    given and nowhere else: SoundCloud's own AAC is only repackaged, untouched; an MP3 is
    converted, which can't add anything to it and loses a little, and is the price of
    one format."""
    return {
        "format": SOUNDCLOUD_SOUND,
        "postprocessors": [
            {
                "key": "FFmpegExtractAudio",
                "preferredcodec": "m4a",
                "preferredquality": str(SOUNDCLOUD_KBPS),
            }
        ],
    }


def soundcloud_search(query: str, limit: int = 25) -> list[Candidate]:
    """Tracks SoundCloud finds for these words, best first, in the Candidate shape: the
    id is "sc:" and the track's number, the artist is who uploaded it (SoundCloud has
    no other), and there's no album and no explicit mark."""
    words = " ".join(query.split())
    if not words:
        raise YouTubeError("Type something to search for first.")
    limit = max(1, min(limit, SOUNDCLOUD_MOST))
    raw = _flat("soundcloud-search", f"{limit} {words}", f"scsearch{limit}:{words}", limit)
    return [c for c in (_soundcloud_candidate(e) for e in _entries(raw)) if c is not None]


def soundcloud_track(video_id: str) -> Candidate | None:
    """One SoundCloud track by its id, as `soundcloud_search` would give it; None if
    SoundCloud doesn't have it any more."""
    try:
        return _soundcloud_candidate(_looked_up(video_id))
    except VideoUnavailableError:
        return None


def _soundcloud_candidate(entry: Any) -> Candidate | None:
    if not isinstance(entry, dict):
        return None
    number, title = str(entry.get("id") or ""), entry.get("title")
    if not number.isdigit() or not isinstance(title, str) or not title.strip():
        return None  # a playlist or a person among a search's results
    uploader, duration = entry.get("uploader"), entry.get("duration")
    plays = entry.get("view_count")
    stamp = entry.get("timestamp")
    pictures = [
        p for p in entry.get("thumbnails") or []
        if isinstance(p, dict) and isinstance(p.get("url"), str) and p["url"].startswith("https://")
    ]  # fmt: skip
    # The 500-pixel square is the largest SoundCloud makes besides the original file.
    best = max(
        pictures,
        key=lambda p: (p.get("id") == "t500x500", min(int(p.get("width") or 0), 500)),
        default=None,
    )
    return Candidate(
        video_id=f"{SOUNDCLOUD_PREFIX}{number}",
        title=" ".join(title.split()),
        artists=(uploader.strip(),) if isinstance(uploader, str) and uploader.strip() else (),
        duration_s=round(duration) if isinstance(duration, int | float) else None,
        year=datetime.fromtimestamp(stamp, UTC).strftime("%Y")
        if isinstance(stamp, int | float) and not isinstance(stamp, bool)
        else None,
        thumbnail=best["url"] if best is not None else None,
        plays=_count(plays) if isinstance(plays, int) and not isinstance(plays, bool) else None,
    )


def _count(number: int) -> str:
    """A count as the music service writes its own: 738, 1.7K, 24M."""
    for size, letter in ((1_000_000_000, "B"), (1_000_000, "M"), (1_000, "K")):
        if number >= size:
            short = number / size
            if short >= 10:
                return f"{short:.0f}{letter}"
            return f"{short:.1f}".rstrip("0").rstrip(".") + letter
    return str(number)


def _soundcloud_problem(low: str, detail: str) -> Exception:
    """The engine's error for what yt-dlp raised about a SoundCloud track. Nothing here
    pauses the queue: SoundCloud turning one request away says nothing of YouTube."""
    if any(s in low for s in ("404", "not found", "unable to find", "unavailable", "your country",
                              "geo restrict", "private", "removed")):  # fmt: skip
        return VideoUnavailableError(
            "SoundCloud doesn't have that track any more, or not for this country."
        )
    if any(s in low for s in _FORMAT):
        return FormatUnavailableError(
            "SoundCloud doesn't offer that track as sound the app can take (its own AAC or "
            "MP3). Nothing else is used."
        )
    if any(s in low for s in _EMPTY):
        return DownloadError("The download from SoundCloud came back empty.")
    if any(s in low for s in (*_NETWORK, *_REFUSED)):
        return DownloadError(f"SoundCloud couldn't be reached just now: {detail}", network=True)
    return DownloadError(
        _perhaps_the_downloader(f"The download from SoundCloud didn't work: {detail}", low)
    )


# ---- playlists for imports: SoundCloud's, and the owner's own on YouTube (2026-12-23) ------
#
# The owner, 2026-12-23, asked to finish the imports, choosing both of these by name.
#
# **A SoundCloud playlist (a "set", an album or an EP) by its link**, public or by its
# private share link. Checked against yt-dlp 2026.09.27 with a public set: read flat, a
# set gives its `title`, `album_type` ("playlist", "album", "ep") and `entries`, each only
# a track's `id` and an address, with no name: SoundCloud sends the first few tracks whole
# and the rest as numbers, and yt-dlp names none of them. So each track is then looked up
# as `soundcloud_track` does, one turn of the limiter apiece: the same pace as a search.
#
# **The owner's own YouTube playlists, with their YouTube sign-in** (the one set up for
# 256 kbps in Settings → Downloads, 2026-12-07: `Premium`). yt-dlp reads the browser's
# own sign-in, as it does for a download (`cookiesfrombrowser`); nothing of it is copied,
# kept or logged here, and no cookie is written. Their playlists are YouTube's page of
# them (`/feed/playlists`), and Liked Music is the list YouTube keeps as `LM`. Read flat,
# a playlist's entries are videos: `id`, `title`, `duration` and the `channel` it's on.
# A song's own ("Artist - Topic") gives its artist; anything else is named as an upload
# is (`normalize.upload_name`). None of it is the song as YouTube Music lists it (no
# album, no kind of video), so each is looked for, as a Spotify playlist's songs are;
# the video's id comes with it, so a song the owner downloaded from it is known at once.
# Not tried with a real sign-in when written: there was none to try with.

SOUNDCLOUD_PAGE_HOSTS = frozenset({"soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"})
SOUNDCLOUD_SHARE_HOSTS = frozenset({"on.soundcloud.com"})  # the apps' short share links
SOUNDCLOUD_SET = re.compile(r"/[\w-]+/sets/[\w:-]+(?:/[\w-]+)?/?")
SOUNDCLOUD_PLAYLIST_MOST = 100  # tracks read from one: each is a look-up of its own
ACCOUNT_PLAYLISTS_MOST = 200
LIKED_MUSIC = "LM"
TOPIC = " - Topic"


def soundcloud_playlist_address(link: str) -> str:
    """The address of the SoundCloud playlist a link points at, or a plain error."""
    text = link.strip()
    if not text:
        raise YouTubeError("Paste a playlist's link first.")
    url = split_url(text if "://" in text else "https://" + text)
    host = (url.hostname or "").lower()
    if host in SOUNDCLOUD_SHARE_HOSTS and url.path.strip("/"):
        return f"https://on.soundcloud.com{url.path}"  # yt-dlp follows it to the set
    if host not in SOUNDCLOUD_PAGE_HOSTS:
        raise YouTubeError("That isn't a SoundCloud link.")
    if not SOUNDCLOUD_SET.fullmatch(url.path):
        raise YouTubeError(
            "That link is to a track or a person, not a playlist. Open the playlist (or "
            "album) on SoundCloud, then Share → Copy link."
        )
    return f"https://soundcloud.com{url.path.rstrip('/')}"


def soundcloud_playlist(
    link: str, *, progress: Callable[[int, int], None] | None = None
) -> tuple[str, list[dict[str, Any]], bool, int]:
    """A SoundCloud playlist as an import: (its name, its tracks, whether it's longer
    than was read, how many of its tracks SoundCloud wouldn't give just now). Each track
    carries its SoundCloud track as its `candidate`. One request for the list, and one for
    each track (`progress` is told after each)."""
    address = soundcloud_playlist_address(link)
    try:
        raw = _flat("soundcloud-playlist", address, address, SOUNDCLOUD_PLAYLIST_MOST + 1)
    except YouTubeError:
        raise YouTubeError(
            "SoundCloud wouldn't show that playlist. It has to be public, or shared by its "
            "private link (Share → Copy link)."
        ) from None
    # Each track by its number, with the address SoundCloud's list gave it: a private
    # track of a private playlist may be named with the playlist's own secret part.
    listed: dict[str, str | None] = {}
    for entry in _entries(raw):
        if isinstance(entry, dict) and str(entry.get("id") or "").isdigit():
            url = entry.get("url")
            listed.setdefault(str(entry["id"]), url if _secret_address(url) else None)
    more = len(listed) > SOUNDCLOUD_PLAYLIST_MOST
    numbers = list(listed)[:SOUNDCLOUD_PLAYLIST_MOST]
    is_album = isinstance(raw, dict) and raw.get("album_type") in ("album", "ep", "compilation")
    title = raw.get("title") if isinstance(raw, dict) else None
    name = " ".join(title.split()) if isinstance(title, str) and title.strip() else "Playlist"
    tracks: list[dict[str, Any]] = []
    missed: YouTubeError | DownloadError | None = None
    unread = in_a_row = 0
    for done, number in enumerate(numbers):
        secret = listed[number]
        try:
            found = _soundcloud_listed(number, secret)
        except (YouTubePausedError, OfflineError, ReplayMissError):
            raise
        except (YouTubeError, DownloadError) as exc:
            # One track SoundCloud wouldn't give just now (it asked us to slow down, or
            # timed out) leaves that one out, not the rest.
            log.warning("SoundCloud: track %s of a playlist couldn't be read: %s", number, exc)
            missed, found = missed or exc, None
            unread, in_a_row = unread + 1, in_a_row + 1
            if in_a_row >= SOUNDCLOUD_REFUSALS_TO_STOP:
                # It's refusing them all: the rest aren't asked for, and are said to be unread.
                unread += len(numbers) - done - 1
                break
        else:
            in_a_row = 0
        if found is not None:
            # "The Royal Concept - Gimme Twice", uploaded by The Royal Concept: named as an
            # upload is, so the song is looked for by its own title.
            artists, titled = upload_name(found.title, found.artists[0] if found.artists else None)
            track = {
                "title": titled or found.title,
                "artists": list(artists or found.artists),
                "album": name if is_album else None,
                "duration_s": found.duration_s,
                "is_explicit": None,
            }
            # A private track is only read through the playlist's secret part, which a
            # download doesn't have: it's looked for by its name, as a locked one is.
            if found.video_type != SOUNDCLOUD_LOCKED and secret is None:
                track["candidate"] = found.to_dict()
            tracks.append(track)
        if progress is not None:
            progress(done + 1, len(numbers))
    if not tracks and missed is not None:
        raise missed
    return name, tracks, more, unread


def _secret_address(url: object) -> bool:
    """A SoundCloud track's address carrying a private playlist's secret part."""
    if not isinstance(url, str) or "secret_token=" not in url:
        return False
    host = (split_url(url).hostname or "").lower()
    return host == "soundcloud.com" or host.endswith(".soundcloud.com")


SOUNDCLOUD_REFUSALS_TO_STOP = 5  # of a playlist's tracks, one after another: the reading stops
SOUNDCLOUD_LOCKED = "SOUNDCLOUD_DRM"  # a track SoundCloud only plays locked (DRM)


def _soundcloud_listed(number: str, address: str | None = None) -> Candidate | None:
    """One track of a SoundCloud playlist, named. A label's release is often only played
    locked (DRM), or only as a 30-second preview, which `soundcloud_track` can't take:
    its names are still read (formats aren't chosen), and it's marked
    `SOUNDCLOUD_LOCKED`, to be looked for by name and never downloaded from SoundCloud.
    None for a track SoundCloud doesn't have any more, or won't show. `address` is the
    one the playlist gave a private track, with its secret part. Recorded for replay as
    `soundcloud-track`, by its number."""
    video_id = f"{SOUNDCLOUD_PREFIX}{number}"
    replay = os.environ.get(REPLAY_ENV)
    if replay:
        info = read_recording(Path(replay), "soundcloud-track", number)
    else:
        opts = {**_base_options(deno=False), "ignore_no_formats_error": True}
        del opts["format"]

        def run() -> Any:
            with _make_ydl(opts) as ydl:
                return ydl.sanitize_info(
                    ydl.extract_info(address or _address(video_id), download=False, process=False)
                )

        try:
            info = limiter().call(run)
        except (YouTubePausedError, OfflineError, ReplayMissError):
            raise
        except Exception as exc:
            problem = download_problem(video_id, exc)
            if isinstance(problem, VideoUnavailableError):
                return None
            raise problem from exc
    found = _soundcloud_candidate(info)
    if found is None:
        return None
    formats = info.get("formats") if isinstance(info, dict) else None
    # A 30-second preview (all SoundCloud lets anyone hear of some tracks) isn't the song.
    open_sound = any(
        isinstance(f, dict)
        and not f.get("has_drm")
        and f.get("url")
        and "preview" not in str(f.get("format_id") or "")
        for f in formats or []
    )
    return found if open_sound else replace(found, video_type=SOUNDCLOUD_LOCKED)


def account_playlists(browser: str) -> list[dict[str, Any]]:
    """The playlists of the account signed in to YouTube in `browser`, Liked Music first:
    `[{id, name}]`. One request."""
    raw = _flat_signed_in(
        "account-playlists", "feed", "https://www.youtube.com/feed/playlists", browser,
        ACCOUNT_PLAYLISTS_MOST,
    )  # fmt: skip
    lists = [{"id": LIKED_MUSIC, "name": "Liked Music"}]
    for entry in _entries(raw):
        if not isinstance(entry, dict):
            continue
        number = entry.get("id")
        if not isinstance(number, str) or not PLAYLIST_ID.fullmatch(number):
            continue
        if number in (LIKED_MUSIC, "LL", "WL") or any(found["id"] == number for found in lists):
            continue  # Liked Music is first already; liked videos and Watch Later aren't music
        title = entry.get("title")
        named = " ".join(title.split()) if isinstance(title, str) else ""
        lists.append({"id": number, "name": named or "Playlist"})
    return lists


def account_playlist(browser: str, playlist_id: str) -> tuple[str, list[dict[str, Any]], bool]:
    """One of the owner's YouTube playlists (or Liked Music, `LM`), read with their
    sign-in: (its name, its videos as import tracks, whether it's longer than was read).
    One request for every hundred videos, as one listing."""
    if not PLAYLIST_ID.fullmatch(playlist_id):
        raise YouTubeError("That isn't a playlist's id.")
    raw = _flat_signed_in(
        "account-playlist", playlist_id, f"https://www.youtube.com/playlist?list={playlist_id}",
        browser, PLAYLIST_MOST + 1,
    )  # fmt: skip
    entries = [entry for entry in _entries(raw) if isinstance(entry, dict)]
    tracks = [track for track in map(_account_track, entries[:PLAYLIST_MOST]) if track]
    title = raw.get("title") if isinstance(raw, dict) else None
    if playlist_id == LIKED_MUSIC:
        name = "Liked Music"
    else:
        name = " ".join(title.split()) if isinstance(title, str) and title.strip() else "Playlist"
    return name, tracks, len(entries) > PLAYLIST_MOST


def _account_track(entry: dict[str, Any]) -> dict[str, Any] | None:
    """One video of a playlist read flat, as an import track carrying its video."""
    video_id, title = entry.get("id"), entry.get("title")
    if not isinstance(video_id, str) or not VIDEO_ID.fullmatch(video_id):
        return None
    if (
        not isinstance(title, str)
        or not title.strip()
        or title in ("[Private video]", "[Deleted video]")
    ):
        return None  # fmt: skip
    channel = entry.get("channel") or entry.get("uploader")
    channel = channel if isinstance(channel, str) else ""
    if channel.endswith(TOPIC):  # a song's own: its title is the song's, its channel the artist
        artists, named = (channel.removesuffix(TOPIC).strip(),), " ".join(title.split())
    else:
        artists, named = upload_name(title, channel or None)
    duration = entry.get("duration")
    seconds = (
        round(duration)
        if isinstance(duration, int | float) and not isinstance(duration, bool) and duration > 0
        else None
    )
    if not channel.endswith(TOPIC):
        seconds = None  # a music video's length isn't its song's (an intro, an ending)
    return {
        "title": named,
        "artists": [name for name in artists if name],
        "album": None,
        "duration_s": seconds,
        "is_explicit": None,
        # The video itself, by its id: no kind is said, so the song is still looked for.
        "candidate": {
            "video_id": video_id,
            "title": named,
            "artists": list(artists),
            "duration_s": seconds,
        },  # fmt: skip
    }


def _flat_signed_in(kind: str, key: str, url: str, browser: str, most: int) -> Any:
    """One flat listing from yt-dlp with the owner's YouTube sign-in, read from `browser`
    by yt-dlp itself, through the shared limiter; in replay mode, the answer recorded for
    it. A browser with no sign-in to read is a `SignInError` in plain words."""
    if browser not in PREMIUM_BROWSERS:
        raise SignInError("Set up your YouTube sign-in first, in Settings → Plugins → Downloads.")
    replay = os.environ.get(REPLAY_ENV)
    if replay:
        return read_recording(Path(replay), kind, key)
    opts = _base_options()
    del opts["format"]  # nothing is going to be played or fetched from this
    opts.update(
        extract_flat="in_playlist", playlistend=most, noplaylist=False, skip_download=True,
        cookiesfrombrowser=(browser,),
    )  # fmt: skip

    def run() -> Any:
        with _make_ydl(opts) as ydl:
            _require_sign_in(ydl, browser)
            return ydl.sanitize_info(ydl.extract_info(url, download=False))

    try:
        return limiter().call(run)
    except (YouTubePausedError, OfflineError, ReplayMissError, SignInError, ToolMissingError):
        raise
    except Exception as exc:
        log.info("A signed-in listing from YouTube failed: %s", _without_home(str(exc)))
        raise YouTubeError(
            "YouTube wouldn't show that list with your sign-in. Check that the browser is "
            "still signed in to YouTube, and try again."
        ) from exc


# ---- the videos on any web page (2026-10-17) ----------------------------------------------
#
# The owner, 2026-10-17: "Under Media discovery, add in a "URL" which would get the video
# from the page from any website, shows which videos are on the page, once selected and
# quality are selected. use yt-dlp engine to download". yt-dlp knows a great many sites,
# and reads any other page's own players (its "generic" reader). Checked against yt-dlp
# 2026.09.27 with pages made on this computer:
#
# - A page with one video gives that video (`_type` "video", or none): `title`,
#   `duration`, `thumbnail`, `webpage_url`, `extractor_key` and `formats`, each with
#   `format_id`, `ext`, `protocol`, `url`, and where the site says them `height`,
#   `width`, `fps`, `vcodec` and `acodec` ("none": picture only, or sound only),
#   `filesize` or `filesize_approx`, `tbr` and `format_note`. A plain <video> says no
#   size, codec or height.
# - A page with several gives `_type` "playlist" and `entries`. Read flat (`extract_flat`
#   "in_playlist"), the page's own <video>s come whole, each with its `playlist_index`;
#   a player from another site comes as a link only (`_type` "url", `url`, `ie_key`), and
#   nothing of it is asked for until it's chosen. A YouTube player is one of those
#   (`ie_key` "Youtube").
# - Asked again with `playlist_items` set to one of those places, the page gives that
#   video alone; `process_ie_result(info, download=True)` then downloads the answer
#   already in hand, so where it's from is looked at before anything is fetched.
#
# What's from YouTube or SoundCloud is never downloaded here (rule 8: through the queue
# only): a YouTube video is named with its id, for the app's Download, which queues it.

PAGE_MOST = 50  # videos listed from one page
PAGE_QUALITIES_MOST = 12
YOUTUBE_HOSTS = ("youtube.com", "youtu.be", "youtube-nocookie.com", "googlevideo.com", "ytimg.com")
SOUNDCLOUD_HOSTS = ("soundcloud.com", "sndcdn.com")
_YOUTUBE_LINK = re.compile(
    r"(?:[?&]v=|/embed/|/shorts/|/live/|/v/|youtu\.be/)([A-Za-z0-9_-]{11})(?![A-Za-z0-9_-])"
)
# A quality as `page_videos` gives it (a format selector of yt-dlp's): checked when it
# comes back, so nothing else is handed to yt-dlp as one.
_PAGE_QUALITY = re.compile(r"[A-Za-z0-9_.+\-/\[\]<=>*!?^$~:,]{1,400}")
_HEIGHT_IN = re.compile(r"(?<![0-9])(2160|1440|1080|720|540|480|360|240|144)[pP](?![0-9A-Za-z])")
_PLAYLIST_TYPES = ("playlist", "multi_video")
_LINK_TYPES = ("url", "url_transparent")


class PageStopped(DownloadError):
    """A video's download from a page was stopped (the owner, or the engine closing)."""


def _host(url: str) -> str:
    return (split_url(url).hostname or "").lower().rstrip(".")


def _one_of(host: str, domains: tuple[str, ...]) -> bool:
    return any(host == d or host.endswith("." + d) for d in domains)


def _on_this_computer(host: str) -> bool:
    if host == "localhost":
        return True
    try:
        return ipaddress.ip_address(host.strip("[]")).is_loopback
    except ValueError:
        return False


def page_address(url: str) -> str:
    """`url`, if it's a web address (http or https) a page's videos may be read from.
    YouTubeError otherwise. In replay mode (every test) only an address on this computer,
    or YouTube's or SoundCloud's (answered from recordings, or not read at all), is
    taken: ReplayMissError for any other."""
    address = url.strip() if isinstance(url, str) else ""
    host = _host(address)
    if split_url(address).scheme not in ("http", "https") or not host:
        raise YouTubeError(
            "That isn't a web address. Paste one that starts with http:// or https://."
        )
    replay = os.environ.get(REPLAY_ENV)
    if (
        replay
        and not _on_this_computer(host)
        and not _one_of(host, YOUTUBE_HOSTS + SOUNDCLOUD_HOSTS)
    ):
        raise ReplayMissError("Replay mode: only a page on this computer is read.")
    return address


def youtube_id_in(url: str) -> str | None:
    """The YouTube video an address is of (a watch page, a short link, a player), if it's
    YouTube's and names one."""
    if not _one_of(_host(url), YOUTUBE_HOSTS):
        return None
    found = _YOUTUBE_LINK.search(url)
    return found[1] if found else None


def _is_service(key: Any, url: Any) -> str | None:
    """ "youtube" or "soundcloud" for what's theirs (by yt-dlp's reader, or its address)."""
    name = str(key or "").lower()
    host = _host(url) if isinstance(url, str) else ""
    if name.startswith("youtube") or _one_of(host, YOUTUBE_HOSTS):
        return "youtube"
    if name.startswith("soundcloud") or _one_of(host, SOUNDCLOUD_HOSTS):
        return "soundcloud"
    return None


def page_videos(url: str) -> dict[str, Any]:
    """The videos on a web page, for the owner to choose one: `{"title", "videos", "note"}`.
    Nothing is downloaded. One request to the page through the shared rate limiter (its
    next turn: someone is waiting); a player from another site on it isn't asked about
    until it's chosen (`page_videos` with its address). A YouTube address is one look-up
    of that video (`_looked_up`), for the queue to download; a SoundCloud one isn't read.

    Each video: `url` (what it's asked for by again), `item` (its place on that page, for
    one with no address of its own), `title`, `duration_s`, `thumbnail`, `site`,
    `qualities` (None: not read yet), `service` ("youtube", "soundcloud" or None) and
    `video_id` (YouTube's)."""
    address = page_address(url)
    host = _host(address)
    if _one_of(host, SOUNDCLOUD_HOSTS):
        return {"title": None, "videos": [], "note": "SoundCloud's tracks are found and "
                "downloaded in Music Finder, not here."}  # fmt: skip
    if _one_of(host, YOUTUBE_HOSTS):
        video_id = youtube_id_in(address)
        if video_id is None:
            return {"title": None, "videos": [], "note": "That's a page of YouTube's, not "
                    "one video: find what you want in Video Finder."}  # fmt: skip
        info = _looked_up(video_id, first=True)
        found = _service_video(info, address, "youtube")
        found["video_id"] = video_id
        return {"title": found["title"], "videos": [found], "note": None}
    raw = _read_page(address)
    if not isinstance(raw, dict):
        raise YouTubeError("That page gave nothing that could be read.")
    return read_page(raw, address)


def _read_page(address: str) -> Any:
    """yt-dlp's flat reading of a page (see above), through the shared limiter. In replay
    mode, an address on this computer is read for real (a test's own page), and a
    recording is used if there is one."""
    replay = os.environ.get(REPLAY_ENV)
    if replay:
        recorded = recording_path(Path(replay), "webpage", address)
        if recorded.is_file():
            return read_recording(Path(replay), "webpage", address)
    opts = _page_options()
    opts.update(extract_flat="in_playlist", playlistend=PAGE_MOST, noplaylist=False,
                skip_download=True)  # fmt: skip
    limiter().wait(first=True)
    try:
        with _make_page_ydl(opts, address) as ydl:
            return ydl.sanitize_info(ydl.extract_info(address, download=False))
    except (ReplayMissError, ToolMissingError):
        raise
    except Exception as exc:
        raise _page_problem(exc, address) from exc


def read_page(raw: dict[str, Any], address: str) -> dict[str, Any]:
    """What `page_videos` gives for yt-dlp's reading of a page at `address`."""
    videos: list[dict[str, Any]] = []
    if raw.get("_type") in _PLAYLIST_TYPES:
        for place, entry in enumerate(raw.get("entries") or [], start=1):
            if len(videos) >= PAGE_MOST:
                break
            if not isinstance(entry, dict):
                continue
            if entry.get("_type") in _LINK_TYPES:
                linked = _linked_video(entry)
                if linked is not None:
                    videos.append(linked)
                continue
            item = entry.get("playlist_index")
            item = item if isinstance(item, int) and not isinstance(item, bool) else place
            videos.append(_whole_video(entry, address, item))
        title = raw.get("title")
    elif raw.get("_type") in _LINK_TYPES:
        linked = _linked_video(raw)
        videos = [linked] if linked is not None else []
        title = raw.get("title")
    else:
        videos = [_whole_video(raw, address, None)]
        title = videos[0]["title"]
    note = None
    if not videos:
        note = "No video was found on that page."
    elif any(v["service"] == "soundcloud" for v in videos):
        note = "SoundCloud's tracks are found and downloaded in Music Finder, not here."
    return {"title": title if isinstance(title, str) and title.strip() else None,
            "videos": videos, "note": note}  # fmt: skip


def _text(value: Any) -> str | None:
    return " ".join(value.split()) if isinstance(value, str) and value.strip() else None


def _seconds(value: Any) -> float | None:
    if isinstance(value, int | float) and not isinstance(value, bool) and 0 < value < 1e15:
        return float(value)
    return None


def _picture(info: dict[str, Any]) -> str | None:
    found = _widest_picture(info.get("thumbnails")) or info.get("thumbnail")
    return found if isinstance(found, str) and found.startswith(("http://", "https://")) else None


# yt-dlp's readers of any page at all, as `extractor_key` names them.
PLAIN_PAGES = ("generic", "html5mediaembed")


def _site(info: dict[str, Any], address: str) -> str | None:
    key = info.get("extractor_key") or info.get("ie_key")
    if isinstance(key, str) and key and key.lower() not in PLAIN_PAGES:
        return key
    return _host(address).removeprefix("www.") or None


def _service_video(info: dict[str, Any], address: str, service: str) -> dict[str, Any]:
    return {
        "url": address, "item": None, "title": _text(info.get("title")),
        "duration_s": _seconds(info.get("duration")), "thumbnail": _picture(info),
        "site": "YouTube" if service == "youtube" else "SoundCloud", "qualities": None,
        "service": service, "video_id": None,
    }  # fmt: skip


def _linked_video(entry: dict[str, Any]) -> dict[str, Any] | None:
    """A player from another site on a page: only its address and what the page said."""
    link = entry.get("url")
    if not isinstance(link, str) or split_url(link).scheme not in ("http", "https"):
        return None
    service = _is_service(entry.get("ie_key"), link)
    found = {
        "url": link, "item": None, "title": _text(entry.get("title")),
        "duration_s": _seconds(entry.get("duration")), "thumbnail": _picture(entry),
        "site": _site(entry, link), "qualities": None, "service": service, "video_id": None,
    }  # fmt: skip
    if service == "youtube":
        found["site"] = "YouTube"
        video_id = youtube_id_in(link) or entry.get("id")
        good = isinstance(video_id, str) and VIDEO_ID.fullmatch(video_id)
        found["video_id"] = video_id if good else None
    elif service == "soundcloud":
        found["site"] = "SoundCloud"
    return found


def _whole_video(info: dict[str, Any], address: str, item: int | None) -> dict[str, Any]:
    service = _is_service(info.get("extractor_key"), info.get("webpage_url"))
    if service is not None:
        found = _service_video(info, info.get("webpage_url") or address, service)
        video_id = info.get("id")
        if service == "youtube" and isinstance(video_id, str) and VIDEO_ID.fullmatch(video_id):
            found["video_id"] = video_id
        return found
    return {
        "url": address, "item": item, "title": _text(info.get("title")),
        "duration_s": _seconds(info.get("duration")), "thumbnail": _picture(info),
        "site": _site(info, address), "qualities": page_qualities(info),
        "service": None, "video_id": None, "mark": page_mark(info),
    }  # fmt: skip


def page_mark(info: dict[str, Any]) -> str:
    """What tells a video from another at the same address or the same place on its page (a
    "latest" page's changes): its site's id for it, its length and its title, a line each.
    A page yt-dlp has no reader of its own for gives only the page's name for an id, so its
    file's name stands there instead. The app gives it back (`page.keep`), and reads nothing
    of it."""
    id_ = info.get("id")
    if str(info.get("extractor_key") or "").lower() in PLAIN_PAGES:
        formats = [f for f in info.get("formats") or [] if isinstance(f, dict)]
        media = formats[-1].get("url") if formats else info.get("url")
        id_ = split_url(media).path.rpartition("/")[2] if isinstance(media, str) else None
    length = _seconds(info.get("duration"))
    said = (id_, None if length is None else round(length), _text(info.get("title")))
    return "\n".join(" ".join(str(one).split())[:200] if one else "" for one in said)


def same_page_video(one: Any, other: Any) -> bool:
    """Whether two marks (`page_mark`) are one video's. It takes a good reason to say they
    aren't, since a site may put things another way next time: another length (more than two
    seconds), or an id and a title that are both others. With a mark missing, they are."""
    marks = [mark.split("\n") if isinstance(mark, str) else [] for mark in (one, other)]
    if any(len(mark) != 3 for mark in marks):
        return True
    (id_, length, title), (other_id, other_length, other_title) = marks
    if length.isdigit() and other_length.isdigit() and abs(int(length) - int(other_length)) > 2:
        return False
    alike = [a == b for a, b in ((id_, other_id), (title, other_title)) if a and b]
    return not alike or any(alike)


def page_qualities(info: dict[str, Any]) -> list[dict[str, Any]]:
    """The sizes a video can be downloaded in, the sharpest first: each `{"id", "label",
    "height", "size"}`. `id` is what `download_page_video` is given back (a format of
    yt-dlp's: one with picture and sound, or a picture with the best sound beside it);
    `size` in bytes where the site says. A picture of a size that isn't known is listed
    by its own name ("MP4"), never guessed."""
    formats = [f for f in info.get("formats") or [] if isinstance(f, dict) and f.get("format_id")]
    if not formats:
        # One file with no list of formats: as it is.
        if not info.get("url"):
            return []
        return [{"id": "best", "label": "As it is", "height": None, "size": None}]
    sound_alone = [
        f for f in formats
        if f.get("vcodec") == "none" and f.get("acodec") not in (None, "none")
    ]  # fmt: skip
    best_sound = max(
        sound_alone, key=lambda f: float(f.get("tbr") or f.get("abr") or 0), default=None
    )
    pictures = [
        f for f in formats
        if f.get("vcodec") != "none" and f.get("ext") != "mhtml"
        and "storyboard" not in str(f.get("format_note") or "").lower()
    ]  # fmt: skip
    chosen: dict[tuple[int, bool], dict[str, Any]] = {}
    unsized: list[dict[str, Any]] = []
    for f in pictures:
        height = f.get("height") if isinstance(f.get("height"), int) else _height_named(f)
        if not height:
            unsized.append(f)
            continue
        key = (height, float(f.get("fps") or 0) > 30)
        if key not in chosen or _rank(f) > _rank(chosen[key]):
            chosen[key] = {**f, "height": height}
    found: list[dict[str, Any]] = []
    for (height, fast), f in sorted(chosen.items(), reverse=True):
        found.append({
            "id": _selector(f, best_sound, height), "label": f"{height}p{'60' if fast else ''}",
            "height": height, "size": _size(f, best_sound),
        })  # fmt: skip
    named: dict[str, int] = {}
    for f in reversed(unsized):  # yt-dlp lists the best last
        label = str(f.get("ext") or "video").upper()
        named[label] = named.get(label, 0) + 1
        found.append({
            "id": _selector(f, best_sound, None),
            "label": label if named[label] == 1 else f"{label} ({named[label]})",
            "height": None, "size": _size(f, best_sound),
        })  # fmt: skip
    return found[:PAGE_QUALITIES_MOST]


def _rank(f: dict[str, Any]) -> tuple[bool, float]:
    """Which of two pictures of one size is listed: one phones play as it is, then the
    sharper."""
    return _plays_anywhere(f), float(f.get("tbr") or 0)


def _height_named(f: dict[str, Any]) -> int | None:
    """A picture's height when the site only names it ("hls-720p", "video_1080p.mp4")."""
    for said in (f.get("format_note"), f.get("format_id"), f.get("format"), f.get("url")):
        found = _HEIGHT_IN.search(str(said or ""))
        if found:
            return int(found[1])
    return None


def _plays_anywhere(f: dict[str, Any]) -> bool:
    """An H.264 picture in MP4: what phones and tablets play as it is."""
    return str(f.get("vcodec") or "").startswith(("avc1", "h264")) or (
        f.get("vcodec") is None and f.get("ext") == "mp4"
    )


def _selector(f: dict[str, Any], best_sound: dict[str, Any] | None, height: int | None) -> str:
    own = str(f["format_id"])
    picture_only = f.get("acodec") == "none"
    chosen = f"{own}+bestaudio/{own}" if picture_only and best_sound is not None else own
    if height:
        # Should the site name its sizes differently next time, the same size or the
        # nearest below it, never a larger one.
        chosen += f"/bestvideo*[height<={height}]+bestaudio/best[height<={height}]"
    return chosen if _PAGE_QUALITY.fullmatch(chosen) else "best"


def _size(f: dict[str, Any], best_sound: dict[str, Any] | None) -> int | None:
    def one(x: dict[str, Any]) -> int | None:
        n = x.get("filesize") or x.get("filesize_approx")
        return int(n) if isinstance(n, int | float) and not isinstance(n, bool) and n > 0 else None

    picture = one(f)
    if picture is None or f.get("acodec") != "none" or best_sound is None:
        return picture
    sound = one(best_sound)
    return picture + sound if sound is not None else None


def check_page_quality(quality: str) -> str:
    """A quality given back by the app: one `page_qualities` could have made."""
    if not isinstance(quality, str) or not _PAGE_QUALITY.fullmatch(quality):
        raise YouTubeError("That isn't one of the qualities the page offered. Look it up again.")
    return quality


PageProgress = Callable[[int, int | None], None]


def download_page_video(
    url: str,
    item: int | None,
    quality: str,
    dest: Path,
    *,
    progress: PageProgress | None = None,
    should_stop: Callable[[], bool] = lambda: False,
    mark: str | None = None,
) -> Path:
    """Download one video from a web page into `dest`, a folder `fetch` made for it in
    `fetched/` in the app's cache: yt-dlp writes nowhere else, its parts and anything
    ffmpeg joins included (CLAUDE.md rule 3). Returns the finished file.

    `item` is the video's place on the page (`page_videos`), for one with no address of
    its own; `quality` one of its `qualities`' ids. A picture and its sound fetched apart
    are joined by ffmpeg without converting either (into MP4 where they fit, else MKV).
    What was fetched before of the same video, in the same folder, is carried on from.

    Never YouTube's or SoundCloud's (YouTubeError: rule 8), never a live stream. It takes
    one turn of the shared rate limiter, and a failure never pauses the queue: it says
    nothing of YouTube. `should_stop` is asked as it goes: PageStopped when it says so.
    `mark` is what the page's reading said of it (`page_mark`): another video there by now
    isn't downloaded in its place (2026-12-29)."""
    address = page_address(url)
    if _is_service(None, address):
        raise YouTubeError("That's a YouTube or SoundCloud address: those are downloaded "
                           "through Video Finder and Music Finder, not here.")  # fmt: skip
    quality = check_page_quality(quality)
    dest = Path(dest)
    if not dest.is_dir() or dest.parent.name != "fetched":
        raise ValueError(f"{dest} isn't a folder of fetch's in the app's cache")
    finished: dict[str, int] = {}  # each file of it that has all arrived: its size

    def hook(status: dict[str, Any]) -> None:
        if should_stop():
            import yt_dlp

            raise yt_dlp.utils.DownloadCancelled("stopped")
        if progress is None or status.get("status") not in ("downloading", "finished"):
            return
        name = str(status.get("filename") or "")
        done = int(status.get("downloaded_bytes") or 0)
        if status.get("status") == "finished":
            finished[name] = done
        info = status.get("info_dict") or {}
        parts = [p for p in info.get("requested_formats") or [] if isinstance(p, dict)]
        sizes = [p.get("filesize") or p.get("filesize_approx") for p in parts]
        if parts and all(isinstance(s, int | float) and s > 0 for s in sizes):
            whole: int | None = int(sum(sizes))
        else:
            total = status.get("total_bytes") or status.get("total_bytes_estimate")
            whole = int(total) + sum(n for f, n in finished.items() if f != name) if total else None
        before = sum(n for f, n in finished.items() if f != name)
        progress(before + done, whole)

    opts = {
        **_page_options(),
        "format": quality,
        "paths": {"home": str(dest), "temp": str(dest)},
        "outtmpl": {"default": "video.%(ext)s"},
        "ffmpeg_location": str(tools.require("ffmpeg")),
        "merge_output_format": "mp4/mkv",
        "progress_hooks": [hook],
        "noplaylist": item is None,
        "continuedl": True,
        "overwrites": False,
        "updatetime": False,
        "retries": 10,
        "fragment_retries": 10,
        # A part that never came is a failure (2026-12-24): yt-dlp leaves it out otherwise, and
        # a video with a hole in it was kept as done. What came stays, to be carried on from.
        "skip_unavailable_fragments": False,
    }
    if item is not None:
        if isinstance(item, bool) or not isinstance(item, int) or not 1 <= item <= 10_000:
            raise YouTubeError("That video's place on the page isn't one it has.")
        opts["playlist_items"] = str(item)

    limiter().wait(first=True)
    try:
        with _make_page_ydl(opts, address) as ydl:
            info = ydl.extract_info(address, download=False)
            if isinstance(info, dict) and info.get("_type") in _PLAYLIST_TYPES:
                entries = [e for e in info.get("entries") or [] if isinstance(e, dict)]
                if len(entries) != 1:
                    raise YouTubeError("That video isn't on the page any more. Look it up again.")
                info = entries[0]
            if not isinstance(info, dict):
                raise YouTubeError("That page gave nothing that could be downloaded.")
            if _is_service(info.get("extractor_key"), info.get("webpage_url")):
                raise YouTubeError("That video is YouTube's or SoundCloud's: those are "
                                   "downloaded through Video Finder and Music Finder.")  # fmt: skip
            if info.get("is_live") or info.get("live_status") in ("is_live", "is_upcoming"):
                raise YouTubeError("That's a live stream, which goes on without end: it "
                                   "can't be downloaded.")  # fmt: skip
            if not same_page_video(mark, page_mark(info)):
                raise YouTubeError("That video isn't on the page any more. Look it up again.")
            done = ydl.process_ie_result(info, download=True)
    except (YouTubeError, ReplayMissError, ToolMissingError):
        raise
    except Exception as exc:
        if should_stop() or type(exc).__name__ == "DownloadCancelled":
            raise PageStopped("The download was stopped.") from None
        raise _page_problem(exc, address) from exc
    return _page_file(done, dest)


def _page_file(done: Any, dest: Path) -> Path:
    """The file yt-dlp finished with, inside `dest`."""
    paths = [
        Path(d["filepath"]) for d in (done or {}).get("requested_downloads") or []
        if isinstance(d, dict) and isinstance(d.get("filepath"), str)
    ]  # fmt: skip
    if not paths:
        paths = [p for p in dest.iterdir() if p.is_file() and p.stem == "video"]
    for path in paths:
        if path.is_file() and path.resolve().parent == dest.resolve():
            return path
    raise DownloadError("The download ended, but no video file came of it.")


def _page_options() -> dict[str, Any]:
    """What a page's reading and downloading share: quiet, our cache folder, no deno (no
    site but YouTube needs it, and YouTube's videos aren't downloaded here)."""
    opts = _base_options(deno=False)
    del opts["format"]
    return opts


def _make_page_ydl(opts: dict[str, Any], address: str) -> Any:
    """A yt-dlp for a web page. In replay mode (tests) only a page on this computer is
    ever read: a test's own made-up page, so nothing reaches the network."""
    if os.environ.get(REPLAY_ENV) and not _on_this_computer(_host(address)):
        raise ReplayMissError("Replay mode: only a page on this computer is read.")
    if os.environ.get(REPLAY_ENV):
        import yt_dlp

        return yt_dlp.YoutubeDL(opts)
    return _make_ydl(opts)


def _page_problem(exc: BaseException, address: str) -> Exception:
    """The engine's error for what yt-dlp said about a page: plain words, the site named,
    nothing of its address but its name (an address may carry a key of its own)."""
    host = _host(address).removeprefix("www.") or "That site"
    said = re.sub(r"\b[a-z][a-z0-9+.-]*://\S+", "the address", str(exc), flags=re.I)
    if "giving up after" in said.lower() or "fragment" in said.lower():
        # It was coming, and a part of it (`skip_unavailable_fragments`) or the rest never did.
        return DownloadError(
            f"Not all of the video came from {host}, so it wasn't kept. Press Download to "
            "carry on from there."
        )
    detail = _short_detail(said)
    low = detail.lower()
    if "unsupported url" in low or "no video" in low or "unable to extract" in low:
        return YouTubeError(f"No video was found on that page of {host}.")
    if any(s in low for s in ("requested format is not available", "format is not available")):
        return YouTubeError(f"{host} doesn't offer that quality any more. Look the page up again.")
    if any(s in low for s in ("http error 401", "sign in", "log in", "login", "private",
                              "cookies")):  # fmt: skip
        return DownloadError(f"{host} only shows that video to someone signed in, so it can't "
                             "be downloaded here.")  # fmt: skip
    if any(s in low for s in ("http error 403", "forbidden", "access denied")):
        # Not a sign-in (2026-10-18: tesla.com's videos play for anyone in a browser): the
        # site's guard turns away whatever doesn't look like a web browser to it.
        return DownloadError(
            f"{host} turned Bear Media away: it lets web browsers in, but not an app asking "
            "for its pages. Nothing was downloaded."
        )
    answered = re.search(r"http error (\d{3})", low)
    code = int(answered[1]) if answered else None
    if code == 451:
        return DownloadError(
            f"{host} won't show its pages to this connection (HTTP 451): it's closed to "
            "visitors from where the connection comes from. Nothing was downloaded."
        )
    if code == 410:
        # 2026-10-18: a site answered 410 ("gone") to every page in two ways. With the
        # owner's VPN off, a browser was refused too: closed to where they are. With it on,
        # a browser got the page and yt-dlp still got 410: the site lets in only what
        # connects as a browser does (yt-dlp's own reader for it says it needs to
        # imitate one). Either way it isn't one video being gone.
        return DownloadError(
            f"{host} wouldn't give that page to Bear Media (HTTP 410). A site answers this "
            "way when it's closed to where the connection comes from, or when it lets only "
            "web browsers in. Nothing was downloaded."
        )
    if code == 404 or any(s in low for s in ("not found", "has been removed", "unavailable")):
        return DownloadError(f"{host} doesn't have that video any more.")
    if code == 429:
        return DownloadError(f"{host} is getting too many requests just now. Try again later.")
    if code is not None and code >= 500:
        return DownloadError(f"{host} is having trouble just now (HTTP {code}). Try again later.")
    if code is not None:
        # The site was reached and said no: not a fault of the network.
        return DownloadError(f"{host} refused that page (HTTP {code}). Nothing was downloaded.")
    if any(s in low for s in _NETWORK):
        return DownloadError(f"{host} couldn't be reached just now: {detail}", network=True)
    return DownloadError(f"{host}'s video couldn't be read: {detail}")


# ---- a video's captions and sound, for timing lyrics to it (v0.2) ------------------------

CAPTION_MAX_BYTES = 2_000_000
MAX_MANUAL_TRACKS = 3


@dataclass(frozen=True)
class CaptionTrack:
    """One of a video's caption tracks: the uploader's own (`manual`) or YouTube's speech
    recognition (`automatic`). The address is YouTube's and expires."""

    kind: str
    language: str
    url: str


@dataclass(frozen=True)
class VideoSources:
    """What a video offers for timing lyrics to it: its sound and its captions."""

    video_id: str
    audio: Stream | None
    captions: tuple[CaptionTrack, ...]
    description: str = ""  # its maker's own words: of a mashup, the songs it's made of


DESCRIPTION_CHARS = 5000


def sources(video_id: str) -> VideoSources:
    """A video's sound (format 140) and its caption tracks, in one request (none, if the
    video was asked about in the last five minutes, as it is when it's playing). Nothing
    is downloaded.

    Checked against yt-dlp 2026.08.19 on 13 official videos (2026-10-02): `subtitles`
    and `automatic_captions` are always filled, each a dict of language key → formats,
    every real track offered as `json3` among others. `automatic_captions` also lists
    translations and entries with only a `vtt` format; the speech-recognition track
    itself has a key ending `-orig` ("en-orig"). A track's language label can't be
    trusted (an "English" track holding the Spanish words that are sung), so the
    caller tries the tracks against the words it has. Manual tracks come first, English
    ones before the rest, three at most."""
    info = _looked_up(video_id)
    try:
        audio: Stream | None = _audio_of(video_id, info)
    except DownloadError:
        audio = None

    def tracks(listing: Any, kind: str, wanted: Callable[[str], bool]) -> list[CaptionTrack]:
        found = []
        for language, formats in (listing if isinstance(listing, dict) else {}).items():
            if not isinstance(language, str) or not wanted(language):
                continue
            for entry in formats if isinstance(formats, list) else []:
                address = entry.get("url") if isinstance(entry, dict) else None
                if entry.get("ext") == "json3" and isinstance(address, str):
                    if address.startswith("https://"):
                        found.append(CaptionTrack(kind, language, address))
                    break
        return found

    manual = tracks(info.get("subtitles"), "manual", lambda language: language != "live_chat")
    manual.sort(key=lambda track: not track.language.casefold().startswith("en"))
    automatic = tracks(
        info.get("automatic_captions"), "automatic", lambda language: language.endswith("-orig")
    )
    words = info.get("description")
    return VideoSources(
        video_id,
        audio,
        tuple(manual[:MAX_MANUAL_TRACKS] + automatic[:1]),
        words[:DESCRIPTION_CHARS] if isinstance(words, str) else "",
    )


AUDIO_MAX_BYTES = 40_000_000  # about 40 minutes: longer isn't a song's video
AUDIO_PIECE_BYTES = 8 << 20
_CLEN = re.compile(r"[?&]clen=(\d+)")


def fetch_audio(stream: Stream) -> bytes:
    """The whole of a format-140 stream, in memory, to fingerprint it (lining a video's
    sound up with a song's). Nothing is written anywhere and nothing is kept: it's what
    playing the stream fetches, once. Through the rate limiter, as one request.

    Measured 2026-10-02: asked for plainly, YouTube serves a stream at about twice the
    speed it plays at (two minutes for a four-minute song). Asked for as a byte range
    in the address (`&range=0-<size>`; the size is the address's `clen`), a 4 MB song
    arrives in 0.15 to 0.4 s. One range of 13 MB was slowed again, so it's fetched in
    pieces of 8 MB."""
    found = _CLEN.search(stream.url)
    if found is None:
        raise DownloadError("YouTube didn't say how large that audio is, so it wasn't fetched.")
    size = int(found.group(1))
    if not 0 < size <= AUDIO_MAX_BYTES:
        raise DownloadError("That audio is too long to be a song's video.")

    def live() -> bytes:
        import requests

        data = bytearray()
        for low in range(0, size, AUDIO_PIECE_BYTES):
            high = min(size, low + AUDIO_PIECE_BYTES) - 1
            response = requests.get(
                f"{stream.url}&range={low}-{high}", headers=stream.headers,
                timeout=SOCKET_TIMEOUT_S,
            )  # fmt: skip
            if response.status_code == 429 or response.status_code >= 500:
                response.raise_for_status()  # a slow-down: the limiter backs off
            if response.status_code >= 400 or len(response.content) != high - low + 1:
                raise DownloadError(
                    f"YouTube didn't hand over that audio (HTTP {response.status_code})."
                )
            data += response.content
        return bytes(data)

    return limiter().call(live)


def fetch_captions(track: CaptionTrack) -> Any:
    """A caption track's contents (YouTube's "json3"), through the rate limiter."""

    def live() -> Any:
        import requests

        response = requests.get(
            track.url, timeout=IMAGE_TIMEOUT_S, headers={"User-Agent": USER_AGENT}
        )
        if response.status_code == 429 or response.status_code >= 500:
            response.raise_for_status()  # a slow-down: the limiter backs off
        if response.status_code >= 400:
            raise YouTubeError(f"YouTube answered HTTP {response.status_code} for the captions.")
        if len(response.content) > CAPTION_MAX_BYTES:
            raise YouTubeError("Those captions are too large to be a song's.")
        try:
            return response.json()
        except ValueError as exc:
            raise YouTubeError("YouTube's captions for that video couldn't be read.") from exc

    return limiter().call(live)


def download_problem(video_id: str, exc: BaseException, *, signed_in: bool = False) -> Exception:
    """The engine's error for what yt-dlp raised, by its message. `signed_in`: it was asked
    with the owner's sign-in, so a check for one isn't answered by asking so again."""
    text = str(exc)
    low = text.lower()
    detail = _short_detail(text)
    if is_offline(exc):
        return OfflineError()  # this computer's trouble, not the service's nor the song's
    if is_soundcloud(video_id):
        return _soundcloud_problem(low, detail)
    if any(s in low for s in _REFUSED):
        if _BOT_CHECK not in low:
            return YouTubeRefusedError(DOWNLOADS_SLOWED)
        if signed_in:
            return YouTubeRefusedError(DOWNLOADS_REFUSED_SIGNED_IN)
        return YouTubeRefusedError(DOWNLOADS_REFUSED, wants_sign_in=True)
    if any(s in low for s in _UNAVAILABLE):
        return VideoUnavailableError(_why_unavailable(low))
    if any(s in low for s in _FORMAT):
        return FormatUnavailableError(
            f"YouTube didn't offer the usual audio format (140, AAC) for {video_id}. No "
            "other format is used."
        )
    if any(s in low for s in _EMPTY):
        return DownloadError(f"The download of {video_id} came back empty.")
    if any(s in low for s in _NETWORK):
        return DownloadError(
            f"The download of {video_id} failed on the network: {detail}", network=True
        )
    return DownloadError(
        _perhaps_the_downloader(f"The download of {video_id} didn't work: {detail}", low)
    )


# Said when yt-dlp got its answer and couldn't make a song of it: the service has changed, as it
# does every few months, and a newer yt-dlp is what mends that. The app shows Update the
# Downloader beside a sentence with these words in it (2026-12-24; the same words are in the
# app's Kit, `Downloader`). Never for a bot check, an age limit, a song that's gone or the
# internet, which an update doesn't mend.
MAY_NEED_UPDATING = "The downloader may need updating."
# This computer's own trouble, in yt-dlp's words: its disk, its folders, its ffmpeg.
_OWN_TROUBLE = ("errno", "no space", "permission denied", "ffmpeg", "ffprobe", "postprocess")


def _perhaps_the_downloader(problem: str, low: str) -> str:
    """The sentence, with `MAY_NEED_UPDATING` after it unless yt-dlp's words (`low`) say the
    trouble is this computer's own, or a song kept from this listener."""
    if any(s in low for s in (*_OWN_TROUBLE, *_UNAVAILABLE)):
        return problem
    return f"{problem}{'' if problem.endswith(('.', '!', '?')) else '.'} {MAY_NEED_UPDATING}"


def try_downloader(folder: str) -> str:
    """Load the yt-dlp in `folder` and make it ready the way the engine does, asking nothing of
    the internet, and give its version. Run in a Python of its own by Update the Downloader
    (`doctor`), before the engine is ever given it: whatever's wrong with it is raised."""
    sys.path.insert(0, folder)
    import yt_dlp
    import yt_dlp_ejs

    for part in (yt_dlp, yt_dlp_ejs):
        if Path(folder).resolve() not in Path(part.__file__).resolve().parents:
            raise DownloadError(f"{part.__name__} was loaded from {part.__file__}.")
    with yt_dlp.YoutubeDL(_base_options(deno=False)) as ydl:
        for site in ("Youtube", "Soundcloud"):
            ydl.get_info_extractor(site)
    return str(yt_dlp.version.__version__)


# Why YouTube won't give a video out, in plain words: yt-dlp's own message is for
# people at a command line (flags, links to its FAQ). Checked in this order.
_WHY_UNAVAILABLE = (
    (("confirm your age", "age-restricted", "age restricted", "inappropriate for some users"),
     "It's age-restricted: YouTube only plays it to someone signed in whose age it knows, "
     "which Bear Media doesn't do for a song."),
    (("private video",), "It's a private video."),
    (("members-only", "members only", "join this channel"),
     "It's only for the channel's paying members."),
    (("your country", "geo restrict"), "YouTube doesn't allow it in this country."),
    (("premieres in", "live event will begin"),
     "It hasn't come out yet (a premiere or a live event)."),
    (("copyright",), "It was taken down for copyright."),
    (("been terminated",), "The channel it was on has been closed."),
)  # fmt: skip


def _why_unavailable(low: str) -> str:
    for words, why in _WHY_UNAVAILABLE:
        if any(w in low for w in words):
            return why
    return "It isn't on YouTube any more, or YouTube won't give it out."


def _short_detail(text: str) -> str:
    """yt-dlp's message without "ERROR: [youtube] <id>: ", first line only."""
    first = (text.strip().splitlines() or [""])[0]
    first = re.sub(r"^(?:ERROR:\s*)?(?:\[[^\]]+\]\s*)?(?:[A-Za-z0-9_-]{11}:\s*)?", "", first)
    return first.strip() or "no details"


def _downloaded_file(info: dict[str, Any], dest: Path, video_id: str) -> Path:
    found: list[Path] = []
    for entry in info.get("requested_downloads") or []:
        if isinstance(entry, dict) and entry.get("filepath"):
            found.append(Path(entry["filepath"]))
    if not found:
        found = [
            p
            for p in dest.glob(f"{glob_escape(video_id)}.*")
            if not p.name.endswith((".part", ".ytdl", ".temp"))
        ]
    root = dest.resolve()
    for path in found:
        real = path.resolve()
        if real.parent != root:
            raise DownloadError(f"The download of {video_id} ended up outside its folder.")
        if real.is_file() and real.stat().st_size > 0:
            return real
    raise DownloadError(f"The download of {video_id} came back empty.")


def glob_escape(text: str) -> str:
    return re.sub(r"([\[\]*?])", r"[\1]", text)


class _YtDlpLog:
    """yt-dlp's messages go to the engine's log, never to stdout, and never with the
    owner's name: one about a browser's cookies names their home folder (2026-12-26)."""

    def debug(self, message: str) -> None:
        log.debug("yt-dlp: %s", _without_home(message))

    def info(self, message: str) -> None:
        log.debug("yt-dlp: %s", _without_home(message))

    def warning(self, message: str) -> None:
        log.info("yt-dlp warning: %s", _without_home(message))

    def error(self, message: str) -> None:
        log.info("yt-dlp error: %s", _without_home(message))  # raised to the caller as well


def _make_ydl(opts: dict[str, Any]) -> Any:
    """A yt-dlp downloader. Tests replace this; in replay mode it refuses, so a test that
    forgot to never reaches the network."""
    if os.environ.get(REPLAY_ENV):
        raise ReplayMissError("Replay mode: downloads aren't recorded; stub youtube._make_ydl.")
    import yt_dlp

    return yt_dlp.YoutubeDL(opts)


def parse_length(text: Any) -> int | None:
    """ "3:07" → 187, "1:02:03" → 3723; None for anything else."""
    if not isinstance(text, str) or not re.fullmatch(r"\d+(?::\d{1,2}){1,2}", text.strip()):
        return None
    seconds = 0
    for part in text.strip().split(":"):
        seconds = seconds * 60 + int(part)
    return seconds


# ---- responses → values ----------------------------------------------------------------


def _from_search(result: Any) -> Candidate | None:
    if not isinstance(result, dict) or result.get("resultType", "song") != "song":
        return None
    duration = _int(result.get("duration_seconds")) or parse_length(result.get("duration"))
    return _from_track(result, duration=duration)


def _from_track(track: dict[str, Any], *, duration: int | None) -> Candidate | None:
    video_id, title = track.get("videoId"), track.get("title")
    if not isinstance(video_id, str) or not video_id or not isinstance(title, str):
        return None
    album = track.get("album") if isinstance(track.get("album"), dict) else {}
    explicit = track.get("isExplicit")
    # A search result says `thumbnails`; a watch playlist's track says `thumbnail`.
    pictures = track.get("thumbnails") or track.get("thumbnail") or []
    thumbnails = [t for t in pictures if isinstance(t, dict) and t.get("url")]
    largest = max(thumbnails, key=lambda t: t.get("width") or 0, default=None)
    return Candidate(
        video_id=video_id,
        title=title,
        artists=_names(track.get("artists")),
        album=album.get("name"),
        album_browse_id=album.get("id"),
        duration_s=duration,
        is_explicit=explicit if isinstance(explicit, bool) else None,
        video_type=track.get("videoType"),
        year=str(track["year"]) if track.get("year") else None,
        thumbnail=largest["url"] if largest else None,
        plays=track["views"] if isinstance(track.get("views"), str) and track["views"] else None,
    )


def _names(artists: Any) -> tuple[str, ...]:
    if not isinstance(artists, list):
        return ()
    return tuple(
        a["name"] for a in artists if isinstance(a, dict) and isinstance(a.get("name"), str)
    )


def _int(value: Any) -> int | None:
    return value if isinstance(value, int) and not isinstance(value, bool) else None


# ---- the rate limiter ------------------------------------------------------------------


class RateLimiter:
    """At most one request per `interval` seconds (± `jitter`), shared by every thread.
    `call()` retries with exponential backoff when YouTube refuses or the connection
    fails, and raises `YouTubePausedError` after `max_failures` in a row. When it's the
    internet that can't be reached (`is_offline`), the same tries are made, then
    `OfflineError` is raised and nothing is sent for `offline_hold`: nothing is paused
    (2026-12-23: three of them paused everything for half an hour, said to be YouTube
    slowing us down).

    Requests take their turns one at a time. One that someone is waiting on (`first`: a
    song or video they've just clicked to play) takes the next turn, ahead of a batch
    that's already in line: a page of suggestions is some sixteen look-ups, and a click
    to play used to wait behind all of them. It waits out the same gap as any other, so
    nothing reaches YouTube sooner or more often than before: only the order changes."""

    def __init__(
        self,
        interval: float = MIN_INTERVAL_S,
        jitter: float = JITTER_S,
        *,
        max_failures: int = MAX_FAILURES,
        backoff: float = BACKOFF_S,
        pause: timedelta = PAUSE,
        offline_hold: timedelta = OFFLINE_HOLD,
        clock: Callable[[], float] = time.monotonic,
        sleep: Callable[[float], None] = time.sleep,
        uniform: Callable[[float, float], float] = random.uniform,
        now: Callable[[], datetime] = lambda: datetime.now(UTC),
    ) -> None:
        self.interval = interval
        self.jitter = jitter
        self.max_failures = max_failures
        self.backoff = backoff
        self.pause = pause
        self.offline_hold = offline_hold
        self._clock, self._sleep, self._uniform, self._now = clock, sleep, uniform, now
        # Whose turn it is: `_taken` while one request waits out its gap, and how many
        # of those waiting for a turn are ones someone is waiting on.
        self._turn = threading.Condition()
        self._taken = False
        self._waiting_first = 0
        self._next_at = 0.0
        self.failures = 0  # in a row
        self.offline = 0  # the internet couldn't be reached, in a row
        # Requests answered, ever: the internet was reached. The queue tells a song whose own
        # address can't be reached from no internet at all by it (2026-12-23).
        self.reached = 0
        self.requests = 0  # made by this process
        self.paused_until: datetime | None = None
        self.offline_until: datetime | None = None

    def wait(self, *, first: bool = False) -> None:
        """Wait for this request's turn. `first`: before the ones in line that can wait."""
        first = first or is_waited_on()
        with self._turn:
            if first:
                self._waiting_first += 1
            try:
                while self._taken or (self._waiting_first and not first):
                    self._turn.wait()
            finally:
                if first:
                    self._waiting_first -= 1
            self._taken = True
        try:
            now = self._clock()
            if now < self._next_at:
                self._sleep(self._next_at - now)
            gap = max(0.0, self.interval + self._uniform(-self.jitter, self.jitter))
            self._next_at = self._clock() + gap
            self.requests += 1
        finally:
            with self._turn:
                self._taken = False
                self._turn.notify_all()

    def call(self, request: Callable[[], T], *, first: bool = False) -> T:
        if self.paused_until is not None and self._now() < self.paused_until:
            raise paused_error(self.paused_until)
        if self.offline_until is not None and self._now() < self.offline_until:
            raise OfflineError()
        while True:
            self.wait(first=first)
            try:
                result = request()
            except Exception as exc:
                if is_offline(exc):
                    self.offline += 1
                    log.warning("The internet can't be reached (%d in a row): %s", self.offline,
                                _short_detail(str(exc)))  # fmt: skip
                    if self.offline >= self.max_failures:
                        self.offline = 0
                        self.offline_until = self._now() + self.offline_hold
                        raise OfflineError() from exc
                    self._sleep(self.backoff * 2 ** (self.offline - 1))
                    continue
                if not is_slow_down(exc):
                    raise
                self.failures += 1
                log.warning("YouTube request failed (%d in a row): %s", self.failures, exc)
                if self.failures >= self.max_failures:
                    self.failures = 0
                    self.paused_until = self._now() + self.pause
                    raise paused_error(self.paused_until) from exc
                self._sleep(self.backoff * 2 ** (self.failures - 1))
                continue
            self.failures = self.offline = 0
            self.reached += 1
            return result


def is_offline(exc: BaseException) -> bool:
    """This computer can't reach the internet (`OFFLINE_SIGNS`), as opposed to YouTube
    refusing us or dropping the connection."""
    low = str(exc).lower()
    return any(sign in low for sign in OFFLINE_SIGNS)


def is_slow_down(exc: BaseException) -> bool:
    """YouTube refusing us (HTTP 429, or a 5xx), or the network failing, as opposed to a
    request that can never work."""
    import requests
    from ytmusicapi.exceptions import YTMusicServerError

    if isinstance(exc, requests.exceptions.RequestException):
        return True  # connection errors and timeouts
    if isinstance(exc, YTMusicServerError):
        return bool(re.search(r"HTTP (?:429|5\d\d)", str(exc)))
    # ytmusicapi reads the body as JSON before checking the status, so a 429 served as
    # an HTML page arrives as a JSON error.
    return isinstance(exc, json.JSONDecodeError)


def paused_error(resume_at: datetime) -> YouTubePausedError:
    local = resume_at.astimezone()
    clock = local.strftime("%I:%M%p").lstrip("0").lower()
    return YouTubePausedError(
        f"YouTube is slowing us down; try again after {clock}. Everything done so far is "
        "kept, and running the command again carries on where it stopped.",
        resume_at,
    )


_waited_on = threading.local()


@contextmanager
def waited_on() -> Iterator[None]:
    """Within this, the requests this thread makes take the rate limiter's next turn:
    someone is looking at the screen for the answer (a search they typed, an artist's
    or a channel's page they opened), where a batch of suggestions can take its time."""
    before = is_waited_on()
    _waited_on.yes = True
    try:
        yield
    finally:
        _waited_on.yes = before


def is_waited_on() -> bool:
    return bool(getattr(_waited_on, "yes", False))


_LIMITER = RateLimiter()


def limiter() -> RateLimiter:
    """The process's one rate limiter (thumbnails and downloads use it too)."""
    return _LIMITER


# ---- live calls and replay -------------------------------------------------------------

_client: Any = None
_client_lock = threading.Lock()
_lyrics_client: Any = None  # the timed lyrics' own (`_timed_lyrics`)
_lyrics_client_lock = threading.Lock()


def _fetch(kind: str, key: str, live: Callable[[Any], Any]) -> Any:
    """One request to YouTube Music, live or recorded. An answer ytmusicapi couldn't read
    (a song with no page of its own, an answer in a new shape) is a YouTubeError, with
    ytmusicapi's own error as its cause (2026-12-24: raw, it went past everything that lets
    a song do without its lyrics or album, and the finished download was thrown away)."""
    replay = os.environ.get(REPLAY_ENV)
    try:
        return read_recording(Path(replay), kind, key) if replay else fetch_live(live)
    except (ytmusic_error(), KeyError, IndexError, TypeError) as exc:
        if is_slow_down(exc):
            raise
        raise YouTubeError(
            f"YouTube Music gave an answer that couldn't be read ({kind}): "
            f"{type(exc).__name__}: {_short_detail(str(exc))}"
        ) from exc


def ytmusic_error() -> type[Exception]:
    """ytmusicapi's own error, for a module that catches it: only this module imports
    ytmusicapi (rule 8, held by test_gates.py since 2026-12-23)."""
    from ytmusicapi.exceptions import YTMusicError

    return YTMusicError


def fetch_live(live: Callable[[Any], Any]) -> Any:
    """Run one ytmusicapi call through the rate limiter (also used to record)."""
    return limiter().call(lambda: live(_ytmusic()))


def _ytmusic() -> Any:
    global _client
    with _client_lock:
        if _client is None:
            from ytmusicapi import YTMusic

            _client = YTMusic()  # unauthenticated; no network until the first request
        return _client


def _timed_lyrics(browse_id: str) -> Any:
    """ytmusicapi's timed lyrics, by a client of their own and one at a time (2026-12-24).
    YouTube Music gives them to its phone app only, so for that request ytmusicapi 1.12.3
    turns its client into the phone app's (`as_mobile`: "Not thread-safe!"). On the one
    client everything used, a search made meanwhile was asked as the phone app, whose
    answers have another shape; and two overlapping left it so until the engine stopped."""
    global _lyrics_client
    with _lyrics_client_lock:
        if _lyrics_client is None:
            from ytmusicapi import YTMusic

            _lyrics_client = YTMusic()
        return _lyrics_client.get_lyrics(browse_id, timestamps=True)


def recording_path(folder: Path, kind: str, key: str) -> Path:
    """Where the response to one request is recorded: `<kind>/<slug>-<hash>.json`."""
    slug = re.sub(r"[^a-z0-9]+", "-", key.lower()).strip("-")[:48].strip("-") or "x"
    digest = hashlib.sha1(f"{kind}\n{key}".encode(), usedforsecurity=False).hexdigest()[:10]
    return folder / kind / f"{slug}-{digest}.json"


def read_recording(folder: Path, kind: str, key: str) -> Any:
    path = recording_path(folder, kind, key)
    try:
        record = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        raise ReplayMissError(
            f"Replay mode: no recorded YouTube Music {kind} for {key!r} (expected {path}). "
            "Record it with scripts/record_ytm.py."
        ) from None
    if record.get("kind") != kind or record.get("key") != key:
        raise ReplayMissError(f"Replay mode: {path} holds a different request.")
    if record.get("error"):
        # The request failed when it was recorded; fail the same way.
        from ytmusicapi.exceptions import YTMusicServerError

        raise YTMusicServerError(record["error"])
    return record["response"]
