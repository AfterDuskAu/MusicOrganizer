"""Shared test setup.

- Every test gets its own settings folder (MUSICORG_HOME), so the real config and logs
  are never touched.
- Audio fixtures are generated once per run with ffmpeg. If ffmpeg is missing the audio
  tests are skipped, unless MUSICORG_REQUIRE_TOOLS=1 (as in CI), which makes them fail.
- Tests marked `live` talk to the real network and only run with MUSICORG_LIVE=1.
  Every other test runs YouTube Music in replay mode (MUSICORG_REPLAY_DIR set to
  tests/fixtures/ytm), so a request that wasn't recorded fails instead of going online.
- The system Trash is replaced by a folder for every test. The one test marked
  `integration` uses the real Trash; it only runs with MUSICORG_INTEGRATION=1, and never
  in CI.
- A library shared in a test (`sharing`) listens on this computer's own loopback address
  only, on whatever port is free: no test is ever reachable from the network.
"""

from __future__ import annotations

import contextlib
import ipaddress
import os
import re
import socket
import subprocess
from collections.abc import Callable, Iterator
from dataclasses import dataclass, field
from pathlib import Path

import pytest

from musicorg import artwork, config, fileops, library, queue, sharing, state, tools, youtube

REQUIRE_TOOLS = os.environ.get("MUSICORG_REQUIRE_TOOLS") == "1"
RUN_LIVE = os.environ.get("MUSICORG_LIVE") == "1"
RUN_INTEGRATION = os.environ.get("MUSICORG_INTEGRATION") == "1" and not os.environ.get("CI")


def pytest_configure(config: pytest.Config) -> None:
    config.addinivalue_line("markers", "live: talks to the real network; needs MUSICORG_LIVE=1")
    config.addinivalue_line(
        "markers",
        "integration: uses the real system Trash; needs MUSICORG_INTEGRATION=1, never in CI",
    )


def pytest_collection_modifyitems(config: pytest.Config, items: list[pytest.Item]) -> None:
    skip_live = pytest.mark.skip(reason="live test: set MUSICORG_LIVE=1 to run it")
    skip_integration = pytest.mark.skip(
        reason="uses the real Trash: set MUSICORG_INTEGRATION=1 to run it (never in CI)"
    )
    for item in items:
        if "live" in item.keywords and not RUN_LIVE:
            item.add_marker(skip_live)
        if "integration" in item.keywords and not RUN_INTEGRATION:
            item.add_marker(skip_integration)


@pytest.fixture(autouse=True)
def app_home(tmp_path_factory: pytest.TempPathFactory, monkeypatch: pytest.MonkeyPatch) -> Path:
    """A private settings/log/cache folder for each test."""
    home = tmp_path_factory.mktemp("app-home")
    monkeypatch.setenv("MUSICORG_HOME", str(home))
    return home


YTM_FIXTURES = Path(__file__).parent / "fixtures" / "ytm"


@pytest.fixture(autouse=True)
def replay_youtube(request: pytest.FixtureRequest, monkeypatch: pytest.MonkeyPatch) -> None:
    """No test reaches YouTube except `live` ones: answers come from recordings."""
    if "live" in request.keywords:
        monkeypatch.delenv("MUSICORG_REPLAY_DIR", raising=False)
    else:
        monkeypatch.setenv("MUSICORG_REPLAY_DIR", str(YTM_FIXTURES))


# This computer's own address for talking to itself, worked out here rather than written.
LOOPBACK = str(ipaddress.IPv4Address(socket.INADDR_LOOPBACK))


@pytest.fixture(autouse=True)
def room_to_download(monkeypatch: pytest.MonkeyPatch) -> None:
    """The queue holds downloads when the library's drive has under 1 GB free (2026-12-23):
    a test's drive has room, whatever the real one has. A test of a full drive says so."""
    monkeypatch.setattr(queue, "_free_bytes", lambda root: 500 * 1000**3)


