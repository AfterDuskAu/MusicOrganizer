"""A film watched while it's being kept, the episodes of a season in one torrent kept one after
another, and Stop: what the torrent player does with a torrent that's joined already
(2026-12-24). No torrent is ever joined: libtorrent is a stand-in with a season in it."""

from __future__ import annotations

import http.client
import logging
import threading
import time
from collections.abc import Callable, Iterator
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest
from test_torrents import FILES, HASH, WHOLE, StandInHandle, StandInSession

from musicorg import convert, fileops, torrents


class SeasonHandle(StandInHandle):
    """A season in one torrent; the episodes in `arrived` are all here."""

    def __init__(self) -> None:
        super().__init__()
        self.arrived: set[int] = set()

    def file_progress(self) -> list[int]:
        return [size if i in self.arrived else 0 for i, (_, size) in enumerate(FILES)]

    def flush_cache(self) -> None:
        assert self.joined is not None
        self.joined.flush_heard()

    def status(self) -> SimpleNamespace:
        return SimpleNamespace(
            state="downloading", progress_ppm=500_000, is_seeding=False, num_peers=1,
            num_seeds=1, download_rate=0,
        )  # fmt: skip


class SeasonSession(StandInSession):
    def __init__(self) -> None:
        super().__init__()
        self.handle: SeasonHandle = SeasonHandle()
        self.how: list[tuple[object, ...]] = []

    def remove_torrent(self, handle: object, *how: object) -> None:
        super().remove_torrent(handle, *how)
        self.how.append(how)


