# Library contract

The engine guarantees everything in this document. It's written so that if the app is deleted tomorrow, the library still works in any player (Apple Music, foobar2000, Navidrome, VLC, a car stereo), and any future tool can pick it up.

## 1. Layout

```
<LibraryRoot>/                  chosen by the user; must NOT be inside a folder registered as a source
  Music/                        the library: organised, tagged audio files
    <Album Artist>/
      <Album> (<Year>)/
        01 <Title>.m4a
        01 <Title>.lrc          synced lyrics sidecar, same base name
        cover.jpg               album front cover
    Videos/                     saved videos (v0.2), apart from the songs
      <Artist>/
        <Title>.mp4             picture and sound in one file; its cover is inside it
  _Replaced/                    library files superseded by an upgrade or undo, and downloads the owner took out of the library but kept; mirrors Music/ paths; never auto-purged
  _Staging/                     engine scratch space: downloads and tag writes in progress
    calibration/                fingerprint calibration downloads (step 09b); never auto-cleaned
  Reports/                      reports and CSV exports, visible in Finder (written via fileops.write_export)
  .musicorg/
    index.sqlite                cache (see section 5)
    queue.sqlite                the job queue; NOT a cache; never deleted by rebuild
    state.json                  everything files can't carry (section 5)
    backups/state-YYYY-MM-DD.json   state.json as it was before that day's first change; the newest 7 (section 5)
    journal/YYYY-MM-DD.jsonl    append-only operation log
    plans/<plan_id>.json        dry-run plans
    undo-art/<sha256>.jpg       cover art saved for undo (.png for a PNG cover)
    lock, lock.info             single-writer lock and holder details
```

- **Managed folders:** `Music/`, `_Replaced/`, `_Staging/` and `.musicorg/`. The engine writes user data only there.
- **Other places the engine writes:** the app's own config, log and cache folders, and exports the user explicitly asked for (via `fileops.write_export`, which never overwrites).
  - **A profile's export** (2026-10-12, the owner's yes to a rule change): a copy of what the owner ticked (the library's songs, covers and lyrics; saved and kept videos; kept films; the library's records; settings) in **one new folder, in a place they chose**, written only through `fileops.make_export_folder` and `fileops.export_file`: never an existing folder, never inside the library or a source folder, never overwriting, each file whole or not there. The library is only read for it. **No sign-in is ever in one** (no `accounts.json`, no paired devices, no add-on address that carries a set-up of its own). An export brought back in (an import) is a source like any other: only read; its songs come in by `copy_in`, journaled and undoable, and a song already here by its `MUSICORG_ID` is left out; its records are taken only by a library that has none.
