"""Playlists brought in from elsewhere (v0.3, started 2026-10-02 at the owner's request).

A playlist is read from where it lives, each of its songs is found on YouTube Music,
and the app then asks for the ones the owner doesn't have through the usual download
plan and queue (`plan.create` kind `download`, with `playlist_id`: each song joins the
owner's playlist of the same name as it arrives). Nothing here downloads anything or
changes the library.

Sources (docs/ENGINE_API.md → "Import source"):

- `youtube`: a YouTube or YouTube Music playlist, by its link. No sign-in: the playlist
  has to be public or unlisted. Its entries already are YouTube tracks, so a song
  (official audio) needs no search; a music video or someone's upload is searched for,
  to get the song itself.

- `spotify`: one of the owner's own Spotify playlists, or their Liked Songs, read
  through `musicorg.spotify` once they've signed in. Its songs arrive as a title,
  artists and a length, and are searched for.

- `deezer`: a public Deezer playlist or album, by its link (`musicorg.deezer`). No
  sign-in. Its songs arrive as a title, the main artist and a length, and are searched
  for.

- `lastfm`: the owner's Loved Tracks or most played on Last.fm (`musicorg.lastfm`),
  once their username and API key are saved. A title and an artist, searched for.

- `file`: a playlist saved as a file (`musicorg.playlistfile`): the way in for Amazon
  Music, which can only be exported through a service such as TuneMyMusic. A CSV, a
  text file of "Artist - Title" lines, or an M3U playlist, opened read-only. Since
  2026-12-23 also what the Mac's Music app exports (a playlist, or the whole library as
  XML), and Spotify's own "Download your data" (its zip, or a file from it).

Since 2026-12-23 (the owner: "finish working on the music conversion from spotify and
the rest ... or even import music from imusic", choosing every way in offered):

- `apple_music`: a public Apple Music playlist or album, by its link
  (`musicorg.applemusic`). No sign-in. A title, the artist, the album and a length,
  searched for.

- `music_app`: one of the playlists in the Music app on this Mac (`musicorg.musicapp`),
  read through macOS's scripting once macOS has let Bear Media. Searched for.

- `soundcloud`: a SoundCloud playlist, album or EP by its link (`youtube`, the one
  gate). Each track carries its SoundCloud track. A track found certainly on YouTube
  Music comes from there, as every download does; otherwise the SoundCloud track itself
  is `found`, unless SoundCloud only plays it locked (then it's only looked for).

- `youtube` with the owner's sign-in: their own playlists and Liked Music, read with the
  YouTube sign-in set up for 256 kbps (Settings → Downloads). A private playlist's link
  is read this way too when it's set up. Each video is looked for, as Spotify's are.

How a song is found: `match.match_item`, the rule the owner's rips are matched by. Only
its confident answer (the same artist, title and version, official audio, the length
within 2 seconds) is `found`; a likely one is `unsure` and is only downloaded if the
owner ticks it. A music video's length says nothing about the song's, so for one of
those the same artist, title and version is enough. The same goes for a song whose
playlist gives no length at all (a text file, a table with no length column, Last.fm):
there's nothing to compare, and without this every such song would be `unsure`.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import replace
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs

from musicorg import (
    applemusic,
    config,
    deezer,
    discover,
    lastfm,
    match,
    musicapp,
    pipeline,
    playlistfile,
    queue,
    scan,
    spotify,
    state,
    youtube,
)
from musicorg.errors import OfflineError, SignInError, UserError, YouTubeError, YouTubePausedError
from musicorg.index import Index
from musicorg.library import Library
from musicorg.normalize import parse_tags
from musicorg.outside import split_url
from musicorg.tags import TrackTags
from musicorg.youtube import Candidate

SOURCES = (
    "youtube",
    "spotify",
    "deezer",
    "lastfm",
    "file",
    "apple_music",
    "music_app",
    "soundcloud",
)
# Where `import.playlists` can list the owner's playlists to choose from.
LISTED_SOURCES = ("spotify", "music_app", "youtube")
STATES = ("owned", "queued", "found", "unsure", "not_found")
FIND_AT_ONCE = 100  # songs in one `find()`: each may cost a search or two
MUSIC_VIDEO = "MUSIC_VIDEO_TYPE_OMV"
YOUTUBE_HOSTS = frozenset(
    {"music.youtube.com", "www.youtube.com", "youtube.com", "m.youtube.com", "youtu.be"}
)
# Lists YouTube keeps per account, which nobody else can open.
PRIVATE_LISTS = frozenset({"LM", "LL", "WL"})

Progress = Callable[[int, int], None]  # songs looked at so far, and how many there are


# ---- reading a playlist ------------------------------------------------------------------


def youtube_playlist_id(link: str, *, signed_in: bool = False) -> str:
    """The playlist a link points at: "https://music.youtube.com/playlist?list=PL…", the
    same on youtube.com, a song's link that has `&list=…` in it, or the id by itself.
    `signed_in`: the owner's YouTube sign-in is set up, so their own lists (Liked Music)
    can be read too."""
    text = link.strip()
    if not text:
        raise UserError("Paste a playlist's link first.")
    if "/" in text or "?" in text:
        url = split_url(text if "://" in text else "https://" + text)
        if (url.hostname or "").lower() not in YOUTUBE_HOSTS:
            raise UserError("That isn't a YouTube or YouTube Music link.")
        ids = parse_qs(url.query).get("list") or []
        if not ids and "/browse/" in url.path:
            ids = [url.path.rsplit("/", 1)[-1]]
        if not ids:
            raise UserError(
                "That link is to a song or a page, not a playlist. Open the playlist, then "
                "Share → Copy link."
            )
        text = ids[0]
    text = text.removeprefix("VL")  # the id as YouTube Music's own pages write it
    if text in PRIVATE_LISTS and not signed_in:
        raise UserError(
            "That's one of your account's own lists (Liked Music, Watch Later), which only "
            "you can open, signed in. Set up your YouTube sign-in in Settings → Plugins → "
            "Downloads (Sign-In for Downloads), or put its songs in a playlist, set that to "
            "Unlisted, and paste its link."
        )
    if not youtube.PLAYLIST_ID.fullmatch(text):
        raise UserError("That doesn't look like a playlist's link.")
    return text


def from_youtube(link: str) -> dict[str, Any]:
    """A YouTube or YouTube Music playlist as an import: its name and its songs, each
    carrying the YouTube track it is. One request for every hundred songs. With the
    owner's YouTube sign-in set up, one of their own lists, or a private playlist that
    can't be read without it, is read with it (`from_youtube_account`)."""
    browser = _youtube_browser()
    playlist_id = youtube_playlist_id(link, signed_in=browser is not None)
    if playlist_id in PRIVATE_LISTS:  # only with the sign-in: refused above otherwise
        return from_youtube_account(playlist_id)
    try:
        found = youtube.playlist(playlist_id)
    except (YouTubePausedError, OfflineError):
        raise
    except YouTubeError as public:
        if browser is None:
            raise
        try:
            return from_youtube_account(playlist_id)  # private: the owner's own, perhaps
        except (YouTubePausedError, OfflineError, SignInError):
            raise  # the sign-in itself can't be used: that's what to put right
        except YouTubeError:
            raise public from None  # not the owner's either: the first reason is the real one
    return {
        "source": "youtube",
        "name": found.title,
        "tracks": [
            {
                "title": track.title,
                "artists": list(track.artists),
                "album": track.album,
                "duration_s": track.duration_s,
                "is_explicit": track.is_explicit,
                "candidate": track.to_dict(),
            }
            for track in found.tracks
        ],
        "more": found.more,
    }


