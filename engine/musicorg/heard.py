"""Lyrics timed from what's heard in a song, for one nobody has published timing for.

The owner, 2026-12-21, of a mashup and of songs whose lyrics don't light up: "is there
anyway to include the changes that youd make on your own, so the song ... would be able to
sync if downloaded, or when played?" About a quarter of their library has no timed lyrics,
because no lyrics site has any: rips of videos, fans' remixes, and mashups.

Most of those were put up as a video, and the video service writes automatic captions for
many videos: every word it hears, with the moment it's sung. Those words are often wrong
("the chaines of other people in beler"), so they're never shown. They're used as a clock:

1. **A song whose words are known** (`place_words`): the words are lined up with what was
   heard, and each line starts where its first words were heard. A line that wasn't heard
   clearly goes between its neighbours, at the pace the song is sung.
2. **A mashup, or a remix nobody published the words of** (`find_parts`, `piece_together`):
   its maker mostly lists the songs it's made of under the video ("Acapella: … - …"); for
   whatever those don't account for, the song service is searched for the heard words
   themselves. Each song's own timed lyrics are published; the stretches of them that are heard
   are found in it and put in its order, at whatever speed the maker played them.

What's heard belongs to the upload, so the file's sound is lined up with the upload's
first (`videolyrics.time_map`, one download's worth against the daily limit, unless the
file is that very upload): another cut's captions never time a file. An answer that isn't
sure enough is no answer: the words are then shown untimed, as before.

Nothing is written here. The answer is kept in the index: for good when there is one."""

from __future__ import annotations

import hashlib
import logging
import re
import statistics
from collections import defaultdict
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path, PurePosixPath, PureWindowsPath
from typing import Any

from rapidfuzz import fuzz

from musicorg import browse, fingerprint, lyrics, tags, videolyrics, youtube
from musicorg.errors import DailyLimitError, MusicOrgError, YouTubeBlockedError
from musicorg.index import Index
from musicorg.library import Library
from musicorg.normalize import compare_key
from musicorg.videolyrics import Cue, Spend, Timed, words_of

log = logging.getLogger(__name__)

Line = tuple[float, str]

HOW = "heard"
CACHE_DAYS = videolyrics.TIMED_DAYS  # for one file, or one video: neither changes
MISS_CACHE_DAYS = 14  # captions, or an upload that has them, may turn up

# ---- a song whose words are known --------------------------------------------------------

LINE_HEARD = 0.5  # of a line's words, for the line to be placed by its own
LINES_HEARD = 0.5  # of the lines, for the timing to be used at all
MOST_GUESSED = 8  # lines in a row that weren't heard: more, and the middle ones are anywhere
ENDS_GUESSED = 4  # the same before the first line heard, or after the last: nothing holds them
PACE_S = (0.12, 0.33, 0.9)  # seconds a word: the least, the usual, the most
# "[Chorus]", "[Verse 1: Eminem]", "(Verse 2)", "(Repeat chorus)", "(Hook x2)". Any other
# line in round brackets is sung: "(I want it that way)".
_HEADING = re.compile(
    r"\s*(?:\[[^\]]*\]|\((?:(?:repeat|guitar)\s+)?(?:(?:pre|post)[\s-]?)?"
    r"(?:chorus|verse|bridge|intro|outro|hook|refrain|interlude|instrumental|solo|break|"
    r"breakdown|coda|repeat)(?:\s*\d+)?(?:\s*[:x×-][^)]*)?\))\s*:?\s*",
    re.IGNORECASE,
)
_BACKING = re.compile(r"\([^)]*\)")


@dataclass(frozen=True)
class _Heard:
    at: float
    word: str


def heard_words(cues: Sequence[Cue]) -> list[_Heard]:
    """Every word of the captions with its moment. A label's own caption has one time for
    the whole line; its later words are taken to follow at the usual pace."""
    found: list[_Heard] = []
    start, after = 0.0, 0
    for word in videolyrics._caption_words(cues):
        start, after = (word.time_s, 0) if word.exact else (start, after + 1)
        found.append(_Heard(start + after * PACE_S[1], word.word))
    return found


