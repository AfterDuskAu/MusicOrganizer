"""Lyrics (step 10): synced lyrics for the `.lrc` sidecar, plain lyrics for the tags.

The owner asked for every source that allows it (2026-09-30), tried in this order:

1. **LRCLIB** (lrclib.net, free, no key): `GET /api/get` with `track_name`,
   `artist_name`, `album_name` (left out when the album is unknown) and `duration` in
   seconds; 404 when it has nothing. Then `GET /api/search` with `track_name` and
   `artist_name`, accepting a result only if its length is within 2 s and its artist and
   title compare equal. Fields: `trackName`, `artistName`, `albumName`, `duration`,
   `instrumental`, `plainLyrics`, `syncedLyrics`. Checked against the research's 1,357
   saved LRCLIB answers (2026-09-29/30). At most one request a second, with a
   descriptive User-Agent, as LRCLIB asks.
2. **YouTube Music** (the lyrics its app shows, supplied by Musixmatch or LyricFind),
   through `youtube.get_lyrics`, for a track whose official videoId is known. Often
   timed.

Genius and Musixmatch's own API need paid keys or forbid automatic copying, so they
aren't used.

Rules:

- **Version guard:** timed lyrics are only taken from an LRCLIB record of the same
  version as the file: a remix, bootleg, edit, extended, live, acoustic, cover… (any
  version but clean, explicit and remastered, which keep the song's timing) needs a
  record whose title names the same versions, and a plain song a record that names
  none (`version_uncertain`). The words of the song itself may still be shown, untimed.
  YouTube Music's lyrics belong to the exact track, so they aren't guarded this way.
- **Timing guard:** synced lyrics are only written when the file is within 2 s of the
  length they were timed for. A rip with a music-video intro (the owner's own audio,
  step 09c) would otherwise show every line too early. It gets plain lyrics instead,
  unless its own sound is lined up with the official track's (below).
- **The length they were really timed for (2026-12-07).** LRCLIB is written by its
  users, and the same timed lyrics are often uploaded again under another length: a
  music video's, a compilation's, a remix's. A record's own length isn't proof, so:
  - its timed lines must end before the song does (Dark Fantasy's record of 3:20 runs
    to 4:37: the album's timing, under the radio edit's length);
  - the same timing is looked for among every record of the song LRCLIB gives (its
    title searched as it is and without its versions or featured artists): the lines,
    by their words, within a second of each other. Timed lyrics are trusted only if at
    least half of the records carrying them are of the file's length (within 3 s, for
    LRCLIB's whole seconds), and not if one is of the official track's length while
    the file isn't (the owner's video rips are often longer than the album track: Knock
    Knock's official audio starts 29 s into it, and LRCLIB has the album's timing under
    the video's length four times). For a file that is the official track (its length,
    within 2 s) the same timing under other lengths says nothing against it: it was
    copied from it (Faded's album timing, onto its music video's length). Unless the
    track is a take its title names and most records carrying the timing are another
    name's, of another length (Secrets, from One Night In Malibu: the studio song's
    timing, on seventeen records of "Secrets");
  - when the record's own timing isn't trusted, or the records of the file's length
    carry another timing at least three times as often (Pursuit Of Happiness's
    extended remix: two records with lines 4 s early, thirteen that agree with each
    other), YouTube Music's for the exact track is tried next (when the file is that
    track), and then another record of the file's length and version whose timing is
    trusted; of several, the one most records carry (Frick Park Market and Clean
    Bandit's I Miss You have records timed to the video's own intro). YouTube Music's
    timed lyrics are checked the same way.
  Timed lyrics that can't be trusted aren't used: the words are shown untimed, which
  is better than lines at the wrong moment.
- **Another cut than the official track (2026-12-07).** A file whose length differs
  from its known official track's by more than 2 s (`another_cut`: most often the
  owner's rip of the music video) can't be timed from the lengths at all: of 85 such
  rips measured, 54 began exactly where the official track does (In Da Club only runs
  on 48 s longer) and 31 didn't (Knock Knock's song starts 29 s in, with a 4 s pause
  at 1:57). When nothing is timed for the file itself, the official track's timed
  lyrics are handed back as `line_up`, and the lyrics plan, when asked to (`line_up`),
  moves each line to where it's sung in the file by lining the two sounds up
  (`videolyrics.line_up`; the track's sound counts as a download). Without that, a
  file keeps the timed lyrics it has.
- Every synced text is checked: each line's time parses, times never go backwards, and
  only `[ar:]`, `[ti:]` and `[offset:]` headers appear. Anything else is rejected.
- Answers (including "not found") are cached in the index for 30 days. Replay mode
  (`MUSICORG_REPLAY_DIR`) answers from recordings and never reaches the network.
"""

from __future__ import annotations

