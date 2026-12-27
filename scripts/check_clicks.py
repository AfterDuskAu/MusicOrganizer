"""Does what the owner does by hand still happen? Run before every new Mac app.

Usage (from the repo root, on the Mac, with the engine's virtual environment):

    .venv/bin/python scripts/check_clicks.py [<built program>] [--engine <engine folder>]

<built program> is the app's program (default: app/.build/debug/MusicOrganizer, which
`swift build` in app/ makes). About a minute and a half.

It makes a small library of test tones in a temporary folder, opens the app on it unseen
(no Dock icon, no window on the screen, its own settings, nothing from the internet) and
does the everyday things by made-up drags and clicks (`MUSICORG_BENCH`, see `Bench`):
moving a download into the library, playlists, hearts, a new order, Delete and its Undo.
After each it reads the library's own records and files: what the screen says doesn't count.

Why it's here (2026-12-27): dragging a download onto Songs had done nothing, and said
nothing, for eleven weeks. Every test passed, since none of them opened the app.

The drags go by spots of a window of one size. If the sidebar's rows change, a check fails
with "nothing there takes a drop": take the spots again from a picture (`SPOTS`).
"""

from __future__ import annotations

import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

from musicorg import fileops, library, scan, tags, tools
from musicorg.index import open_for_rebuild

REPO = Path(__file__).resolve().parent.parent
NAME = "BearClicks"  # the unseen copy's own name, so its settings are never the owner's
SIZE = "1180x1150"
# Points from the window's top left at that size.
SPOTS = {
    "a download": "700x215",
    "Songs": "100x84",
    "Favourites": "100x168",
    "Test": "100x313",
    "Second": "100x341",
    "Music Videos": "100x540",
    "Downloads": "100x880",
}
MINE = "t_mine"
DOWNLOADS = {"t_b": "B Song", "t_c": "C Song", "t_d": "D Song"}

# What the unseen copy writes when a click or a drag had nothing to act on (`Bench`).
NOTHING_THERE = (
    "nothing there takes a drop",
    "nothing is held",
    "letgo: refused",
    "nothing is asked",
    "], no ",  # the question that's up has no such button
    "isn't there",
    "is greyed out",
    "nothing in the log",
)

Records = dict[str, Any]
# What it does, its steps, and what must be so afterwards (given the records before and after).
Check = tuple[str, str, Callable[[Records, Records], bool]]


def make_library(base: Path) -> Path:
    """Four short tones: one song of the owner's own, three downloads, two empty playlists."""
    root = base / "lib"
    library.init(root, remember=False)
    tone = base / "tone.m4a"
    subprocess.run(
        [str(tools.require("ffmpeg")), "-v", "error", "-nostdin", "-y", "-f", "lavfi",
         "-i", "sine=frequency=440:duration=8", "-c:a", "aac", "-b:a", "128k", str(tone)],
        check=True,
    )  # fmt: skip
    songs = {MINE: "A Song", **DOWNLOADS}
    with library.open(root, write=True, command="check_clicks") as lib:
        with fileops.batch(lib, "demo") as b:
            for number, (song, title) in enumerate(songs.items(), 1):
                landed = fileops.copy_in(b, tone, f"Band/Album (2026)/0{number} {title}.m4a")
                mine = song == MINE
                fileops.write_tags(
                    b,
                    landed,
                    tags.TrackTags(
                        title=title,
                        artist="Band",
                        album="Album",
                        track=number,
                        schema=tags.SCHEMA_VERSION,
                        musicorg_id=song,
                        source="rip_copy" if mine else "youtube_music",
                        source_id=None if mine else f"checkclicks{number}",
                    ),
                )
        with open_for_rebuild(lib.paths) as index:
            scan.rebuild(lib, index)
    state = root / ".musicorg" / "state.json"
    kept = json.loads(state.read_text())
    kept.setdefault("listening", {})["playlists"] = [
        {"id": f"pl_{n}", "name": name, "created_at": "2026-12-27T00:00:00Z", "track_ids": []}
        for n, name in enumerate(("Test", "Second"), 1)
    ]
    state.write_text(json.dumps(kept))
    return root


def records(root: Path) -> Records:
    kept = json.loads((root / ".musicorg" / "state.json").read_text()).get("listening") or {}
    lists = {p["name"]: list(p["track_ids"]) for p in kept.get("playlists") or []}
    return {
        "moved": set(kept.get("library") or {}),
        "hearts": set(kept.get("favourites") or {}),
        "Test": lists.get("Test"),
        "Second": lists.get("Second"),
        "files": {p.name for p in (root / "Music").rglob("*.m4a")},
        "set aside": {p.name for p in (root / "_Replaced").rglob("*.m4a")},
    }


