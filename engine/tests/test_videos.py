"""Videos of any kind, and the channels the owner follows. YouTube's answers, recorded
on 2026-10-07 and trimmed, are replayed: the network is never reached."""

from __future__ import annotations

import time
from datetime import UTC, datetime
from pathlib import Path

import pytest

from musicorg import library, listening, youtube
from musicorg.errors import ReplayMissError, UserError

NASA = "UCLA_DiR1FfKNvjuUpBHmylQ"


def test_a_search_for_videos_of_any_kind() -> None:
    found = youtube.search_videos("  nasa   artemis launch ", 8)  # spaces don't matter
    assert 1 <= len(found) <= 8
    first = found[0]
    assert len(first.video_id) == 11 and first.title
    assert first.channel == "NASA" and first.channel_id == NASA
    assert isinstance(first.duration_s, int) and isinstance(first.views, int)
    assert first.published is None  # a search gives no date
    assert first.thumbnail is not None and first.thumbnail.startswith("https://")
    assert set(first.to_dict()) == {
        "video_id", "title", "channel", "channel_id", "duration_s", "views", "published",
        "thumbnail",
    }  # fmt: skip


def test_a_search_that_wasnt_recorded_never_goes_online() -> None:
    with pytest.raises(ReplayMissError):
        youtube.search_videos("something nobody recorded", 8)
    with pytest.raises(youtube.YouTubeError):
        youtube.search_videos("   ")


def test_a_channel_and_its_newest_videos() -> None:
    channel = youtube.channel_videos(NASA, 6)
    assert channel.name == "NASA" and channel.channel_id == NASA
    assert isinstance(channel.followers, int) and channel.followers > 1_000_000
    assert channel.thumbnail is not None  # its own square picture, not a banner
    assert 1 <= len(channel.videos) <= 6
    days = [video.published for video in channel.videos]
    assert all(day and len(day) == 10 for day in days)
    assert days == sorted(days, reverse=True)  # newest first, as YouTube lists them
    # A channel's list doesn't say whose each video is: it's the channel's.
    assert {(v.channel, v.channel_id) for v in channel.videos} == {("NASA", NASA)}
    with pytest.raises(youtube.YouTubeError):
        youtube.channel_videos("not-a-channel")


@pytest.mark.skipif(not hasattr(time, "tzset"), reason="a clock's zone can't be set here")
def test_a_video_is_on_the_day_it_was_put_up_here(monkeypatch: pytest.MonkeyPatch) -> None:
    """2026-12-30: one put up at 4 AM on New Year's Day in Brisbane was on 31 December."""
    monkeypatch.setenv("TZ", "Australia/Brisbane")
    time.tzset()
    try:
        put_up = datetime(2026, 12, 31, 18, tzinfo=UTC).timestamp()
        entry = {"id": "abcdefghijk", "title": "T"}
        found = youtube._video_result({**entry, "timestamp": put_up})
        assert found is not None and found.published == "2027-01-01"
        # Known only to the day ("3 days ago"): that day, west of London too.
        monkeypatch.setenv("TZ", "America/Los_Angeles")
        time.tzset()
        day_only = datetime(2026, 12, 31, tzinfo=UTC).timestamp()
        found = youtube._video_result({**entry, "timestamp": day_only})
        assert found is not None and found.published == "2026-12-31"
    finally:
        monkeypatch.undo()
        time.tzset()


def test_only_videos_are_kept_from_a_listing() -> None:
    read = youtube._video_result
    assert read({"id": NASA, "title": "A channel in the results"}) is None
    assert read({"id": "abcdefghijk", "title": ""}) is None
    assert read("text") is None
    plain = read({"id": "abcdefghijk", "title": "T", "duration": 61.6, "view_count": True})
    assert plain is not None and plain.duration_s == 62 and plain.views is None
    assert plain.thumbnail is None and plain.channel is None


def test_following_a_channel_is_kept_with_the_library(tmp_path: Path) -> None:
    library.init(tmp_path / "lib")
    lib = library.open(tmp_path / "lib", write=True)
    assert listening.followed(lib) == []
    listening.follow(lib, NASA, True, name="NASA", thumbnail="https://p.example/n.jpg")
    other = "UC" + "b" * 22
    assert [c["name"] for c in listening.follow(lib, other, True, name="an early bird")] == [
        "an early bird", "NASA"]  # fmt: skip
    # Followed again with nothing new said: its name and picture are kept.
    again = listening.follow(lib, NASA, True)
    assert again[1] == {"channel_id": NASA, "name": "NASA", "thumbnail": "https://p.example/n.jpg"}
    # Something else kept with the library doesn't lose them.
    listening.set_favourite(lib, "some-track", True)
    assert len(listening.followed(lib)) == 2
    assert [c["channel_id"] for c in listening.follow(lib, other, False)] == [NASA]
    assert listening.follow(lib, other, False) == listening.followed(lib)  # twice is fine
    with pytest.raises(UserError):
        listening.follow(lib, "nasa", True)