import bisect
import logging
import os
import re
import threading
import time
from collections.abc import Callable, Iterable
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any

from rapidfuzz import fuzz

from musicorg import __version__, youtube
from musicorg.errors import OfflineError, ReplayMissError, YouTubeError
from musicorg.normalize import SOFT_VERSION_KINDS, compare_key, parse_title
from musicorg.outside import a_whole_number, whole_words

log = logging.getLogger(__name__)

API = "https://lrclib.net/api/"
USER_AGENT = f"MusicOrganizer/{__version__} (https://github.com/AfterDuskAu/MusicOrganizer)"
TIMEOUT_S = 30
MIN_INTERVAL_S = 1.0  # LRCLIB asks for no more than about one request a second
CACHE_DAYS = 30
DURATION_TOLERANCE_S = 2
HEADERS_ALLOWED = ("ar", "ti", "offset")
UNKNOWN_ALBUMS = frozenset({"", "unsorted", "unknown album"})

STATUSES = ("synced", "plain", "instrumental", "not_found")

# Two sets of timed lyrics were made for the same recording when at least SAME_LINES of
# the shorter one's lines have a line in the other with the same words (a rapidfuzz
# ratio of SAME_WORDS or more) within SAME_TIME_S. Measured on LRCLIB (2026-12-07): two
# people timing the same recording agree to half a second; a copy is exact; the same
# words under a video's intro are 5 to 33 s apart.
SAME_TIME_S = 1.0
SAME_WORDS = 80
SAME_LINES = 0.6
PAST_END_S = 1.5  # a timed line this long after the song has ended can't be right
LONGEST_S = 3600.0  # an LRCLIB length of 0 or over an hour isn't a song's length
SAME_LENGTH_S = 3.0  # records this close to the file are of its length, when counting
OUTVOTED = 3  # another timing carried this many times as often (and at least this often)

_LINE = re.compile(r"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\](.*)")
_STAMP = re.compile(r"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]")
_HEADER = re.compile(r"\[([a-z]+):(.*)\]\s*", re.IGNORECASE)


@dataclass(frozen=True)
class Query:
    """What's known about the track whose lyrics are wanted."""

    title: str
    artist: str
    album: str | None
    duration_s: float | None  # of the file itself
    video_id: str | None = None  # its official YouTube Music track, if known
    official_s: float | None = None  # the official track's length, if known
    versions: tuple[str, ...] = ()  # MUSICORG_VERSION tokens, e.g. "remix:adventure club"


@dataclass(frozen=True)
class Found:
    """What was found: `status` is synced, plain, instrumental or not_found. `synced` is
    checked LRC text. `note` says why synced lyrics weren't used, if they weren't.
    `complete` is False when a source that might have had timed lyrics couldn't be asked
    (YouTube Music failed): then "no timed lyrics" isn't a reason to set any aside.

    `line_up` is for a file that's another cut of its official track (`another_cut`)
    with no timed lyrics of its own: the official track's, from `line_up_source`. They
    fit the file only once each line is moved to where it's sung in it, which takes the
    two sounds lined up (`videolyrics.line_up`, in the lyrics job), so they aren't
    `synced` and the status isn't `synced`."""

    status: str
    plain: str | None = None
    synced: str | None = None
    source: str | None = None
    note: str | None = None
    complete: bool = True
    line_up: str | None = None
    line_up_source: str | None = None
    # The song's timed lyrics as made for other cuts of it, for `heard` to try.
    other_cuts: tuple[str, ...] = ()