def _youtube_browser() -> str | None:
    """The browser the owner's YouTube sign-in is read from, if it's set up."""
    sign_in = config.youtube_sign_in()
    return str(sign_in["browser"]) if sign_in is not None else None


def youtube_playlists() -> list[dict[str, Any]]:
    """The owner's own YouTube playlists, Liked Music first, read with their sign-in."""
    browser = _youtube_browser()
    if browser is None:
        raise SignInError(
            "Your YouTube sign-in isn't set up. In Settings → Plugins → Downloads, choose the "
            "browser you're signed in to YouTube with: the same sign-in reads your playlists."
        )
    return [
        {"id": found["id"], "name": found["name"], "owner": None, "total": None,
         "readable": True}
        for found in youtube.account_playlists(browser)
    ]  # fmt: skip


def from_youtube_account(playlist_id: str) -> dict[str, Any]:
    """One of the owner's own YouTube playlists (or Liked Music, `LM`), read with their
    sign-in: each video carries its id, and is looked for as Spotify's songs are."""
    browser = _youtube_browser()
    if browser is None:
        raise SignInError("Your YouTube sign-in isn't set up (Settings → Plugins → Downloads).")
    name, tracks, more = youtube.account_playlist(browser, playlist_id.removeprefix("VL"))
    return {"source": "youtube", "name": name, "tracks": tracks, "more": more}