def seen(
    root: Path, before: Records, right: Callable[[Records, Records], bool]
) -> tuple[Records, bool]:
    """The records once they're right, looked at for up to ten seconds; never at the first moment,
    so that something that shouldn't have happened has the time to."""
    late = time.monotonic() + 10
    while True:
        time.sleep(0.6)
        now = records(root)
        try:
            good = right(before, now)
        except (IndexError, ValueError):  # an earlier one failed, and there's nothing to go by
            good = False
        if good or time.monotonic() > late:
            return now, good


def drag(onto: str, *, rows: str | None = None) -> str:
    """A line of the Downloads page, or these rows of a song list, let go of on a sidebar row."""
    taken = f"dragover={rows}" if rows else f"pull={SPOTS['a download']}"
    return f"{taken}@{SPOTS[onto]}/1,letgo/1"


def checks() -> list[Check]:
    def one_more(name: str) -> Callable[[Records, Records], bool]:
        return lambda was, now: len(now[name]) == len(was[name]) + 1

    return [
        ("A download dragged onto Songs moves there", drag("Songs"), one_more("moved")),
        ("A download dragged onto a playlist is put in it", drag("Test"), one_more("Test")),
        (
            "A download dragged onto Favourites gets a heart and moves in",
            drag("Favourites"),
            lambda was, now: (
                one_more("hearts")(was, now)
                and one_more("moved")(was, now)
                and now["hearts"] <= now["moved"]
            ),
        ),
        (
            "A song dragged onto Music Videos stays where it is, and that's said",
            drag("Music Videos") + ",answer=OK/1",
            lambda was, now: now == was,
        ),
        (
            "Add to Favourites in a song's menu",
            "go=songs/1,sort=title/1,menu=0|Add to Favourites/0.2",
            lambda was, now: now["hearts"] == was["hearts"] | {MINE},
        ),
        (
            "The owner's own song and a download dragged onto a playlist together",
            drag("Second", rows="0+1"),
            lambda was, now: now["Second"] == [MINE, min(now["moved"])],
        ),
        (
            "Add to Playlist in a song's menu",
            "menu=2|Add to Playlist > Second/0.2",
            lambda was, now: now["Second"] == [MINE, *sorted(now["moved"])],
        ),
        (
            "Two songs dragged from Songs onto Favourites",
            drag("Favourites", rows="1+2"),
            lambda was, now: now["hearts"] == now["moved"] | {MINE},
        ),
        (
            "A song dragged back onto Downloads leaves Songs",
            drag("Downloads", rows="2"),
            lambda was, now: now["moved"] == {min(was["moved"])},
        ),
        (
            "A playlist's songs put in another order",
            "go=playlist:pl_2/1,move=1@0/0.2",
            lambda was, now: now["Second"] == [was["Second"][n] for n in (1, 0, 2)],
        ),
        (
            "Remove from This Playlist",
            "menu=0|Remove from This Playlist/0.2",
            lambda was, now: now["Second"] == was["Second"][1:],
        ),
        (
            "A heart clicked off",
            "heart=0/0.2",
            lambda was, now: now["hearts"] == was["hearts"] - {MINE},
        ),
        (
            "Delete from Library takes a download out and keeps its file",
            "go=songs/1,sort=title/1,menu=1|Delete from Library…/1,answer=Delete from Library/0.2",
            lambda was, now: (
                len(now["files"]) == 3 and now["set aside"] == was["files"] - now["files"]
            ),
        ),
        (
            "Undo puts it back",
            "go=settings/1,settings=deleted/1.5,putback/0.2",
            lambda was, now: (
                now["files"] == was["files"] | was["set aside"] and not now["set aside"]
            ),
        ),
    ]


def settings(root: Path) -> dict[str, Any]:
    """The unseen copy's settings: one profile, whose library is the made-up one."""
    profile = {"id": "a", "name": "A", "libraryRoot": str(root), "isNew": False,
               "isChild": False, "allowsExplicit": False}  # fmt: skip
    return {
        "profiles": json.dumps({"profiles": [profile], "currentId": "a"}).encode(),
        "keepDownloadsSeparate": True,
        "downloadsVideosFirst": True,
        "shareWithDevices": False,
    }