def sung(text: str) -> list[str]:
    """The lines of a song's words that are sung: no blank ones and no headings."""
    return [
        " ".join(line.split())
        for line in text.splitlines()
        if words_of(line) and not _HEADING.fullmatch(line)
    ]


def place_words(text: str, cues: Sequence[Cue]) -> list[Line] | None:
    """The words with the moment each line is sung, or None when too few of them are
    heard in the captions for the times to be trusted. A line all in round brackets is
    sung behind another, where it may not be heard: when they're what's in the way, the
    song is timed without them."""
    lines, heard = sung(text), heard_words(cues)
    led = [line for line in lines if not _BACKING.fullmatch(line)]
    return _place(lines, heard) or (_place(led, heard) if len(led) < len(lines) else None)


def _place(lines: list[str], heard: list[_Heard]) -> list[Line] | None:
    if len(heard) < videolyrics.MIN_CAPTION_WORDS or len(lines) < videolyrics.MIN_ANCHORS:
        return None
    flat, owner = [], []
    counts = []
    for number, line in enumerate(lines):
        words = words_of(line)
        counts.append(len(words))
        flat += words
        owner += [(number, place) for place in range(len(words))]
    pairs = videolyrics._pair_words(flat, [h.word for h in heard])
    matched: dict[int, list[tuple[int, float]]] = defaultdict(list)
    for mine, theirs in sorted(pairs.items()):
        number, place = owner[mine]
        matched[number].append((place, heard[theirs].at))
    paces = [
        (later[1] - sooner[1]) / (later[0] - sooner[0])
        for found in matched.values()
        for sooner, later in zip(found, found[1:], strict=False)
        if 0 < later[1] - sooner[1] < 4
    ]
    pace = statistics.median(paces) if paces else PACE_S[1]
    pace = min(max(pace, PACE_S[0]), PACE_S[2])
    starts: dict[int, float] = {}
    for number, found in matched.items():
        enough = len(found) / counts[number] >= LINE_HEARD and (
            len(found) >= 2 or counts[number] == 1
        )
        # Heard from its third word at the latest: further in, its start is a guess.
        if enough and found[0][0] <= 2:
            starts[number] = max(0.0, found[0][1] - found[0][0] * pace)
    if len(starts) < max(videolyrics.MIN_ANCHORS, LINES_HEARD * len(lines)):
        return None
    known = sorted(starts)
    if max(b - a - 1 for a, b in zip(known, known[1:], strict=False)) > MOST_GUESSED:
        return None
    if max(known[0], len(lines) - 1 - known[-1]) > ENDS_GUESSED:
        return None
    # A line that wasn't heard goes where the song's usual pace puts it, from one line's
    # start to the next's: that counts the breath between them, which `pace` doesn't.
    steps = [
        (starts[number + 1] - starts[number]) / counts[number]
        for number in known
        if number + 1 in starts and counts[number]
    ]
    stride = max(pace, statistics.median(steps)) if steps else pace
    times: list[float] = []
    for number in range(len(lines)):
        if number in starts:
            at = starts[number]
        else:
            before = max((k for k in known if k < number), default=None)
            after = min((k for k in known if k > number), default=None)
            if before is None:
                assert after is not None
                at = max(0.0, starts[after] - sum(counts[number:after]) * stride)
            else:
                ahead = sum(counts[before:number])
                at = starts[before] + ahead * stride
                if after is not None:  # never later than its share of the way there
                    whole = sum(counts[before:after])
                    at = min(at, starts[before]
                             + (starts[after] - starts[before]) * ahead / whole)  # fmt: skip
        times.append(max(at, times[-1]) if times else at)
    return list(zip(times, lines, strict=True))


# ---- a mashup: the songs it's made of, pieced together --------------------------------------

PHRASE_WORDS = 14  # searched for at once: enough to be one song's
FIRST_PHRASES = 8  # from all through it, to begin with
PHRASES = 20  # at most
PARTS = 8  # songs looked at, at most
WORD_ALIKE = 70  # two words are the same one misheard, from this much alike (of 100)
HEARD_AT_ALL = 0.55  # of a line's letters, for a place it may be sung
TEMPOS = tuple(n / 100 for n in range(80, 126))  # how fast a maker plays a song
STEP_S = 1.0
GAP_LINES, GAP_S = 4, 25.0  # inside one stretch: lines not heard, and time without one
MIN_STRETCH = 6.0  # words heard, less the error: two short lines by chance aren't a stretch
MIN_PART = 4  # lines heard in one stretch, for a song to be one of its parts …
MIN_PART_SCORE = 14.0  # … and that stretch's score
MIN_MADE = 10  # lines, for the whole
MIN_EXPLAINED = 0.6  # of the words heard fall in the stretches
ENOUGH_EXPLAINED = 0.85  # and from here on, no more songs are looked for
CLEAR_AFTER_S = 5.0  # the last line of a stretch goes away when nothing follows it