def spotify_playlists() -> list[dict[str, Any]]:
    """The owner's Spotify playlists, Liked Songs first, for the app to choose from."""
    return spotify.playlists()


def from_spotify(playlist_id: str) -> dict[str, Any]:
    """One of the owner's Spotify playlists (or `liked`) as an import: its name and its
    songs as Spotify names them. A request for every fifty songs."""
    found = spotify.playlist(playlist_id)
    return {
        "source": "spotify",
        "name": found["name"],
        "tracks": found["tracks"],
        "more": found["more"],
    }


def from_deezer(link: str) -> dict[str, Any]:
    """A public Deezer playlist or album as an import, by its link. A request for its
    name and one for every hundred songs; nothing is signed in to."""
    found = deezer.playlist(link)
    return {"source": "deezer", **found}


def from_lastfm(list_id: str) -> dict[str, Any]:
    """The owner's Loved Tracks or most played on Last.fm as an import (`lastfm.LISTS`).
    A request for every two hundred songs, up to a thousand."""
    found = lastfm.playlist(list_id)
    tracks = [{k: v for k, v in track.items() if k != "plays"} for track in found["tracks"]]
    return {"source": "lastfm", "name": found["name"], "tracks": tracks, "more": found["more"]}


def from_file(path: str, playlist: str | None = None, lib: Library | None = None) -> dict[str, Any]:
    """A playlist saved as a file (an export from Amazon Music, say) as an import. The
    file is only read. `playlists` names the playlists in a file that holds several;
    `playlist` chooses one of them. A line that names a song's own file in the library
    `lib` is that song (its `track_id`)."""
    if not path.strip() or not Path(path).is_absolute():
        raise UserError("Choose the playlist's file first.")
    found = playlistfile.read(Path(path), playlist, lib)
    return {"source": "file", **found}


def from_apple_music(link: str) -> dict[str, Any]:
    """A public Apple Music playlist or album as an import, by its link. One request."""
    return {"source": "apple_music", **applemusic.playlist(link)}


def music_app_playlists() -> list[dict[str, Any]]:
    """The Music app's playlists on this Mac, for the app to choose from."""
    return [
        {"id": found["id"], "name": found["name"], "owner": None, "total": found["total"],
         "readable": True}
        for found in musicapp.playlists()
    ]  # fmt: skip


def from_music_app(playlist_id: str) -> dict[str, Any]:
    """One of the Music app's playlists as an import."""
    return {"source": "music_app", **musicapp.playlist(playlist_id)}


def from_soundcloud(link: str, *, progress: Progress | None = None) -> dict[str, Any]:
    """A SoundCloud playlist, album or EP as an import, by its link: a request for the
    list and one for each track (`progress` is told after each)."""
    name, tracks, more, unread = youtube.soundcloud_playlist(link, progress=progress)
    if not tracks:
        raise UserError("No tracks could be read from that SoundCloud playlist.")
    return {
        "source": "soundcloud", "name": name, "tracks": tracks, "more": more, "unread": unread,
    }  # fmt: skip