- **Kept media, outside the library (the owner, 2026-10-07).** Films and videos that aren't music are not part of the library and don't go in it:
  - a film the owner keeps goes in the computer's own **Movies** folder (Videos on Windows): `<Title> (<Year>).<ending>`. With Settings → Downloads → "When downloading movies and videos, convert them to be used with Sync" on (the owner, 2026-10-08; it's on as standard), a film that phones and tablets can't play is first made into an MP4 with H.264 or H.265 picture and AAC sound: its picture copied untouched wherever it's already one of those, and made again as H.264 only when it isn't. With it off, the file is kept exactly as it arrived. This is outside the library, so rule 6 (never transcode into the library) isn't touched;
  - **an episode of a series, and anime, go in folders of their own inside the Movies folder, and the folder is what says which a file is** (the owner, 2026-10-08). Nothing else records it:

    ```
    Movies/
      <Title> (<Year>).mp4                                    a film
      Series/
        <Show>/
          Season 1/
            <Show> S01E02 - <Episode Title>.mp4               an episode of a series
      Anime/
        <Show>/
          Season 1/
            <Show> S01E02 - <Episode Title>.mp4               an episode of an anime
        <Title> (<Year>).mp4                                  an anime that's a film: part of no show
      18+/
        <Title> (<Year>).mp4                                  a film from the Finder for adults (below)
      Videos/                                                 videos that aren't music (below)
    ```

    - **Only what's known is written.** An episode with no title of its own is `<Show> S01E02`. One whose season isn't known is `<Show>/<Show> E02`, with no season folder. Season 0 (specials) is the folder `Specials`. The numbers are as the add-on gave them: an anime's add-on may count every season as a show of its own, each with a season 1.
    - **Names** are made safe and cut as in section 2, the episode's title first, so the numbers are never cut off. On Windows the whole path fits in 259 characters; a show's name is cut by a rule that goes only by the Movies folder, so a show never ends up with two folders.
    - An episode is converted for phones and tablets as a film is.
    - **What a file is, is read back from where it is** (`naming.kept_details`), which is all the home share goes by (`ENGINE_API.md`, section 3). Inside `Series` or `Anime` (in any case) it's a series or an anime; the folder under that is its show; "S01E02" in its name is its season and episode, and failing that a `Season 2` or `Specials` folder it's in, and an "E02" in its name. A file anywhere else in the Movies folder is a film: **nothing is guessed from a file's name alone.**
    - So the rule holds for a file the owner puts there themselves. And an episode kept before these folders were made (loose in the Movies folder, as `<Show> S01E02`) stays a film until the owner moves it into its show's folder: **the engine never moves or renames a kept file by itself** (since 2026-10-17 the owner can have it moved, by its right-click Move To: below).
  - **a film downloaded from the Finder for adults goes in the Movies folder's own `18+` folder** (the owner, 2026-10-17: "These downloads would move to a new section under videos called 18+"), named as a film is, `<Title> (<Year>).<ending>`; an episode of one, if one ever comes, loose there too as `<Show> S01E02 - <Title>`. Everything anywhere inside `18+` is kind `adult`, and nothing more is read of it. Only the owner's click on Download keeps one there (a torrent's, or a plugin's web address: `stream.keep`). **Where they're shown, and where never:** on the Mac they're listed on one page of their own, Videos → 18+, and on no other (not Videos → Movies, not Home, not any other Finder), with no history, hearts or watched kept for them; a phone player is told of them only when it asks for them, while the films switch for sharing is on and the profile open isn't a child's (`ENGINE_API.md`, section 3); a video app never is; and a profile's export leaves them out. In a child's profile there's no page for them at all.
  - a video that isn't music (gaming, news, sports, learning, a podcast) goes in **`Videos` inside the Movies folder** (the owner, 2026-10-08; before that, `Media` inside Downloads): `<Title>.mp4`, downloaded through the throttled queue like every download and counted towards the day's limit. Its picture is H.264 at the largest size there is up to the one asked for (a channel's videos come in whatever sizes they were made, so "exactly this size" would refuse most of them), joined to format-140 sound without converting either. Anything else goes to review and nothing is kept.
  - **a video from a web page** (2026-10-17, the owner: "add in a "URL" which would get the video from the page from any website ... use yt-dlp engine to download"; `ENGINE_API.md`, `page.keep`) goes where the owner chose on the URL page: the videos folder (the standard), loose in the Movies folder, in its `Series` or `Anime` (a show's season folder when its name says "<Show> S01E02"), or in `18+` (then it's kind `adult`, with everything above that says). It's named `<Title>.<ending>`, only from the owner's click on Download, and never a YouTube or SoundCloud video (those go through the queue). yt-dlp downloads it into a folder of its own in the app's cache (`fetched/<id>.page/`), and nowhere else.
  - **a video from Bear Media's browser window** (2026-10-18, the owner: "It offers a open in browser option, and then if you click yes, it pulls the info needed once it opens"; `ENGINE_API.md`, `browser.*`) goes where the owner chose in that window, exactly as one from the URL page does. The window is a real browser opened by the owner's click; it fetches the video itself and hands it over, and the engine fetches nothing of it. Nothing protected against copying (DRM, a locked stream) is ever saved, and nothing of YouTube's or SoundCloud's.
  - **a film sent from a paired device** (2026-10-16, the owner: "Movies downloaded on the app also get moved over"; `ENGINE_API.md`, section 3) is **the one way a device ever puts a file on the computer**, and only a film, only into the Movies folder, only while the app's films switch for sharing is on. It arrives a part at a time into the app's own cache folder (`uploads/`, written only by `fileops.write_upload_part`, with a small note beside it by `fileops.write_upload_note`), and once all of it is there it's copied into the Movies folder by `fileops.keep_media`, named and filed exactly as a film kept from a torrent is (`<Title> (<Year>)`, or its show's folder in `Series` or `Anime`), with the ending it was sent with. It isn't converted. **It never goes over a file that's there:** a film of that name already in its folder (with any film's ending; an empty file isn't one, 2026-11-10) is the device's answer that nothing more need be sent, and one that appears while it's arriving makes it a ` (2)`. The device keeps its own copy. What arrived is deleted from the cache once the film is kept, or two days after its last part.

  Those are the usual two folders. The owner can choose another folder for each in the app's Settings → Downloads (`settings.set`, 2026-10-08); it is never one inside a library. Changing a folder moves nothing: what was kept stays where it is.

  Both are written only by `fileops.keep_media`, under these guarantees:
  - it copies only a file the app fetched itself: out of the app's own cache folder (a film from a torrent; since 2026-10-16 a film a paired device sent; since 2026-10-17 a film downloaded from a plugin's web address, which arrives in `fetched/` there, written only by `fileops.write_fetched_part` and `fileops.write_fetched_note`, or for a playlist of parts by ffmpeg, and is deleted once it's kept or two days after it was last touched; and the same day a video from a web page, which yt-dlp downloads into its own folder in `fetched/`, cleared by `fileops.forget_cached_folder` once it's kept, or two days after it was last touched; and since 2026-10-18 a video from the app's browser window, which that window (a real browser) fetches and hands over in pieces, written into `fetched/` by `fileops.write_fetched_part` and joined there by ffmpeg, or downloads whole into the one file the engine names there, `fetched/<id>.file`), or out of the library's `_Staging/` folder (a video downloaded by the queue, whose staging folder is then cleared as after any job). It leaves that file where it is;
  - it writes only inside those two folders, and never inside a library's managed folders or a source;
  - **it never overwrites** (` (2)`, ` (3)` if the name is taken), and a file appears complete or not at all: it's copied whole under a hidden name beside it and given its name only at the end (2026-11-10: the name was taken first, as an empty file, and a copy cut off part way when the engine stopped left that empty file looking like the film);
  - it makes a missing folder inside those two, and the `Media` folder itself, but never the Movies or Downloads folder;
  - it's not journaled and can't be undone from the journal: nothing of the library's is touched, and the file is the owner's to keep or bin, like an export. No tags are written to it and it isn't indexed.

  **Binning one, at the owner's word (2026-10-17):** a film or video the owner chooses (its right-click Move to Trash…, after a yes) is sent to the system Trash by `fileops.trash_media`, the one thing the engine ever removes from these two folders, and only ever to the Trash. Only a video file strictly inside the Movies folder or the videos folder once every link on the way is followed; never a link, a folder, either folder itself, or anything inside a library or a source folder. Not journaled: the Finder's Put Back is its undo.

  **Moving one, at the owner's word (2026-10-17: "right clicking on a downloaded movie/tv show, it can move to any download folder, including the 18+ one, incase there is a problem with detection"):** a film or video the owner chooses (its right-click Move To) is moved by `fileops.move_media` into another of these places: loose in the Movies folder, its `Series` or `Anime` (into a show's season folder when its name says "<Show> S01E02", else loose there), its `18+`, or the videos folder. It's the one thing that ever moves a kept file, and only from the owner's click. The same checks as binning (a real video file strictly inside one of the two folders, never a link, a folder, either folder itself, or anything of a library's or a source's), and the folder it goes to must be one of the two or inside one. Its name never changes and **it never goes over a file** (` (2)`). Within one drive it's a rename; to another, a copy, checked, then the one it came from sent to the system Trash. The folders it leaves empty are taken away, never the two folders themselves. Not journaled: the same menu moves it back. Nothing for adults is offered or done this way in a child's profile.