@dataclass(frozen=True)
class Part:
    """One of the songs a mashup is made of, and its own timed lyrics."""

    title: str
    artist: str
    lines: tuple[Line, ...]


@dataclass(frozen=True)
class _Stretch:
    score: float
    part: int
    tempo: float  # seconds of the mashup for a second of the song
    offset: float
    first: int
    last: int
    heard: int

    def span(self, parts: Sequence[Part]) -> tuple[float, float]:
        lines = parts[self.part].lines
        return (lines[self.first][0] * self.tempo + self.offset,
                lines[self.last][0] * self.tempo + self.offset)  # fmt: skip

    def over(self, parts: Sequence[Part]) -> float:
        """When its last line is over: by the song's next one, or a few seconds on."""
        lines = parts[self.part].lines
        ends = self.span(parts)[1]
        over = ends + CLEAR_AFTER_S
        if self.last + 1 < len(lines):
            over = min(over, lines[self.last + 1][0] * self.tempo + self.offset)
        return max(over, ends + 1.5)


def _alike(a: str, b: str, memo: dict[tuple[str, str], float]) -> float:
    if a == b:
        return 1.0
    known = memo.get((a, b))
    if known is None:
        ratio = fuzz.ratio(a, b)
        known = memo[(a, b)] = ratio / 100 if ratio >= WORD_ALIKE else 0.0
    return known


def _heard_from(
    line: Sequence[str], heard: Sequence[_Heard], start: int, memo: dict[tuple[str, str], float]
) -> float:
    """How much of a line (by its letters) is heard, in its order, from a word on."""
    reach = min(len(heard) - start, int(len(line) * 1.5) + 2)
    above = [0.0] * (reach + 1)
    for word in line:
        row = [0.0] * (reach + 1)
        for j in range(1, reach + 1):
            same = _alike(word, heard[start + j - 1].word, memo) * len(word)
            row[j] = max(above[j], row[j - 1], above[j - 1] + same)
        above = row
    return max(above) / sum(map(len, line))


