"""heard (2026-12-21): lyrics timed from what's heard in a song, for one nobody has published
timing for, and for a mashup, whose songs are found and pieced together.

The words are made up, and so are the sounds: nothing here is a real song's, and nothing
reaches the network.
"""

# ruff: noqa: F811  (fixtures from other test files, asked for by name)
from __future__ import annotations

import dataclasses
import json
import random
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pytest
from test_rpc import code, opened, out, result, root, server  # noqa: F401  (fixtures)
from test_videolyrics import (
    LINES,
    LRC,
    OTHER,
    SONG,
    VIDEO,
    FakeYouTube,
    as_encoded_again,
    fake,  # noqa: F401  (fixture)
)

from musicorg import browse, fingerprint, heard, lyrics, queue, rpc, tags, videolyrics, youtube
from musicorg.errors import (
    DailyLimitError,
    LibraryIndexError,
    SignInError,
    YouTubeError,
    YouTubePausedError,
)
from musicorg.index import open_index
from musicorg.library import Library
from musicorg.videolyrics import ITEM_S, words_of

Line = tuple[float, str]
SYLLABLES = ("ba", "ne", "lo", "ri", "tu", "ka", "mi", "so", "ve", "da", "po", "gu")


def a_song(seed: int, count: int = 24, every: float = 4.0, start: float = 6.0) -> list[Line]:
    """A song's timed lines, in words of its own."""
    rng = random.Random(seed)
    words = ["".join(rng.sample(SYLLABLES, rng.choice((2, 3)))) for _ in range(90)]
    return [(start + every * n, " ".join(rng.sample(words, 6))) for n in range(count)]


def automatic(
    lines: list[Line], *, wrong: Callable[[int, int], bool] = lambda line, word: False
) -> dict[str, Any]:
    """The service's own captions of these lines: every word with its moment, a third of a
    second apart, and nonsense where `wrong` says it was misheard."""
    events = []
    for n, (at, text) in enumerate(lines):
        segs = [
            {"utf8": f"{'zzxq' if wrong(n, k) else word} ", "tOffsetMs": 330 * k}
            for k, word in enumerate(words_of(text))
        ]
        events.append({"tStartMs": round(at * 1000), "dDurationMs": 3500, "segs": segs})
    return {"events": events}


def cues_of(data: dict[str, Any]) -> list[videolyrics.Cue]:
    return videolyrics.parse_captions(data)


def words_in(lines: list[Line]) -> str:
    return "\n".join(text for _, text in lines)


# ---- a song whose words are known ---------------------------------------------------------


def test_words_are_placed_where_theyre_heard() -> None:
    song = a_song(1)
    found = heard.place_words(words_in(song), cues_of(automatic(song)))
    assert found == [(pytest.approx(at, abs=0.05), text) for at, text in song]


def test_headings_and_blank_lines_arent_sung() -> None:
    song = a_song(1)
    typed = "[Verse 1]\n" + words_in(song[:12]) + "\n\n(Chorus):\n" + words_in(song[12:])
    found = heard.place_words(typed, cues_of(automatic(song)))
    assert found is not None and [text for _, text in found] == [text for _, text in song]
    # In round brackets only a heading's own words are one: any other line is sung.
    assert heard.sung("(oh, yeah)\n[Chorus]\n—\n(break it down)") == [
        "(oh, yeah)",
        "(break it down)",
    ]
    assert heard.sung("(Verse 2)\n(Pre-Chorus)\n(Repeat chorus x2)\n(Hook: Band)\n[Oh]") == []


def test_a_line_misheard_goes_between_its_neighbours() -> None:
    song = a_song(2)
    lost = {5, 6, 13}
    found = heard.place_words(
        words_in(song), cues_of(automatic(song, wrong=lambda line, word: line in lost))
    )
    assert found is not None
    for (at, _), (real, _) in zip(found, song, strict=True):
        assert at == pytest.approx(real, abs=2.1)
    times = [at for at, _ in found]
    assert times == sorted(times)
    # A line whose first word alone was lost still starts where that word was sung.
    found = heard.place_words(
        words_in(song), cues_of(automatic(song, wrong=lambda line, word: word == 0))
    )
    assert found == [(pytest.approx(at, abs=0.1), text) for at, text in song]