def test_a_search_for_channels() -> None:
    found = youtube.search_channels("podcasts", 6)
    assert 1 <= len(found) <= 6
    for channel in found:
        assert channel["channel_id"].startswith("UC") and len(channel["channel_id"]) == 24
        assert channel["name"]
        assert channel["thumbnail"] is None or channel["thumbnail"].startswith("https://")
    assert any(isinstance(channel["followers"], int) for channel in found)
    with pytest.raises(youtube.YouTubeError):
        youtube.search_channels("  ")


def test_the_original_language_of_a_dubbed_video_is_format_140() -> None:
    """A video with dubbed sound has a format 140 for each language, "140-0", "140-1"…
    and no plain "140" (found 2026-10-07)."""
    assert youtube.is_format_140("140") and youtube.is_format_140("140-20")
    for other in ("", None, "251", "140-drc", "1400", "140-", "x140-2"):
        assert not youtube.is_format_140(other)
    # What's asked of yt-dlp: plain 140, or else the best of the languages' 140s.
    assert youtube.ORIGINAL_SOUND == "140/bestaudio[format_id^=140-][format_id!*=drc]"
    info = {"url": "https://example.invalid/sound", "format_id": "140-20", "duration": 60}
    assert youtube._audio_of("abcdefghijk", info).duration_s == 60
    with pytest.raises(youtube.FormatUnavailableError):
        youtube._audio_of("abcdefghijk", {**info, "format_id": "251-20"})


def a_result(video_id: str, title: str, seconds: int | None, channel: str = "A Fan"):
    return youtube.VideoResult(video_id, title, channel, None, seconds, None, None,
                               f"https://example.invalid/{video_id}.jpg")  # fmt: skip


def test_mashups_of_one_length_are_all_listed(monkeypatch: pytest.MonkeyPatch) -> None:
    """Three mashups of a band's that happen to be as long as each other are three."""
    listed = [
        a_result("onemashup01", "Band A x Singer - Damaged (Mashup)", 209),
        a_result("twomashup02", "Band A x Rapper - Numbers Game (Mashup)", 210),
        a_result("twoagain003", "Rapper x Band A - Numbers Game Mashup lyrics", 211),
    ]
    monkeypatch.setattr(youtube, "search_videos", lambda query, limit: listed)
    found = youtube.search_uploads("band a mashup")
    assert [c.video_id for c in found] == ["onemashup01", "twomashup02"]


def test_fans_mashups_are_found_among_the_videos(monkeypatch: pytest.MonkeyPatch) -> None:
    """The owner, 2026-12-21, of a mashup that was only ever put up as a video: "why
    couldnt this song be found"."""
    listed = [
        a_result("reaction001", "Band A / Band B - Pulse REACTION", 320),
        a_result("wanted00001", "Band A / Band B - Pulse [OFFICIAL MUSIC VIDEO] [MASHUP]", 324),
        a_result("again000001", "band a band b pulse (mashup) lyrics", 325),
        a_result("another0001", "Band A - Something Else", 200),
        a_result("long0000001", "Band A Band B Pulse 1 hour", 3600),
        a_result("live0000001", "Band A Band B Pulse", None),
        a_result("wanted00002", "The Bánd A x Band B: Pulse (Rock Version)", 290),
    ]
    monkeypatch.setattr(youtube, "search_videos", lambda query, limit: listed)
    found = youtube.search_uploads("band a, band b pulse")
    assert [c.video_id for c in found] == ["wanted00001", "wanted00002"]
    first = found[0]
    assert (first.artists, first.title) == (("Band A", "Band B"), "Pulse (Mashup)")
    assert first.video_type == youtube.UPLOAD and first.duration_s == 324
    assert first.thumbnail == "https://example.invalid/wanted00001.jpg"
    # A reaction is a reaction, unless that's what was typed.
    assert "reaction001" in {c.video_id for c in youtube.search_uploads("band a pulse reaction")}
    with pytest.raises(youtube.YouTubeError):
        youtube.search_uploads("  the ")