# ---- copying in a folder of songs (2026-12-23) ---------------------------------------------

FolderProgress = Callable[[int, int, str], None]  # done, how many, and what's being done
READING = "Reading the songs in the folder…"


def copy_in_folder(
    lib: Library, index: Index, folder: Path, *, progress: FolderProgress | None = None
) -> dict[str, Any]:
    """The songs in a folder of the owner's (the Music app's own, an old iTunes folder, a
    friend's) made ready to copy into the library, from the Import page. The folder
    becomes a source, so it's only ever read, never changed (CLAUDE.md, rule 2); its
    songs are read and each is looked for on YouTube Music through the limiter; and an
    adopt plan is made of that folder's songs and no other source's. Nothing is copied
    until the plan is applied.

    In the plan, a song found for certain comes in with its official details and keeps
    its own sound (nothing is downloaded); every other song comes in under its own names,
    marked unconfirmed, and waits in Review (`plan_adopt`'s `matched` and `unconfirmed`).
    Run again on the same folder, only songs new to it are looked for, and a song already
    copied in isn't copied twice."""
    say = progress or (lambda done, total, message: None)
    source_id = _source_for(lib, index, Path(folder).expanduser())
    say(0, 0, READING)

    def reading(done: int, total: int, _: str) -> None:
        say(done, total, READING)

    read = scan.scan(lib, index, source_ids=[source_id], progress=reading)
    if source_id in read.missing_sources:  # gone between choosing it and reading it
        raise UserError(
            f"The folder {folder} can't be reached now. If it's on an external drive, check "
            "that the drive is connected, then choose the folder again."
        )

    def finding(done: int, total: int, seconds_left: float | None) -> None:
        left = ""
        if seconds_left and done < total:
            left = f" · about {max(1, round(seconds_left / 60))} min left"
        say(done, total, f"Finding each song{left}")

    found = match.run(lib, index, source_ids=[source_id], progress=finding, sample=False)
    plan = pipeline.plan_adopt(lib, index, matched=True, unconfirmed=True, source_ids=[source_id])
    room = queue.room_to_copy(lib.root)
    before = index.items_in_states(pipeline.DONE_STATES)
    return {
        "source_id": source_id,
        "songs": read.files,
        "unreadable": read.unreadable,
        "left_out": read.left_out,  # AIFF, WMA and the like: they aren't in `songs`
        "looked_for": found.items,
        # Settled the last time the folder was read, so the plan has nothing of them (2026-12-25:
        # read again after nine of twelve were copied, the page said "1 you have already").
        "already": sum(1 for item in before if item["source_id"] == source_id),
        "plan_id": plan.plan_id,
        "summary": plan.summary,
        # How much the drive has room for (2026-12-24): the page says so if they won't fit.
        "room_mb": None if room is None else round(room / 1e6, 1),
    }


def _source_for(lib: Library, index: Index, given: Path) -> str:
    """The source a folder is: one already registered for it, else a new one. A folder
    inside a source, or holding one, is refused with the folder to choose instead."""
    if not given.is_dir():
        scan.add_source(lib, index, given)  # says plainly what's wrong with it
    real = given.resolve()
    sources = state.sources(lib.load_state().data)
    same = state.source_id(real)
    if same in sources:
        return same
    for other_id, other in sources.items():
        if scan.same_folder(real, Path(str(other.get("path", "")))):
            return other_id  # the same folder named another way (its case, a second name)
    for other in sources.values():
        held = Path(str(other.get("path", "")))
        if scan.inside(real, held):
            raise UserError(
                f"Bear Media already reads songs from {held}, which holds this folder. "
                "Choose that folder to copy its songs in."
            )
        if scan.inside(held, real):
            raise UserError(
                f"This folder holds {held}, which Bear Media already reads songs from. "
                f"Choose {held} itself, or a folder that doesn't hold it."
            )
    return str(scan.add_source(lib, index, real)["id"])