def find(query: Query, *, cache: Any | None = None) -> Found:
    """Lyrics for one track, from LRCLIB then YouTube Music (see the module docstring)."""
    plain: tuple[str, str] | None = None  # (text, source)
    note: str | None = None
    lrclib = _lrclib(query, cache)
    record = lrclib.record
    known = [timed for timed in map(_Timed.of_record, lrclib.known) if timed is not None]
    if record is not None:
        if record.get("instrumental"):
            return Found("instrumental", source="LRCLIB")
        synced = check_lrc(record.get("syncedLyrics"))
        text = _text(record.get("plainLyrics")) or _plain_from(synced)
        if text and _words_fit(query, str(record.get("trackName") or "")):
            plain = (text, "LRCLIB")
    chosen, fallback, why = _best_timing(query, record, lrclib.known, known)
    if chosen is not None:
        return _from_lrclib(chosen)
    note = why
    complete = lrclib.complete

    ytm: tuple[_Timed, str] | None = None  # YouTube Music's timing, for the official track
    if query.video_id:
        try:
            track = youtube.get_lyrics(query.video_id, cache=cache)
        except (YouTubeError, ReplayMissError) as exc:
            log.info("No YouTube Music lyrics for %s: %s", query.video_id, exc)
            track, complete = None, False
        if track is not None:
            source = f"YouTube Music ({track.source})" if track.source else "YouTube Music"
            synced = check_lrc(to_lrc(track.lines)) if track.lines else None
            if synced:
                timed = _Timed.of(synced, query.official_s)
                ytm = (timed, source)
                timing = (
                    _timing_problem(query, query.official_s)
                    or _past_the_end(query, timed)
                    or _timed_for_another_length(query, timed, known)
                )
                if not timing:
                    return Found("synced", plain=track.plain, synced=synced, source=source)
                note = note or timing
            if plain is None and track.plain:
                plain = (track.plain, source)

    if fallback is not None:  # another record's timing, when YouTube Music's can't be had
        return _from_lrclib(fallback)
    official = _official_timing(query, lrclib.known, known, ytm) if another_cut(query) else None
    if official is not None:
        timed, source = official
        note = (f"timing: another cut than the official track (the file is "
                f"{query.duration_s:.0f} s, the track {query.official_s:.0f} s)")  # fmt: skip
        words = plain or (_plain_from(timed.synced) or "", source)
        return Found("plain" if words[0] else "not_found", plain=words[0] or None,
                     source=words[1] if words[0] else None, note=note, complete=complete,
                     line_up=timed.synced, line_up_source=source)  # fmt: skip
    others = _other_cuts(query, known)
    if plain is not None:
        return Found("plain", plain=plain[0], source=plain[1], note=note, complete=complete,
                     other_cuts=others)  # fmt: skip
    return Found("not_found", note=note, complete=complete, other_cuts=others)


OTHER_CUTS = 2  # timings of one song that are tried against what's heard in the file


def _other_cuts(query: Query, known: list[_Timed]) -> tuple[str, ...]:
    """The song's own timed lyrics as they were made for other cuts of it, the nearest in
    length first (2026-12-21, "Shoulda Known": the owner's copy is 3:47, the published one
    4:28). They don't fit the file as they are, and nothing says its words are the same:
    `heard` uses them only where they're heard in it."""
    chosen: list[_Timed] = []
    length = query.duration_s or 0.0
    for timed in sorted(known, key=lambda t: abs((t.length_s or 0.0) - length)):
        name = str((timed.record or {}).get("trackName") or "")
        if len(chosen) < OTHER_CUTS and _same_name(query.title, name) and _words_fit(query, name):
            if not any(timed.same_as(other) for other in chosen):
                chosen.append(timed)
    return tuple(timed.synced for timed in chosen)


def another_cut(query: Query) -> bool:
    """The file is another cut than its official track, which is known: a rip of the
    music video with its intro, a radio edit, a fade cut short. Its length differs from
    the track's by more than LRCLIB's own tolerance, so the track's timed lyrics can't
    be trusted to fit it as they are."""
    return (
        bool(query.video_id)
        and query.official_s is not None
        and query.duration_s is not None
        and abs(query.duration_s - query.official_s) > DURATION_TOLERANCE_S
    )


def _official_timing(
    query: Query,
    records: Iterable[dict[str, Any]],
    known: list[_Timed],
    ytm: tuple[_Timed, str] | None,
) -> tuple[_Timed, str] | None:
    """The official track's timed lyrics, chosen as they would be for the track itself:
    YouTube Music's first (they're the exact track's), else the LRCLIB record of the
    track's length and version that the most records carry."""
    track = replace(query, duration_s=query.official_s)
    if ytm is not None and not (
        _past_the_end(track, ytm[0]) or _timed_for_another_length(track, ytm[0], known)
    ):
        return ytm
    _, best, _ = _best_timing(track, None, records, known)
    return (best, "LRCLIB") if best is not None else None


def _from_lrclib(timed: _Timed) -> Found:
    own = timed.record or {}
    words = _text(own.get("plainLyrics")) or _plain_from(timed.synced)
    return Found("synced", plain=words, synced=timed.synced, source="LRCLIB")


# ---- LRCLIB ----------------------------------------------------------------------------


@dataclass(frozen=True)
class _Records:
    """What LRCLIB has for a track. `record` is the track's own: `/api/get`'s answer, or
    a search result of the same name and length. `known` is every record of the same
    song it gave, of any length or version, to check a record's timing against. `complete`
    is False when a record with no times was found and the others couldn't be asked for."""

    record: dict[str, Any] | None
    known: tuple[dict[str, Any], ...] = ()
    complete: bool = True


