"""The Mac's Music app, for reading its playlists (imports, 2026-12-23). Never its audio.

The owner, 2026-12-23: "import music from imusic", and asked which ways in, chose every
one, this among them: Import Playlists lists the playlists in the Music app on this Mac,
and reads the one chosen. That's every playlist the owner made there, a smart one too,
and the Apple Music playlists they added to their library (with Sync Library on, the
ones made on their iPhone as well). Apple's own way in for an app (MusicKit) needs a
paid developer membership; this needs none.

**How:** the Music app is asked through macOS's own scripting (Apple events), by
`/usr/bin/osascript` running a short script in JavaScript (`LIST_SCRIPT`,
`READ_SCRIPT`). It only reads: names, artists, albums, lengths. Nothing is played,
changed or written, and nothing leaves this computer.

- **macOS asks first.** The first time, macOS asks whether Bear Media may control the
  Music app (System Settings → Privacy & Security → Automation). A no is said in plain
  words, with where to change it. The question is put by the app, which the engine runs
  under: its Info.plist says why it asks (`NSAppleEventsUsageDescription`).
- **The Music app opens** if it isn't open: it has to be, to be asked anything.
- **Only on a Mac**: anywhere else this says so.

Each playlist is named by the Music app's own id for it (its "persistent ID", sixteen
hexadecimal digits), which stays the same when it's renamed. A folder of playlists, the
Genius lists and the library itself aren't offered. Of a playlist's tracks, only songs
and music videos are read (the Music app keeps no podcasts or films now, but an
audiobook or a voice memo can be in a playlist).

In replay mode (`MUSICORG_REPLAY_DIR`, every test) the Music app is never asked: `_run`
refuses.
"""

from __future__ import annotations

import json
import logging
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

from musicorg.errors import ReplayMissError, UserError

log = logging.getLogger(__name__)

OSASCRIPT = Path("/usr/bin/osascript")
TIMEOUT_S = 180  # a playlist of thousands of songs on a busy Mac; the Music app may be opening
MAX_TRACKS = 3000  # read from one playlist, as from every other place
PLAYLIST_ID = re.compile(r"[0-9A-F]{16}")
SONG_KINDS = frozenset({"song", "music video", "unknown", ""})
REPLAY_ENV = "MUSICORG_REPLAY_DIR"

# Every playlist the owner can choose from: those they made (smart ones too) and the
# Apple Music playlists they added. Each property is asked of all of them at once, which
# is one question to the Music app instead of one a playlist; only the counts go one by
# one. A Music app without one of the two kinds (an old one) just has none of it.
LIST_SCRIPT = """
function run(argv) {
  const music = Application('Music');
  const found = [];
  for (const kind of ['userPlaylists', 'subscriptionPlaylists']) {
    let lists;
    try { lists = music[kind]; lists.length; } catch (e) { continue; }
    const names = lists.name(), ids = lists.persistentID();
    let special = [];
    try { special = lists.specialKind(); } catch (e) {}
    for (let i = 0; i < names.length; i++) {
      const what = String(special[i] || 'none');
      if (what !== 'none') continue;  // a folder, Genius, the library's own lists
      let count = null;
      try { count = lists[i].tracks.length; } catch (e) {}
      found.push({id: ids[i], name: names[i], total: count});
    }
  }
  return JSON.stringify(found);
}
"""

# One playlist's songs, by its persistent ID (the script's one argument). Each property
# is asked of every track at once.
READ_SCRIPT = """
function run(argv) {
  const music = Application('Music');
  const matching = music.playlists.whose({persistentID: argv[0]});
  if (matching.length === 0) return JSON.stringify({missing: true});
  const list = matching[0];
  const tracks = list.tracks;
  const empty = tracks.length === 0;
  const kinds = empty ? [] : tracks.mediaKind();
  return JSON.stringify({
    name: list.name(),
    titles: empty ? [] : tracks.name(),
    artists: empty ? [] : tracks.artist(),
    albums: empty ? [] : tracks.album(),
    seconds: empty ? [] : tracks.duration(),
    kinds: kinds.map(String),
  });
}
"""


class MusicAppError(UserError):
    """The Music app couldn't be asked, or said no. The message is for the owner."""


# ---- the only place the Music app is asked -----------------------------------------------