@pytest.fixture
def season(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Iterator[Any]:
    """A player, the season's stand-in session, and the season's files in the cache."""
    monkeypatch.setattr(torrents, "LOOK_S", 0.05)
    session = SeasonSession()
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    cache = tmp_path / "cache"
    at = 0
    for name, size in FILES:
        path = cache / "torrents" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(WHOLE[at : at + size])
        at += size
    movies = tmp_path / "Movies"
    movies.mkdir()
    player = torrents.Player(cache, movies=movies)
    real_play = player.play

    def play(*given: Any, **more: Any) -> dict[str, Any]:
        said = real_play(*given, **more)
        session.handle.joined = player._joined[HASH]
        return said

    monkeypatch.setattr(player, "play", play)
    try:
        yield SimpleNamespace(player=player, session=session, handle=session.handle, movies=movies)
    finally:
        player.stop()


def until(true: Callable[[], Any], seconds: float = 10) -> None:
    end = time.monotonic() + seconds
    while not true():
        assert time.monotonic() < end, "it never came"
        time.sleep(0.01)


def asked(url: str) -> tuple[int, bytes]:
    connection = http.client.HTTPConnection(url.split("/")[2], timeout=10)
    connection.request("GET", "/" + url.split("/", 3)[3])
    answer = connection.getresponse()
    return answer.status, answer.read()


def test_a_film_watched_as_its_download_finishes_plays_on(season: Any) -> None:
    """Download, watch, shut the player, watch again: once it was in the Movies folder the
    torrent was left, and what it had fetched deleted, under the player."""
    player = season.player
    player.keep(HASH, 0, [], "Show S01E01")
    player.play(HASH, 0, [])
    player.close(HASH)  # the player is shut: it's still being kept
    assert player._joined[HASH].playing is False
    url = player.play(HASH, 0, [])["url"]  # and opened again
    season.handle.arrived = {0}
    until(lambda: player.status(HASH)["kept_path"])
    until(lambda: not player._joined[HASH].saving)
    assert season.session.removed == []
    assert asked(url) == (200, WHOLE[0:300])
    # Shut now, it's left, and the cache's copy goes.
    player.close(HASH)
    assert len(season.session.removed) == 1 and season.session.how[0] != ()


def test_another_episode_watched_as_a_download_finishes_plays_on(season: Any) -> None:
    player = season.player
    player.play(HASH, 0, [])
    player.keep(HASH, 0, [], "Show S01E01")
    player.close(HASH)
    second = player.play(HASH, 1, [])["url"]
    season.handle.arrived = {0}
    until(lambda: player.status(HASH)["kept_path"])
    until(lambda: not player._joined[HASH].saving)
    assert season.session.removed == [] and asked(second) == (200, WHOLE[300:800])


def test_a_download_carried_on_isnt_taken_for_one_being_watched(season: Any) -> None:
    player = season.player
    player.play(HASH, 0, [])
    player.keep(HASH, 0, [], "Show S01E01")
    player.close(HASH)
    player.keep(HASH, 0, [], "Show S01E01")  # the app asks again, as it does when it's reopened
    assert player._joined[HASH].playing is False


def test_the_app_hears_where_a_film_nobody_watched_was_kept(season: Any) -> None:
    """The torrent is left the moment the film is kept, and the app asks every two seconds: it
    was told "That film isn't being played any more", as if the download had failed."""
    player = season.player
    player.play(HASH, 0, [])
    player.keep(HASH, 0, [], "Show S01E01")
    player.close(HASH)
    season.handle.arrived = {0}
    until(lambda: HASH not in player._joined)
    said = player.status(HASH)
    assert (said["state"], said["keeping"], said["progress"]) == ("complete", False, 1.0)
    assert said["kept_path"] == str(season.movies / "Show S01E01.mkv")
    assert set(said) == set(torrents.refused_status(HASH, "", kept=False))
    # Joined again, what's said is the new torrent's.
    player.play(HASH, 1, [])
    assert player.status(HASH)["kept_path"] is None


def test_the_next_episode_of_the_same_torrent_is_really_kept(season: Any) -> None:
    """With the torrent still joined after episode 1, episode 2 was answered as kept, with
    episode 1's file, and never fetched."""
    player = season.player
    player.keep(HASH, 0, [], "Show S01E01")
    season.handle.arrived = {0}
    until(lambda: player.status(HASH)["kept_path"])
    until(lambda: not player._joined[HASH].saving)
    watching = player.play(HASH, 0, [])["url"]  # and somebody opens the first one

    said = player.keep(HASH, 1, [], "Show S01E02")
    assert said["keeping"] is True and said["kept_path"] is None
    until(lambda: player._joined[HASH].path is not None)
    # It's the second episode's torrent now, and the first plays on beside it.
    assert season.handle.priorities[1] == torrents.FILM_PRIORITY
    assert asked(watching) == (200, WHOLE[0:300])
    season.handle.arrived = {0, 1}
    until(lambda: player.status(HASH)["kept_path"])
    assert player.status(HASH)["kept_path"] == str(season.movies / "Show S01E02.mkv")
    assert (season.movies / "Show S01E02.mkv").read_bytes() == WHOLE[300:800]
    assert (season.movies / "Show S01E01.mkv").read_bytes() == WHOLE[0:300]


def test_a_kept_film_asked_for_again_is_kept_again_only_if_its_gone(season: Any) -> None:
    player = season.player
    player.keep(HASH, 0, [], "Show S01E01")
    season.handle.arrived = {0}
    until(lambda: player.status(HASH)["kept_path"])
    until(lambda: not player._joined[HASH].saving)
    kept = season.movies / "Show S01E01.mkv"
    assert player.keep(HASH, 0, [], "Show S01E01")["kept_path"] == str(kept)
    kept.unlink()  # the owner put it in the Trash
    assert player.keep(HASH, 0, [], "Show S01E01")["keeping"] is True
    until(kept.is_file)
    assert kept.read_bytes() == WHOLE[0:300]


def test_an_episode_isnt_saved_under_another_ones_name(season: Any) -> None:
    """One film of a torrent is kept at a time. Asked for another meanwhile, the first was
    saved under the second one's name."""
    player = season.player
    player.keep(HASH, 0, [], "Show S01E01")
    until(lambda: player._joined[HASH].path is not None)
    with pytest.raises(torrents.TorrentError, match="still being downloaded"):
        player.keep(HASH, 1, [], "Show S01E02")
    season.handle.arrived = {0}
    until(lambda: player.status(HASH)["kept_path"])
    assert [p.name for p in season.movies.iterdir()] == ["Show S01E01.mkv"]


def test_a_way_naming_a_file_the_torrent_hasnt_plays_the_film_chosen(season: Any) -> None:
    url = season.player.play(HASH, 99, [])["url"]
    assert url.endswith("/99")
    assert asked(url) == (200, WHOLE[300:800])  # the biggest video, as with no number
    assert asked(url.replace("/99", "/98"))[0] == 404


# ---- Stop, and the engine stopping -----------------------------------------------------------


@pytest.fixture
def converting(monkeypatch: pytest.MonkeyPatch) -> threading.Event:
    """A film that takes for ever to convert, until it's told to stop: set once it has begun."""
    begun = threading.Event()

    def run(source: Path, target: Path, wanted: Any, *, progress: Any, should_stop: Any) -> None:
        target.write_bytes(b"half made")
        progress(0.4)
        begun.set()
        while not should_stop():
            time.sleep(0.01)
        raise convert.ConvertError("Converting was stopped.")

    monkeypatch.setattr(convert, "streams_of", lambda path: {})
    monkeypatch.setattr(convert, "plan", lambda name, found: convert.Plan((), True, 60.0))
    monkeypatch.setattr(convert, "run", run)
    return begun


@pytest.mark.parametrize("playing", [False, True])
def test_stop_ends_a_download_being_converted(
    season: Any, converting: threading.Event, playing: bool
) -> None:
    """It did nothing for as long as the film was converted, which can be an hour, and then the
    film turned up."""
    player = season.player
    player.keep(HASH, 0, [], "Show S01E01", convert=True)
    season.handle.arrived = {0}
    assert converting.wait(10)
    joined = player._joined[HASH]
    player.stop_keeping(HASH, playing=playing)
    until(lambda: not joined.saving)
    assert joined.converting is None and joined.kept_path is None and joined.keep_error is None
    assert list(season.movies.iterdir()) == []
    assert (HASH in player._joined) is playing
    left = [p.name for p in player.folder.iterdir()]
    assert not any(name.startswith(".converting") for name in left)


def test_a_film_stopped_as_its_put_in_its_folder_is_said_to_be_kept(
    season: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-28: it's finished, and nothing said so."""
    copying, stopped, real = threading.Event(), threading.Event(), fileops._sync_file

    def slowly(fd: int) -> None:
        copying.set()
        stopped.wait(10)
        real(fd)

    monkeypatch.setattr(fileops, "_sync_file", slowly)
    season.player.keep(HASH, 0, [], "Show S01E01")
    season.handle.arrived = {0}
    assert copying.wait(10)
    assert season.player.stop_keeping(HASH) is True
    stopped.set()
    until(lambda: list(season.movies.glob("Show*")))
    assert season.player.stop_keeping(HASH) is False  # there's nothing more to finish


def test_a_film_being_copied_as_the_engine_stops_leaves_nothing_behind(
    season: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The copy's thread ended with the engine, and a hidden file as big as the film stayed in
    the Movies folder."""
    copying, real = threading.Event(), fileops._sync_file

    def slowly(fd: int) -> None:
        copying.set()
        until(season.player._stopping.is_set)
        time.sleep(0.3)  # still at it once the rest of the engine has stopped
        real(fd)

    monkeypatch.setattr(fileops, "_sync_file", slowly)
    season.player.keep(HASH, 0, [], "Show S01E01")
    season.handle.arrived = {0}
    assert copying.wait(10)
    assert [p.name.startswith(".musicorg-") for p in season.movies.iterdir()] == [True]
    joined = season.player._joined[HASH]
    season.player.stop()
    assert list(season.movies.iterdir()) == []
    assert joined.kept_path is None and joined.keep_error is None


def test_a_look_that_fails_doesnt_end_the_looking(
    season: Any, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    def fails() -> None:
        raise RuntimeError("invalid torrent handle used")

    season.player.keep(HASH, 0, [], "Show S01E01")
    caplog.set_level(logging.ERROR, "musicorg.torrents")
    monkeypatch.setattr(season.player, "_apply_upload", fails)
    until(lambda: caplog.records)
    season.handle.arrived = {0}  # and it's still looked in on, and kept
    until(lambda: season.player.status(HASH)["kept_path"])
    assert len([r for r in caplog.records if "a look at the films failed" in r.message]) == 1