def _lrclib(query: Query, cache: Any | None) -> _Records:
    """LRCLIB's record for the track (/api/get, then /api/search), and every record of the
    song a search finds: by the title as it is, and, when there are timed lyrics to check,
    by the song's own name without its versions and featured artists.

    The search is made too when the track's record has words and no times (2026-12-23): the
    same song is often there again, timed, put up by someone else, and was never found."""
    if not query.title or not query.artist:
        return _Records(None)
    record = None
    seconds = query.duration_s or query.official_s
    if seconds:
        params: dict[str, Any] = {"track_name": query.title, "artist_name": query.artist,
                                  "duration": int(round(seconds))}  # fmt: skip
        if query.album and query.album.strip().casefold() not in UNKNOWN_ALBUMS:
            params["album_name"] = query.album
        found = _call("get", params, cache)
        if isinstance(found, dict) and found.get("id"):
            record = found
    if record is not None and record.get("instrumental"):
        return _Records(record)
    timed = record is not None and check_lrc(record.get("syncedLyrics")) is not None
    try:
        results = _search(query.title, query.artist, cache)
    except YouTubeError as exc:
        if record is None or timed:
            raise
        log.info("lyrics: the other records of a song weren't looked for: %s", exc)
        return _Records(record, complete=False)  # its words are something meanwhile
    if record is None:
        record = next((r for r in results if _same_track(query, r)), None)
    if not timed and not any(check_lrc(r.get("syncedLyrics")) for r in results):
        return _Records(record)  # no timed lyrics at all: nothing to check
    known = [*([record] if record is not None else []), *results]
    song = parse_title(query.title).title or query.title
    if compare_key(song) != compare_key(query.title):
        try:
            known += _search(song, query.artist, cache)
        except YouTubeError as exc:
            if record is None or timed:
                raise
            log.info("lyrics: the other records of a song weren't all looked for: %s", exc)
            return _Records(record, complete=False)
    ids: set[Any] = set()
    same = []
    for other in known:
        key = a_whole_number(other.get("id"))
        if key in ids or (other is not record and not _same_song(query, other)):
            continue
        ids.add(key)
        same.append(other)
    return _Records(record, tuple(same))


def _search(title: str, artist: str, cache: Any | None) -> list[dict[str, Any]]:
    results = _call("search", {"track_name": title, "artist_name": artist}, cache)
    return [r for r in results if isinstance(r, dict)] if isinstance(results, list) else []


def _same_track(query: Query, record: dict[str, Any]) -> bool:
    seconds = query.duration_s or query.official_s
    duration = _number(record.get("duration"))
    if seconds is None or duration is None or abs(duration - seconds) > DURATION_TOLERANCE_S:
        return False
    return compare_key(str(record.get("artistName") or "")) == compare_key(query.artist) and (
        compare_key(str(record.get("trackName") or "")) == compare_key(query.title)
    )


def _same_song(query: Query, record: dict[str, Any]) -> bool:
    """A record of the same song, whatever its version or length: the same name once
    everything in brackets, versions and featured artists are left out, and the same
    artist (or one of them). Only used to look for the same timing under other lengths,
    which only a record of the very same words can have."""
    names = _song_names(str(record.get("trackName") or ""))
    if not names & _song_names(query.title):
        return False
    a, b = compare_key(query.artist), compare_key(str(record.get("artistName") or ""))
    return bool(a and b) and (a == b or f" {a} " in f" {b} " or f" {b} " in f" {a} ")


def _song_names(title: str) -> set[str]:
    bare = re.sub(r"\s*[(\[][^)\]]*[)\]]", " ", title).split(" - ")[0]
    return {compare_key(title), compare_key(parse_title(title).title), compare_key(bare)} - {""}


class _Limiter:
    def __init__(self, interval: float, clock: Callable[[], float] = time.monotonic,
                 sleep: Callable[[float], None] = time.sleep) -> None:  # fmt: skip
        self.interval, self._clock, self._sleep = interval, clock, sleep
        self._lock = threading.Lock()
        self._next_at = 0.0

    def wait(self) -> None:
        with self._lock:
            now = self._clock()
            if now < self._next_at:
                self._sleep(self._next_at - now)
            self._next_at = self._clock() + self.interval


_LIMITER = _Limiter(MIN_INTERVAL_S)


CACHE_PREFIX = "lrclib "
# What's kept of an LRCLIB record (2026-12-23): the fields read here. The rest, above all
# `lyricsfile` (the same words again in another form), was three quarters of the library's
# index, 658 MB of its 737 in the owner's.
KEPT_FIELDS = ("id", "trackName", "artistName", "albumName", "duration", "instrumental",
               "plainLyrics", "syncedLyrics")  # fmt: skip


def slim(body: Any) -> Any:
    """An LRCLIB answer (a record, a list of them, or nothing) with only `KEPT_FIELDS`."""
    if isinstance(body, dict):
        return {field: body[field] for field in KEPT_FIELDS if field in body}
    if isinstance(body, list):
        return [slim(one) if isinstance(one, dict) else one for one in body]
    return body


def slim_kept(kept: Any) -> Any:
    """An answer as the search cache keeps it (`{"body": ...}`), slimmed: for answers kept
    before 2026-12-23 (`Index.repack`)."""
    return {**kept, "body": slim(kept.get("body"))} if isinstance(kept, dict) else kept