# ---- finding the songs -------------------------------------------------------------------


def find(
    lib: Library,
    index: Index,
    tracks: list[dict[str, Any]],
    *,
    answered: Callable[[int, int, dict[str, Any]], None] | None = None,
    prefer_explicit: bool = True,
) -> list[dict[str, Any]]:
    """What each imported song is to the owner, in the order given, each told to `answered`
    as it's known (how many are, of how many, and the answer). Each answer has a
    `state` (docs/ENGINE_API.md → "Import track state") and, by state:

    - `owned`: `track_id`, the owner's own copy (None for a copy with no id yet)
    - `queued`: `candidate`, already waiting in the download queue
    - `found`: `candidate`, the song on YouTube Music, to download
    - `unsure`: `candidate`, the likeliest song, and `why` it isn't certain
    - `not_found`: nothing; or, when the search for it couldn't be read just now, `unread`
      (true) and `why`

    A song the owner has costs no search, and nor does a YouTube playlist's entry that
    is official audio. Searches go through `youtube` and its limiter, and are kept in
    the index's search cache, so asking again is quick. A child's profile asks with
    `prefer_explicit` off, so of a clean and an explicit version the clean one is found."""
    if len(tracks) > FIND_AT_ONCE:
        raise UserError(f"That's too many songs at once (the limit is {FIND_AT_ONCE}).")
    _, owned = discover.owned_songs(lib, index)
    # One whose download failed isn't on its way (2026-12-28: it was said to be, and was left
    # out of the download): it's offered again.
    waiting = {
        row["video_id"]
        for row in queue.downloads(lib.paths)
        if isinstance(row["video_id"], str) and row["state"] in queue.ON_ITS_WAY
    }
    answers: list[dict[str, Any]] = []
    odd = 0  # songs in a row none of whose searches could be read
    for done, raw in enumerate(tracks):
        track = _track(raw)
        try:
            answers.append(_find_one(track, owned, waiting, index, prefer_explicit))
            odd = 0
        except YouTubeError:
            # One odd answer mustn't end the whole import (2026-12-28: Carry On began at the
            # same song each time, and the ones after it were never looked for). Several in a
            # row are the service's own trouble, as in `match.run`.
            odd += 1
            if odd >= match.ODD_ANSWERS_TO_STOP:
                raise
            answers.append({"state": "not_found", "why": UNREAD, "unread": True})
        if answered is not None:
            answered(done + 1, len(tracks), answers[-1])
    return answers


def _track(raw: Any) -> dict[str, Any]:
    """One imported song, checked: a title, artists, and what else is known."""
    if not isinstance(raw, dict) or not isinstance(raw.get("title"), str) or not raw["title"]:
        raise UserError("An imported song needs at least a title.")
    artists = raw.get("artists")
    if not isinstance(artists, list) or not all(isinstance(name, str) for name in artists):
        raise UserError("An imported song's artists should be a list of names.")
    duration = raw.get("duration_s")
    explicit = raw.get("is_explicit")
    candidate = None
    if raw.get("candidate") is not None:
        try:
            candidate = Candidate.from_dict(raw["candidate"])
        except (KeyError, TypeError, AttributeError):
            raise UserError("A candidate should be a track as the engine gave it.") from None
        if not isinstance(candidate.video_id, str) or not isinstance(candidate.title, str):
            raise UserError("A candidate should be a track as the engine gave it.")
    track_id = raw.get("track_id")
    return {
        "track_id": track_id if isinstance(track_id, str) and track_id else None,
        "title": raw["title"],
        "artists": tuple(name for name in artists if name),
        "duration_s": duration
        if isinstance(duration, (int, float)) and not isinstance(duration, bool)
        else None,
        "is_explicit": explicit if isinstance(explicit, bool) else None,
        "candidate": candidate,
    }