- **Recommended root:** `~/Music Organizer Library` or a folder on an external drive, **not** inside `~/Music` if `~/Music` holds the rips you'll register as a source. The engine refuses a root inside a source, and a source that contains the root.
- `Mix/` (the weekly mix, v1.1) will sit beside `Music/` and is not part of the library.

## 2. Naming rules

Default template:

```
Music/<Album Artist>/<Album> (<Year>)/<Track> <Title>.<ext>
```

- **Fallbacks:**
  - The album artist falls back to the track artist, then `Unknown Artist`.
  - Unknown year: drop ` (<Year>)`.
  - Unknown album: `Music/<Artist>/Unsorted/<Title>.<ext>`.
  - Unknown title: the source file's name without its extension.
  - Compilations: album artist `Various Artists`.
- **The title is the song's whole name, its version included** (the owner's rule, 2026-10-04): *a song that has been found takes the found title; a song that hasn't been found keeps the title I had on it.*
  - **Found** (a download, a replacement, or a rip kept with its match's official details): the title is YouTube Music's own, e.g. `Lost Boy (Radio Remix)`.
  - **Not found yet, or kept as an only copy** (a copy named after its rip): the rip's clean title, followed by every version the rip names, in the rip's own words and order.
    - A named version goes in round brackets, whatever brackets the rip used: `Here (Lucian Remix)`, `Still Here (Acoustic Version)`. Spelling, capitals and accents are kept.
    - **The owner's own mark for a remix, a final `R`, stays exactly as typed:** `Come As You Are R`, `Done Wrong (R)`. It is never written out as "(Remix)" and never dropped. (Where the rip names the remix as well, as in `High Hopes (Filous Remix) R`, the R says nothing more, and the title is `High Hopes (Filous Remix)`.)
    - Junk such as `(320 kbps)` or `[Official Audio]` stays out.
    - A rip whose names couldn't be read with confidence (under 0.8) keeps its own title tag, untouched.
  - **A title the owner typed** (a title fix in review, or Edit Details) is used exactly as typed, and stays: `plan tidy`, and a later decision that gives no fixes, don't change it back, even when it is word for word what an older engine wrote. (The journal records that it was typed.)
  - The file name follows from the title by the rules below. So a remix and its original never compete for one name: `Come As You Are R.mp3` and `Come As You Are.mp3`.
- **Track numbers:** two digits, `01`. Multi-disc albums use `<Disc>-<Track>`, e.g. `2-07`. No track number: no prefix.
- **Sanitising, applied to every path component:**
  - NFC Unicode normalisation.
  - Replace `\ / : * ? " < > |` and control characters with `_`.
  - Trim leading and trailing spaces, and trailing dots. A leading `.` becomes `_`.
  - Windows reserved names (`CON PRN AUX NUL COM1–COM9 LPT1–LPT9`, any case, with or without an extension) get a `_` suffix.
- **Length:**
  - Each component: at most **120 characters and at most 200 bytes in UTF-8**. Truncate on a character boundary, title first, and keep the extension.
  - The full absolute path under `_Replaced/`, which is the longest variant, must fit in **259 characters on Windows**. `naming` computes the budget from the actual root and truncates the title to fit. `init` warns on Windows if the root is longer than 60 characters.
- **Saved videos** (v0.2): `Music/Videos/<Artist>/<Title>.mp4`. The artist is the album artist tag (the video's first artist), falling back as above. A video has no album, year or track number in its name, no `.lrc` and no `cover.jpg` (its cover is embedded). The same sanitising, length limits and collision rule apply. A video is recognised by where it is: an `.mp4` inside `Music/Videos/`. So that an artist called "Videos" doesn't land there, that one artist's folder is named `Videos (artist)`.
- **Collisions:** if the target exists and is not the same file, use ` (2)`, ` (3)` and so on before the extension. Compare case-insensitively (macOS and Windows defaults are case-insensitive). The reservation is atomic (section 6.4).

## 3. Formats

| Source | Stored as | Notes |
|---|---|---|
| YouTube Music download | `.m4a` (AAC, **format 140 only**) | Exactly as downloaded. Container fix-up allowed, no re-encode. No fallback to other formats. |
| YouTube Music download at 256 kbps (2026-12-07, the owner: "Build the 256 swap, including in settings, 128,256 download preference") | `.m4a` (AAC, **format 141**, about 256 kbps) | Exactly as downloaded, like format 140: no re-encode. Only with the owner's YouTube Music Premium sign-in, asked for at the song's YouTube Music address. A new song with Settings → Downloads at 256 is 141 where it's offered, else 140; the **256 swap** (plan `swap`) takes 141 or nothing. Never Opus (774) and never a conversion. `MUSICORG_SOURCE_FORMAT` is `141`. |
| SoundCloud download (2026-10-12, the owner: "provide a converter so all songs end up as the same format") | `.m4a` (AAC) | **The one transcode there is.** SoundCloud's own AAC, where it offers one, is repackaged as M4A and not re-encoded. Its MP3 (128 kbps, all most tracks are offered as) is converted to AAC at 160 kbps: lossy to lossy, a little is lost and it can't be undone. Done by yt-dlp's own ffmpeg step inside the job's `_Staging` folder, before tagging; what doesn't come out as AAC in M4A isn't kept. `MUSICORG_SOURCE` is `soundcloud`, `MUSICORG_SOURCE_ID` is `sc:` and the track's number, and `MUSICORG_SOURCE_FORMAT` is the format SoundCloud delivered (`http_mp3_1_0`), so the file says it was converted. |
| YouTube Music video, saved whole (v0.2) | `.mp4`: one H.264 picture stream (144p to 1080p, the size the owner chose) and the **format 140** sound | Each stream exactly as downloaded, joined by ffmpeg without re-encoding. No fallback to another codec or size. Tagged like an M4A. Counts as one download. |
| Only-copy rip: MP3, M4A, FLAC, OGG, Opus | copied as is | Tags fixed on the copy only. |
| Matched rip kept as the owner's own audio (step 09c): MP3, M4A, FLAC, OGG, Opus | copied as is | The copy gets the match's official details. No download, so no fingerprint check: only AUTO matches and the owner's own choices. |
| Only-copy rip: WebM, raw AAC, WAV | **not adopted in v0.1** | Still matched and replaceable; counted in the report as `unsupported_format`. |
| Future lossless (Bandcamp, CD) | `.flac` | v1.1 Inbox; listed so the schema covers it. |

Copies for devices that need another format are a separate **export** feature, written to another folder and never into the library (post-v1).

## 4. Tag schema (schema version 1)

### Standard tags

| Meaning | M4A atom | MP3 (ID3**v2.3**) | FLAC / Ogg / Opus (Vorbis) |
|---|---|---|---|
| Title | `©nam` | `TIT2` | `TITLE` |
| Artist | `©ART` | `TPE1` | `ARTIST` |
| Album artist | `aART` | `TPE2` | `ALBUMARTIST` |
| Album | `©alb` | `TALB` | `ALBUM` |
| Year | `©day` | `TYER` | `DATE` |
| Track n/total | `trkn` | `TRCK` | `TRACKNUMBER` + `TRACKTOTAL` |
| Disc n/total | `disk` | `TPOS` | `DISCNUMBER` + `DISCTOTAL` |
| Genre | `©gen` | `TCON` | `GENRE` |
| Plain lyrics | `©lyr` | `USLT` | `LYRICS` |
| Front cover | `covr` (JPEG) | `APIC` type 3 | `METADATA_BLOCK_PICTURE` |
| Explicit | `rtng`: `1` explicit, `0` not (iTunes' `4` also reads as explicit, `2` "clean" as not) | `TXXX:ITUNESADVISORY` `1`/`0` | `ITUNESADVISORY` `1`/`0` |

- MP3 is written as **ID3v2.3** (`save(v2_version=3)`), because many car stereos and older players don't read v2.4.
- Existing tags and atoms the engine doesn't manage are **kept**, e.g. `iTunSMPB` gapless info in M4A, and unknown ID3 frames.

### Provenance tags (always written)

In M4A these are freeform atoms `----:com.apple.iTunes:<NAME>`. The `com.apple.iTunes` "mean" is used so that Picard, Kid3 and foobar2000 can display them. In MP3 they're `TXXX:<NAME>`, and in Vorbis formats plain comments.

| Name | Value | Example |
|---|---|---|
| `MUSICORG_SCHEMA` | Schema version | `1` |
| `MUSICORG_ID` | UUIDv4, assigned once, never changed. The track's identity across moves, renames and upgrades. | `3f0c…` |
| `MUSICORG_SOURCE` | See Enums in `ENGINE_API.md` | `youtube_music` |
| `MUSICORG_SOURCE_ID` | YouTube videoId, or a URL or other ID. For a rip kept with official details (step 09c), the videoId of its match | `dQw4w9WgXcQ` |
| `MUSICORG_SOURCE_FORMAT` | The actual format id yt-dlp delivered (`info_dict['format_id']`), or the codec for copies | `140` |
| `MUSICORG_SOURCE_BITRATE` | kbps from `probe()`, never a constant | `129` |
| `MUSICORG_ACQUIRED` | ISO-8601 UTC | `2026-10-02T09:14:00Z` |
| `MUSICORG_MATCH` | See Enums. Absent for adopts without owner fixes. | `auto_exact` |
| `MUSICORG_MATCH_SCORE` | 0.000–1.000 | `0.987` |
| `MUSICORG_ONLY_COPY` | `1` if no official source exists. Protect it. Absent for a rip kept with official details: an official source exists. | `1` |
| `MUSICORG_ORIGIN_PATH` | Copies and replacements: the original external rip path | `/Users/…/rips/x.mp3` |
| `MUSICORG_VERSION` | The versions the title names, as normalised tokens **separated by `; `**. The owner's `R` is `remix`. Absent when the title names no version. | `remix:adventure club` |

`MUSICORG_VERSION` says what the title says, for every file the engine brings in:

- a found song (a download, a saved video, a replacement, a rip kept with official details): read from the official title
- a copy named after its rip, and a title the owner typed: read from that title, with the owner's `R` understood as a remix
- Edit Details keeps it in step with an edited title: a new title that names no version removes it
- not written for a copy whose rip's names couldn't be read with confidence (under 0.8). A guess at a version isn't put into a file. A version tag the rip already carried is left as it is.

MusicBrainz IDs use Picard's standard names and are optional in v0.1. Leave room for them without writing them.

### Lyrics

- Plain lyrics are embedded in the file.
- Synced lyrics go in a `.lrc` sidecar with the same base name, UTF-8, `[mm:ss.xx]` timestamps (non-decreasing; `[ar:]`, `[ti:]` and `[offset:]` header tags are allowed; any other, such as `[al:]` or `[by:]`, is left out as the lyrics are taken).
- No lyrics found means no sidecar. Never write an empty or fake one.
- Synced lyrics are written only when the file is within 2 s of the length they were timed for (step 10). A file with a longer intro gets plain lyrics only, never lines at the wrong moment.
- The length they were timed for is the one they were really made for, not only the one an LRCLIB record states (2026-12-07): the same timing found under other lengths, lines that run past the song's end, or timing that is the official track's while the file isn't, mean they aren't written as they are (`lyrics` module docstring).
- A file that's another cut than its official track (a rip of the music video: their lengths differ by more than 2 s) is timed only by lining its own sound up with the track's, never by guessing from the lengths (2026-12-07): the track's timed lyrics are moved to where each line is sung in the file (`videolyrics.line_up`), in a lyrics plan asked to (`--line-up`), and the track's sound, fetched to do it, counts as a download.
- A `.lrc` whose lyrics a later lookup no longer trusts is set aside in `_Replaced/` (journaled, undoable), never left beside a file it doesn't fit; the embedded plain lyrics stay. Lyrics the owner set by hand in Edit Details are never looked up again over them.

### Cover art

- The album's official cover from YouTube Music, 1200 × 1200 JPEG (never enlarged from a smaller original), embedded and saved once per album folder as `cover.jpg`. An existing different `cover.jpg` is left alone.
- A song with no official match gets no automatic cover. The owner's `art_url` (a picture, or a page with one) is the exception.

## 5. What lives outside the files, and rebuilding

`.musicorg/state.json` holds only what tags can't:

- favourites, play counts and playlists (v0.2, `listening`), by `MUSICORG_ID`; a playlist that was deleted, in the app or on a paired phone, is kept too, so that it can be put back (2026-10-11: the newest fifty); and, since 2026-10-10, how long each song has been listened to (one figure a song, in seconds: what the app's player played and what a paired phone player played, together)
- what has been taken from a paired phone player (2026-10-10): a short hash of each change it sent, so that one arriving twice is taken once, and which playlist was made for a playlist the phone made. These, the playlists, the favourites and the play counts (the last two since 2026-10-11) are **the only things in the library a phone can change**, and only through the engine (`ENGINE_API.md`, section 3): never a music file, a tag, a cover or lyrics
- what a song deleted from the library and kept on the computer took with it (2026-12-23): its heart, plays, listening time and places in playlists, given back if it's put back; the newest five hundred songs
- the songs whose lyrics the owner took away when they were in none of the song's files (2026-12-29, `lyrics_refused`: timed by ear, or looked up as it played), by `MUSICORG_ID`, each with the edit that did, so that undoing it brings them back
- review decisions, including rejected candidates, so they're never suggested again
- registered sources with their stable ids
- superseded-rip links (rip path → `MUSICORG_ID`)
- the fingerprint gate's results (rip item, video → verdict), so a download the gate turned down is never fetched again (step 09b)
- the owner's preferred spellings of names ("JAŸ-Z" → "Jay Z"), used in tags and folder names (step 09d)
- settings

It's written atomically (temp file, fsync, rename) after every batch and every review import.

**A copy of each day's first version is kept** (2026-10-11, the owner's yes): before the first save of a day, the file as it is goes to `.musicorg/backups/state-<day>.json`, by this computer's clock, written the same atomic way. A day's copy is never written over, the newest seven are kept (one of a day still to come, made while the clock was ahead, goes first), and an older one is deleted (the engine's own copy of its own records, not user data: it doesn't go to the Trash). None of what state.json holds can be rebuilt from the music files, and since 2026-10-10 a paired phone can change some of it, so a wrong import or sync can now be taken back by a day. Nothing reads these copies: one is put back by hand, with the app closed (copy it over `state.json`, then `musicorg index rebuild`, which reads the decisions and links from it). A copy that can't be made (a full disk) never stops the save itself; the log says so once a day.

**`musicorg index rebuild`** recreates `index.sqlite` as follows:

| Data | Rebuilt from |
|---|---|
| Library tracks | `Music/` tags |
| External items | a rescan of registered sources. Item ids are stable hashes, so decisions reattach correctly. |
| Decisions and superseded links | `state.json` |
| `adopted` state | `MUSICORG_ORIGIN_PATH` tags in `Music/` |
| Candidates, search cache, fingerprints, lyrics cache | recomputed by the next `match` and pipeline runs; but a song's lyrics timed to its video or by what's heard in it, which are kept for good (the owner's word) and can cost a download to work out again, are kept through a rebuild as they were (2026-12-23) |

`queue.sqlite` is **not** a cache: rebuild never deletes it.

## 6. Safety guarantees (enforced by `fileops`)

1. **Single writer.**
   - Commands that change the library take an exclusive, non-blocking lock on `.musicorg/lock`: `fcntl.flock(LOCK_EX|LOCK_NB)` on macOS, `msvcrt.locking(LK_NBLCK)` on byte 0 on Windows.
   - The holder's PID and start time go in `.musicorg/lock.info`, so a second process can report who holds the lock.
   - Read-only commands don't lock (see `ENGINE_API.md`).
2. **Path guard.**
   - Every path an operation *modifies* must resolve (following symlinks) inside a managed folder, or the operation raises `OutsideLibraryError`. That covers the source of `move`, `supersede`, `trash`, `write_tags` and `write_sidecar`, and every destination.
   - The only outside paths ever touched are `copy_in` sources and scan inputs, and both are opened read-only.
   - The library root may not be inside a registered source, and a source may not contain the root.
3. **Journal first.**
   - Each operation writes an `intent` line (fsynced; `F_FULLFSYNC` on macOS) before acting and a `done` line after.
   - On open, any `intent` without `done` is recovered: completed, or rolled back.
   - A batch opened by `apply` stays open until its last queued job ends, and an open batch is not treated as a crash.
4. **Atomic, no-overwrite moves.** One helper does every move:
   1. Reserve the target with `open(target, 'xb')`. If it exists, try the next ` (n)`.
   2. Record the placeholder in the journal intent.
   3. `os.replace(src, placeholder)`.

   Never use `shutil.move`. Cross-volume moves (EXDEV) fail with a clear message and are never copy-then-delete. `_Staging/` must be on the same volume as `Music/`. On Windows, `PermissionError` (file open in another app) retries 5 times over ~2 s, then fails with "That file is open in another app; close it and try again", leaving the original untouched.
5. **Supersede, don't destroy.** Upgrades and undos move the old library file to `_Replaced/<same relative path>` first.
   - The same move is how a download leaves the library when the owner wants its file kept (the app's Delete from Library, 2026-10-10: a `remove` plan with `keep`). The song, its `.lrc` and, with an album's last song, its `cover.jpg` go to `_Replaced/`; nothing under `Music/` or in the index says it's in the library any more, and the file is still on the computer. Undo moves them back.
6. **Trash, not delete.** Removal from `Music/` goes to the system Trash via `send2trash`. The only outright deletes are regular files and empty folders inside the resolved `_Staging/` (`clean_staging`, `discard_staged`). Symlinks there are removed as links and never followed, and both functions refuse if `_Staging/` itself resolves outside the root.
   - Two clean-ups that hold no data are also removed: an empty name a move reserved (6.4) but didn't fill, and, during undo, folders the undone batch created that are empty again apart from junk (`.DS_Store`, `._*`, `Thumbs.db`, `desktop.ini`).
7. **Verified copies and tag writes.**
   - `copy_in` verifies that the copy's SHA-256 equals the source's before committing.
   - Tag writes hash the decoded audio **fresh** before and after: `ffmpeg -v error -i <file> -map 0:a:0 -f md5 -`. A mismatch rolls back and fails loudly.
   - For a saved video the picture counts too: the picture stream's data is hashed as stored (`-map 0:V:0 -c copy -f md5 -`; decoding it would take minutes), and both hashes must match.
8. **Undo.**
   - Every batch has a `batch_id`. `musicorg undo <batch_id>` first cancels the batch's queued jobs (it refuses while one is running), then reverses its done operations in reverse order, using the journal's before-states.
   - A tag write restores the before-state **exactly**: fields that were absent before are removed.
   - Undo is itself a journaled batch.
   - **Undo refuses, changing nothing, when it couldn't put things back** (2026-10-04), and says which later batch to undo first. Batches that build on each other are undone newest first.
     - A later batch moved or renamed one of the batch's files. Undo finds a file by where the batch left it; without this it would miss the file, or act on another song that has the name now.
     - A file the batch renamed can't go back to its own name because something else has that name now. Without this the file would come back as ` (2)` with its newer tags still on it.
9. **Plans with preconditions.**
   - Each planned operation stores its preconditions: the source's size, mtime and `sha1_head`, the item's state, and the target folder.
   - `apply` **and each job right before it acts** re-check them. A failed check ends the job `needs_review` with "the file changed since the plan was made".
10. **Environment warnings, not blocks.** On `init` and `status`:
    - warn if `<LibraryRoot>` is inside an iCloud Drive folder, because "Optimize Mac Storage" can turn files into placeholders
    - warn if Time Machine has no destination (macOS)
    - warn if free space is under 5 GB
    - warn about long roots on Windows