def _call(path: str, params: dict[str, Any], cache: Any | None) -> Any:
    """One LRCLIB request: from the cache, a recording (replay mode), or the network. A
    404 is an answer ("not found") and is cached like any other, compressed and with only
    the fields that are read."""
    key = CACHE_PREFIX + f"{path} " + "&".join(f"{k}={params[k]}" for k in sorted(params))
    if cache is not None:
        hit = cache.cached_search(key, max_age_days=CACHE_DAYS)
        if hit is not None:
            return hit.get("body") if isinstance(hit, dict) else None
    replay = os.environ.get(youtube.REPLAY_ENV)
    if replay:
        body = youtube.read_recording(Path(replay), "lrclib", key)
    else:
        body = _live(path, params)
    body = slim(body)
    if cache is not None:
        cache.put_search(key, {"body": body}, packed=True)
    return body


def _live(path: str, params: dict[str, Any]) -> Any:
    import requests

    _LIMITER.wait()
    try:
        response = requests.get(API + path, params=params, timeout=TIMEOUT_S,
                                headers={"User-Agent": USER_AGENT})  # fmt: skip
    except requests.exceptions.RequestException as exc:
        if youtube.is_offline(exc):  # nobody's trouble but the line's: a job waits for it
            raise OfflineError() from exc
        raise YouTubeError(f"LRCLIB couldn't be reached: {exc}") from exc
    if response.status_code == 404:
        return None
    if response.status_code != 200:
        raise YouTubeError(f"LRCLIB answered HTTP {response.status_code}; try again later.")
    try:
        return whole_words(response.json())
    except ValueError as exc:
        raise YouTubeError("LRCLIB gave an answer we can't read.") from exc


# ---- guards ----------------------------------------------------------------------------


@dataclass(frozen=True)
class _Timed:
    """One set of timed lyrics, read for comparing: each line that has words, as (time,
    words in `compare_key` form), the time of the last line, the length it says it was
    timed for, and the LRCLIB record it came from (None for YouTube Music's)."""

    synced: str
    lines: tuple[tuple[float, str], ...]
    times: tuple[float, ...]
    last_s: float
    length_s: float | None
    record: dict[str, Any] | None = None

    @classmethod
    def of(
        cls, synced: str, length_s: float | None, record: dict[str, Any] | None = None
    ) -> _Timed:
        stamped = []
        last = 0.0
        for match in map(_LINE.fullmatch, synced.splitlines()):
            if match is None:
                continue
            fraction = match.group(3) or "0"
            at = int(match.group(1)) * 60 + int(match.group(2))
            at += int(fraction) / 10 ** len(fraction)
            last = max(last, at)
            words = compare_key(match.group(4))
            if words:
                stamped.append((at, words))
        length = length_s if length_s is not None and 0 < length_s <= LONGEST_S else None
        return cls(synced, tuple(stamped), tuple(at for at, _ in stamped), last, length, record)

    @classmethod
    def of_record(cls, record: dict[str, Any]) -> _Timed | None:
        synced = check_lrc(record.get("syncedLyrics"))
        return cls.of(synced, _number(record.get("duration")), record) if synced else None

    def same_as(self, other: _Timed) -> bool:
        """Made for the same recording: most lines have the same words at the same time,
        taken in order, each line of one paired with at most one of the other (a chorus
        sung twice in a row mustn't pair a line with its own repeat)."""
        if not self.lines or not other.lines:
            return False
        if self.times == other.times:
            return True
        shared, start = 0, 0
        for at, words in self.lines:
            low = max(start, bisect.bisect_left(other.times, at - SAME_TIME_S))
            high = bisect.bisect_right(other.times, at + SAME_TIME_S)
            for i in range(low, high):
                if fuzz.ratio(words, other.lines[i][1]) >= SAME_WORDS:
                    shared, start = shared + 1, i + 1
                    break
        return shared >= SAME_LINES * min(len(self.lines), len(other.lines))