def run(program: Path, engine: Path, base: Path) -> int:
    root = make_library(base)
    app = base / NAME
    shutil.copy2(program, app)
    for folder in ("home", "engine", "replay", "pictures"):
        (base / folder).mkdir()
    start = base / "engine.sh"
    start.write_text(
        "#!/bin/sh\n"
        f'export PYTHONPATH="{engine}"\n'
        f'exec "{sys.executable}" -c \'import sys; from musicorg.cli import main; '
        'sys.argv[0] = "musicorg"; sys.exit(main())\' "$@"\n'
    )
    start.chmod(0o755)
    wanted = base / "settings.plist"
    wanted.write_bytes(plistlib.dumps(settings(root)))
    subprocess.run(["defaults", "delete", NAME], capture_output=True, check=False)
    subprocess.run(["defaults", "import", NAME, str(wanted)], check=True)

    todo = checks()
    # After each the app waits for word that it was seen in the records (`until=`), so a busy disk
    # is waited for, and then a moment for the page to show it.
    go = base / "go"
    go.mkdir()
    steps = (
        "wait/3,size="
        + SIZE
        + "/1,"
        + ",".join(f"{did},until={n}/0.7" for n, (_, did, _) in enumerate(todo))
    )
    env = {
        **os.environ,
        "HOME": str(base / "home"),
        "CFFIXED_USER_HOME": str(base / "home"),
        "MUSICORG_HOME": str(base / "engine"),
        "MUSICORG_ENGINE": str(start),
        "MUSICORG_REPLAY_DIR": str(base / "replay"),  # nothing from the internet
        "MUSICORG_SNAPSHOT": str(base / "pictures"),  # unseen
        "MUSICORG_SNAPSHOT_QUIET": "1",
        "MUSICORG_BENCH": steps,
        "MUSICORG_BENCH_GO": str(go),
    }
    out = subprocess.Popen(
        [str(app), "-lastSection", "downloads"], env=env, text=True, errors="replace",
        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
    )  # fmt: skip
    failed, before, said = 0, records(root), []
    names = [[step.split("/")[0] for step in did.split(",")] for _, did, _ in todo]
    place = 0
    # An app whose engine or library doesn't open says nothing more: it isn't waited for forever.
    stop = threading.Timer(300, out.kill)
    stop.start()
    try:
        assert out.stderr is not None
        left = list(names[0])
        for line in out.stderr:
            if not line.startswith("BENCH "):
                continue
            said.append(line.strip())
            if not line.startswith(f"BENCH {left[0]} ") or " ms, longest " not in line:
                continue
            left.pop(0)
            if left:
                continue
            what, _, right = todo[place]
            now, good = seen(root, before, right)
            good = good and not any(words in line for line in said for words in NOTHING_THERE)
            print(f"{'yes' if good else 'NO '}  {what}", flush=True)
            if not good:
                failed += 1
                print(f"       before: {before}\n       after:  {now}")
                print("       the app: " + "\n                ".join(said[-8:]))
            (go / str(place)).touch()
            before, said, place = now, [], place + 1
            if place == len(todo):
                break
            left = list(names[place])
    finally:
        stop.cancel()
        out.terminate()
        try:
            out.wait(10)
        except subprocess.TimeoutExpired:
            out.kill()
        subprocess.run(["defaults", "delete", NAME], capture_output=True, check=False)
    for what, _, _ in todo[place:]:
        failed += 1
        print(f"NO   {what}: the app never got to it")
    print(
        f"{len(todo) - failed} of {len(todo)} everyday things happened."
        + ("" if not failed else " Don't put this app on the Mac.")
    )
    return 1 if failed else 0


def main(argv: list[str]) -> int:
    engine, asked = REPO / "engine", argv
    if "--engine" in argv:
        at = argv.index("--engine")
        engine = Path(argv[at + 1]).resolve()
        argv = argv[:at] + argv[at + 2 :]
    program = Path(argv[0]) if argv else REPO / "app/.build/debug/MusicOrganizer"
    if sys.platform != "darwin" or not program.is_file():
        print(f"There's no built app at {program}: run `swift build` in app/ first.")
        return 2
    if os.environ.get("PYTHONPATH") != str(
        engine
    ):  # the library is made by the engine that's tried
        env = {**os.environ, "PYTHONPATH": str(engine)}
        os.execve(sys.executable, [sys.executable, __file__, *asked], env)
    # In /tmp by its real name: the app takes only a folder for temporary files as a scratch one.
    base = Path(tempfile.mkdtemp(prefix="bear-clicks-", dir="/private/tmp"))
    try:
        return run(program.resolve(), engine, base)
    finally:
        shutil.rmtree(base, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