def test_too_little_heard_times_nothing() -> None:
    song = a_song(3)
    half = cues_of(automatic(song, wrong=lambda line, word: line % 5 != 0))
    assert heard.place_words(words_in(song), half) is None
    # Ten lines in a row that weren't heard: those in the middle could be anywhere.
    hole = cues_of(automatic(song, wrong=lambda line, word: 6 <= line < 16))
    assert heard.place_words(words_in(song), hole) is None
    assert heard.place_words(words_in(a_song(4)), cues_of(automatic(song))) is None
    assert heard.place_words(words_in(song), []) is None


# ---- a mashup ---------------------------------------------------------------------------------


def test_the_end_of_a_song_that_wasnt_heard_isnt_guessed() -> None:
    """Nothing holds the lines after the last one heard: a song that stops for a minute and
    goes on would have them all a minute early."""
    song = a_song(2, count=24)
    assert heard.place_words(words_in(song), cues_of(automatic(song[:20]))) is not None
    assert heard.place_words(words_in(song), cues_of(automatic(song[:14]))) is None
    assert heard.place_words(words_in(song), cues_of(automatic(song[10:]))) is None


def played(song: list[Line], first: int, last: int, at: float, tempo: float = 1.0) -> list[Line]:
    """Some of a song's lines, as a mashup plays them from `at` on, at its own speed."""
    begins = song[first][0]
    return [(at + (t - begins) * tempo, text) for t, text in song[first:last]]


ONE, TWO, UNUSED = a_song(11), a_song(12, every=3.0), a_song(13)
MASHUP = [
    *played(ONE, 0, 9, 10.0),
    *played(TWO, 4, 16, 52.0, 0.95),
    *played(ONE, 9, 20, 95.0),
]
PARTS = [
    heard.Part("One", "Band A", tuple(ONE)),
    heard.Part("Unused", "Band C", tuple(UNUSED)),
    heard.Part("Two", "Band B", tuple(TWO)),
]


def misheard(line: int, word: int) -> bool:
    return (line * 7 + word * 3) % 5 == 0  # one word in five


def test_a_mashup_is_pieced_together_from_its_songs() -> None:
    found = heard.piece_together(cues_of(automatic(MASHUP, wrong=misheard)), PARTS)
    assert found is not None
    lines = [(at, text) for at, text in found if text]
    assert [text for _, text in lines] == [text for _, text in MASHUP]
    for (at, _), (real, _) in zip(lines, MASHUP, strict=True):
        assert at == pytest.approx(real, abs=0.6)
    # Where nothing is sung for a while, the last line goes away.
    assert found[-1][1] == "" and any(not text and 43 < at < 52 for at, text in found)


def test_a_mashup_that_isnt_accounted_for_gets_nothing() -> None:
    cues = cues_of(automatic(MASHUP))
    assert heard.piece_together(cues, [PARTS[1]]) is None  # none of its songs
    assert heard.piece_together(cues, [PARTS[2]]) is None  # one of them: a third of the words
    assert heard.piece_together(cues, []) is None


def test_the_songs_its_maker_names() -> None:
    description = (
        "SUPPORT THE ARTISTS:\nFirst Record - Band A CD: https://example.invalid/1\n\n"
        "Instrumental: Band A - One\nAcapella: Band A - One\nAcapella: The Bees - Two / Three\n"
        "Somebody Else – Another Song\nThanks for watching!"
    )
    assert heard.named_songs(description, "Band A, The Bees Mix (Mashup)") == [
        ("Band A", "One"), ("The Bees", "Two"), ("The Bees", "Three"),
    ]  # fmt: skip
    assert heard.named_songs("", "Band A") == []


# ---- the whole thing, with the service made up ---------------------------------------------