def _best_timing(
    query: Query,
    record: dict[str, Any] | None,
    records: Iterable[dict[str, Any]],
    known: list[_Timed],
) -> tuple[_Timed | None, _Timed | None, str | None]:
    """The LRCLIB timing to use: (chosen, fallback, why).

    `chosen` is the track's own record's timing if it can be trusted and far more
    records of the file's length don't carry another (`OUTVOTED`). Otherwise `fallback`
    is another record of the same name, version and length whose timing can be trusted
    (of several, the one the most records carry), to use only if YouTube Music has no
    timing for the exact track: YouTube Music's belongs to it, another record's only to
    its length. `why` says why the own record's timing can't be trusted, if it can't."""
    why: str | None = None
    own = _Timed.of_record(record) if record is not None else None
    if own is not None:
        why = _trust_problem(query, own, known)
    trusted = own if why is None else None
    seconds = query.duration_s or query.official_s
    if seconds is None:
        return trusted, None, why
    mine = _support(trusted, known, seconds) if trusted is not None else 0
    if trusted is not None and OUTVOTED * mine >= _near_count(known, seconds):
        return trusted, None, None
    best: tuple[int, _Timed] | None = None
    ids = {a_whole_number(record.get("id"))} if record is not None else set()
    for other in records:
        key = a_whole_number(other.get("id"))
        if key in ids or other.get("instrumental"):
            continue
        ids.add(key)
        timed = _Timed.of_record(other)
        if (
            timed is None
            or timed.length_s is None
            or abs(timed.length_s - seconds) > DURATION_TOLERANCE_S
            or (trusted is not None and timed.same_as(trusted))
            or not _same_name(query.title, str(other.get("trackName") or ""))
            or _trust_problem(query, timed, known) is not None
        ):
            continue
        support = _support(timed, known, seconds)
        if best is None or support > best[0]:
            best = (support, timed)
    if trusted is not None:
        if best is not None and best[0] >= OUTVOTED and best[0] > (OUTVOTED - 1) * mine:
            return None, best[1], None  # outvoted: YouTube Music's first, if it has any
        return trusted, None, None
    return None, (best[1] if best else None), why


def _near(length: float | None, seconds: float) -> bool:
    """A record's length is the file's, give or take what LRCLIB's whole seconds and an
    encoder's padding make of it."""
    return length is not None and abs(length - seconds) <= SAME_LENGTH_S


def _near_count(known: list[_Timed], seconds: float) -> int:
    return sum(1 for one in known if _near(one.length_s, seconds))


def _support(timed: _Timed, known: list[_Timed], seconds: float) -> int:
    """How many records of the file's length carry this timing (its own record too)."""
    return sum(1 for one in known if _near(one.length_s, seconds) and timed.same_as(one))


def _trust_problem(query: Query, timed: _Timed, known: list[_Timed]) -> str | None:
    """Why an LRCLIB record's timed lyrics can't be trusted for the track, if they can't."""
    own = timed.record or {}
    return (
        _version_problem(query, str(own.get("trackName") or ""))
        or _timing_problem(query, timed.length_s)
        or _past_the_end(query, timed)
        or _timed_for_another_length(query, timed, known)
    )


def _same_name(ours: str, theirs: str) -> bool:
    """The same name for a track, featured artists and versions aside: "I Miss You
    (feat. Julia Michaels)" and "I Miss You" are, "Secrets (from One Night In Malibu)"
    and "Secrets" (a live album's take, and the studio one) aren't."""
    a, b = parse_title(ours), parse_title(theirs)
    return compare_key(a.title) == compare_key(b.title) and {
        compare_key(junk) for junk in a.junk_removed
    } == {compare_key(junk) for junk in b.junk_removed}


def _versions(title: str, tokens: Iterable[str] = ()) -> frozenset[str]:
    """The versions that change a song's timing: every kind but clean, explicit and
    remastered, read from `tokens` ("remix:lucian") and from what `title` names."""
    kinds = {token.split(":", 1)[0].strip().casefold() for token in tokens}
    kinds |= {token.split(":", 1)[0] for token in parse_title(title).version_tokens}
    return frozenset(kind for kind in kinds if kind and kind not in SOFT_VERSION_KINDS)


def _version_problem(query: Query, track_name: str) -> str | None:
    """The file is another version than LRCLIB's record: a remix and the original, an
    extended mix and the single, a live take and the studio one."""
    ours = _versions(query.title, query.versions)
    theirs = _versions(track_name)
    if ours == theirs:
        return None
    if ours - theirs:
        return f"version_uncertain: the track is {_a(ours - theirs)} version, LRCLIB's record isn't"
    return f"version_uncertain: LRCLIB's record is {_a(theirs - ours)} version, the track isn't"


def _a(kinds: Iterable[str]) -> str:
    named = " and ".join(sorted(kinds))
    return f"{'an' if named[:1] in ('a', 'e', 'i', 'o', 'u') else 'a'} {named}"


def _words_fit(query: Query, track_name: str) -> bool:
    """Whether a record's words may be shown, untimed, for the track: the song's own
    words are, for a remix or a live take of it too; a remix's words aren't for the
    song (it may have a verse of its own), and no words are for an instrumental."""
    ours = _versions(query.title, query.versions)
    theirs = _versions(track_name)
    return theirs <= ours and "instrumental" not in ours - theirs


