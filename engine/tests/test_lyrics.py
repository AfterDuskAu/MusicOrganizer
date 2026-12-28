"""lyrics (step 10): LRCLIB then YouTube Music, the version and timing guards, LRC checks,
and the 30-day cache. Answers are recorded at test time with the shapes LRCLIB and
ytmusicapi really give (checked 2026-09-30), but every lyric is made up: real lyrics are
copyrighted, and the repository is public."""

from __future__ import annotations

import json
from dataclasses import replace
from pathlib import Path
from typing import Any

import pytest

from musicorg import lyrics, youtube
from musicorg.errors import OfflineError, YouTubeError
from musicorg.index import open_index
from musicorg.library import Library

SYNCED = "[00:01.00]First made-up line\n[00:04.50]Second made-up line\n"
PLAIN = "First made-up line\nSecond made-up line"
QUERY = lyrics.Query(title="Test Song", artist="Test Band", album="Test Album", duration_s=200.0)


@pytest.fixture
def replay(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    folder = tmp_path / "replay"
    monkeypatch.setenv(youtube.REPLAY_ENV, str(folder))
    return folder


def record(folder: Path, kind: str, key: str, response: Any) -> None:
    path = youtube.recording_path(folder, kind, key)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"kind": kind, "key": key, "response": response}), "utf-8")


def lrclib_key(path: str, **params: Any) -> str:
    return f"lrclib {path} " + "&".join(f"{k}={params[k]}" for k in sorted(params))


def get_key(query: lyrics.Query = QUERY, **extra: Any) -> str:
    params = {"track_name": query.title, "artist_name": query.artist,
              "duration": int(round(query.duration_s or 0))}  # fmt: skip
    if query.album:
        params["album_name"] = query.album
    params.update(extra)
    return lrclib_key("get", **params)


def search_key(query: lyrics.Query = QUERY, title: str | None = None) -> str:
    return lrclib_key("search", track_name=title or query.title, artist_name=query.artist)


def searched(folder: Path, results: list[dict[str, Any]], query: lyrics.Query = QUERY,
             title: str | None = None) -> None:  # fmt: skip
    """What LRCLIB's search answers for the track's title (or `title`): asked whenever
    there are timed lyrics, to look for the same timing under other lengths."""
    record(folder, "lrclib", search_key(query, title), results)


def lrclib_record(**fields: Any) -> dict[str, Any]:
    record = {"id": 1, "name": "Test Song", "trackName": "Test Song", "artistName": "Test Band",
              "albumName": "Test Album", "duration": 200.0, "instrumental": False,
              "hasWordSync": False, "plainLyrics": PLAIN, "syncedLyrics": SYNCED}  # fmt: skip
    return {**record, **fields}


def no_lrclib(folder: Path, query: lyrics.Query = QUERY) -> None:
    record(folder, "lrclib", get_key(query), None)  # a 404 is recorded as no answer
    record(folder, "lrclib", search_key(query), [])


def ytm_lyrics(folder: Path, video_id: str, found: dict[str, Any] | None) -> None:
    record(folder, "watch", video_id, {"tracks": [], "lyrics": "MPLYt_test" if found else None})
    if found:
        record(folder, "lyrics", "MPLYt_test", found)


# ---- LRCLIB ----------------------------------------------------------------------------


def test_synced_lyrics_from_lrclib(replay: Path) -> None:
    record(replay, "lrclib", get_key(), lrclib_record())
    searched(replay, [lrclib_record()])
    found = lyrics.find(QUERY)
    assert (found.status, found.synced, found.plain, found.source) == (
        "synced", SYNCED, PLAIN, "LRCLIB",
    )  # fmt: skip


def test_plain_only(replay: Path) -> None:
    record(replay, "lrclib", get_key(), lrclib_record(syncedLyrics=None))
    searched(replay, [lrclib_record(syncedLyrics=None)])
    found = lyrics.find(QUERY)
    assert (found.status, found.plain, found.synced) == ("plain", PLAIN, None)