class Service:
    """What the service's song search and the lyrics sites say, and what was asked."""

    def __init__(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self.songs = {"One": ("Band A", ONE), "Two": ("Band B", TWO), "Unused": ("Band C", UNUSED)}
        self.videos: list[youtube.VideoResult] = []
        self.searched: list[str] = []
        self.looked_up: list[str] = []
        self.spent = 0
        monkeypatch.setattr(youtube, "search_songs", self.search_songs)
        monkeypatch.setattr(youtube, "search_videos", self.search_videos)
        monkeypatch.setattr(lyrics, "find", self.find)

    def search_songs(self, query: str, limit: int, cache: Any = None) -> list[youtube.Candidate]:
        self.searched.append(query)
        asked = set(words_of(query))
        found = []
        for n, (title, (artist, lines)) in enumerate(self.songs.items()):
            if title.casefold() in asked or len(asked & set(words_of(words_in(lines)))) > 4:
                found.append(youtube.Candidate(video_id=f"song{n:07}", title=title,
                                               artists=(artist,), duration_s=200))  # fmt: skip
        return found

    def search_videos(self, query: str, limit: int) -> list[youtube.VideoResult]:
        self.searched.append(query)
        return self.videos

    def find(self, query: lyrics.Query, *, cache: Any = None) -> lyrics.Found:
        self.looked_up.append(query.title)
        if query.title in self.songs:
            lrc = videolyrics.to_lrc(self.songs[query.title][1])
            return lyrics.Found("synced", synced=lrc, source="LRCLIB")
        return lyrics.Found("not_found")

    def spend(self) -> None:
        self.spent += 1


@pytest.fixture
def service(monkeypatch: pytest.MonkeyPatch, fake: FakeYouTube) -> Service:
    return Service(monkeypatch)


def a_video(video_id: str, title: str, length: int) -> youtube.VideoResult:
    return youtube.VideoResult(video_id, title, "Somebody", None, length, None, None, None)


def listen(lib: Library, song: heard.Song, service: Service, **kw: Any) -> videolyrics.Timed:
    with open_index(lib.paths, write=True) as index:
        return heard.for_song(index, song, service.spend, **kw)


MADE = heard.Song("Both (Mashup)", "Band A, Band B", 140.0, video_id=VIDEO)


def test_a_mashup_played_from_the_service(
    lib: Library, fake: FakeYouTube, service: Service
) -> None:
    fake.captions[VIDEO] = [("automatic", automatic(MASHUP, wrong=misheard))]
    assert listen(lib, MADE, service, ask=False) == videolyrics.Timed(None, settled=False)
    assert fake.asked == []  # only what's known already, and nothing is
    found = listen(lib, MADE, service)
    assert (found.how, found.note) == ("heard", "Pieced together from: One, Two.")
    got = [text for _, text in videolyrics.lines_of(found.synced or "") if text]
    assert got == [text for _, text in MASHUP]
    # Its own captions are of its own sound: none was fetched, and none was spent.
    assert service.spent == 0 and not any(a.startswith("audio") for a in fake.asked)
    # Asked again: nothing is.
    fake.asked.clear()
    service.searched.clear()
    assert listen(lib, MADE, service) == found == listen(lib, MADE, service, ask=False)
    assert fake.asked == [] and service.searched == []


def test_the_songs_named_under_it_are_looked_at_first(
    lib: Library,
    fake: FakeYouTube,
    service: Service,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    fake.captions[VIDEO] = [("automatic", automatic(MASHUP, wrong=misheard))]
    told = "Vocals: Band A - One\nVocals: Band B - Two"
    real = fake.sources

    def sources(video_id: str) -> youtube.VideoSources:
        found = real(video_id)
        return youtube.VideoSources(video_id, found.audio, found.captions, told)

    monkeypatch.setattr(youtube, "sources", sources)
    assert listen(lib, MADE, service).synced is not None
    assert service.searched == ["Band A One", "Band B Two"]  # and nothing by its words


def test_an_ordinary_song_isnt_taken_for_a_mashup(
    lib: Library,
    fake: FakeYouTube,
    service: Service,
) -> None:
    fake.captions[VIDEO] = [("automatic", automatic(MASHUP))]
    song = heard.Song("Both", "Band A", 140.0, video_id=VIDEO)
    assert listen(lib, song, service) == videolyrics.Timed(None)
    assert service.searched == []


def test_a_rip_is_timed_by_its_uploads_captions_and_sound(
    lib: Library,
    fake: FakeYouTube,
    service: Service,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    """The captions belong to the upload, so the file's sound is lined up with its."""
    song = a_song(21, count=30, every=6.0)
    rip = tmp_path / "rip.mp3"
    rip.write_bytes(b"sound")
    own = [list(SONG)]
    monkeypatch.setattr(
        fingerprint, "fingerprint", lambda path, index=None: fingerprint.RawFP(0.0, tuple(own[0]))
    )
    service.videos = [
        a_video("tooLong0001", "Band - Tune (Extended)", 300),
        a_video("notThis0001", "Band - Another", 223),
        a_video(VIDEO, "Band - Tune (Official Video)", 224),
    ]
    late = 40 * ITEM_S  # the rip has five seconds of its own in front
    fake.sounds[VIDEO] = as_encoded_again(SONG)
    own[0] = OTHER[:40] + list(SONG)
    fake.captions[VIDEO] = [("automatic", automatic(song))]
    asked = heard.Song("Tune (feat. Somebody) R", "Band", 223.0, words_in(song), rip)
    found = listen(lib, asked, service)
    assert found.how == "heard" and service.spent == 1
    lines = [(at, text) for at, text in videolyrics.lines_of(found.synced or "") if text]
    assert lines == [(pytest.approx(at + late, abs=0.15), text) for at, text in song]
    assert fake.asked == [f"sources {VIDEO}", f"captions {VIDEO} 0", f"audio {VIDEO}"]

    # Another recording under the same name and length: its times aren't used.
    rip.write_bytes(b"another sound")
    own[0] = list(OTHER)
    assert listen(lib, asked, service) == videolyrics.Timed(None)


def test_at_the_daily_limit_its_said_and_tried_again_another_day(
    lib: Library,
    fake: FakeYouTube,
    service: Service,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    from datetime import UTC, datetime

    song = a_song(21, count=30, every=6.0)
    rip = tmp_path / "rip.mp3"
    rip.write_bytes(b"sound")
    service.videos = [a_video(VIDEO, "Band - Tune", 223)]
    fake.sounds[VIDEO] = list(SONG)
    fake.captions[VIDEO] = [("automatic", automatic(song))]

    def used_up() -> None:
        raise DailyLimitError("Today's download limit is used up.", datetime.now(UTC))

    asked = heard.Song("Tune", "Band", 223.0, words_in(song), rip)
    monkeypatch.setattr(
        fingerprint, "fingerprint", lambda path, index=None: fingerprint.RawFP(0.0, tuple(SONG))
    )
    with open_index(lib.paths, write=True) as index:
        found = heard.for_song(index, asked, used_up)
    said = "Today's download limit is used up."
    assert found == videolyrics.Timed(None, note=said, settled=False)
    assert listen(lib, asked, service).synced is not None  # not remembered as "can't be done"


def test_a_service_slowing_us_down_stops_it(
    lib: Library,
    service: Service,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    from datetime import UTC, datetime

    def paused(video_id: str) -> youtube.VideoSources:
        raise YouTubePausedError("Slow down.", datetime.now(UTC))

    monkeypatch.setattr(youtube, "sources", paused)
    with pytest.raises(YouTubePausedError):
        listen(lib, MADE, service)

    # Nor is a sign-in that can't be read taken for a song nothing is heard in (2026-12-26): a
    # whole batch of lyrics ended "done" with none.
    def lost(video_id: str) -> youtube.VideoSources:
        raise SignInError("Safari isn't signed in to YouTube.")

    monkeypatch.setattr(youtube, "sources", lost)
    with pytest.raises(SignInError):
        listen(lib, MADE, service)


def test_backing_lines_that_arent_heard_dont_cost_the_song_its_timing() -> None:
    song = a_song(31, count=20)
    words = "\n".join(text if i % 3 else f"{text}\n(Lantern behind)\n(Behind the lantern)"
                      for i, (_, text) in enumerate(song))  # fmt: skip
    words += "\n" + "\n".join(["(Lantern behind)"] * 6)
    got = heard.place_words(words, videolyrics.parse_captions(automatic(song, wrong=misheard)))
    assert got is not None and [text for _, text in got] == [text for _, text in song]


def test_no_line_is_put_past_the_songs_end(
    lib: Library, fake: FakeYouTube, service: Service
) -> None:
    song = a_song(33, count=20)
    ends = song[17][0] + 1.0  # it fades out: the last two lines are printed, not sung
    fake.captions[VIDEO] = [("automatic", automatic(song[:18], wrong=misheard))]
    words = "\n".join(text for _, text in song)
    found = listen(lib, heard.Song("Song", "Band", ends, words, video_id=VIDEO), service)
    got = videolyrics.lines_of(found.synced or "")
    assert [text for _, text in got if text] == [text for _, text in song[:18]]


def test_another_cuts_words_are_used_where_theyre_heard(
    lib: Library, fake: FakeYouTube, service: Service
) -> None:
    """The owner's copy leaves out the song's middle: the published lyrics, for the whole
    song, are placed where they're sung in it. Another song's under its name aren't."""
    whole = a_song(21, count=30)
    cut = [*played(whole, 0, 12, 2.0), *played(whole, 18, 30, 50.0)]
    fake.captions[VIDEO] = [("automatic", automatic(cut, wrong=misheard))]
    song = heard.Song("Song", "Band A", 100.0, video_id=VIDEO,
                      other_cuts=(videolyrics.to_lrc(a_song(22)),))  # fmt: skip
    assert listen(lib, song, service).synced is None
    song = dataclasses.replace(song, other_cuts=(*song.other_cuts, videolyrics.to_lrc(whole)))
    found = listen(lib, song, service)
    got = [(at, text) for at, text in videolyrics.lines_of(found.synced or "") if text]
    assert [text for _, text in got] == [text for _, text in cut]
    assert all(
        at == pytest.approx(real, abs=0.6) for (at, _), (real, _) in zip(got, cut, strict=True)
    )
    assert found.note is None and service.searched == []


def test_a_search_that_failed_isnt_the_last_word(
    lib: Library, fake: FakeYouTube, service: Service, monkeypatch: pytest.MonkeyPatch
) -> None:
    """With no internet a mashup can't be pieced together: that's not kept for two weeks."""
    song = heard.Song("Both (Mashup)", "A, B", 200.0, video_id=VIDEO)
    fake.captions[VIDEO] = [("automatic", automatic(a_song(5)))]

    def down(*args: Any, **kwargs: Any) -> Any:
        raise YouTubeError("The service couldn't be reached.")

    monkeypatch.setattr(youtube, "search_songs", down)
    assert listen(lib, song, service).settled is False


def test_words_put_right_are_timed_afresh(
    lib: Library, fake: FakeYouTube, service: Service
) -> None:
    """The answer's for the words it was given; asked without any (a video that's just
    started), it's the one that's known."""
    song = a_song(6)
    fake.captions[VIDEO] = [("automatic", automatic(song))]
    given = heard.Song("Song", "A", 200.0, words_in(song), video_id=VIDEO)
    first = listen(lib, given, service)
    assert first.synced is not None
    better = dataclasses.replace(given, words=words_in(song) + "\nand one more line")
    again = listen(lib, better, service)
    assert again.synced is not None and "and one more line" in again.synced
    known = listen(lib, dataclasses.replace(given, words=None), service, ask=False)
    assert known.synced == again.synced


def test_a_phrase_is_asked_once(lib: Library, monkeypatch: pytest.MonkeyPatch) -> None:
    asked: list[str] = []

    def nothing(query: str, *args: Any, **kwargs: Any) -> list[Any]:
        asked.append(query)
        return []

    monkeypatch.setattr(youtube, "search_songs", nothing)
    with open_index(lib.paths, write=True) as index:
        assert heard.find_parts(index, cues_of(automatic(a_song(7))), "A B") == []
    assert asked and len(asked) == len(set(asked))


def test_the_name_a_rip_had() -> None:
    assert heard.called(r"C:\Rips\Band - Tune [MASHUP] (128k).mp3") == "Band - Tune [MASHUP]"
    assert heard.called("/rips/Band_-_Tune (y2mate.com) 320 kbps.mp3") == "Band - Tune"
    assert heard.called("/rips/01.mp3") is None and heard.called(None) is None


# ---- what the app asks ------------------------------------------------------------------------


@pytest.fixture
def owned(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> tags.TrackTags:
    """A library song, without making a real one: its file and its tags."""
    path = tmp_path / "Tune.mp3"
    path.write_bytes(b"sound")
    has = tags.TrackTags(title="Tune", artist="Band", musicorg_id="mine", source="only_copy",
                         origin_path="/rips/Band - Tune (128k).mp3")  # fmt: skip
    monkeypatch.setattr(browse, "track_path", lambda lib, rel: path)
    monkeypatch.setattr(tags, "read_tags", lambda p: has)
    monkeypatch.setattr(tags, "probe", lambda p: tags.Probe("mp3", 223.0, 320, None, None))
    monkeypatch.setattr(browse, "versions_of", lambda found, lib: ())
    monkeypatch.setattr(
        fingerprint, "fingerprint", lambda path, index=None: fingerprint.RawFP(0.0, tuple(SONG))
    )
    return has


def test_rpc_a_library_song_times_itself(
    opened: rpc.Server, fake: FakeYouTube, service: Service, owned: tags.TrackTags,
    monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    # Published by now: that's taken, and nothing is listened to.
    monkeypatch.setitem(service.songs, "Tune", ("Band", LINES))
    found = result(opened, "lyrics.time", path="Music/Band/Unsorted/Tune.mp3")
    assert (found["synced"], found["how"]) == (LRC, "published") and fake.asked == []

    # Nothing published: its own words are timed by what's heard in its upload.
    monkeypatch.delitem(service.songs, "Tune")
    song = a_song(21, count=30, every=6.0)
    owned.lyrics = words_in(song)
    service.videos = [a_video(VIDEO, "Band - Tune", 223)]
    fake.sounds[VIDEO] = as_encoded_again(SONG)
    fake.captions[VIDEO] = [("automatic", automatic(song))]
    found = result(opened, "lyrics.time", path="Music/Band/Unsorted/Tune.mp3")
    assert found["how"] == "heard" and service.searched[0] == "Band - Tune"
    with queue.open_queue(opened._library().paths, write=False) as store:
        from datetime import UTC, datetime

        assert len(queue.recent_downloads(store, datetime.now(UTC))) == 1  # it counts

    # Lyrics the owner took away stay away: nothing is looked for.
    monkeypatch.setattr(browse, "owner_lyrics", lambda lib: {"mine"})
    owned.lyrics = None
    service.looked_up.clear()
    assert result(opened, "lyrics.time", path="x")["synced"] is None and service.looked_up == []


RIP = "Music/Band/Unsorted/Tune.mp3"


def in_the_index(server: rpc.Server, path: Path, **changed: Any) -> None:
    """The made-up song's row, as the library's list keeps it."""
    info = path.stat()
    row = {
        "rel_path": RIP, "musicorg_id": "mine", "size": info.st_size, "mtime_ns": info.st_mtime_ns,
        "title": "Tune", "artist": "Band", "album": None, "duration_s": 223.0,
        "source": "only_copy", "source_id": None, "only_copy": True, "origin_path": None,
        "match": None, "details_json": json.dumps({"format": "mp3"}),
    } | changed  # fmt: skip
    with open_index(server._library().paths, write=True) as index:
        index.put_library_tracks([row])
        index.set_track_details([
            {**row, "was": (row["size"], row["mtime_ns"], None)}
        ])  # fmt: skip


def test_rpc_a_timing_worked_out_before_is_there_from_the_first_line(
    opened: rpc.Server, fake: FakeYouTube, service: Service, owned: tags.TrackTags,
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:  # fmt: skip
    """2026-12-23: a song timed by what's heard was plain again at each opening of the app,
    for ten seconds, and was heard all over again once its details had been edited."""
    song = a_song(21, count=30, every=6.0)
    owned.lyrics, owned.source_format = words_in(song), "mp3"
    service.videos = [a_video(VIDEO, "Band - Tune", 223)]
    fake.sounds[VIDEO] = as_encoded_again(SONG)
    fake.captions[VIDEO] = [("automatic", automatic(song))]
    path = tmp_path / "Tune.mp3"
    in_the_index(opened, path)
    assert result(opened, "library.lyrics", path=RIP) == {"synced": None, "plain": owned.lyrics}
    timed = result(opened, "lyrics.time", path=RIP)
    assert timed["how"] == "heard"

    given = result(opened, "library.lyrics", path=RIP)
    assert given == {**timed, "plain": owned.lyrics}
    # Edit Details makes another file of it: it's the same song, its length and its format.
    path.write_bytes(b"sound with another title in its tags")
    in_the_index(opened, path)
    assert result(opened, "library.lyrics", path=RIP) == given
    in_the_index(opened, path, details_json=None)  # just edited: not in the list again yet
    assert result(opened, "library.lyrics", path=RIP) == given
    in_the_index(opened, path)
    asked = len(fake.asked)
    assert result(opened, "lyrics.time", path=RIP) == timed and len(fake.asked) == asked

    # An index that can't be read costs it the timing, never its words.
    def damaged(*_: Any) -> Any:
        raise LibraryIndexError("the index is damaged")

    with monkeypatch.context() as patched:
        patched.setattr(heard, "kept", damaged)
        plain = result(opened, "library.lyrics", path=RIP)
        assert plain == {"synced": None, "plain": owned.lyrics}

    # Swapped for its 256 kbps copy, which may begin a moment sooner: its times aren't used.
    in_the_index(opened, path, details_json=json.dumps({"format": "141"}))
    assert result(opened, "library.lyrics", path=RIP)["synced"] is None
    in_the_index(opened, path)
    # Nor for words put right since, nor for a song whose lyrics the owner took away.
    owned.lyrics = "Other words"
    assert result(opened, "library.lyrics", path=RIP)["synced"] is None
    owned.lyrics = None
    assert result(opened, "library.lyrics", path=RIP)["synced"] == timed["synced"]
    monkeypatch.setattr(browse, "owner_lyrics", lambda lib: {"mine"})
    assert result(opened, "library.lyrics", path=RIP) == {"synced": None, "plain": None}


def test_a_timing_kept_by_its_files_name_isnt_lost(
    opened: rpc.Server, fake: FakeYouTube, owned: tags.TrackTags, tmp_path: Path
) -> None:
    path, info = tmp_path / "Tune.mp3", (tmp_path / "Tune.mp3").stat()
    in_the_index(opened, path)
    answer = {"synced": LRC, "how": "heard", "source": "what's heard in it", "note": None,
              "words": heard._mark(""), "names": ""}  # fmt: skip
    with open_index(opened._library().paths, write=True) as index:
        index.put_search(f"heard 1 Tune.mp3 {info.st_size} {info.st_mtime_ns}", answer)
        index.put_search("heard 1 Gone.mp3 1 1", answer)
    assert result(opened, "library.lyrics", path=RIP)["synced"] == LRC  # as it is

    with open_index(opened._library().paths, write=True) as index:
        assert heard.file_by_song(index) == 1
        assert heard.file_by_song(index) == 0  # once
        assert index.search_keys("heard 2 ") == ["heard 2 mine 223 mp3"]
    path.write_bytes(b"sound with another title in its tags")
    in_the_index(opened, path)
    assert result(opened, "library.lyrics", path=RIP)["synced"] == LRC


def test_rpc_a_mashup_played_as_a_song_or_a_video(
    opened: rpc.Server,
    fake: FakeYouTube,
    service: Service,
) -> None:
    fake.captions[VIDEO] = [("automatic", automatic(MASHUP, wrong=misheard))]
    asked = {"title": "Both (Mashup)", "artist": "Band A, Band B", "video_id": VIDEO}
    # As a video: nothing is asked of the service until it's to be worked out.
    assert result(opened, "lyrics.for_video", **asked)["synced"] is None and fake.asked == []
    found = result(opened, "lyrics.for_video", **asked, full=True, by_itself=True)
    assert found["how"] == "heard" and found["note"].startswith("Pieced together")
    assert result(opened, "lyrics.for_video", **asked) == found
    # As a song: the same answer, already known.
    fake.asked.clear()
    assert result(opened, "lyrics.time", **asked)["synced"] == found["synced"]
    assert fake.asked == []
    # A SoundCloud track has no captions to go by.
    assert result(opened, "lyrics.time", title="x", video_id="sc:12")["synced"] is None
    assert code(opened, "lyrics.time", title="x") == rpc.INVALID_PARAMS
    assert "lyrics.time" in rpc.SLOW_METHODS