def _timing_problem(query: Query, timed_for: float | None) -> str | None:
    """Synced lyrics timed for a different length than the file (e.g. a video intro)."""
    if query.duration_s is None or timed_for is None:
        return None
    if abs(query.duration_s - timed_for) > DURATION_TOLERANCE_S:
        return (f"timing: the file is {query.duration_s:.0f} s, the lyrics were timed for "
                f"{timed_for:.0f} s")  # fmt: skip
    return None


def _past_the_end(query: Query, timed: _Timed) -> str | None:
    """Timed lines that go on after the song has ended were timed for a longer cut. The
    file's own length is the end, when it's known (a record's is rounded)."""
    end = query.duration_s if query.duration_s is not None else timed.length_s
    if end is not None and timed.last_s > end + PAST_END_S:
        return (f"timing: the lines run to {_clock(timed.last_s)}, past the end of the song "
                f"({_clock(end)})")  # fmt: skip
    return None


def _timed_for_another_length(query: Query, timed: _Timed, known: list[_Timed]) -> str | None:
    """The same timing on LRCLIB under other lengths: it was made for the length most of
    those records have, or for the official track's if a record of that length has it."""
    seconds = query.duration_s or query.official_s
    if seconds is None:
        return None
    carriers = [o for o in known if o.length_s is not None and timed.same_as(o)]
    lengths = [o.length_s for o in carriers if o.length_s is not None]
    if timed.record is None and timed.length_s is not None:
        lengths.append(timed.length_s)  # YouTube Music's own, for the official track
    if not lengths:
        return None
    official = query.official_s
    if official is not None and abs(official - seconds) <= DURATION_TOLERANCE_S:
        # The file is the official track: the same timing under other lengths was copied
        # from it (Faded's album timing, under its music video's length eleven times).
        # Unless the track is a take its title names ("Secrets (from One Night In
        # Malibu)", a live one) and most records carrying the timing are another name's,
        # of another length: then it's that song's, copied onto the take's (Secrets: 17
        # records of the studio song, 3 of the live take, which runs 7 s longer).
        if parse_title(query.title).junk_removed:
            away = [
                o for o in carriers
                if not _near(o.length_s, seconds)
                and not _same_name(query.title, str((o.record or {}).get("trackName") or ""))
            ]  # fmt: skip
            if 2 * len(away) > len(lengths):
                name = str((away[0].record or {}).get("trackName") or "")
                return (f"timing: these timed lyrics are another recording's: on LRCLIB "
                        f"{len(away)} times as \"{name}\"")  # fmt: skip
        return None
    if official is not None and any(
        abs(length - official) <= DURATION_TOLERANCE_S for length in lengths
    ):
        return (f"timing: these timed lyrics are the official track's ({official:.0f} s); "
                f"the file is {seconds:.0f} s")  # fmt: skip
    here = sum(_near(length, seconds) for length in lengths)
    if 2 * here < len(lengths):
        away = [length for length in lengths if not _near(length, seconds)]
        usual = max(away, key=lambda x: sum(abs(x - y) <= DURATION_TOLERANCE_S for y in away))
        return (f"timing: these timed lyrics are on LRCLIB {len(lengths) - here} times for a "
                f"song of {usual:.0f} s; the file is {seconds:.0f} s")  # fmt: skip
    return None


def _clock(seconds: float) -> str:
    return f"{int(seconds) // 60}:{int(seconds) % 60:02d}"


# ---- LRC -------------------------------------------------------------------------------


def check_lrc(text: Any) -> str | None:
    """`text` if it's valid LRC, else None: every non-blank line is `[mm:ss.xx]words` or
    a heading, and the times never go backwards.

    The headings kept are `[ar:]`, `[ti:]` and `[offset:]`. Any other of that form (letters
    and a colon in square brackets: "[al:…]", "[by:…]", "[length:…]") says nothing about the
    times, and is left out of what's given back (2026-12-23: one of them refused a whole
    set, so good timed lyrics were passed over, and ones the owner pasted into Edit Details
    were kept as words with the times in them). Anything else refuses the whole."""
    if not isinstance(text, str) or not text.strip():
        return None
    last = -1.0
    timed = 0
    kept: list[str] = []
    lines = text.splitlines(keepends=True)
    for raw in lines:
        line = raw.strip()
        if not line:
            kept.append(raw)
            continue
        stamp = _LINE.fullmatch(line)
        if stamp is not None:
            minutes, seconds, fraction = stamp.group(1), stamp.group(2), stamp.group(3) or "0"
            if int(seconds) >= 60:
                return None
            at = int(minutes) * 60 + int(seconds) + int(fraction) / 10 ** len(fraction)
            if at < last:
                return None
            last = at
            timed += 1
            kept.append(raw)
            continue
        header = _HEADER.fullmatch(line)
        if header is None:
            return None
        if header.group(1).casefold() in HEADERS_ALLOWED:
            kept.append(raw)
    if not timed:
        return None
    return text if len(kept) == len(lines) else "".join(kept)