def _find_one(
    track: dict[str, Any],
    owned: discover.Owned,
    waiting: set[str],
    index: Index,
    prefer_explicit: bool = True,
) -> dict[str, Any]:
    if track["track_id"] in owned.track_ids:  # its own file here, named by the playlist's
        return {"state": "owned", "track_id": track["track_id"]}
    given: Candidate | None = track["candidate"]
    # A SoundCloud playlist's track is itself the song: it's taken when YouTube Music has
    # no certain match (2026-12-23).
    soundcloud = given if given is not None and youtube.is_soundcloud(given.video_id) else None
    # The song as named where it came from: enough to know whether the owner has it. A
    # SoundCloud track by its id, or by the name it's imported with ("Gimme Twice"),
    # which isn't always the upload's own ("The Royal Concept - Gimme Twice").
    named = given or Candidate(video_id="", title=track["title"], artists=track["artists"])
    if soundcloud is not None:
        named = replace(soundcloud, title=track["title"], artists=tuple(track["artists"]))
    # Here only as a saved video, which isn't the song (2026-12-30: it said "In your library"
    # and was left out of the playlist, with nothing said): the song is looked for, and the
    # video stands in for one that isn't certain.
    saved = owned.only_a_video(named)
    if owned.has(named) and saved is None:
        return {"state": "owned", "track_id": owned.track_id(named)}
    video_here = {"state": "owned", "track_id": saved}
    # A child's profile: the song as the playlist marks it is no use explicit, so it's
    # looked for, with the playlist's mark left out, for its clean version (2026-12-24).
    child = not prefer_explicit
    if given is not None and given.is_official_audio and not (child and given.is_explicit):
        # (One track is only ever here once: as its video, if that's what was saved of it.)
        return video_here if saved else _placed(given, waiting, "found")

    video = given is not None and given.video_type == MUSIC_VIDEO
    # No length to go by: the video's is another cut's, or the playlist gave none.
    no_length = video or track["duration_s"] is None
    rip = match.Rip(
        parse_tags(TrackTags(title=track["title"], artist=", ".join(track["artists"]) or None)),
        # A video is a different cut: its length would only mislead.
        None if video else track["duration_s"],
        None if child else track["is_explicit"],
    )
    outcome = match.match_item(rip, cache=index, prefer_explicit=prefer_explicit)
    best = outcome.top[0] if outcome.top else None
    if best is None or outcome.state == "not_found":
        if saved:
            return video_here
        return _placed(soundcloud, waiting, "found") if soundcloud else {"state": "not_found"}
    if owned.has(best.candidate):  # under another name than the playlist's
        mine = owned.track_id(best.candidate) or owned.only_a_video(best.candidate)
        return {"state": "owned", "track_id": mine}
    if outcome.state == "matched_auto" or (no_length and best.same_song):
        return _placed(best.candidate, waiting, "found")
    if saved:
        return video_here
    if soundcloud is not None:
        return _placed(soundcloud, waiting, "found")
    answer = _placed(best.candidate, waiting, "unsure")
    if answer["state"] == "unsure":
        answer["why"] = _why(best, no_length)
    return answer


def _placed(candidate: Candidate, waiting: set[str], state: str) -> dict[str, Any]:
    if candidate.video_id in waiting:
        state = "queued"
    return {"state": state, "candidate": candidate.to_dict()}


UNREAD = "The music service's answer about it couldn't be read just now."

_WHY = {
    "artist_mismatch": "the artist is named differently",
    "title_fuzzy": "the title isn't quite the same",
    "version_mismatch": "it may be another version",
    "duration_mismatch": "the length is different",
    "not_official_audio": "it isn't YouTube Music's official audio",
}


def _why(scored: match.Scored, no_length: bool = False) -> str:
    """One plain line on why the likeliest song isn't a certain one. With no length to
    go by, the length isn't the reason."""
    reasons = [
        _WHY[code]
        for code in scored.codes
        if code in _WHY and not (no_length and code == "duration_mismatch")
    ]
    return (reasons[0] if reasons else "it isn't a certain match").capitalize() + "."