@pytest.fixture(autouse=True)
def share_on_this_computer_only(monkeypatch: pytest.MonkeyPatch) -> None:
    """A share started in a test can only be reached from this computer itself, whatever the
    shell running the tests says (`MUSICORG_SHARE_LOOPBACK` is a test's own to set)."""
    monkeypatch.setattr(sharing, "HOST", LOOPBACK)
    monkeypatch.setattr(sharing, "PORT", 0)
    monkeypatch.delenv(sharing.LOOPBACK_ENV, raising=False)


@pytest.fixture(autouse=True)
def a_fresh_sync_memory(monkeypatch: pytest.MonkeyPatch) -> None:
    """Each test starts as a newly started engine would: nothing of the sync kept in memory
    (`sharing` keeps watching.json there, and what devices synced and were told)."""
    monkeypatch.setattr(sharing, "_watching_file", {
        "path": None, "kept": None, "dirty": False, "saved_at": None, "made": 0
    })  # fmt: skip
    monkeypatch.setattr(sharing, "_watching_timer", [None])
    monkeypatch.setattr(sharing, "_watching_writer", sharing._WatchingWriter())
    for memory in ("_watching_taken", "_sent_revisions", "_synced_at", "_synced_saved",
                   "_routine_said"):  # fmt: skip
        monkeypatch.setattr(sharing, memory, {})
    monkeypatch.setattr(sharing, "_film_titles", {})
    monkeypatch.setattr(sharing, "_places", None)
    monkeypatch.setattr(config, "_removed", set())


@pytest.fixture(autouse=True)
def nobodys_a_child(monkeypatch: pytest.MonkeyPatch) -> None:
    """Each test starts as a grown-up's profile: one that marks the engine as a child's
    (`kids.set`) doesn't leave the next test without its adults-only add-ons."""
    from musicorg import addons

    monkeypatch.setattr(addons, "_for_child", False)


@pytest.fixture(autouse=True)
def no_time_machine_probe(monkeypatch: pytest.MonkeyPatch) -> None:
    """Tests never run `tmutil`. The Time Machine warning tests supply its output."""
    monkeypatch.setattr(library, "_tmutil_destinationinfo", lambda: None)


@dataclass
class FakeTrash:
    """Stands in for the system Trash: files are moved into `folder`."""

    folder: Path
    sent: list[Path] = field(default_factory=list)


@pytest.fixture(autouse=True)
def fake_trash(
    request: pytest.FixtureRequest,
    tmp_path_factory: pytest.TempPathFactory,
    monkeypatch: pytest.MonkeyPatch,
) -> FakeTrash:
    """Tests never touch the real Trash, except the one marked `integration`."""
    trash = FakeTrash(tmp_path_factory.mktemp("fake-trash"))
    if request.node.get_closest_marker("integration"):
        return trash

    def send(path: Path) -> None:
        os.replace(path, trash.folder / f"{len(trash.sent)}-{path.name}")
        trash.sent.append(path)

    monkeypatch.setattr(fileops, "_send_to_trash", send)
    return trash


@pytest.fixture(autouse=True)
def fresh_cover_memory(monkeypatch: pytest.MonkeyPatch) -> None:
    """artwork remembers covers for the length of a run; each test starts empty."""
    monkeypatch.setattr(artwork, "_MEMORY", artwork._Memory())


@pytest.fixture(autouse=True)
def nothing_refused(monkeypatch: pytest.MonkeyPatch) -> None:
    """youtube remembers a refused look-up for ten minutes; no test hears of another's."""
    monkeypatch.setattr(youtube, "_refused_at", None)


@pytest.fixture(autouse=True)
def no_keep_awake(monkeypatch: pytest.MonkeyPatch) -> None:
    """Tests never start caffeinate or change Windows' power state; test_tools.py tests
    `keep_awake` itself with those stubbed."""
    monkeypatch.setattr(tools, "keep_awake", contextlib.nullcontext)