def each_time_a_line(text: str) -> str:
    """Timed words with a line for each time: one sung more than once can carry all of its times
    ("[00:12.00][00:45.00]Chorus"), and those lines are in no order of time. As it was, if none
    does, or anything in it is neither a timed line nor a heading (`trouble` says which)."""
    heads: list[str] = []
    timed: list[tuple[int, str]] = []
    several = False
    for line in (line.strip() for line in text.splitlines()):
        rest, times = line, []
        while (stamp := _STAMP.match(rest)) is not None:
            minutes, seconds, fraction = stamp.group(1), stamp.group(2), stamp.group(3) or "0"
            if int(seconds) >= 60:
                return text
            ms = (int(minutes) * 60 + int(seconds)) * 1000
            times.append(ms + int(fraction) * 1000 // 10 ** len(fraction))
            rest = rest[stamp.end() :]
        if times:
            several = several or len(times) > 1
            timed += [(ms, rest) for ms in times]
        elif not line or _HEADER.fullmatch(line):
            heads += [line] if line else []
        else:
            return text
    if not several:
        return text
    timed.sort(key=lambda one: one[0])
    return "\n".join([*heads, to_lrc(timed).strip()])


def trouble(text: str) -> str | None:
    """Why `check_lrc` won't have words that do have times in them, in a sentence naming the
    first line that's wrong; None for ones it takes, and for ones with no times at all.
    (2026-12-28: one line added by hand without a time, or a "[Chorus]", and the whole song
    was saved as plain words with the times in them, with nothing said.)"""
    lines = [line.strip() for line in text.splitlines()]
    if not any(_LINE.fullmatch(line) for line in lines) or check_lrc(text) is not None:
        return None
    last = -1.0
    for number, line in enumerate(lines, start=1):
        stamp = _LINE.fullmatch(line)
        if stamp is None:
            if not line or _HEADER.fullmatch(line):
                continue
            return (
                f"Line {number} (“{_start_of(line)}”) has no time in front of it, and others do. "
                "Give it one, or take it out: a song's lyrics are timed all through, or not at all."
            )
        minutes, seconds, fraction = stamp.group(1), stamp.group(2), stamp.group(3) or "0"
        if int(seconds) >= 60:
            return f"Line {number}'s time, {minutes}:{seconds}, isn't one: seconds go up to 59."
        at = int(minutes) * 60 + int(seconds) + int(fraction) / 10 ** len(fraction)
        if at < last:
            return (
                f"Line {number} (“{_start_of(stamp.group(4).strip())}”) is timed earlier than the "
                "line before it. Put its time right, or put the lines in the order they're sung."
            )
        last = at
    return None


def _start_of(line: str) -> str:
    return line if len(line) <= 30 else line[:29].rstrip() + "…"


def shifted(text: str, seconds: float) -> str | None:
    """Valid LRC with every line `seconds` sooner (later when negative), none before
    0:00, and its headers as they were; None if `text` isn't valid LRC. For a song
    whose file is swapped for one whose sound starts that much sooner (the 256 swap)."""
    checked = check_lrc(text)
    if checked is None:
        return None
    out = []
    for raw in checked.splitlines():
        rest, times = raw.strip(), []
        # A line sung more than once can carry a time for each: "[00:12.00][00:45.00]".
        while (stamp := _STAMP.match(rest)) is not None:
            minutes, secs, fraction = stamp.group(1), stamp.group(2), stamp.group(3) or "0"
            ms = (int(minutes) * 60 + int(secs)) * 1000
            ms += int(fraction) * 1000 // 10 ** len(fraction)
            times.append(to_lrc([(round(ms - seconds * 1000), "")]).rstrip("\n"))
            rest = rest[stamp.end() :]
        out.append("".join(times) + rest if times else raw)
    return "\n".join(out) + "\n"


def to_lrc(lines: Iterable[tuple[int, str]]) -> str:
    """Timed lines (milliseconds, text) as LRC."""
    out = []
    for ms, words in lines:
        centis = max(0, int(ms)) // 10
        out.append(f"[{centis // 6000:02d}:{centis // 100 % 60:02d}.{centis % 100:02d}]{words}")
    return "\n".join(out) + "\n"


def plain_from(synced: str | None) -> str | None:
    """The words of timed lyrics, without their times."""
    return _plain_from(synced)


def _plain_from(synced: str | None) -> str | None:
    if not synced:
        return None
    words = [m.group(4).strip() for m in map(_LINE.fullmatch, synced.splitlines()) if m]
    return "\n".join(words).strip() or None


def _text(value: Any) -> str | None:
    return value.strip() if isinstance(value, str) and value.strip() else None


def _number(value: Any) -> float | None:
    return float(value) if isinstance(value, int | float) and not isinstance(value, bool) else None