def piece_together(cues: Sequence[Cue], parts: Sequence[Part]) -> list[Line] | None:
    """The lines of its songs that a mashup plays, at the moments it plays them, or None
    if too little of what's heard is accounted for. A stretch is a run of one song's lines
    that all sit where they should at one speed: that's what tells a chorus sung twice
    apart, and what a word heard wrong can't upset."""
    heard = heard_words(cues)
    if len(heard) < videolyrics.MIN_CAPTION_WORDS or not parts:
        return None
    taken = _chosen(heard, parts)
    made: list[Line] = []
    explained = 0
    for place, stretch in enumerate(taken):
        song = parts[stretch.part].lines
        for at, text in song[stretch.first : stretch.last + 1]:
            made.append((max(0.0, at * stretch.tempo + stretch.offset), text))
        begins, over = stretch.span(parts)[0], stretch.over(parts)
        explained += sum(begins - 1 <= word.at <= over for word in heard)
        following = taken[place + 1].span(parts)[0] if place + 1 < len(taken) else None
        if following is None or following - over > 1:
            made.append((over, ""))
    log.info("heard: %d stretches of %d song(s), %d%% of the words", len(taken),
             len({s.part for s in taken}), 100 * explained // len(heard))  # fmt: skip
    if sum(bool(text) for _, text in made) < MIN_MADE or explained < MIN_EXPLAINED * len(heard):
        return None
    return sorted(made, key=lambda line: line[0])


def _chosen(heard: Sequence[_Heard], parts: Sequence[Part]) -> list[_Stretch]:
    """The stretches of its songs a mashup plays, in its order, the surest chosen first
    and none over another."""
    memo: dict[tuple[str, str], float] = {}
    # Each place a line may be sung: (its part, its number, its moment there, heard at, words).
    places: list[tuple[int, int, float, float, float]] = []
    for part, song in enumerate(parts):
        for number, (at, text) in enumerate(song.lines):
            line = words_of(text)
            if len(line) < 3:
                continue
            for start, word in enumerate(heard):
                if not (_alike(line[0], word.word, memo) or _alike(line[1], word.word, memo)):
                    continue
                share = _heard_from(line, heard, start, memo)
                if share >= HEARD_AT_ALL:
                    places.append((part, number, at, word.at, share * len(line)))
    stretches = [s for part in range(len(parts)) for s in _stretches(part, places)]
    taken: list[_Stretch] = []
    for stretch in sorted(stretches, key=lambda s: -s.score):
        begins, ends = stretch.span(parts)
        if all(ends < s.span(parts)[0] - 0.3 or begins > s.span(parts)[1] + 0.3 for s in taken):
            taken.append(stretch)
    # A song is one of its parts once one stretch of it is long enough not to be chance.
    real = {s.part for s in taken if s.heard >= MIN_PART and s.score >= MIN_PART_SCORE}
    return sorted((s for s in taken if s.part in real), key=lambda s: s.span(parts)[0])


def _stretches(part: int, places: Sequence[tuple[int, int, float, float, float]]) -> list[_Stretch]:
    """Every run of one song's lines that sits at one steady speed and shift."""
    mine = [p for p in places if p[0] == part]
    found: list[_Stretch] = []
    for tempo in TEMPOS:
        shifts: dict[int, dict[int, tuple[int, int, float, float, float]]] = defaultdict(dict)
        for place in mine:
            step = round((place[3] - place[2] * tempo) / STEP_S)
            for near in (step, step + 1):
                best = shifts[near].get(place[1])
                if best is None or place[4] > best[4]:
                    shifts[near][place[1]] = place
        for lines in shifts.values():
            run: list[tuple[int, int, float, float, float]] = []
            for place in [*(lines[n] for n in sorted(lines)), None]:
                if place is not None and run and (
                    place[1] - run[-1][1] <= GAP_LINES and place[2] - run[-1][2] < GAP_S
                ):  # fmt: skip
                    run.append(place)
                    continue
                if len(run) >= 2:
                    offset = statistics.median(p[3] - p[2] * tempo for p in run)
                    error = statistics.mean(abs(p[3] - p[2] * tempo - offset) for p in run)
                    score = sum(p[4] for p in run) * (1 - min(error, 0.9))
                    if score >= MIN_STRETCH:
                        found.append(_Stretch(score, part, tempo, offset, run[0][1], run[-1][1],
                                              len(run)))  # fmt: skip
                run = [place] if place is not None else []
    return found


_NAMED = re.compile(r"(?:[^:]{2,24}:\s*)?(?P<artist>[^:]{1,60}?)\s+[-–—]\s+(?P<titles>.{1,120})")


def named_songs(description: str, credited: str) -> list[tuple[str, str]]:
    """The songs a mashup's maker lists under the video, as (artist, title): a line each,
    "Acapella: Artist - Title", with " / " between two titles. Only by an artist the
    mashup credits: a description also lists records for sale and other videos."""
    names = f" {compare_key(credited)} "
    found: list[tuple[str, str]] = []
    for line in description.splitlines():
        match = _NAMED.fullmatch(line.strip())
        if match is None or "://" in line:
            continue
        artist = match["artist"].strip()
        key = compare_key(artist)
        if key and f" {key} " in names:
            found += [(artist, t.strip()) for t in match["titles"].split(" / ") if t.strip()]
    return list(dict.fromkeys(found))[:PARTS]


def _named_parts(index: Index, description: str, credited: str, failed: list[str]) -> list[Part]:
    parts: list[Part] = []
    for artist, title in named_songs(description, credited):
        try:
            songs = youtube.search_songs(f"{artist} {title}", 5, cache=index)
        except YouTubeBlockedError:
            raise
        except MusicOrgError as exc:
            log.info("heard: a song of the mashup wasn't looked up: %s", exc)
            failed.append(title)
            continue
        wanted = compare_key(title)
        for song in songs:
            theirs = any(compare_key(name) == compare_key(artist) for name in song.artists)
            if theirs and f" {compare_key(song.title)} ".startswith(f" {wanted} "):
                part = _part(index, song, failed)
                if part is not None:
                    parts.append(part)
                break
    return parts


def find_parts(
    index: Index,
    cues: Sequence[Cue],
    credited: str,
    named: Sequence[Part] = (),
    failed: list[str] | None = None,
) -> list[Part]:
    """The songs a mashup is made of: those its maker names (`named`), then, for whatever
    of it they don't account for, songs found by searching for the words heard there. A
    song by somebody it credits is looked at; any other only once two phrases found it.
    (A wrong guess costs a lookup and no more: `_chosen` wants its lines heard.) What
    couldn't be asked just now goes in `failed`: the answer isn't the last word then."""
    failed = [] if failed is None else failed
    heard = heard_words(cues)
    names = compare_key(credited)
    told: dict[str, tuple[int, youtube.Candidate]] = {}
    looked_at: dict[str, Part | None] = {}
    asked: set[str] = set()  # a chorus heard again is the same phrase, and is asked once

    def said(start: int) -> str:
        return " ".join(word.word for word in heard[start : start + PHRASE_WORDS])

    def ask(starts: Sequence[int]) -> None:
        for phrase in map(said, starts):
            if len(asked) >= PHRASES or phrase in asked:
                continue
            asked.add(phrase)
            try:
                found = youtube.search_songs(phrase, 3, cache=index)
            except YouTubeBlockedError:
                raise
            except MusicOrgError as exc:
                log.info("heard: a phrase wasn't looked up: %s", exc)
                failed.append(phrase)
                continue
            for song in found[:3]:
                by = any(compare_key(name) in names for name in song.artists if compare_key(name))
                key = compare_key(f"{song.artists[0] if song.artists else ''} {song.title}")
                count = told[key][0] if key in told else 0
                told[key] = (count + (2 if by else 1), song)

    def parts() -> list[Part]:
        for key, (count, song) in sorted(told.items(), key=lambda t: -t[1][0]):
            if count >= 2 and key not in looked_at and len(looked_at) < PARTS:
                looked_at[key] = _part(index, song, failed)
        return [*named, *(part for part in looked_at.values() if part is not None)]

    last = max(1, len(heard) - PHRASE_WORDS)
    if not named:
        ask(range(0, last, max(PHRASE_WORDS, last // FIRST_PHRASES)))
    while True:
        found = parts()
        spans = [(s.span(found)[0] - 1, s.over(found)) for s in _chosen(heard, found)]
        left = [
            start
            for start in range(0, last, PHRASE_WORDS // 2)
            if not any(
                begins <= word.at <= over
                for word in heard[start : start + PHRASE_WORDS]
                for begins, over in spans
            )
        ]
        enough = len(left) * (PHRASE_WORDS // 2) < (1 - ENOUGH_EXPLAINED) * len(heard)
        left = [start for start in left if said(start) not in asked]
        if enough or not left or len(asked) >= PHRASES:
            return found
        # Four at a time from all through what's left: one song found accounts for more.
        ask([left[n * len(left) // 4] for n in range(min(4, len(left)))])


def _part(index: Index, song: youtube.Candidate, failed: list[str]) -> Part | None:
    artist = ", ".join(song.artists)
    length = float(song.duration_s) if song.duration_s else None
    query = lyrics.Query(title=song.title, artist=artist, album=song.album, duration_s=length,
                         video_id=song.video_id, official_s=length)  # fmt: skip
    try:
        published = lyrics.find(query, cache=index).synced
    except YouTubeBlockedError:
        raise
    except MusicOrgError as exc:
        log.info("heard: the lyrics of %s weren't looked up: %s", song.title, exc)
        failed.append(song.title)
        return None
    if not published:
        return None
    lines = [(at, line) for at, line in videolyrics.lines_of(published) if words_of(line)]
    return Part(song.title, artist, tuple(lines))


# ---- the whole thing -----------------------------------------------------------------------

UPLOADS = 3  # videos whose captions are looked at, at most
SAME_LENGTH_S = 2.0  # the owner's rip and the upload it came from
LONGEST_MASHUP_S = 900.0  # a set of an hour has far too many words to try every song at
MADE_OF_SONGS = re.compile(
    r"\b(?:mash ?-?up|bootleg|remix|mix|vs|flip|blend|edit|r)\b", re.IGNORECASE
)


@dataclass(frozen=True)
class Song:
    """What's known of the song: a library file (`path`), or an upload that's being played
    from the service (`video_id` alone). `words` are its lyrics, untimed, when it has any."""

    title: str
    artist: str
    duration_s: float | None
    words: str | None = None
    path: Path | None = None
    video_id: str | None = None  # the video its sound is, when that's known
    called: str | None = None  # the name the owner's rip had, which is its upload's title
    other_cuts: tuple[str, ...] = ()  # its timed lyrics, made for cuts of other lengths
    filed: str | None = None  # what a library song's answer is kept under (`filed_as`)


def filed_as(musicorg_id: object, length: float | None, form: object, name: str) -> str | None:
    """What a library song's answer is kept under (2026-12-23): its own id, its length and
    its sound's format, so that it's found again after Edit Details, or a move, has made
    another file of it. (Until then it was the file's name, size and time, and all of it was
    heard again.) The format is there because a song swapped for its 256 kbps copy may begin
    a moment sooner or later. None for a song whose id or length isn't known."""
    if not isinstance(musicorg_id, str) or not musicorg_id or not length:
        return None
    kind = form if isinstance(form, str) and form else PureWindowsPath(name).suffix.lstrip(".")
    return f"heard 2 {musicorg_id} {length:.0f} {kind.casefold()}"


def _filed_by_file(name: str, size: int, mtime_ns: int) -> str:
    """What an answer was kept under before that. Still looked under, so none is lost."""
    return f"heard 1 {name} {size} {mtime_ns}"


def _filed_row(row: dict[str, Any]) -> str | None:
    """`filed_as` for a row of the index's library table, when its details are known."""
    details = browse.kept_details(row)
    if details is None:
        return None
    return filed_as(row["musicorg_id"], row["duration_s"], details.get("format"), row["rel_path"])


def kept(lib: Library, index: Index, rel_path: str, words: str | None) -> Timed | None:
    """The timing worked out before for a library song with no timed lyrics of its own
    (2026-12-23: it was asked for again each time the app was opened, ten seconds into the
    song). `words` are the ones in its tags. Nothing is asked of anybody, and `index` may be
    read-only. None when there's none; nor is there one for a song whose lyrics the owner
    took away, or whose words they've changed since."""
    row = index.library_track(rel_path.replace("\\", "/"))
    if row is None:
        return None
    path = browse.track_path(lib, rel_path)
    filed = _filed_row(row)
    if filed is None:  # just edited, and not listed since: its format is in its tags
        form = tags.read_tags(path).source_format
        filed = filed_as(row["musicorg_id"], row["duration_s"], form, path.name)
    song = Song("", "", None, words or None, path, filed=filed)
    found = for_song(index, song, lambda: None, ask=False)
    if found.synced is None:
        return None
    if song.words is None and row["musicorg_id"] in browse.owner_lyrics(lib):
        return None
    return found


def file_by_song(index: Index) -> int:
    """Keep every answer still filed by a library file's name, size and time under the song
    as well (`filed_as`), so that none is lost when that file changes. Returns how many
    were. Quick, and nothing to do once it's done."""
    before = set(index.search_keys("heard 1 "))
    after = set(index.search_keys("heard 2 "))
    done = 0
    for row in index.library_tracks() if before else ():
        old = _filed_by_file(PurePosixPath(row["rel_path"]).name, row["size"], row["mtime_ns"])
        new = _filed_row(row) if old in before else None
        if new is None or new in after:
            continue
        answer = index.cached_search(old, max_age_days=CACHE_DAYS)
        if isinstance(answer, dict) and answer.get("synced"):  # a miss is tried again anyway
            index.put_search(new, answer)
            done += 1
    return done


_CONVERTER = re.compile(
    r"\((?:\d+\s?k(?:bps)?|[^)]*y2mate[^)]*)\)|\by2mate(?:\.\w+)?\b|\b\d{3}\s?kbps\b|_",
    re.IGNORECASE,
)


def called(origin: object) -> str | None:
    """The name the owner's rip had, which a converter site mostly made from its video's
    title: so a search for it finds the very upload."""
    if not isinstance(origin, str) or not origin:
        return None
    stem = PureWindowsPath(origin).stem  # reads both kinds of slash
    name = " ".join(_CONVERTER.sub(" ", stem).split())
    return name if len(name) >= 8 else None


def for_library_song(lib: Library, index: Index, rel_path: str, spend: Spend) -> Timed:
    """Timed lyrics for a song of the owner's that has none: what's published for it by
    now, or else timed by what's heard (`for_song`). For the app to show while it plays;
    nothing is saved. Words the owner set by hand stay theirs: they're only timed, and
    lyrics they took away aren't looked for."""
    path = browse.track_path(lib, rel_path)
    current = tags.read_tags(path)
    length = tags.probe(path).duration_s
    title, artist = str(current.title or path.stem), str(current.artist or "")
    own = current.source_id if current.source == "youtube_music" else None
    own = own if isinstance(own, str) and youtube.VIDEO_ID.fullmatch(own) else None
    words = current.lyrics if isinstance(current.lyrics, str) and current.lyrics else None
    others: tuple[str, ...] = ()
    if current.musicorg_id in browse.owner_lyrics(lib):
        if words is None:
            return Timed(None)
    else:
        query = lyrics.Query(
            title=title, artist=artist,
            album=current.album if isinstance(current.album, str) else None,
            duration_s=length, video_id=own, official_s=length if own else None,
            versions=browse.versions_of(current, lib),
        )  # fmt: skip
        try:
            found = lyrics.find(query, cache=index)
        except YouTubeBlockedError:
            raise
        except MusicOrgError as exc:  # its own words may still be timed
            if words is None:
                raise
            log.info("heard: published lyrics weren't looked for: %s", exc)
        else:
            if found.synced:
                return Timed(found.synced, "published", found.source)
            words, others = words or found.plain, found.other_cuts
    return for_song(
        index,
        Song(
            title,
            artist,
            length,
            words,
            path,
            own,
            called(current.origin_path),
            others,
            filed_as(current.musicorg_id, length, current.source_format, path.name),
        ),
        spend,
    )


def for_song(index: Index, song: Song, spend: Spend, *, ask: bool = True) -> Timed:
    """The song's lyrics timed by what's heard in its upload. `index` must be writable.
    Without `ask`, only an answer worked out before, for which it needn't be. Raises only
    when the video service is refusing everything (`YouTubeBlockedError`), or what `spend`
    raises for a queue."""
    if song.path is not None:
        info = song.path.stat()
        keys = [_filed_by_file(song.path.name, info.st_size, info.st_mtime_ns)]
    else:
        keys = [f"heard 1 {song.video_id}"]
    if song.filed is not None:
        keys.append(song.filed)
    # An answer is for the words it was given: the owner may put them right, or give a song
    # that had none its words. A miss is also for the names it was searched by.
    words = _mark(song.words or "")
    names = _mark("\0".join((song.title, song.artist, *song.other_cuts)))
    missed = False
    for key in keys:
        kept = index.cached_search(key, max_age_days=CACHE_DAYS)
        if not isinstance(kept, dict):
            continue
        if kept.get("synced"):
            if song.words is None or kept.get("words") == words:
                return Timed(
                    kept.get("synced"), kept.get("how"), kept.get("source"), kept.get("note")
                )
        elif (kept.get("words"), kept.get("names")) == (words, names):
            missed = missed or bool(index.cached_search(key, max_age_days=MISS_CACHE_DAYS))
    if missed:
        return Timed(None)
    if not ask:
        return Timed(None, settled=False)
    found = _listen(index, song, spend)
    if found.synced or found.settled:
        index.put_search(keys[-1], {
            "synced": found.synced, "how": found.how, "source": found.source,
            "note": found.note, "words": words, "names": names,
        })  # fmt: skip
    return found


def _mark(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:16]


def _listen(index: Index, song: Song, spend: Spend) -> Timed:
    settled = True
    failed: list[str] = []  # what couldn't be asked just now: a miss isn't the last word then
    for video_id in _uploads(song, failed):
        try:
            sources = youtube.sources(video_id)
            track = next(iter(sources.captions), None)
            cues = videolyrics.parse_captions(youtube.fetch_captions(track)) if track else []
        except YouTubeBlockedError:
            raise
        except MusicOrgError as exc:
            log.info("heard: %s can't be looked at: %s", video_id, exc)
            settled = False
            continue
        lines: list[Line] | None = None
        made_of: list[Part] = []
        if len(heard_words(cues)) < videolyrics.MIN_CAPTION_WORDS:
            continue
        if song.words:
            lines = place_words(song.words, cues)
        for published in () if lines else song.other_cuts:
            # Another cut of this very song: the parts of it that are heard here, where
            # they're heard, as a mashup's songs are.
            timed = tuple(
                (at, text) for at, text in videolyrics.lines_of(published) if words_of(text)
            )
            lines = lines or piece_together(cues, [Part(song.title, song.artist, timed)])
        mashup = MADE_OF_SONGS.search(f"{song.title} {song.called or ''}")
        if lines is None and mashup and cues[-1].start_s <= LONGEST_MASHUP_S:
            credited = f"{song.artist} {song.title}"
            named = _named_parts(index, sources.description, credited, failed)
            made_of = find_parts(index, cues, credited, named, failed)
            lines = piece_together(cues, made_of)
        if lines is None:
            continue
        if song.path is not None and video_id != song.video_id:
            try:
                lines = _in_file(index, lines, sources, song.path, spend)
            except DailyLimitError as exc:
                return Timed(None, note=exc.message, settled=False)
            except YouTubeBlockedError:
                raise
            except MusicOrgError as exc:
                log.info("heard: the sound of %s couldn't be compared: %s", video_id, exc)
                settled = False
                continue
        # Lines guessed after the last one heard may fall past the end: they aren't sung here.
        if lines and song.duration_s:
            lines = [line for line in lines if line[0] < song.duration_s]
        synced = lyrics.check_lrc(videolyrics.to_lrc(lines)) if lines else None
        if synced:
            sung_in = {line for _, line in lines or []}
            names = ", ".join(p.title for p in made_of if sung_in & {text for _, text in p.lines})
            note = f"Pieced together from: {names}." if names else None
            return Timed(synced, HOW, "what's heard in it", note)
    return Timed(None, settled=settled and not failed)


_IN_BRACKETS = re.compile(r"\([^)]*\)|\[[^\]]*\]")


def _uploads(song: Song, failed: list[str]) -> list[str]:
    """The videos that may be this song's own upload, the likeliest first."""
    found = [song.video_id] if song.video_id else []
    if song.path is None or song.duration_s is None:
        return found
    # What the video must be called too: not who else is on it, nor the owner's "R" (remix).
    title = set(compare_key(_IN_BRACKETS.sub(" ", song.title)).split()) - {"r"}
    for query in dict.fromkeys(q for q in (song.called, f"{song.artist} {song.title}") if q):
        try:
            videos = youtube.search_videos(query, 10)
        except YouTubeBlockedError:
            raise
        except MusicOrgError as exc:
            log.info("heard: the uploads weren't searched: %s", exc)
            failed.append(query)
            continue
        found += [
            video.video_id
            for video in videos
            if video.duration_s is not None
            and abs(video.duration_s - song.duration_s) <= SAME_LENGTH_S
            and (query == song.called or title <= set(compare_key(video.title).split()))
        ]
        if len(found) >= UPLOADS:
            break
    return list(dict.fromkeys(found))[:UPLOADS]


def _in_file(
    index: Index, lines: list[Line], sources: youtube.VideoSources, path: Path, spend: Spend
) -> list[Line] | None:
    """The lines moved from the upload's time to the file's: the two sounds lined up."""
    upload = videolyrics.sound_items(index, sources.video_id, sources.audio, spend)
    mine = fingerprint.fingerprint(path, index=index).items
    found = videolyrics.time_map(upload, mine)
    log.info("heard: %s: %s %s", sources.video_id, found.verdict, found.why)
    if found.verdict == "different":
        return None
    places, blanks = videolyrics.line_places([at for at, _ in lines], found.segments)
    if sum(bool(place) for place in places) < videolyrics.MIN_LINES_TIMED * len(lines):
        return None
    return videolyrics.placed(lines, places, blanks)