@pytest.fixture(autouse=True)
def no_disk_waits(monkeypatch: pytest.MonkeyPatch) -> None:
    """Flushing to the disk itself takes up to a quarter of a second on a spinning disk,
    like the owner's iMac's, and a test can't tell the difference. So here fsync only
    checks that its file is open, and F_FULLFSYNC is skipped. test_fileops.py checks that
    the engine does use F_FULLFSYNC on macOS, and in what order it flushes."""
    monkeypatch.setattr(os, "fsync", os.fstat)
    monkeypatch.setattr(fileops, "_FULL_FSYNC", False)
    monkeypatch.setattr(state, "_sync", os.fstat)


@pytest.fixture
def lib(tmp_path: Path) -> Iterator[library.Library]:
    """A new library, open for writing."""
    root = tmp_path / "Library"
    library.init(root)
    opened = library.open(root, write=True, command="pytest")
    yield opened
    opened.close()


def require_tool(name: str) -> Path:
    """The real tool's path, or skip (fail when MUSICORG_REQUIRE_TOOLS=1)."""
    info = tools.find(name)
    if info.ok and info.path is not None:
        return info.path
    message = f"{name} is needed for this test. {tools.missing_message(info)}"
    if REQUIRE_TOOLS:
        pytest.fail(message)
    pytest.skip(message)


# ---- fake tools ------------------------------------------------------------------------

FakeTool = Callable[..., Path]


@pytest.fixture
def fake_tool() -> FakeTool:
    """Make a tiny program that prints `output` and exits with `exit_code`.

    A shell script on macOS and Linux, a .cmd file on Windows.
    """

    def make(folder: Path, name: str, output: str, exit_code: int = 0) -> Path:
        folder.mkdir(parents=True, exist_ok=True)
        if os.name == "nt":
            path = folder / f"{name}.cmd"
            path.write_text(f"@echo off\r\necho {output}\r\nexit /b {exit_code}\r\n")
        else:
            path = folder / name
            path.write_text(f"#!/bin/sh\necho '{output}'\nexit {exit_code}\n")
            path.chmod(0o755)
        return path

    return make