def test_a_record_with_no_times_doesnt_hide_one_that_has_them(
    replay: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23: LRCLIB's first answer had the words and no times, and its others for the
    very same song were never asked for."""
    untimed = lrclib_record(syncedLyrics=None)
    record(replay, "lrclib", get_key(), untimed)
    searched(replay, [
        untimed,
        lrclib_record(id=2, duration=240.0, syncedLyrics="[00:09.00]Another cut's line\n"),
        lrclib_record(id=3, duration=201.0),
    ])  # fmt: skip
    found = lyrics.find(QUERY)
    assert (found.status, found.synced, found.source) == ("synced", SYNCED, "LRCLIB")

    # Nor does the last question failing, about the song's own name, cost it the words.
    named = replace(QUERY, title=f"{QUERY.title} (feat. Guest)")
    answers = {
        "get": lrclib_record(trackName=named.title, syncedLyrics=None),
        named.title: [lrclib_record(id=2, trackName=named.title, duration=260.0)],
    }

    def failing(path: str, params: dict[str, Any], cache: Any) -> Any:
        found = answers.get(path if path == "get" else params["track_name"])
        if found is None:
            raise YouTubeError("LRCLIB couldn't be reached")
        return found

    with monkeypatch.context() as patched:
        patched.setattr(lyrics, "_call", failing)
        found = lyrics.find(named)
        assert (found.status, found.plain, found.complete) == ("plain", PLAIN, False)

    # The others can't be asked for just now: the words are shown meanwhile, and what's said
    # isn't taken for all there is.
    def unreachable(*_: Any) -> Any:
        raise YouTubeError("LRCLIB couldn't be reached")

    monkeypatch.setattr(lyrics, "_search", unreachable)
    found = lyrics.find(QUERY)
    assert (found.status, found.plain, found.complete) == ("plain", PLAIN, False)
    record(replay, "lrclib", get_key(), lrclib_record())
    with pytest.raises(YouTubeError):  # a timing nothing could be checked against, as before
        lyrics.find(QUERY)


def test_instrumental(replay: Path) -> None:
    record(replay, "lrclib", get_key(), lrclib_record(instrumental=True, plainLyrics=None,
                                                     syncedLyrics=None))  # fmt: skip
    assert lyrics.find(QUERY).status == "instrumental"


def test_not_found_anywhere(replay: Path) -> None:
    no_lrclib(replay)
    assert lyrics.find(QUERY).status == "not_found"


def test_the_album_is_left_out_when_unknown(replay: Path) -> None:
    query = lyrics.Query(title="Test Song", artist="Test Band", album="Unsorted", duration_s=200)
    record(replay, "lrclib", get_key(lyrics.Query("Test Song", "Test Band", None, 200)),
           lrclib_record())  # fmt: skip
    searched(replay, [], query)
    assert lyrics.find(query).status == "synced"


def test_a_search_hit_with_the_same_names_and_length(replay: Path) -> None:
    record(replay, "lrclib", get_key(), None)
    record(replay, "lrclib", search_key(), [
        lrclib_record(id=2, trackName="Test Song (Live)", duration=200.0),  # another title
        lrclib_record(id=3, duration=260.0),  # another length
        lrclib_record(id=4, artistName="test band", duration=201.0),
    ])  # fmt: skip
    found = lyrics.find(QUERY)
    assert found.status == "synced"


def test_a_search_with_no_close_result_finds_nothing(replay: Path) -> None:
    record(replay, "lrclib", get_key(), None)
    record(replay, "lrclib", search_key(), [lrclib_record(duration=230.0)])
    assert lyrics.find(QUERY).status == "not_found"


def test_a_remix_whose_record_isnt_the_remix_gets_plain_lyrics(replay: Path) -> None:
    query = lyrics.Query("Test Song", "Test Band", "Test Album", 200.0,
                         versions=("remix:someone",))  # fmt: skip
    record(replay, "lrclib", get_key(query), lrclib_record())
    searched(replay, [lrclib_record()], query)
    found = lyrics.find(query)
    assert (found.status, found.synced, found.plain) == ("plain", None, PLAIN)
    assert found.note and found.note.startswith("version_uncertain")
    # The same remix, named as one, is fine.
    record(replay, "lrclib", get_key(query), lrclib_record(trackName="Test Song (Someone Remix)"))
    assert lyrics.find(query).status == "synced"


def test_a_title_with_the_owners_remix_mark_doesnt_take_the_plain_songs_record(
    replay: Path,
) -> None:
    """A copy named after the owner's rip is titled "Test Song R" (2026-10-04; before, it
    was titled "Test Song" and took that song's lyrics). LRCLIB is asked for the title
    as it stands, and a record called "Test Song" of the very same length isn't it."""
    query = lyrics.Query("Test Song R", "Test Band", None, 200.0, versions=("remix",))
    record(replay, "lrclib", get_key(query), None)
    record(replay, "lrclib", search_key(query), [lrclib_record()])
    found = lyrics.find(query)
    assert (found.status, found.synced, found.plain) == ("not_found", None, None)


def test_a_title_that_names_its_remix_takes_the_record_of_that_name(replay: Path) -> None:
    title = "Test Song (Someone Remix)"
    query = lyrics.Query(title, "Test Band", None, 200.0, versions=("remix:someone",))
    record(replay, "lrclib", get_key(query), None)
    record(replay, "lrclib", search_key(query), [
        lrclib_record(id=2),  # the plain song, the same length: not this track
        lrclib_record(id=3, trackName=title, syncedLyrics="[00:02.00]The remix's line\n"),
    ])  # fmt: skip
    searched(replay, [lrclib_record(id=2)], query, "Test Song")
    found = lyrics.find(query)
    assert (found.status, found.synced) == ("synced", "[00:02.00]The remix's line\n")


def test_synced_lyrics_timed_for_another_length_are_left_out(replay: Path) -> None:
    query = lyrics.Query("Test Song", "Test Band", "Test Album", 230.0)  # a video intro
    record(replay, "lrclib", get_key(query), lrclib_record(duration=200.0))
    searched(replay, [], query)
    found = lyrics.find(query)
    assert (found.status, found.synced) == ("plain", None)
    assert found.note and found.note.startswith("timing")


def test_the_timings_of_other_cuts_are_named_for_heard(replay: Path) -> None:
    """The owner, 2026-12-21, of a song whose published lyrics are for a longer cut: "doesnt
    have lyrics". They're handed on to be tried against what's sung; another version's, or
    the same timing again under another length, isn't."""
    query = video_rip()
    longer = timed(3.0)
    record(replay, "lrclib", get_key(query), None)
    searched(replay, [
        take(260.0, timed(9.0), query, id=2), take(200.0, longer, query, id=3),
        take(290.0, longer, query, id=4),
        {**take(231.0, timed(40.0), query, id=5), "trackName": "Test Song (Live)"},
    ], query)  # fmt: skip
    found = lyrics.find(query)
    assert (found.status, found.synced, found.plain) == ("not_found", None, None)
    assert found.other_cuts == (timed(9.0), longer) or found.other_cuts == (longer, timed(9.0))


def test_a_malformed_synced_text_is_rejected(replay: Path) -> None:
    record(replay, "lrclib", get_key(), lrclib_record(syncedLyrics="[00:05.00]b\n[00:01.00]a"))
    searched(replay, [])
    found = lyrics.find(QUERY)
    assert (found.status, found.synced) == ("plain", None)


# ---- the length timed lyrics were really made for (2026-12-07) -------------------------

# A made-up song of twelve lines. LRCLIB's users upload the same timing again under other
# lengths (a music video's, a compilation's, a remix's), which these tests copy in shape.
WORDS = ("Paper lanterns drifting over the bay", "The kettle hums a borrowed tune",
         "Count the tiles along the hallway", "Somebody left the porch light burning",
         "Velvet rain on a tin roof", "We folded maps into little boats",
         "The radio forgot our station", "Orange peel spirals on the table",
         "Ladders leaning on a quiet moon", "Pockets full of marbles and string",
         "The ferry waits for nobody", "Goodnight to the lighthouse keeper")  # fmt: skip


def timed(start: float, gap: float = 15.0) -> str:
    """The twelve lines, the first `start` s in, then one every `gap` s."""
    return "".join(
        f"[{int(at) // 60:02d}:{at % 60:05.2f}]{words}\n"
        for at, words in ((start + i * gap, words) for i, words in enumerate(WORDS))
    )


def take(seconds: float, synced: str, query: lyrics.Query, **fields: Any) -> dict[str, Any]:
    """An LRCLIB record of the made-up song."""
    return lrclib_record(trackName=query.title, duration=seconds, syncedLyrics=synced,
                         plainLyrics="\n".join(WORDS), **fields)  # fmt: skip


def video_rip(title: str = "Test Song", official_s: float | None = None) -> lyrics.Query:
    """The owner's rip of a music video: 30 s longer than the album track."""
    return lyrics.Query(title, "Test Band", None, 230.0, official_s=official_s)


def test_the_albums_timing_under_a_videos_length_isnt_trusted(replay: Path) -> None:
    """Knock Knock: LRCLIB had the album's timing under the video's length, the 2-s check
    passed, and every line showed 33 s early."""
    query = video_rip()
    own = take(230.0, timed(12), query)
    record(replay, "lrclib", get_key(query), own)
    album = [take(s, timed(12.2), query, id=10 + n)
             for n, s in enumerate((200.0, 200.0, 199.0, 201.0))]  # fmt: skip
    searched(replay, [own, *album], query)
    found = lyrics.find(query)
    assert (found.status, found.synced, found.plain) == ("plain", None, "\n".join(WORDS))
    assert found.note == (
        "timing: these timed lyrics are on LRCLIB 4 times for a song of 200 s; the file is 230 s"
    )


def test_the_official_tracks_timing_isnt_trusted_for_a_longer_rip(replay: Path) -> None:
    """Even when most of its records are of the rip's length, timing that a record of
    the official track's length carries is the official track's."""
    query = video_rip(official_s=200.0)
    own = take(230.0, timed(12), query)
    record(replay, "lrclib", get_key(query), own)
    searched(replay, [own, take(229.0, timed(12), query, id=2),
                      take(200.0, timed(12), query, id=3)], query)  # fmt: skip
    found = lyrics.find(query)
    assert (found.status, found.synced, found.line_up) == ("plain", None, None)
    assert (
        found.note
        == "timing: these timed lyrics are the official track's (200 s); the file is 230 s"
    )


def test_a_rip_of_another_cut_is_handed_the_official_tracks_timing_to_line_up(
    replay: Path,
) -> None:
    """Knock Knock, In Da Club: by the lengths alone there's no telling whether a rip's
    extra seconds come before the song or after it. With the official track known, its
    timing is handed over to be lined up with the rip's own sound (the lyrics job), and
    isn't used as it is."""
    query = replace(video_rip(official_s=200.0), video_id="vid00000007")
    own = take(230.0, timed(12), query)
    record(replay, "lrclib", get_key(query), own)
    searched(replay, [own, take(200.0, timed(12), query, id=2),
                      take(201.0, timed(12.3), query, id=3)], query)  # fmt: skip
    ytm_lyrics(replay, "vid00000007", None)
    found = lyrics.find(query)
    assert (found.status, found.synced, found.plain) == ("plain", None, "\n".join(WORDS))
    assert (found.line_up, found.line_up_source) == (timed(12), "LRCLIB")
    assert (
        found.note
        == "timing: another cut than the official track (the file is 230 s, the track 200 s)"
    )


def test_youtube_musics_timing_is_the_official_one_to_line_up(replay: Path) -> None:
    query = replace(video_rip(official_s=200.0), video_id="vid00000008")
    no_lrclib(replay, query)
    lines = [{"text": words, "start_time": int((11 + 15 * i) * 1000), "end_time": 0}
             for i, words in enumerate(WORDS)]  # fmt: skip
    ytm_lyrics(replay, "vid00000008", {"hasTimestamps": True, "source": "Source: LyricFind",
                                       "lyrics": lines})  # fmt: skip
    found = lyrics.find(query)
    assert (found.status, found.synced, found.plain) == ("plain", None, "\n".join(WORDS))
    assert (found.line_up, found.line_up_source) == (timed(11), "YouTube Music (LyricFind)")


@pytest.mark.parametrize(
    ("seconds", "official_s", "video_id", "another"),
    [(230.0, 200.0, "vid00000009", True), (197.5, 200.0, "vid00000009", True),
     (201.9, 200.0, "vid00000009", False), (230.0, 200.0, None, False),
     (230.0, None, "vid00000009", False), (None, 200.0, "vid00000009", False)],
)  # fmt: skip
def test_another_cut(
    seconds: float | None, official_s: float | None, video_id: str | None, another: bool
) -> None:
    query = lyrics.Query("Song", "Band", None, seconds, video_id=video_id, official_s=official_s)
    assert lyrics.another_cut(query) is another


def test_a_few_seconds_of_lrclibs_whole_seconds_are_the_same_length(replay: Path) -> None:
    """Don't Stop Me Now (With Long-Lost Guitars): a file of 217 s, its timing on fourteen
    records of 214 s. That's LRCLIB's rounding and an encoder's padding, not another cut."""
    query = lyrics.Query("Test Song", "Test Band", None, 217.0, official_s=215.0)
    own = take(216.0, timed(0.3), query)
    record(replay, "lrclib", get_key(query), own)
    searched(replay, [own, *(take(214.0, timed(0.3), query, id=10 + n) for n in range(14)),
                      take(212.0, timed(0.3), query, id=2)], query)  # fmt: skip
    assert lyrics.find(query).synced == timed(0.3)


def test_lines_past_the_end_of_the_song_arent_used(replay: Path) -> None:
    """Dark Fantasy: a record of 3:20 whose lines run to 4:37 (the album's timing under
    the radio edit's length)."""
    record(replay, "lrclib", get_key(), take(200.0, timed(57, 20), QUERY))
    searched(replay, [], QUERY)
    found = lyrics.find(QUERY)
    assert (found.status, found.synced) == ("plain", None)
    assert found.note == "timing: the lines run to 4:37, past the end of the song (3:20)"


def test_another_record_timed_for_the_rip_is_taken_instead(replay: Path) -> None:
    """Frick Park Market: the own record is the album's timing copied, and two others of
    the rip's length are timed to the video's own intro."""
    query = video_rip(official_s=200.0)
    own = take(230.0, timed(12), query)
    record(replay, "lrclib", get_key(query), own)
    searched(replay, [own, take(200.0, timed(12), query, id=2),
                      take(230.0, timed(42), query, id=3),
                      take(231.0, timed(42.3), query, id=4)], query)  # fmt: skip
    found = lyrics.find(query)
    assert (found.status, found.synced, found.source) == ("synced", timed(42), "LRCLIB")


@pytest.mark.parametrize("ytm_timed", [True, False])
def test_youtube_musics_timing_for_the_track_comes_before_another_record(
    replay: Path, ytm_timed: bool
) -> None:
    """Amber Run's I Found: its own record is 2.4 s short of the file. YouTube Music's
    timed lyrics belong to the very track; another record of the length only fits its
    length (that one was 0.9 s early). It's taken only when YouTube Music has none."""
    query = lyrics.Query("Test Song", "Test Band", None, 200.0, video_id="vid00000005",
                         official_s=200.0)  # fmt: skip
    own = take(197.5, timed(12), query)
    record(replay, "lrclib", get_key(query), own)
    searched(replay, [own, take(200.0, timed(11), query, id=2)], query)
    lines = [{"text": words, "start_time": int((12 + 15 * i) * 1000), "end_time": 0}
             for i, words in enumerate(WORDS)]  # fmt: skip
    answer = {"hasTimestamps": ytm_timed, "source": "Source: LyricFind",
              "lyrics": lines if ytm_timed else "\n".join(WORDS)}  # fmt: skip
    ytm_lyrics(replay, "vid00000005", answer)
    found = lyrics.find(query)
    if ytm_timed:
        assert (found.synced, found.source) == (timed(12), "YouTube Music (LyricFind)")
    else:
        assert (found.synced, found.source) == (timed(11), "LRCLIB")


def test_the_official_tracks_own_timing_copied_under_other_lengths_stays(replay: Path) -> None:
    """Faded: the file is the official track, and its album timing is on LRCLIB eleven
    times under the music video's length. Those are copies of it, not the other way."""
    query = lyrics.Query("Test Song", "Test Band", None, 200.0, official_s=200.0)
    own = take(200.0, timed(12), query)
    record(replay, "lrclib", get_key(query), own)
    video = [take(250.0, timed(12), query, id=10 + n) for n in range(5)]
    searched(replay, [own, *video], query)
    assert lyrics.find(query).synced == timed(12)


def test_a_takes_own_track_doesnt_keep_the_plain_songs_timing(replay: Path) -> None:
    """Secrets (from One Night In Malibu): the file is that live take's official track,
    and its record carries the studio song's timing, which seventeen records of "Secrets"
    carry at the studio's length. That timing is the studio's, copied onto the take."""
    query = lyrics.Query("Test Song (from A Night Somewhere)", "Test Band", None, 232.0,
                         official_s=233.0)  # fmt: skip
    own = take(233.0, timed(12), query)
    record(replay, "lrclib", get_key(query), own)
    studio = [take(225.0, timed(12.1), replace(query, title="Test Song"), id=10 + n)
              for n in range(6)]  # fmt: skip
    searched(replay, [own, *studio], query)
    record(replay, "lrclib", search_key(query, "Test Song"), studio)
    found = lyrics.find(query)
    assert (found.status, found.synced) == ("plain", None)
    assert found.note == (
        'timing: these timed lyrics are another recording\'s: on LRCLIB 6 times as "Test Song"'
    )


def test_outvoted_timing_gives_way_to_youtube_musics_first(replay: Path) -> None:
    query = lyrics.Query("Test Song", "Test Band", None, 200.0, video_id="vid00000006",
                         official_s=200.0)  # fmt: skip
    own = take(200.0, timed(8), query)
    record(replay, "lrclib", get_key(query), own)
    others = [take(200.0, timed(11), query, id=10 + n) for n in range(6)]
    searched(replay, [own, *others], query)
    lines = [{"text": words, "start_time": int((12 + 15 * i) * 1000), "end_time": 0}
             for i, words in enumerate(WORDS)]  # fmt: skip
    ytm_lyrics(
        replay,
        "vid00000006",
        {"hasTimestamps": True, "source": "Source: LyricFind", "lyrics": lines},
    )
    assert lyrics.find(query).synced == timed(12)


def test_a_timing_far_more_records_carry_outvotes_the_own_record(replay: Path) -> None:
    """Pursuit Of Happiness's extended remix: two records with every line 4 s early,
    thirteen of the same length that agree with each other (and with YouTube Music)."""
    own = take(200.0, timed(8), QUERY)
    record(replay, "lrclib", get_key(), own)
    others = [take(200.0 + n % 3 - 1, timed(12 + n / 10), QUERY, id=10 + n) for n in range(6)]
    searched(replay, [own, take(201.0, timed(8), QUERY, id=2), *others], QUERY)
    assert lyrics.find(QUERY).synced == timed(12)


def test_a_timing_a_few_more_records_carry_doesnt_outvote_the_own_record(
    replay: Path,
) -> None:
    own = take(200.0, timed(8), QUERY)
    record(replay, "lrclib", get_key(), own)
    others = [take(200.0, timed(12), QUERY, id=10 + n) for n in range(4)]
    searched(replay, [own, take(201.0, timed(8), QUERY, id=2), *others], QUERY)
    assert lyrics.find(QUERY).synced == timed(8)


def test_a_live_albums_take_doesnt_borrow_the_studio_songs_record(replay: Path) -> None:
    """Secrets (from One Night In Malibu): its record was the studio timing copied, and a
    record called just "Secrets" of the same length is the studio song, not this take."""
    query = video_rip("Test Song (from A Night Somewhere)")
    own = take(230.0, timed(12), query)
    record(replay, "lrclib", get_key(query), own)
    studio = [take(s, timed(12), video_rip(), id=10 + n) for n, s in enumerate((200.0, 200.0))]
    searched(replay, [own], query)
    searched(replay, [*studio, take(230.0, timed(20), video_rip(), id=3)], query, "Test Song")
    found = lyrics.find(query)
    assert (found.status, found.synced) == ("plain", None)


@pytest.mark.parametrize(
    ("title", "versions", "track_name", "status", "note"),
    [
        # A clean or remastered copy keeps the song's timing.
        ("Test Song (Clean)", ("clean",), "Test Song", "synced", None),
        ("Test Song", (), "Test Song (Remastered 2011)", "synced", None),
        # Another version doesn't, either way round; nor are an acoustic take's words
        # the song's.
        ("Test Song", (), "Test Song (Acoustic)", "not_found",
         "version_uncertain: LRCLIB's record is an acoustic version, the track isn't"),
        ("Test Song (Live)", ("live",), "Test Song", "plain",
         "version_uncertain: the track is a live version, LRCLIB's record isn't"),
    ],
)  # fmt: skip
def test_versions_that_change_the_timing(
    replay: Path, title: str, versions: tuple[str, ...], track_name: str, status: str,
    note: str | None,
) -> None:  # fmt: skip
    query = lyrics.Query(title, "Test Band", None, 200.0, versions=versions)
    record(replay, "lrclib", get_key(query), lrclib_record(trackName=track_name))
    searched(replay, [], query)
    if parse_title_differs(title):
        searched(replay, [], query, "Test Song")
    found = lyrics.find(query)
    assert (found.status, found.note) == (status, note)


def parse_title_differs(title: str) -> bool:
    from musicorg.normalize import compare_key, parse_title

    return compare_key(parse_title(title).title) != compare_key(title)


# ---- YouTube Music ---------------------------------------------------------------------


def test_youtube_music_timed_lyrics_when_lrclib_has_none(replay: Path) -> None:
    query = lyrics.Query("Test Song", "Test Band", "Test Album", 200.0, video_id="vid00000001",
                         official_s=200.0)  # fmt: skip
    no_lrclib(replay, query)
    ytm_lyrics(replay, "vid00000001", {
        "hasTimestamps": True, "source": "Source: Musixmatch",
        "lyrics": [{"text": "First made-up line", "start_time": 1000, "end_time": 4000},
                   {"text": "Second made-up line", "start_time": 4500, "end_time": 8000}],
    })  # fmt: skip
    found = lyrics.find(query)
    assert found.status == "synced"
    assert found.synced == "[00:01.00]First made-up line\n[00:04.50]Second made-up line\n"
    assert found.source == "YouTube Music (Musixmatch)"
    assert found.plain == PLAIN


def test_youtube_music_plain_lyrics(replay: Path) -> None:
    query = lyrics.Query("Test Song", "Test Band", None, 200.0, video_id="vid00000002")
    no_lrclib(replay, query)
    ytm_lyrics(replay, "vid00000002", {"hasTimestamps": False, "source": "Source: LyricFind",
                                       "lyrics": PLAIN})  # fmt: skip
    found = lyrics.find(query)
    assert (found.status, found.plain, found.source) == (
        "plain", PLAIN, "YouTube Music (LyricFind)",
    )  # fmt: skip


def test_youtube_music_timing_is_checked_against_the_official_length(replay: Path) -> None:
    query = lyrics.Query("Test Song", "Test Band", None, 240.0, video_id="vid00000003",
                         official_s=200.0)  # fmt: skip
    no_lrclib(replay, query)
    ytm_lyrics(replay, "vid00000003", {"hasTimestamps": True, "source": "Source: Musixmatch",
               "lyrics": [{"text": "Made up", "start_time": 1000, "end_time": 2000}]})  # fmt: skip
    found = lyrics.find(query)
    assert (found.status, found.synced) == ("plain", None)


def test_youtube_music_lines_past_the_end_arent_used(replay: Path) -> None:
    query = lyrics.Query("Test Song", "Test Band", None, 200.0, video_id="vid00000004",
                         official_s=200.0)  # fmt: skip
    no_lrclib(replay, query)
    lines = [{"text": "Made up", "start_time": 1000, "end_time": 2000},
             {"text": "Made up too", "start_time": 250_000, "end_time": 251_000}]  # fmt: skip
    answer = {"hasTimestamps": True, "source": "Source: Musixmatch", "lyrics": lines}
    ytm_lyrics(replay, "vid00000004", answer)
    found = lyrics.find(query)
    assert (found.status, found.synced) == ("plain", None)
    assert found.note == "timing: the lines run to 4:10, past the end of the song (3:20)"


def test_answers_are_cached(replay: Path, lib: Library) -> None:
    record(replay, "lrclib", get_key(), lrclib_record())
    searched(replay, [])
    with open_index(lib.paths, write=True) as index:
        assert lyrics.find(QUERY, cache=index).status == "synced"
        for path in replay.rglob("*.json"):
            path.unlink()  # a second ask must not need the recordings
        assert lyrics.find(QUERY, cache=index).status == "synced"


def test_only_the_fields_read_are_kept_and_compressed(replay: Path, lib: Library) -> None:
    """2026-12-23: LRCLIB's answers were nine tenths of the library's index, three quarters
    of them a field that's never read (`lyricsfile`, the words again in another form)."""
    record(replay, "lrclib", get_key(), lrclib_record(lyricsfile="[00:01.00]Made up " * 500))
    searched(replay, [lrclib_record(id=2, lyricsfile="x" * 5000, hasWordSync=True)])
    with open_index(lib.paths, write=True) as index:
        assert lyrics.find(QUERY, cache=index).status == "synced"
        conn = index.conn
        assert conn is not None
        rows = conn.execute(
            "SELECT query_key, response_json, response_z FROM search_cache "
            "WHERE query_key LIKE 'lrclib %'"
        ).fetchall()
        assert rows and all(row[1] == "null" and row[2] for row in rows)
        for key, *_ in rows:
            body = index.cached_search(key, max_age_days=1)["body"]
            for one in body if isinstance(body, list) else [body]:
                assert set(one) <= set(lyrics.KEPT_FIELDS) and "trackName" in one
        for path in replay.rglob("*.json"):
            path.unlink()
        assert lyrics.find(QUERY, cache=index).status == "synced"


def test_a_cached_not_found_isnt_asked_again(replay: Path, lib: Library) -> None:
    no_lrclib(replay)
    with open_index(lib.paths, write=True) as index:
        assert lyrics.find(QUERY, cache=index).status == "not_found"
        for path in replay.rglob("*.json"):
            path.unlink()
        assert lyrics.find(QUERY, cache=index).status == "not_found"


# ---- LRC -------------------------------------------------------------------------------


@pytest.mark.parametrize(
    "text",
    [
        SYNCED,
        "[ar:Test Band]\n[ti:Test Song]\n[offset:+250]\n[00:01.00]a\n\n[00:01.00]b\n",
        "[00:01]a\n[01:02.345]b\n",
    ],
)
def test_valid_lrc(text: str) -> None:
    assert lyrics.check_lrc(text) == text


@pytest.mark.parametrize(
    "text",
    [
        "",
        "just words",
        "[00:05.00]b\n[00:01.00]a\n",  # backwards
        "[00:61.00]a\n",  # no 61st second
        "[Chorus]\n[00:01.00]a\n",  # not a heading of that form
        "[al:Test Album] words\n[00:01.00]a\n",  # nor is this
        "[al:Test Album]\n",  # nothing timed
        "[ar:Test Band]\n",  # nothing timed
        None,
    ],
)
def test_invalid_lrc(text: str | None) -> None:
    assert lyrics.check_lrc(text) is None


def test_a_heading_that_says_nothing_of_the_times_is_left_out() -> None:
    """2026-12-23: one of them refused the whole set."""
    text = "[ar:Test Band]\n[al:Test Album]\n[length: 03:20]\n[by:someone]\n\n[00:01.00]a\n"
    assert lyrics.check_lrc(text) == "[ar:Test Band]\n\n[00:01.00]a\n"
    assert lyrics.trouble(text) is None
    assert lyrics.check_lrc("[00:01.00]a\n[Chorus: Band]\n[00:02.00]b") == (
        "[00:01.00]a\n[00:02.00]b"
    )
    assert lyrics.shifted("[re:x]\n[00:03.00]a\n", 1.0) == "[00:02.00]a\n"


def test_to_lrc() -> None:
    assert lyrics.to_lrc([(0, "a"), (61_234, "b"), (3_600_000, "c")]) == (
        "[00:00.00]a\n[01:01.23]b\n[60:00.00]c\n"
    )


def test_no_internet_isnt_lrclibs_trouble(
    lib: Library, replay: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-24: a run of Find Missing Lyrics with the internet off marked every song as
    failed, where a job that says there's no internet waits for it."""
    import requests

    def get(*args: Any, **kwargs: Any) -> Any:
        raise trouble

    monkeypatch.delenv(youtube.REPLAY_ENV)
    monkeypatch.setattr(requests, "get", get)
    monkeypatch.setattr(lyrics, "_LIMITER", youtube.RateLimiter(0, 0, sleep=lambda s: None))
    trouble: Exception = requests.ConnectionError("Failed to resolve 'lrclib.net'")
    monkeypatch.setattr(youtube, "is_offline", lambda exc: exc is trouble)
    with pytest.raises(OfflineError):
        lyrics.find(QUERY)
    trouble = requests.Timeout("slow")
    monkeypatch.setattr(youtube, "is_offline", lambda exc: False)
    with pytest.raises(YouTubeError, match="LRCLIB"):  # that is the site's own trouble
        lyrics.find(QUERY)


@pytest.mark.parametrize(
    ("text", "said"),
    [
        ("[00:01.00]a\nb\n[00:03.00]c", "Line 2 (“b”) has no time"),
        ("[00:01.00]a\n\n[Chorus]\n[00:03.00]c", "Line 3 (“[Chorus]”) has no time"),
        ("[00:05.00]a\n[00:03.00]made up", "Line 2 (“made up”) is timed earlier"),
        ("[00:61.00]a", "Line 1's time, 00:61, isn't one"),
    ],
)
def test_whats_wrong_with_timed_words_names_the_line(text: str, said: str) -> None:
    assert lyrics.check_lrc(text) is None
    assert said in (lyrics.trouble(text) or "")


@pytest.mark.parametrize(
    "text",
    ["", "Just the words\n[Chorus]\nof it", "[00:01.00]a\n[00:01.00]b", "[al:x]\n[00:01.00]a"],
)
def test_nothing_is_wrong_with_words_that_can_be_kept(text: str) -> None:
    assert lyrics.trouble(text) is None
