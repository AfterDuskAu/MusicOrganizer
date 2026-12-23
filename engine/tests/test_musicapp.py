"""musicapp: the Music app's playlists on this Mac, read with osascript (2026-12-23).

The Music app is never asked: `musicapp._run` is stood in for by answers in the shape the
scripts print (JSON). That the scripts themselves compile is checked with `osacompile`
where there is one, which reads a script without running it.
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any

import pytest
from test_rpc import Capture, code, opened, out, result, root, server  # noqa: F401  (fixtures)

from musicorg import imports, musicapp, rpc
from musicorg.errors import ReplayMissError

GYM, MIX = "0A1B2C3D4E5F6A7B", "1111222233334444"


@pytest.fixture
def music(monkeypatch: pytest.MonkeyPatch) -> list[tuple[str, ...]]:
    """The Music app's answers, by script; what it was asked is remembered."""
    asked: list[tuple[str, ...]] = []
    lists = [
        {"id": GYM.lower(), "name": "  Gym ", "total": 3},
        {"id": MIX, "name": "", "total": None},
        {"id": "not an id", "name": "Broken", "total": 1},
        "nonsense",
    ]
    songs = {
        "name": "Gym",
        "titles": ["Song A", "A Podcast", "  Song   B ", "", "Song C"],
        "artists": ["Band", "Talker", "Other Band", "Nobody", ""],
        "albums": ["Album", "", "", "", "Third"],
        "seconds": [201.4, 3600, 99.5, 10, None],
        "kinds": ["song", "podcast", "music video", "song", "song"],
    }

    def run(script: str, *args: str) -> str:
        asked.append(args)
        if script == musicapp.LIST_SCRIPT:
            return json_text(lists)
        if args == (GYM,):
            return json_text(songs)
        return json_text({"missing": True})

    monkeypatch.setattr(musicapp, "_run", run)
    return asked


def json_text(value: Any) -> str:
    return json.dumps(value) + "\n"


def test_the_playlists_to_choose_from(music: list[tuple[str, ...]]) -> None:
    assert musicapp.playlists() == [
        {"id": GYM, "name": "Gym", "total": 3},
        {"id": MIX, "name": "Playlist", "total": None},
    ]
    assert imports.music_app_playlists()[0] == {
        "id": GYM, "name": "Gym", "owner": None, "total": 3, "readable": True,
    }  # fmt: skip


def test_one_playlist_is_read_leaving_out_what_isnt_music(music: list[tuple[str, ...]]) -> None:
    found = musicapp.playlist(GYM.lower())
    assert music[-1] == (GYM,)
    assert found["name"] == "Gym" and found["more"] is False
    assert found["tracks"] == [
        {"title": "Song A", "artists": ["Band"], "album": "Album", "duration_s": 201,
         "is_explicit": None},
        {"title": "Song B", "artists": ["Other Band"], "album": None, "duration_s": 100,
         "is_explicit": None},
        {"title": "Song C", "artists": [], "album": "Third", "duration_s": None,
         "is_explicit": None},
    ]  # fmt: skip


def test_a_playlist_thats_gone_or_isnt_one(music: list[tuple[str, ...]]) -> None:
    with pytest.raises(musicapp.MusicAppError, match="no such playlist any more"):
        musicapp.playlist(MIX)
    with pytest.raises(musicapp.MusicAppError, match="Choose one of the Music app's"):
        musicapp.playlist("Gym")
    assert music == [(MIX,)]  # the second was never asked


def test_an_answer_that_cant_be_read(monkeypatch: pytest.MonkeyPatch) -> None:
    for said in ("not json", '{"titles": "no"}', "[1, 2]"):
        monkeypatch.setattr(musicapp, "_run", lambda script, *args, text=said: text)
        with pytest.raises(musicapp.MusicAppError, match="couldn't be read"):
            musicapp.playlist(GYM)


@pytest.mark.parametrize(
    ("said", "says"),
    [
        ("execution error: Not authorized to send Apple events to Music. (-1743)", "Automation"),
        ("execution error: Error: Application can't be found. (-2700)", "isn't on this Mac"),
        ("execution error: Music got an error: Application isn't running. (-600)", "closed"),
        ("execution error: something else (-1)", "couldn't be read just now"),
    ],
)
def test_what_macos_says_is_put_plainly(said: str, says: str) -> None:
    assert says in str(musicapp._problem(said))


def test_osascript_failing_is_put_plainly(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("MUSICORG_REPLAY_DIR")
    monkeypatch.setattr(sys, "platform", "darwin")
    monkeypatch.setattr(musicapp, "OSASCRIPT", Path(sys.executable))  # any file that's there

    def denied(*args: Any, **kw: Any) -> subprocess.CompletedProcess[str]:
        return subprocess.CompletedProcess(args, 1, "", "Not authorized (-1743)")

    monkeypatch.setattr(subprocess, "run", denied)
    with pytest.raises(musicapp.MusicAppError, match="Automation"):
        musicapp.playlists()

    def slow(*args: Any, **kw: Any) -> subprocess.CompletedProcess[str]:
        raise subprocess.TimeoutExpired("osascript", musicapp.TIMEOUT_S)

    monkeypatch.setattr(subprocess, "run", slow)
    with pytest.raises(musicapp.MusicAppError, match="too long"):
        musicapp.playlists()
    monkeypatch.setattr(sys, "platform", "win32")
    with pytest.raises(musicapp.MusicAppError, match="only on a Mac"):
        musicapp.playlists()


def test_the_music_app_is_never_asked_in_tests() -> None:
    with pytest.raises(ReplayMissError):
        musicapp._run(musicapp.LIST_SCRIPT)


@pytest.mark.skipif(shutil.which("osacompile") is None, reason="osacompile is macOS's own")
@pytest.mark.parametrize("script", [musicapp.LIST_SCRIPT, musicapp.READ_SCRIPT])
def test_the_scripts_compile(script: str, tmp_path: Path) -> None:
    done = subprocess.run(
        ["osacompile", "-l", "JavaScript", "-o", str(tmp_path / "s.scpt"), "-e", script],
        capture_output=True, text=True, check=False,
    )  # fmt: skip
    assert done.returncode == 0, done.stderr


def test_the_music_app_over_rpc(
    opened: rpc.Server,  # noqa: F811
    out: Capture,  # noqa: F811
    music: list[tuple[str, ...]],
) -> None:
    listed = result(opened, "import.playlists", source="music_app")["playlists"]
    assert [p["id"] for p in listed] == [GYM, MIX]
    read = result(opened, "import.playlist", source="music_app", playlist_id=GYM)
    assert read["source"] == "music_app" and len(read["tracks"]) == 3
    assert code(opened, "import.playlist", source="music_app") == rpc.INVALID_PARAMS
    assert code(opened, "import.playlists", source="deezer") == rpc.INVALID_PARAMS