@pytest.fixture
def isolated_path(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> Callable[..., None]:
    """Make the tool search see only the given folders, never the real tools."""

    def use(path_dirs: list[Path], fallback: list[Path] | None = None) -> None:
        monkeypatch.setenv("PATH", os.pathsep.join(str(p) for p in path_dirs))
        monkeypatch.setattr(tools, "fallback_dirs", lambda platform=None: list(fallback or []))

    return use


FFMPEG_VERSION_OUTPUT = "ffmpeg version 7.1.1 Copyright 2000-2025 the FFmpeg developers"
FFPROBE_VERSION_OUTPUT = "ffprobe version 7.1.1 Copyright 2000-2025 the FFmpeg developers"
FPCALC_VERSION_OUTPUT = "fpcalc version 1.6.1"
DENO_VERSION_OUTPUT = "deno 2.3.1 stable release"


@pytest.fixture
def all_fake_tools(fake_tool: FakeTool, isolated_path: Callable[..., None], tmp_path: Path) -> Path:
    """All four tools present and working, as fakes on an isolated PATH."""
    folder = tmp_path / "fake-bin"
    fake_tool(folder, "ffmpeg", FFMPEG_VERSION_OUTPUT)
    fake_tool(folder, "ffprobe", FFPROBE_VERSION_OUTPUT)
    fake_tool(folder, "fpcalc", FPCALC_VERSION_OUTPUT)
    fake_tool(folder, "deno", DENO_VERSION_OUTPUT)
    isolated_path([folder])
    return folder


# ---- generated audio -------------------------------------------------------------------

SAMPLE_RATE = 44100
MELODY_SECONDS = 20
NOTE_SECONDS = 0.5
SILENCE_SECONDS = 2
# Melody A and B use different pitch classes, so neither is an octave shift of the other.
MELODY_A_PITCH_CLASSES = (0, 2, 4, 7, 9)  # C D E G A
MELODY_B_PITCH_CLASSES = (1, 3, 6, 8, 10)  # C# D# F# G# A#


@dataclass(frozen=True)
class AudioFixtures:
    melody_a_m4a: Path
    melody_a_mp3: Path
    melody_b_m4a: Path
    noise_m4a: Path
    noise_silence_m4a: Path  # the same noise with 2 s of silence in front


def melody_frequencies(pitch_classes: tuple[int, ...]) -> list[float]:
    """A fixed 40-note sequence over two octaves, one note per 0.5 s."""
    notes = int(MELODY_SECONDS / NOTE_SECONDS)
    freqs = []
    for i in range(notes):
        pitch_class = pitch_classes[(i * 3 + i // 5) % len(pitch_classes)]
        octave = 4 + (i * 7 // 5) % 2
        midi = 12 * (octave + 1) + pitch_class
        freqs.append(440.0 * 2 ** ((midi - 69) / 12))
    return freqs


def melody_filter(pitch_classes: tuple[int, ...], seconds: float = MELODY_SECONDS) -> str:
    """An aevalsrc source whose frequency changes every 0.5 s (piecewise on floor(2t))."""
    steps = 1 / NOTE_SECONDS
    freq = "+".join(
        f"{f:.3f}*eq(floor(t*{steps:g}),{i})"
        for i, f in enumerate(melody_frequencies(pitch_classes))
    )
    return f"aevalsrc=exprs='0.5*sin(2*PI*t*({freq}))':sample_rate={SAMPLE_RATE}:duration={seconds}"


def _ffmpeg(ffmpeg: Path, *args: str) -> None:
    result = subprocess.run(
        [str(ffmpeg), "-hide_banner", "-loglevel", "error", "-nostdin", *args],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise RuntimeError(f"ffmpeg failed making a test fixture:\n{result.stderr}")


AAC = ("-c:a", "aac", "-b:a", "128k")
MP3 = ("-c:a", "libmp3lame", "-b:a", "192k")


@pytest.fixture(scope="session")
def ffmpeg_path() -> Path:
    return require_tool("ffmpeg")


@pytest.fixture(scope="session")
def ffprobe_path() -> Path:
    return require_tool("ffprobe")


@pytest.fixture(scope="session")
def audio(ffmpeg_path: Path, tmp_path_factory: pytest.TempPathFactory) -> AudioFixtures:
    folder = tmp_path_factory.mktemp("audio")
    fx = AudioFixtures(
        melody_a_m4a=folder / "melody_a.m4a",
        melody_a_mp3=folder / "melody_a.mp3",
        melody_b_m4a=folder / "melody_b.m4a",
        noise_m4a=folder / "noise.m4a",
        noise_silence_m4a=folder / "noise_silence.m4a",
    )
    melody_a = melody_filter(MELODY_A_PITCH_CLASSES)
    _ffmpeg(ffmpeg_path, "-f", "lavfi", "-i", melody_a, *AAC, str(fx.melody_a_m4a))
    _ffmpeg(ffmpeg_path, "-f", "lavfi", "-i", melody_a, *MP3, str(fx.melody_a_mp3))
    _ffmpeg(
        ffmpeg_path,
        "-f",
        "lavfi",
        "-i",
        melody_filter(MELODY_B_PITCH_CLASSES),
        *AAC,
        str(fx.melody_b_m4a),
    )
    _ffmpeg(
        ffmpeg_path,
        "-f",
        "lavfi",
        "-i",
        f"anoisesrc=color=pink:seed=42:sample_rate={SAMPLE_RATE}"
        f":amplitude=0.5:duration={MELODY_SECONDS}",
        *AAC,
        str(fx.noise_m4a),
    )
    # Concatenate the existing noise file, rather than generating new noise.
    _ffmpeg(
        ffmpeg_path,
        "-f",
        "lavfi",
        "-t",
        str(SILENCE_SECONDS),
        "-i",
        f"anullsrc=channel_layout=mono:sample_rate={SAMPLE_RATE}",
        "-i",
        str(fx.noise_m4a),
        "-filter_complex",
        "[0:a][1:a]concat=n=2:v=0:a=1[out]",
        "-map",
        "[out]",
        *AAC,
        str(fx.noise_silence_m4a),
    )
    return fx


SAMPLE_SECONDS = 3
# Every kind of file the engine meets. The last three are indexed but not adopted.
SAMPLE_ENCODINGS: dict[str, tuple[str, ...]] = {
    "m4a": AAC,
    "mp3": MP3,
    "flac": ("-c:a", "flac"),
    "opus": ("-c:a", "libopus", "-b:a", "96k"),
    "ogg": (),  # see _vorbis()
    "webm": ("-c:a", "libopus", "-b:a", "96k"),
    "wav": ("-c:a", "pcm_s16le"),
    "aac": ("-c:a", "aac", "-b:a", "128k", "-f", "adts"),
}


@pytest.fixture(scope="session")
def samples(ffmpeg_path: Path, tmp_path_factory: pytest.TempPathFactory) -> dict[str, Path]:
    """3 seconds of melody A as `sample.<ext>` for each of SAMPLE_ENCODINGS, plus
    `bare.mp3` with no ID3 tags at all. Copy one before changing it."""
    folder = tmp_path_factory.mktemp("samples")
    melody = melody_filter(MELODY_A_PITCH_CLASSES, seconds=SAMPLE_SECONDS)
    files = {}
    for ext, encoding in SAMPLE_ENCODINGS.items():
        files[ext] = folder / f"sample.{ext}"
        encoding = encoding or _vorbis(ffmpeg_path)
        _ffmpeg(ffmpeg_path, "-f", "lavfi", "-i", melody, *encoding, str(files[ext]))
    files["bare.mp3"] = folder / "bare.mp3"
    _ffmpeg(
        ffmpeg_path,
        "-f",
        "lavfi",
        "-i",
        melody,
        *MP3,
        "-id3v2_version",
        "0",
        "-write_id3v1",
        "0",
        str(files["bare.mp3"]),
    )
    return files


def _vorbis(ffmpeg: Path) -> tuple[str, ...]:
    """Ogg Vorbis: libvorbis when this ffmpeg has it, else ffmpeg's own encoder, which is
    marked experimental and only does stereo (Homebrew's ffmpeg has no libvorbis). Stereo
    either way, so the sample is the same kind of file everywhere."""
    encoders = subprocess.run(
        [str(ffmpeg), "-hide_banner", "-encoders"], capture_output=True, text=True
    ).stdout
    if re.search(r"\slibvorbis\s", encoders):
        return ("-c:a", "libvorbis", "-q:a", "4", "-ac", "2")
    return ("-c:a", "vorbis", "-strict", "experimental", "-ac", "2")


@pytest.fixture(scope="session")
def video_mp4(
    audio: AudioFixtures, ffmpeg_path: Path, tmp_path_factory: pytest.TempPathFactory
) -> Path:
    """A saved video's stand-in: melody A's sound, as delivered, under a small H.264
    test picture (240 lines), in one MP4."""
    path = tmp_path_factory.mktemp("video") / "melody_a.mp4"
    _ffmpeg(
        ffmpeg_path,
        "-f", "lavfi", "-i", f"testsrc=size=320x240:rate=12:duration={MELODY_SECONDS}",
        "-i", str(audio.melody_a_m4a),
        "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
        "-c:a", "copy", "-shortest", str(path),
    )  # fmt: skip
    return path