def _run(script: str, *args: str) -> str:
    """Run a script in JavaScript with osascript, and give what it printed."""
    if os.environ.get(REPLAY_ENV):
        raise ReplayMissError(
            "Replay mode: the Music app is never asked. Stand in for musicapp._run."
        )
    if sys.platform != "darwin" or not OSASCRIPT.is_file():
        raise MusicAppError("The Music app is only on a Mac.")
    try:
        done = subprocess.run(
            [str(OSASCRIPT), "-l", "JavaScript", "-e", script, *args],
            capture_output=True,
            text=True,
            timeout=TIMEOUT_S,
            check=False,
        )
    except subprocess.TimeoutExpired:
        raise MusicAppError(
            "The Music app took too long to answer. Is it showing a question of its own? "
            "Try again once it's open."
        ) from None
    except OSError:
        raise MusicAppError("macOS's scripting (osascript) couldn't be started.") from None
    if done.returncode != 0:
        raise _problem(done.stderr)
    return done.stdout


def _problem(said: str) -> MusicAppError:
    """The owner's words for what osascript said went wrong."""
    log.info("The Music app couldn't be read: %s", " ".join(said.split())[:300])
    if "-1743" in said or "not authorized" in said.lower() or "not allowed" in said.lower():
        return MusicAppError(
            "Bear Media isn't allowed to read the Music app. In System Settings → Privacy & "
            "Security → Automation, turn on Music under Bear Media, then try again."
        )
    if "-2700" in said or "-10814" in said or "can't get application" in said.lower():
        return MusicAppError("The Music app isn't on this Mac.")
    if "-600" in said or "-609" in said:
        return MusicAppError("The Music app closed before it answered. Open it and try again.")
    return MusicAppError("The Music app couldn't be read just now. Open it and try again.")


def _json(text: str) -> Any:
    try:
        return json.loads(text)
    except ValueError:
        raise MusicAppError("The Music app's answer couldn't be read.") from None


# ---- what's there, and one of them -------------------------------------------------------


def playlists() -> list[dict[str, Any]]:
    """The Music app's playlists to choose from: `[{id, name, total}]` in its own order,
    `total` how many tracks (None if it wouldn't say)."""
    found = _json(_run(LIST_SCRIPT))
    if not isinstance(found, list):
        raise MusicAppError("The Music app's answer couldn't be read.")
    lists = []
    for raw in found:
        if not isinstance(raw, dict):
            continue
        number, name, total = raw.get("id"), raw.get("name"), raw.get("total")
        if not isinstance(number, str) or not PLAYLIST_ID.fullmatch(number.upper()):
            continue
        named = " ".join(name.split()) if isinstance(name, str) else ""
        counted = isinstance(total, int) and not isinstance(total, bool)
        lists.append({"id": number.upper(), "name": named or "Playlist",
                      "total": total if counted else None})  # fmt: skip
    return lists


def playlist(playlist_id: str) -> dict[str, Any]:
    """One of the Music app's playlists as an import: `{name, tracks, more}`, each track
    a title, its artists, its album and length."""
    wanted = playlist_id.strip().upper()
    if not PLAYLIST_ID.fullmatch(wanted):
        raise MusicAppError("Choose one of the Music app's playlists first.")
    found = _json(_run(READ_SCRIPT, wanted))
    if not isinstance(found, dict):
        raise MusicAppError("The Music app's answer couldn't be read.")
    if found.get("missing"):
        raise MusicAppError(
            "The Music app has no such playlist any more. Ask it for its playlists again."
        )
    columns = [found.get(key) for key in ("titles", "artists", "albums", "seconds", "kinds")]
    if not all(isinstance(column, list) for column in columns):
        raise MusicAppError("The Music app's answer couldn't be read.")
    titles, artists, albums, seconds, kinds = columns
    tracks = []
    for at, title in enumerate(titles):
        kind = kinds[at] if at < len(kinds) else ""
        if not isinstance(title, str) or not title.strip() or str(kind).lower() not in SONG_KINDS:
            continue
        artist = artists[at] if at < len(artists) and isinstance(artists[at], str) else ""
        album = albums[at] if at < len(albums) and isinstance(albums[at], str) else ""
        length = seconds[at] if at < len(seconds) else None
        tracks.append({
            "title": " ".join(title.split()),
            "artists": [artist.strip()] if artist.strip() else [],
            "album": album.strip() or None,
            "duration_s": round(length)
            if isinstance(length, int | float) and not isinstance(length, bool) and length > 0
            else None,
            "is_explicit": None,  # the Music app doesn't say, to a script
        })  # fmt: skip
    name = found.get("name")
    return {
        "name": " ".join(name.split()) if isinstance(name, str) and name.strip() else "Playlist",
        "tracks": tracks[:MAX_TRACKS],
        "more": len(tracks) > MAX_TRACKS,
    }
