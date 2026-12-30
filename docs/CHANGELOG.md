# Changelog

## 0.2.0 (in progress): the Mac app

2026-10-01. The owner put the library clean-up on hold until the song-identification research is back, and asked for an app to use now.

- **The app** (`app/`, built by `scripts/build_app.sh`): songs, albums and artists with covers, search, a player with shuffle, repeat, "up next" and the media keys, and timed lyrics that follow the song. It starts `musicorg serve` itself and never writes inside the library.
- **Engine, for the app:** `library.tracks` (every song with the details a screen needs) and `library.lyrics` (a song's `.lrc` text and its plain lyrics), from a new read-only module, `browse`.
- **The index is now version 2:** `library_tracks` gained a `details_json` column, where `browse` keeps what it read from each file's tags, beside the size and modified time it was read at. A version 1 index is upgraded in place the next time the library is opened for writing. No rebuild, so the matcher's saved work is kept. The first `library.tracks` reads every file's tags once (about 8 seconds for 812 songs on the iMac); after that it takes under a tenth of a second.
- **CI** builds the app and runs its tests on both Macs.
- Deviations: `CLAUDE.md`'s "Not in v0.1" list became "Not yet", since the Mac app is no longer on it. SwiftUI table cells don't inherit the window's environment on macOS, so the app passes its model to them by hand.
- Not built yet: the review queue in the app, searching and downloading from YouTube Music, settings. Decisions for the owner are in `docs/ROADMAP.md`.

2026-10-01, later. After using the first slice the owner chose two things: every song playable now, then a daily player.

- **Unconfirmed copies** (`musicorg plan adopt --unconfirmed`): every rip still in `review` or `not_found` is copied into the library under its own names, tagged `MUSICORG_MATCH=unconfirmed` (a new enum value), so it can be played. Its state doesn't change, so the review queue is as it was.
  - When such a rip is decided later (a match chosen, or only-copy), the usual adopt **upgrades that copy where it is**: new tags, then a move to its new name. The rip isn't copied a second time, the track keeps its `MUSICORG_ID`, and undo puts the unconfirmed copy back.
  - If it turns out to be a duplicate of a better copy, it's set aside in `_Replaced/`.
  - A rescan or index rebuild doesn't mistake an unconfirmed copy for an adopted rip.
  - WebM, raw AAC and WAV rips are left out, as with any adopt.
  - No lyrics or covers are looked up for these: without a confirmed match there's nothing safe to look up. They keep whatever picture the rip had.
- **The index is now version 3:** `library_tracks.match`. Versions 1 and 2 are upgraded in place.
- **`listening`** (new module): favourites, play counts and playlists, in `state.json` under `"listening"`, by `MUSICORG_ID`, so they survive renames and upgrades. The contract already set `state.json` aside for play history. RPC: `listening.get`, `listening.favourite`, `listening.played`, `playlist.create`, `playlist.rename`, `playlist.delete`, `playlist.set_tracks`.
  - Deviation from the roadmap's suggestion (`.m3u8` files in a `Playlists/` folder): a new folder the engine writes needs a contract change and new `fileops` operations. `state.json` needed neither. Exporting a playlist as `.m3u8` can come later as an export.
  - A play is counted when a song plays to its end, not when it's skipped.
- `library.tracks` also gives `acquired` (when the song came into the library).
- **The app:** Favourites, Recently Added, Most Played and Not Identified Yet in the sidebar; playlists (new, rename, delete, add songs, remove, move up and down); a heart beside every song; a Plays column; a full-window "now playing" screen with the cover and large lyrics (click the cover in the player bar; Esc closes it).

2026-10-01, evening. The owner's next two choices: search YouTube Music from the app, and fix a song by hand (which covers the lyrics part of parked Fix A-3).

- **Play from YouTube Music without saving anything:** `youtube.stream(video_id)` asks yt-dlp where a song's format-140 audio can be played from (no download), through the shared rate limiter, and the app's player plays that address. RPC: `youtube.stream`. Checked live once against yt-dlp: the address answers range requests as `audio/mp4`. `youtube.stream` and `search.ytmusic` are answered from their own thread, so a slow YouTube lookup doesn't hold up the app's other requests.
- **Download when asked:** a new plan kind, `download` (`musicorg plan download <video_id>…`, and the app's Download button). No rip is behind it, so nothing is replaced and the fingerprint gate (rule 7) has nothing to compare; every other download check applies (format 140 only, AAC, bitrate, length), and a download that fails them isn't kept. The song gets its official details, lyrics and cover like any other, with `MUSICORG_SOURCE=youtube_music` and no `MUSICORG_MATCH`. These go to the main library because the owner clicked for each one; parked Fix A-2 is about *automatic* downloads, which don't exist yet.
- **Fix a song by hand:** a new plan kind, `edit` (RPC only). Title, artist, album, album artist, genre, year and track; a cover from a picture on the computer; lyrics typed or pasted.
  - Timed lyrics become the song's `.lrc` with their words in the tags. Plain lyrics go in the tags, and a `.lrc` that was there is set aside in `_Replaced/` as the wrong one. Empty text removes the lyrics.
  - A chosen cover is embedded and becomes the album folder's `cover.jpg`; a different one already there is set aside, because here the owner has chosen.
  - The file moves to the folder and name its new details give, keeping its `MUSICORG_ID`, so favourites and playlists follow it. Undo puts everything back.
  - Deviation: the owner's picture is a new kind of outside file the engine reads (rule 10 names only `copy_in` sources and scan inputs). It's read once, when the plan is made, never changed, and the prepared cover travels inside the plan.
- `queue.jobs` (RPC): how a batch's jobs ended, so the app can say why a download or an edit didn't work. `library.tracks` also gives `source_id`.
- **The app:** a YouTube Music page in the sidebar (search, play, Download, "In your library"), and Edit Details… on a song's right-click menu.
- 2026-10-01, late: the YouTube Music page has "Show 25 More" (the same search with a bigger limit; `search.ytmusic` now allows up to 100), and Recently Added is no longer capped at 200. The owner's design for the sidebar and Settings is written up in `docs/roadmap/0.2-app-layout.md`.
- **Not checked in the running app.** The owner asked for the app not to be opened and the Mac left idle (other work needed it), so these screens are compiled and the logic under them is tested, but nobody has clicked through them yet. To check: playing a search result (AVPlayer with YouTube's address), the Download button, and the Edit Details sheet.

2026-10-01, 5 pm. The owner's layout for the sidebar and Settings (`docs/roadmap/0.2-app-layout.md`), and a fix.

- **Fix: a song played from YouTube Music showed twice its length and went silent halfway.** Apple's player reads YouTube's format-140 stream as twice as long as the song. The app now trusts the length YouTube Music gives: the slider uses it, and the song ends there and the next one starts. Downloaded files aren't affected (yt-dlp repairs the container when it saves one).
- **Sidebar, to the owner's layout:** Library (with a "+" to add entries back, and "Remove from Sidebar" on each entry), Discover (What's New and Find as "coming" pages, Search YouTube Music, Downloads), Playlists (with a "+"), and a cog wheel for Settings. The owner's choice of Library entries is remembered.
- **Settings window** (the cog, or ⌘,):
  - *General:* downloaded songs go to **Discover Downloads** (the default: they stay out of the main library's lists) or **All Library**. This is parked Fix A-2 as a switch, done in the app: no file moves either way. The library folder is shown here too.
  - *Quality:* 128 kbps (256 is shown as coming), and **downloads per day**.
  - *Accounts:* YouTube, Apple Music and Spotify, each shown as coming.
  - *Lyrics:* **Find Missing Lyrics**, which runs the engine's `lyrics --missing` plan with a progress bar and a tally at the end.
- **Engine:** the daily download cap's default is now **250** (was 300), and it can't be set above 300, whatever `config.json` says. RPC: `settings.get` and `settings.set` (`daily_cap`). `library.tracks` also gives `source`, which is how the app knows a download.
- Fix, same day: the app opened only its Settings window, and quit when that was closed. The Settings scene had been put first, and the first scene is the one opened at launch. The main window is first again.
- Fix, same day: nothing under Library could be clicked. The rows were built by looping over their saved names, so the list took each row to be a piece of text, not a sidebar entry. They're built from the entries themselves now.
- The sidebar regrouped as the owner asked: Library, Media (Local Visualizer, YouTube Music), Discover (What's New, Find, Downloads), Playlists. Each group folds away and remembers it.
- Noted, not built: lyrics for a song being played from YouTube Music (see the layout plan).
- Not checked in the running app by Claude (the owner asked for the app not to be opened); the owner is trying each build themselves.

2026-10-01, 5:30 pm. **Fix A-1: the app feels right** (the owner's three notes). Measured before and after; the numbers are in `docs/KNOWN-ISSUES.md`.

- **Clicks and scrolling:** table rows have one fixed height (`FixedRows`), which removed the freeze on every click. A list's rows are worked out off the main thread, and only when its songs, the search, the sort or the play counts change, never because of a click. Covers load four at a time, give up their turn when their row scrolls away, and small ones are kept in the app's own cache folder so each is cut down from full size once.
- **Lyrics** no longer jump: every line keeps one size and weight, the line being sung is shown by brightness alone, and the view makes one smooth scroll per line.
- **Remembering where you were:** each page opened from the sidebar is kept, hidden, when another is chosen, so it comes back scrolled to the same place with the same selection and sort. What was opened inside a page (an album, an artist) is remembered page by page. The app reopens on the section it was closed on.
- Each list now has its own heading with Play and Shuffle, instead of buttons in the window's toolbar.
- `MUSICORG_STALLS=1` turns on a stall detector (`StallWatch`) that prints every freeze of 100 ms or more.
- The loading screen explains itself after 6 seconds (a possible macOS permission prompt, or new songs being read).

2026-10-01, 6 pm. The owner's notes on search and the lyrics panel, and signing.

- **Search is a button:** the search field is gone from every page's toolbar. A magnifying glass beside the sidebar button (or ⌘F) opens a search bar under the toolbar; Done or Esc closes it and clears the search. The YouTube Music page keeps its own search box.
- **The lyrics panel is no longer a fixture.** With lyrics switched on (the bubble button), the panel beside the library appears only while a song is on and its lyrics were found, and goes when there's nothing to show. It never appears beside Local Visualizer or the full-size now-playing screen, which show the lyrics themselves.
- **Lyrics for a song played from YouTube Music:** `lyrics.find` (RPC) looks them up the same way as for library songs (LRCLIB, then YouTube Music, with the length and version checks) and saves nothing. The panel appears when they arrive.
- **Signing:** `scripts/build_app.sh` signs with a certificate named "Music Organizer Dev" when the owner has made one (`docs/SIGNING.md`), so macOS remembers which folders the app may use instead of asking after every build. The owner made it on 2026-10-01; the next start was not held up.
- Checked in the running app: the magnifying glass and search bar, the panel staying away with nothing playing, a YouTube song bringing up timed lyrics, and Local Visualizer with no second lyrics panel.

2026-10-01, a little later. Two faults the owner found in the day's work, both from Fix A-1's own changes.

- **The YouTube results were squashed together.** `FixedRows` took the first table it came across, which could be another page's list, and gave it the song table's row height. It now only touches a table with several columns that fills exactly the space the helper fills.
- **Switching pages, and the lyrics panel opening, froze the app** (0.3 to 0.8 s per switch, measured). Three causes, found by profiling:
  - Pages kept alive were hidden with opacity 0 and reordered with zIndex. For an invisible view SwiftUI takes its AppKit views out of the window and puts them all back when it shows again, and a change of order does the same. Hidden pages are now moved far out of sight instead, and never reordered.
  - The lyrics panel was an inspector that slid in, making the song table lay itself out for every frame of the slide. It's now a plain column placed in one step.
  - Local Visualizer was rebuilt on every visit and blurred its backdrop at full window size. It's now kept like the other pages, and blurs a tiny picture before stretching it.
- Measured after: six switches between open pages gave one stall of 104 ms (before: a stall of 126 to 415 ms on every switch). With a song on, where the lyrics panel comes and goes and the table changes width, a switch still stalls for 120 to 185 ms. The first visit to a page still takes 0.3 to 0.5 s while its table is built.

2026-10-01, 6:20 pm. Lyrics tools in Edit Details, and columns the owner chooses (the rest of parked Fix A-3's list).

- **Find Timed Lyrics** (Edit Details): looks the song up by the title, artist and album typed in the sheet (`lyrics.find`: LRCLIB, then YouTube Music) and fills the lyrics box with what it finds. Nothing is saved until Save.
- **Sync by Tapping** (Edit Details): the song plays from the start, and a tap or the space bar as each line begins records its time (0.15 s is taken off each tap, for the ear-to-hand delay). "Back One Line" and "Start Again" correct mistakes. The timed text goes back to the lyrics box, to be saved like any other lyrics.
- **Columns:** a Columns menu on every song list shows or hides Artist, Album, Year, Genre, Quality, Added, Plays and Time (Genre, Quality and Added start hidden). Columns can also be dragged into another order. The choice is kept, and is the same for every list.
- Sync by Tapping has **−5 s** and **+5 s** buttons (owner, after trying it). Going back clears the lines tapped after the new position, so they're tapped again.
- Not checked in the running app beyond "the lists still draw": Claude's tools can't open menus or right-click, so the Columns menu, Find Timed Lyrics and Sync by Tapping are for the owner to try.

2026-10-01, 7:30 pm. **A song's video in the app's own player**, and a song that wouldn't start.

- **Fix: a YouTube song sat at 0:00, looking as if it was playing** (the owner's "Work Out"; other songs played, and so did this one a while later). YouTube now and then hands out an address it then refuses (HTTP 403; the engine's log shows the same on a download that worked at the second try). Apple's player doesn't announce an address it couldn't open, and the app wasn't watching for it.
  - The app now watches each item. When one fails, it asks for a fresh address and carries on from the same place, twice at most. After that it says so in the player bar ("can't be played from YouTube right now"), shows the play button again, and Play asks afresh.
  - The player bar shows its spinner while a song has stopped to wait for more of itself.
  - Checked by spoiling addresses on purpose (`MUSICORG_SPOIL=<n>` when starting the app: the first n addresses are made into ones YouTube refuses): one spoiled, the song starts by itself; three spoiled, the message; then Play, and it plays.
- **The song's official video, on the Local Visualizer** (and the full-window screen): a Cover / Video switch, and a menu of picture sizes like YouTube's (Best, then 1080p down to 144p; the choice is remembered).
  - Engine: `youtube.find_video(title, artist)` (one "videos" search on YouTube Music, kept for 30 days) and `youtube.video(video_id)` (the video's sound and its picture in each size the app can show, one yt-dlp look-up, nothing downloaded). RPC: `youtube.video`.
  - **Only the artist's own video counts:** one YouTube Music marks as official (`MUSIC_VIDEO_TYPE_OMV`), with the same title, the same version (a remix isn't the original; a remaster is) and an artist in common ("The" doesn't count: the library says "Notorious B.I.G."). Other people's uploads are never used, so many songs have no video, and the app says so and plays the song as usual.
  - YouTube serves picture and sound apart. The app joins one picture stream to the format-140 sound as a single item (off the main thread), so play, pause and seek act on both and they can't drift.
  - **While Video is on, the sound is the video's own**, not the library's file: a music video is often a different cut (an intro, a scene in the middle). It's off again each time the app starts.
  - A video as long as the song (within 2 seconds) keeps the song's place when switching, and its timed lyrics. Any other starts at its beginning, and the lyrics are shown without a lit line, with a note saying why.
  - Finding a video takes YouTube 5 to 12 seconds the first time. Turning Video on mid-song, the sound carries on until the picture is ready. With Video already on, the next song's video is looked for while the current one plays.
  - Not possible: above 1080p (YouTube's bigger pictures are VP9 or AV1, which Apple's player can't show here).
- `scripts/record_ytm.py` records "videos" searches too. ytmusicapi 1.12.3: a watch playlist's track has no `counterpart` (the song's video) without a sign-in, so the video is found by searching.
- **Looked at in the running app** (Claude, with the owner's library): a song from the YouTube page and three library songs; Video on mid-song and from the start; a song with no official video; 1080p and 360p; pause, a jump to 2:34, back to Cover; the retry and the give-up message. **Not checked: the sound itself.** Nobody has listened yet; the player reports it playing.
- Dates corrected: entries here and in the other notes that were dated 2 and 3 October were all written on 1 October.
- Fix (a test only): one queue test pretended it was 2 am on 1 October 2026 and paused its queue "until 8 am", then asked the real clock whether the pause still held. It began failing when that morning passed. Its pretend clock is now in the year 2100.
- Not built: saving a video (MP4). The owner has said where saved videos should show; it needs a change to rule 6 and the library contract first (`docs/KNOWN-ISSUES.md` → "Needs the owner's decision").

2026-10-01, 8:30 pm. Full screen for the video, and an "E" the owner can put right.

- **Full Screen** for a song's video: a button beside the picture-size menu, or a double click on the picture. The video takes the whole window and the window goes to macOS's full screen; play, pause, next, the position slider, volume and the size menu come up when the mouse moves and go away after three seconds; Esc or a double click brings the app back.
  - **Fit to Screen was built and taken out again the same evening**, at the owner's word: the video beside the lyrics was fine as it was.
  - Checked in the running app only as far as: the video filled the window and the controls hid themselves. Claude's test ran with the app in the background, where the window isn't sent to macOS's full screen, and then the owner said to stop. **Not checked: the real full screen, Esc, and the controls.**
- **Edit Details has an Explicit tick box** (`plan.create` kind `edit` takes `explicit`: true or false). The owner found a song marked "E" whose audio is the censored version. The mark on a rip is copied from the match on YouTube Music (which lists the explicit version first, the owner's own rule), and the engine can't hear which edit the owner's file is. Tested in the engine; not tried in the running app.
- **The owner's decisions on saving a video (MP4):** rule 6 may be changed to allow it, and the size saved is the one chosen in the player. Still to settle before it's built: `docs/KNOWN-ISSUES.md`.

2026-10-01, 9:15 pm. **Saving a video**, and a daily limit that can go to 500.

- **Rule 6 changed, with the owner's OK** (`CLAUDE.md`, and the contract's sections 1 to 3 and 6): a saved video is the one other thing a download may be. One H.264 picture stream, at the size chosen in the player (144p to 1080p), joined by ffmpeg to the format-140 sound without converting either, as an MP4. No fallback: a size YouTube doesn't offer that way goes to review.
- **Where a video lives: `Music/Videos/<Artist>/<Title>.mp4`** (the owner: "a separate folder of videos").
  - Deviation, for the owner to know: the folder is inside `Music/`, not beside it. Every file operation, guard, journal entry and undo in `fileops` works on `Music/`; a second top-level folder would mean changing that safety code and all its tests. Inside `Music/`, a video is covered by all of it from the first day. A top-level `Videos/` can still be done later as its own step.
  - A video is recognised by where it is. An artist who happens to be called "Videos" gets the folder `Videos (artist)`.
- **Engine:**
  - `youtube.download_video(video_id, dest, height=…, fps=…)`: yt-dlp fetches exactly that picture and format 140 and joins them (its own merger: a repackage). Queue only, like a song.
  - Plan kind `download` takes `videos` beside `video_ids` (`musicorg plan download --video ID:HEIGHT`). A video counts as **one download** for the pace and the daily limit (owner: songs and videos share the limit).
  - Checks before anything is kept: H.264 at the height asked for, AAC sound from format 140 at 100 kbps or more, the length YouTube Music gave within 2 s. Otherwise `video_format_unavailable` (a new review reason) or `duration_mismatch`, and nothing is kept.
  - Tags as for a song (title, artists, the first artist as album artist, source, id), with the video's own picture embedded as its cover. No album, no lyrics, no `cover.jpg`: those belong to the song, which is often a different cut.
  - `tags`: `.mp4` is read and written; `probe` reports a picture stream's codec and height (a song's embedded cover isn't one); the "nothing changed" hash of a video covers its picture data as well as its decoded sound.
  - The library scan (and so an index rebuild) finds `Music/Videos/`; an `.mp4` in a source folder is still never taken for a rip. Undo, tidy and Edit Details keep a video in `Videos/`; the lyrics and cover plans leave videos out.
  - `library.tracks`: `video` and `height`.
  - Fix found on the way: a track looked up by its id never had a picture, because a watch playlist calls it `thumbnail` and a search `thumbnails` (ytmusicapi 1.12.3).
- **The app:**
  - **Save Video** beside the picture-size menu on the Local Visualizer: saves the video that's playing at the size that's showing. It then says "Saved".
  - Saved videos are listed with the songs under **Discover → Downloads** (a film mark beside the title). With Settings → General on "All Library" they're listed under **Library → Videos** instead of among the songs. Videos never appear in Songs, Albums, Artists, Recently Added or Most Played.
  - A saved video plays with its picture on the Local Visualizer (Cover hides it; Full Screen works). Nothing comes from YouTube for it.
  - The sidebar shows the new Videos entry once without being asked; removed, it stays removed.
- **Settings → Quality, downloads per day:** a stepper in steps of 50, from 50 to **500** (it was a typed number, 300 at most). 250 stays the standard. Above 250 the window warns in orange that there's a high risk of YouTube refusing this Mac for some hours. Engine: `MAX_DAILY_CAP` is 500.
- **Checked for real:** one video (144p, 7 MB) saved into a scratch library from YouTube in 9 seconds, with the right streams, tags and cover; then undone. Apple's player, on its own, read that file's cover and played its picture, at the right length. **Not checked in the running app:** Save Video, the Videos list, playing a saved video there, and the stepper. The owner had the app open and had said to stop driving it earlier this evening, so these are for the owner to try.
- Not built: videos in the YouTube Music search page (a Songs / Videos switch was suggested; the owner hasn't said), and moving one download into the library by hand.

2026-10-01, 9:30 pm. The owner's notes after trying video and Save Video.

- **Fix: a remix got the original's video.** The owner's rip "Black Out Days R.mp3" ("R" is the owner's mark for a remix) is in the library as an unconfirmed copy whose title tag is the plain "Black Out Days", so the app asked for the plain song's video. The same for "Bones [Epic Remix]" and "Bad Habits (Leahy & Mack Remix)".
  - `youtube.video` takes the library song's `path`. The engine reads the song's version from its version tag and from the name of the rip it was copied from (`browse.version_tokens`), and `youtube.find_video(…, versions=…)` uses it: a remix only matches a video of that same remix, and a remix by nobody in particular matches none. The words of a known remix go into the search.
- **Fix: Save Video sat waiting for minutes.** It was queued behind a "Find Missing Lyrics" run of 1,098 songs started three minutes earlier: the queue ran jobs strictly oldest first. Now what the owner asks for one at a time and waits on (plan kinds `download` and `edit`) runs before the batches that work through the whole library. No change to `queue.sqlite`'s shape.
- **With Video on, a song starts at once** and its video takes over when it has loaded (owner: no waiting in silence). A video as long as the song takes over at the same place; any other starts from its beginning, as before.
- **"Cover" is now "Song"** on the Song / Video switch.
- **Leaving Full Screen:** Esc didn't work (it relied on an unseen button's shortcut). Esc is now caught by the app itself whenever the video has the screen, and the app, not the view, remembers that it put the window into macOS's full screen, so it reliably takes it out again. The Leave Full Screen button is bigger. **Not checked: Claude can't try full screen without taking over the owner's screen, and the owner was using the app.**
- **Download Song Too**, beside Save Video, for a song being played from YouTube Music: it downloads the song itself (sound only, with its album details), as the Download button on the YouTube Music page does. A song already in the library doesn't show it.
- Noted, not built (the owner's question): swapping a library song's audio for YouTube Music's (`docs/roadmap/0.2-app-layout.md`).

2026-10-01, 9:45 pm. Downloads you can see, move and try again; Columns in the menu bar.

- **A download shows at the top of Discover → Downloads from the moment it's asked for** (the owner's design): its name, song or video, and a bar that keeps moving while it waits its turn or downloads. When it arrives it becomes a row in the list below. One that ended without the song stays, in red, with **Try Again** and an **✕** to take it off the list; an ✕ on one still waiting cancels it before it starts.
  - The list is the engine's own (`queue.downloads`: the unfinished jobs of plan kind `download`), so it's still right after the app is closed and opened, and switching songs can't lose a download. `queue.dismiss` takes one off (it becomes `cancelled`); one that's downloading that moment is refused.
  - The bar doesn't show how far along a download is: the engine doesn't report that yet.
  - Download, Save Video and Download Song Too now return at once and read their state from this list.
- **Moving a download into the main library:** drag it from Downloads onto any Library entry in the sidebar, or right-click → **Move to Library** (and **Move Back to Downloads**, or drag it back onto Downloads). A moved song joins Songs, Albums, Artists and the rest; a moved video joins Library → Videos. No file moves: `listening.move` keeps the owner's choice in `state.json` (`"library"`), by `MUSICORG_ID`.
  - Only downloaded rows can be dragged; every other row is as it was.
- **Columns is in the menu bar: View → Columns.** It's off the top of each list.
- **Not checked in the running app** (the owner was using it): the Downloads strip, Try Again and ✕, dragging, and the View menu. The engine side of each is tested.

2026-10-01, 10:40 pm. Lyrics timed to the video, and a Swap Audio button with nothing behind it yet.

- **Lyrics that follow the video** (owner: most videos showed no timed lyrics). When a video takes over and the song's own timed lyrics don't fit it (the video has an intro or a scene), or the song has none, the app asks `lyrics.find` for lyrics by the **video's** length and id. LRCLIB keeps lyrics by length, and people time them to the music video's cut too; YouTube Music's own lyrics are asked second. Found, they replace the song's while the video plays, and the song's own come back with Song. Nothing is saved.
  - Checked against four real videos before building: all four had lyrics timed to the video's length (the first line at 0:09 for a video with a 9-second intro, at 0:36 for one with a long opening scene). YouTube Music alone had only untimed words for three of them. A fifth look-up got "try again later" from LRCLIB, which was busy with the owner's lyrics run.
  - The note "the lyrics aren't timed" now shows only when none were found for the video.
  - A saved video, which keeps no lyrics of its own, gets its lyrics the same way when it's played.
- **Swap Audio…** is on a song's right-click menu (owner: "build a swap button, its implementation comes later"). It explains what it will do and changes nothing. What must be true before a file is replaced is the owner's to decide; the questions are in `docs/roadmap/0.2-app-layout.md`.
- Not checked in the running app.

2026-10-01, 11 pm. A video's picture stopped while the song went on (the owner's report): not explained yet.

- **Seen:** in the owner's running app, a 1080p video sat on one frame for at least 12 seconds while the time and the lyrics moved on. The player reported nothing wrong. Minutes later another video in the same app was moving normally.
- **Ruled out:**
  - The video itself and its size: the same video at 1080p played outside the app three times without a gap (100 s, 75 s from the middle, 250 s straight), a new frame at every check.
  - YouTube's speed limit: a continuous request (how Apple's player asks) is served at about twice the stream's average rate (6.3 Mbit/s for a 3.2 Mbit/s stream), while 10 MB pieces arrive at over 300 Mbit/s. But this video's busiest 5 seconds need 1.9 times its average, so it never runs dry at that limit, from any starting point.
  - Two picture layers on one player (only the newest draws): the screen underneath was the Downloads list, which has none.
  - A busy Mac: the processor was 60% idle.
- **Not ruled out:** the picture layer losing hold after the window was covered or the app left and returned to; a hiccup in the picture stream's connection that Apple's player doesn't recover from when picture and sound are two joined streams.
- **Added, so it mends itself and says what happened:** the player counts new frames while a video plays. None for 3 seconds of playing, and it fetches the picture afresh from where the song is (a seek in place) and has the layer take hold of the player again; at most three times a video. Each time it writes a line to `~/Library/Caches/org.musicorganizer.app/player.log` (the app's own cache folder, not the library). If the picture freezes and that file has no line, frames were still arriving and the fault is in the layer.
  - The rule was tried against two minutes of real playback with a pause and three jumps: the longest gap between frames was 0.17 s, and it never fired.
- Also seen: YouTube Music's "official video" for one song is partly an upright phone clip. It's the artist's own upload, so the rule accepts it.

2026-10-01, midnight. **Discover, started** (the owner: "I'd like you to start working on Discover"). It was v0.4 and on `CLAUDE.md`'s "Not yet" list; the list now says it was started early, and what's still not built.

- **Engine: `discover` (new module) and `discover.suggest`.** Seeds in (the whole library, most played, the top artist, a playlist, a named artist, a genre; up to 8 together) and a count (1 to 500); ranked picks out, each with a one-line "why". Read-only: nothing is downloaded and no file changes.
  - Picks come from YouTube Music's **radios**: a song's radio (about 50 songs like it) for seeds made of the owner's songs, an artist's radio for a named artist (their own songs and similar bands'), and more radios started from that artist's songs when more is wanted.
  - Ranking: a song on several of the radios first, then artists the owner has a lot of (a small push, at most 16 places), then YouTube Music's own order. One artist gets a share of the page, not all of it, unless they were asked for by name.
  - Never suggested: a song already in the library (by YouTube id, or by title, version and artist, which also reads the name of the rip a copy came from), a candidate rejected in review, a song waiting in the download queue, the same song twice, and anything that isn't official audio.
  - It asks for 4 to 24 radios through the rate limiter. Measured on the owner's library, read-only: 7 to 10 s for 10 to 20 picks (4 radios), 14 s for 100 picks (9 radios). 500 picks wasn't timed; at 24 radios it should be under a minute. Answers are kept in the index's search cache (a radio for a week), so the same request again is immediate. `discover.progress` notes say how far along it is.
  - `shuffle` chooses which of the owner's songs the radios start from. The app sends the date, so a day's picks stay put until "Different Songs" is clicked.
- **`plan.create` kind `download` takes `candidates`**: tracks the engine gave out a moment ago. They aren't looked up on YouTube Music again, so a plan for 50 picks is made at once instead of in over a minute.
- **The app: Discover → What's New and Discover → Find** replace their "coming" pages.
  - What's New asks by itself the first time it's opened: 10, 50 or 100 songs picked from the whole library.
  - Find: start from an artist (or several, with commas), a genre, a playlist, the most played songs, the top artist or the whole library; 10, 50, 100, 500 or any number.
  - Both show a grid of cards: cover, title, artist, the "why" line, length. Click the cover to play it in the app (nothing is saved), Download for one song, a tick on each card and Download Selected for several. Several at once is a batch, so the plan is shown first (how many, about how long, how many days if it's over the daily limit) and nothing is queued until Download is clicked. Each card has an "open in" menu: a search for the song on Spotify, Apple Music or SoundCloud (plain links, no account or key).
  - Downloads land where the app's downloads already do: `Music/`, listed under Discover → Downloads.
- **Checked against the installed ytmusicapi (1.12.3), as `CLAUDE.md` asks:**
  - `get_watch_playlist(videoId, radio=True)`: 50 tracks, the song itself first, nearly all official audio, with `length` and no `isExplicit`.
  - An "artists" search result carries a `radioId`; `get_watch_playlist(playlistId=radioId)` gives about 100 tracks, a quarter of them the artist's own.
  - **`get_mood_playlists` fails on every genre page** (a KeyError inside ytmusicapi; the mood pages work). So the plan's "YouTube Music's genre lists" can't be used as written.
  - Genre playlists found by searching "featured_playlists" work, but the search returns all sorts in a different order each time ("Aussie Hip-Hop Golds", "00s German Rap Essentials"), and their tracks are mostly music videos, not official audio.
- **Deviations from `docs/roadmap/0.4-discover.md`:**
  - A genre starts from **the owner's own songs tagged with that genre** (the plan left "YouTube's lists, the library's tags, or both" open). Only with fewer than four of those does it use a YouTube Music playlist, choosing one named for the genre's hits where there is one. "Hip hop" and "rap" count as one genre, as do "R&B" and "rnb".
  - No `discover.enqueue`: picks are downloaded with the existing `plan.create` and `plan.apply`, so there's still one way in to the queue.
  - "Open in" is a menu of three names, not a row of logos, and there's no fourth service yet.
  - The time estimate comes with the download plan, not with the picks.
- **Not built:** the guided mode, the `Discovered/<Genre>/<Month>/` folder and its tag (a library-contract change, with the owner's open question on its layout), Last.fm, combining different kinds of seed in the app (the engine accepts it), and a way to say "not this one" to a pick.
- **A developer's check for the app:** `MUSICORG_SNAPSHOT=<folder>` runs the app unseen (no Dock icon, an invisible window) and saves pictures of its window, so a page can be looked at without touching the copy of the app in use. What's New and Find were looked at this way on a scratch library. **Not tried: any click** (Play, Download, the tick boxes, Download Selected and its confirmation, Find with results, the "open in" menu).
- `scripts/record_ytm.py` records the new requests (`radio`, `artist`, `genre`). `youtube._artist_key` is now `youtube.artist_key`.

2026-10-02, after midnight. **A download can be deleted** (the owner: "downloaded songs in discover should be able to be deleted").

- **Engine: a new plan kind, `remove`** (added to the enums). `plan.create` with `paths` plans it, and its job sends each file to the system Trash (`fileops.trash`, as the contract says deletes must), with its `.lrc`, and the album's `cover.jpg` when it was the album's last song; folders left empty are removed. The song also leaves the owner's favourites, play counts and playlists (`listening.forget`).
  - **Only a download can go this way:** a file tagged `MUSICORG_SOURCE=youtube_music` with no `MUSICORG_MATCH` (no rip behind it), which can be downloaded again. A song from the owner's own rips is refused, at the plan and again in the job.
  - Journaled like every change. Undo can't bring a file back from the Trash; it says so (`manual`), as it does for every trash.
  - It runs ahead of the bulk batches, like a download or an edit.
- **The app:** right-click a download (Discover → Downloads, or wherever it's listed) → **Delete…**, or "Delete N Downloads…" for several. It asks first. A download that's playing stops. The menu item isn't offered for the owner's own songs.
- Not tried in the running app (the owner asked for changes only, with the app left alone).

2026-10-02, 1 am. **Lyrics timed to the video** (the owner: "video/lyrics are completely off for 21 Questions… even if the video is 2-3 seconds longer. There has to be a method to make it effective"). Three lines of research ran side by side (the owner asked for two more agents): lining the recordings up by their sound, the video's own captions, and why today's way failed.

- **Why they were off.** A music video is rarely the album track second for second, and the app had two ways of coping, both wrong:
  - A video within 2 s of the song's length was taken to be the song, and the song's lyrics shown as they were. A video 2 s longer usually has 2 s of picture before the music, so every line was 2 s early.
  - For any other video, LRCLIB was asked for a record of the video's length. Measured on 13 official videos: it always has one, and of the 9 videos that really differ from their song it was wrong on 5 (by 2 s, 8 then 24 s, 9 then 29 s, 75 s). Most records "of the video's length" are the album's lyrics filed under another length.
- **What the videos really do** (measured from their sound): *21 Questions* starts the song 31.0 s in. *Work Out* 5.2 s in. *Lost Boy* leaves out 7.7 s and then 15.5 s of the song, so it needs three different shifts. *Breezeblocks* is the album track to within 0.14 s.
- **New: `videolyrics` (engine) and `lyrics.for_video` (RPC).** The song's lyrics, timed to the video that's playing. Tried in this order of trust:
  1. **The sound.** The video's audio and the song's are fingerprinted (Chromaprint) and lined up: for each moment of the video, which moment of the song is playing, or none. Each lyric line is moved to where it's sung in the video. A line the video leaves out is dropped; a part it plays twice has its lines twice; a scene with none of the song clears the line. Checked against the waveforms at 30 places on five real pairs: within 6 ms everywhere (lyrics need about 300). A cut point is found to about ±0.3 s. All 60 deliberately wrong pairings were refused.
  2. **The captions.** Most official videos carry the label's captions, one cue per sung line with the time it's sung in the video (10 of 13 tested; 1 more had usable automatic captions). The song's lyric lines are found in the captions and take their times. This times a video whose sound is another take of the song, and it checks way 1: where five or more lines in a row disagree with the label's captions, the song's own lyrics are badly timed there (one lyric file in circulation for *21 Questions* has its last forty lines crammed into fourteen seconds) and the captions place those lines.
  3. For a song with no timed lyrics at all: the label's captions themselves.
  4. A record on LRCLIB of the video's length, only if its times differ from the song's own.
  - When none works, the app shows the words with no line lit up, and says so. It never shows lines it knows are out of step: while the engine is working, and for a video it can't time, nothing is highlighted.
- **Cost.** For a library song: the video's sound is fetched once (about 4 MB, 0.2 s), fingerprinted (0.3 s) and lined up (0.05 s); with the captions check it took 2.4 s end to end the first time, measured through `musicorg serve` straight after the look-up the app makes to play the video. For a song played from YouTube Music the song's sound is fetched too: 8 to 14 s measured on its own; in the app it should be less, since the engine reuses the look-ups the app has just made, but that wasn't measured. The answer is kept in the index for 30 days, the fingerprints too, so the same video is instant afterwards.
- **YouTube now and then refuses an address it has just given out** (HTTP 403; seen twice in about thirty fetches). The fetch is tried once more with a fresh address, and a miss caused by YouTube not answering isn't remembered, so the next play tries again.
- **`youtube`** gained `sources` (a video's sound and caption tracks, in one look-up, or none if the video was asked about in the last five minutes, as it is when it's playing), `fetch_audio` and `fetch_captions`. **`fingerprint.fingerprint_bytes`** fingerprints audio held in memory (fpcalc reads it from its standard input), so nothing is written anywhere.
  - Found on the way: YouTube serves a stream asked for plainly at twice the speed it plays at (two minutes for a four-minute song). Asked for as a byte range in the address it takes 0.2 s; one range over about 10 MB is slowed again, so it's fetched in pieces of 8 MB.
- **The app:** the Local Visualizer asks `lyrics.for_video` when a video starts (and for a saved video played from the library). "Timing the lyrics to this video…" shows while it works.
- **To confirm with the owner (rule 8):** the engine now reads a video's whole audio from YouTube to fingerprint it. Nothing is saved, it goes through `musicorg.youtube` and the rate limiter, and it's once per video. It's the same bytes the app fetches to play the video. Rule 8 says "downloads happen only through the throttled queue"; this was built on the reading that a download is a file kept in the library. If the owner reads the rule the other way, way 1 has to go and the captions (way 2) remain.
- **What it can't do:** a video with its own mix or a live take and no captions; a video that plays the song 2 % or more fast or slow (none of the real ones did); a line that starts within about a second of a cut can land on the wrong side of it.
- Not tried in the running app (the owner asked for changes only). Tried for real through `musicorg serve` on a scratch library: the four songs above, as a library song and as songs played from YouTube Music.

2026-10-02, morning. **Karaoke: lyrics are lined up with a video only when asked** (the owner: timing every video that's played would spend requests on YouTube for videos nobody is reading the lyrics of; "next to download video… a Karaoke… when clicked it does anything possible").

- **By itself, the app now asks YouTube nothing for a video's lyrics.** When a video starts, `lyrics.for_video` is called without `full`: it gives lyrics already timed to that video (by Karaoke, on an earlier play), or a record on LRCLIB of the video's length that passes the check (its times differ from the song's own), or nothing. With nothing, it's as it was before last night: the song's lyrics stay, lit up if the video is as long as the song (within 2 s), unlit if not.
- **The Karaoke button** (Local Visualizer, beside Save Video, for a video from YouTube and for a saved one) asks with `full: true`: the sound line-up and the captions, as built last night. It shows "Lining up the lyrics…", then "Lyrics in time". Once done for a video the answer is kept for 30 days, so that video is in time by itself afterwards.
- One difference from before last night stays: the LRCLIB record "of the video's length" is no longer trusted on its length alone, since it was wrong on 5 of 9 videos.
- **Rule 8** (reading a video's audio to fingerprint it): the owner put the decision off. It now happens only when Karaoke is clicked.
- For the record: timing a video never counted against the daily download limit (that counts songs and videos saved through the queue). What it cost was 1 to 3 requests to YouTube the first time a video was played.
- Not tried in the running app: the owner's Mac was busy with another test, so only the engine's tests for this (34) and one build were run here, at low priority; the full suite ran in CI.

2026-10-02, 9 am. **Discover's guided mode** ("What music would you like today?": section 6 of `docs/roadmap/0.4-discover.md`).

- **The app:** Find has a **Guide Me…** button. It asks three things, one at a time, as a short conversation: what music (type a kind of music or an artist, or pick Surprise Me, What I Play Most, or one of six genres), just play it or download it, and how many (10, 25, 50, 100, 250, or any number to 500).
  - **Just play it** plays the picks from YouTube Music as a play queue and saves nothing.
  - **Download it** finds the picks, then says what it found and what it will take ("I found 237 hip hop songs… It takes about 2½ hours, paced so YouTube doesn't refuse this Mac"; and over how many days, if it's more than the daily limit). Nothing is queued until **Start** is clicked.
  - Either way the picks are also on the Find page afterwards, as if its own boxes had been filled in.
- **It adds no logic of its own**, as the plan says: the same `discover.suggest`, the same plan and queue. The one new thing is in the engine:
  - **A new seed kind, `typed`** (added to the enums): whatever was typed, without saying whether it's a genre or an artist. It's a genre if the owner has four or more songs tagged with it, or it's one of about sixty names genres go by. Otherwise it's an artist, if YouTube Music has one of exactly that name (one request, kept for 30 days). Failing both, YouTube Music's own playlists are searched for it. The answer's `seeds` say what it turned out to be, which is how the guide can say "hip hop songs" or "songs by Linkin Park and artists like them".
  - The names come first on purpose: there are artists called "Jazz" and "Pop".
- **Wording:** the plan's script says "weighted towards the artists you listen to most". The engine's ranking leans to the artists the owner *has* most of, so the guide says that.
- **Not tried in the running app** (the owner's Mac was busy with another test): no click, and nothing was asked of YouTube. Here: the engine's Discover tests (31), the app's own tests (32) and two low-priority builds. The full suite ran in CI.

2026-10-02, 9:30 am. **Downloads grouped by genre** (the owner's sketch: each genre named on the left, a box of its songs beside it, each line "Song Name - Artist - Date Added"), **and song lists whose columns stay put**.

- **Discover → Downloads** is now laid out as the sketch: a label for each genre (with how many songs), and beside it a box listing that genre's downloads, newest first, each with its name, artist and the day it was added. The genre with the newest download comes first; songs with no genre are last, under "No genre yet". Double-click plays; right-click is the same menu as every list (Edit Details…, Move to Library, Delete…); a row can still be dragged onto Library. The strip of downloads on their way stays at the top.
  - **This answers the plan's open question** ("genre then month, or month then genre?"): genre, with the date beside each song and no month level.
  - It's how the page is laid out, not a folder: the files stay where downloads already go (`Music/`). The `Discovered/` folder of `docs/roadmap/0.4-discover.md` is still not built; whether it's still wanted is the owner's to say.
  - Genres written differently are one group: "Hip-Hop/Rap", "hip hop" and "Hip Hop" are all Hip Hop (the first genre a tag names, whatever its capitals and hyphens), named the way most of the songs spell it. "Rap" stays its own group, as in the sketch.
- **A download now gets a genre tag.** YouTube Music gives none, so until now every download had none.
  - A song found by Discover takes the genre it was found under: the genre that was asked for (spelled as the owner's own files spell it), or the genre tag of the owner's song whose radio it came from. `discover.suggest` gives each pick a `genre`, and it travels with the pick through `plan.create` into the tag.
  - Any other download (and a saved video) takes the genre the owner's own songs by that artist are tagged with, the commonest one; downloads' own genres don't count towards that, so a guess can't feed on guesses.
  - With neither, it has no genre, and Edit Details… can give it one. Downloads made before today have none unless given one by hand.
- **Song lists: the columns no longer move about** (the owner: "it gets larger, and smaller depending on the input, and if it's accessing the library for the first time in that session").
  - The cause, seen in a picture of the list: a table starts every column at its "ideal" width whatever room it has (at the usual window size the Time column was cut off at the edge), and only shares the room out again when something next changes size. With three stretchy columns (Title, Artist, Album) the result differed from one opening to the next.
  - Now every column but Title has a set width, and Title's starting width is worked out from the room there is, so the columns fit exactly from the first moment and are in the same places in every list. As the window changes, only Title takes up or gives back the room.
  - Lost by this: Artist and Album can't be dragged wider or narrower any more.
  - A first try (changing the title's width as the window changed) moved the headings and not the rows; it was caught in a picture and replaced.
- **Checked:** both pages were looked at with the hidden copy of the app on a scratch library (three pictures: Downloads; Songs at the usual width; Songs after widening the window). Nothing was clicked, and the owner's copy wasn't touched. `MUSICORG_SNAPSHOT_WIDTH` was added to the developer's snapshot mode for the widening.

2026-10-02, 9:45 am. **How far along a download is.**

- **Engine:** the queue counts the bytes of the download that's running and `queue.downloads` gives each running one a `progress` (0 to 1). A video is two files (its picture, then its sound): they're counted as one, with the sound's size guessed from the video's length until it starts, so the share doesn't jump back. It's kept in memory by the process running the queue, so it's known when the app runs the queue (as it does) and not when `musicorg queue run` is used beside it.
- **The app:** the strip at the top of Discover → Downloads fills a real bar and says "Downloading… 42%", then "Checking and naming it…" once it has all arrived. The Download and Save Video buttons say the same percentage wherever they are (the YouTube Music page, Discover's cards, the Local Visualizer). It's read once a second, as before.
- A song is about 4 MB and arrives in a second or two, so this mostly shows on videos (a 1080p video is about 100 MB).
- **Not tried with a real download** (nothing was asked of YouTube: the owner's Mac was busy). The engine's counting and the app's wording are tested; the bar itself hasn't been seen moving.

2026-10-02, 10 am. **Find: several starting points together** (the plan's "seeds can be combined, e.g. Road Trip limited to rock, or two artists together").

- **The app:** Find's "Start from" row has an **Add Another** button. Up to four starting points, each its own row ("Start from… and from…"), each of any kind: a playlist and a genre, a genre and an artist, the most played songs and a playlist. A row is taken away with its minus. Find waits until every row has something in it. Only the first row is remembered from one day to the next.
- **How they combine:** the engine already took several seeds. The radios are shared between them in turn, and a song that turns up for more than one comes first. So "Road Trip and rock" leans to songs found from both, rather than strictly keeping only rock: nothing says what genre a song on a radio is, so a strict limit isn't possible.
- **Engine:** a pick found from two different starting points now says which: "On the radio for both Road Trip and rock songs" (it said "2 of your starting points").
- **Checked:** the three-row layout was looked at with the hidden copy of the app (started with three rows for the picture, then put back). The engine's test covers a playlist and a genre together with made-up radios. Not clicked, and not tried against YouTube.

2026-10-02, afternoon. **Download Automatically** (the owner: "a button of automatically download 10/25/50/100/250 songs from specific genre etc… you could fall asleep after asking for the download and wake up to 250 new songs").

- **Find → Download Automatically**, a menu of 10, 25, 50, 100 and 250 beside Find. It finds that many songs from the starting points in the boxes and queues every one, with nothing more to click. The picks land on the Find page, and a note under the boxes says how many are on the way, about how long it takes, and what the daily limit does to them.
  - It's the same `discover.suggest`, `plan.create` (kind `download`) and `plan.apply` as before; the app just doesn't stop between them. The click on the number is the owner's yes, and the batch is planned and journaled like any other (rule 5).
  - Asked for again from the same starting points, it starts from other songs of the owner's.
- **The queue starts again by itself.** `musicorg serve` used to run the queue until it stopped and leave it: at the daily limit, or after YouTube refused us, the songs still waiting sat there until the app was opened again or something else was downloaded. Now a queue that stopped until a known time is started again at that time. The clock is looked at every 30 seconds rather than slept through, so a Mac that was asleep then carries on when it wakes; and never sooner than a minute after it stopped.
- `queue.status` also gives `daily_resume_at`: when the next download may start, while the daily limit is reached. The app shows it above the waiting downloads ("That's 250 downloads in 24 hours, your daily limit. The rest carry on by themselves from 3:10 pm."), and the same for a pause by YouTube.
- `queue.dismiss` takes `{ "waiting": true }` in place of a job: every download that hasn't started is cancelled at once (`queue.dismiss_waiting`). The one downloading carries on.
- **Discover → Downloads with hundreds on the way** lists the one downloading, the next three in line and the first two that didn't arrive, and counts the rest ("and 243 more waiting their turn"), with how many are on the way and **Cancel Waiting…** (it asks first). A handful are all listed, as before.
- Nothing new keeps the Mac awake: the queue already does (`caffeinate -i`, since step 09a). The screen may still turn off.
- Checked: engine tests for the three engine changes; the app's words and the shortened list in its Kit tests (39 pass); the Find page, the note in each of its states, and the Downloads page with twelve made-up downloads waiting (a paused scratch library, so nothing was fetched) looked at in the unseen snapshot. **Not clicked in the running app, and no real batch was downloaded by it.**
- Found on the way: a long line of text with `fixedSize` beside a `Spacer` in that note left the whole page undrawn in the snapshot (sidebar and player bar included). The note now gives its text the room there is and lets it wrap.

2026-10-02, 4 pm. **Song lists keep their roomy rows, and the daily limit has a counter** (the owner, with two pictures: "the spacious grid… is how it starts, as soon as anything is clicked it goes super condensed. I like the spacious one"; and "a number readily available, keeping track of the YouTube daily limit… 1/250… green… orange… red").

- **The rows.** A song list opened with rows 34 points high and dropped to 24 at the first click, squashed together with the covers cut off. Fix A-1 (2026-10-01) set the table's row height once, to stop it measuring every row; SwiftUI puts its own height back whenever the selection changes, and nothing set ours again. `FixedRows` now watches the table's height and puts it straight back. This is what the owner meant on 2026-10-02 by "the grid… gets larger and smaller depending on the input": the fix that day (set column widths) answered a different thing.
  - Reproduced before the fix and checked after it in the unseen copy of the app, with a row selected by a temporary line (removed).
- **The counter.** The bottom of the sidebar shows downloads in the last 24 hours against the limit: "12/250 downloads today", with a dot. Green under three fifths of the limit, orange from there, red from 85%. Resting the pointer on it says what counts.
  - It's the engine's own count (`queue.status`: `daily_count` and `daily_cap`), the same one the queue stops at, so everything that uses the limit is in it: songs, saved videos, Download Automatically, downloads run from the command line. Playing and searching don't use the limit and aren't counted.
  - Kept right by asking again when a different download starts (a download is counted as it starts), when the queue's worker starts or stops, when the limit is changed in Settings, and once a minute, since a download leaves the count when it's a day old and nothing announces that. The engine reads it from the library's queue file; YouTube isn't asked.
  - No engine change.
- Not clicked in the running app.

2026-10-02, evening. **Import Playlists, first part: a YouTube or YouTube Music playlist by its link** (the owner: "let's start working on the Spotify/Apple Music login, and that gathers their songs on playlists, and then they can press automatic download to use the 250/500 limit a day… YouTube, as well"). Imports were on `CLAUDE.md`'s "Not yet" list (v0.3); the owner's request is the go-ahead, as it was for Discover, and the list says so now.

- **What all three services need is built**, with YouTube as the first source because it needs nothing from the owner: no sign-in, no key.
  - `imports` (new engine module, read-only): `import.playlist` reads a playlist from its link (public or unlisted, up to 1,000 songs); `import.find` says what each song is to the owner: `owned`, `queued`, `found`, `unsure` or `not_found` (new enums, in `ENGINE_API.md`).
  - Finding uses the rule the owner's rips are matched by (`match.match_item`): only its certain answer is `found`; a likely one is `unsure`, with one line on why, and is downloaded only if ticked. A song the owner has costs no search, and nor does a playlist entry that's already official audio. A music video in the playlist is swapped for the song itself (same artist, title and version; a video's length says nothing about the song's).
  - `plan.create` kind `download` takes `playlist_id`: each song joins that playlist of the owner's as it arrives (`listening.add_to_playlist`). A playlist deleted meanwhile is simply not joined.
  - `discover`'s owned-songs helper is shared now (`Owned`, `is_there`) and knows each song's id, so songs the owner already has go into the playlist at once.
- **The app:** Discover → Import Playlists. Paste a link, Read Playlist; the songs are listed with what was found for each (double-click plays what was found, saving nothing); **Download Automatically (N)** makes a playlist of the same name, puts the songs already owned in it, and queues the rest with nothing more to click. They count towards the daily limit like any download, and the sidebar's counter shows it.
- **Checked against YouTube Music for real**, on the scratch library: a 62-song playlist read in one go, a made-up playlist id answered with the plain "set it to Unlisted or Public" error, and the page looked at in the unseen copy (59 found, 2 not sure, 1 not found). **Not clicked in the running app:** Download Automatically on this page was only run in the engine's tests, with stand-in downloads.
- Known limits: songs join the playlist in the order they arrive, after the ones already owned, not in the original order. An account's own lists (Liked Music) can't be read without signing in.
- **Not built: Spotify, Apple Music, and signing in to YouTube.** What each needs from the owner is in `docs/ROADMAP.md` (v0.3).

2026-10-03. **Import Playlists: Spotify, after signing in** (the owner: "I have a Spotify Premium acc"; that's what Spotify requires of whoever registers the app).

- **`spotify`** (new engine module): the only place Spotify is talked to, and only to read.
  - **Signing in** is Spotify's Authorization Code with PKCE flow. `account.sign_in` starts a listener on 127.0.0.1 (port 36463, for five minutes) and gives the app an address at accounts.spotify.com to open in the browser; the owner signs in *there*, so their password never passes through the app or the engine. Spotify sends the browser back with a one-time code, which is exchanged for a refresh token. There is no client secret.
  - **What it may do** (the scopes asked for): read the owner's playlists, the ones they collaborate on, and Liked Songs. Nothing that changes anything.
  - **What's kept:** the owner's app's Client ID and the refresh token, in `accounts.json` beside `config.json` in the app's settings folder, written atomically by `config.py` and readable by this user only. Never the access token, never in the library or the repo. An answer that doesn't carry the sign-in's own `state` is turned away and the sign-in carries on waiting.
  - **Reading:** `import.playlists` lists the account's playlists, Liked Songs first; `import.playlist` (source `spotify`) reads one, fifty songs a request, up to 3,000. A playlist of someone else's that's only followed is listed but marked unreadable: since February 2026 Spotify gives its songs to nobody but its owner and collaborators. Podcast episodes and local files are left out.
  - Its songs go through the same `import.find` as a YouTube playlist's; here each song not already owned costs a YouTube Music search.
  - Errors are plain: not signed in, the sign-in ran out, Spotify refused (with the two usual reasons: no Premium on the app's account, or this account missing from the app's User Management), slow down, the port in use. No token, code or address is ever logged or put in an error.
- **The app:** Settings → Accounts has a working Spotify section with the three steps (open Spotify's developer page, create an app with the Redirect URI shown and a Copy button, paste the Client ID), Sign In with Spotify…, and Sign Out. Discover → Import Playlists has a YouTube link / Spotify switch; Spotify shows the account's playlists to choose from. The app only ever opens an address that is https at accounts.spotify.com. Settings now remembers its tab, and "Open Settings…" on the Import page opens Accounts.
- **Rules touched, at the owner's request for sign-ins:** `CLAUDE.md` rule 3's line for `config.py` now names `accounts.json` beside `config.json` (the Secrets section already put logins in the app's settings folder).
- **Deviation from "record a fixture":** nobody had signed in when this was written, so there is no recorded Spotify answer. The tests stand in for Spotify with answers in the shapes its documentation gives (read on 2026-10-03, after the February 2026 changes), and both the new and the old field names are read (`items`/`tracks`, `item`/`track`). **Not tried against Spotify itself:** the first real sign-in is the owner's.
- Checked: 13 engine tests (the whole sign-in through a real listener on this computer, renewing, every refusal, playlists, songs, RPC) and the Kit's; the Import page's Spotify side and the Settings section looked at in the unseen copy, signed out.

2026-10-03, later. **Profiles** (the owner: "Account Name, will be local, not sign in or anything. A new account removes songs and downloads and everything from the current library, allowing for a new person's music to be downloaded. Moving back to the other account will bring back all the music, settings they had… I don't want to mix our music… and we can also make a kids account").

- **A profile is a name and a library folder of its own.** Nothing online and no password. The app was already built around one library folder (its music, downloads, playlists, favourites and play counts all live in it), so a profile is simply another one: switching starts the engine on the other folder. Nothing is copied, moved or deleted by a switch, and two people's files can't mix because they're never in the same folder.
- **The app:** Settings → Profiles lists them, with Switch, Rename…, Remove from the List… (the folder stays where it is) and New Profile… (a name, and a folder suggested beside the library in use: "Library" → "Library (C)"; the engine makes the new, empty library with `library.init`). With more than one profile the sidebar shows whose music it is. What was there before profiles becomes the first profile, named after this Mac's user, and can be renamed.
  - **Settings per profile:** the app's own settings (sidebar, columns, the Find and Import boxes, lyrics options…) are put away when a profile is left and brought back when it's returned to. A new profile starts from the app's defaults. Window places and the list of profiles itself are the app's, not a profile's.
  - A folder can't be two profiles' library: choosing one that's another profile's is refused, with why.
- **Engine:** two small things, so that profiles are really separate and the limit really is the limit.
  - **Sign-ins belong to a profile.** The app starts the engine with `MUSICORG_PROFILE=<profile id>`, and `accounts.json` keeps each profile's sign-ins apart (`{"profiles": {"<id>": {"spotify": …}}}`). One person's Spotify is never the next person's. From the command line, with no profile named, it's the first profile.
  - **The daily limit is one count for the whole computer.** It used to be counted per library, so two profiles could each have had the whole limit. Now every download's start time is also kept in `downloads.json` in the app's settings folder, and each library counts its own and everyone else's (`queue.recent_downloads`). The sidebar's counter shows that one count.
- **Differs from the family-mode plan** (`docs/roadmap/1.1-family-mode.md`, 2026-09-30), which had profiles sharing one set of music files and only changing what's visible. The owner asked for separate music, and that's what this is. A kids profile today is just a profile: the plan's parent PIN, clean-first rule and explicit filter aren't built.
- **Rules touched:** `CLAUDE.md` rule 3's line for `config.py` and rule 2's list now name `downloads.json` too.
- Checked: engine tests (a second profile can't see the first's sign-in; two libraries share the count); the Kit's profile tests; and, in the unseen copy of the app on scratch folders, a real profile made and switched to (an empty library, made by the engine), then back (the first profile's 17 songs, playlist and favourite all there). **Not clicked in the running app:** the Profiles tab's buttons and the New Profile sheet were looked at, not pressed.

2026-10-03, after trying the app. The owner sent a batch: a playing error, a new layout for Downloads, Settings regrouped, Show More on Discover, a mark for songs heard to the end, an Up Next for YouTube Music, a new layout under a playing video, and copying a playlist to another profile. Done in that order, one commit each.

- **YouTube's refusals in plain words.** An age-restricted song showed yt-dlp's own message, written for people at a command line ("Use --cookies-from-browser or --cookies… See https://github.com/…"). The engine now says why in a sentence: "It's age-restricted: YouTube only plays it to someone signed in as an adult, and signing in to YouTube isn't built yet." Likewise a private video, members-only, not in this country, not out yet, taken down for copyright, a closed channel, or gone. The same words show when playing and in Downloads. (Getting past the age check needs a YouTube sign-in: later, at the owner's word.)
- **Discover → Downloads is two boxes: Videos and Songs** (the owner's sketch), each newest first, with a Videos First / Songs First switch that's remembered. The genre boxes are gone; a download's genre tag is still written.
- **Settings regrouped into three tabs**, as the owner laid out:
  - **Profile:** the profiles on this Mac (Switch, Rename, Remove from the List, Add New Profile…), then the profile's accounts, YouTube, Spotify, Apple Music and SoundCloud, each a row whose arrow folds open its instructions or sign-in. Only Spotify works so far; the others say "Coming". "Open Settings…" on the Import page opens this tab with Spotify folded open.
  - **Downloads:** where downloads show (Discover Downloads or All Library), the library folder (Select…), the quality (128 kbps; 256 says coming), and downloads per day (50 to 500).
  - **Lyrics:** Find Missing Lyrics, as before.
  - A tab remembered from before opens Profile. Messages that named the old tabs (the Spotify sign-in's, Downloads') name the new ones.
- **Show 25 More** under What's New's and Find's songs (the owner: "it shows 49 songs, not 50, because these radios didn't have more… should be able to click Show More… to continuously look for more"). Each press asks for 25 more from the same starting points, starting from other songs of the owner's each time, and none of the songs already on the page (`discover.suggest` takes `exclude`). If nothing new turns up, it says so.
- **A small red checkmark** beside a song from YouTube that's been played all the way through, on What's New, Find and YouTube Music (the owner's choice of mark). Remembered for good, per profile: `listening.heard` keeps the YouTube ids in the library's `state.json`, and `listening.get` gives them back as `heard`. A song only counts when it plays to its very end, as a play of the owner's own songs does.
- **Up Next and the YouTube Queue.** Each YouTube Music result has an **Up Next** button (beside its length and Download): the song plays after the one that's playing, after anything else put there the same way, or at once if nothing is playing. It also joins the **YouTube Queue**, which shows under YouTube Music in the sidebar while it has anything in it: the queued songs in order, each playable from there (the rest follow), downloadable, or taken out; Play and Clear at the top. Nothing in it is downloaded unless asked. It's kept with the profile's settings, so each person has their own. The play queue learned `queueNext` (tested in the Kit).
- **Under the cover or the video, as the owner drew it:** on the left, Song | Video and, one above the other, **Download Song**, **Download Video** and **Download Both**; in the middle, the title, artist, album and heart; on the right, for a video only, **Karaoke**, the picture size and **Full Screen**. Each download says "in your library", or how far along it is, instead of its button once it's done or on its way. Download Video with the song showing finds the song's official video first and saves it at its sharpest, up to 1080p; with the video showing, at the size showing. Download Song for one of the owner's own songs simply says it's theirs. (Save Video and Download Song Too, which were in that row, are these now.)
  - Checked in the unseen copy with a library song paused on the page. That copy's picture-taking stalls on the page's blurred backdrop, so the backdrop was left out for the picture only (a temporary line, removed).
- **Copy to Profile** (the owner: "if user C creates a playlist, it can be exported to user D, and it makes a copy of the songs"). Right-click a playlist → Copy to Profile ▸ D. Its songs are copied into D's library the next time D's profile is opened, by D's own engine, into a playlist of the same name there ("Road Trip (from C)" if D has a Road Trip already). C keeps its own; nothing is moved or deleted.
  - Engine: a new plan kind, **`share`** (`plan.create` with `source_root`, `paths`, `playlist_id`). The other library is only ever read: each song goes in with `fileops.copy_in` (checked against what was read), with its `.lrc`, and its album's `cover.jpg` if there's none here yet. It keeps its tags, its `MUSICORG_ID` and its place under `Music/`. A song already here, by `MUSICORG_ID` or YouTube id, isn't copied again; it just joins the playlist. Paths outside that library's `Music/` are refused. Journaled; Undo takes the copies out.
  - Why "next time D is opened" rather than straight away: the app runs one engine, for one library, at a time. A second engine for D would also start D's own waiting downloads.
  - Checked for real in the unseen copy on scratch folders: four songs of a playlist copied from one profile to another, with their lyrics files and covers, and the playlist there with all four. Songs that were downloads in the first profile show under the second's Discover → Downloads (where each profile keeps its downloads is its own setting).
- **The queue does local work first** (found while building Copy to Profile): an Edit Details, a Delete or a copy used to wait behind the owner's queued downloads, and at the daily limit, or while YouTube had paused us, it didn't run at all until the downloads could go on, which after a big Download Automatically could be hours. Now `edit`, `remove` and `share` jobs go first and run whatever YouTube's state.

2026-10-03, midday. The owner's second batch of the day, with pictures.

- **Leave Full Screen works.** It was at the top of the screen, where in full screen macOS keeps the top edge for its menu bar, which slid down and took the click; only Esc worked. It's in the bottom bar now, beside the picture size. Esc and a double-click still work. (Not tried in full screen here: the unseen copy can't go full screen.)
- **The Local Visualizer laid out as the owner drew it:** Song | Video above the picture, always in the same place; the song's name, artist, album and heart centred under it; beside the name on the right, Karaoke (and for a video, the picture size and Full Screen), or under it when there isn't room. The downloads are in a row when there's room and one above the other when there isn't. Before, the name was squeezed between the downloads and the video's buttons until it wrapped a letter at a time.
- **The sidebar keeps its width** (220 points); a page wanting more room can't squeeze it. Only the sidebar button hides it. Import Playlists moved below Downloads.
- **Karaoke on every song.** With the video showing, it lines the lyrics up with the video, as before. With the song showing, for a song with no lyrics or only plain ones, it looks for lyrics (LRCLIB, then YouTube Music; timed ones first) and keeps them: saved into a song of the owner's (an Edit, journaled), shown for a song played from YouTube. It says what it found under the name.
- **Queue on What's New, Find and YouTube Music.** A Q on each What's New and Find card, and "Queue" (was Up Next) on each YouTube Music row: a song joins the YouTube Queue and plays after the one playing; pressed again it comes back out, of the queue and of what's to play. Beside Play All on What's New and Find, **Queue (N)** shows the queue, where songs can be taken out.
- **The YouTube Queue page:** no Queue button on its own rows (just the time, Download and −). A song leaves the queue once it's been played, for **Played Already** beside Play and Clear: a list of them, newest first, any one played again with a click. Kept per profile.
- **YouTube Music rows show how often a song has been played** ("▶ 497M"), from YouTube Music's own search answer, at no extra cost (`plays` in the Candidate shape). The owner asked for the thumbs-up count: YouTube Music's search doesn't give it, and getting it would take another request to YouTube for every song listed.
- **Settings:** a **Play Options** tab: with Video chosen, play the song while its video loads (yes, as before) or wait for the video. And under Downloads, **Videos: always the highest quality available**: videos then play and save at their sharpest (up to 1080p), and the picture-size menu leaves the visualizer.
- Checked: the visualizer in the unseen copy, wide and narrow, song and video (the backdrop left out for the picture only, by a temporary line, removed); engine and Kit tests. Not clicked in the running app.

2026-10-03, about 1pm. The owner: "Add Deezer, Amazon music export file, Last.fm. Yes, show likes from YouTube." And the always-best-video setting split in two, playing and downloading.

- **Import Playlists → Deezer** (`deezer`, a new module): a public Deezer playlist or album by its link, with no sign-in and no key. The page's address, a share link (`link.deezer.com`, followed to the page; only Deezer's own addresses are accepted) or a playlist's number. Up to 3,000 songs, a hundred a request. Each song names its main artist only, which is all Deezer's lists give. Tried against Deezer itself: a 100-song playlist and a 14-song album, and four of the album's songs found on YouTube Music at once. A real share link wasn't at hand: if one doesn't lead straight to the playlist's page, the owner is told to paste the page's address instead.
- **Import Playlists → Amazon Music** (`playlistfile`, a new module): Amazon Music can't be read from outside and has no export of its own, so the way in is a playlist saved as a file by a service such as TuneMyMusic or Soundiiz. The reader takes any such file from any service: a CSV (or tab- or semicolon-separated) whose first row names the columns, found by name in any order (Title, Track name, Song; Artist, Artist name; Album; Duration in seconds, milliseconds or 3:45; Playlist name), a text file of `Artist - Title` lines, or an M3U playlist. A file holding several playlists lists them, and the app shows a menu to choose one. The file is opened read-only, at most 5 MB, and nothing of where it was is kept. No real Amazon export was at hand to check the column names against: every name such exports are known to use is looked for, and a file with none of them says what it needs. A Spotify export from Exportify reads too.
- **Last.fm** (`lastfm`, a new module): no sign-in and no password, but Last.fm answers only to an app with an API key, which the owner makes themselves (free, last.fm/api/account/create). Settings → Profile → Last.fm takes the username and the key (`account.connect`), asks Last.fm about the user first, and keeps both in `accounts.json` for this profile; `account.status` says only whether a key is saved, never the key. Two uses:
  - **Discover → Find → "My most played on Last.fm"** (seed kind `lastfm`): the radios start from the owner's most played songs there over the last six months (of all time, if that's fewer than four). One the owner has needs no search; up to 16 of the others are searched for. A much-played song the owner doesn't have is itself a pick ("One of your most played on Last.fm"). This is the "Last.fm as a second source" the Discover plan left to build, done as the owner's listening history. Last.fm's "similar tracks" lists aren't used: each pick from them would cost a YouTube search.
  - **Import Playlists → Last.fm:** Loved Tracks, or the most played over 7 days, a month, 3, 6 or 12 months, or all time (up to 1,000 songs), as a playlist.
  - Not tried against Last.fm itself: there was no key to ask with. The answers' shapes are from its documentation, with what its JSON is known to do allowed for (numbers as text, a list of one as the one thing).
- **A song whose playlist gives no length is found by its name:** a text file, a table without a length column and Last.fm give a title and an artist only. Before, the matcher's "length within 2 seconds" could never be met, so every such song would have been "not sure" and needed a tick. Now official audio of the same artist, title and version is enough for those, as it already was for a music video's entry; and "the length is different" is never given as the reason when there was no length. A song with a length (Spotify, Deezer, YouTube) is matched as before.
- **Thumbs up on the player page:** the count YouTube shows for the song that's playing from YouTube, or for its video while the video shows, beside the heart (a thumb and "900K"). It comes with the answer the app already asks for to play it (`likes` in `youtube.stream` and `youtube.video`, yt-dlp's `like_count`, checked against yt-dlp 2026.08.19 with one real song), so it costs no request. A song played from the library's own file has none: asking would cost a request a song.
- **Settings:** "Videos: always the highest quality available" moved to **Play Options**: it's about playing (the Local Visualizer's picture-size menu goes away). **Downloads** has its own "Always download the highest quality available": Download Video then saves the video at its sharpest (up to 1080p) whatever size is playing; off, it saves the size showing. Until it's set, it follows what the old single setting said. Songs still come in one quality (128 kbps); 256 waits for the YouTube sign-in.
- `account.sign_out` now answers with every service's state (as `account.status` does), and takes `lastfm`.
- **Deviations:** Last.fm was on `CLAUDE.md`'s Not yet list (under Discover); built at the owner's request, and that paragraph updated. A playlist file is a new kind of outside file the engine opens: read-only, like a scan's input (rule 2).
- Checked: engine tests (Deezer against recorded answers; Last.fm and the file reader against made-up ones), Kit tests; and in the unseen copy, the Import page's new tabs, the two Settings tabs, the Last.fm set-up steps, and the thumbs-up count beside the heart (a made-up count put in by a temporary line, removed). A Deezer album and a made-up CSV were read and their songs found on YouTube Music in a scratch library. Not clicked in the running app: choosing a file, setting up Last.fm, a real count on a playing song, the two settings.

2026-10-03, about 1:30pm. The owner, with a picture of the narrow player page: "I quite like this, it's all centred. Move full screen and karaoke under the heart. Same for songs." And options for the visualizer under Play Options.

- **The player page is centred, one thing under the next, at every width:** Song | Video, the picture, the name, the heart, then Karaoke (and for a video its picture size and Full Screen) in a row under the heart, then the downloads. Before, Karaoke and Full Screen sat beside the name when the window was wide, and under it only when narrow.
- **Lyrics make way.** A song with no lyrics no longer keeps half the page for "No lyrics for this song yet": the cover (now up to 560 points) or the video has the whole page. The page keeps its shape while the next song's lyrics are looked for, so the cover doesn't jump across and back at every song.
- **Settings → Play Options → Visualizer**, as the owner listed it:
  - "Videos: always the highest quality available" (as before).
  - **Always show lyrics**, yes or no. No: the cover or video always has the whole page. The lyrics button beside the volume slider switches the same thing while the Local Visualizer (or the big now-playing page) is showing; on any other page it still switches the lyrics beside the library.
  - **Show lyrics in full screen**, yes or no (no, as it was, until chosen). Yes: with a video on the whole screen, the song's lyrics take a column on the right and the video the rest; nothing is laid over the picture.
  - "Play the song while its video loads?" moved in here.
- **Settings → Play Options → Custom Visualizer**, marked Coming: "Which visualizer" and "Use the custom visualizer instead of the song or album cover". Both are switched off until the visualizer project (Particle Accelerator) is finished and added; nothing is behind them yet.
- Asked, not built: an **Artist page** (right-click a song → Artist Info, or an artist button on What's New, Find and YouTube Music: the artist's songs, background, coming concerts). The owner asked what I thought; the answer and the two decisions it needs are in `docs/ROADMAP.md`.
- Checked in the unseen copy, by temporary lines since removed: the page with lyrics, without, and with lyrics switched off; the full-screen layout with its lyrics column; the Play Options tab. Not clicked in the running app.

2026-10-03, about 2pm. **The Artist page** (the owner: "build the page, starting without concerts").

- **Discover → Artist**, under Find: type an artist's name, or get there from a song. It shows YouTube Music's own page for the artist: a picture, their background, subscribers, monthly audience and views; their best-known songs; **Show All Songs** (every song YouTube Music lists for them, up to 300, with lengths); their albums, and their singles and EPs, each opening to its songs; and **Fans Also Like**, each opening that artist's page, with a Back button.
- Every song there plays, queues and downloads like a YouTube Music row. The page says which songs the owner already has (by the song's name, version and artist, not only its YouTube id), how many of the artist's songs they have, and **Download Missing** fetches the rest of what's listed: the usual question first (how many, how long), and the daily limit applies.
- **Three ways in:** Artist Info on the right-click menu of any song (library songs, YouTube Music rows, What's New and Find cards; a song credited to several artists lists each); an artist button beside each YouTube Music row and beside the artist's name on each What's New and Find card; and the page's own box.
- **Engine:** `artist` (new module, read-only) and `artist.info`, `artist.songs`, `artist.album`; `youtube.find_artist` and `youtube.artist_page` (ytmusicapi's `get_artist`, checked against 1.12.3 and recorded for the tests). Two requests for an artist the first time (the name, kept 30 days; the page, kept a week), through the limiter. No key and no sign-in.
- **What YouTube Music calls things:** ytmusicapi names two of the counts `monthlyListeners` and (for related artists) `subscribers`; the page itself says "monthly audience" for both, so that's what the engine and the app call them.
- **Concerts aren't built.** The owner wants the next show, worldwide, and showed YouTube's "Event tickets" shelf under a video. Checked: a video's page does carry it, with no key. Whether to read that or use Ticketmaster's free API is written up in `docs/ROADMAP.md`.
- **Deviation:** the Artist page wasn't in the Discover plan; added at the owner's request, and `CLAUDE.md` says so.
- Checked: engine tests against recorded answers; Kit tests; and in the unseen copy with a real artist: the page, all songs, an album's songs, the lower half, and the cards' artist button. Not clicked in the running app: the right-click entries, Download Missing, Back.

2026-10-03, about 2:30pm. The owner: "Play options selected in settings should be permanent. They can be toggled off in individual pages, but reset after x amount of time to the settings preference. Toggling lyrics off from the base bar, near volume, doesn't automatically turn off always show lyrics in settings."

- **Settings are the standing choice; a page is switched only for now.** The lyrics button beside the volume slider no longer changes "Always show lyrics" in Settings (it did, since yesterday). On the Local Visualizer it switches the lyrics for now: the setting stays as chosen, and the page goes back to it by itself.
- **How long "for now" is** is a new first row in Settings → Play Options: "A change made on a page lasts" 5 minutes, 30 minutes (the standard), 1 hour, or until the app is next opened. Whichever is chosen, opening the app again always starts from the settings. Changing the setting itself in Settings takes effect at once and ends a page's switch.
- **Full screen has a lyrics button too** (in its bottom bar), which switches "Show lyrics in full screen" the same way: for now.
- The lyrics button's tip says which it is: as set in Settings, or switched for now and when it goes back.
- The lyrics beside the library pages (the same button, on any other page) are as they were: that isn't a Play Options setting, and stays how it's left.
- Checked in the unseen copy: the new row in Settings; a page switched for now (the lyrics went, the button dimmed, and the saved setting was untouched); and, with the time set to one minute, the lyrics coming back by themselves. Not clicked in the running app.

2026-10-03, about 3:30pm. Three changes from the owner, and a question answered.

- **Karaoke counts as a download now.** The owner asked whether lining lyrics up with a video "is counted as a YouTube download, correct?" It wasn't: Karaoke fetches the video's whole sound from YouTube (and the song's too, when the song is played from YouTube and isn't a file), which is as much as a download takes, but only the queue's downloads were counted. Now each whole sound Karaoke fetches counts as one against the daily limit (`queue.spend_download`), and shows on the sidebar's counter. A sound is fetched once and its fingerprint kept for 30 days, so the same video costs nothing the second time. With the limit used up, no sound is fetched: the video's captions are still tried (they cost nothing), and if they can't do it the page says the limit is why and when there's room again.
  - The caption under the player says so, in the owner's words: "…Karaoke lines them up. Uses 1 download from your daily limit." For a song played from YouTube it says 2 (the song's sound and the video's). The Karaoke button's tip says the same.
  - The worker and a request from the app can now both count a download at the same moment without one being lost (a lock around the count).
- **A new profile's library goes in the Mac's Music folder**, in a folder named after it: "Music Kids", "Music C". Before, it was put beside the library in use ("Main Music (C)"). A folder that's already there, or is another profile's, is never suggested: the next free name is ("Music Kids 2"). Choose… still picks any other folder. The libraries that exist already aren't moved by this: see below.
- **A child's profile:** a switch on the New Profile sheet, "This is a child's profile", and the same in a profile's ⋯ menu; a "Child" badge beside the name. It only marks the profile: what it will do (the owner: "most likely remove explicit songs, and not allow R18 songs") is still to be decided, and `docs/roadmap/1.1-family-mode.md` says so.
- **Asked, not done: moving the two existing libraries into the Music folder** ("All information about music will be moved… do you agree?"). Agreed for the libraries: each is one folder that holds everything about its music (songs, videos, lyrics, covers, playlists, play counts, its own records in `.musicorg`), so it moves whole, and on the same disk that's instant. The app's own small files (sign-ins, settings, logs) stay in the Mac's Library folder, where rule 2 puts them: they're the computer's, not the music's, and sign-ins shouldn't travel with a folder that may be copied. The move itself needs the app closed and the owner's word, so it waits for both.
- Checked: engine tests (the count, the limit, the captions still working at the limit), Kit tests, and the New Profile sheet and the badge in the unseen copy. Not clicked in the running app.

2026-10-03, about 4:30pm. **The Artists page, split down the middle** (the owner's drawing: "Mine" on the left, "Discover" on the right, one search box between them; "I'd give the Discover artist page about 70").

- **Library → Artists is now two lists side by side.** Mine: the library's artists, as before. Discover: the artists behind What's New's picks, the one with the most picks first (it asks for What's New's picks the first time, as that page would). The box above narrows Mine as it's typed; **Look Up** asks YouTube Music who goes by the name and lists them on the Discover side, with their pictures (`artist.search`, one request, kept 30 days).
- **Opening an artist gives both sides to them**, from either list:
  - **Mine, 30% of the page:** how many of their songs and albums the owner has, Play and Shuffle, and "Your Listening": times played, time listening, the most played song, where the artist comes among the owner's artists, last played, favourites, first added; then the songs with their play counts. For an artist the owner has nothing of, it says so. Plays are the ones this app has counted (a song played to its end, since 2026-10-01), so the numbers start small.
  - **Discover, 70%:** the artist's page on YouTube Music, laid out as it was. In a small window its header stacks and its song rows slim down (the Queue button is its symbol alone) so nothing is cut off.
  - The arrow goes back: to the artist before, then to the two lists. Esc does the same.
- **Discover → Artist is gone from the sidebar:** this page replaces it. Artist Info on a song, and the artist button on rows and cards, open it here. The library's old single-artist page (an album grid) went with it; the albums are under Library → Albums as before.
- An artist is the owner's "however it's written": "JAY-Z", "Jay Z" and "jay z" are one, as are "The Beatles" and "Beatles".
- **`scripts/move_library.py`:** moves one profile's library folder into the Mac's Music folder ("Music C") and tells the app and the engine where it went. The owner asked for C's library, and future ones, to live there; D's stays where it is while other work is being done on it. It refuses if the app is open, if the library is open in an engine, if the new folder exists, or if it would be a copy to another disk; and puts the folder back if the app's settings can't be updated. Tried on a made-up library and settings. Not yet run on C's library: the app had it open.
- A slip of mine, put right: the unseen test copy of the app shares the engine's settings folder with the real app, and making a scratch profile in it earlier today had left the engine's "last library" pointing at that scratch folder. It's back on C's library. The app always names the library it opens, so nothing went to the wrong place. Test copies now get a settings folder of their own (`MUSICORG_HOME`).
- Checked: engine and Kit tests; and in the unseen copy, the two lists, a search, an artist of the owner's and one they have nothing of, in a small window and a wide one. Not clicked in the running app.

2026-10-03, about 6pm. **Looks: Settings → App Layout** (the owner: the app is "a little too plain"; "Settings → App Layout: Apple Native Build, Warm Look … build a warm look idea you had"). The libraries stay where they are (the owner: "let's leave the music folders where they are"); `scripts/move_library.py` stays, unused.

- **Settings → App Layout** has the two looks, under the owner's names. **Apple Native Build** is the app as it was: macOS's own colours and type, light or dark as the Mac is set. **Warm Look** is new. The pages and everything on them are the same in both.
- **The Warm Look:** warm near-black surfaces (the sidebar a shade darker, the player bar a shade lighter), cream words, serif headings, macOS's orange as the highlight colour, and each page's main Play button filled with it. Always dark. A song table has plain lines between its rows: macOS's grey stripes don't sit on a warm page.
- **The glow.** In the Warm Look the top of the window, through the title bar and a page's heading, glows amber; while a song plays it takes the colours of that song's cover, left to right as they are on the cover. A dark cover still shows (its hue is kept and brought up to a set brightness), a white one doesn't glare, and a cover with no colour of its own (black, white, grey) gives the amber.
- **A look is put on when the app opens**, and a new choice shows the next time it's opened: Settings says so and has a **Reopen Now** button (it stops the music). The reason: macOS gives an app its highlight colour (a selected row, a ticked box, the ring round a text field) only as it opens; that was tried three ways. So the colours are fixed for as long as the app is open, and nothing has to redraw itself halfway.
- The look is the computer's, not a profile's (`appLook` isn't put away with a profile's settings), because switching profiles doesn't reopen the app.
- **How it's built:** the app had no colours of its own (about 190 uses of macOS's). There's now one place for them: `Theme` in the app, and `AppLook` and `WarmPalette` in the Kit, where a test checks the words can be read on every surface. Natively every value is macOS's own, so nothing changes there.
- The orange highlight is macOS's own setting for one app (`AppleAccentColor`, saved among the app's settings; nothing of the Mac's is touched). The Warm Look saves it and the native look takes it away.
- The unseen copy's pictures now show the whole window, title bar included, and a sheet that's up.
- Checked: Kit tests (60); in the unseen copy, the Warm Look on Songs, Albums, an album (also scrolled: its list stops below the title bar), Artists, What's New, Find, Downloads, Import Playlists, YouTube Music, Settings and a sheet; the glow at rest and from three covers. **The native look is unchanged:** eight pages pictured in the version before and in this one, with the same saved settings, came out the same to the pixel.
- Not checked: the unseen copy's window is never the front one, so the orange of a selected row, the filled Play button and the sliders weren't seen (only the orange lyrics button was); the Reopen Now button wasn't clicked (its wait-then-open step was tried on its own); the player page and full screen, which were dark with the cover's colours already. Not clicked in the running app.

2026-10-04, about 12:45pm. **Sharing the library with a phone player, at home.** The phone server was on the "Not yet" list. The owner gave the go-ahead on one condition: nothing private (no network address, computer name, pairing code, key or personal detail) on GitHub or the web. The phone player is a separate project; nothing here names it.

- **What the owner was promised**, and where it's kept:
  - **Off until they switch it on** (Settings → Sharing). The engine keeps no "on" of its own: the app asks each time it opens, and an engine nobody asked never listens.
  - **Read-only.** A phone can ask for the list and for files, and can pair. Nothing else. A whole sync leaves every file in the library with the size and time it had (a test checks it), and nothing is journaled, because nothing changes.
  - **Paired once, with a six-digit code** shown on the Mac. A code works once, for five minutes; five wrong codes and every code is refused for a minute.
  - **The home network only, and only while the app is open.** Only a caller with a private (RFC 1918), link-local or loopback address is answered; anyone else is dropped unanswered. No UPnP, and nothing is sent to the internet. The listener lives inside `musicorg serve` and goes when the app does.
- **`sharing`** (a new module): the computer's half of "format 1", which `docs/ENGINE_API.md` now describes in its own section 3. `GET /sync/v1/hello`, `POST /sync/v1/pair`, `GET /sync/v1/library`, `GET /sync/v1/files/<id>`, with the status codes and error words the phone expects.
  - **The list** is every song in `Music/` the index has, the saved videos, and the owner's playlists, with favourites and play counts from `listening`. Songs in Ogg or Opus are left out: the format has no name for them and a phone can't play them.
  - **Every id is a hash.** A phone never sees the library's own id for a song, a path, a YouTube id or a tag name. A song's ids are made from its `MUSICORG_ID`, so they survive a rename, a move and a retag; the library's id is made from when it was created, so it survives the folder being moved.
  - **A file needn't be a file.** A song's cover is the album folder's `cover.jpg` when there is one (one file for the album), else the picture inside the song; lyrics are the `.lrc`, else the plain lyrics in the tags; a video's cover is the picture inside it. Each has an id, an exact size and a version of its own.
  - **A file is never sent as something it isn't.** If it has gone, or been written again since the list was made, the answer is "not found", and the next list has the new version.
- **`browse`'s details are version 3:** the size and a version of the cover and the plain lyrics inside each file are measured when its tags are read, and kept in the index with the rest. So the list is made without opening a single song. **The first `library.tracks` after this update reads every file's tags once more** (as when the details last changed).
- **`devices.json`**, beside `config.json` in the app's settings folder, written by `config.py` the way `accounts.json` is (atomically, readable by this user only), for each profile. What's kept of a device's key is its SHA-256, so the file can't be used to pass for a device. A device says only what kind it is ("iPhone").
- **RPC:** `sharing.status`, `sharing.set`, `sharing.pair`, `sharing.stop_pairing`, `sharing.forget`, and the notification `sharing.changed`. No key is ever in an answer. A pairing code, a key and a caller's address are never logged (a test reads the log for them).
- **The app:** Settings → Sharing. The switch (off by default, and each profile's own), this Mac's address and port under it, Pair a Device (a sheet with the code and how long it still works), and the paired devices, each with Remove. The app announces the share with Bonjour (`_homemusicsync._tcp`, under the Mac's own name, `local.` only), through macOS's own `dnssd`: no new dependency, and macOS ends the announcement by itself when the app goes. The engine announces nothing, so it stays the same on Windows.
- **The secret check** (`scripts/check_secrets.py`) now also refuses a home-network address in a file or a commit message. The repository and its history have none.
- **Rules touched, at the owner's request:** `CLAUDE.md` records the go-ahead, the four promises and the privacy rule; rule 2's list and rule 3's line for `config.py` name `devices.json`; the "Not yet" list keeps only the Subsonic-compatible server.
- **Beyond the brief, for the privacy rule:**
  - A request must be sent to the computer by its home address, `localhost` or a `.local` name, must not carry an `Origin`, and a pairing request must be JSON. A web page somewhere else can't then use the share through a browser at home. It answers 403 `not_home`, an error word the format didn't have.
  - Two more error words: `unavailable` (the library couldn't be read just then) and `bad_request` (anything that isn't part of the format, such as an attempt to change something).
- **Checked:**
  - `pytest` and `ruff`, `swift build` and `swift test`. 35 new engine tests and 7 in the Kit. Every test's share listens on this computer's own loopback address only.
  - **End to end, in the iPhone simulator**, with the phone player built by its own command, against a scratch library of generated tones (six songs in three formats, one in Opus, a video, two album covers, a cover inside a song, timed and plain lyrics, two playlists, favourites, play counts):
    - The engine alone: nothing listening until asked; then answering on this Mac and at its home address; no key, a foreign name and an attempt to change something all refused.
    - An address typed into the phone: a wrong code refused in the server's own words, the right one paired, 15 files copied, six songs and the video on the phone with their covers, the lyrics' text as it is on the computer, both playlists, the favourites. A second sync after a new favourite and a new playlist: nothing copied again, the list brought up to date.
    - The app itself (the unseen test copy, on the scratch library): it announced the share, the phone found the Mac by itself, paired with the code on the app's sheet, and synced with nothing to copy (the engine had started again in between, so ids hold across that). Settings showed the newly paired device by itself. Quitting the app closed the port and ended the announcement. The page was looked at in both looks.
- **Not checked:** a real phone or tablet over Wi-Fi; a caller from outside the home network (tests only); the switch, Pair a Device, New Code, Done and Remove clicked by hand (the unseen copy can't be clicked: the switch came from a start-up argument, and the code from a temporary line that isn't in the commit); macOS asking about incoming connections (this Mac's firewall is off); the owner's own library, which wasn't touched, so how long the list takes for two thousand songs isn't measured; lyrics and the video on the phone's own player screens (not opened: they would have played sound); Windows, beyond CI.
- **Known:** a phone that forgets the computer and pairs again is listed a second time until the old entry is removed (a device says only what kind it is). A file's version is its size and time, so a song that's retagged is copied again at the next sync.

2026-10-04, about 3pm. **The custom visualizer: Visualizers 5, 7 and 8 on the Local Visualizer.** The owner asked for three of Particle Accelerator's visuals in the app now, with Visualizer 7 as the standard one. The roadmap had this waiting for Particle Accelerator's 1.0.

- **The app's first package:** Particle Accelerator, in `app/Package.swift`, pinned to one commit (it has no 1.0.0 to pin), used by the `MusicOrganizer` target only. `app/Package.resolved` is committed. CI fetches it from its public repo. It needs macOS 14 and Apple's own frameworks, and brings no packages of its own.
- **The page:** the Local Visualizer's switch is Song | Video | Visualizer. Visualizer plays the song itself and shows the visual where the cover would be, in the video's shape and place, with the lyrics in the narrow column a video gets. A video is still a video: the visualizer only ever takes the cover's place (so with Video chosen and no video to show, it's there if it's on). With nothing playing, the cover's place is as it was.
- **Settings → Play Options → Custom Visualizer:** the two rows that were marked "Coming" work. Which visualizer: 5, 7 or 8, and 7 until another is chosen. Use it instead of the song or album cover: No until it's turned on. The page's switch changes the second only for now (`switchForNow`), as the lyrics button does: Settings keeps the standing choice.
- **It only listens.** Particle Accelerator's listener adds a listening tap to what the app's one player plays and passes the sound on untouched. It writes nothing and uses no network. The app's rule that it never writes inside the library is untouched, and nothing in the engine changed.
- **The Kit:** `CustomVisualizer` (which are offered, the standard one, what's shown for a saved number) and `PagePicture` (what the switch says). Two new tests.
- **The owner's own looks came across.** They had tuned the three and pressed Set Standard, which keeps a standard in the Particle Accelerator app's settings only, so the library still had older ones. Asked, the owner chose to have theirs written into the library as its standards; that was done there the same afternoon, and this pin is that commit.
- **Deviations:**
  - **Earlier than the roadmap said,** at the owner's request. `docs/roadmap/0.2-visualizer.md` now says what was done and what's left for 1.0 (its settings panel in Settings, every finished visual, its version in place of a commit).
  - **The listener is given the player when a visualizer is first wanted,** not always when the app starts as Particle Accelerator's notes advise: when the app opens if the setting is Yes, otherwise when the page is first switched to Visualizer. An app whose owner never uses a visualizer then plays exactly as before. The cost, by Particle Accelerator's own measurement: switched to for the first time in the middle of a song, the song stops for about half a second, once.
  - **Drawn at Medium quality, not Auto.** Measured in Particle Accelerator that afternoon, off screen with a made-up loud reading, on the 2019 iMac: at High (which Auto means there), Visualizer 8 as the owner has it takes the graphics card about 18 ms a frame, and 60 frames a second allows 16.7; at Medium, 4.4 ms. Visualizers 5 and 7 take 5.9 and 9.4 ms at High. Medium is also the quality the owner tuned the three at.
- **Checked:**
  - `swift build` and `swift test` (69 tests), with the package fetched from GitHub at the pinned commit. `pytest` (1,497 passed) and `ruff`, though the engine wasn't touched.
  - In the unseen test copy, on an empty scratch library with settings of its own: Settings → Play Options shows the Custom Visualizer rows with Visualizer 7 chosen and "No"; the Local Visualizer shows the three-way switch; and with the setting on and Visualizer 8 chosen, the visual's stage was drawing in the page at Medium (its own frame-time line read 150,000 sparks at 1736×978 and 1.0 ms on the graphics card, in silence).
- **Not checked:**
  - **The picture itself in this app.** An unseen window's picture can't be saved off the graphics card, so what was seen is the stage's own report that it was drawing, not the sparks.
  - **Anything with a song playing:** the visual moving to music here, the switch clicked by hand, the half-second stop, a song played from YouTube or a video with the listener on, a saved video's sound with Visualizer chosen. The unseen copy never plays (it would take the media keys). The owner was told what to try.
  - Changing the setting in the Settings window by hand.
- **Known:**
  - No full screen for the visualizer, and which visualizer is chosen only in Settings.
  - Nothing about a visual can be changed here: its look is changed in Particle Accelerator, and arrives when the pin is moved.

2026-10-04, about 3:30pm. **CI's first run with sharing and the visualizer failed on two runners.** The two commits had been pushed together, and neither had been through CI before.

- **The Intel Mac couldn't build Particle Accelerator.** It has Xcode 16, where one of Apple's audio functions (`MTAudioProcessingTapCreate`) hands its result back differently than in the Xcode 26 on the owner's iMac. Put right in Particle Accelerator, which builds with either now, and the pin in `app/Package.swift` is moved to that commit. Nothing in this repo's own code changed for it.
- **Windows failed two sharing tests.** They wrote the song's `.lrc` as text, which on Windows turns each line ending into two, so the file was two bytes longer than the words it was compared with. The tests write it as bytes now. The engine was right: it sends a file as it is on the disk.
- **Checked here:** `swift build` and `swift test` with the new pin (69 tests), the sharing tests (35) and `ruff`. Neither failure can be reproduced on this Mac: the real check is the next CI run.

2026-10-04, about 4pm. **A copy keeps the version in its name** (the owner: "a song that has been found takes the found name; a song that has not been found keeps the name I had on it"; their example: "Lost Boy R" stays "Lost Boy R" until it's found, then becomes "Lost Boy (Radio Remix)").

- **What was wrong.** On 1 Oct, `plan adopt --unconfirmed` copied 1,062 rips into the library under their parsed titles. The parsed title has the version taken out on purpose, for matching, and nothing put it back or wrote `MUSICORG_VERSION`. 139 copies lost their version: the owner's rip "Come As You Are R" (R is their mark for a remix) became "Come As You Are", and the real original became "Come As You Are (2)".
- **The rule** (`LIBRARY_CONTRACT.md` section 2, a contract change the owner asked for):
  - A found song takes YouTube Music's title.
  - A copy named after its rip gets the clean title followed by every version the rip names, in the rip's own words: "Here (Lucian Remix)", "Still Here (Acoustic Version)". Brackets become round ones and junk such as "(320 kbps)" stays out.
  - **The owner's R stays as typed:** "Come As You Are R", "Done Wrong (R)". It is never written "(Remix)" and never dropped. (When the rip names the remix as well, "High Hopes (Filous Remix) R", the R isn't repeated.)
  - `MUSICORG_VERSION` says what the title says (`remix` for the R). It's now written for adopts, downloads and saved videos too, each from its own title.
- **The parser** keeps the words it takes out as a version (`Parsed.version_words`), and `normalize.full_title` puts them back. **Matching is unchanged:** the parser before and after gave the same artist, title, tokens and confidence on 4,256 parses, and every existing row of the test table is as it was. `normalize.parse_owner_title` reads a title the owner named, their R included; `parse_title` stays the reader for official titles, which never carry that mark. The owner's index was scanned before the words were kept, so a plan parses a rip's names again from what the scan stored (`scan.parse_again`): no rescan and no index rebuild, which would throw away the matcher's work.
- **Adopts** (`plan adopt`):
  - A copy named from its rip gets the full title and the version tag. A rip whose names weren't trusted (confidence under 0.8) keeps its own title and gets no version tag: a guess isn't written into a file.
  - A title fix is used as typed, and its version read from it ("Lost Boy R" gives `remix`; a plain title removes the tag).
  - A found song's version tag comes from the official title, not from the candidate's stored tokens. A candidate kept from a review row or a search has none, and that used to remove the tag from a song whose official title says remix.
  - An unconfirmed copy decided as only-copy with no fixes keeps the names it has: a title the owner corrected in Edit Details is no longer overwritten, and the file isn't moved. One exception: a title still exactly as the old rule wrote it becomes the full title, unless the owner typed those very words in Edit Details (the journal says so: see "A title the owner typed" below).
  - `plan show` marks a matched rip whose name says remix or live while the official title chosen for it names no version, and the summary counts them (`version_not_in_title`). The choice stands.
  - `apply` refuses an adopt plan made before today. **Make a new plan** rather than applying an old one.
- **The repair** (`plan tidy`): a copy still named after its rip, with no version tag, whose rip names a version.
  - Its title is still the one the old rule wrote: it becomes the full title, the file is renamed to match with its `.lrc`, and the tag is written. One journaled, undoable batch, through the same rename job as preferred names. The track keeps its `MUSICORG_ID`, so favourites, play counts and playlists follow it.
  - The owner changed the title by hand and it still shows the version ("Lost Boy R"): the tag only.
  - The owner changed it to one that names no version: left alone, and counted.
  - Copies with official details, copies the owner gave fixes for and downloads are never touched. This is decided from each file's own tags, never from the index's `match` column, which is empty for 811 older rows. The job checks it again right before it writes: a copy that was found between the plan and the job keeps its official title, even when that is the very title the plan saw.
  - A copy whose rip has a job waiting in the queue is left out (`rip_in_queue`): that job may be about to give it its official name. Run the queue, then plan again.
  - The summary counts each kind apart, each with its own line in the CLI: `versions` (a version put back), `renames` (a preferred name), `numbers_dropped` (a " (2)" no longer needed, which used to be counted under `renames` as a "preferred name"). What was left alone is counted by reason in `versions_skipped` and listed, file by file, in `versions_left`; `plan show` prints each as a `left` line with its reason.
  - A name already taken gets " (2)"; nothing is overwritten. The plan shows the " (2)" a file will get, whether the name is taken by a file already there or by an earlier line of the same plan, so no two lines of a dry run show one name. The originals pushed to " (2)" get their plain names back from a **second** `plan tidy`.
  - The rips aren't opened: the plan reads what the scan stored.
  - A rename job that stops part way is carried on when it runs again: after its tag write (it knows its own new title), and after its move (the journal says where the file went; the `.lrc` follows and the index is told). A title edited between the plan and the job ends `needs_review` and nothing is written.
  - A repair whose job was given up after its tag write (the title and tag are right, the file still has its old name) is finished by the next `plan tidy`.
- **One way to read a library title** (`browse.versions_of`): the version tag, plus what the title names, read by who named it (the owner's R counts in a title of theirs, never in an official one).
  - The lyrics lookup uses it, so a remix whose tag is missing is no longer given the original's timed lyrics.
  - The video lookup and Discover's "already have" use it. The rip's old name is now read only for a copy that is still unconfirmed and whose file names no version. Before, it was read for every copy for ever, which would have made a song the owner matched to the plain official track read as a remix inside the engine.
  - Owning "Melody R" no longer counts as owning "Melody".
- **Edit Details keeps the version tag in step with the title**: a new title sets it to what that title names, and removes it when it names none. That is the owner's way to put a wrong version right.
- **A title the owner typed stays** (`browse.typed_titles`). Taking the R off "Eyes On Fire R" in Edit Details leaves exactly what the old rule wrote: "Eyes On Fire", no version tag, a rip called "Eyes On Fire R". From the file alone the two can't be told apart, and the next `plan tidy` (or an only-copy decision with no fixes) would have put the R straight back. The journal can tell them apart: an `edit` batch wrote that title. So `plan tidy` leaves such a copy alone and counts it, the decision leaves its names alone, and the video lookup, the lyrics lookup and Discover no longer read the rip's name past it. An edit that was undone doesn't count. The journal is read once per plan; a lookup reads it only for a copy whose rip names a version its file doesn't.
- **Undo is refused, with nothing changed, when it couldn't put things back**, and says which batch to undo first:
  - **A renamed file's old name now belongs to something else.** After two tidy runs, undoing only the first would have moved the remix onto the original's name: it would have come back as " (2)" with its new title still in its tags, and gone missing from the app. A name counts as taken the way `fileops` counts it when it moves a file: anything of that name, a folder too, whatever its letter case.
  - **A later batch moved or renamed one of the batch's files.** Undo finds files by where the batch left them. Each file is now followed through the journal first. After the repair, undoing the 1 Oct batch would have found the *original* under the remix's old name, set that aside, and left the 140 renamed copies in the library. A file set aside or sent to the Trash since is simply "no longer there", as before, unless something else has its name now.
  - Also fixed: a song that undo brings back under another name (a restore onto a taken name) is now put in the index; and `undo --dry-run` no longer says of a file the batch retagged and then renamed that its tags "can't be restored" (it looked for the file under its old name before the move back): it says they will be, as the real undo then does.
- **An upgrade that stops part way never copies the rip in twice.** An unconfirmed copy being given its official details (or decided as an only copy) is retagged, moved, its `.lrc` moved after it, then the index is told. A job that stopped after the move and was run again looked where the old row pointed, found nothing, and copied the rip in a second time under a new id; moving the `.lrc` with the song (new in this change) added an ordinary way to stop there. Now the index is told the moment the copy has moved, the job run again reads its own batch's journal for where the copy was and finishes what goes with the move, and any copy of the owner's own audio that the index lists for the rip is carried on with rather than copied again.
- **A rip's name with nothing to read in it** ("(Official Video).mp3", a name of only symbols) no longer raises an error in the parser: it gives no title and no confidence, like any other name that can't be read. `plan tidy` and the video lookup read rips' names for copies whose rip isn't indexed, and would have stopped on one; so would a scan.
- **To run it** (not done: the app holds the library's lock, and this work never touched the real library): close the app, and run the queue after each `apply`. First `musicorg plan adopt --matched`, `apply`, `queue run`, so the waiting decisions go straight to their official titles; then `musicorg plan tidy`, `plan show`, `apply`, `queue run`; then `plan tidy`, `apply`, `queue run` once more. Checked read-only, with this code, against a copy of the index and of the files' tags: parsing the 1,890 rips' names again gives the stored title, artist, versions and confidence for every one; the first `plan tidy` retitles 140 copies and tags 1 more ("Lost Boy R"), and leaves 2 alone whose rips' names weren't trusted; two pairs want one new name ("Solo Dolo R", "I Wanna Go To Hell R") and the second of each is planned as " (2)"; the second run gives 18 originals their plain names back. The dry run on the real library is still the first real check.
- Deviations from the design (`docs/KNOWN-ISSUES.md` has what is left):
  - The owner's R is kept as typed, not written "(Remix)" (the owner's decision, 4 Oct).
  - `full_title` gives nothing, not the stripped title, for a parse that has tokens but no words (one stored by an older engine), so the mistake can't be repeated silently; plans parse the names again first.
  - The version tag is read back from the title being written, not copied from the parse. For a rip whose tags say "Here (Lucian Remix)" and whose file is "Here R", the tag is `remix:lucian`, as the title says, not that and a second nameless remix.
  - An upgrade is carried on after a stop between its tag write and its move (it used to copy the rip in a second time), and moves the `.lrc` with the song.
  - Timed lyrics are **not** set aside by the repair. The design proposed it; the owner hasn't decided, so a `.lrc` simply moves with its song.
  - The repair skips a rip whose names weren't trusted, and counts it, rather than writing its tokens.
  - A hand-changed title counts as showing the rip's versions when it names the same kinds of version (a remix, a live take), not the same tokens: a rip's tags and file name can name one remix twice.
  - The rip's name is read only when the file names no version in its tag **or its title**, which is a little narrower than "no version tag". Discover works from the index, which doesn't hold the version tag, and the tag is written from the title, so the two tests agree.
  - The lyrics lookup gets the same reading as the video lookup, the rip's name included for a copy not yet repaired.
  - Undo refuses rather than following the file to " (2)". Following it would need `fileops` to learn where a file landed so its tags could be restored there; refusing needed no change to `fileops`. It is strict: a `.lrc` or a cover whose old name is taken refuses the undo as well, and so does a later batch having moved any of the batch's files. That second refusal goes beyond the repair and holds for every kind of batch: batches that build on each other are undone newest first.
  - `renames` in the tidy summary no longer includes a file that only loses its " (2)": those are `numbers_dropped`.
  - `apply` and the jobs find a rip's copy through the index's rows for that rip and the batch's journal, not only through a row still marked unconfirmed. A rip that is decided again after its copy was upgraded has that copy retagged, never a second one made.
  - A file with a " (2)" that only needs a tag change keeps its name when the plain name belongs to another song. It used to try for the plain name and land on " (3)". A numbered name is also recognised when the index and the naming rule spell its folder in different letter case.
  - `plan show` says `retag` for a tidy operation that changes tags and moves nothing.
  - A tidy rename is also carried on after a stop that comes after its move, which the design left as a known weakness.
- No new enum value, plan kind or `fileops` operation, and `naming.py`, `tags.py` and `fileops.py` are unchanged. `parsed_json` gains `version_words` for rips scanned from now on; the index's version is the same. New in the tidy summary: `versions`, `numbers_dropped`, `versions_skipped`, `versions_left`. New in the adopt summary: `version_not_in_title`.
- Checked: 1,936 tests pass on the iMac with the day's other work merged in (1,448 before this change) and `ruff check` is clean. The Windows and Linux runners run it when it is pushed. New tests cover the parser's table with its full titles and the round trip back; the report itself (a remix and its original each keep their name); the repair with its `.lrc`, a favourite and a playlist, the second and third tidy; what the repair leaves alone; a stop between the tag write and the move; taken names; undo of each; the undo that is refused and the order that works; a repaired copy upgraded when it's found; the lyrics lookup's versions; Discover's "already have"; Edit Details both ways. After a review of the change, also: an upgrade stopped after its move, at its `.lrc`, and in its last steps (one copy each time, and undo); a copy found between a tidy plan and its job; a version taken off by hand staying off; the undo of an older batch after the repair, of a tag-only repair, and with a folder, another letter case, a `.lrc` or a cover in the way; the dry run of an undo; the lyrics lookup itself with recorded answers; names Windows can't hold, a title too long for its version, two names that differ only in letter case; a saved video's version tag. Each new behaviour was also broken on purpose in a scratch copy to see that a test notices (28 breaks, all noticed). **Not run on the owner's library**, and not looked at in the app (no app change was needed: it shows the title tag).

2026-10-04, about 5pm. **A pasted link that scores low is candidate 1, as its message says** (seen on the owner's library today: twelve songs that couldn't be accepted).

- **What was wrong.** A review row with the decision `url` has its link scored against the rip. Under 0.60 the item stays in review (`url_low_score`) and the owner is told "… it's candidate 1 on the next export." It wasn't. The pasted track was stored first, but the index gives an item's candidates out by score, so it came after everything that scored more, and with three better candidates it wasn't on the row at all (a row has room for three). It couldn't be accepted, and pasting the link again gave the same message, for ever. The owner's example: the rip "Kygo / Sexual Healing" and the link to Marvin Gaye's "Sexual Healing (Kygo Remix)", 0.50, behind candidates at 0.69, 0.60 and 0.60. Step 07 meant it to be candidate 1 from the start; its test had no other candidate beside the link.
- **Now the pasted track is first**, whatever its score, and shown with its real score: `cand1` of the next `review export`, first on the review page (at once, in the answer to the click), and first in `review.list` and in `review.decide`'s answer.
- **`accept` takes it** like any candidate 1 (the spreadsheet's `accept`, the page's "Use this", `review.decide` with `accept`): the item becomes `matched_user` with that video. It's the owner's own decision, so no score is checked, as for every other candidate 1. Replacing is as it was: a download still has to pass the fingerprint gate.
- **How long it stays first:**
  - until the owner decides the item, whatever the decision;
  - or rejects that candidate: `reject:1` takes it out like any other, it's never proposed again, and the item is classified again from what's left, in score order;
  - or pastes another link that's on YouTube Music: the new one is first, and the old one stays as an ordinary candidate, by its score.
  - Rejecting a different candidate leaves it first and the item as it is. Pasting the same link again changes nothing and adds nothing. A link that isn't on YouTube Music (`video_unavailable`) leaves the earlier link first.
  - The matcher doesn't end it either: `match --recheck` and `match --rescan` leave an item alone while its pasted link waits (below).
- **How it's marked.** `"pasted": true` in that stored candidate's payload (`index.PASTED`), put on and taken off only by `review`. `Index.candidates()` and `Index.all_candidates()` give a marked candidate out first and leave the rest as they were: the best score first, equal scores in the order they were stored. There's no new column, so the index's version is the same and nothing is upgraded; an engine from before this change reads the same index and simply orders by score.
- **Everything that reads the order** was looked at:
  - `review export`, the review page's lists and its answer to a decision, `review.list` and `review.decide`: the pasted track first, which is the point. "Candidate 1" means the same in all of them, so `accept` takes what the owner sees. The fingerprint column and `fingerprint` are about candidate 1, as before.
  - The export still sorts review rows by their candidate 1's score, and the page's "Real doubts" list too, so an item with a pasted link comes at the end of them.
  - The report's CSV shows the pasted track as that item's candidate.
  - `plan replace`, `plan adopt --matched`, the lyrics and cover plans and the AUTO sample read the candidates only of items that are matched, replaced or copied in. A mark is only ever on an item still in `review`: every decision takes it off, and nothing else moves a marked item out of `review`. So none of them can meet one.
  - `match --recheck` and `match --rescan` skip an item whose pasted link is waiting (below). For every other item `--recheck` reads the stored candidates and puts them in score order itself, as before.
- **Matching is unchanged for every item with no pasted link.** `pipeline.py` wasn't touched. `match.py` gained one check, which only an item with a waiting pasted link meets (below). Checked by running one library through the code from before and after, and again after the review's changes: twelve rips (AUTO, review, an explicit and a clean version, a remix, an artist under another name, not found, a link that scores well), every kind of decision with each sheet imported twice, a recheck, an artist's other name confirmed, an AUTO match rejected, and a rescan. Item states and reasons, every stored candidate, the export, the report, `state.json`, and the `replace` and `adopt --matched` plans came out the same to the byte, clock times aside. The one difference is the new `waiting: 0` in the summaries of the recheck and the confirmed name.
- **The matcher leaves an item alone while its pasted link waits** (`match.link_waiting`). `match --recheck`, `match --rescan` and confirming an artist's other name on the review page (which rechecks that artist's items) don't touch such an item: its state, reasons and candidates stay exactly as they are, nothing is searched for it, and the link is still first. Both commands say how many they left (`waiting` in their results; a line in the terminal; the page's message after a name is confirmed). When the owner has answered (a decision, a rejection of the link), the matcher takes the item again as it does any other. This is what keeps "first until the owner decides" true: the review page asks about the artist's name right after a pasted link is used, and a yes used to drop the pasted links of that artist's other songs without a word.
  - No mark can be left on a list the matcher makes: it stores only rows it made afresh, which never carry one, and it only makes a list for an item that has no waiting link.
  - One exception: a link the fingerprint gate already found `different` for the rip isn't waiting. It's never proposed for that rip again (step 09b), so the matcher takes the item and the link goes.
  - **`index rebuild` forgets a pasted link**, as it forgets every candidate: the index is a cache. After `match` the list is the best three by score with nothing put first, even when the search finds that very video again, and the link has to be pasted once more. A pasted link was never in `state.json` (step 07: it isn't a decision, and a recorded `url` would turn into `matched_user` on a rebuild), and that hasn't changed.
- **`&amp;` in a name** (the same messages were reported with `Pharrell &amp; Rosco P. Coldchain` and `Macklemore &amp; Ryan Lewis`). **Not found in the engine, and nothing was changed for it.**
  - The recorded answers say the engine never receives one. The recorded answer for a link (`get_watch_playlist`, ytmusicapi 1.12.3) names "Michael Franti & Spearhead" with a plain "&". Across all 95 recordings (searches, links, radios, albums, videos, playlists, artist pages) there are 200 names and titles with a plain "&" and not one web entity.
  - ytmusicapi passes YouTube Music's text on as it is, and so does the engine: the CLI prints the message, the page shows it as text, RPC sends it as JSON. So the `&amp;` was most likely added by whatever showed the message afterwards.
  - The two songs themselves weren't checked: that needs the network, which this work didn't use. To settle it, record one (`scripts/record_ytm.py watch -- <the link's id>`) and read the name in the file.
  - Two tests keep watch: one on the recorded link, and one that fails if any recording ever carries a web entity, and says where to decode it then (the gate: `youtube._from_track` and `_names`).
- **On the owner's library** (not done: this work never touched it): import the sheet with the twelve links again, or paste each on the review page. Export, and type `accept` on those rows (on the page: "Use this" on the first candidate).
- Choices made here, for the owner to change if they're wrong:
  - The mark is kept in the index, with the candidate, not in `state.json`. That is the smallest change, and it's why `index rebuild` forgets a pasted link (`docs/KNOWN-ISSUES.md`).
  - `match --rescan` doesn't search again for an item with a waiting link. Accept or reject the link first if the item should be matched afresh.
  - A link that isn't on YouTube Music doesn't push an earlier pasted link from the front: nothing came to take its place.
  - The message is word for word as it was. It's true now.
- **After a review of the change**, four more things were put right:
  - **The sheet with the links can be imported again after the accept.** A `url` row whose link scores low used to put the song back in `review` in the index even when that very track was already the owner's decision, so it dropped out of `plan adopt --matched` and `plan replace` until the accept was imported again (the engine did this before today's change too). Now such a row changes nothing: the song stays `matched_user`, counted as unchanged, with no message. A low link for a *different* track is still only a suggestion.
  - **Pasting a link the owner rejected before takes the rejection back.** The owner's newer word wins: the track comes off `rejected` in `state.json` and is an ordinary pasted link from then on. Before, it was shown first but dropped again by the next rejection of anything, and accepting it stored only the row's few details (no album) while it stayed on the rejected list.
  - **A pasted link is scored with the artist names the owner confirmed**, as the matcher scores a candidate. Before, a link could be called "below 0.60" when the matcher itself would score the same track above it (0.35 against 0.70 for a rip filed under a name the owner had confirmed as the track's artist).
  - **The matcher no longer forgets a waiting link** (above). As first built, a new match kept the pasted track only if it was among the best three by score.
- No new enum value, no new index version, no new dependency. New in the Candidate shape: `pasted`. New in the summaries of `match` and `match --recheck`: `waiting`. `ENGINE_API.md` says all of the above under "paste a link", and in the `match`, `review export` and `review import` rows.
- Checked: 1,966 tests pass on the iMac (1,936 before) and `ruff check` is clean. New tests: the stuck case (three candidates above the link; the next export has it as `cand1` with its low score; `accept` gives `matched_user` with that video, and a plan would fetch that video); the same link twice; another low link; a link that scores well after a low one; a dead link; `reject:1`; rejecting another candidate; deciding another way (a candidate, skip, only copy, an `accept` from a sheet exported before the paste); the sheet with the link imported again after the accept, twice, with `plan adopt --matched` and `plan replace` still taking the song; a rejected link pasted again, low and high, and what an older engine could have left on the rejected list; a link scored with a confirmed name; the review page and RPC, order and accept; a recheck, a rescan and a confirmed name leaving a waiting item alone, and what the terminal and the page say; the gate's exception; a rebuild; the order itself in the index; an export of items with no pasted link compared, cell for cell, with what the code wrote before; and the two for `&amp;`. Each new behaviour was also broken on purpose in a scratch copy to see that a test notices (14 breaks at first, 20 more after the review, all noticed). **Not run on the owner's library**, and not looked at in the app (it has no review screen yet).

2026-10-05, about midday. **Visualizer 8 as the owner set it last, and a choice of quality for the visualizer.**

- **Visualizer 8's newer standard.** Late on 2026-10-04 the owner changed four of its settings in Particle Accelerator (only the strongest pitches show, in a darker picture with hardly any glow and corners as dark as they go), pressed Set Standard and locked it, and asked for it here. As before, that was kept only in that app's settings, so it was written into Particle Accelerator's library, and the pin in `app/Package.swift` is moved to that commit. The lock is for Particle Accelerator's own controls panel; nothing here shows one.
- **Settings → Play Options → Custom Visualizer → Quality** (the owner: "It can stay at medium, but offer the choices"): Auto, Low, Medium, High and Ultra, which are Particle Accelerator's own five, in its menu's order. Medium until another is chosen. Like the other Play Options it's each profile's own.
  - A higher quality draws more sparks and a sharper picture. On the 2019 iMac, Visualizer 8 drops frames at High (and Auto means High there), which is why Medium stays the standard.
- **The Kit:** `CustomVisualizer` also says which qualities are offered, the standard one, and what's used for a saved name. One new test.
- **Checked:** `swift build` and `swift test` (70 tests) with the new pin, fetched from GitHub; Particle Accelerator's own CI passed on both Macs first. In the unseen test copy: the Quality row in Settings, showing Medium; and the stage's own report with Low chosen (75,000 sparks at 1280×720) and with High (300,000 sparks).
- **Not checked:** Ultra and Auto in the app (they go through the same line as Low and High; the unseen copy's window was covered at the time, and a covered window isn't drawn). Changing the quality while a visual is showing, and the row clicked by hand. Visualizer 8's new picture seen here by anyone but the owner.

2026-10-05, about 1pm. **The song skipped every few seconds on an Apple TV: the visualizer's listener, on an output with a long delay.** The owner heard the music drop for a moment every few seconds with the Mac's sound going to an Apple TV over AirPlay, on every page of the app.

- **The cause:** to hear the music, the visualizer puts a listening tap on what the player plays. Once a visualizer had been shown, the tap stayed on until the app was closed, whatever page was showing. On the Mac's speakers that costs nothing. An AirPlay device holds two seconds of sound, and there the system tops the player's sound queue up with almost nothing to spare; the tap takes the rest.
- **Measured,** with a small silent test player (zero volume, a made-up tone) and the system's own log, the Apple TV reporting a 2.012 s delay:
  - On the iMac's speakers, with or without a tap: each new piece of the song reaches the sound queue with 2.1 s of sound still in hand.
  - On the Apple TV, without a tap: the queue goes 1.2 to 1.3 s with nothing new to decode, and has about 0.1 s in hand when the next piece arrives.
  - On the Apple TV, with a tap: 1.5 to 1.6 s with nothing to decode, and the queue is empty every time, once every six seconds. The owner's own app showed the same (1.63 s, empty).
  - Nothing else was wrong: one program sending sound, a steady AirPlay stream with an exact clock, a strong Wi-Fi link, and no simulator running (the cause of the stutter found earlier the same day).
- **The fix:** the app doesn't listen while the sound goes to an output that holds a second of sound or more (`CustomVisualizer.longestOutputDelay`). `SoundOutput` (new, in the app) reads the output's delay from Core Audio and says when the Mac's output changes; `VisualizerSound` takes the tap off when the sound moves to such an output and puts it back when it returns. On the Local Visualizer the visual's place says why nothing moves ("The visualizer can't follow the music while the sound is going to Apple TV…").
- **So the visualizer doesn't move to the music over AirPlay.** That's the price of an unbroken song there. Hearing the music some other way on such an output (the Mac's own sound, with macOS's permission) would be a piece of work of its own, in Particle Accelerator.
- **Also measured, and left as it was at the time:** pausing and playing are about two seconds late on the Apple TV. The app pauses its sound queue within 0.04 s of being asked and has sound leaving the Mac within 0.3 s; the rest is the two seconds an AirPlay device holds. (The next entry puts Pause right, and corrects what was first said here: that every app has it.)
- **Checked:** `swift build` and `swift test` (71 tests, one new). The app's own `SoundOutput` code, run on this Mac with the sound on the Apple TV, read "Apple TV, 2.012 s". In the unseen test copy, with the setting on, the Local Visualizer showed the note in the visual's place.
- **Confirmed afterwards** (about 1:10pm): the owner reopened the rebuilt app, played to the Apple TV, and the skip was gone. The player's log for that minute showed no tap, and sound still in hand at every one of eleven top-ups (it went 1.2 to 1.3 s with nothing to decode each time, never the 1.5 s that empties the queue).
- **Not checked:** the tap coming off and going back on as the output is changed by hand (the app never changes the Mac's output itself, and neither did these checks); other long-delay outputs than an Apple TV; screen mirroring switched on.

2026-10-05, about 1:30pm. **Pause stops the sound at once on an AirPlay device.** The owner: "I would like the two second buffer to be removed. It doesn't happen for anything else, but for our app it does??" They were right, for Pause, and the entry above was wrong to say every app has it.

- **Measured on the Apple TV,** with two silent test players and the AirPlay sender's own log:
  - A player built as the app is (Apple's AVPlayer): on Pause its sound queue stops at once, but the stream to the Apple TV stays open, so the two seconds already sent play out. Earlier the same day the app's own pauses showed the stream shut 2.1 s after the queue stopped.
  - A player built on an audio engine, as many apps are: the stream is shut within 0.03 s of Pause, and the Apple TV goes quiet at once.
  - Taking the song out of the AVPlayer on Pause didn't help: the stream still ran on for 2.1 s.
  - Muting the Mac's output did: the mute left for the Apple TV in 0.001 s and was acknowledged in 0.006 s, and unmuting put the volume back as it was.
- **So on Pause, on an output with a long delay, the app mutes the Mac's output,** and unmutes it when what was already sent has run out (the output's delay and a fifth of a second: 2.2 s on the Apple TV). `PauseSilence` (new, in the app) does it; `LongDelayOutput` in the Kit says which outputs and for how long. It's what the Mac's own mute key does.
  - Only for a pause the owner asked for, only on such an output, and never to an output that's already muted. Only the output it muted is unmuted, and it's unmuted if the app is quit in those two seconds.
  - Play before the two seconds are up doesn't unmute early: what's left in the pipe is the old sound, and the new sound doesn't arrive before the unmute does.
  - **This is the one way the app ever changes anything about the Mac's sound output.** `SoundOutput` still never chooses the output.
- **Play is not quicker, and can't be made so on this output.** The stream runs the Apple TV 1.75 s behind what's sent (measured the same for both kinds of player), so any app's sound takes that long to come out after it starts.
- **Checked:** `swift build` and `swift test` (72 tests, one new).
- **Confirmed afterwards** (about 1:40pm): the owner, on the rebuilt app: "the pause happens immediately." The log for their two pauses shows the output muted 0.001 s after each, the volume command leaving for the Apple TV at once, and the unmute 2.2 s later (1.3 s after Play, in the one case where Play came inside the two seconds).
- **Still wanted by the owner:** Play. "The song countdown starts going down, but it still takes 2 seconds to hear something." In the log the song's clock starts about a second after Play and the sound is due a second after that, so the countdown does run ahead of the sound. Nothing here changes that yet.
- **Known:** for those two seconds the Mac shows its sound as muted; if the app crashed in those two seconds the output would stay muted until unmuted by hand; skipping to another song or jumping within one still lets two seconds of the old sound play on, since only Pause does this.

2026-10-05, about 2:15pm. **Why there was no delay the day before, and an AirPlay button in the player bar (first version).** The owner: "yesterday, about 24 hours ago, there was no delay… and now there's a delay? HAVE THE APP SEND it to the apple tv itself then." And then, their own guess: full screen mirroring has no delay, sound only has two seconds.

- **The owner's guess is right, and measured.** The Apple TV as the Mac's sound output holds 2.012 s of sound with sound only, and **0.082 s with the screen mirrored** (read from Core Audio a minute after the owner turned mirroring on). The system log for the day before, 12:30 to 3:30pm, has the screen-mirroring engine reporting once a second throughout. So nothing in the app got slower: the Apple TV was being used the other way.
  - With the screen mirrored, the two fixes above stand down by themselves, since both go by the output's delay: nothing is muted on Pause, and the visualizer listens.
- **The AirPlay button** (`AirPlayButton`, new: macOS's own button and list of devices, left of the volume slider). Choosing a device makes the app's player send what it plays to that device itself, not through the Mac's sound output. The device is then told to play and pause, and isn't two seconds behind.
  - While a device is being chosen, and while one is in use, the visualizer's tap is off: a player with a tap on it can't be sent to an AirPlay device. The page says so.
  - Pause doesn't mute the Mac's output then (the device pauses when told), and the picture watchdog stands down (the picture is drawn on the device).
  - The player notes when it starts and stops sending ("AirPlay from the app: on") in its log.
- **Seen in the owner's first try** (their app, a song playing, 2:09pm), in the system log: the player handed the song to the Apple TV; five pauses and plays in eight seconds each went to it as a command; the next song was handed over when the first ended, and was ready there 2.2 s later. No error was logged.
- **Not known yet:** how it sounded to the owner (how quickly Play and Pause act, and the gap between songs); a song played from YouTube; a song's video (two streams joined, which AirPlay may not take); the volume slider, the position slider and the lyrics' timing while sending; what the Apple TV's own remote does to the app.
- **Checked:** `swift build` and `swift test` (72 tests).

2026-10-05, about 2:45pm. **The visualizer on the whole screen.** The owner: "just like video. Fullscreen for visualizer, and lyrics to the side of it if selected on."

- **Full Screen for the visualizer, the same way as for a video.** On the Local Visualizer, with the custom visualizer showing, there's a Full Screen button under it (where the video's is), and a double click on the visualizer does the same. The visual then has the whole screen; the controls come up when the mouse moves and go away when it rests; Esc, a double click or Leave Full Screen brings the app back.
- **Lyrics to the side, by the setting that was already there.** Settings → Play Options → Show lyrics in full screen now covers both: with it on, the song's lyrics take a column on the right and the visualizer fills the rest (it isn't letterboxed as a video is: its own background is black). The lyrics button in full screen switches them for now, as it does for a video.
- **One screen for both.** `FullScreenVideo` became `FullScreenPicture`, and the model's `videoFullScreen` became `pictureFullScreen`. What stands where the cover would be is worked out in one place for the page and the whole screen (`PagePicture.showing` in the Kit, tested): a video once its picture is ready, the visualizer for a song that's playing, or else the cover. So a saved video that comes up next is still shown as a video, and a song after it gets the visualizer back.
- **It stays until the screen is given back.** A visualizer switched on with the page's Song | Video | Visualizer switch is switched on only for now, and the page goes back to the cover after the time chosen in Settings (30 minutes unless changed). On the whole screen that clock is ignored: the visualizer doesn't turn into a cover in the middle of a song. Back on the page, the setting rules again.
- **Drawn once.** While it has the whole screen the page underneath doesn't draw it as well, as with a video. Going in and coming out, the visual starts afresh.
- **Checked:** `swift build` and `swift test` (73 tests, one new). In the unseen test copy: the Full Screen button under the visualizer; the whole-screen layout with and without the lyrics column and the controls; and the visual drawing at the new shape (150,000 sparks at 2024×1024 with the screen to itself in a 1500-point window, 1668×1242 beside the lyrics; Medium's limit on pixels holds).
- **Not checked:** the real thing on the owner's screen, with a song playing: the double click, Esc, the mouse hiding, and how smoothly it runs at the iMac's full size. The owner's quality is High, where Visualizer 8 was already a little over what 60 frames a second allows on this iMac; the quality caps how many pixels are drawn, and the page's picture in a large window is at that cap already, so the whole screen shouldn't be much heavier; but that's by reasoning, not measured.

2026-10-07, about 2:15pm. **Picking several downloads at once.** The owner: "Discover downloads allow multiple selection of songs with cmd click, to move to library easier. Or mouse click and highlight several."

- **Discover → Downloads works like a Mac list now.** A click picks a line, ⌘-click adds a line or drops it, and Shift-click picks every line from the last one clicked to this one, across the Videos and Songs boxes. A click on the page beside the lines lets go of them. Double-click still plays.
- **What's picked moves together.** A right-click on a picked line is about all of them (Move to Library, Delete, Add to Playlist, Favourites: the menu every list of songs has), and dragging one onto Library in the sidebar takes the rest with it. A right-click or drag on a line that isn't picked is about that line alone, as before.
- **How:** which lines are picked is worked out in the Kit (`RowSelection`, tested). One drag carries one piece of text, so several songs' ids travel as its lines (`DraggedSongs`), and the sidebar's Library and Downloads rows read them back. No engine change: `listening.move` already took a list.
- **The one thing that looks new** is a picked line's tint (the app's highlight colour, lightly), and the words at the top of the page now say how to pick several. Nothing else on the page moved.
- **Checked:** `swift build` and `swift test` (79 tests, six new).
- **Not checked:** clicked in the running app. The unseen test copy can't click, so the tint, the Shift-click run and the drag of several are for the owner to try. Dragging the mouse across lines to pick them isn't built: a drag there carries the song to the sidebar.

2026-10-07, about 3:45pm. **A child's profile looks up only clean songs.** The owner: "If both a clean/explicit version show up, show only the clean. If there is no clean version, say that there is no clean version in the search. In settings if kids version is selected then offer a toggle, to allow explicit/original songs if a clean version is not found." Family mode was on the "Not yet" list; this part was started early at the owner's request.

- **What a child's profile finds.** In a profile marked as a child's, every lookup of songs gives only clean ones: the search, What's New and Find, an artist's page with their songs and albums, and imported playlists. A song found both clean and explicit shows only the clean one. A song with no clean version is left out, and the search says which: "No clean version was found for: …".
- **The switch.** Settings → Profiles → a child's profile's ⋯ menu → Allow Explicit Songs When No Clean Version Is Found. Off unless switched on; with it on, a song with no clean version is shown as it is. A song that does have a clean version still shows only that one.
- **Never assumed clean.** A song is clean only when YouTube Music marks it not explicit. One with no mark either way is treated like one with no clean version, and the note says "left out because it isn't marked clean or explicit", not that it's explicit.
- **Engine:** a new read-only module, `kids` (a filter over what a lookup found; it asks YouTube nothing), and `kids.set` (`docs/ENGINE_API.md`). The engine keeps no mark of its own: the app tells it when the library opens, before anything is looked up, and whenever the mark or the switch changes. Answers gain `kids_note` (in `discover.suggest` it joins `note`), and a song let through by the switch is marked `only_explicit`.
- **App:** the switch is saved with the profile (`allowsExplicit`), the search page shows the note above its results, and the words under "This is a child's profile" now say what it does.
- **Deviations and limits, for the owner:**
  - **Discover will be nearly empty in a child's profile with the switch off.** The radios Discover reads don't say whether a song is explicit (checked in the recorded answers: none carry the mark), so every pick is "not marked" and is left out, with the note saying so. Finding out would cost one more request to YouTube for each pick. To decide: pay that, or treat unmarked picks another way.
  - "Clean" means "not marked explicit". That's YouTube Music's own mark; nothing here reads lyrics.
  - Two results are the same song when the title (without its version words) and the first artist agree. Only what one lookup returned is compared: a clean version that the search didn't return isn't looked for.
  - For imports the matcher still prefers the explicit version first (the owner's own rule), and a song found only that way then counts as not found. Clean-first matching for a child's profile isn't built.
  - It's a filter, not a lock: there's no PIN, so the mark can be taken off, and explicit songs already in the child's library aren't hidden.
- **Checked:** `pytest` (1,974 passed, eight new), `ruff check`, `swift build`, `swift test` (three new).
- **Not checked:** in the running app with a real search: the ⋯ menu's switch, and the note on the search page. The artist page and import page don't show the note yet (the songs are left out there without a word); that waits for the owner's drawing of the new layout.

2026-10-07, about 4:50pm. **Videos and movies beside the music: add-ons in the engine, the owner's new sidebar, Explore and Movie Finder.** The owner: "from now on it won't be a music organizer, but a media organiser", with a drawing of the sidebar and a plan for movies. Their decisions: build it in Python, a Mac app today (a web page, Windows and Linux later), and test against the channels add-on and Public Domain Movies.

- **Engine: `addons`, a new read-only module** that speaks the Stremio add-on protocol: it reads an add-on's manifest (a word or an object for each resource; `stremio://` read as `https://`; only the last `/manifest.json` cut), builds every address one way, checks the manifest before asking so nothing pointless is sent, gives up after 8 seconds, and names an add-on that fails while the rest still answer. `addon.list`, `addon.add`, `addon.remove`, `addon.catalog`, `addon.details` and `addon.streams` (`docs/ENGINE_API.md`, with two new enums: stream kind and stream quality). The owner's list is kept in `addons.json` in the app's settings folder, written by `config`. It starts with three: Cinemeta (film details), the channels add-on, and Public Domain Movies.
- **A stream's quality** is read from its name: "cam" for one filmed off a screen (cam, telesync, telecine), said before any size, or else 4k, 1080p, 720p and so on.
- **`youtube.video` takes a `video_id`:** a channel's video or a trailer is shown as itself, with nothing looked for by name.
- **The sidebar, as drawn:** Music (the library's entries, with "+" as before); Videos (Channel, Movies, and Music Videos, which "+" brings back if removed); Media Discovery (Visualizer, Music Finder with Explore under it, Video Finder with Explore under it, Movie Finder, Downloads); Playlists, with Import Playlists at its foot. "YouTube Music" is Music Finder, "Local Visualizer" is Visualizer, and What's New and Find are one page (Music Finder → Explore) with a switch between them. The last page open is still remembered: an old "What's New" or "Find" opens Explore.
- **Video Finder → Explore:** channels in a grid, by section (Channels, Gaming, News, Sports, then the rest of the list's own genres), with Show More. A click opens a channel: its videos newest first; a double click plays one and carries on down the list, through the app's own player.
- **Movie Finder:** the film lists of every add-on (Popular, By Year, Best Rated, Public Domain Movies), a genre where the list has them, a search where it has one, Show More. A click opens the film over its own picture: length, year, rating, genres, cast, directors, summary, a Trailer button, and under them where it can be played from, add-on by add-on, each with its quality.
- **Deviations from the owner's plan, and why:**
  - Python inside the engine instead of Node and Express, by the owner's choice today; and no web page or proxy, since the Mac app asks the engine directly.
  - No torrent playing yet (the plan's 4c). It needs a new dependency, which `CLAUDE.md` says to ask about first; and the cross-platform player isn't chosen. Streams are listed, not played.
  - The plan's own test add-on (Phase 5) wasn't made: the owner named two real ones to test against instead.
- **Found while checking, for the owner:**
  - **The channels add-on is a snapshot from 2023.** It answers quickly and its list of channels suits the grid, but a channel's newest video there is from October 2023, and its search answers with an error. For today's videos, and for following a channel, the app should read the channel itself through `youtube`; the add-on is the catalogue of who to look at.
  - It has no Learning or Podcasts genre; the page says so. Those need another source.
  - Films still in cinemas appear in Cinemeta's lists with their details; none of the three add-ons has a stream for them, and the page says "None of your lists has this film to play."
- **Checked:** `pytest` (1,995 passed, 21 new for add-ons, replaying real answers recorded today), `ruff check`, `swift build`, `swift test` (86, four new). Live, once: the three manifests, channels by genre and a second page, a channel's videos, a film search, a film's details and streams. In the unseen test copy: the sidebar, Explore's grid, Movie Finder's grid, and a film's page.
- **Not checked:** clicked or played in the running app: opening a channel, playing one of its videos (it plays as sound until the player page is switched to Video), the Trailer button, and the search box. The pages that already say "YouTube" in their words (the search page, some messages) still do.
- **Not built, with a page that says so:** Video Finder (searching for any video), Videos → Channel (the channels you follow) and Videos → Movies (downloaded films).

2026-10-07, about 5:30pm. **A film player (libmpv), and films played from a torrent as they arrive (libtorrent).** The owner said yes to both dependencies, after asking which of FFmpeg and libmpv was better (mpv is a whole player built on FFmpeg; FFmpeg alone only decodes).

- **The film player** (`FilmPlayer`, in the app): libmpv 0.41 with FFmpeg 9, through the Swift package MPVKit, pinned to version 1.0.0. Its `MPVKit` product is the LGPL build; `MPVKit-GPL` is never used. It plays MKV, MP4, MOV, AVI and the rest, with the graphics chip decoding where it can (VideoToolbox), drawn with Metal. A film has the whole window: play and pause (also the space bar), a slider to move through it, back 10 and forward 30 seconds, volume, Full Screen (also a double click), Close. The controls go away three seconds after the mouse rests. The music pauses when a film starts.
- **Videos → Movies** is a real page now: the video files in the Mac's Movies folder (and folders inside it), by name, with their kind and size; double-click plays one; Open File… plays one from anywhere. Nothing there is changed.
- **Engine: `torrents`, with `torrent.play`, `torrent.status` and `torrent.stop`.** The engine joins the torrent, fetches only the film's file in the order a player reads it, and gives the app an address on this computer that the film player opens like a web video. It answers ranges of bytes as their pieces arrive, so moving through the film works. One new dependency, `libtorrent` (BSD), which has ready-made builds for this Mac, Apple silicon, Windows and Linux.
- **What it holds to** (also in `CLAUDE.md`): only ever from the owner's click; **no port is opened on the router** (UPnP and NAT-PMP off); the address listens on 127.0.0.1 only, with a key in its path made afresh each time the engine starts; what arrives is kept in the app's cache folder, never the library, and deleted when the film is closed, after ten minutes unasked-for, and when the engine stops.
- **The owner should know: a torrent shares as it fetches.** While a film plays, the parts already here are given to others in the same torrent. The film's page says so under its streams.
- **A film's page plays its streams:** a Play button on each. A web address or a torrent opens in the film player; a video by its id plays in the app's own player. A torrent's line in the player says how it's going ("6 sources · 4.7 MB/s · 9% here").
- **Rule 3 gained one exception:** libtorrent itself writes and deletes in `torrents/` in the app's cache folder. `torrents` opens those files only to read, which the write-rules test checks.
- **Checked:** `pytest` (2,013 passed, 18 new: the range a player asks for, which file is the film, the magnet link, and the address served from a stand-in film), `ruff check`, `swift build`, `swift test` (88, two new).
  - The player, in the unseen test copy with mpv's own log on: a test MKV (H.264 with AC3 sound) decoded by VideoToolbox on the iMac's Radeon Pro 570X, drawn at the window's full size, sound started.
  - Torrents, live, with The Kid (1921) from Public Domain Movies: the first megabyte in 13 seconds, a jump to the middle in 3, the last bytes in 3; everything deleted on stop.
  - End to end in the unseen copy, muted: the app asked the engine, the engine joined the torrent, and the film player showed its first frame from the engine's address. The cache folder was empty after the engine stopped.
- **Not checked:** by eye or ear. The unseen copy can't photograph a video surface, so nobody has yet looked at the picture, heard the sound, or used the controls, the slider or Full Screen. HEVC, 4K, HDR and files with several sound tracks or subtitles are untried.
- **Limits:** no subtitle or sound-track menu yet (mpv plays the first of each); a film can't be kept yet (nothing is saved to the Movies folder); if the engine is killed outright, what a torrent had fetched stays in the cache folder until something clears it; the package's maker says MPVKit's Metal drawing rests on a patch mpv hasn't taken in yet, and that they update it rarely.
- **CI:** the app's build now fetches MPVKit's ready-made libraries (about 1.7 GB with the GPL ones it also lists, which aren't linked), so the Mac runs will take longer.
- **Two test hooks, for checking unseen:** `MUSICORG_FILM=<file>` or `torrent:<info-hash>:<file number>` plays it once, silently, when Videos → Movies opens; `MUSICORG_FILM_LOG=1` has mpv say what it's doing on stderr.

2026-10-07, about 6pm. **A film's page was bigger than the window, and made every other page so.** The owner, with a picture of a film's page cut off under the sidebar: "there's no set frame… This has messed with the music library, and other libraries."

- **The fault:** a film's page laid its backdrop picture out as part of the page, filling the frame from edge to edge, so the page took the picture's size, not the window's. In a window narrower or shorter than the picture it spilled out on every side. And since the app keeps the pages already opened stacked together, each as it was left, the stack grew to the biggest of them: once a film had been opened, the song lists and the other pages were laid out to that size too.
- **The fix:** the page takes the room it's given, and the picture is laid behind it, cut to fit, where its size can't change the page's. Nothing else on the page moved.
- **Checked:** `swift build`, `swift test`, and in the unseen test copy a film's page in a 900-point window: title, chips, summary and the Back arrow all inside the page, beside the sidebar.
- **Not checked:** in the owner's app, with the sidebar open and shut and the window dragged to other sizes; and that the song lists are their right size again after a film has been opened (by reasoning they are, since nothing else was larger than its room).
- **Why it was missed:** the page was pictured once, in a 1,500-point window, where the picture happened to fit. A new page is to be pictured narrow as well as wide.

2026-10-07, about 6:45pm. **The film's picture fits the window and stays in the middle; no page's name in the top bar; search beside the sidebar button.** The owner, with three pictures of a film drawn enlarged or off to one side under a top bar that was still showing, and a fourth of the top bar as they want it: "I moved the search bar, and removed the title. This should be done on absolutely every page." They also found the sound in time with the picture.

- **The film was drawn at the size the window had when it started.** The first version drew through the MPVKit package's Metal patch, which has no way to hear that the window changed (its `control` is "not implemented", and the size is read only when a film loads). Make the window bigger, or go full screen, and the film stayed its old size in a corner; make it smaller and only a part of the film showed, enlarged.
- **Now mpv draws into the app's own view, and is told the view's size with every frame** (mpv's render API, over OpenGL: `FilmGLView`, in a small target of its own, `FilmDrawing`). The film is fitted and centred whatever the window does. OpenGL is marked deprecated by Apple, though still shipped; that one target is built with warnings off, since every line in it would raise one. The Metal patch isn't used any more.
- **Frames are drawn on a thread of their own.** Drawn on the main thread, the unseen test copy dropped about five frames a second; on their own thread, none. So a busy interface doesn't cost the film frames.
- **The graphics chip still decodes** (VideoToolbox), straight into the drawing, once the view asks for modern OpenGL (3.2 core; with the old kind mpv fell back to copying each frame through memory).
- **The top bar goes away for a film,** as it does for the big cover: the title and search no longer sit over it, in a window or full screen.
- **No page's name in the top bar, on every page** (an album's page too): each page says what it is itself. **Search is beside the sidebar button** at the top of the sidebar; with the sidebar shut, both are at the left of the top bar, still side by side. ⌘F as before.
- **Checked:** `swift build` (no warnings), `swift test` (88). In the unseen test copy, by mpv's own log: the test film decoded by VideoToolbox; with the window changed from 3,400 to 2,600 pixels wide while it played, mpv laid the film out again for the new size, centred (2702×1520 at 349,0, then 2600×1462 at 0,29); no frames dropped and sound and picture in time over 14 seconds. A picture of the Explore page with the new top bar.
- **Not checked:** by eye, in the owner's app: the film in a window, resized, full screen, with the sidebar open and shut; and the top bar with the sidebar shut. mpv logs one OpenGL error as the first frame is set up ("invalid framebuffer operation") and none after; the film plays, and it's left as found.

2026-10-07, about 7:15pm. **Two search buttons, and a strip across the top of a film in full screen.** The owner sent a picture of each: "errors".

- **Two search buttons with the sidebar shut.** The search button put at the top of the sidebar stays in the top bar when the sidebar is shut (macOS moves it there with the sidebar's own button), so the second one added for that case was one too many. It's gone; there is one button, in either state.
- **A strip across the top of a film.** With the app already in full screen, opening a film took the top bar's buttons away but left the bar's empty strip over the film. In a window the bar goes cleanly (pictured in the unseen copy: no strip). So a film opened in a window that's already full screen now leaves the top bar alone and asks macOS to keep it out of sight with the menu bar; it comes down only when the mouse goes to the top of the screen. A film opened in a window, and then made full screen, hides the bar as before. Leaving full screen in the middle of a film puts it back to the window's way.
- **Checked:** `swift build` (no warnings) and `swift test`.
- **Not checked, and a guess as to the cause:** the unseen copy can't go full screen, so the strip was never reproduced here; the fix follows from what the two pictures show (the strip only over the page's part of the bar, in full screen) and from the bar going cleanly in a window. The owner's eyes decide whether it's gone.

2026-10-07, about 7:20pm. **Settings is a page of the app, with its sections down the left; and the strip across a full-screen picture.** The owner, with a picture of another app's settings: "I would like the settings page to be sorted like the picture copied. Not a separate window that opens." And of the strip: "originally happened before any of these changes… when going from a local visualizer video playing to full screen. And that has now carried over to movie finder."

- **Settings opens in the app's own window,** where a page goes: the cog wheel, ⌘, and every "Open Settings…" link lead there. The sections (Profile, Play Options, Downloads, Lyrics, Sharing, App Layout) are named down the left, the chosen one in a pill; the section itself is on the right under its name in large type. The app's and the engine's versions are at the foot of the left column. Every setting is where it was and does what it did: only the frame round them changed. The separate Settings window is gone.
- **Different from the owner's picture in one way:** there, the right side is one long page with every section on it. Here the right side shows the section chosen. (Each section is a macOS form that scrolls by itself; putting six of them in one scrolling page needs them rebuilt, which is a bigger change than was asked for today.)
- **The strip, properly this time.** The entry before this one guessed it came from opening a film when already in full screen. The owner put that right: it has been there since the first full-screen video. In macOS's full screen a window's top bar lives in a strip of its own above the window; taking the bar's buttons away, as the app does for a picture with the whole screen, leaves the strip there empty. Now, whenever a film, a video or the visualizer has the screen in full screen, macOS is asked to keep that strip out of sight with the menu bar (it comes down when the mouse goes to the top). One place does it for all three (`tidyFullScreenTopBar`), on going into full screen, on opening and closing a film, and on giving a picture the screen or taking it back. The special case added in the last entry is removed.
- **Checked:** `swift build` (no warnings), `swift test` (88), and a picture of the Settings page in the unseen copy.
- **Not checked:** the strip. The unseen copy can't go full screen, so this is still reasoned, not seen: the owner's eyes decide. Nor were the links into Settings clicked (the cog wheel, ⌘,, Open Settings… on the import pages).

2026-10-07, about 8pm. **Three fixes, the strip seen and gone, and the next step: Video Finder and the channels you follow.** The owner: the search box stayed over a film's page; "Movie finder - New - (remove every genre, and start it at the latest year)"; a song list's rows were bigger for a second when a list was first opened; "once these have been fixed… move onto the next step". And, part-way through: "you may have access to open the app, and control the computer. To check, and make changes."

- **The search box over a film's page.** In Movie Finder a film's page is laid over the list, and the list's search box (an AppKit field) showed through it. The list is now out of sight and out of reach while a film is open over it, and the search box is let go of. It's still where it was left when the film is closed.
- **Movie Finder → New.** The list by year is called New. It has no "Every Genre" (that list can only be asked by year) and it starts at the latest year.
- **Song rows bigger for a second.** The song lists' row height is set by a helper that finds its table by the two filling the same space, which is only true once the page has been laid out. It asked once, straight after the page was made, was often too early, and wasn't asked again until something else changed about a second later; until then the rows were the table's own, taller, height. It now asks again whenever it's given its place, and a few times shortly after.
- **The strip across a full-screen picture: seen, and gone.** With the owner's leave the app was looked at in real full screen, and the strip was there with the last entry's fix in: macOS ignores a request to hide the full-screen top bar made the way that fix made it. The bar in full screen is a small window of its own under the menu bar; while a film, a video or the visualizer has the screen, that window is now made see-through, and put back after. Seen: a film in full screen fills the screen to its top edge.
- **Video Finder** (was a page saying "not built yet"): a search of every kind of video. Each line has the video's picture with its length on it, its name, whose it is, and how often it's been watched. Double-click plays it and carries on down the list; a click on a channel's name opens the channel. Engine: `video.search`, through `youtube` and its limiter, one request a search.
- **A channel's page**, from Video Finder, from Explore and from the followed channels: the channel's picture, name and followers, and the videos it has put up most lately, newest first with the day each came out, read afresh each time (`channel.videos`). Explore's channels open here now, so their videos are today's, not the add-on's list from 2023. Follow keeps the channel; Play plays its videos in order.
- **Videos → Channel** (was "not built yet"): the channels followed, in a grid. Following is a note kept with the library, beside the favourites (`channel.follow`, `channel.followed`): nothing is downloaded by it and nothing is told to YouTube.
- **Checked by eye, in the owner's app, with their leave:** song rows at their right height in the first picture taken after opening Songs and Recently Added; no search box over a film's page; a film from Movie Finder started from its torrent and played in the window, fitted, with no top bar; in full screen it filled the screen with no strip; the app's cache of the film was empty after the app quit; Video Finder's search and its results; a channel's page with this month's videos; Follow, the channel under Videos → Channel, and Following taking it off again (the library's saved state was read to be sure the test follow was gone); and Settings opening as a page from the cog wheel.
- **Checked by tests:** `pytest` (2,018 passed; five new for video search, channels and following, replaying answers recorded today), `ruff check`, `swift build` (no warnings), `swift test` (91, three new).
- **Not checked:** the "New" list in the app (its menu couldn't be opened from the background; its logic is tested and the year list was asked live); playing a channel's video; the top bar coming back after a film is closed in full screen (the full-screen window couldn't be clicked from the background); whether the song rows' second of extra height is truly gone on the owner's own first click (two first openings were right, but the fault was a matter of timing).
- **Found:** a video search took about fifteen seconds in the app, against two when asked alone: the shared limiter spaces requests, and the app had just asked for other things. Learning and Podcasts still have no source.

2026-10-07, about 8:20pm. **Learning and Podcasts, no "YouTube" in the app's words, and a first pass at speed.** The owner, leaving the Mac: "the app is just very very slow to begin with. And will need to be optimised. Move onto the next step. Once done, start working on optimising. Don't ask for permission."

- **Explore's Learning and Podcasts.** The channels add-on has no list for either, so those two sections are filled by a search for channels of that kind (`channel.search`, one request; `youtube.search_channels`). The page no longer says they're missing. What comes back is whatever YouTube finds for "educational" and "podcast", so it's a starting point, not a chosen list.
- **The app's own words no longer say "YouTube"** (the owner's rule from the start of the day): 62 sentences in the app now say "the music service" or "the service"; the YouTube Queue is the Queue; Import Playlists' first tab is "Playlist Link". Not done: the engine's own messages (a refusal, a pause), which the app shows as they come, and the docs and code, where the name stays because that's what it is.
- **Speed: what was measured.** The engine is not what's slow: it starts in 0.3 seconds and answers everything the app asks at start-up in under a second; the library is open 0.7 seconds after the app is launched. Going back to a page already opened takes about 0.13 seconds. What costs is (1) opening a song list for the first time, about 1.3 seconds with the main thread stopped, most of it the table measuring and building its rows; (2) each lookup on the web, 1.5 to 3 seconds apiece, one at a time by the limiter's design; (3) pages full of pictures.
- **Speed: what was fixed.**
  - **Today's new engine methods held everything else up.** The add-on, video and channel lookups were answered on the engine's one main line, so while one waited on the network (an add-on for up to 8 seconds) every other request from the app waited behind it. They're answered on their own threads now, like the older lookups.
  - **Pictures are asked for at the size they're shown.** A channel's picture was fetched 800 pixels across to fill a 150-point card, a hundred at a time; a video's list picture was the 1,280-pixel one. Now about 400 and 320.
- **Speed: what was tried and taken out.** Taking hold of a song table before its first layout halved the wait on first opening a list (one stall of 0.7 seconds, not two), but the table then showed only its Title column. It's out again. **That try also saved a Title column 1,540 points wide in the owner's settings,** which hid the other columns even after the code was put back; that one saved width was removed from the app's settings (the owner's choice of which columns show wasn't touched), and the Songs page was looked at with every column back.
- **Checked:** `pytest` on the changed parts, `ruff check`, `swift build`, `swift test` (92). By eye in the owner's app: the Songs page with all its columns after the repair.
- **Not checked:** the Learning and Podcasts sections and the reworded sentences in the app; how much faster the picture pages are (not measured after the change).
- **Still slow, for next time:** first opening a song list (the table builds some 300 small views for 40 rows; the real fix is fewer, cheaper cells, or a list of our own); What's New, which asks one radio every 1.5 seconds by design.

2026-10-07, about 9pm. **Song lists ready before the first click; "YouTube" only on the import link.** The owner: "keep optimising. But the only thing that should say youtube, is the playlist link in import playlists."

- **The library's pages are built ahead.** First opening a song list stopped the app for about 1.3 seconds while its table built its rows. Now, once the library has loaded, the library's own pages (Songs, Artists, Favourites, Most Played, Recently Added, Music Videos, Downloads) are built one at a time, a little over a second apart, out of sight. Measured in the owner's app: the first click on Songs after that costs about 0.3 seconds, not 1.3.
- **What it took to make a page build out of sight,** for whoever touches this next: a table builds rows only for what's in view, so a page parked far off, or just beside the visible area under the sidebar, builds nothing (both tried). The page being built sits almost a page-width to the right with two points of its edge in view for a second and a half, and is told it's the page showing, since a song list works out its rows only then. Pages that ask the web for something when they open (Explore, the Finders) are never built ahead.
- **What it costs:** the same second of work per list, moved to the half minute after the app opens; a click during one of those seconds waits for it. A two-point sliver of the page being built may show at the right edge for a moment.
- **"YouTube" is on the import link again, and nowhere else.** Import Playlists' first tab is "YouTube" and its box says "A YouTube or YouTube Music playlist's link", as before today. The engine's own messages (a refusal, a pause, a note about what was found) are put into the app's words as they arrive (`Wording`, in the Kit: only an answer's sentences, the fields `message`, `note`, `why`, `kids_note` and `reason`, and an error's message; a song's or a channel's name is never touched). An answer that doesn't contain the name isn't walked through at all.
- **Checked:** `swift build`, `swift test` (94, two new). By eye in the owner's app: the Import Playlists page with its YouTube tab; Songs with all its columns after the warm-up, and the saved column widths unchanged by it.
- **Not checked:** an engine message arriving reworded in the app (tested in the Kit only); the sliver, which wasn't looked for.

2026-10-07, about 9:45pm. **Keeping a film: the contract's new rule, and the Keep button.** The owner: "proceed with the next step" (downloads for the new sections; the folders were decided earlier in the day: films in Movies, other videos in Downloads/Media).

- **The contract (section 1) and `CLAUDE.md` (rule 2) gained "kept media".** Films and videos that aren't music are not part of the library and don't go in it. They're written only by a new `fileops.keep_media`, beside `write_export` as the second writer outside the library: it copies only a file the app fetched itself, out of the app's cache; only into the Movies folder or `Media` in Downloads (or a folder inside one), never into a library or a source; it never overwrites; the file appears whole or not at all; it makes a missing folder inside those two but never Movies or Downloads themselves. It isn't journaled: nothing of the library's is touched. `config.media_folders()` says where the two are (the computer's own Movies, or Videos on Windows; inside the test's own folder in every test).
- **`torrent.keep`.** The engine fetches all of the film's file, then copies it to Movies as `<Title> (<Year>).<its own ending>`, exactly as it arrived. A film that's playing is kept from where it has got to; one that's only being kept carries on after the player is shut, for as long as the engine runs, and its cache is cleared once it's saved and nobody is watching it. `torrent.status` says `keeping`, `kept_path` or `keep_error`.
- **The app:** a Keep button beside Play on a film's torrent streams, and a line under it: "Keeping: 34% here · 5.2 MB/s", then "Kept in your Movies folder as …", or why it couldn't be. The kept film then shows under Videos → Movies, which lists that folder.
- **A fault the real run found, that the tests hadn't:** a film that was only being kept (never played) arrived in full and was never saved: its details were read only when a player asked for it. Fixed, with a test that fails without the fix.
- **Checked:** `pytest` (2,032 passed; thirteen new: the copy, never overwriting, a safe name, each refusal, a failed copy leaving nothing, and the torrent player's part with a stand-in torrent), `ruff check`, `swift build`, `swift test` (95, one new). **For real:** The Kid (1921) from Public Domain Movies, kept with no player open: all 901 MB in under three minutes, saved as "The Kid (1921).mp4" at exactly its size, read by ffprobe as a 53-minute MP4, and the cache empty afterwards (in a scratch Movies folder, not the owner's).
- **Not checked:** the Keep button and its line in the app.
- **Limits, for the owner:**
  - **A film still arriving when the app is closed is not kept,** and has to be asked for again from the start. Carrying on across a restart isn't built.
  - **Videos that aren't music can't be kept yet** (gaming, news, sports, learning, podcasts into Downloads/Media). The rule and the writer are ready for them; what's missing is the download itself, which has to go through the same paced queue as every song (rule 8), and that's the next piece.
  - A kept film is a plain file: no tags, no cover, not in the index, and not shared with a phone yet.

2026-10-07, about 11pm. **Keeping a video that isn't music, in Downloads.** The other half of the step above (the owner: "Lets move onto the next step").

- **A `download` plan takes `media`:** videos as `video.search` or `channel.videos` gave them, with the most their picture may be. Each becomes a `keep_video` operation and one job in the throttled queue (rule 8): it waits its turn, counts towards the day's limit and shows in `queue.downloads` (marked `kept`) like a song. It isn't looked up on YouTube Music.
- **What's fetched:** H.264 at the largest size there is up to the one asked for, joined to format-140 sound without converting (`youtube.download_video(..., at_most=True)`). A saved music video still asks for exactly one size; these don't, because a channel's videos come in whatever sizes they were made. Not H.264 with AAC, larger than asked, or the wrong length: review, and nothing is kept.
- **Where it goes:** `<Title>.mp4` in `Media` in Downloads, written by `fileops.keep_media` from the job's staging folder (the contract's kept-media rule now names `_Staging/` beside the app's cache as a place it copies from). Flat, with no folder per channel or section: the owner named one folder. Never overwriting; a title that makes no file name is saved under the video's id. Nothing goes into the library or the index, and there's nothing in the journal to undo.
- **The app:** Download in the right-click menu of a video in Video Finder and on a channel's page; the player page's Download Video does the same for a video played from those (before, it would have looked the video up as a song's). It shows in Downloads while on its way ("Video, up to 1080p · to Downloads"), and a line says when it's in the folder. No screen was re-laid-out.
- **Checked:** a real run, into a scratch home folder: one 19-second video through the queue arrived as a 240-line H.264 MP4 in `Downloads/Media`, with nothing left in the library or staging. `pytest`, `ruff`, `swift build`, `swift test`.
- **Not checked:** the menu item and the player's button by eye in the app.
- **Limits, for the owner:**
  - Kept videos aren't listed anywhere in the app yet; they're files in the folder.
  - At most 1080p, like a saved music video.
- **Noted for later, not built (the owner, the same evening):** a kept film or video that isn't MP4 or MOV (AVI, MKV) should be converted automatically, so it can be sent on to a phone player. Videos kept here are already MP4; a film from a torrent stays as it arrived. The contract says a kept film is never converted, so that line changes first.

2026-10-07, about 11:40pm. **The owner's list after trying Video Finder** (eight things, with a screenshot of a video that wouldn't play).

- **A video with dubbed sound couldn't be played** ("didn't offer the usual audio format (140, AAC)"). Such a video has no format called `140`: it has one format 140 for each language, `140-0`, `140-1` … (checked against yt-dlp 2026.08.19). For playing (`youtube.stream`, `youtube.video`) and for a video kept in Downloads, the engine now asks for `140`, or else the best of those, which yt-dlp orders with the original language first (`ORIGINAL_SOUND`, `is_format_140`). `140-drc` is never used. What goes into the library is still asked for as plain `140`.
- **Not fixed, and found on the way: a long video doesn't start.** With that out of the way the same video sat at "loading". Measured outside the app: YouTube delivers a large sound file at about 32 KB/s when it's asked for whole, which is how Apple's player asks, and instantly when asked for in pieces of a couple of megabytes. A song is small enough to arrive in the first burst; an hour-long video never gets going (70 seconds without starting, dubbed or not). The way round is to play long videos from YouTube's segmented (HLS) formats, or to fetch in pieces; neither is built. Downloads aren't affected (yt-dlp fetches in pieces).
- **YouTube's bot check was tripped by this testing** (a dozen lookups in a few minutes, some outside the limiter's pacing). Lookups from this computer may be refused for a while. Lesson: test players against addresses already in hand, not fresh lookups.
- **`video.search` gives dates.** It reads the search page with its "videos only" filter instead of `ytsearchN:`, with `approximate_date`, so each video has the day it came out, as a channel's do. The recording's key is unchanged.
- **Video Finder:** each video says about how old it is ("2 days ago", in words, because that's all the service gives a list), and a menu arranges what was found: Best Match, Newest, Oldest, Most Views, Least Views, Longest, Shortest (`VideoSort`, in the Kit; nothing more is asked of the service). **Likes** show on the player page once a video is playing (they come with the lookup that plays it); in the list they'd cost one paced request for each video. **Dislikes aren't given out by the service at all** (since 2021).
- **Explore's Gaming, News, Sports, Learning and Podcasts are searched afresh** each time, all five now, rather than read from the channels add-on, whose lists are as they stood in 2023. The first tab, Channels, is still the add-on's list; a channel's own page has always been read afresh.
- **The big player page:** its close button is always in the page's top corner (it sat at the top of the centred cover and buttons, so it wandered down the edge). A search box left with the cursor no longer shows its outline through the page.
- **Settings → Play Options: "Open the Visualizer when something is played"** (off as standard). A play the owner asked for opens the page; a song following on by itself doesn't bring it back.
- **Settings:** Sharing is called Sync; App Layout is under the accounts on the Profile page.
- **Checked:** `pytest` (2,042 passed), `ruff`, `swift build`, `swift test` (97). By eye in the owner's app: the two Settings changes, Video Finder's ages and menu, the close button's place, no outline, likes on the player page.
- **Not checked:** the new play setting switched on; each order of the sort menu (tested in the Kit); Explore's sections after the change; a short dubbed video playing.

2026-10-08, just after midnight. **Long videos play.** The owner: "fix".

- **Why they didn't,** measured: Apple's player has to read the whole of one of YouTube's ordinary files before it plays any of it, and YouTube sends a large file slowly when asked for it whole. Fetching it in pieces and passing it on (tried first) got an hour of sound going in six seconds, but an hour of picture is 750 MB and never would.
- **What's done instead:** a video of ten minutes or more is played from YouTube's segmented (HLS) formats, which start in a second or two (`youtube._segmented`, `LONG_S`). Sound: format 234, in the original language of a dubbed video (233 if that's all there is). Pictures: the H.264 ones, 144p to 1080p. Checked against yt-dlp 2026.08.19.
- **Two things Apple's player wouldn't do with those,** each tried: YouTube's own list of them includes VP9 pictures, and the player stopped on one after a second; and a picture's segments alone, with no list saying what they are, never started. A list naming one H.264 picture and the sound plays at once.
- **`relay` (new module)** writes that list and gives the app an address to read it from: 127.0.0.1 only, with a key made afresh each run, like the film player's. Only the few lines of the list pass through it; the player fetches sound and picture from YouTube itself, as before. It writes no file and is stopped with the engine.
- **`youtube.video` answers `segmented: true`** for such a video, and the app plays the picture's address as it is (sound and picture are one stream there) rather than joining two files. `youtube.stream` gives the HLS sound. A shorter video, and a long one YouTube offers no segmented sound for, play as before.
- **The app's Info.plist** allows addresses on this computer (`NSAllowsLocalNetworking`), for that list.
- **Checked:** `pytest` (2,046 passed; five new), `ruff`, `swift build`, `swift test` (97). In the owner's app: the 58-minute video from the owner's screenshot started within seconds, its picture came up on Video, and the clock ran (0:34 of 57:59).
- **Not checked:** moving about in a long video, its picture-size menu, full screen, the next video following on, and the lyrics-timing code with a long video.
- **Deviation:** the docs said the app plays format 140. For a long video it now plays format 234, the same kind of sound (AAC, about 128 kbps) cut into segments. Nothing about downloads or the library changes.

2026-10-08, about 9am. **Downloaded videos are listed in the app.** The owner: "move onto the next step".

- **Videos → Movies** now lists two folders under their own headings: Movies, and Downloaded Videos (Media, in Downloads). Double-click plays one in the film player; the right-click menu has Play and Show in Finder. The page looks at the folders again when a film or a video has just been kept. The app only reads the folders.
- **Placed there without a drawing** (the owner's rule is to ask first): it's the page that already lists video files, with the same rows. To be moved if the owner draws somewhere else for it.
- **Fixed on the way:** a video arriving in Downloads put up the app's alert, whose title is "That didn't work". Nothing is said in a box now; the video is on the list.
- **Checked:** `swift build`, `swift test` (97). In the owner's app: Download Video on the player page for a 19-second video played from Video Finder put it in Downloads/Media (that file is the owner's to keep or bin), and it shows on the page.
- **Not checked:** playing it from the list; the page refreshing by itself as a download lands (it was looked at after a reopen).

2026-10-08, about 9:35am. **The film player: sound tracks, subtitles, opening where it was left; and a film's day in the cache.** The owner said yes to the menus, and set the rule for the rest: a film closed at 0:32 opens at 0:32 a week later, and "the app only holds the downloaded torrent information for 24 hours and then deletes itself", so it plays at once within the day and is fetched again after it.

- **Menus in the film's controls,** beside the volume: Sound Track (shown when a film has more than one) and Subtitles (shown when it has any, with Off). Tracks are named by their language and what the film says of them ("French · Commentary"), or "Track 2".
- **A film opens where it was left** (`FilmPositions`, in the Kit): noted every ten seconds and when the film is closed, by the file's path or the torrent's id and file. Hardly begun (under 20 seconds) or in its last minute and a half, it starts again. Kept in the app's own settings on this Mac, for 300 films at most; nothing of it is in the library, and it isn't deleted with the day-old cache, which is what makes "a week later" work.
- **A torrent's promise changed, at the owner's word.** It was "nothing kept after the film is closed". Now: closing the film (or ten minutes unused, or the engine stopping) leaves the torrent, as before, but what arrived stays in `torrents/` in the app's cache for a day after the film was last played. Played again within the day, the torrent is joined again from the owner's click and libtorrent finds what's there. After a day it's deleted. Still true: nothing is joined, fetched or shared except from a click, and only while the film is open or being kept.
- **`fileops.sweep_cached` and `touch_cached`** (new): the sweep deletes what has sat unused for over a day in one folder strictly inside the app's cache folder, and refuses any folder that isn't; links are removed, never followed; a film that's open is skipped. It runs when the engine starts and every ten minutes while films are in use. Deleted outright, not to the Trash: it's cache. `CLAUDE.md` rule 3 says so.
- **A film saved to the Movies folder** has its cache copy deleted at once, as before.
- **Checked:** `pytest` (2,049 passed; three new), `ruff`, `swift build`, `swift test` (99; two new). **Real runs:** 15% of the public-domain film fetched, the player stopped, the torrent joined again: 15.3% was there after 5.8 seconds with nothing fetched; made a day old, the sweep cleared it. In the app, with a made-up film of two sound tracks and a subtitle track: the subtitles showed, and after a quit part way through it reopened at about the same place.
- **Not checked:** the two menus by eye (the controls only come up under the mouse, which the checking tools can't move without taking the screen), and choosing a track.
- **For the owner to know:** a film from a torrent now takes its size on disk for up to a day after it was watched (a 1080p film is one to several GB).

2026-10-08, about 9:50am. **Settings → Add-ons.** The owner: "move onto the next step"; the step was my pick (the engine could add and remove an add-on, and the app had no screen for it).

- **The section:** the owner's add-ons in their order, each with its version, what it has (Movies, Series, Channels) and its address; arrows to move one up or down; Remove, which asks first; a box to add one by its address; and Put Back the App's Own Add-ons.
- **Engine:** `addon.order` (the ids in the order wanted; the order decides whose details a film gets) and `addon.restore` (fetches whichever of the starting three isn't listed, after the others). `addon.add` and `addon.remove` were there already.
- **The channels add-on is shown as "Video Channels"**: it calls itself by the service's name, which the app doesn't show.
- **Placed without a drawing,** as a section of the Settings page like the others, between Lyrics and Sync.
- **Unchanged:** only the three starting add-ons are built in or tested against. The box takes any address that answers as an add-on; a note under it says an add-on is its maker's doing.
- **Checked:** `pytest` (2,049 passed), `ruff`, `swift build`, `swift test` (99). In the owner's app: the list; moving one down and back up; removing the last (after its question) and putting it back with the button. The list ended as it began.
- **Not checked:** adding one by a pasted address in the app (tested in the engine).

2026-10-08, about 10:05am. **Kept films are converted for phones and tablets.** The owner: a downloaded MKV won't play on a phone it's synced to, so Settings → Downloads should offer converting to whatever plays on iPhone, iPad and Android phones and tablets. (Pushed first, at the owner's yes: everything up to the Add-ons section.)

- **What they all play:** MP4 with H.264 or H.265 picture and AAC sound. `convert` (new module) makes a kept film into that, changing as little as it can: nothing if it's already one; the picture copied untouched into an MP4 when it's already H.264 or H.265 (most MKVs), with only sound that isn't AAC made again; the picture made again as H.264 (libx264, CRF 20) only when devices can't play it (Xvid, VP9, AV1, 10-bit H.264), which is slow and loses a little. Text subtitles come along; picture subtitles can't go in an MP4 and are left out. H.265 is marked `hvc1`, the name Apple's players know it by.
- **Settings → Downloads → "Convert kept movies for phones and tablets"**, on as standard. The app sends it with `torrent.keep` (`convert`); the status says how far converting has got, and the film's line shows it.
- **If converting fails,** the film is kept as it arrived and the line says so. If the engine stops part way, nothing half-made is kept.
- **The contract changed** (section 1): a kept film was "exactly as it arrived (never converted)". Rule 6 isn't touched: this is the Movies folder, not the library. ffmpeg writes its one file in the films' cache folder (`CLAUDE.md`, rule 3), and it's deleted once the film is saved.
- **Checked:** `pytest`, `ruff`, `swift build`, `swift test` (99). Real conversions of small films made by the tests: an MKV with MP3 sound and subtitles repacked with its picture bit for bit the same; an AVI made again as H.264; a kept film saved as `.mp4` with the converted copy gone from the cache.
- **Not checked:** a real film from a torrent being converted (the public-domain test film is already an MP4 these devices play), and how long a full-length remake takes on this Mac.

2026-10-08, about 10:15am. **Movie Finder: two genres at once.** The owner: "they pick documentary and crime, this would somehow gather only movies which are tagged to have both?"

- **A second menu beside the genre** ("One Genre", "and Crime", …), shown once a genre is chosen on a list by genre. Only films tagged with both are listed.
- **How:** an add-on can be asked for one genre at a time, so `addon.catalog` takes `also` and does the sifting: it reads the first genre's list a page after a page (8 at most for one screenful of 24) and leaves out what isn't tagged with the others too. The answer now carries `next_skip`, where the next page begins, since that's no longer how many films came back.
- **What it can't do:** it finds what's near the top of the first genre's list. A pair that's rare there shows little, and the page says to try another pair; Show More reads further on.
- **Checked:** `pytest` for add-ons and RPC, `ruff`, `swift build`, `swift test` (99). Against the real film-details add-on: Documentary and Crime gave 25 films in 2.7 seconds, Adventure and Sci-Fi 26.
- **Not checked:** the second menu by eye in the app (the owner was using it).

2026-10-08, about 10:35am. **The Channel page as the owner asked, and series.**

- **Videos → Channel:** the channels followed are one row that slides sideways when there are more than fit, and under it are the downloaded videos (Media, in Downloads), which moved here from Videos → Movies. Movies lists the Movies folder only again. (The owner: "it should only hold a slideable row … and under it will show only downloaded channel videos.")
- **Series in Movie Finder:** a Movies | Series switch beside the title; the lists, genres, second genre and search work for either. A series' page has its seasons (specials last) and the season's episodes; clicking an episode shows what happens in it and where it can be played from. An episode is played and kept as "Name S01E02".
- **The engine already read series** (`addon.catalog`, `addon.details` and `addon.streams` take any type an add-on has); an episode now also carries its `overview`. The app offers only lists that can be opened as they are: an add-on's "episodes after these ones" lists, which need ids, are left out (`Catalog.canBeBrowsed`).
- **What the owner should know:** the three add-ons the app starts with have details of series but only films to play, so an episode's "Where to Play" says none of the add-ons has it. Nothing was built or tested against any other add-on.
- **Also:** the note under a torrent said what's fetched is deleted when the film is closed; it now says a day.
- **Checked:** `pytest` for add-ons and RPC, `ruff`, `swift build`, `swift test` (101; two new). In the owner's app: the Channel page; Series' Popular list; a series' page with its eight episodes; an episode chosen, its summary, and the line saying nothing has it to play.
- **Not checked:** playing an episode (no add-on here offers one), a series with several seasons' menu, and the two-genre menu by eye.

2026-10-08, about 11:15am. **Home, from the owner's drawing.** Home is at the top of Media Discovery; the Visualizer's row is out of the sidebar until the owner has a place for it (its page is still a click on the cover in the player bar); Series Finder is a row of its own under Movie Finder, so the Movies | Series switch made earlier today is gone.

- **The page:** rows, each sliding sideways, with More at its end, which opens the page the row is a taste of (a genre row opens its Finder at that genre). A click on a song plays it; on a channel, a film or a series, opens its page; on a watched video, carries on from where it was left.
- **Overview** (top right) chooses the rows and their order: what's on the page top to bottom, with arrows and a take-off button, then every row on offer under Songs, Channels, Movies and Series, each with a tick. Start Again puts the drawing's page back. Kept in the app's settings (`HomeLayout`).
- **Rows on offer.** Songs: Your Favourite, Recommended (What's New's picks, with Download), Most Played, Recently Added, Latest Downloads. Channels: Continue Watching, Recently Watched, Your Favourite Channels (the ones followed), New From Your Channels, Recommended Channels, Your Downloaded Videos. Movies and Series, each: Continue Watching, Recently Watched, Your Favourites, Recommended, Popular Now, New, Best Rated, and a row for every genre the film add-on's list has.
- **New things kept to make them work,** all by the app on this Mac, none in the library: what's been watched and how far (`WatchHistory`: channel videos as they play, a film or an episode when it's played from its page; 200 at most; a trailer isn't counted), and favourite movies and series (`MediaFavourites`: a heart beside the name on a film's page).
- **What the names mean, said plainly:** Recommended Movies/Series is the Popular list in the genre met most among the owner's favourites and what they've watched (nothing to go on: the row says so). Recommended Channels is the channels add-on's list without the ones already followed. New From Your Channels asks the first six followed channels for their latest four videos, one paced request each, once while the app is open. **"Most Watched Worldwide" isn't offered:** no add-on here has such a list apart from Popular, and one list under two names would be a pretence.
- **A row with nothing in it yet** is one line saying how it fills, not a row's worth of space.
- **Checked:** `swift build`, `swift test` (104; three new for the rows and layout, the history, and favourites). In the owner's app: Home with the drawing's rows filled (songs, channels, movies, series), the Overview, and a series clicked on Home opening in Series Finder with its heart.
- **Not checked:** the Continue and Recently Watched rows with anything in them (nothing has been watched since they were made), carrying on a video from Home, the heart being clicked, More on each row, the genre rows, and the Overview's arrows and ticks being used.

2026-10-08, about 11:25am. **Home, after the owner tried it.**

- **View More** (was More) is a button like Overview, on the row's title line. At the end of the sliding row a click on it went to the card underneath (the owner: "it only selected the movie/song/series that is behind it"); on its own line nothing is under it. View More on Recommended Songs opens Explore on What's New, whichever tab was left showing.
- **Song cards have the artist button,** beside the artist's name, as on Explore.
- **A search by two genres can be a row on Home.** In Movie Finder and Series Finder, a + beside the second genre adds it (a tick, once it's there; click again to take it off). On Home it's "Custom Search Documentary + Crime" (`HomeSection.custom`), and it's in the Overview's list of what's on the page, where it can be moved or taken off. Its View More opens the Finder at those two genres.
- **Also:** the Finder's title no longer wraps when its menus need the room.
- **Checked:** `swift test` (104). In the owner's app: the View More buttons, one clicked (it opened Explore); the artist buttons on the song cards; the + clicked for Documentary and Crime in Movie Finder, and the row on Home with its films. (That row was left on the owner's Home.)
- **Not checked:** View More with a real mouse click (the checking tools press a button by its name, which never showed the fault the owner found), and taking a custom row off again.

2026-10-08, about 11:35am. **Three names and a drag,** at the owner's word.

- The + beside a second genre reads **"+ Home"** (a tick and "Home" once the search is on Home).
- Home's Overview is **Customise Home**.
- In it, the rows on the page are **dragged into order**; the up and down arrows are gone ("arnt user friendly"). Each row has a grip at its left and its take-off button at its right (`HomeLayout.arrange`).
- **Checked:** `swift test` (104). In the owner's app: the new names, and the list with its grips.
- **Not checked:** a drag itself. The checking tools' drag is over in a blink and the list didn't take it as one; whether a real drag reorders is for the owner to try.
- **Later, the owner tried it:** the drag works, but the line showing where the row will land was drawn in the wrong place, down among the ticks. The rows on the page were one section of a longer list, and macOS places that line wrongly in a list with several sections. They're a list of their own now, above the ticks. Not seen being dragged since: the owner had Customise Home open, so the app wasn't restarted.

2026-10-08, about 12:10pm. **Home's rows show whole cards, a page at a time.** The owner (the drag's line now lands right): a row showed a sliver of the next card with no way to reach it short of widening the window. "If the window size fits only 5 full items, it shows 5, with the -> to show more in that row … and a <- to go back. This can click on endlessly."

2026-10-08, about 12:30pm. **Kept movies and downloaded videos are offered to a phone player, behind a switch of their own.** This is what converting a kept film was for. `sharing`'s list has a new part, `movies`: the MP4, M4V and MOV files in the Movies folder (`kind` `movie`) and in `Media` in Downloads (`video`), each a name-only id, its title (the file's name), when it was written, and the file. `sharing.set` takes `films`, and `sharing.status` says it. **Off as standard, apart from sharing itself** (Settings → Sync → "Share your movies and downloaded videos too"): the Movies folder may hold more than this app put there, so the owner says yes first. Other kinds of file (MKV, AVI) aren't listed, since a phone can't play them; hidden files, another program's own folders and links to somewhere else are left alone. Format 1 still: the key is new, and a phone made before it leaves it. Section 3 of the API, two new **Sync file types** (`m4v`, `mov`) and CLAUDE.md's promises say all this. Not in it: a film's length or cover, and carrying on a film that was cut off, which matters more for a file this size. **The phone player's own side isn't built**, so nothing arrives on a phone yet. Also, at the owner's word: the conversion switch in Settings → Downloads reads "When downloading movies and videos, convert them to be used with Sync", with what it plays on and what Off means (the original, as it arrived). Both Settings pages were looked at in the running app; the new switch was left off, as the owner's to turn.

2026-10-08, about 12:50pm. **Kept videos go in `Videos` inside the Movies folder, and both folders can be chosen.** The owner: songs and music videos stay in the music library; any other video goes in Movies/Videos; movies in Movies; each adjustable in Settings → Downloads. A contract change (section 1), made at their word: the usual place for a video that isn't music was `Media` in Downloads. `config.media_folders` reads the owner's choices from `config.json` (`media_folders`), with `default_media_folders` behind them; `settings.get` gives the two folders and the usual ones, and `settings.set` takes `movies_folder` and `videos_folder` (an existing folder, never one inside the open library; `""` for the usual one). `fileops.keep_media` is unchanged and still refuses a library or a source. The share's list (`sharing.kept_media`) lists the videos folder once, as videos, when it's inside the Movies folder. App: two rows under the library folder in Settings → Downloads, each with Select… and, once changed, Use the Usual Folder; Videos → Movies leaves out what's in the videos folder, which Videos → Channel lists. **Nothing already kept is moved:** a video kept before today is still in Downloads/Media, and the app no longer lists that folder. Also at the owner's word: the note under Download quality names YouTube again ("Signing in to your YouTube account will turn this on"), the second place the app says the name after the playlist link.

- **A row is as many whole cards as fit across,** never part of one (`HomePaging.fitting`); the cards keep their size and what's left over is shared out between them. An arrow at the row's end brings the next page, one at its start goes back.
- **It reads further on as it's paged through:** a row from an add-on's list (Popular, New, Best Rated, a genre, a custom search, Recommended Channels) asks for its next stretch a page before the end, and Recommended Songs asks for more picks. A row of the owner's own things ends where they do.
- **The arrows stand beside the cards, in room kept for them at each end, not over a card.** Laid over the last card (as the owner's picture has it) the arrow lost its clicks to the card underneath, the same fault View More had. The room is kept whether an arrow is showing or not, so nothing shifts sideways as one comes and goes (it did, in the first try).
- **Checked:** `swift test` (105; one new, for how many fit). In the owner's app: nine whole cards across in the window as it was; forward three times through a custom search's 25 films, more fetched, and on into the next; the back arrow appearing.
- **Not checked:** other window sizes by eye, the back arrow being clicked, and the fix for a short last page being topped up (made after the last look).
2026-10-07. **A rip with a very long file name can be copied in.** One of the owner's rips failed every adopt since 1 Oct with "Music Organizer doesn't write tags to .app - onerepublic … files".

- **Cause:** the staged copy is named after the rip, cut to 120 characters. The rip's name is longer than that, so the cut took ".mp3" off, and everything after the first dot in "Y2meta.app" was read as the file's kind. The file always had its ".mp3": the known-issues note that said it had no extension was wrong, and is gone.
- **Fix:** `fileops.stage_path` cuts the name before its extension and keeps the extension (`_staged_name`). A name with no extension, or one that fits, is named as before.

2026-10-07, later. **Tidy sets aside the copy of a rip that a download has replaced.** The owner had 29 rips replaced by official downloads today, and each one's earlier copy (made on 1 Oct so it could be played, `MUSICORG_MATCH=unconfirmed`) stayed in the library beside the download: the same song twice.

- **Cause:** a replace job links the rip to the download and marks it `superseded`, but never looked for a copy of that rip already in the library. `plan tidy` only paired copies that share a YouTube id, and an unconfirmed copy has none.
- **Fix:** `plan tidy` now treats an unconfirmed copy whose rip is `superseded`, and whose replacement is in the library, as a duplicate: it goes to `_Replaced/`, like any other. The summary's `replaced_copies` counts them. The rip itself is never touched. Left for later: doing this in the replace job itself, so no tidy is needed.

2026-10-08. **The owner's own word over an unsure fingerprint: the `official` decision.** The owner listened to nine rips that are longer than the official track or another cut of it, and said "use official" for each. The gate had called each download `uncertain`, and nothing let them overrule it.

- **A contract change, at the owner's request** (`CLAUDE.md` rule 7): a rip the owner decides with `official` (or `official:<n>`) in the review sheet is replaced even when the fingerprints come out `uncertain`. One decision for one song. A download the gate calls `different` is never taken, with or without it; without it, `uncertain` goes back to review as before.
- `review import` records it as the usual accept with `"override": true`; `plan replace` then plans a rip whose download was turned down as unsure before (summary: `overrides`), and the replace job lets it through (`pipeline._passes`). The gate's result is still recorded. The rip's earlier copy is set aside by the next `plan tidy`.
- Not built: the same choice on the review page and over RPC (the sheet only), and `official` with a pasted link.

## 0.1.1 — in progress

### Step 09d: Duplicates and preferred names (the owner's requests, 2026-09-30)

- **Duplicates keep the best copy:**
  - The best copy is chosen by: lossless first; then a rip that isn't a YouTube conversion; then the higher bitrate; then the bigger file.
  - Any CD or iTunes rip beats a converter site's MP3, whatever the bitrates. The owner's library showed why: the first tidy plan would have kept a 128 kbps converter MP3 of a song over its 121 kbps iTunes CD rip.
  - A YouTube conversion is recognised by ffmpeg's "Lavf"/"Lavc" encoder tag, or a converter's name in the file name (`scan.youtube_converted`). The converter names y2meta, x2mate and yt5s were added.
  - When both copies come from one YouTube upload, the higher-bitrate one lost less in its re-encode.
  - `plan adopt --matched` copies in only the best rip of each song. The others (`adopt_duplicate`) are linked to it (`superseded`), and nothing is copied.
  - `plan tidy` does the same for songs already in the library twice. The lesser copy and its `.lrc` go to `_Replaced/`, and its rip is linked to the kept file. A kept file named ` (2)` gets its plain name back when that name is free.
- **Preferred names:**
  - `musicorg names set "JAŸ-Z" "Jay Z"` saves the owner's spelling in state.json (`names`).
  - New songs use it at once (replace, and adopt with official details).
  - `plan tidy` writes it into the tags (title, artist, album artist, album). It moves each file to the folder and name those give, taking the `.lrc` along, and the album's `cover.jpg` once its old folder has no songs left.
  - Only whole names are replaced, never inside the preferred spelling, so doing it twice changes nothing. A test showed "Band" → "The Band" could otherwise become "The The Band".
- **Fixed, `fileops.undo`:** undo planned every step before running any. So a batch that retagged a file and then moved it lost the tag restore: when it was planned, the file wasn't yet back where it had been tagged. Each step is now planned right before it runs. A regression test covers it.
- Undo now refreshes the index's library tracks for every file a batch touched (moves, set-asides), not only commits.
- **After the owner's tidy run** (5 duplicates set aside, 19 songs renamed; all 24 done), two gaps were found and fixed:
  - Two copies of one song, "04 Song.m4a" and "04 Song.mp3", shared one "04 Song.lrc", and setting the MP3 aside took the shared lyrics file with it. A lyrics file that both copies share now stays. `lyrics --missing` fetches the lost one again.
  - Moves left the old artist folders behind, empty. `fileops.remove_empty_folders` removes a `Music/` folder holding nothing but junk, and its emptied parents. No data is removed, so it isn't journaled, and undo recreates any folder a file moves back into. Renames call it for the folder they leave, and `plan tidy` also clears empty folders already in the library.
  - Both have tests.
- The plan and batch kind `tidy` is new (ENGINE_API.md → Enums), as are the `names` key in state.json (contract section 5) and `plan.create` kind `tidy` over RPC.
- 1,175 tests pass. New:
  - preferred names applied to the library and undone, with lyrics and cover moved along
  - new songs using them
  - only the best rip adopted, with the other linked, and undone
  - a library duplicate set aside with its " (2)" dropped, and undone
  - the `names` commands
  - the undo regression test

## 0.1.0 — 2026-09-30

The first version of the engine, run on the owner's own library.

**What it does:**
- Scans the owner's rip folders without ever changing them. It indexed 1,890 rips.
- Matches the rips on YouTube Music.
- Fixes each matched song's details, on the owner's own audio (step 09c).
- Adds covers and timed lyrics.
- Every change is journaled and can be undone.
- It can also replace a rip with the official YouTube Music download. The owner decided to keep their own audio, since many rips are CD rips, so that stays for later users moving off streaming services.

**On the owner's library:**
- 817 songs are in the library, with official details, 787 covers and 708 synced lyrics.
- 1,012 rips are waiting in review, and 61 weren't found.

**For the v0.2 Mac app:** `musicorg serve`, the JSON-RPC interface in `ENGINE_API.md` section 2.

**Tests:** 1,169 pass on macOS (Intel and Apple Silicon) and Windows, and CI runs the secret check.

**Left for later** (`docs/KNOWN-ISSUES.md`):
- relocating a source folder
- state.json backups
- keeping one copy of songs the rips have twice
- preferred artist spellings
- a check of synced lyrics against playback, in the Mac app's karaoke view

Steps, in order:

### Step 01: Project setup

- Created the repo: `CLAUDE.md`, `README.md`, `docs/`, `prompts/`, `.gitignore`.
- Copied `CLAUDE.md`, `docs/LIBRARY_CONTRACT.md`, `docs/ENGINE_API.md` and the prompt files from the v0.1 brief.
- Deviations from the step 01 prompt:
  - The brief's own README (step order, roadmap, tool install notes) is kept as `prompts/README.md`, so it's versioned with the prompts.
  - `.gitignore` also ignores `*.tsv` (so the `engine/tests/data/*.tsv` exception means something), SQLite side files (`*.sqlite-wal`, `-shm`, `-journal`), and `._*`, `Thumbs.db`, `desktop.ini`, which `CLAUDE.md` says to ignore everywhere.

### Step 02: Engine skeleton, CLI, tests and CI

- `engine/`: Python 3.12 package `musicorg` (hatchling), console script `musicorg`, dependencies exactly as in `CLAUDE.md`, dev extras `pytest` and `ruff`.
- Modules: `cli`, `config`, `tools`, `errors`, `logging_setup`, `doctor`, `status`, plus `__main__` for `python -m musicorg`.
- CLI: `--version`, `doctor` and `status` work. Every other command in `ENGINE_API.md` parses its real arguments, then prints "not implemented yet (step NN)" and exits 1. `--library`, `--json` and `--verbose` work before or after the command name. Exit codes follow `ENGINE_API.md`; unexpected errors exit 10 and print the log path.
- `config.py`: platformdirs folders, `config.json` with `last_library`, `tools` path overrides and an empty `throttle` section (filled in by step 09a). Atomic writes (temp file, fsync, rename); unknown keys are kept; a damaged file gives a plain-English error.
- `tools.py`: finds ffmpeg, ffprobe, fpcalc and deno via config override → `PATH` → common install folders. A copy that won't run, or a deno older than 2.3, counts as missing, and the search moves on to the next copy. `require()` raises `ToolMissingError` with install hints for macOS and Windows.
- `doctor`: ✓/✗ checklist for Python, the four tools, yt-dlp, yt-dlp-ejs and ytmusicapi, the settings file, and the config and log folders, with a fix under every ✗.
- Logging: rotating `musicorg.log` (the current file plus 4 old ones, 2 MB each) in the log folder, plus stderr. Nothing goes to stdout except command output. Tracebacks go to the log file only, unless the log file can't be written.
- Test fixtures generated with ffmpeg at test time: melody A (M4A and MP3), melody B (different pitch classes), pink noise, and the same noise with 2 s of silence prepended by concatenation. A manual check with fpcalc: A as M4A vs MP3 differ by 0% of fingerprint bits, A vs B by 41%, A vs noise by 57%.
- 186 tests: CLI and entry points, config round trip, tool discovery with fake programs, doctor output, audio fixtures, and the secret check below. `live` marker registered; live tests run only with `MUSICORG_LIVE=1`.
- CI (`.github/workflows/engine.yml`): `macos-15-intel`, `macos-latest` and `windows-latest`, on pushes to `main` and on pull requests, with `MUSICORG_REQUIRE_TOOLS=1`. Runs `ruff check`, `musicorg doctor`, then `pytest`. `macos-15-intel` is still current; GitHub keeps it until August 2027 as its last Intel image.
- Versions installed on the iMac: Python 3.12.10, ffmpeg/ffprobe 9.0.2 (evermeet.cx static build), fpcalc 1.6.1, deno 2.9.7, yt-dlp 2026.8.19, yt-dlp-ejs 0.8.0, ytmusicapi 1.12.3.
- Deviations and additions:
  - Homebrew's installer failed on the iMac, so the tools came from the README's direct installers. Python 3.12.10 is the last 3.12 release with a python.org Mac installer; later 3.12 releases are source only.
  - `doctor.py` and `status.py` hold those commands' logic, so `cli.py` stays argument parsing and printing only. Neither module is in `CLAUDE.md`'s module list.
  - argparse's own exit code 2 for bad arguments became 1, because 2 means "library locked".
  - With `--json`, errors are printed to stdout as `{"ok": false, "error": {"exit_code", "message"}}`, so a script reading stdout always gets JSON. Without `--json` they go to stderr.
  - `doctor` exits 0 when everything passes, 3 if a tool is missing or unusable, and otherwise 1 on any failed check.
  - `status --json` reports `library_exists` and `is_library` as booleans, rather than inventing a library-state enum.
  - `MUSICORG_HOME` puts the config, log and cache folders under one folder. Every test uses it, so tests never touch the real settings.
  - Besides `config.json`, `config.py` creates the app's own config, log and cache folders and runs doctor's write check there. Step 03a's write-rule test should allow that; it's rule 2's "engine-owned exceptions".
  - CLI output is switched to UTF-8 when it isn't already, so ✓/✗ and non-English names don't crash on a Windows pipe.
  - Windows CI installs deno with `denoland/setup-deno`, Deno's official GitHub Action, rather than winget. fpcalc comes from the official `chromaprint-fpcalc-1.6.1-windows-x86_64.zip`.
- Added at the owner's request (not in the step 02 prompt): a secret check, because the repo is public.
  - `scripts/check_secrets.py` (standard library only, Python 3.9+) flags keys, tokens, private keys, passwords in code or URLs, Google/YouTube login cookies, personal email addresses, and file names like `cookies.txt`, `browser.json`, `oauth.json` and `.env`. Findings are printed mostly hidden. Allowed emails: GitHub noreply addresses, no-reply senders and example/test domains.
  - `.githooks/pre-commit` checks staged changes and the email git will stamp on the commit. `.githooks/commit-msg` checks the message. `.githooks/pre-push` checks every commit being pushed (files, message, author and committer email), including secrets added and then deleted again. Switched on per clone with `git config core.hooksPath .githooks`.
  - CI job `secret check` scans every tracked file and the full history. `.gitignore` excludes the same secret file names.
  - A new "Secrets" section in `CLAUDE.md` and "Keeping secrets out" in `README.md`. Tests in `engine/tests/test_check_secrets.py`, so they run on all three CI machines.
  - A root `ruff.toml` lints `scripts/` with the engine's rules, targeting Python 3.9.
  - The check always writes UTF-8 and hides values with a plain `...`. The first Windows CI run failed because Windows pipes default to the old ANSI code page, which can't carry `…`.

### Step 03a: Library core (naming, init/open, lock, state)

- `naming.py`: the layout (`LibraryPaths`), `safe_component()`, `library_path()`, `candidate_names()`, plus `is_junk()` (`.DS_Store`, `._*`, `Thumbs.db`, `desktop.ini`) and `is_audio_name()`.
- `library.py`: `init()`, `open()`, `is_library()` and `environment_warnings()`.
- `fileops.py` starts here: creating the layout, the single-writer lock, and `recover_journal()`, an empty hook that step 03b fills in. Only fileops may write `lock` and `lock.info` (rule 3), and contract section 6 puts the lock under fileops.
- `state.py`: `.musicorg/state.json`, with a schema version, unknown keys kept, atomic saves (temp file, fsync (`F_FULLFSYNC` on macOS), rename), and `source_id()`.
- CLI: `musicorg init <root>` prints the layout and any warnings (`--json` too). `status` now shows warnings for a library. A locked library exits with code 2 and names the holder.
- `tests/test_write_rules.py` parses every module with `ast`. It passes on the engine and fails on a planted `Path.write_text` in a copy of the package.
- 430 tests (429 pass on the Mac; one Windows-only case test is skipped): a 45-case naming table plus limit, Unicode and Windows-budget tests; init and its refusals; the lock across two real processes (an in-process holder, and `musicorg init` as the second process, exit 2); a crash mid-save of `state.json` in a child process; warnings with a fake home folder.
- Acceptance, run on the iMac: `musicorg init ~/Music\ Organizer\ Library` created the layout and warned that Time Machine has no backup disk. Running it again changed nothing, and `musicorg status` found the library without `--library`. Also checked by hand: a folder holding an `.mp3` is refused (exit 1) and left untouched; a second writer gets exit 2 with "Another Music Organizer process (PID …, `queue run`, started 05:36) is using this library"; a folder inside a library is refused.
- Deviations and additions:
  - **Naming**
    - Reserved names also cover `COM0`, `LPT0`, `COM¹`–`COM³`, `LPT¹`–`LPT³`, `CONIN$` and `CONOUT$`, which Windows refuses too. The `_` goes after the base name, before any extension (`CON.m4a` → `CON_.m4a`), because Windows ignores what follows the first dot.
    - A leading `.` becomes `_` before trailing dots are trimmed, so `...` becomes `_` rather than nothing. Trailing dots are trimmed per component, so a title's own dots stay before the extension (`03 Wait for it....m4a`).
    - Lone surrogates (undecodable bytes in a rip's file name) become `_`, like control characters.
    - Cuts never split an accent, an emoji sequence or a flag. When that would leave nothing (e.g. one letter with hundreds of accents), the cut is made at the limit anyway.
    - Unknown album: `<Artist>/Unsorted/<Title>.<ext>` uses the same artist folder as the main template (album artist, then artist, then `Unknown Artist`). There's no track number or year, and the compilation flag is ignored without an album. No title and no source file: `Unknown Title`.
    - Tag-style numbers are accepted: track `"5/12"`, disc `"2/3"` (which also marks the album multi-disc), year `"2019-05-03"`.
    - The Windows path budget applies when the engine runs on Windows (`platform` parameter for tests). It is counted in UTF-16 units, as Windows counts (an emoji is 2). It keeps 5 characters free for a ` (99)` collision suffix, and it covers `cover.jpg` in the same folder. If cutting the title isn't enough, the album and then the artist are cut too, none below 10 characters. If even that can't fit, `PathTooLongError` asks for a shorter library folder.
    - `candidate_names()` stops after ` (1000)`, so a bug can't loop forever.
  - **init**
    - Also refuses the home folder or a drive's root folder, a folder inside another library, a root whose parent folder doesn't exist (probably a disconnected drive; creating it would put the library on the wrong disk), and a file sitting where a layout folder should go.
    - It searches for music breadth first, without following folder links, and gives up after 100,000 entries with "already holds a great many files".
    - On an existing library `init` is harmless: it takes the lock (exit 2 if another process holds it), recreates missing folders and never rewrites `state.json`. It also creates `_Staging/calibration/`, `.musicorg/journal/`, `plans/` and `undo-art/` from the contract's layout.
    - `init` saves the library as the default (`last_library` in `config.json`), so later commands don't need `--library`.
  - **Library, lock and state**
    - A folder is a library if it has `.musicorg/`. A missing `state.json` then loads as defaults, rather than making the library look like a new folder, which `init` would refuse because `Music/` holds audio.
    - `lock.info` is JSON (`pid`, `command`, `started_at` in UTC, `host`, `engine_version`). It's removed on a clean release, before unlocking. The message shows the start time in local time (with the date if it isn't today), and the computer's name only if it's a different computer. `LibraryLockedError.holder` carries the details for the RPC error in step 11.
    - `state.json` also gets `created_at`. Keys are saved sorted. A file from a newer engine (higher schema) is refused with a plain-English message. A damaged one raises `StateError` and points to a backup.
    - Other modules change state through `state.edit()` / `state.create_if_missing()`, and set the default library with `config.remember_library()`, because the write-rule test flags any other module's `.save()` call.
    - `source_id()` normalises the path: `~` expanded, absolute, symlinks resolved, NFC, and `os.path.normcase` (lower-case on Windows, unchanged on macOS).
  - **Environment warnings**
    - Also warns for `~/Library/CloudStorage` (Dropbox, OneDrive, Google Drive on macOS) and OneDrive on Windows, which make the same kind of placeholder files as iCloud.
    - iCloud Desktop & Documents counts as on when `~/Library/Mobile Documents/com~apple~CloudDocs/Desktop` (or `Documents`) exists. This is best effort.
    - Time Machine is reported missing only when `tmutil destinationinfo` says "No destinations configured". Anything else, including tmutil failing, gives no warning. Tests never run tmutil.
  - **Write-rule test**
    - It flags more than the prompt's list: `os.fdopen`/`codecs`/`gzip`/`bz2`/`lzma` opens with a write mode, `os.open` with write flags, an `open()` whose mode isn't a plain string, `os.renames`/`removedirs`/`link`/`symlink`/`truncate`, `tempfile` file and folder creators, `Path.symlink_to`/`hardlink_to`, and any `send2trash` import.
    - `tags.py` may make only one `.save()` call, per "its single mutagen save call". Calls into musicorg's own modules aren't flagged; the writing code is checked where it lives.
    - Logging's `RotatingFileHandler` isn't flagged: logs are one of rule 2's engine-owned exceptions, and `logging_setup.py` only creates the log folder through `config`.

### Step 03b: fileops (guarded operations, journal, recovery, undo, plans)

- `fileops.py` now holds the whole safety core of contract section 6:
  - `guard(paths, path, allow)`: resolves links, then the path must be strictly inside `Music/`, `_Replaced/`, `_Staging/` or `.musicorg/` (or the ones asked for). A managed folder itself doesn't count, so nothing can replace or remove `Music/`. Case matters except on Windows, so a differently-cased path is refused rather than guessed at.
  - `_move_no_overwrite`: every move. Reserve the first free name with `open(name, "xb")`, journal it, then `os.replace`. Names are compared ignoring case and Unicode form, so `Song.m4a` and `song.M4A` collide on any drive. EXDEV → `CrossVolumeError`; on Windows a `PermissionError` gets 5 more tries 0.4 s apart, then `FileInUseError`. On any error the reserved name and any new folders are removed and the file stays where it was.
  - Operations, each journaled as `intent` (fsynced) → act → `done`: `stage_path`, `commit`, `copy_in`, `supersede`, `move`, `trash`, `write_tags` (journal and undo side only) and `write_sidecar`. `copy_in` compares the SHA-256 of what it read with the copy read back, and checks the original's size and modification time before committing and again after.
  - Journal: `.musicorg/journal/YYYY-MM-DD.jsonl` (UTC date) with `batch_start`, `intent`, `reserved`, `done`, `failed`, `recovered` and `batch_end` lines. Library paths are stored relative to the root. F_FULLFSYNC on macOS for intents, reserved names, batch starts and ends, and copied files.
  - Batches: `with fileops.batch(lib, kind) as b`, or open batches for step 09b (`open_batch`, `resume_batch`, `close_batch`), which recovery never closes.
  - Recovery (the step 03a hook in `library.open`): each `intent` without `done` is completed or rolled back from what's on disk, journaled as `recovered` and logged. Batches that never ended are closed as `interrupted`.
  - `undo(lib, batch_id, dry_run, jobs)`, itself a batch of kind `undo`.
  - Plans: `Plan`, `PlanOp`, `FileCheck`, `FolderCheck`, `new_plan`, `save_plan`, `load_plan`, `validate`, `check_op`, `sha1_head`.
  - `discard_staged`, `clean_staging` and `write_export`.
- CLI: `musicorg journal list [--limit N]` (no lock) and `musicorg undo <batch_id> [--dry-run]` (lock), both with `--json`.
- `scripts/fileops_demo.py <root> <files…>`: copies files into a library in one batch and prints the batch id.
- 589 tests pass (2 skipped: the real-Trash test and an existing Windows-only one). Every operation is tested for success, a crash before acting, a crash between acting and `done`, a name collision, undo, and refusing a file outside the library. Also: links out of `Music/` refused as source and destination; a file that appears right after the name check is never overwritten; `clean_staging` and `discard_staged` never follow links, and refuse a `_Staging/` that leads elsewhere; a real process killed mid-move (`os._exit`) and recovered by the next one; the manual check below, run end to end.
- Manual check, run on the iMac with a scratch library and three generated files (`Melody A.m4a`, `Melody A.mp3`, `Pink Noise.m4a`), using a scratch settings folder so the default library didn't change:
  1. `musicorg init` created the scratch library (with the usual Time Machine warning).
  2. `python scripts/fileops_demo.py <root> <3 files>` printed `b_20260928-202402-e5df5b` and copied the files into `Music/Unknown Artist/Unsorted/`.
  3. `musicorg journal list` showed it: `demo  closed  3 copied in`.
  4. `musicorg undo b_20260928-202402-e5df5b --dry-run` listed three moves to `_Replaced/` and changed nothing; `musicorg undo b_20260928-202402-e5df5b` did them as batch `b_20260928-202404-742e94`.
  5. `Music/` was empty (the `Unknown Artist/Unsorted/` folders the batch made were removed too), `_Replaced/Unknown Artist/Unsorted/` held the three files with the originals' SHA-256, and the originals' SHA-256, sizes and modification times were unchanged. `journal list` then showed the batch as undone by the undo batch.
  - The real-Trash test (`MUSICORG_INTEGRATION=1 pytest -k real_trash`) passed once on the iMac. It leaves one file, `trash-test (safe to delete).txt`, in the Trash.
- Deviations and additions:
  - **Signatures:** the functions take the library (a `Library` or its `LibraryPaths`) first, which the prompt's signatures leave out: `guard(paths, path)`, `discard_staged(lib, path)`, `clean_staging(lib)`, `write_export(lib, path, data, sources=...)`, `validate(lib, plan)`, `check_op(lib, op)`. `write_export` takes the registered sources as a required `sources=` argument until step 05 stores them.
  - **Lock:** every operation, batch, plan save and staging clean-up refuses to run unless this process holds the library's lock. `write_export` and reading the journal or a plan need no lock.
  - **Reserved names:** the intent is journaled first (with the name expected to be free and the folders to be created), then the reserved name in its own fsynced `reserved` line, then the move. So a crash between reserving and journaling still leaves recovery something to find. Recovery only removes a reserved name that's empty and newer than its intent.
  - **Deletes outside `_Staging/`** (contract 6.6 now says so): an empty reserved name that was never filled, and, during undo, folders the undone batch created that are empty again apart from junk (which goes with them). Without the second, undo would leave empty `Artist/Album` folders behind, and `Music/` wouldn't be back as it was.
  - **`stage_path`** isn't journaled: it only creates `_Staging/<batch_id>/` and picks a free name there, and staging is scratch space.
  - **`write_tags`:** there's no tag reader until step 04, so `fileops.tag_access` (read and write a file's tags as a JSON-safe dict, the cover as its SHA-256) is the hook step 04 fills. Until then `write_tags` says "not implemented yet (step 04)", and recovery leaves an interrupted tag write for later. Undo restores the fields the batch changed that still have the batch's values; fields changed again later are left alone and named. With no later changes that's exactly the before-state, added fields removed. No collision test: a tag write doesn't create a name.
  - **`write_sidecar`:** `suffix` is `.lrc` (or another short extension) for `<track>.lrc`, or `cover.jpg` for the folder's cover. Returns the sidecar's path, or None when a different `cover.jpg` was left alone. Superseding a different `.lrc` is its own journaled `supersede`, so undo reverses the two in order.
  - **Undo:** it stops at the first problem and skips operations an earlier undo already reversed, so it can simply be run again. Undoing an undo re-applies the batch. A file that's no longer where the batch left it is skipped and reported. Undo closes an open batch. The queue hook is a `BatchJobs` object (`cancel_queued`, `running`) that step 09a provides: queued jobs are cancelled first, then undo refuses while one is running. A dry run cancels nothing.
  - **Plan preconditions:** `FileCheck` (size, modification time in nanoseconds, and `sha1_head`, the SHA-1 of the first 1 MiB), the item's state through a lookup function (no lookup means the check fails, not that it passes), and `FolderCheck` for the target folder: whether it existed, and its entries apart from junk. A plan fails if that folder has become a file, or if something new has the target's name (ignoring case). Other new files there are fine, e.g. an album's earlier tracks committed by the same batch.
  - **`copy_in`** refuses a source inside the library. If the original changes after its verified copy was committed, that's logged as an error instead of failing the operation.
  - **`move`** onto the file itself does nothing. Case-only renames aren't supported yet.
  - `journal list` has `--limit N` (default 20), since RPC `journal.batches` takes a limit.
  - `ENGINE_API.md` → Enums gained batch kind, batch status, journal operation and undo step status.
  - New errors: `OutsideLibraryError`, `CrossVolumeError`, `FileInUseError`, `FileOperationError`, `SourceChangedError`, `IntegrityError` (exit 1), `NotFoundError` and `UndoError`.
  - **Tests:** every test gets a fake Trash. The real-Trash test is marked `integration` and runs only with `MUSICORG_INTEGRATION=1`, never in CI, so a plain `pytest` never puts files in the owner's Trash. In tests, fsync only checks that its file is open and F_FULLFSYNC is skipped: on the iMac's spinning disk F_FULLFSYNC took 0.14–0.25 s and fsync about 10 ms, which made the suite several times slower. One test checks that macOS uses F_FULLFSYNC, and another that the intent is flushed before anything changes.
  - `fileops.py` is about 2,300 lines. It stays one module, as rule 3 and the write-rule test expect, with a section per topic.
- CI: the first push with step 03b (together with step 04) passed every step 03b test on all three runners. Only step 04's Ogg sample failed, on the Macs; see step 04.

### Step 04: Tags, probe and the audio-integrity check

- `tags.py` (mutagen 1.48.1):
  - `TrackTags`: every field of contract section 4, standard and `MUSICORG_*`, plus `cover` and `cover_mime`. None means absent (in a change: leave it); `REMOVE` deletes a field; `warnings` says what went wrong while reading.
  - `read_tags`: M4A, MP3, FLAC, Ogg Vorbis and Opus. WebM, raw AAC, WAV and anything else give empty tags and a warning, and never raise. Messy MP3s read without errors: ID3v1 only, ID3v2.2, duplicate frames, broken frames, UTF-8 text in a frame that says it's Latin-1 (repaired, with a warning), and files that aren't MP3 at all.
  - `write_tags`: changes only the fields it's given and keeps the rest (iTunSMPB and other freeform atoms, composer, comments, other TXXX frames, unknown frames in v2.3 files, back covers and other pictures). M4A provenance goes in `----:com.apple.iTunes:MUSICORG_*` atoms as UTF-8; MP3 is ID3v2.3 with the year in TYER and provenance in TXXX frames; FLAC, Ogg and Opus get plain comments and a front-cover picture block. `MUSICORG_VERSION` is joined with `; `. One mutagen save call.
  - `probe()` (ffprobe): codec, duration, kbps, sample rate and channels. `audio_hash()` (ffmpeg): MD5 of the decoded audio, always computed fresh. No cache yet; the prompt allows one only for scan-time reporting, so step 05 can add it.
  - `new_track_id()`: a UUIDv4.
- `fileops.write_tags` is now the verified write (contract 6.7): hash the audio → copy the file into `_Staging/` → write the tags on the copy → hash the copy and read its tags back → journal the intent (complete before- and after-state, the audio MD5, the staged copy) → keep the old cover in `.musicorg/undo-art/` → swap the copy in with `os.replace` (with the Windows retry) → `done`. If the audio or the tags don't match: `IntegrityError`, the copy is discarded and the file is untouched.
  - Recovery reads the file's tags: the new ones mean the swap happened (completed); the old ones mean it didn't (rolled back, the staged copy removed).
  - Undo works from the journaled before-state: fields that were absent are removed, including a `MUSICORG_ID` the batch added, and a replaced cover comes back from `undo-art/`.
  - A file's `MUSICORG_ID` can't be changed or removed, except by the undo of the batch that added it.
- `scripts/check_compat.py [<folder>]`: a scratch library with a 10-second tone as M4A and MP3, tagged with every field through the real verified write, and a checklist for Apple Music and Kid3 or Picard.
- 678 tests pass on the iMac; 3 are skipped (the real-Trash test, and two Windows-only ones). 97 are new, and step 03b's 7 tests with a fake tag store were replaced by real ones. Every field round-trips in all five formats with the audio hash unchanged; Unicode (Japanese, emoji, accents); covers in JPEG and PNG; unmanaged atoms, frames and comments survive; the messy MP3s above; files whose tags aren't read; values outside the schema refused; probe of all eight sample kinds; adding lyrics and a cover then undoing them leaves neither and the same audio; a write that changes the audio or doesn't read back is refused with the file untouched; a crash on either side of the swap is recovered; the track id rule; and, on the Windows runner only, a file held open by another handle gives `FileInUseError` with the original intact.
- Compatibility check (`scripts/check_compat.py`, run on the iMac):
  - ffprobe reads every field of both files, the `MUSICORG_*` ones included, and the 600 px cover.
  - macOS's own reader (`afinfo`, AudioToolbox) reads the title with its Japanese, the artist, album, year, genre and track number from both the M4A and the ID3v2.3 MP3. It doesn't report artwork or lyrics.
  - Apple Music (Music app, checked by the owner in Get Info): both files show the right title with its Japanese, artist, album artist, album, genre, year, track and disc numbers, the artwork and the three lines of lyrics. The M4A shows the explicit (E) mark.
  - Kid3 3.10.1 (`kid3-cli`, installed on the iMac for this; Picard wasn't needed): both files show every `MUSICORG_*` field with its value, the front cover, the lyrics with their Japanese and emoji, and the explicit flag (M4A "Rating/Advisory 1", MP3 `ITUNESADVISORY 1`). Kid3 reports the MP3's tag as ID3v2.3.0.
- Deviations and additions:
  - **Types:** the year, track and disc numbers are whole numbers, and the year is written as 4 digits (a full date in a rip reads as its year, and stays in the file unless the year is changed). `explicit` is True/False. `match_score` keeps 3 decimals. `only_copy=True` writes `1`; False removes the field, since the contract only defines `1`. `version` is a list of tokens.
  - **Empty text** counts as "not given", so it leaves a field as it is rather than erasing it; `REMOVE` erases.
  - **Checked values:** `MUSICORG_SOURCE` and `MUSICORG_MATCH` must be enum values, numbers must be in range, and the cover must be JPEG or PNG; anything else is a ValueError before a file is touched.
  - **Several values in one field** (two ARTIST comments, duplicate TIT2 frames) read joined with `; `. Writing that field stores one value.
  - **Covers:** the managed cover is the front cover: APIC type 3, picture type 3 in FLAC, Ogg and Opus, and M4A's `covr` (all of it: M4A has no picture types). Other pictures are kept.
  - **Lyrics in MP3:** all USLT frames count as the lyrics; a write replaces them with one (language `eng`).
  - **Totals:** a track or disc total isn't kept when its number is removed, because ID3 can't store a total alone.
  - **Vorbis aliases:** TOTALTRACKS, TOTALDISCS and UNSYNCEDLYRICS are read when the usual names are missing, and replaced by the usual names on write.
  - **Explicit:** `rtng` 1 is explicit and 0 not; iTunes' 4 also reads as explicit and 2 ("clean") as not. MP3 and Vorbis use `1`/`0`. The contract's table now says so.
  - **ID3v2.3:** mutagen converts only when `update_to_v23()` is called first; saving with `v2_version=3` alone kept the v2.4 TDRC frame. The conversion deletes v2.4-only frames, so the ones players also read in v2.3 (sort names TSOP, TSOA, TSOT, TSST; TMOO; TPRO; RVA2 ReplayGain) are carried across, as mutagen's documentation suggests. Other v2.4-only frames (e.g. TDRL, TDTG, SIGN) are dropped, and frames mutagen doesn't know can't be kept from a v2.4 file (logged). Only the library's copies are ever written, never the owner's rips.
  - **undo-art:** a PNG cover is kept as `<sha256>.png` (contract section 1 updated).
  - **The verified write also** reads the tags back from the copy and compares them with what was asked, and checks the file's size and modification time just before the swap (`SourceChangedError` if another app changed it).
  - **Journal order:** a tag write's intent is journaled once the staged copy has passed both checks, just before the swap; the library file isn't touched before then. A crash earlier leaves only the staged copy, which `clean_staging` removes.
  - **Undo** keeps step 03b's rule: a field changed again by a later batch is left as it is and named.
  - `REMOVE` moved from `fileops` to `tags`, and step 03b's `tag_access` placeholder is gone.
  - **Recovery of a move** now also compares the reserved file's size with the size in its intent, so an empty reservation whose source vanished isn't taken for a finished move.
  - New `samples` test fixture: 3 seconds of melody A as M4A, MP3, FLAC, Opus, Ogg Vorbis, WebM, WAV and raw AAC, plus an MP3 with no ID3 tag.
  - Homebrew's ffmpeg (the CI Macs) has no libvorbis, so the first CI run couldn't make the Ogg sample. The fixture now uses libvorbis when it's there and ffmpeg's own Vorbis encoder otherwise (marked experimental, stereo only), and the Ogg sample is stereo either way. Both paths were run on the iMac.
  - New error `AudioError`. `ENGINE_API.md`: batch kind `demo` now covers both manual-check scripts.
- CI: green on all three runners (678 passed on each, 3 skipped), once the Ogg sample was fixed. Windows ran the file-in-use test and the link tests.

### Step 05: Read-only scan of existing rip folders

- `normalize.py`: `parse_filename`, `parse_tags`, `best_parse` and `compare_key`.
  - Takes out junk (official video/audio/lyric video, lyrics, visualizer, audio, HQ/HD/4K/1080p, bitrates, free download, out now, premiere, full song, `[… Release]` label tags, emoji and symbols) and keeps version tokens as `kind[:detail]` (remix, radio edit, extended, VIP, bootleg, flip, live, acoustic, unplugged, remaster, instrumental, sped up, slowed, nightcore, cover, demo, clean, explicit), inside brackets, nested brackets, and as dash-separated parts.
  - Artists split on feat./ft./featuring/with, ` x `, ` & ` and `,`, main artist first. A remixer named where the artist should be is recorded as a version token and marked uncertain.
  - Confidence: a clean "Artist - Title" is 0.9; names from real tags 0.95; an artist tag with a title-only file name 0.8; a dash spaced on one side only ("Artist- Title") 0.75; a single token 0.3; a detectably reversed order 0.4. Bands: high ≥ 0.8, mid, low < 0.5.
- `index.py`: `index.sqlite` with the prompt's tables, `PRAGMA user_version` 1, WAL, a connection per thread, read-only connections for no-lock commands (a missing index reads as empty). Stable item ids: `i_` + 16 hex characters of SHA-1 of `<source_id>/<rel_path>` (NFC).
- `scan.py`: sources (`add_source`, `remove_source`, `list_sources`), `scan`, `scan_library` and `rebuild`.
  - The scan walks each source without following links, skips hidden files and folders, junk names and any folder holding a library, and indexes the audio extensions from the prompt: probe, tags, best parse, `sha1_head`. Files are only ever opened for reading.
  - Incremental: a file with the same size and modification time isn't read again. Files that have gone are dropped from the index.
  - Flags: `not_adoptable` for WebM, raw AAC and WAV; `suspect_upscale`; `unreadable` when ffprobe can't read the audio.
- CLI: `sources add|list|remove`, `scan [<id>…]` (progress on stderr) and `index rebuild`. `status` now shows the sources, library tracks, item counts by state with percentages, and the low-confidence count.
- 859 tests pass (3 skipped, as before). New: 119 file-name cases in `tests/data/filenames.tsv`, plus tests of tags parsing, name comparison, the index, the scan (incremental rescans, sources left byte-identical, links, a library inside a source, a missing source, an unreadable folder), sources, the rebuild keeping ids and decisions, and the commands.
- **Acceptance** (2026-09-29), run on the owner's Apple Music media folder (1,890 audio files, 9.2 GB: 1,491 MP3, 398 M4A, 1 WAV) as the source of a new library on the Desktop, with the Music app closed:
  1. `touch` a marker; `sources add`, then `scan`: completed, all 1,890 files read in 92 s. A second scan took 1 s (1,890 unchanged).
  2. `find <source> -newer <marker> ! -name .DS_Store` printed nothing, for the source and for the whole Apple Music folder around it. The same after `index rebuild`.
  3. `status`: 1,890 items, all `new`; 90 flagged `suspect_upscale`, 1 `not_adoptable` (the WAV). Low parse confidence: 30 on the first scan, 22 (1.2%) after the fixes below, with 1,864 high and 4 mid.
- **Fixes from the real library.** Reading the first scan's parses turned up names the table didn't cover. Each is now a case in the table:
  - Download sites as the first part ("Y2meta.app - ", "onlymp3.to - ", "x2mate.com - ", "yt5s.io - ") were taken as the artist; any web address at the start or end of a name, or alone in brackets ("(mp3convert.org)"), is now junk. Only common endings count, so "Mr.Kitty" and "Will.i.am" stay names.
  - onlymp3.to's ending `-<video id>-192k-<timestamp>` is taken off; the video id is kept in `notes`.
  - A dash or tilde with a space on one side only ("Artist- Title", "Artist -Title", "Artist~ Title") separates, at 0.75. "Jay-Z" still doesn't split.
  - Figure dashes and other dash look-alikes count as dashes. Web entities are decoded ("can&#39t" → "can't"); a plain "S&M" is left alone.
  - Underscores standing in for an apostrophe ("Ain_t") or quotes ("(From _Film_)") in names that otherwise use spaces. Names joined only by hyphens ("john-newman-love-me-again") read as words.
  - Bracket groups made only of upload words are junk even in new combinations: "(Animated Video)", "[FULL-HD]", "[HD UPGRADE]", "(Video Oficial)", "(Lyrics Lyric Video)", "(Very High Audio Quality)". "[Supported by …]" is junk. A trailing unbracketed "lyric" is junk like "lyrics".
  - A stray bracket ("Here (Lucian Remix))" gave "Here )") is dropped.
  - **An artist tag with no title tag:** Apple Music shows such a file under its artist with the file name as its name. `best_parse` now takes the artist from the tag and the title from the file name (0.8), dropping the artist when the name repeats it ("Portugal The Man Do You" → "Do You"). Before, the tag artist was ignored: 8 of the 30 low-confidence files had one.
- **Known limit:** a scan doesn't re-read unchanged files, so parser changes reach the index only through `musicorg index rebuild` (38 s on this library with the files cached).
- Deviations and additions:
  - **Parsed** also carries `artists` (everyone credited), `credit` (the artist text as credited, before splitting: "Simon & Garfunkel", "Tyler, The Creator"), `artist_uncertain`, `source` (filename or tags) and `notes`. Splitting on `&` and `,` follows the prompt but breaks up duos and names with commas; `credit` keeps the whole name, so step 06 can match either.
  - **`compare_key`** also removes accents from Latin letters ("Beyoncé" = "Beyonce"), which rips often drop. Marks on other scripts are kept (Japanese が stays が).
  - **Artist splitting:** ` x ` splits only in lower case, so "Lil Nas X" stays whole. `vs.` also splits.
  - **More junk** than the prompt lists: producer and director credits ("Prod. by …"), a browser's duplicate counter "(1)" at the very end, download-site names ("y2mate.com - ", see above), genre tags in square brackets ("[Dubstep]") and junk tags at the start ("[MV] Artist - Title").
  - **Words that aren't junk or a known version** stay in the title: "(Part 2)", "(Bass Boosted)", "(8D Audio)", "(Piano Version)". The last three are different recordings, so they shouldn't match the original automatically; they'll go to review.
  - **Reversed order** is only detectable when the left side carries video junk or a version ("Blinding Lights (Official Video) - The Weeknd"). A plain "Title - Artist" can't be told apart and reads as "Artist - Title". A `|` separator gives low confidence either way.
  - **Channel names:** a VEVO or "- Topic" channel in the artist names the artist (mid confidence). "Nightcore - …" is a version, not an artist. Promo channels (Trap Nation and the like) and junk artists ("Unknown Artist", "YouTube") mean the title is a video title, parsed like a file name.
  - **`best_parse`:** when real tags and the file name agree on the title, version tokens from both are kept, so a remix named only in the file name is still a remix.
  - **Index columns:** `mtime_ns` (nanoseconds, as `fileops` plans use) instead of `mtime`; `parsed_json` (the whole parse); `scanned_at` on items and sources. `library_tracks` is keyed by `rel_path` (from the library root, "Music/…"), with `musicorg_id` indexed but not unique. `raw_tags_json` holds the managed tags (cover as its SHA-256), the encoder and comment (new `tags.read_extra`), and read warnings.
  - **The rebuild** empties and recreates the index's tables in place rather than deleting the file. `queue.sqlite` isn't created until step 09a and is never touched.
  - **The scan** also skips file links (not only folder links) and Windows hidden files, and never treats items as gone when their source isn't connected or a folder couldn't be read. It reads with 4 worker threads and writes to the index in batches of 200, so an interrupted scan keeps its progress.
  - **`suspect_upscale`** (a heuristic, as the report will say): an MP3 of 256 kbps or more with signs of a YouTube source — video junk in its name, an ffmpeg encoder tag (Lavf/Lavc, what online converters use) or a converter named in its name or comment.
  - **States from state.json and the library** outrank `new`: a superseded link → `superseded`; a library file with `MUSICORG_SOURCE` `rip_copy` whose `MUSICORG_ORIGIN_PATH` is the rip → `adopted`; the owner's decision → `matched_user`, `only_copy` or `skipped`. The state.json keys (`sources`, `decisions`, `superseded`) are documented in `state.py` for steps 07 and 09b.
  - **`sources add`** also refuses a folder overlapping another source. state.json is the record of sources; the index mirrors it.
  - New: `ENGINE_API.md` → Enums gained the item flags; `naming.is_within`; error `LibraryIndexError`.

### Step 06: YouTube Music matcher

- `youtube.py`, the one gate to YouTube, with search and metadata only:
  - `search_songs(query)`, the "songs" search as `Candidate`s; `get_track(video_id)` via `get_watch_playlist`; and `get_album(browse_id)` with `find_track`, which places a song by videoId, else by the one track with the same normalised title and a length within 2 s, else leaves the number empty and logs it.
  - **Rate limiter**, one per process: 1 request per 1.5 s ±0.5 s. It backs off 5 s then 10 s on HTTP 429, a 5xx or a connection failure, and after 3 in a row raises `YouTubePausedError` (exit code 4) and refuses every call for 30 minutes.
  - **Replay mode** (`MUSICORG_REPLAY_DIR`): answers only from recordings; a miss raises `ReplayMissError`. Every test runs in it (an autouse fixture), so no test can reach the network.
  - **Search cache:** raw responses in `search_cache`, keyed by the normalised query, for 30 days.
  - `scripts/record_ytm.py` records responses; `cases` records every search the harness cases need.
- `match.py`: `queries`, `score`, `assess`, `classify`, `match_item`, `run` and `write_sample`, with the prompt's weights (artist 0.35, title 0.35, version 0.20, duration 0.10), AUTO conditions, clean/explicit rule and thresholds.
  - Items are saved one at a time, so an interrupted run carries on where it stopped.
  - Candidates rejected in state.json are never proposed again.
- `musicorg match [--limit N] [--rescan]`, with progress and an estimate of the time left on stderr. It ends by writing `Reports/auto-sample.csv` through `fileops.write_export`.
- `normalize.parse_title` reads YouTube Music's own titles. Parts after " - " that are only versions come out as version tokens ("Yesterday - Remastered 2009" → `remaster:2009`); `parse_tags` now does the same for tag titles. Also new: `Parsed.from_dict`.
- **Evaluation harness** (`tests/data/match_cases.json`, `test_match_harness.py`): 47 hand-labelled cases, 42 of them rips from the owner's library and 5 made up. They cover remixes (including the owner's "R" mark), live versions, clean/explicit pairs, a cover, the tribute trap, wrong artists, video rips a few seconds long, title-only names and a non-song.
  - Result: **0 false AUTO matches, top-1 47/47 (100%)**; 19 AUTO, 23 review, 5 not found.
  - I labelled the cases from each candidate's artist, title, album, length and explicit flag. The matcher's own result was on screen while I did, so the labels aren't independent of it; the owner's listening check below is the independent test.
  - A third test pins each case's expected state, so a rule change that moves a case has to be deliberate.
- 61 searches, 6 track lookups (one of a video that doesn't exist) and 5 albums recorded in `tests/fixtures/ytm/` (1.3 MB). 951 tests pass (4 skipped: the three as before, and the live search).
- **What the recorded responses showed (ytmusicapi 1.12.3)**, and the code now relies on:
  - Search: every field the prompt names is there. Official audio is `MUSIC_VIDEO_TYPE_ATV`, music videos `…_OMV`. `limit` is a minimum: 20 results come back for `limit=10`, so the engine keeps the first 10.
  - `get_watch_playlist` tracks have `length` ("3:55") and `year`, but no `duration_seconds` and no `isExplicit`. A video that doesn't exist raises `YTMusicServerError` ("No content returned by the server"), and `get_track` returns None.
  - **Albums list other videoIds than search**, often the music video, for 3 of the 5 recorded albums. The title-and-length fallback placed every one.
  - **The album-level `isExplicit` is unreliable:** Eminem's *Recovery* says false while all 17 tracks say true. Only the per-track flag is used.
  - Artist names can carry odd spellings ("JAŸ-Z"); `compare_key`'s accent folding matches them.
  - ytmusicapi parses the body as JSON before checking the status code, so a 429 served as a web page arrives as a JSON error, which also counts as a slow-down.
- **Acceptance** (2026-09-29):
  1. Harness: 0 false AUTO matches, top-1 100% (47 cases).
  2. `musicorg match --limit 100` on the owner's library (the Apple Music folder scanned in step 05) ran without errors: 100 items in 2 min 37 s with 101 searches; 36 AUTO, 64 review, 0 not found.
     - Every AUTO match I checked by metadata is the same artist, the same title, an official album track and within 2 s.
     - Why items went to review: a length 3–60 s off (usually a YouTube rip of the right song), a different title ("Are You Mine?" vs "R U Mine?", typos), or a different artist ("Adventure Club - Crave You", which is their remix, tagged without the word "remix").
     - Nothing was `not_found`. An exact title with the same versions already scores 0.55, so almost any same-title song reaches review at 0.60. The report in step 07 should rank review items by score.
  3. `Reports/auto-sample.csv` written with 20 links. **Listening check: the owner listened to all 20; every one is the same recording as the rip.**
- **CI** (commit `deff4f8`): green on all three runners. macOS Apple Silicon and Intel: 951 passed, 4 skipped. Windows: 950 passed, 5 skipped (its platform-only skips, the real-Trash test and the live search).
- **The owner's rules** (asked after the first run):
  - **"R" means remix.** A final capital "R" or "(R)" in a rip's name or title ("Stressed Out R", "Done Wrong (R)", "Black Out Days R(slowed)"; 124 files in the library) becomes the version token `remix`. YouTube Music's own titles are left alone ("Vitamin R" stays). A bare `remix` never equals a named one (`remix:filous`), so these rips are AUTO only when YouTube Music's track is an unnamed "(Remix)" too, with the same length. Otherwise the right remix can rank first in review.
  - **Always the explicit version, unless the rip's name says clean.** "Edited", "censored" and "clean edit/mix/radio edit" now also mean clean ("uncensored" already meant explicit). A track whose own title says clean is never AUTO for a rip that doesn't say clean. That's on top of the pair rule, which already took the explicit one.
  - Re-checking the 36 AUTO matches from the real run with both rules changed none of them. The index keeps the old parses of the "R" files until `musicorg index rebuild` (the step 05 limit).
- Deviations and additions:
  - **Artist similarity** pairs everyone credited on both sides, including "feat." artists in a candidate's title, so a mislabelled "Eminem & Rihanna - Run This Town" finds JAY-Z's track (feat. Rihanna). AUTO still needs the rip's main artist or its whole credit to equal a candidate artist.
  - **Artist equality ignores spaces**, because tags say "Cold Play" and "Audio Slave". Titles must be exactly equal, as the prompt says.
  - **Queries** use the whole credited artist ("Michael Franti & Spearhead") where the prompt says main artist; YouTube Music finds both.
  - **Title-only rips** ("Mase-Feel So Good") match a candidate artist at the start or end of the title for scoring, but are never AUTO (no main artist).
  - **Clean/explicit:** a rip's own advisory tag counts as saying explicit. When the rip says neither and there's a pair, only the preferred version can be AUTO. If it isn't eligible (e.g. its length is 3 s out), the item goes to review; the other version is never taken instead. A disagreement is recorded as `version_mismatch`, since the enum has no separate code.
  - **Soundtrack notes** ("(From "Top Gun: Maverick")", "- From the Motion Picture …") are junk in brackets and after a title's " - ", but not elsewhere: "The Beatles - From Me To You" keeps its title.
  - **state.json** gains `rejected` ({item_id: [videoId, …]}), which step 07 writes. **config.json** gains `prefer_explicit` (default true).
  - **Stored candidates** carry the ENGINE_API Candidate shape plus `link`, `video_type`, `year` and `thumbnail`. Items store the review-reason codes; candidates store the human reasons followed by the codes.
  - **Recordings are trimmed:** opaque feedback tokens are removed everywhere, a watch playlist keeps only its first track, and an album drops its recommendations and description. A failed request is recorded as its error and replayed as the same error.
  - **The time-left estimate** uses the time items have actually taken so far (paced by the rate limiter), so cached searches and slow answers are counted too.
  - **auto-sample.csv** is UTF-8 with a byte-order mark (Excel and Numbers read the names correctly). It adds the album and the rip's full path, and draws its 20 from every `matched_auto` item in the index, not only this run's.

### Step 07: The decision report and the review spreadsheet

- `report.py`, for `musicorg report [--out <dir>]` (no lock). It writes `report-YYYY-MM-DD.md` and `.csv` through `fileops.write_export` (default `Reports/`) and prints the table, the recommendation and both paths. The markdown has:
  - the headline table: every item state, with counts and percentages;
  - the recommendation from the prompt's thresholds (not found ≥ 30%: adopt first; AUTO ≥ 60%: replace first), with a neutral paragraph when neither is met;
  - why review: each reason code, as a share of review items;
  - why not found: no results against a low score, and the 30 closest misses;
  - the version profile, library-wide and per state;
  - quality: the bitrate distribution, formats, `suspect_upscale` and the note on 128 kbps AAC;
  - the cost of replacing every `matched_auto` item at the step 09a pace.
- `review.py`, for `musicorg review export <csv> [--include-auto]` (no lock) and `musicorg review import <csv>` (lock), with the prompt's columns, checks and decisions. `accept`/`cand:n` → `matched_user`; `url` → fetched with `get_track` and scored; `only_copy` with its fixes; `skip`; `reject:n`.
- CLI: `report`, `review export`, `review import`. `config.THROTTLE_DEFAULTS` holds the step 09a pace (8–25 s pauses, 20–40 s for the first 20, 300 per 24 h); `Config.throttle()` merges the owner's changes. New helpers: `scan.source_folders`, `scan.item_path`, `index.all_candidates`, `match.candidate_id`.
- 979 tests pass (4 skipped). New: the report on a fixture index (exact counts, percentages, sections, files, never overwriting, the cost estimate, each recommendation) and the review round trip. The round-trip tests cover every decision; all bad rows reported with row numbers and nothing imported; commas, quotes, newlines and other scripts surviving; a cp1252 file refused; a moved row refused; a double import changing nothing; pasted links scored (high, low and unavailable); and a spreadsheet exported before `index rebuild` importing after it.
- **Acceptance** (2026-09-29, the v0.1 checkpoint):
  1. `index rebuild` (so the "R" files parse as remixes), then `musicorg match` over the whole library: 1,890 items in 52 minutes, 1,980 searches, no errors or slow-downs.
  2. `musicorg report`:

     | State | Items | Share |
     |---|---:|---:|
     | `matched_auto` | 704 | 37.2% |
     | `review` | 1,123 | 59.4% |
     | `not_found` | 62 | 3.3% |
     | `unsupported_format` | 1 | 0.1% |

     Recommendation: neither threshold is met (37% AUTO against 60%; 3% not found against 30%), so the review decides how much gets replaced.
     - Review reasons: length off 925 (82%), title 268, artist 262, version 126, a hard-to-read name 16.
     - **534 reviews differ only in length.** Same artist, title and version, official audio; off by up to 5 s: 178, 5–10 s: 91, 10–30 s: 131, over 30 s: 134. The report now shows this breakdown, which the prompt didn't ask for.
     - Replacing the 704 AUTO items: about 3 days at the queue's pace.
     - The 8 AUTO matches carrying a version (two 2003 edits, six remixes) all name the same remix or edit, at the same length.
  3. **Stop:** the table and recommendation go back to the owner's Claude chat before steps 08–11.
- **CI** (commit `0833b13`): green on all three runners. macOS Apple Silicon and Intel: 979 passed, 4 skipped. Windows: 978 passed, 5 skipped.
- Deviations and additions:
  - **Candidates are identified by the video id in the row's own `candN_url`**, never by their position in the index. That's what makes an export from before a rebuild import correctly (the rebuild drops candidates), and makes a second import of the same file change nothing, even after a `reject` has removed a candidate.
  - **`unsupported_format`** in the report: a WebM, raw AAC or WAV rip with no official match (`not_found` or `only_copy` with the `not_adoptable` flag), as contract section 3 says. It can't be adopted in v0.1, so it's counted apart. The index state is unchanged; step 09b sets the real state.
  - **The report's CSV** lists every item: its state, reasons, flags, format, bitrate, length, parse, and the chosen or best candidate with its link.
  - **The cost estimate** takes the rolling 300-a-day cap as the limit on days, and adds up the pauses plus an assumed 10 s per download for the hours.
  - **A pasted link below 0.6** (or one that isn't on YouTube Music: `video_unavailable`) is never recorded as a decision, because a rebuild would turn a recorded `url` into `matched_user`. The item stays `review` with the reason, and the link's track is shown as candidate 1 on the next export.
  - **`reject:n`** adds the video id to state.json's `rejected` list. An undecided item is then classified again from its remaining candidates, without searching (an AUTO match whose candidate is rejected goes back to review or not found). Rejecting the candidate the owner had chosen before also removes that choice.
  - **One decision per row**; a blank decision leaves the item alone. Decisions are case-insensitive and may have spaces (`Cand: 2`). Rows for items already `superseded` or `adopted` are refused.
  - **Accepted spreadsheets:** a file saved by Numbers ("CSV UTF-8", no BOM) or Excel (with a BOM) both import. The header must hold the columns; any extra ones are ignored.
  - **Order of the export:** review items with the most likely match first, then not found, then AUTO (with `--include-auto`).

### Step 07b: The local review page (the owner's request at the checkpoint)

At the step 07 checkpoint the owner chose a basic UI for settling the review items by hand, before step 08. `CLAUDE.md` now allows this one tool in v0.1 ("Not in v0.1" names it as the exception; the Mac app stays v0.2), and `ENGINE_API.md` lists the command.

- `musicorg review serve [--port N] [--no-open]` (lock) opens the review page in the browser. Ctrl-C closes it.
- **Five lists:**
  - Real doubts: review items with any reason besides length, most likely match first.
  - Length only: the smallest differences first.
  - Not found.
  - Automatic: for spot checks.
  - Decided.
- **For each rip:** your file, playable in the page (with seeking); the reasons in plain words; and up to 3 candidates. Each candidate shows its artist, album, length (and the difference from yours), score, version, and "Explicit" or "Clean" when both are listed.
- **Decisions:**
  - "Use this"; "✗" (not this one, stays on the song); "None of these"; "Keep my copy", with optional name fixes; "Skip"; or "Use link" for a pasted link, which is fetched and scored.
  - Keys: ← → 1–3 x k s p.
  - Each click goes through `review.decide_one`, the same checks and effects as a row of `review import`: state.json first, then the index.
  - A new choice replaces the old one.
- `review_web.py` (Python's own `http.server`, nothing added) and `review_page.html` (plain HTML and JavaScript, nothing loaded from elsewhere). `review.decide_one` is the new one-decision entry point.
- **Safety:**
  - It listens on 127.0.0.1 only.
  - Every request needs the session's random key (in the printed address) and a 127.0.0.1/localhost Host header. A POST needs JSON and a same-origin Origin. So other web pages in the browser can't drive it (cross-site requests, DNS rebinding).
  - A rip is played by item id only, opened read-only; no path comes from the browser.
  - A content security policy allows only the page's own scripts and YouTube thumbnails.
- **Listening to a candidate** opens it in YouTube Music, in one browser tab the page reuses. YouTube's embedded player showed "This video is unavailable" in testing, even for a video that normally allows embedding, so the page doesn't use it.
- Tried in the browser pane on a scratch copy of the library's records (the owner's decisions untouched). Worked: listing, playing a rip, use, ✗, skip, keep, a pasted link, and the Decided list. That run added three things: ✗ stays on the song, "Clean" is shown beside an explicit version, and dropped connections go to the log instead of the terminal.
- 990 tests pass (4 skipped). New: the page's safety checks (key, host, origin, content type, 127.0.0.1 only, no outside scripts), the lists and their order, every decision (repeating one changes nothing), a pasted link (replayed), bad decisions with their messages, playing with ranges (206, 416, missing file, unknown item, a path in the address), and the command holding the lock.
- **What the owner's first 51 decisions taught the matcher** (all but one took candidate 1, and none rejected anything):
  - **Spelling tolerance.** Rip and candidate names count as the same despite case, accents, punctuation, spaces, "&"/"and"/"n", a leading "The" ("XX" / "The xx", "Beatles" / "The Beatles"), and a typo: 1 letter in names of 5–10 letters, 2 in longer ones ("Huslin" / "Hustlin", "Snoop Dog" / "Snoop Dogg"). Shorter names must match exactly ("Air" isn't "Aer"), and numbers and roman numerals must agree ("Interlude" isn't "Interlude I"). This is a deviation from step 06, whose prompt says "title normalises exactly equal". The version, official audio and the 2 s length check stay exact.
  - **A featured artist credited as the main one** is the same artist ("Bruno Mars – Uptown Funk" is Mark Ronson's track feat. Bruno Mars). So is a title-only name that starts or ends with the candidate's artist ("Mase-Feel So Good").
  - **Names the rules call the same score as exact.** Otherwise a tribute act ("Re Beatles", 0.938) outranked the real track ("Beatles" / The Beatles, 0.922).
  - Checked on the owner's data before building. With these rules, 30 of the 51 decisions would have been made automatically, all 30 agreeing with the owner (0 disagreements). On a copy of the index, `match --recheck` then moved 22 review items to AUTO (the xx, the Beatles, typos) and 38 from "real doubts" to "length only". The harness still has 0 false AUTO; one case moved deliberately (Mase-Feel So Good → AUTO, the right track).
  - **Confirmed artist names.** When a choice on the review page picks a track by an artist the file doesn't name (even allowing for spelling, and not featured), the page asks: "Is 'Biggie Smalls' the same artist as 'Notorious B.I.G.'?" A single choice can't tell an alias from a mislabelled file ("Eminem & Rihanna – Run This Town" is JAY-Z's), so nothing is learnt without that yes.
    - A yes goes to state.json `aliases` and re-checks that artist's undecided items from the candidates already found. Tried on a copy: 20 Biggie Smalls songs, 3 became AUTO and 10 moved from not found to review.
    - Later searches use the confirmed name.
    - "No, just this song" isn't asked again that session.
  - `musicorg match --recheck` classifies review and not-found items again from the candidates already found, with the current rules, aliases and rejections, without searching (about 6 s for 1,135 items).
  - New: `match.same_name`, `match.alias_offer`, `match.recheck`, `match.candidate_rows`, `review.confirm_alias`, `state.aliases`, and `/api/alias` on the page. 1,015 tests pass (4 skipped).

### Step 08: The fingerprint gate

- `fingerprint.py`: `fingerprint(path, length_s=0, index=None) -> RawFP` runs `fpcalc -raw -json`, and `compare(a, b) -> FingerprintResult` gives `ber`, `offset_s`, `overlap_ratio` and a verdict: `match`, `uncertain` or `different`. The verdicts are now in `ENGINE_API.md` → Enums. Whole-file fingerprints are cached in the index's `fingerprints` table by (path, size, mtime); `Index.cached_fingerprint` / `put_fingerprint` are new.
- Thresholds live in `config.json` under `"fingerprint"` (`config.FINGERPRINT_DEFAULTS`). They stay at the prompt's conservative values (`match` BER ≤ 0.15 with overlap ≥ 0.6, `uncertain` ≤ 0.25) until step 09b calibrates them.
- `scripts/calibrate_fp.py <pairs.csv>` (`a_path,b_path,same`) prints the BER distribution of each group, the verdicts under the current thresholds, any different pair that passes as a match (marked DANGER), the same pairs that would go to review, and suggested thresholds with a quarter of the gap as a margin on each side. A path may also be a saved `fpcalc -raw -json` file, so step 09b can reuse fingerprints the research already made instead of downloading the audio again.
- The known limit is in the module docstring: the clean and explicit edits of a song fingerprint as a `match`, and step 06's clean/explicit rule decides between them.
- 1,037 tests pass (4 skipped). New: the prompt's four comparisons on the step 02 audio, fpcalc missing, the cache (reused, refreshed when the file changes, never written through a read-only index, never used for partial fingerprints), a file that isn't audio, thresholds from `config.json`, the calibration script on a small synthetic pairs file and its refusals, and the shapes below, built from generated audio.
- **Deviations, from the song-identification research (29–30 Sep, about 1,000 comparisons on the owner's rips):**
  - **Whole-file fingerprints**, not the first 120 s. A radio edit and the album version share their first two minutes, so only the whole file tells them apart. `length_s` still limits it when asked.
  - **Offset voting as well as the ±15 s slide.** Offsets where many identical fingerprint values agree are tried too, so a music video's 30 s or 69 s intro still lines up. Voting is Chromaprint's usual trick and is cheap in plain Python.
  - **Coverage in 2 s windows, and a shape check.** The prompt's single average BER lets an extended mix pass as a `match`: the whole of the shorter file lines up, and the extra minute at the end isn't in the average. Each file's 2 s windows are now checked against the other. A `match` also needs at most 15 s of unmatched audio at either end of either file, and no unmatched stretch of 10 s or more in the middle. Otherwise the result is `uncertain` and the file goes to review, never `match`. Research basis: a rip's extra audio was at most 7 s at the start and 11 s at the end in 90% of true matches, and no true match had a 10 s gap in the middle. Both limits are in `config.json`.
  - **Partly the same is `uncertain`, not `different`.** A high average BER with at least half of either file found (a cut, an inserted skit, a remix) goes to review with `fingerprint_uncertain`, which says more than `fingerprint_mismatch`.
  - `FingerprintResult` also carries `a_coverage`, `b_coverage`, the extra seconds at each end, `middle_gap_s` and a plain-English `why`, for the review page and the log.
- **Checked against the research data** (read-only, outside the repo): the research's 1,036 saved comparisons with both fingerprints, replayed through `compare_items` with the default thresholds.
  - All 692 pairs the research found different came out `different`. **No different recording passed as a match.**
  - Of the 301 same pairs, 290 were `match` and 11 `uncertain`: review, the safe side. Among these, the AUTO and owner-decided items gave 43 `match` and 2 `uncertain`.
  - Rips with a long music-video intro or outro (19), and partial or related pairs (19), were `uncertain` or `different`.
  - One rip that ends a few seconds before the official track was a `match`. That's inside the 15 s allowance.
  - About 75 ms per comparison of whole songs.

### Step 09a: The download queue and the downloader

- `queue.py` and `.musicorg/queue.sqlite`: the `jobs` table with the prompt's columns, and `queue_meta` holding the owner's pause flag, the YouTube pause (until when, and why), the downloads of the last 24 hours, and the count of network failures in a row. All of it survives a restart. Under rule 3 the SQL lives in `index.py` (`QueueStore`, `open_queue`); `queue.py` holds the logic.
  - One job at a time. The pace comes from `config.json` → `throttle`: 8–25 s between downloads, 20–40 s for the first 20 of a session, at most 300 in any 24 hours. Jobs that don't download (adopts) skip the pace.
  - **Retries** wait 1 min, 5 min, 30 min, then 2 h. A retry due within 30 minutes is waited for; a later one ends the run ("waiting", with the time to come back).
  - **YouTube refusing us** ("confirm you're not a bot", HTTP 429), or 3 network-level failures in a row (403, timeouts, dropped connections), pauses the whole queue for 6 hours (`youtube_pause_hours`). The job goes back to the queue with its attempt not counted, and `queue run` exits with code 4 and the time it can resume.
  - **One video's problem stays that job's.** Age-restricted, private, removed, region-blocked or members-only → `needs_review` with `video_unavailable`, and the queue carries on.
  - On start, jobs a crash left `running` go back to `queued`, and their staging folders are discarded. A job's batch is closed when its last job ends. A job whose batch has already ended (e.g. undone) is `cancelled`.
  - `queue pause` / `resume` flip the flag without the lock; `queue run` checks it between jobs, and during the waits between downloads. `resume` doesn't lift a YouTube pause.
  - Ctrl-C during `queue run` stops after the current job; a second Ctrl-C stops at once, and that job is queued again next time.
  - Handlers per job kind (`queue.register`) come in step 09b. A handler downloads only through `JobContext.download()`, which keeps to the pace and the cap.
- `youtube.download_audio(video_id, dest_dir)`: format `"140"` only, `paths` home and temp both set to the job's staging folder, `outtmpl` `%(id)s.%(ext)s`, the `tools` ffmpeg and deno (`js_runtimes`), `cachedir` in the app's cache folder, no postprocessors, a logging adapter and a progress hook. Every option name was checked against yt-dlp 2026.08.19. It goes through the shared rate limiter, returns yt-dlp's info (the caller reads `format_id`), and turns yt-dlp's error messages into `YouTubeRefusedError`, `VideoUnavailableError`, `FormatUnavailableError` or `DownloadError` (with `network`).
- `fileops.stage_dir(batch, name)`: an empty folder `_Staging/<batch_id>/<name>/` for one job, anything left there before discarded first. The prompt says "from `fileops.stage_path`", but that returns a file name, and yt-dlp needs a folder of its own. Tested for success, leftovers, a link in the way and the lock.
- `doctor --update-ytdlp` records the `yt-dlp` and `yt-dlp-ejs` versions in `config.json` (`ytdlp_previous`), then runs `pip install -U "yt-dlp[default]"` with the engine's own Python. `--rollback-ytdlp` reinstalls those versions. Both refuse while the library is locked, and then hold the lock themselves while pip runs, so a `queue run` can't start half way through (`ENGINE_API.md` updated).
- `status` shows the queue's state and counts, and `undo` now cancels the batch's queued jobs first, then says how many it cancelled.
- 1,078 tests pass (5 skipped). New tests:
  - the pace, with a fake clock
  - the daily cap across a restart
  - "not a bot" pausing everything, across a restart, and `resume` not lifting it
  - 3 network failures pausing the queue, and a success resetting the count
  - an age-restricted video going to review while the queue continues
  - format 140 missing twice going to review, and only format 140 ever requested
  - retries up to failed
  - `queue pause` from a second process while `queue run` holds the lock
  - a real crash: a child process exits in the middle of a job, leaving a `.part` file; the next run queues the job again and clears the file
  - undo cancelling queued jobs
  - the downloader writing only inside its folder, with the options checked
  - 12 real yt-dlp error messages and what each becomes
  - update and rollback with pip stubbed
- **Acceptance** (2026-09-30, with the owner's go-ahead): the live check `test_live_download` downloads one official track into a scratch library's staging.
  - The first run failed with a `DownloadError`. Its message was lost when the next run reused the temporary folder.
  - The next two runs passed: `format_id` 140, AAC, 128 kbps, 199.5 s, 3.2 MB, and nothing outside `_Staging/<batch>/job-live/`.
  - So a first attempt can fail and a retry succeed, as in the research. The queue's retries cover that.
  - The downloaded files went to the Trash afterwards.
- **Deviations, from the song-identification research:**
  - **Format 140 missing gets one retry** before `needs_review`. Research downloads saw "Requested format is not available" 28 times, and 9 of those videos worked on a later try. The retry asks for format 140 again; there's never a fallback format (rule 6).
  - **An empty download is retried** like any other failure, rather than ending the job (research: 5 empty files).
  - **"Sign in to confirm your age" is one video, not a block.** Research matched on "sign in to confirm" alone and wrongly paused everything for 6 hours. Only "not a bot", 429 and too many requests pause the queue, and a test holds the two apart.
  - **After a YouTube pause the pace starts gently again.** Each `queue run` is a new session, so the quiet start applies. Research found that slowing down after a refusal, not only pausing, is what keeps a home connection working.
- Other deviations:
  - **Four retries.** The prompt lists four waits (1 min, 5 min, 30 min, 2 h) and says "after 4 attempts". Read as four retries, so the 2 h wait is used: a job ends `failed` after its 5th try.
  - **Daily cap reached:** `queue run` stops and says when the next download can start, rather than holding the lock for hours.

### Step 09b: Replace and adopt

- `pipeline.py`: `plan replace`, `plan adopt`, `plan show`, `apply`, the replace and adopt jobs (registered with the queue), undo, and calibration.
  - **Plans** are saved in `.musicorg/plans/` with each rip's preconditions (size, time, first megabyte, item state). A replace plan groups rips by videoId: one download serves every rip that matched it, and a video already in the library (`MUSICORG_SOURCE_ID`) isn't downloaded again. `--only` defaults to `all-eligible`; `--limit` counts videos. The summary gives downloads, time (from the throttle settings), the days the daily cap spreads them over, and disk space (length × 16 KB/s).
  - **`apply`** re-checks every precondition, refuses a plan applied before or one whose items another batch has queued (`PlanOutOfDateError`, new, exit code 1), opens a batch and queues the jobs.
  - **A replace job:**
    1. re-checks the rips (`file_changed` → review)
    2. downloads format 140
    3. checks it: format 140, AAC, at least 100 kbps, length within 2 s
    4. runs the fingerprint gate against each rip
    5. reads the album from YouTube Music (the track number by the step 06 rule)
    6. calls step 10's hook (`pipeline.EXTRAS`, empty for now)
    7. makes one verified tag write in staging
    8. commits to `naming.library_path`, writes the sidecars under the committed name, and links each passing rip in `state.json`
  - **An adopt job** copies the rip into staging (SHA-256 verified), tags the copy with provenance (`rip_copy`, `ONLY_COPY=1`, `ORIGIN_PATH`, a new `MUSICORG_ID`), and commits it. The metadata rule is the prompt's: parsed names only with confidence ≥ 0.8 or the owner's fixes (`MATCH=manual` then), else the rip's own tags. WebM, raw AAC and WAV become `unsupported_format`. Two rips that would get the same name are planned as ` (2)`.
  - **`undo`** (`pipeline.undo`, used by `musicorg undo`): after `fileops.undo` puts the files back, the batch's `superseded` and `adopted` rips return to the state the plan found them in, their `state.json` links go, and their `library_tracks` rows go.
  - **`--stage-only`** keeps each download in `_Staging/calibration/<batch_id>/` with a `.json` note of every comparison, and changes no state. The new `musicorg plan calibration` writes `Reports/calibration-pairs.csv` (`a_path,b_path,same,verdict,ber,why`, `same` left empty) for `scripts/calibrate_fp.py`.
- `fileops`:
  - `stage_copy()` copies an outside file into `_Staging/`, SHA-256 verified. The source is opened read-only.
  - `set_aside()` keeps a staged file in another `_Staging/` folder, never overwriting.
  - Neither is journaled: staging is scratch space, and the commit that follows is journaled. Undo explains a tag write done in staging ("taking the file back covers it") instead of calling it missing.
- `queue run` now cleans `_Staging/` of files older than 24 hours when it starts. Nothing called `clean_staging` before.
- `youtube.download_options` sets `updatetime: False` (already yt-dlp's default from Python), so a kept download ages from when it was downloaded.
- `index.py`: `library_tracks_from(source, source_id)`, `remove_library_tracks()`, and `QueueStore.jobs(plan_id=…)`. No schema change, so no rebuild is needed.
- 1,097 tests pass (5 skipped). New tests, with a stand-in downloader that "downloads" the step 02 melodies:
  - a full replace: path, every provenance tag, the hook called, the sidecar named after a ` (2)` commit, the rip byte-identical
  - a mismatch: back to review, nothing committed, the download kept, never planned or proposed again
  - two rips of one video: one download and one `MUSICORG_ID`; then a third rip linked with no download
  - a download of the wrong length
  - a rip changed after apply
  - plans applied twice or out of date
  - undo of a replace and of an adopt
  - `--stage-only` and the pairs CSV
  - `--only` and `--limit`
  - adopts: trusted, low-confidence, the owner's fixes, WebM, two of one name
  - the matcher respecting an uncertain verdict, and the review CSV's `fingerprint` column
  - `stage_copy` and `set_aside`
  - the commands end to end: `plan adopt`, `plan show`, `apply`, `queue run`, `undo`
- **Deviations:**
  - **The gate's results are kept in `state.json`** (`gate`, added to the contract's section 5). Without that, `match --recheck` could make an `uncertain` rip AUTO again, and the next plan would download the same video again. Now a `different` video is turned down for that rip like an owner's rejection (`state.turned_down`), an `uncertain` one can't go AUTO, and plans leave both out ("fingerprint … before"). The review CSV's `fingerprint` column shows the result, e.g. `uncertain (BER 0.20)`.
  - **Adopt copies into staging, then commits** (`stage_copy` + `commit`) instead of `copy_in`, which commits straight into `Music/`. That keeps the prompt's order (copy, tag, verified write, commit): a crash can't leave an untagged file in the library to be copied again as ` (2)`.
  - **Download checks use existing review reasons:** a delivered format other than 140, a codec other than AAC, or under 100 kbps → `format_140_unavailable`; a length off by more than 2 s → `duration_mismatch`. No new enum values.
  - **An unreadable rip is `uncertain`**, not an error: it goes to review rather than being replaced unchecked, or retried forever.
  - **A matched item without an album id** (a review choice made from a spreadsheet row) gets its album from `get_track()` before `get_album()`.
- **Acceptance: not run yet.** It downloads from YouTube and needs the owner's listening. Steps 1–7 of the prompt are for the owner's next session:
  - Calibrate: `plan replace --only auto --limit 25 --stage-only`, then `apply`, `queue run` and `plan calibration`.
  - Add the different-version pairs, then run `calibrate_fp.py`.
  - Run the first real batch of 25.
  - Check 5 files in Apple Music. There's no cover art until step 10.
  - Undo, then a new plan.

### Ideas from the Photonizer project (2026-09-30)

The owner asked for ideas from the Photonizer project that would make the app run smoothly. One review agent checked about 20 candidates against the engine's code. Two small ones were real gaps and are fixed. The rest are in the new `docs/KNOWN-ISSUES.md`, or were already covered, or aren't worth it (listed there).
- **Crash-loop guard (`queue.py`):**
  - A job's try is counted before it starts, but a job left `running` by a crash was put back at the front of the queue however many times it had crashed the engine. One bad job could block the queue on every restart.
  - Now a job interrupted on each of its 5 tries ends `failed`, saying so in plain words. Making a new plan tries it again.
- **Keep the computer awake (`tools.keep_awake`, used by `queue run`):**
  - macOS: `/usr/bin/caffeinate -i -w <pid>`, which ends by itself if the engine crashes.
  - Windows: `SetThreadExecutionState`.
  - The screen can still turn off. If it can't be done, the queue runs anyway. There's no new dependency.
  - Tests never start either: `conftest.py` stubs it, and `test_tools.py` tests it with both stubbed.
- Already covered, so not added: tests kept away from the real config and Trash, fake clocks, the Time Machine and iCloud warnings, and the handling of disconnected drives.
- Not worth it here:
  - fingerprint caching by content (the gate's results are already remembered)
  - one read per file and per-drive read queues (scans are incremental, and the reads are small)
  - security-scoped bookmarks (yt-dlp's self-updates mean this is never a Mac App Store app)
- 1,103 tests pass.

### Step 09b: the calibration run (2026-09-30)

- The owner ran `plan replace --only auto --limit 25 --stage-only`, then `apply` and `queue run`:
  - All 25 downloads finished in about 15 minutes.
  - One HTTP 403 was retried a minute later and succeeded.
  - `plan calibration` wrote the pairs file.
- **Verdicts:**
  - 24 were `match`, with BER from 0.011 to 0.110. The limit for a match is 0.15.
  - 1 was `uncertain`: fpcalc couldn't read the rip.
- **Fixed, `fingerprint.py`:** that rip (an MP3) has a cut-off last frame.
  - fpcalc read it to the end but exited with "Invalid data found", and the engine threw the fingerprint away.
  - Now, when fpcalc fails but printed a fingerprint covering at least 90% of the file (less the ~2.7 s every whole-file fingerprint stops short of the end), that fingerprint is used and the damage is logged. The comparison is as strict as ever.
  - Damage earlier in a file still fails. fpcalc stops at the damage, and a test shows it.
  - With this fix, the rip compares with its download as `match` at BER 0.038: 25 of 25.
- **Different-version pairs, from the research's saved fingerprints** (read-only, outside the repo):
  - 32 of the owner's remix rips (an "R" at the end of the file name means remix, the owner's convention), each against the original of the same song. No audio was downloaded again.
  - `calibrate_fp.py` on the 57 pairs (25 same, 32 different):
    - Same: all 25 `match`. BER from 0.011 to 0.110 (median 0.046); at most 2 s of extra audio at the start and 3 s at the end.
    - Different: all 32 `different`. BER from 0.347 to 0.495.
    - **No different pair came near a match.**
  - The script suggests match ≤ 0.169 and uncertain ≤ 0.287. **Kept at 0.15 and 0.25** (config.json unchanged): every same pair already passes with room to spare, and the stricter values are the safer ones.
- **First real batch** (acceptance 4–6):
  - `plan replace --only auto --limit 25`, `apply`, `queue run`: 25 `done`; 2 network hiccups were retried and worked; 0 failed, 0 to review.
  - All 25 files have title, artist, album, year, track number and total, and full provenance.
  - Checked in Kid3, not Apple Music: the owner's rips live in Apple Music's own media folder, so adding the new files there would list every song twice. Cover art arrives with step 10.
  - `undo` put the library back exactly: `Music/` empty, the 25 files in `_Replaced/`, `matched_auto` back to 735 (710 + 25), and no superseded links left.
  - The undo printout no longer lists the tag writes done in staging (still in `--json`).
- A new plan after the undo (the end of acceptance 6): 25 `done`, 0 failed, 0 to review. Two HTTP 403s were retried and worked.
  - All 25 files are complete and linked (25 superseded), and they stay in the library.
  - Downloads in the last 24 hours: 80 of 300.
- **Step 09b's acceptance passes.** Bigger batches come next, with the daily cap left on (acceptance 7).

### Step 09c: Keep your own audio (the owner's decision, 2026-09-30)

- **Why:** the owner already has about 1,800 songs and doesn't want them downloaded again. Downloading stays for people moving off streaming services, and for a song the owner picks.
  - Step 09b's real batch showed the owner is right for many songs. Of the 25 rips, about 10 came from CDs, at 320 kbps MP3 (one made with Exact Audio Copy) or iTunes AAC, as good as or better than YouTube's 128 kbps AAC.
  - The YouTube-converter rips (ffmpeg's "Lavf" encoder) were worse than the download, since each is a re-encode of it.
  - That batch was undone; its files are in `_Replaced/`.
- `plan adopt --matched` copies in `matched_auto` and `matched_user` rips, keeping their audio, with their match's official details. Nothing is downloaded. See `prompts/09c-keep-your-own-audio.md`.
  - Tags: title, artist, album artist, album, year, track number and total, and explicit.
  - A track number, total or disc that YouTube Music doesn't give is removed, because the rip's may belong to another CD. Other tags, like genre, stay.
  - Provenance: `SOURCE=rip_copy`, `SOURCE_ID` = the match's videoId, and `MATCH=auto_details` or `user_details` (new values in `ENGINE_API.md` → Enums and `tags.MATCHES`). No `ONLY_COPY`.
  - Left out, and counted in the summary: matches the fingerprint gate turned down, and WebM, raw AAC or WAV rips, which only a download would fix.
  - The next plan picks up songs matched or confirmed later.
- `youtube.get_album(…, cache=index)`: album answers are kept in the index for 30 days, so songs from one album ask once. Only the fields the engine uses are kept, plus thumbnails for step 10. Replace jobs use the cache too.
- The contract's format table, `MUSICORG_SOURCE_ID` and `MUSICORG_ONLY_COPY` describe the new kind of file.
- New tests:
  - the official details applied and the audio untouched
  - the rip's disc and track numbers removed when they don't belong
  - its genre kept
  - one album lookup shared by two songs
  - no download ever
  - undo back to `matched_auto` and `matched_user`
  - turned-down and WebM matches left out
- **Acceptance run on the owner's library** (2026-09-30): `plan adopt --matched` → `apply` → `queue run`.
  - 817 of 817 done (735 `auto_details`, 82 `user_details`), 0 failed, no downloads. Faster than the 55 min estimate, because songs share album lookups.
  - 352 artist folders; about 4.2 GB copied; every rip untouched.
  - 6 files have no track number and 2 no album or year, because YouTube Music couldn't place them. They're left empty rather than guessed.
  - 4 songs are in the library twice (` (2)`). The owner's rips had them twice, from different YouTube-converter sites, so both copies were adopted. Noted in `KNOWN-ISSUES.md`.
  - Artist names are as YouTube Music spells them, e.g. "JAŸ-Z". A "preferred artist names" setting is noted in `KNOWN-ISSUES.md`.

### Step 10: Lyrics and covers

- `lyrics.py`: LRCLIB first, then YouTube Music. The owner asked for every source that allows it; Genius and Musixmatch's own API need paid keys or forbid automatic copying.
  - **LRCLIB:** `/api/get` (album left out when unknown or `Unsorted`), then `/api/search`. A search result counts only within 2 s and with the same artist and title. At most one request a second, with a User-Agent naming the project. Checked against the research's 1,357 saved answers, since LRCLIB's docs page renders only in a browser.
  - **YouTube Music:** `youtube.get_lyrics`, via `get_watch_playlist()["lyrics"]` then `get_lyrics(browseId, timestamps=True)`. Checked live with ytmusicapi 1.12.3: timed lines with `start_time` in ms, from Musixmatch or LyricFind.
  - **Guards:**
    - version: a remix or live track whose LRCLIB title lacks that word gets plain lyrics only (`version_uncertain`)
    - timing (new): synced lyrics only when the file is within 2 s of the length they were timed for. The owner's own audio (09c) can have a video intro.
    - every LRC text is checked
  - Answers, "not found" included, are cached in the index for 30 days.
- `artwork.py`: the album's cover at 1200 px, or the owner's `art_url`.
  - Checked live: an album listed at 544 px comes at 1200 px, and asking for more than the original returns the original (1425 px), never an enlarged copy.
  - Square within 2% and at least 500 px, else kept anyway and logged. JPEG quality 90 at most 1200 px, made in memory; a JPEG already 1200 px or less is never re-encoded.
  - An album's cover is fetched once per run. Songs with no official match get nothing automatic.
- `youtube.py`:
  - `get_lyrics`, `fetch_image` (https only; a 404 is an error, not a slow-down), `page_thumbnail` (yt-dlp, no download), `sized_thumbnail`
  - `Album.thumbnails`, which the album cache already keeps
  - all through the shared limiter
- `pipeline.py`:
  - **New replaces and adopts get lyrics and a cover in the same verified tag write** (`EXTRAS`: `lyrics_extras`, `cover_extras`).
  - `musicorg lyrics [--missing]` and `musicorg artwork [--missing]` plan the same for songs already in the library, one job per song, and `apply` queues them.
  - `artwork --missing` also takes songs whose cover isn't square: a converter's 16:9 video frame.
  - Undo takes both back: the tags return to how they were, and the `.lrc` and `cover.jpg` go to `_Replaced/`.
- `review`: `art_url` is read from the spreadsheet and the review page, for only-copy rows, https only.
- **Deviations:**
  - **Lyrics and cover jobs aren't "network jobs" in the queue's sense.** They download no audio, so they don't wait the 8–25 s download pace or count toward the 300-a-day cap. LRCLIB's one-a-second pace and YouTube's shared limiter set their speed. The brief called them network jobs; taken literally, 817 songs would take hours and use up the day's downloads.
  - **Lyrics and cover jobs check the file's identity, not its bytes.** It must still be there with the same MUSICORG_ID. These jobs only add their own fields in a verified write, so a lyrics batch before an artwork one doesn't make the artwork plan stale.
  - **No new index columns** for "instrumental" or "version uncertain" (a schema change would force a rebuild, losing the review candidates). The 30-day answer cache stops repeat lookups, and each job's result line says what was found.
- **Tests never contain real lyrics or covers:** lyrics are copyrighted and the repo is public. The recordings keep LRCLIB's and YouTube Music's real shapes, with made-up lines. Covers are made in memory.
- Also fixed: `queue.run(kinds={})` fell back to every registered kind.
- **Acceptance run on the owner's library** (2026-09-30): `lyrics --missing` (807 songs; 10 already had lyrics) and `artwork --missing` (787 songs; 28 had a square cover already, 2 have no official album). Both applied, then one `queue run`: 1,594 jobs done, 0 failed, 0 to review; 2 network hiccups were retried and worked.
  - Lyrics:
    - **708 synced** (88%): 634 from LRCLIB and 74 from YouTube Music (Musixmatch or LyricFind), so the second source added 74 songs
    - 55 plain only, 19 of them because of the timing guard (the file 2–3 s off the length the lyrics were timed for)
    - 12 instrumental
    - 32 not found
    - The version guard didn't trigger.
  - Covers: 787 embedded and 505 `cover.jpg` files; 0 failed. Most are 1200 × 1200. 15 albums only offer 512 px. 30 official covers aren't square within 2% (e.g. 1145 × 1200); they're kept and logged.
  - Checks: every "synced" song has its `.lrc` next to it. The lyrics' tag writes (plain lyrics, in 763 songs) and the covers' (787) all passed the verified-write check, where the decoded audio must be unchanged.
- **Step 10's acceptance:** the counts above are recorded. What's left is the owner's check of a few `.lrc` files against playback, in a player that reads them.

### Step 11: The JSON-RPC server (`musicorg serve`)

- `rpc.py` implements every method, notification and error in `ENGINE_API.md` section 2.
  - **Transport:**
    - Newline-delimited JSON on stdin and stdout, in binary mode.
    - `protect_stdout()` duplicates descriptor 1 for the protocol, then points 1 at stderr, so a child process (ffmpeg, fpcalc, deno) or a stray print can't corrupt the stream.
    - Deviation: the brief's `os.fdopen(os.dup(1), 'wb')` is written as `os.write` on the duplicated descriptor (`ProtocolOut`). The write-rules test rightly flags any `fdopen` for writing outside fileops, and the protocol stream isn't a file on disk. The effect is the same, and CLAUDE.md's rule 3 needed no new exception.
    - One writer lock for every message.
  - **Lifecycle:**
    - `engine.hello` comes first.
    - `library.open` holds the lock for the engine's lifetime.
    - On stdin EOF (and SIGTERM on macOS), no new work is taken, the queue's job gets 10 s, and the lock is released, exit 0. A job still running after 10 s is queued again at the next start; the crash-loop guard caps that.
  - **Workers:**
    - The queue worker runs `queue.run` from `library.open`, and again after `plan.apply` or `queue.resume`.
    - One long operation at a time (`sources.scan`, `match.run`, a non-dry-run `journal.undo`) returns `{job_id}`. Its progress goes out at most 4 times a second, the last always, and it ends with `job.finished`. A second one gets -32007.
  - **Errors:** every engine exception maps to a code, and an unexpected one to -32603 with the log's path.
- `scripts/rpc_client.py` plays the app's part:
  - makes a scratch library with five made-up rips named after recorded matcher cases
  - runs hello, open, status, `sources.add`, a scan and `match.run` (limit 5) in replay mode, printing every notification
  - closes stdin and checks for exit code 0
  - It runs in the test suite too, so the Windows runner exercises it.
- `state.edit()` holds a lock, so a queue job and an app request never interleave their state.json edits.
- 19 new tests:
  - the handshake
  - every protocol error, and the engine errors' codes
  - every method's shape, on a real scratch library
  - notifications during a job, and throttled progress
  - the busy error
  - 1,000 notifications from four threads, every line whole
  - `musicorg serve` as a real process: a second engine refused with -32001, a clean exit on EOF and on SIGTERM, the lock released
  - a child process writing to descriptor 1 without breaking the stream
  - the no-print rule: only `cli.py` calls `print`
  - the API doc naming every method
- **Doc changes** (`ENGINE_API.md`, to match the implementation):
  - -32000 for a request that can't be done, with a plain-English reason. The doc had no code for ordinary user errors.
  - The defaults: `review.list` limit 50, at most 500; `journal.undo` a dry run unless `dry_run` is false; `search.ytmusic` limit 10.
  - `plan.create`'s kinds and options, including 09c's `matched` and step 10's `missing`.
  - When `queue.state` and `library.changed` are sent.
- `musicorg serve` replaced the last "not implemented yet" stub, and `NotImplementedYetError` is gone.

2026-10-08, about 1:05pm. **A phone can carry on a file that was cut off.** With films in the share, fetching one from the start after a dropped connection costs minutes. `GET /sync/v1/files/<id>` now answers `Range: bytes=<from>-` (or `<from>-<to>`) with 206 and only those bytes, for a file on disk and for a cover or lyrics kept inside a song's tags alike. A phone sends `If-Range` with the version it has the start of; if the file has another version now it's sent whole, so new bytes are never joined to old. A part that isn't in the file is 416; any other kind of `Range` gets the whole file. Every file answer carries its version as `ETag`. Format 1 still: a phone that never sends `Range` sees no difference. It was on the "Not in format 1" list and in CLAUDE.md's "not yet"; both are updated. Nothing in the app changed.

2026-10-08, about 1:25pm. **A movie that's already kept can be converted for phones and tablets.** Until now only a film converted as it was kept came out as one a phone plays; an MKV already in the Movies folder stayed out of the share. `media.convert` takes the path of a real file inside the Movies folder or the videos folder (not a link, nothing anywhere else) and, if `convert.plan` says it needs it, makes the copy the same way a kept film's is made: ffmpeg writes it in the films' cache folder, `fileops.keep_media` puts it **beside the film** as `<its name>.mp4` (a number after it if that's taken), and the cache copy is cleared. **The film itself is only read and stays where it is**: the engine never deletes outside the library, so the owner removes the original once the copy plays. One at a time; `media.converting` says how far along it is and how the last one ended, and `media.converted` is sent when it ends. New in `fileops`: `make_cached_folder` (the films' cache folder may not exist if no torrent was ever played). No contract change: this is the kept-media writer doing what section 1 already allows, from the app's cache into the folder the film is in. App: Convert for Phones and Tablets in a video file's right-click menu (Videos → Movies, and the downloaded videos under Videos → Channel), with "Converting… 42%" and how it ended beside the file's kind. Proven by tests that run ffmpeg for real on a small MKV; **not seen in the running app** (a right-click menu can't be opened from here).

2026-10-08, about 1:45pm. **A film being kept carries on when the app is reopened, and a keep can be stopped.** A keep ran only while the engine did: closing the app part-way meant finding the film and clicking Keep again. The app now remembers each keep that isn't finished (`PendingKeeps` in the Kit, kept in the app's own settings on this Mac, not in the library and not by the engine) and asks `torrent.keep` for each again when it opens; what had arrived is still in the cache if it's within the day, so it goes on from there. One is forgotten when its film is in the Movies folder, couldn't be put there, or is stopped. **The torrent promise says so now:** a torrent is joined only from the owner's click, and the click on Keep is the one that carries a film over a restart. Because a keep now outlives the app, it needs a way to end: `torrent.stop_keeping` (the torrent is left unless the film is playing; nothing in the Movies folder is touched; one already being written there is finished), and the Keep button reads Stop Keeping while a film is on its way. A carried-on keep that can't start (no network yet) says nothing and is tried at the next opening. Run against a real public-domain torrent in a scratch folder (keep, stop, keep again, stop): the first run showed a stopped keep staying joined ten minutes more, because a film that's only being kept is marked as playing too; the app now says whether the film is in its player (`playing`), and otherwise the torrent is left at once. The second keep went on from what the first had fetched. **Not seen in the app.**

2026-10-08, about 2:10pm. **How fast torrents send on what they've fetched can be limited.** The owner: a torrent offers what it has to others, and Settings should limit that: Max, 5, 3, 1, or None. `settings.set` takes `torrent_upload` (a new enum, **Torrent upload**: `max`, `5`, `3`, `1`, `none`), kept in `config.json`; `torrents.upload_settings` turns it into libtorrent's own settings: a rate in bytes a second over every torrent together, and for `none` no turn for any other computer (`unchoke_slots_limit` 0), so nothing is sent. It applies at once to films joined now, and a new session starts with it. `max`, the standard, is what happened before. The numbers are megabytes a second (the unit the app shows a film's speed in); the owner wrote "Mb", so megabits may have been meant: to be confirmed. App: a five-way picker under Settings → Downloads → Movies and Videos. Checked against libtorrent 2.1.1's setting names; **not measured on a real torrent** (that needs a film with others asking for it).

2026-10-08, about 2:20pm. **Settings asked for while the library is still being read opens when it's ready.** Found looking at the new setting: Settings chosen from the menu during "Reading your library…" did nothing, and then nothing opened it for the rest of that run (the menu, the gear, an Open Settings… button), because the page asked for was left waiting and asking for the same page again changed nothing. The main view now also looks at what's waiting when it first appears.

2026-10-08, about 3:00pm. **Each Finder is one page, with Playlists and Covers & Remixes; the sidebar can be customised; Anime Finder.** From the owner's second drawing of the day.

- **Music Finder** is the search it was, and with nothing searched for it's four tabs: What's New, Find (both were Music Finder → Explore), **Playlists** and **Covers & Remixes**. A tab chosen, or "Back to …", puts a search away.
- **Covers & Remixes** (`discover.remixes`): for the owner's songs, leaning to the ones played lately, the song search is asked for "<title> <artist> remix" and "<title> cover"; a result counts only if its title is the same song's and names a remix or a cover. Checked with one real search: a remix comes back as "Song (Somebody Remix)" and is read as one; same-named songs by others, and sped-up or slowed copies, are left out. Only official audio, as every pick: the remixes YouTube shows that are a listener's upload aren't offered, since they can't be downloaded the way the contract requires.
- **Playlists** (`discover.playlists`, `youtube.search_playlists`): **YouTube Music has no way to ask which playlists hold a song**, so the playlist search is asked for the artist and title of up to six of the owner's songs. What comes back is about them and usually has the song; that isn't checked. Opening one reads it on Import Playlists, which already plays, sifts and downloads a playlist. ytmusicapi's playlist results were checked with one real search (`title`, `author`, `browseId`, `thumbnails`; `itemCount` empty); the test's recording is made up in that shape rather than kept from the real answer, which named listeners.
- **Video Finder** with nothing searched for is Explore, which had a row of its own; emptying the box, or "Back to Explore", puts a search away.
- **The sidebar**: the two Explore rows are gone; **Anime Finder** is under Series Finder. It lists what add-ons give as type `anime`. None of the three starting add-ons does, so until the owner adds one (or says to build one in) the page says so and points at Settings → Add-ons.
- **The top bar**, beside the sidebar's button and before search: **Customise Sidebar** (a sheet of every row with a switch: Music's through `SidebarChoice` as before, the others through the new `SidebarRows`; every row outside Music also has Remove from Sidebar in its right-click menu) and the **Visualizer** (the page its sidebar row used to open). The three buttons are one toolbar item: as three, macOS folded search away for want of room.
- A saved "musicExplore" or "videoExplore" page opens the Finder it became.

2026-10-08, about 3:30pm. **Anime Kitsu is one of the app's own add-ons, so Anime Finder has lists.** At the owner's word ("build anime kitsu"). It gives lists (trending, top airing, most popular, highest rated and more, by genre) and details of anime, and nothing to play: the same standing as the film-details add-on. Checked against the live add-on and recorded (its manifest, one list, one series): its lists are type `anime`, what's in them is a `series` or `movie` with an id `kitsu:<n>`, and a series' details carry episodes by season like any other, so they open on the pages there already are. Three things came with it:

- **A list kept before gets it once.** The owner's list of add-ons was saved when there were three, so the new one would never have appeared. `addons.json` now also keeps which of the app's own have been given (`offered`); one this version brings is put at the end of the list, once; one the owner removed stays removed; one that can't be reached is tried again next time.
- **The engine names itself when it asks an add-on** (`User-Agent: musicorg`, as it does for torrents). Anime Kitsu answered 403 to a request under the HTTP library's own name.
- **Adults-only genres aren't offered** (`ADULT_GENRES`: five of that add-on's sixty genres). This is a family's app with children's profiles. It hides the choice in the genre list; it is not a filter on what a list holds, and a child's profile has no filter for films or anime yet (only for songs).

CLAUDE.md's add-on rule says four starting add-ons now.

2026-10-08, about 4:30pm. **Add-ons for adults only are fenced into a Finder of their own.** The owner asked for one, "subject to deletion if it doesn't work out", never in a child's profile, never on Home. No such add-on is built in or tested against (the tests use a made-up one); the owner adds one by its address, as any other.

- **What counts:** an add-on whose manifest says `behaviorHints.adult`, or one the owner marks in Settings → Add-ons (right-click → Mark as Adults Only; `addon.mark`). An Addon carries `adult`.
- **Where it shows:** every list of such an add-on, of whatever type, in the last Finder of the sidebar, and nowhere else. `MediaBrowser.catalogs(of:)`, which Home and every other Finder read their lists from, leaves those add-ons out. A title opened there has no favourite heart and isn't remembered as watched, so nothing of it reaches Home's rows. The row can be taken out in Customise Sidebar like any other.
- **A child's profile:** the engine is told it's a child's (`kids.set`) and from then that profile's list has no adults-only add-on in it: nothing can be asked of one, one can't be added, a mark can't be changed. The list of add-ons is one for the whole computer, so changes made in a child's profile (remove, reorder, put back) are made to the whole kept list and leave the unseen ones where they were. The app also hides the row and the page there, and reads the add-ons afresh when the profile changes (it used to keep the last profile's).
- An adults-only add-on keeps every genre it offers; the five taken off other add-ons' lists still are.
- **Not fenced:** if such an add-on also offers ways to play an ordinary film (by its `tt` id), they'd be listed on that film's page with the others. A film kept from it goes to the Movies folder like any kept film, and from there into Videos → Movies and, with that switch on, the share.

2026-10-08, about 5:30pm. **Music Finder → Playlists follows what's being listened to, and doesn't repeat itself.** The owner asked for a page that "would refresh with recently played and always be evolving to not show the same playlists over and over"; as first built it changed only with the day and the Different Playlists button. Now: the two songs played last are always among the songs playlists are looked for around (`discover.playlists`, `NEWEST_FIRST`); the app's word for the shuffle includes what was played last (`Listening.playedStamp`), and the tab asks again when that has changed since its page was found, so a song played through moves the page on the next time the tab is on screen; and the playlists shown lately (`PlaylistsSeen`, the last 120, kept by the app on this Mac) are left out of what's asked for, until there's nothing else, when they come round again. Each refresh is at most six searches, kept 30 days by their words, and only while the tab is open. Not watched over a listening session in the running app.

2026-10-08, about 5:50pm. **The adults-only fence covers details and ways to play.** Listed as not fenced when the Finder was built: an add-on for adults that also answered for an ordinary film's id would have had its ways to play listed on that film's page. `addon.details` and `addon.streams` now ask one side or the other (`addons.kept_to`): the page for adults says `adult: true` and is answered only by those add-ons; every other page never asks one. Still as before: a title kept from that Finder goes to the Movies folder like any kept film.

2026-10-08, about 6:15pm. **Kept series and anime have folders of their own, and the home share says which is which.** The owner asked for a phone player to have the app's own sections ("we need to have Movies, Series, Anime"). Until now nothing recorded what a kept file was: an episode was one more file in the Movies folder, and the share's list sent everything there as a `movie`. Asked how it should be recorded, the owner chose the folder a file is kept in (over a note beside the app's settings) and said yes to the contract change that goes with it.

- **Contract, section 1, changed with the owner's yes.** A series' episode is kept as `Series/<Show>/Season 1/<Show> S01E02 - <Episode Title>` inside the Movies folder, an anime's the same way under `Anime/`, and an anime that's a film as `Anime/<Title> (<Year>)`. A film stays loose in the Movies folder, as before. The folder is the only record of what a file is: it doesn't depend on the app's settings, a converted copy (which goes beside its film) is filed with it, and a file the owner puts in those folders themselves is filed the same way.
- **The rule is in `naming`:** `kept_place` (where a kept film or episode goes) and `kept_details` (what a file is, read back from its path). `torrent.keep` takes `kind` (a new enum, **Kept kind**), `show`, `season` and `episode`. `fileops.keep_media` didn't change: it already made a missing folder inside the Movies folder, and it still never overwrites.
- **Home sync, still format 1** (the new keys are extra ones): every entry of `movies` has `kind` (`movie`, `series`, `anime` or `video`), and an episode has `show` and, where its name or folder says them, `season` and `episode`. Its `title` is the episode's own when the file's name gives one. Of where a file is kept, the show's name is all that's sent. `sharing.kept_media` keeps every guard it had (real files inside the two folders, no link followed, hidden files and other programs' folders left alone) and still writes nothing; a film's id is the one it had.
- **The app:** Keep on an episode sends its show, season, episode and title. What's opened from Anime Finder is marked as anime (`MediaItem.asAnime`: the engine's item only says "series" or "movie"), and a favourite or what's been watched carries the mark, so it's still anime when it's opened from Home. No screen looks any different.
- **Only what's known is written or sent.** An episode with no title of its own is `<Show> S01E02`; one whose season isn't known is `<Show>/<Show> E02`; season 0 is the folder `Specials`. An anime's numbers are the add-on's own: Anime Kitsu lists each season as a show of its own, so "<Show> 2" is its own row with a season 1, and nothing is renumbered.
- **Films already kept stay movies** (the owner's choice). Nothing is guessed from a file's name, and the engine never moves or renames a kept file. An episode kept before today (loose, as `<Show> S01E02`) is filed as a series once the owner moves it into `Series/<Show>/` themselves. A kept file's id goes by where it is, so to a phone a moved file is a new one.
- **Windows:** a kept path is fitted into 259 characters. A show's name is cut by a rule that goes only by the Movies folder, so a show can't end up with two folders.
- **Downloads' rows for movies being kept** (added on main the same evening, joined with this when the two were merged) name an episode by its show and number, and say Series or Anime where a film's says Movie. A keep also still carries main's mark for the Finder for adults. What's kept from that Finder is filed by what it is, like anything else kept.
- **One gap:** an anime made a favourite, or watched, before today has no mark. Kept after being opened from Home it's filed as a series or a movie; opened from Anime Finder it's filed right.
- **Tried for real, with made-up files in a scratch folder:** episodes kept through the engine's own keep path (an MKV made into an MP4 on the way) landed in their shows' folders; the list fetched over HTTP on this computer named each one's kind, show, season and episode, and a fetched episode was the kept file byte for byte; an episode kept as an MKV wasn't listed, and a loose `<Show> S01E03` stayed a movie. The app's own Movies page lists them all, folders and all (it walks the folders inside the Movies folder).
- **Not tried:** a real episode from a torrent, and the app's Keep button on one. None of the app's own add-ons has a series or an anime to play, none that does is tested against (CLAUDE.md), and a torrent is only ever joined from the owner's click. What the button sends is covered by the Kit's test.

2026-10-08, about 6:20pm. **Movies being kept are listed on Downloads.** A keep showed only on its movie's own page, so one carried on from the last time the app was open was out of sight. Downloads now lists them above the songs and videos on their way, in the same kind of row: the movie's name, a bar for how much has arrived (then for the converting), the line its own page shows, and ✕ to stop it; one that has been kept, or couldn't be, stays until it's taken off the list. They count in the number on Downloads' row in the sidebar. A movie kept from the Finder for adults isn't listed there (`PendingKeeps.Keep.apart`): that page's things stay on that page. App only; the rows are the existing ones' layout, not a new screen. **Not seen with a real keep in the running app.**

2026-10-08, about 6:25pm. **The roadmap has a section for videos, movies and series.** It had none: the work began after it was written. A short one now says what's built, what waits on the owner, and what isn't built, and points at CLAUDE.md and this file for the rest. Docs only.

2026-10-08, about 6:40pm. **Pushed, and CI asked for again.** The day's commits went to GitHub at about 6:15pm, but no CI run started for them (the push printed "cannot lock ref" though the branch had moved: it looks to have been sent twice, and the run's trigger was lost; GitHub reported no outage). This entry is the commit that asks for the run. Docs only.

2026-10-08, about 7:30pm. **A found playlist opens where it was found, and downloads nothing.** The owner: clicking a playlist under Music Finder → Playlists "should show the playlist, offer to play all the songs in that playlist, and the typical queue download". It used to go to Import Playlists, whose page is for bringing a whole playlist across (it begins finding the songs for download at once, with Make the Playlist as its one button). Now the playlist opens in the tab: its name, who made it and how many songs; Play All; and each song in the row every found song has (play, Queue, Download, the artist's page). Back returns to the playlists. Import as a Playlist… is still there as a button for bringing the whole thing across. The playlist is read with the same `import.playlist` as before: no engine change. **Not seen in the running app** (the owner was using it).

2026-10-08, about 8:15pm. **Songs aren't doubled in a playlist without being asked, and a copied playlist uses the songs the other profile already has.** The owner had four songs in a playlist, added every song in Songs to it, and had those four twice.

- **Adding to a playlist** (the app): if the playlist has some of the songs already, it asks first: "4 of these 1886 songs are already in “Road Trip”", with Skip Them (only the ones not there go in), Add Again (all of them, as before) and Cancel. When every song is there already the choice is Add Again or Don't Add. A song picked twice in one go counts once. (`Playlist.sorting(adding:)` and `alreadyQuestion` in the Kit.)
- **Copy to Profile** (the engine's `share` plan): a song the other library had was recognised only by its own id or its YouTube id, so two people who had each put the same song in their own library ended up with it twice. It's now also recognised by title, version and first artist together, when exactly one song there answers to them: the playlist is given that library's own copy, and nothing is copied. A remix isn't taken for the original, a same-named song by someone else isn't taken for it, and if two songs there answer, it's copied as before, since it isn't clear which was meant. The note shown when the playlist arrives says how many were there already.

Not seen in the running app.

2026-10-08, about 8:30pm. **Remove Duplicates, in a playlist's right-click menu.** For the playlists doubled before the app asked: the item says how many there are ("Remove 4 Duplicates"), keeps each song once where it first comes, and says what it did. Only the list changes. It's greyed out when a playlist has none. App only (`Playlist.withoutDuplicates`); the engine's `playlist.set_tracks` does the saving, as for any change to a playlist.

2026-10-08, about 9:05pm. **One song the service won't hand over no longer pauses every download for six hours.** Found from the owner's evening: a song downloaded from the app was refused (HTTP 403) at 1:57pm, its retry a minute later was refused, and the first download of a `queue run` at 2:06pm was refused too; that was "3 downloads in a row", and everything waited until 8:06pm. When the pause ended the songs came down normally, with a stray 403 among them, as on 5 and 7 October. The count was of failures, and a job's retry was another failure, so one stubborn song could use up all three. **Changed with the owner's yes** (it's one of step 09a's limits): the queue now counts *different* downloads that have failed on the network since the last thing that went right (`network_failures_in_a_row` in queue.sqlite holds which, not how many). Three different ones in a row still pause the queue for six hours; one song refused again and again counts once, and goes on to its own retries and, in the end, `failed`. What YouTube says outright ("confirm you're not a bot", HTTP 429) pauses at once, as before. The message reads "3 different downloads in a row failed on the network". The cost: if YouTube really is refusing this computer, the pause begins a download or two later than it did.

2026-10-08, about 9:30pm. **No gap under the search bar when a search finds nothing.** The owner's picture: Downloads with a search that matched nothing showed its heading half-way down the window, under a wide empty space. The "no results" message kept its own small height, so the whole page was shorter than the window and was set in the middle of it. That message now fills the page (Downloads, the song lists, Albums), and every page is set at the top of its room, so a short page can't drift to the middle again whatever it holds.

2026-10-08, about 9:45pm. **Known issues lists what was built today and not yet seen working.** Ten things, each tested but not watched in the running app, in a section of their own in `docs/KNOWN-ISSUES.md`, with the questions still waiting on the owner. Also for the record: at 9:26pm YouTube answered a download with its "confirm you're not a bot" check and the queue paused for six hours, as it's meant to. What set it off isn't known; that day had 34 downloads, a library clean-up run, and many look-ups, the new tabs' among them. Docs only.


2026-10-08, about 11:15pm. **The app no longer gets slower the longer it's used, and a video is asked for once, not twice.** The owner: "It is extremely slow. Sometimes it takes several clicks to select anything. Searching takes a long time, to even be able to type anything", slow to come back from behind another window or from the Dock, slow in Settings, "it starts getting slow as you move toward media discovery". An audit, measured on the owner's library (1,888 songs) before anything was changed.

- **What it was.** Every page opened since the app started was kept inside the one window, the ones not showing moved far off to the side, so each came back exactly as it was left. Out of sight they were still part of the window: every click, every letter typed and every change of the window made macOS lay out all of them. A profile of the owner's copy after an hour's use: five clicks on the sidebar kept the app busy for 22 of 25 seconds, nearly all of it in SwiftUI's and AppKit's own layout, under 2% in the app's code. One click between two song lists cost about half a second in an app just opened, and many times that after an hour; one change to the search box, a second and a half and up. The Media Discovery pages (a grid of fifty cards, rows of posters) are the heaviest, which is why it got worse there.
- **Each page is now a view of its own** (`PageHost`, `PageStore`). The page showing is in the window; every other page waits in a window that's never put on the screen, exactly as it was left (scroll place, selection, sort, what was typed), where nothing lays it out, draws it or tells it the window changed. Putting it back is one step however much is on it. A page told it isn't showing stops working things out, so a search typed on one list isn't run on five. Taken out of every window instead (tried, and a little faster), a page counted as closed and asked the add-ons and the music service again each time it was shown: not acceptable, so they're parked.
- **Measured, same steps, same library**, with the new `MUSICORG_BENCH` (the app choosing the pages itself, so nothing else is in the timing), the old arrangement against the new:
  - A song list to another song list: 0.38 s, climbing to 0.55 s over six more pages opened (and to seconds over an hour). Now 0.30 to 0.45 s, the same with eleven pages open as with two.
  - Back to a page already opened: Home 0.44 s then, 0.13 s now; Music Finder 0.44 s then, 0.16 to 0.31 s now; Settings 0.12 s now.
  - A page for the first time: Music Finder 1.55 s then, 0.97 s now; Home 0.80 then, 0.47 now; Movie Finder 0.85 then, 0.48 now; Series Finder 0.96 then, 0.41 now.
  - The window hidden: 0.92 s then, 0.41 s now. Shown again: 0.87 then, 0.40 now. Put in the Dock: 1.28 then, 0.78 now, and the same again to bring it back (1.28 then, 0.74 now). These are with a song list showing, in an app just opened: a song table's three hundred cells are each told about the window, which is most of what's left.
  - A change to the library search: 1.44 s then, 0.78 s now.
  - A letter typed in Music Finder's search box: 0.01 s (it was never slow by itself: it was every page behind it being laid out).
  - Clicks made through the screen-control tools read 0.1 to 0.25 s higher than these, old and new alike: the tools ask the app about its window before each one.
- **Typing in the library search** shows each letter at once; the lists are searched when the typing has paused for a quarter of a second (or at Return), not at every letter.
- **A song list shown again** doesn't hand its table the same rows a second time.
- **An album** is opened by the window when it's clicked on the Albums page (`AppModel.openedAlbum`): a page that's a view of its own can't put another page over itself.
- **`MUSICORG_BENCH`** (a developer's check, like `MUSICORG_STALLS`): the app takes a list of steps by itself (pages, a search, hide and show) and writes how long it couldn't answer after each. `MUSICORG_PAGES=stacked` runs the old arrangement, to measure against.
- **One look-up for a video** (engine, `youtube._looked_up`; `fresh` on `youtube.stream` and `youtube.video`). A video played as itself (from a channel, Video Finder, a trailer) was asked about twice, once for its sound and once for its picture, one request after the other behind the rate limiter: the picture waited for both, five to ten seconds each. A video YouTube was asked about in the last five minutes is now answered from that, and a look-up already under way is waited for instead of made again; the app says `fresh` when an address has stopped working. Fewer requests reach YouTube, never more. Not timed against YouTube: it had this Mac paused that evening, so nothing was asked of it.

- **A song's "added" day is worked out once**, not at every showing of its row: reading the time afresh each time was a fifth of a second in every eight showings of a song list.

What's still slow, and why, is in `docs/KNOWN-ISSUES.md` ("The speed audit"): the song table itself.

2026-10-09, about 1:45am. **The song lists have a new table, made with AppKit's own.** The owner's yes to the mend the speed audit named ("rebuild the song table"). SwiftUI's `Table` did work for every song in a list, not only the ones on screen, and each of its cells was a small SwiftUI view of its own, some three hundred and fifty to a screen, every one of them told about each change of the window.

- **`SongTable`** (the app, `SongTable.swift`): an `NSTableView` that makes only the rows on screen and uses them again as the list scrolls. `SongList` still owns the list (which songs, their order, the selection, the sort); the table shows it. Made to look and work as the other did:
  - the same columns at the same widths, the title taking what the others leave; a click on a heading sorts, and a second turns it round;
  - View → Columns chooses the columns as before (the same saved choice), and so does a right-click on the headings; a column dragged to another place stays there for every list (`songColumnOrder`), the heart always first;
  - the same right-click menu on a song (SwiftUI's own description of it, shown through `NSHostingMenu`; before macOS 14.4, which can't do that, the menu is Play alone), a double click or Return to play, the heart to click, the cover, the badges, and the speaker on the song that's playing;
  - a download dragged onto the sidebar carries its id, as before.
- **Checked against the old table in pictures** of the same list at the same window size, in both looks (an unseen copy of the app on a made-up library of 1,675 songs): of three million dots, all but 361 are the same to the eye; those are two badges half a point to the left. Checked working there too: sorting, selecting several, a column switched on from the headings, the right-click menu's items for one song and for two, the heart, a search, and the selection coming back when the search is cleared.
- **Measured on the owner's library** (1,888 songs) in the window in front, `MUSICORG_BENCH`, old table then new: one song list to another, 0.40 s then 0.16 s; a jump to a fresh screenful, 0.22 to 0.33 s then 0.06 to 0.12 s; a search, 0.69 s then 0.38 s; the search cleared, 0.95 s then 0.29 s; the window hidden, 0.40 s then 0.16 s, and shown again, 0.43 s then 0.21 s. Putting the window in the Dock is as it was (about 0.8 s): that isn't the table. (In the unseen copy on the made-up library, a list opened for the first time in 0.22 s where the old table took 0.72 s.)
- **What made a screenful of new rows dear at first, and was mended the same night** (a profile of the new table: 0.17 to 0.36 s a screenful, most of it drawing): each cover was unpacked from its file on the main thread the first time it was drawn (they're unpacked where they're read now, off it: `Covers`, which helps every page that shows covers); each cell was drawn into a picture of its own (a row's cells are drawn into the row's one picture now); every badge kept a tip for the pointer whether it showed or not; and sizes that never change were measured at every layout.
- **Two small differences, said plainly.** A right-click on a song that isn't selected selects it (SwiftUI's table left the selection alone and drew a ring round the one clicked). Typing a song's first letters goes to it, which the old table didn't do.
- **View → Old Song Table** in the menu bar puts SwiftUI's table back, to look at beside the new one; it's off as standard. It's the one thing added to what the owner sees, and it's in the menu bar, not on a page.
- **`MUSICORG_BENCH`** learned to work the table as clicks would (`sort=`, `select=`, `column=`, `menu=`, `heart=`, `scroll=`, `drag=`), and `MUSICORG_SNAPSHOT_QUIET=1` runs the unseen copy without taking pictures.
- **Seen in the app itself** once the owner said it could be restarted: the Songs list with the owner's own columns, a row selected, a double click playing the song, and that row's speaker and heavier title, changing when it's paused. Not seen: a drag onto the sidebar, the menu opened by hand, a column dragged to a new place.

2026-10-09, about 2:15am. **The crash the owner had at 1:52am was the old song table, and a page no longer shows through another just after the app opens.**

- **The crash** ("quit unexpectedly", while the app was still the build from before the new table). The report: macOS's table was having its row height set by SwiftUI while its count of rows was out of date, asked SwiftUI about a row that was no longer there, and the app stopped on an array read past its end. The same crash, by the same path, is in three reports from 5 October. It belongs to SwiftUI's `Table` with a row height held against its will (`FixedRows`, which the old song table needed): SwiftUI puts its own height back at an update, and when the list has just got shorter in that same update, macOS lays the table out with the old count. The new table has neither part: it tells macOS about its rows itself, list first. It can still happen with View → Old Song Table switched on.
- **A second "quit unexpectedly" at 1:36am was mine**: the unseen test copy, when a test step sorted SwiftUI's table in a way it doesn't allow. The owner's app and library weren't involved. The step now leaves the old table alone.
- **A page being made ready showed through the page on screen** for the first twenty seconds after the app opened, in the Warm Look (where a page has no background of its own): the lists built ahead (`warmUp`) were put under the page showing. That came in with the pages' change of 8 October, and wasn't seen then because the app was looked at after it had settled. A click on an empty part of the page above could have landed on the one beneath. They're built in a part of the window that's never seen or clicked now (`PageStore.backstage`).

2026-10-09, about 2:40am. **The old song table is gone, the app no longer builds lists ahead when it opens, and a cover no longer looks on the disk from the main thread.** The owner: "remove old table and proceed", then "move onto the next 2 fixes… fixing what is needed".

- **SwiftUI's song table is taken out**, with View → Old Song Table, the helper that held its row height (`FixedRows`) and the sums that worked out its title's width. With it goes the crash of 5 and 9 October. View → Columns and the saved choice of columns are as they were.
- **The lists aren't built ahead after launch any more** (`warmUp`, and the corner of the window they were built in). Measured on the owner's library: built ahead, the app was busy for 3.8 s of its first half minute, in stalls of up to 0.66 s, just when the first clicks are made; without, 0.7 to 1.0 s. The price is the first opening of a page: Songs and Recently Added 0.4 to 0.6 s once (0.15 s after that), Artists 0.3 to 0.4 s, Downloads 0.35 s. When a list took over a second to build, building ahead was worth it; now it isn't.
- **`Covers.load` named its files as files.** It built each cover's address with a call that, not told whether it's a file or a folder, looks on the disk to find out, on the main thread, twice for every cover not yet in memory: seventy looks for a screenful of songs, 0.4 s of a profile of six searches. It's told now, and nothing is looked up. (The song's own address in the player was built the same way: also told.)
- **A search of the library**, the bar already open, a letter at a time on the owner's library: 0.14 to 0.31 s a change (it was 0.38 to 0.51 s with the new table before this, and 0.69 s with the old one), and typing is never held up by it. A fresh screenful scrolled to: 0.07 to 0.15 s.
- **Putting the window in the Dock and bringing it back (0.6 to 0.75 s) is macOS's own animation**, not the app: a profile shows the main thread inside AppKit's minimise and restore for that long, as it is for any app, and the app's own work in five such moves adding up to 0.7 s. Nothing to mend.
- **The old page arrangement kept for measuring against** (`MUSICORG_PAGES`) is taken out too: its numbers are in the entry of 8 October. `MUSICORG_BENCH` now writes a `launch` line first: how long the app was busy from its start to its first step.
- **The app opened on an empty page for a few minutes of that night** (a build of about 2:36am, mine): SwiftUI sometimes makes the pages' room afresh before it takes the old one apart, and the taking apart put away the page that had already moved to the new room. Until then the lists built ahead had covered for it, by showing the page again a second later; with those gone, the page stayed away until another was chosen. Seen in the first look at the app after the change, and mended: only the pages still in the old room are put away.
- GitHub's checks on the push of 2:17am: everything that ran passed (the secret check, the engine on Windows and the Intel Mac, the app on the Intel Mac); the two jobs on GitHub's other Mac were cancelled for want of a machine, as on 8 October, and were asked for again.

2026-10-09, about 1:20pm. **The heart beside each song is a plain picture, not one of macOS's buttons.** The owner: "next step". The next thing on the speed audit's list was the first opening of a long list (0.4 to 0.6 s).

- **The list's own idea was tried first, and bought nothing.** It was to make a row's small badges only when a song has one. With that, and the cover's placeholder note drawn without a view of its own, a row has six views fewer of twenty-eight. The old build and the new, run in turn on the made-up library, six times each: no difference that could be told from the noise (Songs first opened in 0.39 s and 0.41 s, the middle of each six). Put back as it was.
- **A profile of the opening showed where a tenth of it went:** every row's heart was an `NSButton`, and a button works out where its picture goes when it's laid out (176 of some 1,550 samples in two first openings; making all the cells, badges and all, was 135). The heart is an image view that answers the click itself now (`HeartMark`): pressed until the mouse comes up, counted if it comes up over the heart, on the first click in a window that isn't in front, as a button's is. What reads the screen out is still told it's a button. A right-click on it is the table's, for the row's menu.
- **It draws the same dots.** A button's heart and an image view's, each drawn alone in sixteen states (favourite or not, able to be changed or not, light and dark, on two backgrounds): not a byte between them. And in the list, the unseen copy pictured before and after in both looks (the list, a heart clicked on, two rows selected, the heart clicked off, scrolled): every picture after is some picture before, dot for dot.
- **Timed**, old build and new in turn on the made-up library (1,770 songs, the unseen copy; the three pairs run while the Mac was calm): Songs first opened 0.25 to 0.27 s, then 0.23 s; Recently Added 0.22 to 0.24 s, then 0.19 to 0.22 s; Songs come back to 0.09 to 0.10 s, then 0.07 to 0.08 s. A screenful scrolled to is no different (0.02 to 0.04 s both). Three more pairs were run with the Mac busy with other work and are too rough to read. Not timed again in the owner's own window, for the same reason.
- **`MUSICORG_BENCH`'s `heart=` step is a real click now:** the mouse pressed and let go over the heart, through the window (it used to press the button from inside). So the pictures above also show that a click gets to the heart and doesn't select the row.
- **Not in the owner's app yet.** They were listening to music when it was ready, so the app wasn't restarted: `scripts/build_app.sh --open` puts it in. Not seen there, then: a heart clicked by hand in the owner's own list, and the dimmed heart of a song that can't be a favourite (drawn alone, it matched a button's).

2026-10-09, about 1:55pm. **The heart's build is in the owner's app, and two more of the table's ways were seen there.** The owner had closed the app; it was built from the pushed code (`scripts/build_app.sh`) and opened behind their other windows.

- **Seen in the owner's app:** the lists as before; a heart switched on and straight off again (pressed the way a screen reader presses a button; the row wasn't selected); the Year column dragged in front of Album and back, the rows following and the order remembered each time (`songColumnOrder`).
- **Still not seen:** a download dragged from a list onto the sidebar, and the right-click menu opened by hand. The tools that work the app behind the owner's windows can't carry a drag from the list to the sidebar (nothing moved, from a song list or from the Downloads page's own list, and nothing was changed), and aren't let open a right-click menu. `KNOWN-ISSUES.md` has it.
- The download queue wasn't touched: eighteen songs still waiting for 3:44pm.

2026-10-09, about 2:50pm. **A click on a sidebar row counts even when it's the click that brings the app forward, and a ✕ no longer does.** The owner chose it ("1": the harmless things, not ✕ or Remove) from what the entry before this one got wrong.

- **What was wrong.** That entry's notes said a button on a page leaves the click that brings the app forward. Asked properly (of the spot clicked, with the press itself in hand, not with nothing), a button of any kind takes that click on this macOS, and so does a row of tabs. What leaves it is a row of SwiftUI's own list, the sidebar's among them, and a line that's picked by a click or played by a double-click. So with the app behind another, a click on a sidebar row only brought the window forward: the likeliest cause of "sometimes it takes several clicks".
- **`takesFirstClick()`** says it of a view (macOS 15's `allowsWindowActivationEvents`; before that nothing changes). Given to: every sidebar row, which now takes the click itself across its whole width and opens its page (the list picks the row as well when the app is in front); a line of the Downloads page; a video in a channel's or a search's list; a video file under Movies; a song on an artist's page; a search result; a found song in an import. Told `false`: the ✕ on a waiting download, the ✕ on a film being kept, and Stop Keeping. `KNOWN-ISSUES.md` lists what was left as macOS has it, and why.
- **Checked in the unseen copy**, which is never the app in front, so a press sent into it meets macOS's own rule. `MUSICORG_BENCH` learned `first=<x>x<y>` (what the spot would answer), `click=<x>x<y>` (a press and a let-go there) and `state`. Before the change: a sidebar row clicked, and the page stayed; a Downloads line clicked, and it wasn't picked. After: Favourites, Artists and Downloads each opened at one click, the line was picked, the Settings gear (a plain button, untouched) opened Settings as it did before, and the page beside the Downloads lines (a click that's meant to stay as it was) still left it. The sidebar and the Downloads page look the same, dot for dot, in both looks.
- **Not proved:** a real click by hand on the app behind another window (nothing here can make one); the ✕'s new answer in the app itself (the made-up library has nothing waiting: it was shown on a button of the same kind, apart); a song list's rows, which a made-up press can't work at all.
- **In the owner's app** (closed by them; built from this code and opened behind their windows): the sidebar's rows open their pages, by the name and by the empty part of the row. The queue wasn't touched.
- **Two things of mine went wrong on the way.** Small test programs run from the shell came to the front without showing anything, three or four times for a few seconds, and one that hung held the keyboard from about 2:03pm until it was stopped at 2:11pm: typing in another app would have gone nowhere until a window was clicked. The later tests ask without running as an app, or use the unseen copy, which stays behind. And one run opened Music Finder in the unseen copy for a few seconds, which asks the music service for What's New: two or three look-ups from this Mac while its downloads are resting.

2026-10-09, about 3:25pm. **Settings keeps the sections that have been opened.** The owner: "next step"; "slow to switch options in Settings" was on the audit's list and had only been looked at, never timed.

- **Timed first** (`MUSICORG_BENCH` learned `settings=<section>` and `flip=<setting>`; the unseen copy, three runs that agree). Switching one option over: 0.02 to 0.03 s, nothing to mend. Choosing a section: Play Options 0.25 to 0.27 s and Downloads 0.26 to 0.29 s **every time**, Profile 0.17 to 0.22 s, Add-ons 0.10 to 0.15 s, Lyrics and Sync 0.07 s. A profile of ten such changes: six tenths is SwiftUI making the section's switches and menus afresh, a third is macOS laying them out; none of it the app's own code. A section was made from nothing at every visit.
- **Each section is a view of its own now, kept once it's been opened**, by the same `PageHost` that keeps the app's pages (it and `PageStore` take any kind of page now, not only a sidebar row's). Coming back to a section: Play Options 0.06 to 0.08 s, Downloads 0.08 s, Profile 0.04 s, Add-ons 0.03 s, Lyrics 0.04 to 0.05 s, Sync 0.03 to 0.04 s. The first opening of each is as it was (0.21 to 0.26 s for the two long ones). A section also stays as it was left: scrolled to the same place, the same account open.
- A section come back to asks again what it asked each time it appeared (Sync: the paired devices; Downloads: the folders).
- **It looks the same:** every section pictured before and after in both looks, dot for dot. In the owner's app (closed by them; built from this code and opened behind their windows on Recently Added, so that nothing was looked up): Play Options, Downloads, Sync and Play Options again all as they were. Left on Add-ons, the section they'd had.
- Not timed in the owner's own window: the figures are the unseen copy's, which reads a little low for SwiftUI's work.

2026-10-09, about 7:45pm. **A song or video about to be played is looked up ahead of the line.** The owner's question from the speed audit ("is there any way to increase the speed that it finds and loads a video?"), and their word to carry on without asking.

- Every request to YouTube waits its turn at one rate limiter, a request every second and a half. The turns went to whoever asked first, so a click to play waited behind any batch already asking: What's New is some sixteen look-ups, over twenty seconds of turns. `RateLimiter.wait` and `call` take `first`: a request someone is waiting on takes the next turn, after the one under way. `youtube.stream` and `youtube.video` (the look-ups for playing) say so; the look-up that times a video's lyrics afterwards doesn't.
- **Nothing reaches YouTube sooner or more often:** the gap between requests is the same for all, only the order changes (rule 8 is as it was: one gate, one pace).
- Tests: a request marked `first` goes after the one under way and before the two in line; it waits out the same gap; `stream` and `video` ask that way and `sources` doesn't. Not tried against YouTube: this Mac's look-ups are being kept few while its downloads rest.
- The downloads didn't start again at 3:44pm: the app had been closed at 3:40pm. Eighteen are still waiting, for the next time it's opened.

2026-10-09, about 7:50pm. **A search typed, and an artist's or a channel's page opened, go ahead of the line too.** The same right as a click to play, for the other things someone is looking at the screen waiting for: opening Music Finder starts What's New's batch of look-ups, and a search typed straight after waited behind all of it.

- `youtube.waited_on()` marks the thread that's answering such a call, and every request that thread makes takes the rate limiter's next turn. The engine's call handler puts it round a short list (`rpc.WAITED_ON`: the song search, the video and channel searches, a channel's videos, the artist search and an artist's page, songs and album). Batches aren't on it: suggestions, playlists found, an import's songs.
- The pace is unchanged here as well: the same gap between requests, in another order.
- Tests: the mark holds for its own thread only and comes off afterwards; a marked request goes after the one under way and before the batch in line; the song search is answered under the mark, and no batch call is on the list.

2026-10-09, about 8:30pm. **The app reads the engine's long answers in a tenth of the time, and the pause between downloads holds when the app is reopened.** Carrying on down the speed list without asking, at the owner's word; the second of these was found by a mistake of mine.

- **Opening the app, timed stage by stage** (`MUSICORG_BENCH` now writes `ready`, how long after macOS started the app its library was showing, and a line for each stage of the opening). The engine answers its list of every song in a fifth of a second; the app took a second more to have it. Cause: the app's reader looked through everything that had arrived so far for the end of the answer each time another piece came, and a megabyte comes in dozens of pieces (`RPCConnection.readLoop`). It looks through only the new piece now (`LineBuffer`, tested: lines come out whole however they arrive, and four megabytes in four thousand pieces are read at once).
  - On the made-up library, the unseen copy, old build and new in turn: from the library opened to its songs listed, 0.97 to 1.22 s then 0.27 to 0.40 s; from the app's start to its library showing, 2.9 to 3.2 s then 2.3 to 2.7 s. It's the same gain at every reload of the library (after each download) and for any long answer.
  - In the owner's own app, opened behind their windows: one clean reading each, 4.1 s for the old build and 3.3 s for the new. (The other readings were spoiled: see below.)
  - **Tried and put back:** starting the engine as the app starts, not when its window appears. No gain: what follows waits for the window to be built either way.
- **The pause between downloads was forgotten at every start of the engine**: the first download of a run went at once, whenever the last one had been. Timing the app's opening, I opened and closed the owner's app four times in a minute, and each of the first three fetched a song: three in 24 seconds, against a pace of one every minute or two that the owner had set that morning because the service was refusing this Mac. (The service let all three through, and nothing has been refused since; the fourth opening found the library still held by the third's engine and showed its error until it was closed.) Now a run that has just started counts the pause from this computer's last download, in whichever library: reopened five seconds after a download, it waits out the rest; reopened an hour after, it doesn't wait. Tested both ways.
- The eighteen songs that were waiting are fifteen now.

2026-10-09, about 9:10pm. **The owner's copy of yt-dlp is a nightly build now, and the queue is empty: all eighteen songs that were waiting came down that evening.** Not a change to this repository's code: a difference between the installed library and what these docs assume, noted here as `CLAUDE.md` asks.

- **What was seen.** At the pace the owner set that morning (a song every one to two minutes), with yt-dlp 2026.8.19 (the newest release, of 19 August): downloaded, downloaded, HTTP 403, HTTP 403, downloaded. So the refusals weren't this Mac being shut out: one song is refused and the next let through. The queue reads three refusals in a row as the service objecting, and rests for six hours; that had happened three times since the evening before.
- **What was done.** yt-dlp's own nightly builds are on PyPI as pre-releases, and the newest was five weeks on from the release (2026.9.27.232945.dev0). Installed in the project's `.venv` with `pip install --pre -U "yt-dlp[default]==2026.9.27.232945.dev0"`, the app closed first. The engine's tests pass against it (2,128). Then, at the same pace: six downloads, six through, 80 to 115 seconds apart.
- **To go back:** `.venv/bin/pip install "yt-dlp[default]==2026.8.19"`, with the app closed.
- **How it ended.** With the nightly: twelve songs down in fourteen tries, the two refused being let through when the queue tried them again half an hour on. With the release, earlier that evening: six in eight. So a refusal is of one try, not of a song and not of this Mac, and a later try gets it; whether the nightly is refused less often, these few can't say. No rest was called: there were never three refusals in a row. **What still isn't right:** three refusals in a row read as the service objecting and stop everything for six hours, though each would likely have come through on its next try. That rule is the owner's protection, and hasn't been touched. `pyproject.toml` still asks for plain `yt-dlp[default]`, so GitHub's checks and a fresh install get the release, not this build.

2026-10-10, about 3:20am. A refused download no longer stops everything for six hours at the third: the owner's rule, in their words: "if a song is refused, leave that song alone for 15 minutes and try it again. Move onto another song 1 minute after refusal, if that one is also refused, leave any searches for 30 minutes. Try the 3rd song in a row, if refused wait the 6 hours."

- **The rule, as built** (`queue`): a download refused (HTTP 403) or dropped by the network is tried again 15 minutes later, each time it's refused, up to the five tries any download gets. The queue goes on to a different one a minute after the refusal. If that's refused too (two different downloads in a row, nothing having arrived between them), the whole queue rests for 30 minutes. After the rest a third is tried, one not refused yet if there is one (`QueueStore.next_ready`'s `last`), and only if that's refused as well does the queue pause for six hours. A download that arrives starts the count again.
- **Before:** the refused song was tried again after 1, 5 and 30 minutes and 2 hours, the next song went at the usual pace, and the third different refusal in a row paused everything for six hours with no rest first. On 9 October that had stopped the queue three times, though refusals turned out to be of one try: the same song arrives at the next.
- **Read as:** "leave any searches" is taken to be the queue's own downloads, which is what the six-hour pause stops too. Searching and playing in the app carry on through a rest, as they do through a pause. To be confirmed with the owner.
- **Not changed:** one song refused again and again still counts once (the owner's yes of 8 October), so two songs with no third to try are tried again as their waits end and never rest or pause the queue by themselves. The service saying outright that it's refusing this computer ("confirm you're not a bot", HTTP 429) still pauses for six hours at once. The other retries (1, 5 and 30 minutes, 2 hours) are as they were. The rest is told to the app as the pause is (`paused_by_youtube`, with the time it ends), and `serve` starts the queue again at that time by itself.
- The count of refusals in `queue.sqlite` now keeps each download's job beside it; one kept the old way is still read.

2026-10-10, about 4:10am. The library's songs are sorted five times quicker, at the app's opening and after every download.

- **What was slow.** To sort a name without regard to capitals, accents or a leading "The", the app makes a folded form of it, and that's slow to make. Every comparison of every sort made both its names' forms afresh: some hundreds of thousands of times for 2,000 songs, and all of it twice (the whole library, and the library without the downloads kept apart).
- **Now** each name's form is made once (`Library`, and `sorted(keyed:by:)` in the Kit), then sorted by. The order is the same, and a test holds it to what comparing the names themselves gives, on names chosen to trip it (accents, capitals, "The", the same title by two artists).
- **Measured** in the unseen copy on the made-up library of 2,000 songs, old and new in turn, three times each: from the songs listed to the songs sorted, 0.31 to 0.32 s before and 0.06 to 0.07 s after; the library showing 2.44 to 2.48 s after the app was started before, and 2.16 to 2.30 s after. The same sort runs after each download and when a download is moved into the library, so those are a quarter of a second quicker too.

2026-10-10, about 4:25am. A library search that finds nothing no longer throws the song table away.

- **What was slow.** While a search found nothing, the page showed "No Results" in the table's place, and the table was made afresh (every cell on screen) when the search next found something: the letter typed after a slip of the finger, or the letter rubbed out, held the app for over a tenth of a second.
- **Now** the table stays, out of sight under those words (`SongList`), and is shown again with its rows changed like any other search.
- **Measured** in the unseen copy on the made-up library, old and new in turn, three times each, the Mac not quite calm: a search finding songs again after one that found none kept the app busy 170 to 200 ms before (its longest stop 134 to 170) and 63 to 108 ms after (40 to 73); the search that finds nothing, 72 to 97 ms before and 48 to 81 after.
- **Looks the same:** pictures of the list, a search, a search with nothing found, and the list back again with rows picked, in both looks, are dot for dot what they were.
- **Looked at and left:** the pause before a typed search runs (a quarter of a second after the last letter). A search still costs the app's main work 0.06 to 0.3 s, so run sooner it would hold up the letters being typed, which is what the pause was put in to stop. The search of the songs themselves is quick (a few thousandths of a second for 2,000 songs).

2026-10-10, about 4:55am. The Downloads page makes only the lines on screen: it opens ten times quicker, and picking a line no longer stops the app.

- **What was slow.** The page made a line for every downloaded song and video at once, each with its right-click menu, its drag and its hover, and each line went through the whole list again to work out what a right-click on it would be about. So the page cost more with every download: with 95 of them it held the app for two and a half seconds at its first opening, and a tenth of a second at every click that picked a line (all the lines were gone through again). The owner's library has several times as many.
- **Now** a box's lines are made as they come on screen (`DownloadsByGenre`: the box is a lazy stack), and what a right-click or a drag on a picked line is about is worked out once for the page.
- **Measured** in the unseen copy on the made-up library (95 downloads), old and new in turn, three times each. The first opening: 2,580 to 2,740 ms of the app busy before (its longest stop 760 to 820), 250 to 300 ms after (230 to 275). A click that picks a line: 65 to 115 ms before, 10 to 22 ms after. Coming back to the page: 157 to 183 ms before, 83 to 99 ms after.
- **What it costs.** Lines further down are made when they're first scrolled to: a jump of a whole screen takes 0.2 to 0.3 s the first time (it took nothing before, everything having been made at the opening), and a line scrolled in costs 6 to 19 ms. They stay made after that.
- **Looks the same:** pictures of the page opened, a line picked, scrolled part way and to the end, and come back to, in both looks, are dot for dot what they were, but for the paler band on the line the mouse is over (a line that scrolls under a still mouse now shows it, as it should). A line still takes the click that brings the app forward, the page beside the lines still doesn't, and that holds for lines scrolled in later too (`MUSICORG_BENCH`'s `first=`).
- **For measuring:** `MUSICORG_BENCH` has a new step, `down=<points>`, which scrolls a page that isn't a song list and writes how long the page is.
- **Not tried by hand:** ⌘-click and Shift-click across lines not yet scrolled to, the right-click menu, and a drag onto the sidebar. Their code is as it was; only where the lists they use are worked out has moved.

2026-10-10, about 5:10am. An artist's own songs (Artists → an artist, the Mine side) are made as they come on screen too, and the unseen copy can no longer reach the music service.

- **The list of an artist's songs** made a line for every song at once, as the Downloads page did (`ArtistInfoView`). Its lines are light, so the gain is small for most artists: opening one with 31 songs kept the app busy 150 to 163 ms before and 114 to 140 ms after (the unseen copy, old and new in turn, three times each); it grows with the artist. Pictures of the artist open, scrolled part way and to the end, in both looks, are what they were (but for covers still arriving, and the scroll bar showing or not).
- **A mistake while measuring, and what stops it happening again.** The unseen copy was opened on the Artists page to time it, and that page's Discover side asks the music service for the artists behind What's New: about 35 look-ups went out, for the made-up library's made-up songs, at the engine's usual pace (one every second and a half), before it was noticed. Nothing was refused. From now on the unseen copy is started with `MUSICORG_REPLAY_DIR` set to an empty folder: the engine takes the app's environment, and with that set every module that reaches the network refuses to (the same switch the tests run under), so no page opened for a timing can ask anything of anyone.

2026-10-10, about 1:15pm. A long series' page no longer stops the app: only the episodes on screen are made.

- **What was slow.** A series' page made a line for every episode of the season showing. Most seasons are a dozen or two, but a series that has run for years is often listed as one season of a thousand episodes or more (long-running anime above all), and then the page held the app for three seconds or more as it opened, and for a second or more at every episode clicked (every line was gone through again to mark the one picked).
- **Now** the episodes are made as they come on screen (`MovieView`'s episodes: a lazy stack, with the same gap between lines).
- **Measured** with a made-up add-on answered from this computer only (a made-up series of 1,100 episodes; no real add-on was asked anything), in the unseen copy, old and new in turn, three times each, the Mac busy with other work: the page's opening stopped the app for 3.3, 8.1 and 12.1 s before, and for 0.07 to 0.19 s after; an episode clicked, 0.2 s and more before, 0.06 s after.
- **Looks the same:** pictures of the page opened, an episode picked, the end of the list and the top again, in both looks, are dot for dot what they were. One difference that can't be seen without a ruler: after a jump far down the list (the scroll bar dragged), the lines land a line or two from where they did, since the list now reckons the height of lines it hasn't made; scrolled to in the ordinary way they're exactly where they were.
- **For measuring:** `MUSICORG_BENCH` has `size=<w>x<h>` (the window dragged to a size in twelve steps), and `down=` now moves the page in front when one page is shown over another. Dragging the window's size was timed with it the same day: 19 to 26 ms a step on every page tried (songs, albums, downloads, Settings, Recently Added), which is smooth enough and the same everywhere, so nothing was changed.
- **Also looked at, and left:** what the app does in its first seconds once the library has arrived. A good part is macOS working out the height of each row of the sidebar (SwiftUI's list does that by its own rules, and it can't be switched off from here). Opening an album takes about 0.2 s each time (its list is made afresh), and a jump down the Albums page 0.2 to 0.3 s the first time.

2026-10-10, about 1:30pm. Timed and left: a Finder's page of cards, with the made-up add-on (122 made-up series, answered from this computer only). Its first opening kept the app 0.17 to 0.21 s and a card scrolled in costs 4 to 10 ms, the Mac busy with other work, so nothing was changed (`KNOWN-ISSUES.md` has the rest). Not timed, because either would take the sound, the media keys or the keyboard from the owner while they're at the Mac: what the app costs while a song plays, and what bringing it forward from behind another app costs now.

2026-10-10, about 1:50pm. The owner asked for three things a song's right-click and a drag should do: "Show in Finder", a delete "from library" and "from computer", and songs that can be dragged out, onto the desktop and into other apps. Built: the first and the third, and the second's "from computer".

- **Show in Finder** is in the menu every list of songs shares (`SongActions`), for any song or video that's a file in the library, the owner's own as well as downloads, one or several at once. The Finder opens with the files picked out; nothing is changed. A song played straight from the music service has no file and isn't offered it.
- **A song dragged out of a list is its own file** (`SongTable`): onto the desktop, into a folder, into another app's window. Several rows picked are several files. Out of the app a song can only be copied (the table allows nothing else), so the library's file stays where it is: only the engine moves a file of the library's. A download still carries its id as well, for the sidebar's Library and Downloads rows. Until now only downloads could be dragged at all, and only onto the sidebar.
- **The Downloads page** (its lines are SwiftUI's, not the table's): a line dragged out carries that line's file, which the other app is handed a copy of, and the ids of every picked line, for the sidebar, as before (shown to this app only now). So from that page it's one file at a drag, even with several lines picked.
- **Delete** is now named "Delete from Computer…": it does what "Delete…" did (to the Trash, after a question; downloads only, as the engine allows). **"Delete from Library" isn't built:** what happens to the file is the owner's to say, since by the library's rules every file in the Music folder is in the library.
- **Checked** in the unseen copy: every row of a list carries its file's address, a download's row its id as well, and the table says a drag out of the app may only copy; the menu lists Show in Finder for one song and for several. **Not tried by hand, and only a hand can:** a drag onto the desktop and into another app, a drag from the Downloads page, a download dragged onto the sidebar after these changes, and Show in Finder itself (trying it would have opened a Finder window in front of the owner).
- **Not done:** an album's own page and an artist's songs on the Artists page can't be dragged from yet.

2026-10-10, about 2:45pm. "Delete from Library" is built, as the owner chose it: the song leaves the library and its file is kept, set aside.

- **The owner's answer** to what becomes of the file: "Set it aside". So a download deleted from the library moves to the library's own `_Replaced/` folder, at the same place under it that it had under `Music/`, with its `.lrc`, and the album's `cover.jpg` with the album's last song. Nothing there is ever deleted by the engine.
- **Engine:** the `remove` plan takes `keep` (`plan.create`'s options; `pipeline.plan_remove`). With it each file is moved by `fileops.supersede`, the move that already sets a replaced file aside, where without it each goes to the Trash. Either way the song leaves the index, the favourites, the play counts and the playlists, and can be downloaded again. Journaled; **undo moves the files back** to `Music/` and the library lists the song again, though its place in a playlist or among the favourites isn't put back. A plan made before today has no `keep` and goes to the Trash as it was made to. Downloads only, as before: a song from the owner's own files is refused either way.
- **Contract:** `docs/LIBRARY_CONTRACT.md` now says `_Replaced/` also holds downloads the owner took out of the library but kept (the folder's line, and rule 6.5), and `CLAUDE.md`'s rule 4 says the same. No new folder and no new kind of write: the move is one the engine already made.
- **App:** a download's right-click menu has "Delete from Library…" above "Delete from Computer…", each with its own question first. The first says the file stays on this Mac, in the library folder's "_Replaced" folder. There's no button yet to put such a song back: `musicorg undo <batch>` does it, or the file can be moved back by hand and the library rebuilt.
- **Checked:** the engine's tests (the file, its lyrics and cover in `_Replaced/` byte for byte, nothing in the Trash, gone from the index and the favourites, downloadable again, undo putting all three back and the library listing it again; a plan without `keep` still goes to the Trash); and through the app itself, in the unseen copy on the made-up library (`MUSICORG_BENCH`'s `remove=library`): the newest download left the lists (95 downloads, then 94), its file was in `_Replaced/`, and `undo` brought it back (95). **Not tried by hand:** the menu item and its question in the app in front.

2026-10-10, about 3:15pm. Settings → Deleted Items: the downloads deleted from the library but not from the computer, kept as a log, each with a button to undo it. The owner's ask: "In settings, show a list. Deleted items that weren't removed from computer. And it shows it, keep it as a log, and has a button to undo each individual song."

- **Engine:** `library.removed` reads the log from the journal (`pipeline.removed`): every download a `remove` plan with `keep` set aside, newest first, with its title and artist (from the file's tags wherever it is now, or from the name it had), where it was, when, and how it stands: `kept` (it can be put back), `restored` (it has been) or `missing` (its file is no longer in `_Replaced/`: moved or deleted by hand). Nothing is written, and no new record is kept: the journal already is one. `library.put_back` undoes one such batch, here and now, and answers with the log as it then is; any other kind of batch is refused. The three states are in `docs/ENGINE_API.md`'s enums.
- **One song, one undo:** the app now deletes from the library one batch a song (`AppModel.setAside`), so each can be put back by itself. A batch that set several aside (made from the command line, say) is put back whole, and its button says how many.
- **App:** a new section of Settings, Deleted Items, last in the list, laid out as the other sections' lists are (no drawing was asked for: say if it should stand otherwise). A line is the song's title, its artist and the day it was deleted, with Undo at its end; once put back the line stays, and says "Put back" and the day in the button's place.
- **What undo does and doesn't:** the file goes back where it was under `Music/` with its lyrics (and the album's cover), and the library lists the song again. It isn't put back into the playlists or favourites it left. If the same song has been downloaded again in the meantime, the one put back comes in beside it with " (2)" in its name: nothing is overwritten.
- **Checked:** the engine's tests (the log lists only what was kept, not what went to the Trash; a song put back is in the library's list again and still in the log; one whose kept file was taken away says so; nothing but a kept delete can be put back). And through the app, in the unseen copy on the made-up library: a download deleted from the library was listed with Undo, Undo put it back (95 downloads again) and the line read "Put back 10 Oct 2026". **Not clicked by hand** in the app in front.

2026-10-10, about 4:10pm. What's done on a phone player comes back at a sync, and a song's listening time. The owner's asks: "The phone app should allow the user to hold a song and an option comes up, move to playlist - This would inturn when synced with the app, grab data, and changes made on the phone"; a playlist can be made on the phone too ("yes, you can create one on the phone"); and "It would be cool if there was a way to track the amount of minutes a song is played, not completed song plays, but, 'this song has been listened to 255 minutes 24 seconds.'"

- **A promise changed, at the owner's request.** Until today the home share took nothing from a phone: "No request changes anything on the computer". Now a paired phone may tell the computer three things that were done on it, and nothing else: **a playlist made, a song put in a playlist, and time spent listening to a song**. What the promise still says, word for word in `docs/ENGINE_API.md` (section 3) and `CLAUDE.md`: a phone never changes, adds or removes a music file, a tag, a cover or lyrics, and never touches a file in the library's music folders. What it can change is what `listening` keeps in `state.json`: the playlists, and each song's listening time. It can't rename or delete a playlist, take a song out of one, or change a favourite or a play count.
- **The request** (`sharing`, format still 1): `GET /sync/v1/hello` says `"accepts": ["changes"]`, and `POST /sync/v1/changes` with the device's key takes `{ "changes": [...] }` and answers `{ "taken": [ids] }`. The three kinds are a new enum, **Sync change kind**: `playlist_new`, `playlist_add`, `listened`. The list's ids are hashes, so `sharing` finds its way back from one to the library's own id for a song or a playlist, and hands `listening` the changes in the library's terms; it writes nothing itself.
- **Each change is taken once.** A change can arrive twice when its answer was lost. A short hash of every change taken is kept in `state.json` beside what the changes changed, saved in the same write, so a second arrival does nothing, also after the app has been closed and opened again. The newest 5,000 are remembered. The same record says which of the library's playlists was made for a playlist the phone made, so a song put in "its" playlist in a later request lands in ours.
- **Decided while building** (say if any should be otherwise):
  - **A playlist made on the phone under a name there already is: the one there is, is used.** The phone can't see a playlist made on the Mac since it last synced, and two of one name couldn't be told apart. Capitals don't count ("driving" lands in "Driving").
  - **A song the playlist already has isn't put in a second time.** For the same reason: the phone can't see what was put in on the Mac meanwhile. (On the Mac a song can be in a playlist twice, and the app asks first.) The agreement's own words are "the song goes at the end"; this is the one place the engine does less than it was told.
  - **One figure for a song.** Listening time from the phone and from the Mac's own player go into the same number (`listening.listened`), and the list gives it back as `listened` on each track, for the phone to show.
  - **A change that can never be done is answered as dealt with**, so the phone lets go of it: the song or playlist is gone, or the change makes no sense. **A kind this engine doesn't know is left out of the answer**, so a newer phone keeps it for a newer engine.
- **Limits, so nothing a phone sends can damage the library's records:** a body of a megabyte at most (more is refused whole, unread: 413); the first 2,000 changes of a request (the rest wait for the next sync); a day of listening at most in one change; a name cut to the 200 characters the app allows; no new playlist in a library that has 1,000, and no song into a playlist that has 10,000. Of what a phone sends, only a playlist's name is kept as it came: the ids it makes up are kept as short hashes. Nothing of it is logged but counts.
- **The same guards as every request:** a caller at home, the `Host` and `Origin` checks, and the device's key. A device that was unpaired is refused here too. An engine that doesn't hold the library's lock says `"accepts": []` and takes nothing.
- **Engine, for the app:** `listening.listened` (`{ track_id, seconds }` → the song's total), `listened` in `listening.get`, and a notification, `listening.changed`, when a phone's changes changed a playlist or a time. `listening.forget` drops a deleted download's time with its play count.
- **The Mac app counts too**, so the figure is everything the owner has listened to, not only the phone's share: the player counts the time a song was really playing (a jump along the bar isn't listening; `PlayedTime` in the Kit) and tells the engine when the song ends, is paused or gives way to another, and as the app closes (`RPCConnection.tell`, sent ahead of the engine being told to stop). A song played from the service has no id in the library and isn't counted. **It starts from today:** nothing is worked out from the plays counted before.
- **Where it's seen:** a new column in the song lists, **Listened** ("255 min 24 sec"), which can be sorted by. It's **hidden until switched on** in View → Columns (or a right-click on the headings), so no list looks different until the owner asks. A playlist made on the phone appears in the sidebar when the phone syncs. The note under the switch in Settings → Sync no longer says the phone can only read: it says a music file can't be changed, and names the three things that come back.
- Not built: favourites and play counts coming back from the phone, and any other change to a playlist (a rename, a song taken out, a new order). The Artists page's "Time listening" is still worked out from plays; it could use the real figure once there's some. The choices made here that are the owner's to change are in `docs/KNOWN-ISSUES.md`.
- **Checked:** the engine's tests, all of them (2,152 pass, 5 skipped as ever), and `ruff`. The new ones ask the share over real HTTP on this computer's own loopback address: a change sent twice is applied once, also after the share was stopped and started again; a song put in a phone-made playlist by a later request lands in it; a kind not known is left with the phone; a song, video or playlist that isn't there, and every kind of nonsense where a length of time should be, is dropped and answered as dealt with; no key, a wrong key, an unpaired device's key and a web page's request are refused; a body that isn't JSON, or is too long, is turned away and `state.json` isn't so much as written again; every file in the library but `state.json` is as it was, with nothing journaled; and nothing of a phone's ids is kept or logged but hashes. The app's tests (127).
- **Looked at in the app,** in the unseen copy on a made-up library of silent songs, with a made-up paired phone asking this branch's engine over loopback only (that share listened on no other address and wasn't announced): `hello` said `accepts: ["changes"]`; a playlist made on the "phone" appeared in the sidebar while the app was open; one made as "made on the mac" went into "Made On The Mac" and made no second; 125.5 seconds listened showed as "2 min 5 sec"; the same changes sent again changed nothing; a kind not known was left out of the answer. The app's own player, with two songs played, one skipped to the next, paused, played again and the app quit: 7.6 and 13 seconds kept, the last six of them sent as the app closed, and no play count moved. The default song list, pictured with the table as it was and as it is: the same, dot for dot.
- **Not tried:** a real phone; the owner's own library; the Listened column switched on by hand from View → Columns (the unseen copy switched it on through the same menu item); and how the list reads with thousands of songs' times in it.

2026-10-10, about 6:55pm. The owner asked for the work above to be merged and the app opened: main had gained one commit meanwhile (the `official` decision), which was merged in with nothing overlapping, the engine's tests run again on the two together (2,156 pass), and the app rebuilt. Pushed at the owner's word.

2026-10-10, about 7:10pm. **The shared list says which songs are downloads (`discovered`): in main at last.** It was built and confirmed by the owner on 2026-10-04 (their phone player's main page has two lists, Songs and Discovered, with Favourites across both), but the commit stayed on a branch of its own and main never got it, so every song landed under Songs on a phone. Found while reading the phone's side of the agreement for the work above, which names the field.

- **`"discovered": true`** on a song in the list of `GET /sync/v1/library`, left out for every other song (`docs/ENGINE_API.md`, section 3). The format is still 1.
- **What counts** is exactly what the app lists under Discover → Downloads: a song downloaded from YouTube Music with no file of the owner's behind it (`MUSICORG_SOURCE` is `youtube_music` and there's no `MUSICORG_MATCH`), which the owner hasn't moved into their main library (`listening`'s `library`). A rip replaced by its official download, a rip kept with official details and an unconfirmed copy are the owner's own, and so is a download once it's moved. A video never carries the field.
- **Nothing new is recorded and nothing is written:** it's read from the index and `listening`, which the list read already. The owner's confirmation of 4 October stands: the phone keeps the same two libraries the app does, and which page a download was asked from isn't wanted.
- Settings → Downloads → "All Library" is the app's own choice and the engine doesn't know it, so the list marks a download `discovered` either way.
- The change was written again by hand on today's `sharing` (the commit of 4 October, 5fe6beb, no longer applied: the list has gained films, episodes and listening time since). Its test came with it.
- Checked: the engine's tests for the share (58 pass, the new one among them: a download is `discovered`, a replaced rip, a rip with official details and an unconfirmed copy aren't, and moving the download into the library and back takes the mark off and puts it on, with a new `revision` each time). Not checked against a phone.

2026-10-10, about 7:15pm. **The Mac stays awake while a phone syncs.** The third thing the phone's wish-list needed from the computer, after changes coming back and listening time: a film takes minutes to copy, and a Mac that went to sleep half-way cut the sync off.

- **Engine** (`sharing`, `Share.busy`): a paired device's request for the list or a file, or its changes, keeps the computer from going to sleep, and so does every piece of a file on its way. It's let go when the device has asked for nothing for two minutes, and at once when sharing is switched off or the app closes. The means is the one the queue has used since step 09a (`tools.keep_awake`: `caffeinate -i` on a Mac, which ends by itself if the engine does; the screen may still turn off).
- **Only a paired device counts:** `hello`, a pairing code and a request with no key or a wrong one keep nothing awake, so nobody else at home can hold the computer up.
- **What it doesn't do:** wake a Mac that's already asleep. Whether a phone's request can wake it depends on macOS's "Wake for network access" and on something at home that answers for a sleeping Mac (an Apple TV does); that wasn't tried.
- **App:** the note in Settings → Sync says the Mac stays awake while a device is syncing. No switch for it: say if there should be one.
- Checked: the engine's tests (a new one: nothing keeps the computer awake before a paired device asks, each file asked for puts the moment off, quiet lets go, the next sync holds it again, and switching sharing off lets go at once), and once for real on this Mac, on loopback with the made-up library: `caffeinate` was running just after the list was asked for, gone after the quiet time, back at the next request, and gone when sharing was switched off. **Not tried:** a real phone's sync of a film with the Mac left alone long enough to have slept.

2026-10-10, about 7:20pm. **Listening time costs the song lists nothing while its column is hidden.** As first built, every time the player told the engine how long a song had played (at its end, at a pause, at a skip) the list on screen worked all its rows out again, as it does when a play is counted: twice at a song's end where it had been once, for a column that's hidden unless asked for.

- The times have a counter of their own (`AppModel.listenedVersion`), apart from the plays', and a list goes by it only while its Listened column is showing. Hidden, a row carries no time at all, so a time that changes makes no row different and nothing is worked out or drawn again. Switching the column on works the list out once, with the times as they are.
- Checked in the unseen copy on the made-up library: with the column switched on and the list sorted by it, ten minutes sent by a made-up phone (over loopback, unannounced) appeared at once, in its place in the order; and the default list is the same as before the column existed, dot for dot. The app's tests pass (127). Not measured on a long list: the saving is one list's working-out a song, which the audit of 8 October put at a few tenths of a second for thousands of songs.

2026-10-10, about 7:30pm. **Measured at size**, on a made-up library of 2,000 silent songs, with everything a phone can fill at its limit (5,000 changes remembered, a time for every song, a playlist of 1,000 songs made on the phone). Nothing was changed for it: the numbers are here so the next change has something to stand against.

- **The engine:** a full request of 2,000 changes taken in 0.13 to 0.17 s; the same request again (nothing new) 0.15 s; a playlist of 1,000 songs made on a phone 0.18 s. The list of 2,000 songs: 1.5 s the first time (it reads every file's details), 0.35 s after. `state.json` came to 292 KB.
- **One save of `state.json` is about a tenth of a second** on this iMac (110 ms for a song's listening time, 96 ms for a play counted: the wait is the disk being told to keep it, not the size). The app's player now makes two at a song's end where it made one, and one at a pause or a skip. They're made by the engine, not the app, so nothing on screen waits for them.
- **The app** (the unseen copy, a debug build, the pictures not counted): sorting the 2,000 by Listened 51 to 56 ms, by Plays 73 ms, by Time 54 ms; switching the Listened column on 69 ms and off 68 ms. So the new column costs what the others do.

2026-10-10, about 7:35pm. **A skip no longer makes the next song's lyrics wait for a save.** What the measuring above turned up: the app told the engine a song's listening time at the very moment of a skip or a pause, the engine saved the library's records for it (a tenth of a second) and answers the app's requests in turn, so the next song's lyrics, asked for in the same moment, waited behind that save. Before listening time was kept, a skip saved nothing.

- The app now holds what the player reports (`AppModel.countListening`), adding together what's reported for one song, and tells the engine five seconds later, when nothing is waiting on it. Whatever it holds is told at once, without waiting for answers, before the engine is stopped (the app closing, a change of profile) and before another library is opened, so the time is kept, and kept with the library it was listened in.
- A song's end is as it was before today: one save, for the play, ahead of the next song's lyrics.
- Checked in the unseen copy on the made-up library, without playing anything (the owner's app was open, and a test copy that plays takes the media keys from it): two reports for one song (10 and 5.5 seconds) and one for another (20) were kept as 15.5 and 20 after the wait, and seven seconds more reported just before the app quit were kept too. The app's tests pass (127). **Not heard:** a real skip with the lyrics panel open.

2026-10-11, about 1:40pm. **A real phone's changes were taken**, by the owner's own app: seen in the engine's log, which is all that was looked at. Three minutes after the app was opened on the evening of 10 October, a paired phone sent its changes and was given the list (1,958 songs) a second later. What it sent was listening time and nothing else, under half a minute of it. So the request works from a real phone, end to end: `hello` saying `changes` are taken, the phone sending them first, the list after. Still not seen from a real phone: a playlist made on it, a song put in a playlist, and a sync long enough for keeping the Mac awake to matter (the phone hasn't synced since that was built).

- The log's line said "minutes of listening: 0" for those seconds. It now says the time in minutes and seconds ("listening: 0 min 25 s"). Counts only, as before: no name, id or address.

2026-10-11, about 2pm. Asked which of what was left on sync to build next, the owner chose two: a Most Listened list, and hearts and plays coming back from the phone.

- **A promise widened again, at the owner's choice.** Yesterday three things could come back from a phone; now five: also **a heart put on a song or taken off, and a song played to its end**. Recorded in `CLAUDE.md` and `docs/ENGINE_API.md` (section 3) beside yesterday's change. What a phone still can't do: change, add or remove a music file, a tag, a cover or lyrics; rename or delete a playlist, or take a song out of one.
- **Engine** (`sharing`, `listening`): two more **Sync change kinds**, `favourite` (`track`, `on`) and `played` (`track`), taken once like the others, by the same request. `hello`'s `accepts` is now `["changes", "favourites", "plays"]`, so a phone knows before it sends them (a phone that only looks for `changes` is none the wiser).
  - **A heart: the newer word wins.** A phone tells of a heart at its next sync, which may be days after. A heart taken off on the phone stays on if the song was hearted on the computer after the time the phone gives; a heart put on is put on. A time that's missing or can't be read counts as now.
  - **A play** is one more on the song's count; when it was last played becomes the later of what the computer had and when the phone says, never later than now. It isn't time: listening time still comes as `listened`.
  - The list already gave a phone each song's `favourite` and `playCount`; they now have these in them at the next list.
- **This is the computer's side only.** Nothing changes until the phone sends the two kinds; section 3 is what it has to send.
- **App: Most Listened**, a list under Music, after Most Played: the songs listened to longest first (the two hundred longest), by time and not by plays, on the Mac and the phone together. It always shows the Listened column, since that's what it's ordered by; every other list still shows it only when it's switched on. The row appears once by itself, as Music Videos did, and can be taken out with Customise Sidebar. Settings → Sync's note names all five things.
- A heart or a play taken from a phone shows in the app at once, as a playlist does (`listening.changed`).
- **Checked:** the engine's tests (hearts on and off, the newer word, plays and when last played, each taken once, nonsense dropped), the app's tests (127), and in the unseen copy on the made-up library: Most Listened in the sidebar under Most Played, its list longest first with the time showing ("255 min 39 sec" down to "7 sec"), and the Songs list beside the sidebar the same as before, dot for dot. **Not tried:** a heart or a play from a real phone (it doesn't send them yet), and the row by hand in the owner's app.

2026-10-11, about 2:35pm. **Seen working from the owner's phone, with today's build**, half an hour after it was opened. From the engine's log, and from the library's records read without changing them:

- **The Mac was kept awake** for the sync (the log's line for it, a second before the changes were taken).
- **A song put in a playlist on the phone was taken**, and **listening time: 480 minutes 35 seconds, over 212 songs**. That was a lot for one sync, so it was checked against the songs' own lengths before being believed: it's spread as real listening is (the most listened song had 44 minutes, nine times its length; eight songs had more than three times theirs; most had less than once), not one figure too big by a slip of a unit. Each of the 215 changes is remembered as taken.
- The list was given a second later (1,958 songs), with those times and the playlist in it.
- So of what a phone can send, playlists' songs and listening time are proven from a real phone, and keeping the Mac awake is. Still not seen from a real phone: a playlist made on it, and a heart or a play (the phone's side doesn't send those two yet).

2026-10-11, about 2:45pm. Asked again what should come next, the owner chose two: a switch for keeping the Mac awake, and the real time on the Artists page.

- **A switch for keeping the Mac awake**, in Settings → Sync under the one for movies: "Keep this Mac awake while a device is syncing". On as standard, as it has been since yesterday; it's one of a profile's own settings. The app tells the engine with `sharing.set`'s new `awake`, and `sharing.status` says it back. Switched off, a syncing phone no longer keeps the Mac awake, and a Mac being kept awake at that moment is let go at once. The note under the switches says what "kept awake" means: the Mac may sleep again two minutes after a device has finished, and its screen may still turn off.
- **The Artists page's "Time listening" is the real time** spent listening to that artist's songs, on the Mac and the phone together (`ArtistStats`). It was each song's plays times its length: a guess that missed every song not heard to its end and counted every finished one in full. It shows whenever there's time kept, also for an artist none of whose songs has been played to the end. **For a while it reads lower than it did**: real time has only been kept since 10 October, and nothing is made up for the time before.
- Checked: the engine's tests (the switch off: a sync keeps nothing awake; switched off mid-sync: let go at once; over RPC: on unless said, left as it is when unsaid), the app's tests (127), and in the unseen copy on the made-up library: the switch in its place in Settings → Sync, and an artist's page reading "4 hr 19 min" where the old sum would have said "under a minute". **Not tried by hand** in the owner's app.

2026-10-11, about 4:45pm. Asked a third time what should come next, the owner chose three of four: the rest of a playlist's changes coming back from the phone, the same phone no longer listed twice, and a playlist's songs dragged into order and saved as a file. (The fourth, review in the app, they weren't sure about: left.) This is the first.

- **A promise widened a third time, at the owner's choice.** Five things could come back from a phone; now nine: also **a playlist given a new name, put in a new order, a song taken out of one, and a playlist deleted**. Recorded in `CLAUDE.md` and `docs/ENGINE_API.md` (section 3). What a phone still can't do: change, add or remove a music file, a tag, a cover or lyrics. A song is never deleted or changed, only the lists it's in.
- **Engine** (`sharing`, `listening`): four more **Sync change kinds**, `playlist_rename` (`playlist`, `name`), `playlist_order` (`playlist`, `tracks`), `playlist_remove` (`playlist`, `track`) and `playlist_delete` (`playlist`), taken once like the others, by the same request. `hello`'s `accepts` is now `["changes", "favourites", "plays", "playlists"]`, so a phone knows before it sends them.
- **The guards, decided while building** (the owner's to turn round: `docs/KNOWN-ISSUES.md`):
  - **A new order never puts a song in or takes one out.** The songs the playlist has are put in the phone's order; any put in on the computer since the phone last synced stay, after the others. A song the phone names that the playlist doesn't have is passed over.
  - **A playlist deleted on the phone stays if it was changed on the computer after the phone deleted it:** the newer word wins, as for a heart. For this each playlist now carries when it was last changed (`changed_at` in `state.json`, set by the app's own changes and by a phone's; a playlist nobody has changed since has none, and its `created_at` stands in). A deleted playlist can't be brought back, on the Mac or from the phone, which is why the doubt goes to keeping it: it's in the phone's next list again.
  - **By an id of its own making, a phone changes only a playlist the computer made for it.** A playlist made on the phone under a name the computer had already lands in that one (yesterday's rule), which the phone has never seen. Without this, a phone that made "Driving", then deleted it before syncing, would have deleted the computer's own "Driving" and every song in it. Until the phone has the list it may only put songs in such a playlist; after, it names it by the list's id like any other.
  - **A song taken out** is one copy: the last, if the playlist has it twice. **A new name** is taken whenever it arrives.
- **This is the computer's side only.** Nothing changes until the phone sends the four kinds; section 3 is what it has to send.
- **App:** a playlist renamed, reordered or deleted from a phone shows at once, as one made there does (`listening.changed`). A page left open on a playlist that's deleted says "That playlist has gone.", as it did. Settings → Sync's note says "a playlist made, changed or deleted". Nothing else in the app changed.
- The log's line for a phone's changes counts the four new things too. Counts only, as before.
- **Checked:** the engine's tests, all of them (2,169 pass, 5 skipped as ever), and `ruff`. The new ones, over real HTTP on this computer's own loopback address: a playlist renamed, put in a new order, a song taken out and a playlist deleted, each seen in the next list and done once when sent twice; a song the list leaves out (gone from the library) still in its playlist after a new order; a delete older than the computer's last change dropped; a playlist made on the phone and renamed, reordered and deleted by the phone's own id before it had ever synced; the same against a playlist of a name the computer had already, where only the song put in is taken; every kind of nonsense where a name, a list of songs or a playlist should be, dropped and answered as dealt with; and the app told when a playlist is deleted. The app builds. **Not tried:** a real phone (it doesn't send these yet), and the sidebar changing in the app itself.

2026-10-11, about 5pm. **The same phone is no longer listed twice.** The second of the three. A phone that forgot the library and paired again got a second line in Settings → Sync, because nothing in a pairing request said it was the same phone.

- **Engine** (`sharing`): a device that pairs again takes its old place in the list, the same line with a new key, when it says who it is. Two ways, both the phone's to send with the code (`docs/ENGINE_API.md`, section 3, `POST /sync/v1/pair`):
  - **the key it still has**, sent as on every other request. This covers a phone that pairs again while it's still paired.
  - **an id of its own making** (`"id"` in the body: random, made once by the phone, the same each time). This is what covers the real case, a phone that forgot the library and its key with it. Only the id's SHA-256 is kept, in `devices.json` beside the key's; it's never logged, and the app is never given it.
- The device's old key stops working: the new one takes its place. Its line keeps when it last synced.
- **Nothing is paired without the code on the Mac's screen**, as before: who a device says it is, is looked at only once the code is right. A device that sends neither is a new device, as before.
- A device already listed twice becomes one line the next time it pairs, if it's known both ways; otherwise the owner removes the stale line with Remove, as now. Nothing is removed by itself.
- **This is the computer's side only.** Until the phone sends its key or an id with the code, pairing again still adds a line. A phone deleted and installed again has a new id, and a new line.
- **Checked:** the engine's tests for the share (pairing again by key: the same line, the old key refused, the new one answered; by id alone after the key is gone; another id is another line; a device known by key keeps the id it gave before; one listed twice becomes one; a wrong code with a right key or id changes nothing; what isn't an id, an empty one, a number, one too long, is no id; nothing of the id or the keys in the log or in what the app is given). **Not tried:** a real phone, and the line in Settings by hand.

2026-10-11, about 5:15pm. **A playlist's songs dragged into order, and a playlist saved as a file.** The third of the three, and the last two things on the roadmap's v0.2 list for playlists.

- **Drag to reorder.** In a playlist, a song (or several picked together) is dragged to another place in the list and stays picked where it lands. It works while the list is in the playlist's own order: sorted by a column or searched, the lines on screen aren't the playlist's order, a drop has no place to mean, and none is taken (Move Up and Move Down in the right-click menu already went by the same rule, and are still there). No other list takes a drop: only a playlist has an order of the owner's.
  - It's the playlist's record that changes (`playlist.set_tracks`, as Move Up does); no file moves. A row dragged out of the app is still the song's own file, to copy.
  - `SongTable` takes the drop (`reorder`), `SongList` says when a list may (`ordered`), and the reckoning of the new order is in the Kit (`Playlist.moving`), tested there.
- **Export Playlist…**, in a playlist's right-click menu in the sidebar: the playlist saved as an `.m3u8` file where the owner chooses, for another player to open. Each song is its length, "Artist - Title", and its file by where it is on this Mac, in the playlist's order. The file is shown in the Finder when it's saved.
  - **Engine:** `playlist.export` (`{ playlist_id, path }` → `{ path, songs, left_out }`; `docs/ENGINE_API.md`, section 2), by `playlistfile.export`. It's an export the owner asked for, so it's written by `fileops.write_export` like a report: never over a file that's there (a second save is "Road Trip (2).m3u8", and the app says so), and never inside the library's own folders or a source. The songs are only named: nothing in the library is written or moved. `CLAUDE.md` names it among the exports (rule 2) and under `playlistfile`.
  - A song of the playlist whose file isn't in the library any more is left out, and the app says how many were.
  - The paths in the file are this Mac's, so the file is for a player on this Mac (or one that sees the same folders). A phone has its own copies and its own playlists: it doesn't need the file.
- `MUSICORG_BENCH` has a new step, `move=<rows>@<row>`: rows dropped at a place in their own list as a drag by hand ends, by asking the table the two questions macOS asks it.
- **Checked:** the engine's tests, all of them (2,175 pass, 5 skipped as ever), `ruff`, and the app's (129). For real, with an engine started as the app starts one, on a made-up library of twelve silent songs: the playlist saved, in its order, a second save beside the first under " (2)", and a save into the library's Music folder refused ("A playlist can't be saved in…"). In the unseen copy on the same library: a row dropped higher in a playlist, and two rows not beside each other dropped at its end, landed together, stayed picked, and were in the library's records in that order; the same drop was refused with the list sorted by title, and on the Songs page. The playlist's page and the Songs page, pictured with the table as it was and as it is: the same, dot for dot.
- **Also seen in the unseen copy, for the first of the three:** with a made-up paired phone asking over loopback only (that share listened on no other address and wasn't announced), `hello` said `"playlists"`; a playlist renamed, put in a new order and with a song taken out, and another deleted, on the "phone", showed in the sidebar while the app was open (the new name there, the deleted one gone), and the page left open on the deleted playlist said "That playlist has gone."; the same changes sent again changed nothing.
- **Not tried by hand,** which is the only real proof of a drag: a song dragged with the mouse in a playlist (the made-up drop asks the table what macOS asks, but macOS itself didn't start it), and Export Playlist… clicked, its panel, and the file shown in the Finder. In `docs/KNOWN-ISSUES.md`.

2026-10-11, about 5:40pm. Asked a fourth time what should come next, the owner chose three of four: daily copies of the library's records, deleted playlists that can be put back, and the phone telling the computer when it forgets the library. (The fourth, the speed leftovers, wasn't picked.) This is the first, and it comes first on purpose: since this afternoon a phone can delete a playlist, and the file all of this lives in had no history.

- **A copy of each day's first version of `state.json`** (`state.py`). Before the first save of a day, the file as it is goes to `.musicorg/backups/state-<day>.json`: playlists, hearts, play counts, listening time and review decisions as they were before that day's first change. The newest seven are kept; an older one is deleted. A day's copy is never written over.
- **The owner's yes was needed, and given:** it's a new place the engine writes. `CLAUDE.md` rule 3 names it under `state.py`, and the library contract has it in the layout and in section 5. The write-rules test already lets `state.py` write its own files, so it didn't change.
- **Written as state.json is** (a temp file, told to the disk, then renamed), so a crash never leaves half a copy under a backup's name. It costs one more save, about a tenth of a second on this iMac, once a day.
- **A copy that can't be made never stops the save.** A full disk, or something in the way of the folder: the records are saved as usual and the log says so, once a day.
- **Nothing reads the copies.** Putting one back is by hand, with the app closed: copy it over `state.json`, then `musicorg index rebuild`. Whether a command or a button should do it is in `docs/KNOWN-ISSUES.md`. They're inside the library folder, so they don't replace Time Machine.
- Taken off `docs/KNOWN-ISSUES.md`: "state.json has no history" (this), and a line under "For later steps" saying the engine doesn't stop cleanly when the app stops it. It has since step 11: `serve` leaves its loop on SIGTERM, gives the queue's job ten seconds and lets go of the lock, with a test of its own. The list was out of date.
- **Checked:** the engine's tests, all of them (2,179 pass, 5 skipped as ever), and `ruff`. The new ones: the day's first save keeps the file as it was, byte for byte, and no later save that day touches the copy; the next day keeps another; a library's very first save keeps nothing (nothing was there); ten days leave the newest seven, with a stray file and a look-alike in the folder left where they are; a clock put back a year deletes no newer copy; something in the way of the folder stops no save and is said once, and the copy is made at the next save once it's put right; and an engine killed while the copy is being written leaves the records whole and nothing under a backup's name. For real, on the made-up library: two changes made, one copy kept, the same as the file before them by its checksum. **Not done:** a copy put back, by hand or otherwise.

2026-10-11, about 6:05pm. **A deleted playlist can be put back.** The second of the three. Until now a playlist deleted was gone, and since this afternoon a phone can delete one.

- **Engine** (`listening`): a deleted playlist isn't dropped but set aside in the library's records (`deleted_playlists` in `state.json`), with its name, its songs in their order, when it was deleted and where: in the app or on a paired phone (**Playlist deleted by**, a new line in Enums: `computer`, `device`). The newest fifty are kept. `playlist.restore` puts one back as it was, under the id it had, at the end of the playlists.
  - **Put back, it counts as changed now.** The phone's word that it was deleted isn't taken twice, and another device's older word doesn't take it away again. The phone has it again at its next list, under the id it knew.
  - A playlist the computer made for a phone keeps the note of whose it is through a delete and an Undo, so the phone can go on changing it by its own id.
  - A song that leaves the library leaves a deleted playlist too, as it leaves the others.
  - `playlist.delete` and `playlist.restore` answer with both lists, and `listening.get` has `deleted_playlists` (`docs/ENGINE_API.md`, section 2 and Shapes). What a phone is given hasn't changed: a deleted playlist isn't in its list.
- **App:** Settings → Deleted Items has a second list under the songs, **Deleted Playlists**: each with its name, how many songs, the day, "on a phone" where that's where it was deleted, and **Undo**. Made to match the songs' list above it line for line. The question asked before a playlist is deleted now says it can be put back there. A playlist a phone deletes while the app is open shows in the list at once.
- **Checked:** the engine's tests for the records and the share (a playlist deleted in the app and one deleted by a device, each listed, newest first, each put back whole; put back twice refused; the fifty-first forgotten; damage where they're kept dropped; a phone's delete over real HTTP, undone, and the phone's next list having the playlist under the id it knew), the app's tests (130), and in the unseen copy on the made-up library: the page with a playlist deleted in the app and one deleted as a phone would, pictured; **Undo clicked** (a made-up press, which works a button of SwiftUI's), the playlist back in the sidebar with its three songs and gone from the list, and the library's records saying the same.

2026-10-11, about 6:25pm. **A phone that forgets the library can say so.** The third of the three. Until now its line stayed in Settings → Sync until the owner took it off with Remove.

- **One more thing a device may do, at the owner's choice:** unpair itself. Recorded in `CLAUDE.md` and `docs/ENGINE_API.md` (section 3) beside the other promises. It's only ever itself: the request is known by the key it carries, and whatever else it sends isn't looked at. Nothing of the library changes.
- **Engine** (`sharing`): `POST /sync/v1/forget`, with the device's key. The device is unpaired as Remove does it: its key stops working at once, the app is told (`sharing.changed`) and its line goes. The answer is `{ "forgotten": true }`. No key, a wrong one, or the same request again is 401 `not_paired`. `hello`'s `accepts` ends with `"forget"`, also from an engine that takes no changes (this is the list of devices, not the library).
- It isn't syncing, so it keeps no Mac awake. The same guards as every request: a caller at home, and no web page behind it.
- **App:** nothing new to see. The line goes from Settings → Sync by itself, as a newly paired device's appears.
- **This is the computer's side only**, like the pairing fix it finishes: the phone has to send the request when it forgets a library.
- **Checked:** the engine's tests, all of them (2,184 pass, 5 skipped as ever), and `ruff`: a device unpairs itself and its key is dead; no key, a wrong key, a web page's request and a second go are refused with nothing changed; the other device and the library's records are as they were; the app is told; nothing of the key or an address in the log; and an engine without the library's lock says `["forget"]` and nothing else. **Not tried:** a real phone, and the line going in the app itself (the app's side is the same message that makes a paired device's line appear).

2026-10-11, about 7pm. **A way to play says its size, and the engine counts seeds as well as peers.** The owner asked that what add-ons give be read as a list of torrents with a hash, quality, size, seeds and peers.

- **Not built as asked, and why.** No add-on following the add-on format sends such a list: a way to play there is a `stream`, which for a torrent has its hash, which file, a name and a title. A list called `torrents` with exactly those five things is how a well-known site for pirated films describes its own, and reading it would be tuning the app for that kind of source, which `CLAUDE.md` rules out. Work stopped there and the owner was asked; **they chose the add-on format's own way**, which is what follows. `CLAUDE.md` records the choice beside the rule.
- **Size, as a figure** (`addons`): every way to play now has `size`, in bytes, or nothing when the add-on doesn't say. It's the add-on's own figure where the protocol has one (`behaviorHints.videoSize`), else the size written in its name or title ("💾 859.37 MB", "1,4 GB": 1024 to the unit, as add-ons count; the public-domain add-on's "859.37 MB" is a file of 901 million bytes). The hash, the file and the quality were read already.
- **Seeds and peers, counted here** (`torrents`): `torrent.status` has `seeds` beside `peers`: of those the engine is connected to for a film that's open, how many have all of it. The engine counts them itself; no add-on is asked or believed.
- **App:** the line under a film that's arriving says "2 seeds · 4 peers · 4.6 MB/s · 9% here" where it said "6 sources" (seeds have the whole film; peers are the others). Keep's tip says how big the film is when the add-on said ("… (901 MB)", written as the Finder writes it). The list of ways to play looks as it did: the size was already in the add-on's own words there.
- **Nothing else is read.** A test hands the engine an answer shaped as the list that was asked for, and nothing comes of it.
- **Checked:** the engine's tests, all of them (2,186 pass, 5 skipped as ever), `ruff`, and the app's tests (130); and once for real, the public-domain add-on asked for one film's ways to play: one torrent, 1080p, 901,114,757 bytes from its "💾 859.37 MB". The installed torrent library (libtorrent 2.1.1) counts seeds. **Not tried:** a film opened, to see the new line with real numbers. That joins a torrent, which is only ever from the owner's click.

2026-10-11, about 6:15pm. **The build script says when the app it would open is the old one.** `scripts/build_app.sh --open`, run while Music Organizer was open, only brought that copy to the front: the one from before the build, with nothing on screen to say so. It happened to the owner twice (7 and 11 October), looking for a change that wasn't there.

- **Now** the script sees the open copy and leaves it alone (a song may be playing in it, or a download or a phone's sync under way), and says to quit it and open it again, with the command to paste. With no copy open it opens the new build, as before.
- **Checked** both ways, for real: with the app closed the script opened the new build; with it open it printed the message and opened nothing, and the copy that was open was the same one afterwards.

2026-10-11, about 8pm. **A film's ways to play are one bar each, with the size and a Count of who has it.** The owner drew it: where it's from, the quality, the size, Seeders/Leechers, then Play and Download, all in one bar under "Where to Play It". (They had been looking at a film none of their add-ons can play, which is why nothing showed; the bar is for any film or episode an add-on does offer.)

- **App** (the film's page, Movie Finder and the others): each way to play is one line in the drawing's order: the add-on's name, the quality, the size ("5.12 GB", as the Finder writes it, or a dash when the add-on doesn't say), **Seeders/Leechers** under a small heading of that name, then Play and Keep. Keep is the drawing's "Download": the button keeps its word. What the add-on itself wrote about a way to play, which used to fill the middle of the line, is its tip now.
- **Seeders/Leechers shows a Count button** until that row has been counted, then the numbers ("25/5": those with the whole film, then the others). A film that's playing or being kept shows the engine's running count there without a click. A way to play that isn't a torrent has a dash.
- **A promise changed, by the owner's choice of three.** No add-on says who has a torrent, so the app has to join it to count. Asked whether to count when a film's page opens (as drawn), at a click, or only after Play, the owner chose **the click**: nothing is contacted for a film that was only looked at, and "only from the owner's click" stands. What's new is that a torrent may now be joined without playing or keeping its film, for about eight seconds, to count. `CLAUDE.md` and `torrents` say so.
- **Engine** (`torrents`, `torrent.count`): the torrent is joined in a way that fetches nothing (libtorrent's `upload_mode`: no piece is ever asked for), in an empty folder of its own so nothing of an earlier playing is read through, and left when the time is up. Nothing of the film is written or kept. The answer is the most it found: of those it connected to, those it heard of, and a tracker's own count where one answered. Pressing Play or Keep on a torrent that's being counted ends the count at once and joins the film in its own right.
- **Checked:** the engine's tests, all of them (2,191 pass, 5 skipped as ever), and `ruff` (the count with a stand-in for the torrent library: told to fetch nothing, given its own folder, left afterwards with nothing deleted or remembered; a film that's open counted as it stands with nothing joined; Play ending a count; the same torrent not counted twice at once), the app's tests (130), and the bar pictured in the unseen copy on a made-up film from a made-up add-on answering on this computer only: three ways to play, two torrents with their sizes and a Count button each, one plain file with dashes, in the drawing's order.
- **Not tried:** Count clicked. It joins a torrent, which only the owner's click may do: the first click is the first real run (`docs/KNOWN-ISSUES.md`).

2026-10-11, about 8:30pm. **One add-on set up two ways is kept as two.** The owner's report: adding a second add-on whose address starts the same as one already there (the same add-on, set up for another quality) took the first one's place.

- **Why:** the list told add-ons apart by the id an add-on's manifest gives itself. An add-on that keeps its settings in its address has one id and one name at every address, so the second was taken for the first read afresh.
- **Engine** (`addons.add`): an add-on is now told from another **by its address**. The same address again is still read afresh in its place (however it's written: `stremio://`, capitals in the host's name). Another address is another add-on. So that each can still be asked for, moved, marked and removed on its own:
  - the later one's id in the list is the manifest's id with a mark made from its address (the same each time it's added); the first keeps the manifest's id, so nothing kept under it changes;
  - the later one's name has " (2)", " (3)" after it. A film's page says which add-on a way to play is from, and two called the same couldn't be told apart there. Settings → Add-ons shows each one's address under its name, which is where to see which is which.
- An add-on's mark as adults-only stays with its own address. Lists kept before are untouched.
- **What changes with it:** an add-on that has moved to a new address is now a second entry when it's added there, not a replacement: the old one is taken off with Remove.
- **App:** nothing but a sentence in Settings → Add-ons saying both can be added.
- **Checked:** the engine's tests, with a made-up add-on at three addresses (one id, one name): all three kept, each asked at its own address and named in what it answers; the same address again, written three ways, read afresh in place; ids the same after a remove and an add; mark, move and remove each on its own. No real add-on of this kind was added or asked. All of the engine's tests pass (2,192, 5 skipped as ever), and the app's (130). In the unseen copy, with a made-up add-on answering at two addresses on this computer only: Settings → Add-ons listed both, the second as "Server A (2)", each with its own address under it; and a film's page had a bar from each, with the way to play that address gives.

2026-10-11, about 9pm. **At most three ways to play of each quality.** The owner: with many add-ons the same film can be offered in 1080p twenty-five times, and it shouldn't be twenty-five lines; show the one from the add-on highest in the list, then the second's and the third's.

- **App** (a film's or an episode's page): for each quality (4K, 1080p, 720p, and the ones that don't say), at most three lines. Which three goes by the owner's order of add-ons in Settings → Add-ons: the first one each add-on gives, from the top of the list down. If fewer than three add-ons have that quality, the higher add-ons' second ones fill the three. The lines stay in the order they had.
- **Show All** (my addition): when anything was left out, a line under them, "Show All 16", lists every one, and "Show Fewer" goes back. Its tip says how the three were chosen. Without it a way to play that was left out couldn't be reached.
- The choosing is in the Kit (`StreamsAnswer.shortlist`), tested there. The engine is unchanged: it still gives the app every way to play.
- Moving an add-on up or down in Settings → Add-ons changes which ones are shown, which is the point of the order.
- **Checked:** the app's tests (132: four add-ons with the same film, the three highest chosen; one add-on alone giving its own first three; twenty-five add-ons giving three lines; a quality with three or fewer untouched), and in the unseen copy with four made-up add-ons on this computer only, each offering the film three times in 1080p and once in 4K: six lines of sixteen, one in each quality from each of the first three add-ons; Show All clicked, and all sixteen listed. **Not tried by hand** in the owner's app.

2026-10-11, about 9:30pm. **The count was wrong, and is put right.** The owner ran the first real counts and asked why the seeders and leechers read before pressing Play were hugely different from the ones a minute into playing. The engine's log of their counts (numbers only) showed it at once: "7 with all of it, 2045 others", "4/781", "0/163".

- **What was wrong (mine).** Two things, both in how the numbers were reckoned, not in the torrents:
  - **A count took every peer the engine had merely heard of for a leecher.** In a few seconds it hears of hundreds or thousands of others in a popular torrent and has asked almost none of them what they have, so nearly all landed under "leechers". Whether such a peer has the whole film isn't known until it's been asked.
  - **A film that was open was counted another way:** only those it was connected to. So the same torrent read "7/2045" before and something like "40/5" a minute in.
- **Now one reckoning for both** (`torrents.who_has`): a tracker's own count where the torrent has a tracker and it answers (the figures a torrent's page on the web shows), else those the engine has met, seeds and others apart. A peer only heard of isn't counted. A count now asks the torrent's trackers for their figures as soon as it joins. `torrent.status` gives the same pair for a film that's open (`swarm_seeds`, `swarm_peers`), and the film's page shows that; the player's own line still says who it's fetching from.
- **What will still differ, and why:** for a torrent with no tracker, a count has about eight seconds to meet peers and a playing film has had a minute, so the count is the smaller: "at least this many". The numbers' tip says so. With a tracker's figures the two should agree.
- **Checked:** the engine's tests, all of them (2,192 pass, 5 skipped as ever; the owner's own case among them: seven seeds, nine met, two thousand heard of, reads 7/2), `ruff`, and the app's tests (132). **Not seen:** the corrected numbers on a real torrent. That's the owner's next click on Count.

2026-10-12, morning. **The upload limit is for once a film has all arrived.** The owner asked whether a film can download without uploading (it could: Settings → Downloads → Upload speed → None, which theirs was on), then said how they mean the setting: "while the item still isn't at 100%, it uses max"; 5, 3, 1 MB/s, Max or None is how much to give back once it's fully here. Asked which of three ways they meant, they chose **send freely until 100%**.

- **Engine** (`torrents`): while any film that's open or being kept is still arriving, libtorrent is told no limit; once every one is all here, the owner's choice holds. Looked at again every two seconds and whenever a film is joined or the setting changes; libtorrent is told only when the answer changes.
- **What this changes for a setting of None:** until now None meant nothing was ever sent. Now a film sends parts on while it arrives, and nothing more once it's here. That was put to the owner in the question, in those words.
- **How long "once it's here" lasts:** only while the film stays open. A kept film leaves its torrent as soon as it's saved, as before; nothing stays joined to give back afterwards.
- **App:** the note under the setting, and the line under a film's ways to play, say so.
- **Checked:** the engine's tests, all of them (2,193 pass, 5 skipped as ever), `ruff`, and the app's (132) (nothing open: the limit; a film arriving: no limit, also on None; all here: the limit, and on None nothing; a second film arriving beside a finished one: no limit until it's here too). **Not measured** on a real film, like the limit itself.

2026-10-12, a little later. **A switch under the upload speed: "Once a download is complete, move upload speed to 0 MB/s".** The owner asked for it as an option of its own, toggled.

- **App** (Settings → Downloads): the speed is now Max, 5, 3 or 1 MB/s, and "None" has left the row to become the switch under it. With the switch on, nothing more is sent once a movie is all here, and the speed is greyed; switched off, the speed last chosen is back. The note under them says what each does, and that a movie still arriving is sent on freely either way.
- **The engine is unchanged:** its one setting still has `none`, which is the switch on. The speed to go back to is kept by the app (`torrentUploadSpeed` in its own settings), since the engine has nowhere for it while it's on `none`. The reckoning of which speed to show is in the Kit, tested there.
- The owner's setting was on None, so their switch comes up on, with Max as the speed to go back to.
- **Checked:** the app's tests (133), and in the unseen copy on a scratch profile: with the engine on "none", the switch on and the speeds greyed; with it on "3", "3 MB/s" picked and the switch off. **Not clicked by hand**, and like the limit itself not measured on a real film.

2026-10-12, midday. **Full screen and back with a film open: a second a step, now 17 thousandths.** The owner: the app is extremely slow when a video is double-clicked to the whole screen, and again coming back to a window.

- **Measured first.** In the unseen copy with a test video playing in the film player, the window resized to the screen's size in twelve steps took **1.1 to 1.4 seconds a step** (thirteen to seventeen seconds in all); with no film open, 15 thousandths. A sample of the app during it showed the main thread waiting for one lock: macOS takes the film's drawing lock each time the film's place in the window changes, and the drawing thread had it nearly all the time.
- **Why it had it:** mpv hands a frame over a little before it's due, and waits out that time inside the call that draws it. The app held the drawing lock around that call, so through the wait too. The lock isn't taken in turn, so the drawing thread kept getting it back ahead of macOS.
- **The fix** (`FilmGLView`): the frame's moment is waited for with the lock let go, then the frame is drawn with the lock held only for the drawing, and mpv is told not to wait again. Nothing about when a frame is shown changes.
- **mpv's header is wrong about a unit** (the rule about outside libraries: check the installed one). `mpv_render_frame_info.target_time` is documented as millionths of a second on `mpv_get_time_us`'s clock; the mpv this app is built with (0.41) gives thousand-millionths on `mpv_get_time_ns`'s. Taken at the header's word, every frame waited its longest and four in five were dropped (seen in the first try, in mpv's own count). The code now reads it as whichever clock it's near, and waits for nothing if it's near neither.
- **Checked,** all in the unseen copy with the same test video: resizing with the film open, **16 to 17 thousandths of a second a step**; mpv's own count over the whole video, with the drawing as it was and as it is: no frame dropped and sound and picture 0.000 s apart, both times. The app's tests pass (133).
- **Not seen:** the owner's own double-click on a real film, on the real screen (the unseen copy can't take the screen). And this is the film player only: a channel's video or a song's video goes to the whole screen another way, which wasn't measured here.

2026-10-12, afternoon. **The bar across the top of a full-screen film is never shown.** The owner: going to full screen "it still has that long rectangle on the top of the screen for a few seconds... it disappears, but it shouldn't be there to begin with", and that they'd raised it three to five times.

- **What it is:** in full screen macOS keeps a window's top bar in a small window of its own, across the top of the screen. With the bar's buttons taken away for a film, that window is left as an empty strip. The mend of 7 October made it see-through once full screen had been reached.
- **Why it still showed** (measured on the real screen with a test copy and a new check, `MUSICORG_BENCH`'s `windows`, which writes out every change to the app's own windows): macOS makes the strip's window about half a second before full screen is reached, out of sight; shows it at the moment full screen is reached; and **a twentieth of a second after the app made it see-through, makes it solid again**. It then stayed until the app asked a second time, half a second later, or later still when the app was busy: before this morning's fix a film held the app up for seconds on the way to full screen, which is the "few seconds".
- **The fix** (`AppModel.tidyFullScreenTopBar`): what's in the strip's window is hidden, not the window made see-through. macOS leaves that as it's put, and the window has no colour of its own, so it draws nothing. And it's done as soon as macOS makes the window (looked for sixty times a second from the moment full screen begins), half a second before it's ever shown.
- **Only in the Warm Look**, which is the owner's: in the native look that window draws nothing in the first place, which is why checks in a test copy's fresh settings never saw the strip. A check of this is run with `-appLook warm`.
- **Checked** on the real screen, test copy in the Warm Look, the strip's own window pictured by itself twenty times a second: left alone, **67% of it is drawn** for as long as the film has the screen; with the fix, **0%** from the first picture (a hundredth of a second after it's shown) to the last, into full screen twice.
- **Not seen:** with the owner's own eyes in their own app; and a song's video or the visualizer given the whole screen, which goes the same way through the same code but wasn't run (the test copy has no song with a video).
- New checks for a developer: `MUSICORG_BENCH`'s `fullscreen` and `windows`, in `Bench`.

2026-10-12, afternoon. **Space, and the arrows, work a film.** The owner: "when playing a movie/tv show/video, space bar should pause/play, the arrow keys should lower/raise volume, and the side keys should skip forward and back."

- **Space did the wrong thing in a film:** it was taken by the music player's own space bar before the film's Pause button could have it, so it started or paused the music under the film. Now, while a film is open, it pauses and plays the film.
- **The arrows** (`PlayerKey` in the Kit, tested there): up and down move the sound a twentieth; left and right go ten seconds back and on, never before the start and never onto the very end. Held down, an arrow carries on; the space bar doesn't flip back and forth.
- **When they're the player's:** while a film is open (films, episodes, any video file: it has the whole window), and while a video or the visualizer has the whole screen. **Not** for a video playing inside the window: there the arrows still move through the lists and the sidebar, as they always have, and space plays and pauses as before. With ⌘, ⌥, ⌃ or Shift held a key is left alone (⌘→ is still Next Song), and so is typing in a field, a sheet and a file panel.
- A key that worked the player brings its controls up for three seconds, as moving the mouse does, so the sound's bar or the film's is seen to move.
- **Checked** in the unseen copy with a test film (`MUSICORG_BENCH`'s new `key=` and `film`): space paused it and played it again and the music stayed off; up raised the sound; right went on ten seconds, left back, and right pressed past the end stopped a second short of it; with no film open, down and up still moved through a song list. On the real screen, in full screen: space and right worked the film. **Not run:** the arrows on a song's video or the visualizer on the whole screen, and a real keyboard (the presses were made up by the app's test walker).
- My choices, the owner's to change: ten seconds each way (the buttons on screen are ten back and thirty on), and a twentieth of the sound a press.

2026-10-12, evening. **"Keep" is "Download"; a bigger Customise Home; channels' pictures that had gone.** Three of the owner's list of that evening.

- **Keep → Download.** On a film's ways to play the button is **Download** and **Stop Downloading**, and the lines about it say "Downloading: 34% here", "Downloaded to your Movies folder as…", "Couldn't download it". The engine's two messages that reach the screen changed with them. Only the words: the code, the RPC methods (`torrent.keep`, `torrent.stop_keeping`) and the contract still say keep, and nothing about what's fetched or where it goes changed.
- **Customise Home is bigger:** 720 points wide and as tall as the screen has room for, up to 980 (it was 560 by 640, and with twelve rows on the page only about eight of the rows that could be added were in sight).
- **Channels' pictures.** The owner: in Video Finder's channels, many of the pictures never appear. Measured: of the first 96 channels the channels add-on lists, **63 pictures' addresses answer "not found"**. The add-on's list ends in 2023, and a channel's picture has a new address whenever the channel changes it. Now a channel's card whose picture can't be had (gone, or never given) asks for the channel as it is today (`channel.videos` with `limit` 1: one request, through the one gate and its limiter, one channel at a time, the card on screen first) and the picture's address is remembered by the app on this Mac (`ChannelPictures` in the Kit: the newest two thousand), so each channel is asked about once. A channel's own page remembers its picture too, having read it anyway.
- **Checked:** in the unseen copy, with three made-up channels followed in a scratch library, a picture server on this computer and recorded answers: the channel whose picture had gone and the one given none both showed today's picture, the one whose picture was there kept it and wasn't asked about, and each address was asked for once. The count of 63 in 96 is from the real add-on's list.
- **Not tried:** against the real service (the unseen copy never is), so how long a page of sixty missing pictures takes to fill is reckoned, not seen: about a minute and a half at the limiter's pace, once. Downloads and searches share that pace while it does.

2026-10-12, evening. **Home: Continue Watching plays from where it was left, and rows for what hasn't been watched.** Two more of the owner's list.

- **Continue Watching.** A click on a movie or a series there opened its page; a channel's video already played. Now a movie or an episode **plays at once, from where it was left**, the way it was played before: the way to play (the add-on's stream: an address, or a torrent's hash, file and trackers) and the name it was played under are remembered with what was watched (`WatchHistory.Entry.stream`, `playName`; kept by the app on this Mac, as that list always was), and the film player opens a film where it was left already. One watched before this was remembered, or with nothing playable, opens its page as before; **Open Its Page** is in the card's right-click menu. Recently Watched still opens the page.
- **For a torrent this is the owner's own click on that film,** the same as Play on its page: the torrent is joined again for it. No promise about torrents is wider for it (CLAUDE.md says so now).
- **Rows for what hasn't been watched** (Customise Home; none is on the page until it's switched on): **Movies You Haven't Watched** and **Series You Haven't Watched** are the ones given a heart and not watched past a quarter (`WatchHistory.isBegun`, the owner's 25% mark; a quarter exactly isn't past it). **Videos You Haven't Watched** is the newest videos from the channels followed, without the ones watched past a quarter: a video has no heart of its own, so the channels followed stand in.
- **Checked** in the unseen copy, replaying recorded answers, with a half-watched test film and two hearted ones put in its own records: Home showed the half-watched one under Continue Watching with its bar at half, and only the other under Movies You Haven't Watched; a click on the Continue Watching card opened the film playing at 21 seconds of 40 (it was left at 20).
- **Not tried:** a real film from an add-on or a torrent (an add-on's address may have lapsed by the time it's clicked again: the player then says it couldn't be opened, and the page is a right-click away), a series' episode, and the videos row against real channels.

2026-10-12, evening. **Where the bar across a full-screen film still came from; the ✕ in the top left corner; the sound-track and subtitle menus say what's chosen.** The owner, with last night's mend in the build they were using: "the bar on full screen is back, it does disappear but its still there for a second. Tell me where it comes from?"

- **Where it came from: macOS's own picture of the window growing.** Last night's mend hid the strip itself (macOS's window for the top bar in full screen), and that held: measured again today, none of it was drawn at any moment. But while a window grows into full screen, macOS covers the screen with **a picture it makes itself, of where the window is going**, and shows that for the 0.85 seconds the growing takes. In the Warm Look it painted the title bar into that picture, as a band of the window's colour across the top of the film. A picture of the strip isn't the strip: nothing done to the real one could reach it, and it went when the picture did, which is the "second" the owner saw.
- **Measured** on the real screen (`MUSICORG_BENCH`'s `windows`, which now also says what's across the top of that picture, and saves small copies of it with `MUSICORG_WINDOW_SHOTS=<folder>`): the picture's top band was at brightness 15 where the film just under it was at 47; in the native look, 44 beside 46 (no band). Of the Warm Look's three window settings it was the see-through title bar that made macOS paint it.
- **The mend:** while a film, a video or the visualizer has the window, the title bar is macOS's plain one from the moment full screen begins (`AppModel.plainTitleBar`), which macOS leaves out of its picture; it's the look's again when full screen is left, or when the film is shut in full screen. After: 42 beside 47 as the picture fades in, 47 beside 49 when it's whole.
- **A video's or the visualizer's Full Screen button had the same band for another reason:** full screen began in the same instant as the button's click, before the picture was over the window and the top bar's buttons had gone, so macOS's picture was of the page with its top bar. Full screen now begins a tenth of a second after the click. Measured: 6 beside 0 before (a band over a black screen), 0 beside 0 after.
- **The ✕ is in the top left corner** (the owner: "the X appears in the top left, not the bottom left"): a round button, a little way down from the corner so that it's clear of the window's own three buttons in a window, and of the edge the menu bar comes down from in full screen. A film's Close has gone from the bottom left. A video or the visualizer on the whole screen has the same ✕ (it leaves full screen; Leave Full Screen is still at the bottom right), with the song's name beside it, **and the dark band that ran across the top behind that name is gone**: nothing runs across the top of a full screen now.
  - The ✕ lies under macOS's hidden strip in full screen, which is why a button up there didn't work on 2026-10-03. The strip now lets clicks through while it's hidden. Measured in full screen: a press on the ✕ lands on the app's window.
- **Sound Track and Subtitles** (the owner: "make sure if there are subtitles or different audio tracks, they appear to be selected. only if there are subtitles or audio tracks to pick from"): each menu is in the film's controls only when there's something to choose (two sound tracks or more; any subtitles), and its button now **says what's chosen** ("Sound: English", "Subtitles: Off") instead of being a bare icon. Play and pause stay in the very middle whatever is beside them.
- **Checked:** a test film with two sound tracks and two sets of subtitles showed both menus, saying "Sound: English" and "Subtitles: English"; a film with one sound track and no subtitles showed neither. Seven runs on the real screen in the Warm Look for the band (a film into full screen and out, shut and opened again there; a picture into full screen and out).
- **Not tried:** the menus opened by a hand (the unseen copy can't open a menu), and the pointer at the very top edge in full screen, where macOS brings down its own menu bar: that's macOS's, and the ✕ is placed clear of it.

2026-10-12, evening. **Back is a solid button; the arrow keys work everywhere.** Two more of the owner's list.

- **Back** (the owner: "you need to click exactly on the line, make it a solid button"): on a channel's page, a film's or a series', a found playlist's and an artist's, the way back was a bare arrow, and only the arrow's own thin strokes took the click. It's one button now on all five, `BackButton`: a rounded "‹ Back", every part of it a place to click, and it answers the click that brings the app forward too (it's harmless). Checked in the unseen copy: a click near its right-hand end, well off the arrow, went back to the list.
- **The arrows** (the owner: "Arrow keys function everywhere, on every video, song playing (skips, adjusts volume), on a homepage (allows for the user to switch through whats on the window)"). Until now they were the player's only while a film was open or a picture had the whole screen. Whose they are is reckoned in the Kit (`ArrowKeys.owner`), in this order:
  - A field being typed in, a sheet or a panel keeps its keys.
  - While the picture is what's looked at (a film open, a video or the visualizer on the whole screen, **or the player's own page showing**), all four are the player's: left and right go ten seconds back and on, up and down move the sound.
  - A list on the page that has the keyboard (a song list after a click on a row) keeps up and down, which move through its rows; left and right, which a list has no use for, go back and on in what's playing.
  - **On Home the arrows move a highlight from card to card:** left and right along a row and on to the row's next cards, up and down to the nearest row that has cards (scrolling to it), **Return opens the card** as a click does, and Esc takes the highlight off (`CardFocus` in the Kit, `CardKeys` in the app). No highlight is drawn until an arrow is pressed.
  - On any other page, **whenever a song or a video is in the player, the arrows are the player's.** With nothing playing they're left alone, and move through the sidebar as macOS has them.
- **A change to what was there:** with a song playing and the sidebar holding the keyboard, up and down used to step through the sidebar's rows; they move the sound now. Going through the sidebar by key still works when nothing is playing, and carries on past Home without being caught by its cards (right steps into them).
- ⌘← and ⌘→ are still Previous and Next Song; the arrows alone go ten seconds, as in a film.
- **Checked:** ten new tests of whose the arrows are and where the highlight goes. In the unseen copy, on a Home with made-up rows: down put the highlight on the first card there was, right twice took it to the third, down went to the row under, up came back, Esc took it off, and on Songs the arrows weren't Home's any more. A film's keys work as before (ten seconds on, the sound up two steps, space pauses).
- **Not tried:** the arrows with a song playing (the unseen copy never plays one: it would take the media keys from the app in use); that path is the film's own, with the music player in the film player's place. Return on a highlighted card, by hand.

2026-10-12, night. **Settings is one page in the owner's five groups; "plugins"; terms and a privacy policy; the next episode plays by itself, behind a switch.** The owner's answers to what was asked on the 12th: "settings: Profile first - Player, Plugins, Sync - Move lyrics here, General", "make it a settings switch. for autoplay.", and "You can add a basic terms and privacy policy that what this app is used for doesnt fall back to the developer, any irresponsible use is solely on the user." (UI language: "can wait for another day".)

- **Settings.** One page that scrolls, the groups named down the left: a click on a name goes to that part, and the name of the part in sight is the one marked. In the owner's order:
  - **Profile:** the profiles and their sign-ins, then Deleted Items.
  - **Player:** what was Play Options, with the new switch for the next episode at its top.
  - **Plugins:** what was Add-ons, then Downloads (where downloads go, the day's limit, quality, the Movies and Videos folders, conversion, upload speed).
  - **Sync:** what was Sync, then **Lyrics**, moved here at the owner's word.
  - **General:** App Layout (it was under Profile), Terms of Use, Privacy.
  - The app's own sentences that send the owner to a section say the new names ("Settings → Player", "Settings → Plugins → Downloads", "Settings → Profile → Deleted Items", "Settings → General"). A page that opens Settings at one part (Import Playlists → Spotify) still does.
  - **Measured** (the unseen copy, a debug build): opening Settings the first time keeps the app busy 0.55 s, once; going from group to group 0.03 to 0.28 s the first time each is made and less after; coming back to Settings from another page 0.1 s. Each part is made when it's scrolled to: with all five groups made at once the first opening took 1.03 s. Before, a section was made when its name was clicked (a quarter of a second each, the first time).
  - Deviation from `CLAUDE.md` as it stood ("the sections of Settings are kept … by the Settings page"): it's one page now, and CLAUDE.md says so.
- **"Plugins".** The owner's word for an add-on. The app's own sentences say plugin (Settings, the Finders' empty pages, a film's ways to play), and the engine's sentences are reworded as they arrive (`Wording.plugins`), as "YouTube" is. The engine, its API, `addons.json` and the protocol they follow keep the word add-on, and so do these docs when they mean the engine's side.
- **Terms of Use and Privacy** (`Legal` in the Kit; Settings → General; `docs/TERMS.md`, `docs/PRIVACY.md`, word for word the same, held together by a test). Five short parts each, in plain words. The terms: the app supplies no media itself; what's searched for, played, downloaded, kept and shared, and which plugins are added, is the user's to answer for; a plugin is someone else's; no warranty; using the app is accepting them. The privacy policy says what the app really does: the developer collects nothing; the library, records and sign-ins stay on the computer; what leaves it is what a request takes (the service or plugin asked sees what was asked for and the internet address; a torrent's other people see the address); sync is off until switched on and stays on the home network. **They're a plain-words draft, not a lawyer's work**, and the owner was told so: words like these set out who answers for what, but can't by themselves take the law's own answer away.
- **The next episode by itself** (Settings → Player → "Play the next episode when one ends", **off as standard**). When an episode of a series plays to its end the next one starts, by the owner's rule: **the same quality from the same plugin; failing that, the next plugin in their list that has that quality; failing that, the film is shut and the episode's page opens with its ways to play, to ask.** Which episode is next (the next in its season, then the next season's first; never a special, never one that isn't out yet) and which way is taken are reckoned in the Kit (`NextEpisode`); the film player says when a film has reached its end (`FilmPlayer.onEnded`); and an episode played again from Home's Continue Watching leads on in the same way (`WatchHistory.Entry.episodeId`, `source`).
  - **A change to a promise, made at the owner's word:** a torrent was joined only from the owner's click on it. With this switch on, the next episode's torrent is joined with no click. The switch is the owner's standing word for that, and its note in Settings says so in those words; CLAUDE.md records the exception and its limits. With the switch off nothing is joined that wasn't clicked, as before. The torrent of the episode that ended is left before the next is joined (unless it's the same torrent: a season in one).
- **Checked:** eight new tests of which episode is next and which way is taken, two of the terms. In the unseen copy with a made-up series of three nine-second episodes served from this computer by two made-up plugins: with the switch on, episode 1 played from the first plugin in 1080p was followed by episode 2 the same way, then episode 3 (which the first plugin had only in 720p) in 1080p, and nothing after the last; with neither plugin having episode 3 in 1080p, the film shut and the series' page showed "Where to Play S1 E3" with episode 3 picked; with the switch off, the film stayed on its last frame. Settings pictured at the top of each group, each name marked in its turn.
- **Not tried:** the next episode from a real plugin or a torrent (nothing here joins a real torrent but the owner's own click, or now their switch); the switch itself clicked by hand.

2026-10-12, night. **SoundCloud, the second place music comes from, with a converter.** The owner, to what was asked on the 12th: "Soundcloud yes, comes from youtube and soundcloud, provide a converter so all songs end up as the same format." Three standing rules change with it, each at their word; CLAUDE.md, the contract (section 3) and `ENGINE_API.md` record them.

- **Nothing new is installed.** The yt-dlp the engine already uses reads SoundCloud. Checked against the installed version (2026.09.27) with one live search and one track read: a search is `scsearchN:<words>`; a track is `https://api.soundcloud.com/tracks/<number>`; an entry has `id`, `title`, `uploader`, `duration`, `view_count`, `timestamp` and `thumbnails` (the 500-pixel square is `t500x500`). **The formats on offer differ from what was expected:** the track read had only 128 kbps MP3 (`http_mp3_1_0`, `hls_mp3_1_0`); the track downloaded for the check below was offered AAC too, at 96 kbps (`hls_aac_96k`). SoundCloud's "original file" needs a sign-in, and isn't taken.
- **The engine** (`youtube`, the one gate: rule 8 now says "and to SoundCloud"). A SoundCloud track's id is **`sc:` and its number**, taken wherever a video's id is:
  - `search.soundcloud` (new; `youtube.soundcloud_search`): tracks in the Candidate shape. The artist is who uploaded it; there's no album and no explicit mark, so a child's profile is given none.
  - `youtube.stream` gives a SoundCloud track's MP3 to play.
  - A `download` plan takes it: downloaded through the throttled queue like every download, counted in the day's limit, tagged `MUSICORG_SOURCE` `soundcloud` (a new enum value), with its own picture as its cover (it has no album) and lyrics looked for by name as for any song. It's a download in every list and rule that asks (`tags.DOWNLOAD_SOURCES`): Discover → Downloads, Delete, what's shared with a phone as a download.
  - YouTube Music is never asked about a SoundCloud track (`get_track`, `get_lyrics` answer None for one), and SoundCloud turning a request away is an ordinary failed download: it never pauses the queue as YouTube's refusal does.
- **The converter (rule 6's one transcode).** A SoundCloud download is left as **AAC in M4A, the library's one format**: SoundCloud's own AAC, where it has one, is repackaged and not re-encoded; an MP3 is converted to AAC at 160 kbps. yt-dlp does it with its own ffmpeg step (`FFmpegExtractAudio`, `m4a`) inside the job's `_Staging` folder, so no new writer exists (rule 3 is as it was). What doesn't come out as AAC in M4A goes to review (`soundcloud_not_converted`, a new review reason) and isn't kept. `MUSICORG_SOURCE_FORMAT` is what SoundCloud delivered, so a converted file says so. **Said plainly to the owner:** converting an MP3 can't add anything to it and loses a little, for good; it's the price of one format. Nothing else is converted: not a YouTube Music download, not a rip, not a file already in the library.
- **The app.** Music Finder's search has a choice beside the search box, **Music Service | SoundCloud** (`MusicSearchSource`, remembered; changed with a search on the page, the search is run again there). SoundCloud's results are the same rows: Play, Queue, Download, plays and length; no Artist button (who uploaded a track isn't an artist the Artist page would know). A SoundCloud download is listed under Discover → Downloads like any other (`Track.isDownload`).
- **Checked.** Fifteen new engine tests and two in the Kit; the whole engine suite (2,207) passed before the cover was added, and the tests round it after. **yt-dlp's own conversion was run for real on files made in the test, with no network:** an MP3 came out as AAC in M4A of the same length with nothing else left in the job's folder, and an AAC file came out with its sound unchanged (the decoded audio's hash is the same). **One real track** (Creative Commons, 9½ minutes) went through the real plan and queue into a scratch library: one file under its uploader's name, tagged `soundcloud`, `sc:<number>`, `hls_aac_96k`, 96 kbps AAC, nothing left in staging. In the unseen copy, replaying the recorded search: the choice beside the box, and five results listed with Queue and Download.
- **Not tried:** a SoundCloud track played in the app (the unseen copy never plays one), a track that's MP3-only downloaded from SoundCloud itself (the conversion was proven on a local MP3), and a download clicked in the app.
- **For the owner to know, or decide:** (1) some tracks arrive as 96 kbps AAC, SoundCloud's own, kept as it came: under the 100 kbps a YouTube Music download must reach, and taken ahead of the 128 kbps MP3 because it isn't converted. Say if the MP3, converted, should be taken first instead. (2) SoundCloud's terms allow downloading only where the uploader switched it on; this takes any track's stream, which the owner chose knowing it (asked on the 12th). (3) SoundCloud tracks are named as their uploaders named them ("… | Free Download"); Edit Details mends one. (4) Discover's picks, Covers & Remixes and imports still look only at the music service.

2026-10-12, late. **Export and Import, under Settings → Profile.** The owner, to what was asked on the 12th ("It lets the engine write a copy of the library outside the library, which is a rule change: yes?"): "yes allow for a rule change." CLAUDE.md (rule 2's exceptions) and the contract (section 1) record it.

- **An export** is one new folder, in a place the owner chooses (a drive, a folder), holding what they tick: **Music** (the library's songs, with their covers and lyrics, as they lie), **Videos** (saved music videos, and the videos kept outside the library), **Movies and series** (the kept films, with their `Series` and `Anime` folders), **Playlists, favourites and listening** (the library's `state.json`), and **Settings and plugins**. `export.json` in it says what's inside, and is written last: a folder without it is an export that didn't finish.
- **No sign-in is ever in an export.** Not `accounts.json`, not the paired devices. A plugin set up the owner's own way has that set-up in its address, which can hold a key: its address is left out, and it's named (in the page before exporting, and in `export.json`) as one to add again by hand. Of the app's own settings only a named list travels (`SettingsCarrier` in the Kit): never the switch that shares the library with devices, never the profiles' folders; and what's been watched goes **without the way each film was played** (an address a plugin's set-up may have written a key into). A test writes a made-up key in each of those places and looks for it in every file of the export.
- **Where it may be written** (`fileops.make_export_folder`, `fileops.export_file`, the only writers of it): always a new folder (` (2)` if the name is taken), never inside the library or a source folder, never overwriting, each file whole or not there (a temp file beside it, renamed). The library is only read. Not journaled: no library file changes.
- **An import** brings an export into the profile in use. The export is a source: only read. **Songs** come in by `copy_in`, in one batch of a new kind, `import`, that undo takes back; a song the library has already (the same `MUSICORG_ID`) is left out, so importing twice adds nothing. A cover or lyrics file comes only where nothing of its name is there. **Films and videos** go where kept ones go (`keep_media`, from the export folder); one of the same name and size is left. **Records are taken only by a library that has none of its own**: nobody's playlists, hearts or plays are written over, and the page says to import into a new profile to have a profile exactly as it was. **Plugins** the owner doesn't have are added to the end of their list. Before anything is written the page says what would come (`dry_run`).
- **The engine:** module `transfer`; `profile.contents`, `profile.export`, `profile.import`, `profile.transfer`, and the notification `profile.transferred`. An export or import runs on a thread of its own, one at a time, and says how far it has got (a few thousand songs are minutes of copying).
- **The app:** Settings → Profile → **Export and Import**: the five tick-boxes with what each amounts to ("1,013 files · 4.2 GB"), Export… (asks where), Choose an Export… (says what it would bring, then Import Into "<profile>"), a bar while either runs, and how it ended (Show in Finder for an export).
- **Checked:** eight engine tests (what an export holds; no key anywhere in one; never inside the library; `export_file` keeping to its folder, never writing over, and leaving nothing when a copy fails; a whole export brought into a second library with its songs indexed, its records, its films in their folders, a second import adding nothing, and undo taking the songs back out; a library with records keeping its own; only a whole export of this format read; one at a time), one over RPC, four in the Kit. The whole engine suite, 2,216, passed. The page pictured in the unseen copy with a scratch library: the counts, and the made-up plugin with its own address named as left out.
- **Not tried:** an export or import clicked in the app (the folder chooser can't be worked unseen), a library of real size (the time it takes is reckoned, not measured), and a drive that fills up part way (the copy that fails leaves no half file, tested; the export folder is left without its `export.json`, and the page says why).
- **Left for later, and said to the owner:** an import can't yet make the new profile for you (make it first, then import); the engine's own settings (the day's limit, the folders chosen for films) don't travel; and undo takes back the songs an import brought, not the films or the records.

2026-10-13, evening. **A song that wouldn't play on a busy Mac; a search of everything; a green check on what's been watched; Terms and Privacy behind buttons.** The owner's four notes after a day with last night's build.

- **"…can't be played from the service: … The deno at … can't be used: it didn't answer within 20 seconds. Install it with `brew install deno`…"** (the owner's picture, reported as a fault playing from SoundCloud). The song's id in it is a YouTube one, and nothing was wrong with deno: **the Mac was too busy to start it.** Measured while looking: the load average was 96 (later over 300: another project's Xcode build and an iPhone simulator), and `deno --version`, a fifth of a second on a quiet Mac, took 10.6 seconds. Three faults of the engine's made that into a song that wouldn't play:
  - **Every look-up at YouTube ran `deno --version` first**, and every download `ffmpeg -version` too, each allowed twenty seconds. A copy found usable is now remembered for as long as the engine runs and its file is unchanged (`tools.require`); one that can't be used isn't remembered, and is tried again next time.
  - **SoundCloud was made to wait on deno, which it doesn't need** (it's YouTube's helper). A SoundCloud search, play or download no longer asks for it at all.
  - **The message was wrong twice over.** It told the owner to install a program that's installed; and because the install hint has `curl -fsSL` in it, the error sorter read "ssl" and called it "failed on the network". A helper that's too slow to start now says so: "This computer is very busy just now … Try again in a moment", with nothing about installing; a helper that's missing is said as itself (it's worked out before the request joins the limiter's line, so it's never taken for YouTube turning a request away).
  - **Checked for real:** a SoundCloud track looked up for playing gave an https address that answered with `audio/mpeg`, partial content, an MP3's first bytes: what the app's player needs. Still not heard by anyone: say if a SoundCloud song won't play now.
- **A search looks through everything** (the owner: the search "needs to expand … it searches the whole database … it needs to be able to bring in all the avengers"). Movie Finder, Series Finder and Anime Finder searched only the list that was chosen, and a list that takes no search (New, Best Rated) had no search box at all. Now the box is always there, wider, and says "Search all movies"; a search asks **every plugin** (`addon.search`, new; module `addons`), whichever list or genre is showing, and puts what they find together, each title once, in the owner's order of plugins.
  - **Why "avengers" was short, measured:** the film-details plugin gives a search's best sixteen and no more, whatever page is asked for. So each plugin is also asked once more with "the" before the words, and of that answer only titles with every word of the search in their name are added. **For real, with the app's own four plugins: 23 movies for "avengers" where there were 16**, and 10 series. A plugin decides how many it gives: with the owner's other plugins asked too, there are more. The Finder kept apart searches its one list, as before.
- **Watched** (the owner: "a list of have watched movies, series, if you've watched anything … a green check on the top left corner of the image"). A movie or series played from its page, however far, has **a green check in the top left corner of its picture** wherever its card is shown (the Finders, Home, a search), and Movie Finder's and Series Finder's list menu has **Watched** at its end: what's been watched, the latest first (`WatchHistory.hasWatched`, `watched`). It's what Home's Recently Watched already remembers, on this Mac; nothing new is kept. **The owner wasn't asked where the list should go**: the list menu was the place that changed no screen's layout. It can move when their drawing of the sidebar's Watched arrives.
- **Terms of Use and Privacy** (the owner: they "shouldn't be displayed like that", but a button that "opens a small window that you can read"). Settings → General → Terms and Privacy is two buttons now, each opening its words in a small window with Done. The words are the same (`Legal`, `docs/`).
- **Settings:** at the very end of the page the last group's name (General) is the one marked; its heading can't come up as far as the others'.
- **Checked:** engine tests for the remembered helper (asked its version once in three look-ups; a copy written over is looked at afresh; a bad one isn't remembered), the too-busy message, SoundCloud with deno unusable (plays and downloads; YouTube says the helper's own message and the limiter counts no failure), and the search of every plugin (two tests); a Kit test of what's been watched. In the unseen copy: the green check on a watched film's card, the wide box "Search all movies", the two buttons, General marked at the page's end.
- **Not seen:** the small window itself (the unseen copy's click didn't open it, as with other buttons of macOS's own in a window that isn't in front), a search typed in the app, and the Watched list with real films.

2026-10-14, before dawn. **A series from one torrent: the picture that broke up while an episode arrived, and "play next" that played the same episode again. Subtitles on the picture. The Watchlist.** The owner's notes after an evening of watching, and a second message while the work was under way.

- **The picture broke into pink and purple while an episode was arriving, and played cleanly once it had all arrived** (the owner: "I think it's an issue when the video is nearing download completion"). **Found, and measured:** the engine waited for libtorrent to say it had a piece (`have_piece`), then read that piece's bytes from the film's file. A piece libtorrent has has passed its check, but its last blocks may still be waiting to be written: read in that moment, the file holds whatever was there before, and the film player was handed that as film. With an open-licence film (Blender's Sintel) played from its torrent through the engine's own player in a scratch cache, arriving no faster than it was read (as an episode does), **one part in 121 that was served wasn't what the finished file holds.** A film that arrived much faster than it was read showed nothing wrong (0 in 495), which is why it had passed before.
  - **The mend:** a film's bytes are asked of libtorrent itself, a piece at a time (`read_piece`, answered in an alert; the engine's session now listens for those and nothing else), and never read from the file while it arrives. The pieces just read are kept in memory (48 MB a torrent at most), so each is asked for once. **After: 0 in 121, twice.**
  - **The same fault could have put holes in a film being downloaded** (it was copied to the Movies folder the moment its last piece arrived). It's copied now only once libtorrent says the film is all on the disk (`flush_cache`).
  - A read never runs past the end of its own file into the next one's bytes (found by the new tests; what the address gave was already cut to length).
- **"Play next" restarted the episode that had just ended, under the next one's name** (the owner: "it restarts the current film, but says its showing the next episode"; and the next one, opened by hand afterwards, "keeps the progress of the previous … and doesn't start"). A season that's one torrent has an episode in each file; asked for the next file of a torrent it had already joined, the engine gave back the address of the file it was joined for. So the same episode played again, the app remembered its place under the next episode's name, and the next episode itself was never fetched.
  - **The mend:** each file of a torrent has its own address (`…/<torrent>/<file's number>`), and a torrent asked for another of its files turns to it (`_Joined.turn_to`): that file is fetched from then on. One that's being kept keeps fetching its own film, and the other is fetched beside it. A player part way through one file keeps that file, whatever the torrent turns to. Checked for real with the same torrent: another file's address gave that file's own bytes, and going back gave the film's.
  - **The next episode, started by itself, starts at its beginning** (`FilmPlayer.open`'s `fromStart`), not where it was left another time.
  - The app asked a torrent "how is it going" in two loops at once after a next episode from the same torrent; now one.
  - **What the fault left behind:** an episode that was "played next" in the last two days may have a wrong place remembered, and open part way through once. Dragging the bar back mends it for good. (Nothing was cleared automatically: the places are the owner's records, and the wrong ones can't be told from the right.)
- **Subtitles** (the owner: they "should be right under the video frame, not at the bottom of the page", in a window; full screen was fine). In a window taller than the film, mpv put them in the black band under the picture: at the very bottom of the window, under the controls. They're drawn on the picture now, along its bottom edge, the same in a window as in full screen (`sub-use-margins` off). Pictured before and after on the real screen with a test film in a square window.
  - Seen in the same picture: in a narrow window, Play was drawn over the sound-track menu (the two had been laid over each other since the 12th). They're side by side now, and what gives way in a narrow window is the empty room, not the buttons.
- **The Watchlist** (the owner: "watch list isnt there", then "watchlist should be on each movie, and series page too, say you click on a tv show, you can add it to watchlist"). The Watched list was there, but in a menu (Movie Finder's and Series Finder's list of lists), where it wasn't found; and what was wanted is a list to add to.
  - **Add to Watchlist** on every movie's and series' page, under its name (On Your Watchlist once it's on; a click takes it off). Not in the Finder kept apart, where nothing is remembered.
  - **Watchlist, a row in the sidebar** under Videos, after Movies: **To Watch** (what was added, movies and series apart, the newest first; a click opens one's page, a right-click takes it off) and beside it **Watched** (what's been played, with the same green checks). Added without a drawing because the list couldn't be found where it was; it can be taken out with Customise Sidebar like any row.
  - The Finders' list menus have Watchlist beside Watched too. It's kept by the app on this Mac (`Watchlist` in the Kit), and travels with an export's records.
- **For checking:** `MUSICORG_BENCH` has `popups` (every pop-up menu's items read out, since a menu can't be opened in the unseen copy: it showed Watched had been in the menu all along) and `shot` (a picture of the window as the screen has it, a film's picture and subtitles included).
- **Checked:** nine new engine tests with a stand-in for libtorrent whose pieces are never on the disk (bytes come as libtorrent holds them; each piece asked for once; a piece that can't be handed over ends the read; the next file of a torrent; one played beside one kept; a part-way player keeps its file; each file's own address over HTTP); the real torrent check above, before and after; a Kit test of the Watchlist. In the unseen copy: Add to Watchlist clicked on a made-up film's page put it on the list, the sidebar's Watchlist page showed it, and the next-episode run with the made-up series still goes 1, 2, 3.
- **Not tried:** a real season in one torrent played in the app from one episode into the next (the engine's half is proven with a real torrent's files; the app's half with a made-up series of plain addresses), and subtitles written in the ASS style, which place themselves.

2026-10-15, late evening. **Watched by the owner's rule, Next Episode, the player that goes back when a film ends, Recommended series and anime, and the calendar's first version.** The owner's notes, with their drawing of the calendar.

- **Watched means nine tenths** (the owner: "only mark it in the sidebar as watched if the latest episode has been watched, or movie from start to 90%. this 10% accounts for credits"). A movie or an episode is watched once it has played to nine tenths of its length, and stays so if it's watched again (`Finished` in the Kit, by its id, with when). A series is watched when its latest episode out has been (`SeriesProgress`: each series' latest episode, learned whenever its episodes are read, by its page, the Watchlist, the calendar or the next episode looked for). The green check on a card, the Watchlist's Watched and the Finders' Watched lists all go by it. What the history already said had been played to the mark was taken in once.
  - Past nine tenths a film isn't in Continue Watching any more, and starts at its beginning when it's opened again (before, the last minute and a half).
- **A check before each episode that's been watched** on its series' page (the owner: "give a checkmark before each series stream if it has been watched"), and a right-click to mark one watched or not, or every episode before it (for a series watched somewhere else).
- **To Watch** is what's on the Watchlist and not watched yet, and a series the owner had caught up with that has a new episode since (the owner: "only add it back to the 'to watch' if there is a new episode that hasn't been watched"), marked NEW EPISODE, on the list or not. The Watchlist reads its series' episodes again when they're six hours old. Anime has its own heading. A movie can be marked watched from its card's menu.
- **Next Episode** in the film player's top right corner, opposite the ✕ (the owner: "add a button ... to go to next episode. can be on opposite side of the X"), once the next episode is known to be out. It plays it by the owner's rule for the next episode (the same quality from the same plugin, and so on), and as a click it doesn't wait on Settings → Player's switch. **The ✕ and Next Episode are solid buttons** that light up under the pointer and press in (the owner: "Give X and that button a solid pressable button"); the ✕ of a video or the visualizer on the whole screen is the same.
- **When a film ends the player shuts** and the page it was opened from is back (the owner: "when a series finishes or a movie ends, it moves it back to the previous page. doesn't keep a black screen"). With the switch on, the next episode plays as before, and the player shuts after the last episode out. Only at the film's real end (its last minute or so, never more than its last tenth): a stream that stops part way is left where it stopped. Found while checking: a short test clip whose stream couldn't be read said "end" at its first second, and the first version of the rule took that for its end.
- **A film's page opened over another kept the other's trailer** (the owner: "it registered the view trailer from the page before it opened the show"). A movie's or series' page opened from Home or the Watchlist, while another was open in the same Finder, was the same page given a new film: until its own details came it showed the last one's trailer, episode and ways to play, and Play there could have played the other film under this one's name. Each film's page is a page of its own now. Found by reading the code; not seen happening.
- **The next episode took over the last one's place in Home's history**: the series' entry kept the earlier episode's progress, and the episode that ended wrote its last place onto the next one's entry as it closed. Neither now.
- **Recommended** (the owner: "Give a recommended section in home. for tv shows and series, anime. which takes your watchlisted watched and recommends shows based on that"). Recommended Series, Recommended Movies and, in a new Anime group of rows, **Recommended Anime**: the popular lists of the three genres met most in what's on the Watchlist, watched and hearted, put together closest to that taste first, without anything already seen, listed or hearted (`Recommending`). Before, Recommended was the popular list of one leading genre, with what had been watched still in it. Recommended Series and Recommended Anime were put on the owner's Home once, after their series rows. Also offered in Customise Home: Popular Anime Now.
- **The calendar** (Videos → Calendar), as the owner drew it: the year over the month's name, the months either side, Monday to Sunday, today ringed in the accent colour, the days of the months either side empty and darker. On each day: the episodes of the owner's series that come out then (hearted, on the Watchlist or watched), on this Mac's own day, and the videos the first eight followed channels put up (asked for on 2026-10-12: "shows when the next episode comes out, or ... your favourite channel uploads"). As many as fit, then "+2 more" with the rest in a small window. A click opens an episode on its series' page with its ways to play showing, or plays a video. Its colours are the look's, not the drawing's purple. The sidebar row was added without a drawing, like the Watchlist's; it can be taken out in Customise Sidebar.
- **Checked:** eleven new Kit tests (nine tenths and staying watched; the history taken in; a series' latest episode, specials and episodes with no day; watched only at the latest; a new episode only for someone caught up; recommendations' order; October 2026 laid out Monday first as drawn; episodes on this Mac's day in Sydney and Los Angeles; the Recommended rows put on Home once; Continue Watching past nine tenths), 191 in all. In the unseen copy with a made-up plugin on this Mac and a silent clip: the calendar, Recommended Series (the crime shows like the owner's first, those on their lists left out), Recommended Anime, an episode's check appearing when it ended, the ✕ and Next Episode on a paused episode, Next Episode playing the next from its start and no Next Episode on the latest, the player shutting at the end back to the series' page, the series moving to Watched after its latest episode, coming back to To Watch as NEW EPISODE once another was out, and the switch playing on to the last episode out and then going back.
- **Not tried:** a followed channel's videos on the calendar (the unseen copy has no followed channels, and they'd be real look-ups); a real series from the film-details plugin; the right-click menus (the unseen copy can't open a menu).

2026-10-16, afternoon. **Import from Stremio** (the owner: "yes build the import from stremio. For Account D. Later we will do the same for Account C"), after their Stremio export turned out to hold one show copied 590 times.

- **Settings → Profile → Export and Import → From Stremio.** Read Stremio shows what the Stremio app on this Mac remembers; Import Into "<profile>" adds it to the profile in use. Stremio's storage (its web page's local storage in WebKit's folder) is copied into a folder of the app's own, read, and the copy deleted; only its Library's two records are read, never its sign-in. Stremio itself is never changed.
- **What's taken:** its Library onto the Watchlist; every episode it has as watched (Stremio keeps a bit for each episode, squeezed with zlib; lined up by the last one watched, in Cinemeta's season-and-number order, specials first); a movie it marks watched (it has its own mark, and counts one played most of the way), or one left past nine tenths; and every title watched into the history, with the episode and the minute it was left at, so Continue Watching has it. Each title's details are asked of the plugins (six at a time) for its episodes, genres and picture. Only titles from Cinemeta and Kitsu: another plugin's own ids and channels are left out, and nothing from a plugin for adults is ever kept here.
- **It adds and takes nothing away.** Titles already on the Watchlist stay where they are; what's already watched stays watched; a title watched here more lately than in Stremio keeps where it was got to here.
- **A film opened for the first time by a way to play starts where it was left another way** (`FilmPlayer.open`'s `otherwiseAt`, from the history): an import brings where, not how.
- The history keeps up to 1,000 titles (it was 200).
- **Found while checking:** the first run lined up 571 watched episodes where Stremio had 1,669: the engine lists a series' episodes newest first, and Stremio counts them in the show's own order. Put in that order, 1,667 line up; the other two are one series the plugins couldn't give episodes for that moment (the import says so, and importing again adds them).
- The privacy policy says so (docs/PRIVACY.md and `Legal`).
- **Checked:** four new Kit tests (the watched-episode record read and lined up past specials added since; Stremio's records and its export read, each title once; an import's plan, left-out titles, watched movies by either mark, where each was left; adding to the history without taking away), 195 in all. With the Stremio app's real storage, into a scratch profile in the unseen copy: 307 on the Watchlist, 1,667 episodes of 175 series and 138 movies watched, 564 titles in the history, 165 to carry on with, in 20 seconds (three minutes the first time, while the plugins' answers weren't cached); the Watchlist and the calendar pictured with them.
- **Not done:** the import into D itself: the owner's own click (it shows what it found first).

2026-10-16, evening. **Home sync with a video app on a phone or tablet: what's watched, both ways, and films** (the owner: "allow [it] to Sync with musicorganizer app Sync. This sync only brings in watchlist, watched, progress of the shows. and anything downloaded. Movies downloaded on the app also get moved over. It adds information, doesnt remove it ... A series watched on the tablet will show it watched on the C account on music organizer"). Asked, they chose: the device lists the Mac's films and they pick which come over; a film downloaded on the device is copied to the Mac and the device keeps its own. The video app is a separate project; the agreement is docs/ENGINE_API.md section 3, "What's watched, and films, for a video app".

- **Engine (`sharing`):** `GET`/`POST /sync/v1/watching` (a device's profile's watching, and the device's own, checked and cut to the agreement's limits and kept for the app in `watching.json`), `GET /sync/v1/films` (the Movies folder's films, fetched with the files request), `POST /sync/v1/uploads` and `PUT /sync/v1/uploads/<id>` (a device's film in parts, carried on from where it stopped, kept in the Movies folder by `fileops.keep_media` under `torrent.keep`'s names, never over a file). These answer a device of **any** profile, whichever profile the app has open; the music's requests still answer only the open profile's. `hello` says `watching` and `films` in `accepts`, and `known`. New Sync errors `not_shared` (403) and `wrong_place` (409). RPC `watching.set`, `watching.sent`, `watching.done`, notification `watching.changed`. New `fileops.write_upload_part` and `write_upload_note`, which write only inside the app's cache's `uploads/`.
- **App:** gives the engine each profile's watching (the open one's whenever it changes, every profile's when sharing starts), and adds what a device sent to the records of the profile it was paired with: the open profile's, or another's where it's put away (`WatchSync` in the Kit). Adds and never takes away: a title not on the Watchlist goes on it, an id not watched is watched, and of two places for one title the later wins. **What the owner takes off a Watchlist, or marks Not Watched, on one side stays so on that side** (`Watchlist.takenOff`, `Finished.unmarked`): otherwise the other side would bring it straight back; the other side keeps its own. A place sent without its title keeps one.
- Settings → Sync and the privacy policy say what a video app exchanges, and that a device belongs to the profile open when it's paired.
- **Checked:** 25 new engine tests (2,253 passed in all; ruff clean); 5 new Kit tests (the owner's example: the computer at episode 2 minute 5, the tablet on to episode 5 with 2 to 4 watched there, end up the same on both). In an unseen copy of the app with scratch folders and two test devices on this Mac (one of the open profile, one of another): both known; D's device's episodes 2 to 4 and its place at episode 5 reached D's records and came back to it; C's device's watching went into C's put-away records while D was open, and C's device saw none of D's; C's device was refused the music list, listed the films and fetched one in part (206); a film sent from D's device in two parts was kept byte for byte in the scratch Movies folder, a part sent from the wrong place was refused (409), and the same film again was `already`.
- **Found while checking:** a place a device sent without its title was kept with none, and so wasn't sent on (the Mac sends only places with a title to open). It now takes the title it knows, or one made from the place.

2026-10-16, night. **A profile showed the last profile's Watchlist and what it had watched** (the owner: "I did a streamio import, on D. But its showing all the watchlists and watched/not watched on C. They should be separate"). The records were kept apart on the Mac all along (C's own two titles, D's 307), but the app read the Watchlist, what's watched, the history, the favourites, each series' latest episode, Home's rows and the channels' pictures only when it opened, and kept them in memory across a switch of profile: C showed D's, and anything C saved (a film watched, the Watchlist page reading its series) would have written D's over C's own. Nothing had been written over: checked in the owner's own records. A switch now reads the next profile's own afresh. Checked in an unseen copy with two scratch profiles, switched back and forth: each shows only its own, and each keeps only its own. New Bench steps `profile=<id>` and `records`.

2026-10-17, evening. **The name Bear Media, the bear, a loading screen, a speed audit, and an engine that's always gone twenty seconds after the app.** The owner's notes, with their logo (a bear holding a ticket with a play button, on a night sky).

- **The name** (the owner: "use that image as the logo. And rename the app to Bear Media"): Bear Media under the icon, in the menu bar, the window and every sentence the app and the engine show, the terms of use and the privacy policy included (dated 17 October). What doesn't change, so nothing is lost: the app's id (`org.musicorganizer.app`, which its settings and records go by), the engine's folders and files, the library, its tags, the signing certificate's name, the repository and the code. `scripts/build_app.sh` builds `app/build/Bear Media.app` and takes the old `Music Organizer.app` away once it isn't open.
- **The bear** (`BearDrawing` in the app): drawn in code from the owner's 256-point picture, its colours and shapes measured off it, so it's sharp on the whole screen. It breathes, sways a little, blinks (once a double), flicks an ear, a sheen passes over its ticket, and the play button turns like a coin spun on a table. **The icon** is drawn from the same code (`scripts/make_icon.sh` → `app/Resources/AppIcon.icns`, in a macOS rounded square).
- **The loading screen** (the owner: "the loading screen should load whatever is needed for the app to immediately start. Minimum 5 seconds, it holds it until it's done loading"): the bear on its sky fills the window from the app's start until the library is read and the first page made under it, and at least five seconds; then it fades and the page is there. The window's toolbar is hidden under it. If getting ready takes over fifteen seconds, a line under the bear says macOS may be asking about the library's folder. A timing run (`MUSICORG_BENCH`) doesn't wait the five seconds. After a switch of profile the page that says "Reading your library…" is as before.
- **The engine took nearly five minutes to stop** after the app had quit (17:59:56 to 18:04:38 in the owner's log), so the app opened again found the library taken ("Another Music Organizer process … is using this library"). Whatever is left of stopping, the engine is now gone twenty seconds after it began (`rpc.SHUTDOWN_LIMIT_S`; the lock is the system's and goes with it; the journal and the index survive a stop at any moment). And the app opening finds a library still taken by an engine that's stopping waits for it, behind the bear, up to thirty seconds, before calling it a problem. Which part held on for those minutes isn't known (the log says only that sharing had stopped); the film player's part is being measured on its own.
- **The speed audit** (the owner: "Going through the watchlist is very slow. And in general the app slowed down quite a lot"). Measured in an unseen copy holding a copy of the owner's own records (187 on the Watchlist, about 2,000 watched, 1,000 in the history; sharing off in the copy), with a made-up plugin on this Mac answering every series after a quarter of a second, as one on the internet does:
  - **What's watched is worked out once** when the records change (`AppModel.watchedIds`, `newEpisodeIds`), not by every card on every page at every redraw. Before, each series whose episodes came in made every card on every page, those kept out of sight too, work it out again.
  - **Series read for the Watchlist are noted every two seconds, together, and saved once,** not one by one (each was a save of the records and a redraw of every page). And they're read again only when six hours old: every opening of the app read all of them (334 questions to the plugins in the copy), because the episodes read are kept only while the app is open. The calendar, which needs the episodes themselves, still reads those it hasn't got.
  - The Watchlist's grids are made as they're scrolled to (it was laid out whole, nearly 18,000 points tall).
  - The calendar puts every episode on its day away from the window's own work.
  - The watching given to the engine every ten seconds for a paired device is put together only when the records look different (it was the whole history and everything watched each time).
  - Before → after, the same steps: opening the Watchlist while its series were read, the window busy 4.6 s → 1.7–2.0 s of the 30; a screenful scrolled 0.8 s → 0.2–0.3 s; opening the calendar 1.3 s → 0.2 s. The app's own start was the same, about 0.8 s busy, in both (with the bear).
  - Quitting the copy took 0.05 s, so the owner's twenty seconds wasn't the app's own quitting; most likely the app was too busy to answer, as above.
- **In full screen the pointer goes with the controls** after five seconds of a still mouse, and comes back at the slightest move (the owner: "The mouse should disappear with all the other things on the screen after 5 seconds when using full screen"): a film in full screen (not paused, nothing wrong), and a video or the visualizer given the whole screen. The controls now stay five seconds, not three.
- **Checked:** a new engine test (a part of stopping made to hang; the engine leaves on time and the lock with it); the app's 200 tests; the whole engine suite; the timings above; the bear and the icon pictured (the loading screen in the unseen copy's window, then the songs under it).
- **Not seen:** the owner's app itself with the new name and icon, macOS's own full screen with the pointer hidden (an unseen copy can't take the screen).
2026-10-17, evening. **The Finders' genres and search, and a film or video to the Trash** (the owner's four reports).

- **Choosing a genre left the old "and …" in the second menu** ("the second one should always be empty, it keeps giving a *And Action* or whatever was previously selected there"). Nothing emptied it: not a new first genre, and not another list (which emptied only the first). Now the second is empty whenever the first changes, and both when another list is chosen; the same list chosen again keeps both (`GenreChoice` in the Kit).
- **"Searching removes any of the genre choosings."** A search never touched the genres, but a list being asked for turned every other asking away: a search cleared before its answer came (every plugin is asked, page after page) left that answer on the page under an empty box, the genres still showing above it and not applied. Shown in an unseen copy with HEAD's list and a slow made-up plugin. Now the newest asking wins and an older answer is left unshown (`Askings` in the Kit, `MediaList`). A genre chosen while a search of everything is showing puts the search away and shows that genre's list; in the Finder kept apart a search is of the one list and stays.
- **A click on a Finder's row in the sidebar puts its search away** ("clicking Series Finder after a search should move it back to series finder"), whether the page was showing or came back from another page: the box empties, a film open over the lists closes, and the lists come back at the genres chosen before (`AppModel.clickedInSidebar`, one counter for each row so other pages do no work). Movie, Series, Anime, the Finder kept apart, and Video Finder (its search and an open channel; a search answered after it was put away is left unshown). Home's View More does the same. Music Finder keeps its search, as before.
- **Typing in a Finder's search box lagged.** The search was only ever sent on Return, but the words were kept by the page, so each letter made the page work itself out again with its grid of cards. The box keeps them itself now (`FinderSearchField`). Unseen copy, debug build, a made-up plugin, eight letters typed 150 ms apart, twice each in turn: before 150–220 ms of the main thread held 10 ms or more (about 20 ms a letter); after, no letter held it 10 ms (0 ms, apart from 44–52 ms the first time the box takes the keyboard).
- **A film or video can be moved to the Trash** (at the owner's word: "should be able to right click and delete source material"). Right-click a file on Videos → Movies or among Channel's downloaded videos → Move to Trash…, and say yes. New RPC `media.trash` and `fileops.trash_media`: one video file strictly inside the Movies folder or the videos folder once links are followed; never a link, a folder or the folders themselves, never anything inside the library or a source (even inside the Movies folder), never one being converted; only ever the system Trash. CLAUDE.md rule 2 and the contract, section 1, record it. A music video in the library already had Delete from Computer… (plan `remove`), and keeps it.
- **A film deleted in the Finder stayed on Videos → Movies** ("I went into Finder to delete a movie but it still shows in movies"): the folder was read only when the page was first opened or something was kept. Now also each time the page is shown, when the app comes back to the front, and after a Move to Trash; the same for Channel's downloaded videos.
- Bench steps `type=`, `enter`, `erase`, `pick=<item>`, `lists` and `trash=<file>`.
- **Checked:** 14 new engine tests (2,267 passed in all; ruff clean); 4 new Kit tests (204 in all). In an unseen copy with a scratch home, library, Movies folder, a made-up plugin on this computer and a stand-in Trash: Drama and Action → Thriller gave One Genre, the same for Thriller and Drama → Comedy; Popular chosen again kept Comedy and Thriller; a search cleared while asked came back to the genres' list; a search, then a click on Series Finder's row, and a search, then Movie Finder's row and Series Finder's again, both came back to the genres' list with the box empty; a film opened in Movie Finder closed at a click on its row; Video Finder's failed search went at a click on its row; Move to Trash took the scratch file to the stand-in Trash and it left the list; a file deleted while the songs page was showing was gone when Movies was shown again. **Not seen:** the right-click menu and its question (they can't be opened unseen), the app coming back to the front (the unseen copy is never in front), and typing in the owner's own Finder.
2026-10-17. **Films from torrents: the next episode that waited for nearly all of itself, a film's start asked for first, "here: 5%" for a film that was all here, the pause at 100%, and stopping.** The owner's notes after a season played from one torrent: "when pressing next episode, it won't actually start playing until almost all the file is there, currently showed 98% here before it started playing. 99% here and it pauses the show when moving to 100%"; "is there any way to make sure that it loads the start of the film/series first?"; a film played to its end and opened again from the cache "still says 'here: 5%' ... it goes for example from 5,7,10,20,100"; and the app took about twenty seconds to quit, once reopening into "Another Music Organizer process ... is using this library".

- **The next episode waited for nearly all of itself.** Found: libtorrent applies a torrent's new file priorities a moment after it's asked to, and then gives every piece its file's priority again. The engine asked for the next episode's first pieces first (a deadline, which in libtorrent is the top priority) in that moment, so they became ordinary pieces of the episode, fetched rarest first, and a film's first pieces are among the commonest; and the player's first question then waited for its piece for up to two minutes without asking again. Measured: the top priority was taken away 20 times in 20 when the deadline was set at once, never when the priorities were let take hold first. With Blender's Sintel turned from one of its files to another and back, slowed to 1.5 MB/s, a place not yet here was answered after 83.6, 51.4 and 11.2 s, by when 100%, 70% and 21% of the film had arrived (the owner's 98%); now after 3 to 16 s (six tries), with 16 to 30% here.
  - **The mend** (`_Joined._choose`): the episode before's deadlines are cleared, nothing is asked for first until the new priorities hold, a range still waiting for its piece asks again every two seconds, and a player still reading the episode before is given what's here of it but nothing more is fetched for it.
- **A film's start and end first, then roughly in order from where it's played.** Opened, a film's first and last megabyte are asked for first (a player reads both before it shows anything: an MP4's index is often at its end, an MKV's cues are). As it plays, the megabyte just ahead of where it's read, then the next 32 MB and the 96 MB after that sooner than the rest (`_ahead`). Tried and dropped: libtorrent's own "in order" mode (it passes over what's asked for first whenever a rarer piece is waiting: Sintel's last 2 MB took 22 s, and the player waited 10 s half a megabyte in) and the rest of the film at libtorrent's lowest priority (no quicker). A film opened afresh is as quick as the people sharing it allow, as before: first bytes 2.5 to 4.7 s after the torrent's details in five tries (0.8 to 31 s before, in nineteen).
- **"here: 5%" for a film that was all here.** A torrent joined again was looked through by libtorrent from its start, every piece checked, before anything of it was known to be here (and its details fetched from the others again first). Now what libtorrent knows of a film is saved beside it in the cache when it's left (`torrents/.<hash>.resume`, through a new writer, `fileops.write_cached`, and only once the film's last parts are on the disk), and read back when it's played again: Sintel, all here, said 100% within a fifth of a second of being joined again, in the same engine and in a new one (it took 2.7 to 3.8 s before, climbing from 0%, and a 2 GB film takes many times that). It's used only while the film's files are still in the cache, and goes with them after their day. While libtorrent does check, `torrent.status` says `checking` (a new Torrent state) and the player says "Checking what's here…", not a low "here".
- **The pause at 100%.** The moment a film has all arrived, libtorrent writes out everything it still holds in memory before it reads anything more of the film, and it held up to 100 MB. With Sintel arriving as fast as it came and read at 2 MB/s across that moment, the longest wait then was 1.6 and 2.5 s before; now 0.04 and 0.12 s, with at most 16 MB held (`DISK_QUEUE_BYTES`; films still arrived at 7.5 to 12.3 MB/s with it, against 9.5 to 12.9 before). The player is also further ahead of where it's playing by then (26 to 33 MB in, against 11 to 18), so a wait has more to play through.
- **Stopping.** Measured with Sintel fetching at 4 to 13 MB/s: `Player.stop` took 2.8 to 3.5 s, then libtorrent ended on a thread of its own and held all of Python still for 1.3 to 1.9 s more, about 4.1 to 5.4 s in all. Now 3.1 to 4.7 s in all, ended inside `Player.stop` and logged ("stopped in … s"): the one-second sleep is gone, the film player's address stops listening within a tenth of a second, everyone else is let go of before what's here is noted, and trackers are given one second to hear this computer has gone (libtorrent's own was five). What's left is libtorrent closing its uTP connections (1.5 to 2.8 s, with Python held still): a session without uTP ended in 0 to 1 s, but uTP is how many people share, so that wasn't switched off. Closing one film (`torrent.stop`) returns at once; its leaving, and the noting, carry on by themselves.
- **Checked:** 17 new engine tests (the file priorities let take hold; the next episode from its start and the one before left alone; a waiting range asking again; the parts after it sooner, moved on as it's read; the checking state; a film's state saved beside it when closed, not saved when the disk is slow, saved for every film on stopping, used only while its files are there, and a film played again while being left waiting for that; and `write_cached`: replaced whole, a failed rename leaving the old note whole, a crash before the rename leaving nothing, refused outside the cache, in a folder that's a link, over a link or a folder, and under a junk name), 2,270 passed in all (5 skipped), ruff clean; a Kit test for the checking line. **The Sintel check** (scratch cache, slowed to 1.5 MB/s, read in 256 KB parts as a player does): first bytes 3.1 s after the torrent's details came (18 pieces here), the last 2 MB answered 13 s after they were asked for, 502 parts served and 0 different from the finished file, the longest wait within 20 s of it all arriving 0.11 s, and joined again 100% at once.
- **Not tried:** the owner's own season in the app (a real season pack isn't an open film; Sintel's five subtitle files stood in for "the episode before"), and "Checking what's here…" seen in the running app (the app was built and its Kit tests run, but it wasn't opened).

2026-10-17, night. **The loading screen stuttered** (the owner: "the loading screen glitches quite a bit on the desktop"). The bear was drawn by SwiftUI, a picture at a time, on the app's main thread, which is at its busiest while the bear is up (the library read, the first page made under it: an unseen copy's main thread stopped four times in its first seconds, for 0.4 to 0.7 s), and each picture was six soft-edged layers the size of the screen. Now each part of the bear is drawn once (`BearDrawing.Part`: body, ears, head, eyes, shut lids, ticket, sheen, play button, paws) and Core Animation moves them (`BearLayers`): the breathing, sway, blinks, the ear's flick, the bob, the coin-spin of the play button, the sheen, the stars' twinkle and the glow, all as before, and the window server goes on with them however busy the app is. Nothing moves when macOS is set to reduce motion. The icon, drawn from the same parts, came out the same to the dot. **Checked:** the layers laid out off the screen and pictured beside the old drawing (the same), at a wide and a tall window; the app built and opened in an unseen copy. **Not seen:** the movement itself on the owner's screen (an unseen copy's window can't be watched).

2026-10-17, night, later. **A strip of the window's top showed through the loading screen** (the owner: "that bar in the top loads through the loading screen"). Two causes: the main page, made under the bear once the library was read, said its toolbar was to be shown, and that won over the bear's saying it was to be hidden; and the bear's layers stopped where the title bar begins, where the old drawing had gone on under it. The page now hides its toolbar while the bear is up, and the bear fills the window under the title bar. `MUSICORG_BEAR_SECONDS` holds the bear longer, for pictures of it in an unseen copy. **Checked:** pictures of an unseen copy at 4, 8 and 12 seconds with the bear held 14: sky to the top each time, then the page as before.

2026-10-17, night. **Downloads from the Porn Finder, and Videos → 18+** (the owner: "add a way to download from the porn finder. it only offers play. These downloads would move to a new section under videos called 18+. And can be synced to [the phone player]. [It] will have its own folder called 18+ there as well. Syncing just shows the available films that are there, but it requires clicking download on the phone for it to download, just like how movies work"). Asked, the owner said yes to changing the standing rule that the Finder for adults is shown "nowhere else": CLAUDE.md, `ENGINE_API.md` section 3 and the contract's section 1 say the new one. It only offered Play because its plugins give plain web addresses (a Stream of kind `url`) and only a torrent could be kept.

- **A film from a plugin's web address can be downloaded**, from any Finder (`fetch`, new; `stream.keep`, `stream.status`, `stream.stop`). Only `http` or `https`, never a YouTube or SoundCloud address (rule 8). A file is asked for from where it got to (`Range: bytes=<have>-`, `If-Range` once its ETag or date is known) into the app's cache, `fetched/`, written only by the new `fileops.write_fetched_part` and `fileops.write_fetched_note` (they share the upload writers' guarded code: the same checks, the same tests), and what has arrived is noted every 8 MB once it's on the disk. Cut off, it carries on at once while more keeps coming, after 2, 5, 15, 30 and 60 seconds when nothing does, and from its note when the app asks again after being reopened; an address that takes no ranges, or whose file changed, starts again. A playlist of parts (HLS: by its `.m3u8`, its kind, or its first line `#EXTM3U`) is joined by ffmpeg with `-c copy` into one MP4 there (ffmpeg's one file in `fetched/`, recorded in rule 3 as for `convert`); a live one, with no length, is refused. Then it must be a film (ffprobe finds a picture), there must be room (`tools.room_for`, moved out of `sharing` to be shared), it's converted for phones if Settings say so, and `fileops.keep_media` copies it into the Movies folder, never over a file. What's left in `fetched/` goes once it's kept, or two days after it was last touched (swept when the engine starts and while it fetches); a note of where it was kept stays its two days, so the app carrying on a download it didn't hear the end of isn't answered with a second copy. No address is ever logged, nor ffmpeg's words with one in them: a plugin's address can carry its own key.
- **Kind `adult`:** the Movies folder's `18+` folder, named as a film is (an episode, if one ever comes, flat in it with its show's name). `torrent.keep` and `stream.keep` take it, and everything downloaded from the Finder for adults is kept as it, a torrent's too (until now one would have gone loose in the Movies folder; a keep remembered from before that is asked for as `adult` when it carries on). A device can't send one (`POST /sync/v1/uploads` refuses the kind).
- **The phone player is told of them only when it asks:** `GET /sync/v1/library?adult=1` (exactly that) adds them to `movies` as kind `adult`, only while the films switch is on and the profile open isn't a child's (the engine takes it for a child's until the app's `kids.set` has said, which the app always sends before switching sharing on). Their files are given only to the device whose last list named them; a list made without them forgets that device's. Never in a video app's films list or its files. The list's revision follows what's in it. A phone that doesn't ask is never told: one made before this treats a kind it doesn't know as a movie.
- **A profile's export leaves 18+ out** (an export may be made from a child's profile); an import leaves an export's 18+ out too. Deviation, flagged for the owner: the request didn't say, and it can be put back on their word.
- **The app:** Download beside Play for a web address, as for a torrent (the same Stop Downloading, the same line of how it's going, followed every two seconds, and carried on when the app is reopened: `PendingKeeps` remembers the address, and reads the keeps saved before). From the Porn Finder everything is kept as `adult`, and its downloads are listed at the top of a new page, **Videos → 18+**, the last row under Videos (removable in Customise Sidebar; never in a child's profile, where neither it nor the Porn Finder is offered, and a download from there waits until a grown-up's profile is open), not in Downloads. The page is the Movies page's own look for the 18+ folder, with its right-click menu (Convert, Move to Trash…); a film played there is remembered nowhere, not even where it was got to, and since this change that's so for one played from the Porn Finder too (`FilmPositions` had kept its place). Videos → Movies leaves the 18+ folder out. A kept film's line says when it went to the 18+ folder.
- **Checked:** 35 new engine tests (a web server on the loopback address standing in for a plugin: a film fetched whole and kept, kept in 18+ over RPC, cut off and carried on from 10,000 bytes, stopped by the engine after three parts and carried on by a new one with `If-Range`, a file changed meanwhile starting again, an address taking no ranges, converting, an HLS playlist joined and a live one refused, a web page and noise refused, a 404, no room, YouTube and SoundCloud addresses refused, Stop and Download again, the sweep, nothing of the address logged; the new writers' success, cut-off, offset and guard cases and a note replaced whole; the 18+ list asked for and not, other devices, a child's profile, the films switch, a video app, an upload refused, the engine told the profile's kind; kind `adult` in naming, `torrent.keep`, an export and the Trash), 2,320 passed in all (5 skipped), ruff clean; 7 new Kit tests, 211 in all. **Unseen, with a made-up plugin for adults on the loopback address and a silent test clip, in a scratch home, library and Movies folder** (a renamed copy of the app, never the owner's): the Porn Finder listed it, Download stood beside Play on both its ways to play (a file and an HLS playlist), both were downloaded into `Movies/18+` (the second as ` (2)`), Videos → 18+ listed them with its downloads at the top, Videos → Movies and Downloads didn't; a 12 MB clip sent slowly was closed part way (noted at 8 MB), and the app opened again carried it on (the plugin was asked `Range: bytes=8388608-` with `If-Range`), the kept file the same as the clip byte for byte; as a child's profile the 18+ row was gone and its page said it isn't part of the profile.
- **Not tried:** a real plugin or real film (never, by design), Move to Trash… from the 18+ page in the app (it's `media.trash`, tested on a file in `18+` with the stand-in Trash; the unseen copy's engine would have used the real Trash), playing a film from the 18+ page, Customise Sidebar's list, and the phone player's side (it has to send `?adult=1` and file kind `adult` in its own 18+ folder).

2026-10-17, late. **Media Discovery → URL, and Move To for kept films** (the owner: "Under Media discovery, add in a "URL" which would get the video from the page from any website, shows which videos are on the page, once selected and quality are selected. use yt-dlb engine to download?"; and "right clicking on a downloaded movie/tv show, it can move to any download folder, including the 18+ one, incase there is a problem with detection and it needs to be done manually").

- **The URL page**, after the last Finder (removable in Customise Sidebar; never in a child's profile). An address is pasted and Find Videos (or Return) has the engine read the page once with yt-dlp (`page.videos`, `youtube.page_videos`): a page's own players come with their sizes; a player from another site on it is only named, and read when it's clicked. A video is chosen, then its quality ("1080p · 1.2 GB", or the file's kind where the site says no size) and where it goes (Videos as standard, Movies, Series, Anime, 18+; the last choice is remembered), and Download keeps it as a film from a plugin's address is kept (`page.keep`): yt-dlp downloads it into a folder of its own in the app's cache (`fetched/<id>.page/`), a picture and its sound joined by ffmpeg without converting either, then it's checked, converted if Settings → Downloads says so, and copied into its folder by `fileops.keep_media`, never over a file. It's listed in Downloads while it comes ("Video · to Videos"), or for 18+ on Videos → 18+ alone; Stop works, and it carries on when the app is reopened (`PendingKeeps`, which now remembers a page's video by its page, its place there and its quality). A video from the music service found on a page is downloaded through the queue into Videos, as Video Finder's are (rule 8); a SoundCloud one is left to Music Finder. Nothing typed or found there is remembered.
- **Move To**, on a video file's right-click (Videos → Movies, Videos → 18+, Channel's downloaded videos): Movies, Series, Anime, Videos or 18+ (`media.move`, `fileops.move_media`, `naming.kept_move_place`). An episode named "<Show> S01E02" goes into its show's season folder; anything else loose in the folder chosen. Never over a file (` (2)`); a rename within a drive, and to another drive a copy, checked, then the original to the Trash. Folders it leaves empty go, never the Movies or videos folder. Where a film was left goes with it (`FilmPositions.moved`). 18+ isn't offered, and nothing for adults is moved, in a child's profile.
- **Rule changes, at the owner's word:** CLAUDE.md rules 2, 3 and 8, the contract's section 1 and `ENGINE_API.md` say them: yt-dlp may write into its own folder in `fetched/` (not only `_Staging/`), for a video from a page; a kept file is moved by the engine, but only from the owner's Move To. The privacy policy says a pasted page is read and its site sees your internet address (`docs/PRIVACY.md` and the app's copy).
- Also: a keep's error and note are put in the app's words as they arrive (`Wording`: "keep_error", "keep_note"); the bench's steps may carry a web address (`type=https://…/page/6`: the wait is a trailing number only).
- **Checked:** 32 new engine tests (`test_page_videos.py`: real yt-dlp reading made-up pages on the loopback address, one video with two files, two videos and an embedded YouTube player named but never asked about, a page with none, qualities sharpest first with sound beside a picture alone, addresses and replay mode, a YouTube address one look-up, SoundCloud never read, a video kept in the videos folder and in 18+ byte for byte with only its note left in the cache, asked again answered as kept, YouTube and SoundCloud refused, Stop leaving what came, no room, `page.videos`/`page.keep`/`stream.status`/`stream.stop` over RPC, a child's profile; `test_move_media.py`: where each kind goes, Series under its show, into 18+ and back and to Videos, empty folders taken away and the two folders never, never over a file, already there, a videos folder elsewhere, nothing from or to anywhere else, folders, links, hidden and non-video files, the library and sources, another drive copied then the original to the stand-in Trash, a Trash that fails taking the copy away, a failed rename reserving nothing, `media.move` over RPC and in a child's profile, `forget_cached_folder`), 2,352 passed in all (5 skipped), ruff clean; 9 new Kit tests, 220 in all. **Unseen, in a scratch home, library and Movies folder** (the developer copy, never the owner's app), with a made-up page on the loopback address: URL under Media Discovery after the Porn Finder; the page read with its three videos (the embedded one shown as from the music service); a video chosen showed Quality and Save to with Download; one downloaded to Videos ("Downloaded … as "Two clips (1).mp4"") and listed in Downloads as "Video · to Videos", another to 18+ listed only on Videos → 18+; Move To (by the bench's new `moveto=` step) took the first from Videos into Series and Videos → Movies listed it; both files the page's clips byte for byte. **Against real pages** (one look-up each, open-licence films): Wikimedia Commons' Big Buck Bunny listed 2250p to 240p with sizes, the Internet Archive's 720p to 300p; the 240p (30 MB) downloaded and kept as a WebM in the scratch Videos folder.
- **Not tried:** a site whose picture and sound come apart (most big ones: ffmpeg joins them, unseen here), a site that wants a sign-in (it says so and stops), the right-click Move To menu by hand (the bench does what it does), a download carried on after the app was reopened (the same `PendingKeeps` path as a plugin's address, tested then), and converting a downloaded WebM (Settings → Downloads' convert, on as standard, makes it again as H.264, which is slow).

2026-10-18. **A site that turns programs away was said to want a sign-in** (the owner, trying a tesla.com support video on the URL page: "It says it needs to be signed in to watch, but i can watch it without being signed in"). yt-dlp's own words in the engine log were "Unable to download webpage: HTTP Error 403: Forbidden": tesla.com's guard (Akamai's: its page says "Access Denied") refuses the page to anything it doesn't take for a web browser, and two requests made by hand, one as Safari says itself, were refused the same way. The app had read every 403 as "signed in only". Now a 403 says "tesla.com turned Bear Media away: it lets web browsers in, but not an app asking for its pages. Nothing was downloaded."; only a 401, or yt-dlp saying a sign-in or cookies are needed, says "signed in". **Checked:** a new test of those wordings (16 page tests). **Not done:** getting past such a guard. yt-dlp can imitate a browser's connection for that (`impersonate`), but only with the `curl_cffi` package, which isn't one of the engine's dependencies: the owner's word is needed before adding it, and it isn't sure to work on tesla.com.

2026-10-18, later. **A site closed to this connection was said to be out of reach** (the owner, on the URL page with their VPN off: "Cant access the page now that my VPN is off"). The site answered every page with HTTP 410 ("gone": two videos, the same), and the app said "couldn't be reached just now", with yt-dlp's own words and the video's number after it. An answer with an HTTP code means the site was reached, so now the code decides the words: 410 or 451, "won't show its pages to this connection (HTTP 410). A site answers this way when it's closed to visitors from where the connection comes from"; 404 still "doesn't have that video any more"; 429 "too many requests"; 5xx "having trouble just now"; any other "refused that page (HTTP n)"; and only a connection that really failed (a time-out, a refused connection) "couldn't be reached". None of these says more of the address than the site's name. **Checked:** a new test of the wordings (17 page tests). Nothing gets round such a site: the engine asks with this Mac's own connection, so a VPN that covers the whole Mac covers Bear Media too.

2026-10-18, later still. **A 410 has two reasons, and the second was the real one** (the owner: with the VPN on, the page "would load on my browser. but gave that error in bear media"). Checked with the owner's VPN on: the engine's own way of asking is seen abroad (Cloudflare's trace, through yt-dlp: the VPN covers it), a plain request gets the page (200, over IPv4 and IPv6), and yt-dlp's request still gets 410, while yt-dlp's reader for that site logs that it "is attempting impersonation, but no impersonate target is available": the site lets in only what connects as a browser does. So a 410 now says "wouldn't give that page to Bear Media (HTTP 410). A site answers this way when it's closed to where the connection comes from, or when it lets only web browsers in"; a 451 keeps the first reason alone. As with tesla.com's 403, getting past such a guard isn't built.

2026-10-18. **A film's page in the Porn Finder slid under the sidebar** (the owner, with a picture: 'the contents dont resize based on the resized window'). Its plugin's long list and genre names made the Finder's top row wider than the window (each menu is as wide as its longest choice), so the page was too, and a film's page opened over the list took that width and was centred under the sidebar. The top row now goes onto two, three or four lines when it doesn't fit (ViewThatFits), and the Finder's page is never wider than the room it's given. Checked in an unseen copy with a made-up plugin's long names: before, the page's left edge was cut off even at 1,100 points; after, at 880, the rows stack and a film's page has its Back button and title beside the sidebar.

2026-10-18. **Open in Browser: Bear Media's own browser window, which finds the video a page plays and saves it** (the owner: "isnt there a way that, if the link hits this error. It offers a open in browser option, and then if you click yes, it pulls the info needed once it opens?", then "Build it, and build it so that even if the player is hiding the stream, it searches as many places as possible for it. Do a backup before this update, so that it can be reverted at any time."). Two sites had turned the URL page's reader away (a 403 and a 410 to anything that doesn't connect as a browser does), and getting past such a guard by imitating a browser isn't built. This is the other way: the page is opened in a real browser, by the owner's click, and the video is fetched by that browser.

- **Backup first:** the tag `backup/before-browser-window-2026-10-18` (on GitHub, at 2a9717b: `git checkout` it to go back), and a zip of the app as it was built then, kept outside the repository in a backups folder beside it.
- **The window** (`BrowserWindow.swift`): WebKit (WKWebView, as Safari is), with a private store kept in memory only, so nothing of the pages (history, cookies, sign-ins) is kept once it's shut; back, forward, reload and an address; a page's own downloads aren't made, and a page's new windows open in it. The owner sees the page and answers whatever it asks (an age check, a "not a robot").
- **Where the video is looked for** (`BrowserScript.finder`, run in every frame from the start of each page): the players (`<video>`, `<source>`, their `data-` attributes), everything the page asks for with fetch or XMLHttpRequest and what those answer (a player's own answers, JSON included, read for addresses), everything it has loaded (the resource list), its details (og:video, twitter:player:stream, JSON-LD), its links, its code (inline scripts and the page, addresses written plainly, escaped as `\/` or `/`, or percent-encoded) and its player's settings kept on the window; and streams it builds itself (MediaSource) are noticed. It looks as the page loads, as it plays, every few seconds for a minute, and again on Search Again. A request for DRM keys, or encrypted media, is noticed and said: that video is never saved.
- **What's found** (`MediaLinks`, `PageFindings` in the Kit): one entry an address, with every place it was found; a stream's parts left out (segment endings and names, byte ranges, and runs of numbered files in one folder); streams first. Each stream's list is read once, from the frame it was found in (`HLSList`: sizes, sound apart, header and byte-ranged parts; `DASHList`: templates with numbers, times and timelines, lists of parts, a whole file, the first period alone), and its sizes offered with how big each is about; a size's own list, also found, isn't listed again. A locked stream (an HLS key, a DASH ContentProtection) or a live one is said, and has no Download.
- **Saving it:** Download has the window fetch it: a stream's parts in turn from the page's own frame (as its player fetches them, with its cookies), each handed to the engine before the next is fetched; a whole file by the browser's own download, into the one file the engine names for it. The engine (`browser.start`, `browser.part`, `browser.progress`, `browser.done` in `fetch`) writes the pieces into `fetched/`, joins a picture and its sound with ffmpeg (copying: MP4, else Matroska), checks it's a video, converts it if Settings says, and keeps it as the URL page's are, in Videos, Movies, Series, Anime or 18+. Its progress is in the window, and in Downloads (18+ on Videos → 18+ alone) while the window is open; shutting the window while one is being saved asks first, and stops it.
- **Open in Browser** is on the URL page when its reader is turned away or finds nothing, and beside its list of what it did find; never for the music service's pages or SoundCloud's.
- **What's held to** (CLAUDE.md, the contract, `ENGINE_API.md`): nothing pretends to be a browser (no imitated connection, no changed user agent); nothing the window fetched is handed to another program to fetch again (no cookies passed on); nothing protected against copying is saved; nothing of YouTube's or SoundCloud's is taken there; not in a child's profile. The privacy policy says the window shows pages as any browser does and keeps nothing once shut.
- **Checked:** 10 new engine tests (`test_browser_window.py`: a stream's pieces put together and kept as an MP4 with picture and sound, a picture and its sound sent apart and joined, a whole file kept byte for byte, noise and nothing refused, pieces out of order or of no track refused, YouTube's, SoundCloud's and anything not on the web refused, Stop and a window gone quiet letting go of what came, no room, `browser.*` over RPC, a child's profile) and 9 new Kit tests (addresses found however written, what an address is, findings put together, HLS sizes and parts with ranges and a header, locked and live lists, DASH templates with timelines, a whole file, a list of parts, a protected manifest). **Unseen, in a scratch home, with made-up pages on the loopback address:** a player that builds its stream's address in code and fetches it was found by its requests alone, offered at 720p and 360p, and saved to Videos as a 720p MP4 with sound; a plain `<video>` file was downloaded by the window itself into Movies, the same byte for byte; a DASH manifest written escaped in a player's settings was found in the page's code, its requests and the settings, its picture and sound joined, and saved to 18+; a stream locked with a key was found and refused as protected.
- **Not tried:** a real site, by hand (the owner's to try: the window is theirs to browse); a site whose player fetches its parts from another site that doesn't let the page fetch them (the window says the page wouldn't fetch it); a stream the page builds only from pieces it decrypts or never names (nothing to find); a save carried on after the window is shut (it isn't).

2026-10-18, later. **The browser window's videos, the best first, with how good and how big each is** (the owner, after trying it: "Is there any way to diferentiate which of the download links has the highest quality? And if so, sort by highest quality first. Showing how big the file is"). A stream's sizes were already read from its list; a plain file's picture size wasn't known at all. Now the window has the browser read each file's details as it does before playing a video (a player made and never shown, told to load only those: `BrowserScript.measure`), one at a time: its picture's height and its length; where it can't, its height is read from its name ("_1080p", "/720/", "1920x1080": `MediaLinks.heightNamed`). Its size is what the site says it is. Each line under a video's name now says "1080p · 1.2 GB · 42:10" (a stream's size "about", reckoned from its bit rate and length: `MediaQuality`), the list is sorted the sharpest first, then the biggest, then the longest, with what can't be saved at the end (`MediaLinks.ranked`), and the first is marked **Highest quality**. **Checked:** 3 new Kit tests (heights read from addresses, the words, the order: 232 in all); unseen, a page with two plain files whose names say nothing and a stream: the browser read 720p and 360p for the files, with 93 KB and 66 KB and 0:04, and listed the stream (720p) first and marked, then the 720p file, then the 360p one.

2026-10-18, night. **The browser window stopped saving a site's streams ("the page wouldn't fetch it"), and was slow** (the owner: "It worked on the website twice. and then it stopped working", and "The bear media browser, is very slow. Extremely slow and glitchy when scrolling up and down on the options. and using the actual browser is also very slow. Please smooth it out.").

- **Fetching:** the window asked for a stream's parts with the page's cookies. A video site often keeps a stream's parts on another server that lets any page read them, which a browser allows only for a request **without** cookies, and players send none; so the browser read the stream's list but refused every part. Reproduced with made-up servers on the loopback address (the list on one that takes cookies, the parts on one that lets anyone read them): the same words, the part asked three times and never read. Now a part is asked as players ask it first (`credentials: same-origin`), then with the page's cookies, and a piece of a file, if refused, as the whole part; and fetched without forbidding the browser's own cache (a part the player has just fetched may be there). Then: saved. The words now say what the site did: "the site wouldn't let the page fetch it (…)" with the browser's own reason, and for 403 or 410 that the video's address may have run out, to play it on the page again and then Download. A whole file the browser downloads is looked at as it starts: an error, or a web page in the video's place, stops it at once and says so (it was saved, then refused as "isn't a film").
- **Speed:** the list beside the page was sorted once for every row it drew (each row asked which was the best, and each asking sorted the whole list), and every row was made, seen or not: now it's sorted once when something changes (`PageBrowser.ranked`, `best`) and only the rows in view are made (`LazyVStack`). On the page, the search ran in full every three seconds for a minute (every element's attributes, the whole page's text, and every setting the page keeps on its window turned into text), and every answer the page got (its scripts and pages too, up to 3 MB each) was copied and read: now a light look (the players, the page's details, what it has loaded) at its start, as it plays and every five seconds for forty; the full one once it has loaded and ten seconds later; the page's settings only on Search Again; and only answers that are data (JSON, under 1 MB) are read. A page's files have their sizes asked at most 24 times and their pictures read at most 12.
- **Checked:** unseen, in a scratch home: the reproduction saved (the parts server asked once, without cookies); the earlier pages as before (a hidden stream, a plain file, a DASH manifest in a player's settings, a locked stream refused, the best-first list). A 500 KB page with 151 videos on it: the app was busy 0.7 s in all over the 20 s after opening it (the longest at once 0.24 s, the window being made), and not at all over the next 10; 12 files had their pictures read. **Not checked:** scrolling and browsing by hand (the owner's to feel), and the owner's site itself.

2026-10-18. **Continue Watching Series puts the series watched last first** (the owner: "The latest series ive been watching doesnt show up at the start of the list. It should always be the one that was last watched."). The owner's records showed why: the series they'd watched an episode after another all of the 16th and 17th (each next one starting by itself) wasn't in the row at all. The row held only a series part way through an episode, as a film is; between episodes, the one just played to its end (past nine tenths) or the next just started (its length not known yet), it didn't count, so the series being watched was hardly ever there. Two smaller faults could also put it behind others: a series played again from the row was remembered with the time it was last watched before, and a sync with a paired video app or a Stremio import, which go by that time, moved it back; and where a film had got to updated its time without moving it in the list.
- **The row** (`WatchHistory.continuing`, `AppModel.continuingSeries`): a series part way through an episode, and one between episodes that has an episode played to its end and isn't caught up with its latest episode out (`SeriesProgress`), the one watched last first. One opened for a moment with nothing of it watched, and one caught up, aren't in it. Continue Watching Movies is as it was.
- **A card between episodes**, its episode played to its end, opens the next episode on its series' page with its ways to play showing (`openEpisode`), or the series' page when its episodes haven't been read yet, instead of playing the finished one again. A card at an episode not begun plays it, as before.
- **The history is kept in the order things were watched:** played again, it's stamped as watched now; where it has got to brings it to the front (`place`); read back, it's put in order of when each was watched.
- **Checked:** 3 new Kit tests (the series watched last first: between episodes, the next started by itself, after a reopen, played again from the row, after syncs with a paired video app older and newer, and gone once caught up; a history kept out of order; a Kitsu series' ids); `swift test` 235 tests and `swift build` pass. Unseen, with a copy of the owner's watching records in the test copy's own settings (put back after): Continue Watching Series starts with the series watched on the 17th, then the rest newest first; its cards look as before. The row has more in it than before (series left between episodes, further along it).

2026-10-18, later. **Continue Watching plays a series' next episode** (the owner chose it, from the earlier change's follow-up). A series card between episodes, its episode played to its end, opened the next episode on its series' page; now a click plays it, as the player's Next Episode button does: by the owner's rule (`NextEpisode`: the same quality from the same plugin, else the next plugin with that quality), through the same code (`playEpisode(after:while:)`). A click, so a torrent is joined. Where it can't be played that way, its page opens with its ways to play showing, as before; with no episode after it out, the series' page; and one whose way to play isn't known (from a sync or an import) opens the next episode's page.
- While its ways to play are found the card shows a small spinner (the one the player's Next Episode button has, on a dark square over the picture). A later click on a card, or anything else played or opened meanwhile, takes its place, and the episode isn't played (`startingEpisode`, `isStillWanted`).
- In the Kit: `WatchHistory.Entry.isBetweenEpisodes(finished:)` (played to its end here, or watched elsewhere, and not being watched again part way) and `played` (the plugin and quality it was played by).
- **Checked:** a new Kit test of both; `swift build` and `swift test` pass; the spinner pictured unseen (a temporary line, taken out after). **Not tried:** a real click on a card, which plays a film: it's the owner's to try.

2026-10-18, later still. **New Episodes on Home** (the owner: "bring this feature of sorting new episodes to the desktop app. And add the new episodes feature to home. Watchlist stays how it is."). The video app on a tablet has counted a series' new episodes since 2026-10-17 ("+1, +2": the episodes out since the owner last had none new to watch, that they haven't watched); the Mac now counts them the same way, and Home has a row of them.
- **The count** (`SeriesProgress`: `seen`, `fresh`, `freshAt`, `newEpisodes`, `withFreshEpisodes`, the tablet's own rule and tests): what's out after the latest episode seen when the last reading found nothing new left to watch; specials aren't counted; episodes already out when the owner was part way through aren't new. Kept with each series' record, which a series read before this is given at its next reading: those are due at once, once (`isDue`), so the row fills the first time Home is opened.
- **Home → New Episodes** (`series.newEpisodes`, put once on the owner's Home before the films' Continue Watching rows, `HomeLayout.addNewEpisodes`; on a new Home page too): those series, the one whose latest came out last first, each card with its "+N" in the corner. A click plays the episode to carry on with (`NextEpisode.toCarryOn`: the one last played if it isn't watched, as the next one started by itself and left before it was begun; else the one after it if it isn't watched; else the first new one), by the owner's rule, as Continue Watching's does; one left part way plays on from there; one never played here opens on that episode's page. View More opens the Watchlist. Reading the series' episodes when Home opens (every six hours) is what finds them.
- **Continue Watching Series** leaves out a series with new episodes: it's in New Episodes instead, and back in Continue Watching once they're watched. Its cards between episodes now play the episode to carry on with by the same rule.
- **The Watchlist is as it was** (the owner's word): its NEW EPISODE mark and its To Watch keep their own rule (a series caught up with that has an episode since: `hasNewEpisode`, `withNewEpisodes`, unchanged).
- **Checked:** 8 new Kit tests (the count, from the tablet's; the newest first; a record from before; the episode to carry on with; New Episodes out of Continue Watching and back; the row put on Home once): 244 in all, and `swift build`. Unseen, with a copy of the owner's records (put back after): all 334 of their series were read; none has an episode out since they caught up, so the row says so; with a made-up "+2" on one series, it was in New Episodes with its "+2" and gone from Continue Watching Series.
- **Corrected the same night**, seen in the tablet app's simulator: a series whose next episode had started by itself and been left before it was begun was carried on from the episode after that one; it's that one now (`toCarryOn`, a Kit test). Continue Watching's cards between episodes go by the same rule.

2026-10-18, night. **Films from torrents that froze or never started; a standard language; Back to a show's page; the top bar and the window's buttons over a film** (the owner's list, with pictures: a film's controls at 0:00 saying "98% here", the top bar's buttons over a film, a label "S1 E1 · FIRST PERIOD" over the picture).

- **The freeze** ("this can also stall the media player showing black screen until it says 100% here", "it gets stuck … a lot", "Pressing next episode, and using the top source currently gives a black screen that doesnt load ever", "Noticed that the ipad works fine for these files"). Reproduced with a test season made for it: three MKV episodes with Turkish sound marked as theirs, English beside it, and two sets of subtitles, as the owner's episodes are. They were seeded on this Mac only, with nothing from the internet, and played through the engine's own torrent player in the app's own film player. Switching the sound to English froze the picture for good, every time. mpv's log said why. At a film's first jump (a change of sound track, a click on the bar, or opening part way through, as Continue Watching does), it reads the MKV's cues from the film's last bytes, then asks for the place it's going on the same connection. The engine's film address had always closed each connection after one answer but never said so. FFmpeg 8.1, inside the player, keeps such a connection to ask again on, met a closed one, took the film for ended, and stopped. Every answer now says `Connection: close`. The video app on a tablet hands its player a torrent's bytes without an address, which is why it was fine there.
- **A torrent made both ways (v1 and v2) never played at all.** libtorrent's `info_hash()` names such a torrent by its v2 id cut short, so the pieces the player asked for were never matched to the film. This was found with the first test torrent (libtorrent 2.1 makes them both ways); the owner's are all v1. It's matched by the v1 id it was joined by now (`_v1`).
- "Checking what's here…" says how far it has looked ("… 35% looked through"), so a long look is seen to move. Measured on the way: a torrent's details came as quickly started the engine's way as the tablet app's (5 to 9 seconds for Sintel through the DHT alone, each way twice), so that's unchanged.
- **The standard language** ("Add a standard language in settings that is set to play every episode, for example English will be the standard from any Video,Series, Etc. Not any other language, subtitled too"). Settings → Player → Language: English as standard, 29 languages, or "Each film's own" (how films played before). Every film, episode and video plays its sound in that language when it has it. Its subtitles are only ever in that language, never another. Before, it was the film's own choice, which for the owner's episodes was Turkish sound and the first of seven sets of subtitles. The film's menus still change either, for that film. The video app on a tablet has the same setting.
- **Back from an episode goes to its show's page** ("When playing a show, and pressing back it always takes you to the shows page. Currently if we press continue playing, and then back, it takes you to the last screen"). The ✕ opens the series' page at that episode, whatever it was played from, and so does the last episode out ending (`leaveFilm`). A film goes back to where it was opened from, as before.
- **The top bar over a film** ("when the player is on, it shouldnt have the Sidebar,Customize,Search,Visualizer"). It had shown over every film since 2026-10-17. The loading screen's own rule at the window's outermost view said "show" whenever the bear wasn't up, and it overruled the film's "hide" further in. Now there's one rule at the outermost view (`AppModel.topBarAway`): away for the bear, a film, a picture with the whole screen, and the big cover.
- **The window's three buttons in full screen** ("When in fullscreen it should have the 3 button, exit, minimize, maximise, only when the mouse is moved and disappears"). They're drawn on the picture where macOS's own would be (macOS's are in the strip that's kept hidden), and come and go with the controls (`FullScreenWindowButtons`). Red closes the window, stopping the film first. Yellow leaves full screen and goes to the Dock (macOS's own does nothing in full screen). Green leaves full screen. The same over a video or the visualizer with the whole screen. A window closed while a film plays stops the film too, which was left playing unseen before.
- **"S1 E1 · FIRST PERIOD" over the picture** ("it reads information behind the video"). It was the tooltip of the Continue Watching card that had just been clicked, from Home under the film. macOS shows a view's tooltips wherever it lies, under whatever covers it, until the view is hidden. So the page under a film, or a full-screen picture, is now hidden while it's covered, and back as it was after (`PageUnderPicture`).
- **Checked:**
  - `pytest`, including 2 new tests (each answer says its connection closes, then closes it; a torrent made both ways is matched by its v1 id), and `ruff`.
  - The Sintel check: read over its address at 1.5 MB/s, every range on a connection of its own, 494 parts, 0 wrong.
  - 4 new Kit tests (what the player is told for a language); `swift build`, and `swift test` (248).
  - In the unseen copy with the test season. Before, the sound switch froze the film at 15.8 s and 22.2 s, and the next episode's switch at 23.0 s. After, these all played on: a sound switch, a subtitles switch, a jump ten seconds on, the next episode opened part way through, and a sound switch there. The sound came up English and the subtitles English by themselves.
  - The top bar's buttons were hidden under a film (shown before the change), and the page under it was hidden and came back after.
  - `MUSICORG_BENCH`: `openfilm` takes several films, and web addresses; new `sound=` and `subs=` steps; the `film` line says what's in the top bar and whether the page under the film is hidden.
- **Not tried:**
  - The owner's own episodes. Their torrents are theirs, so the fault and the mend were shown with a test season made for it.
  - The window's buttons on the real screen by hand.
  - Back from a real episode played from Home (it takes the calendar's way to an episode's page, which works).
  - A tooltip by hand.

2026-10-22. **Bear Media packed to try on another Mac, with an uninstaller; and a slow skip noted** (the owner: "is it possible to wrap up bear media so a friend can try using it in a different country, by downloading, or unloading a zip? of course after hes done testing it, it needs a full uninstall, to delete any trace of it from his computer", and "Even with a film fully loaded, it still gets stuck for about 5 seconds when skipping time").

- **Packaging was on the "Not yet" list.** The owner was asked, and chose "Yes, start it". Their friend has an Apple Silicon Mac. The uninstaller keeps the music and films he downloaded (the owner's choice).
- **`scripts/package_app.sh`** makes `app/build/package/Bear Media.zip` (176 MB). It holds a folder with three things:
  - **The app, with everything it needs inside it:** the engine; python.org's Python 3.12 (this Mac's own, made to point inside the app); the .venv's packages, without the test and lint tools; and ffmpeg, ffprobe, fpcalc and deno. Nothing is downloaded to make it. It's built for Intel, so on Apple Silicon all of it runs through Rosetta. The app finds the engine inside itself first (`EngineProcess.packedEngine`). The engine's launcher sets Python's home, its certificate list (certifi's) and a PATH that starts at the app's tools, and nothing is written into the app while it runs. Signed ad hoc, not notarized: that needs a paid Apple developer account.
  - **The uninstaller** (`scripts/package/Uninstall Bear Media.command`, a copy inside the app too). It closes the app, lists what goes, waits for a typed "yes", then moves to the Trash: every copy of the app, its settings, sign-ins and paired devices, caches, logs, what macOS keeps for it (window places, HTTP and WebKit stores), and in each library it made or opened (found by the engine's settings and the app's profiles) its records (`.musicorg`) and unfinished downloads (`_Staging`). It resets the folder permissions macOS gave it and forgets it among apps. The songs in each library's Music folder, and the films and videos in Movies, stay.
  - **A Read Me:** opening it the first time (one Terminal line, or System Settings → Privacy & Security → Open Anyway), making a library, and taking it off again.
- **Nothing of this Mac is in it:** no settings, sign-ins, plugins, libraries or paired devices. The app starts as it would for anyone, with the four plugins it brings. The only trace is the app program's own build folder names (this Mac's user name and the project's public layout), from compiling.
- **A first start with no library** has **Make a New Library** beside Choose Library Folder… (`AppModel.makeLibrary`): "Bear Media" in the Mac's Music folder, or "Bear Media 2" where a folder of that name isn't a library.
- **A slow skip** (over two seconds) is noted in macOS's log, saying how long it took, how much of that was waiting for the film's bytes, how the picture was decoded, and where the sound went with its delay. Read it with `log show --predicate 'subsystem == "org.musicorganizer.app"' --last 1d`. The owner's 5 seconds couldn't be made to happen here:
  - local files skipped in 0.5 s (H.264 1080p) and 0.8 s (HEVC 10-bit 1080p, decoded by the Mac's chip), both with keyframes ten seconds apart;
  - the same films from a fully arrived torrent skipped in 0.35 s and 1.0 s;
  - all with the sound going to the Apple TV.

  With mpv's log on, its lines now carry the time.
- **Checked:**
  - **The packed engine in an empty environment with a scratch home:** `doctor` found every tool inside the app, and the engine's data and settings went to the scratch home. Every library it loaded came from the app or macOS (`DYLD_PRINT_LIBRARIES`), and secure connections had 121 trusted roots.
  - **The app with the packed engine in the scratch home and no library:** "Make a New Library" pictured on the first start; pressed, it made the library and opened it.
  - **The uninstaller in the scratch home, under a made-up app id** (so this Mac's own Bear Media couldn't be reached): what it should take went to the scratch Trash; the songs, a video, Reports and `_Replaced` stayed.
  - **The zip, unpacked:** the app's signature holds and its engine runs. macOS's Gatekeeper refuses it as expected (not notarized), which the Read Me's first step answers.
  - `swift build`, `swift test` (248).
- **Not tried:** an Apple Silicon Mac, and Rosetta; the steps of macOS's own that can't be run here without touching this Mac's own Bear Media, which shares its id (resetting the app's folder permissions, deleting its settings, Spotlight finding the app); a real 5-second skip.

2026-11-05. **TMDB, with the owner's own key** (the owner: "i would like to add the TMDB api key, and setup that function", then TMDB's Popular, Top Rated and Upcoming in the Finders' list menus, the calendar's "Watchlisted" and "General", cast photos that open their films, budget and revenue, "only show original language" as a drop-down of All, English and every other language, and a child's profile kept to some ratings; the owner chose Australia for ratings and release dates).

- **`tmdb`** (new module), the only one that talks to TMDB, read-only, with `requests`: `tmdb.status`, `tmdb.connect`, `tmdb.forget`, `tmdb.facts` (original language and Australian rating), `tmdb.catalog` (in `addon.catalog`'s shape, each title by its IMDb id), `tmdb.details` (cast with photos, a film's budget and revenue), `tmdb.person`, `tmdb.imdb`, `tmdb.calendar`. New enums: **TMDB list**, **Australian rating**. What TMDB says is kept in memory while the engine runs; nothing is written. Four questions at once at most.
- **The key is the computer's, not a profile's**: `accounts.json` gained a `computer` part (`config.load_computer_account`, `save_computer_account`), so a child's profile is served by the same key. A profile's sign-ins are written as before, and keep the computer's part when they are. Deviation from the brief, which said "like Last.fm's" (per profile): a child's profile would otherwise need the key typed again to be kept to its ratings.
- **The app:** Settings → Plugins → TMDB (the key, never shown again once saved; TMDB's own sentence; Original Language). Movie Finder and Series Finder offer TMDB's three lists after the plugins' (`TMDB.addon` in the Kit), and with a language chosen show only what TMDB says was first made in it; what TMDB doesn't know is left out, and while nothing on a page is kept the next page is asked for by itself (`TitleFilter`, `TitleRules`). A film's page shows its cast with photos (`CastRow`), a click opens their page (`PersonView`), and its budget and revenue. The calendar has Watchlisted and General. A child's profile's menu has Films and Series Rated (G, PG, M, MA15+, R18+; `Profile.allowedRatings`), which keeps its Finders, Home's plugin rows, the calendar's General and people's pages to those, a title with no Australian rating known left out.
- `MUSICORG_TMDB_API`: for a check only, TMDB's address in place of the real one.
- **A calendar day with more on it than fits** now shows as many as leave room for its "+n more" line; before, a day with room for one showed none of them and only "+n more" (seen with General, where every day is full; the Watchlisted view's days are the same cells).
- **Checked:**
  - 14 new engine tests (`test_tmdb.py`: the key's two shapes, kept for the computer and never given out over RPC, a refused key, replay, facts, the lists, details, people, the calendar's Australian dates), with TMDB stood in for (`_http` replaced: no test reaches it). The whole suite: 2,380 passed, 5 skipped; `ruff check` clean.
  - 8 new Kit tests (`TMDBTests`: the language list, the rules for language and ratings with unknowns left out, a child's ticked ratings, TMDB's lists offered as a plugin's, its answers read, the month's releases on their days, the money's words). `swift build`, `swift test` (256).
  - **Unseen, with a stand-in TMDB on this Mac** (`MUSICORG_TMDB_API`; made-up answers, a made-up key in a scratch home): Settings → Plugins → TMDB with a key saved; Movie Finder on TMDB – Popular with English chosen, showing only the half the stand-in calls English; a film's page with its cast and its budget and revenue; a click on the cast opening their page, and a click on one of their titles opening its page by its IMDb id; the calendar's General, films on their Australian day and new series on their first.
- **Not tried:** a real TMDB key or TMDB itself (the answers' shapes are TMDB's documented ones, and the 401 for a wrong key was seen for real); a child's profile kept to ratings in the running app (the Kit's tests cover the rules); Home's rows for such a profile. **Anime isn't known to TMDB by Kitsu's ids**, so a child's profile kept to ratings shows no anime.

2026-11-05, evening. **Videos → Movies is Videos → Movies/Series, laid out as the tablet app's Downloaded page** (the owner: "add the changes that were made to Bear Media II last night, involving sorting movies/series in downloaded. On bear media it would be under videos> Movies(rename to Movies/Series). And then the layout would be as discussed for bear media II").

- **The page:** what's in the Movies folder (not its videos folder or its 18+ folder, which have pages of their own) as poster cards: Movies, then Series, then Anime, the newest first, with a film's size or "3 episodes" under each. A film's card plays it; a series' card opens its page. Right-click: Play, Open Its Page, Show in Finder, Convert for Phones and Tablets, Move To, Move to Trash… (a series' card: every episode of it here, after a yes). Open File… is still at the top.
- **A series' page marks what's here, wherever it's opened from:** a Downloaded capsule in the accent colour and an edged row on each episode on this Mac, "Season 1 · 2 downloaded" in the season menu, and a badge under Add to Watchlist ("3 episodes on this Mac", or for a film "Downloaded to this Mac"). A downloaded episode chosen, or a downloaded film, has **On This Mac** above the plugins' ways to play: Play plays the file, as its title, so it counts as watched and goes in Continue Watching. Opened from Movies/Series, a series starts at the first season with an episode here, and an episode's ✕ comes back there.
- **The next episode plays from its file when it's here too**, with no plugin asked, so a downloaded season plays on without the internet.
- **Which title each file is:** the Mac didn't record it, so it's read now from where the file is and its name, by the engine's own naming rules (`KeptFile`, `KeptShelf` in the Kit), and tied to its plugin title (`KeptTitles`, kept by the app on this Mac, not in the library): noted when a film or an episode downloaded from its page is kept (`PendingKeeps.Keep.film`), or else found once by its name among the plugins (`addon.search`: the same name and type, and a film's year or one either side). One not found is looked for again a week later; a series not found opens as a list of its files. A little of each title's details (summary, cast, genres, the downloaded episodes' titles) is kept with it, so a series' page whose plugins can't be reached shows the episodes that are here.
- `VideoFiles.File` has the date the file came (`added`); `MediaDetails.Video` can be saved; `MediaStream.file` plays a file as a plain address.
- **Checked:**
  - 20 new Kit tests (`KeptShelfTests`: reading films, episodes, specials and anime films; a film and its converted copy as one card; the order of cards and episodes; names the disk couldn't hold; matching by name, type and year; looking again after a week; the page offline; a keep remembering its title, and one remembered before still reading).
  - **Unseen, with a scratch Movies folder of small test films** (three films, two series, an anime): the page as above, with Parasite, Idiocracy (its file says 2007, Cinemeta 2006), Nosferatu, Silo and Frieren found by name and a made-up series not; Silo's page with its badge, "Season 1 · 2 downloaded", the two episodes marked, and "S1 E2 on This Mac" once one was chosen; the made-up series as a list of its file. The first run showed two faults, both fixed: an earlier look at the folder could end after a later one and put its files back (only the latest counts now), and cards that came while titles were being looked for weren't looked for.
  - `swift build`, `swift test` (276).
- **Not tried:** Play from On This Mac in the running app (the hidden copy mustn't make sound or take the media keys), the next episode played from its file, and the page offline in the running app. Not built from the tablet's page: Download Season.

2026-11-05, night. **A video app can wait for its watching to change** (the owner's yes, asked whether its watching could reach every device "automatically", within seconds while they're open): `GET /sync/v1/watching?after=<the revision it has>` waits while the profile's watching is still at that revision and answers as soon as the app gives a new one (another device's sync, or a change on the computer), or after 50 seconds with 304 and no body. `hello`'s `accepts` says `"watching_wait"`, right after `"watching"`.
- Nothing more is shared: it's the same watching, to the same paired devices.
- Waiting doesn't keep the computer awake, and a 304 isn't a sync in Settings → Sync's list; an answer with a change is both, as before. At most eight wait at once (one more is 304 at once). Switching sharing off, or the device hanging up (looked at once a second), ends a wait without an answer.
- `sharing.wait_for_watching` waits on a condition that `set_watching` and `Share.stop` tell; the watching file is read again only when the app gives a new one.
- **Checked:** 11 new tests (`test_sharing_wait.py`: answered at once when not at that revision, as soon as it changes, 304 after the wait, another profile's change not answering, not kept awake, not a sync, the most at once, sharing switched off, a device hanging up, a key that isn't paired); the four tests that list `accepts` updated; `pytest` 2391 passed. Tried end to end with a video app in the simulator, against a share on loopback with made-up devices and a stand-in for the app's part: a second device's Watchlist change reached the waiting video app in under two seconds, a change given as the computer's in milliseconds, a 304 came after 50 seconds and the next wait followed at once, and leaving and coming back ended and began a wait.
- **Not tried:** with the real app taking the watching (`watching.changed` → `watching.set`), and on the home network rather than loopback.

2026-11-05, night. **Bear Media opens on a film** (the owner, with a picture of a bear cub on a hill under the stars and the app's mark: "turn this Picture into a Video ... the loading screen", the star made the mark as a moon moving from the right corner to the left while the background passes, the bear 4K with blinks, fur and grass in the wind, twinkling stars and paws that move; then "make it 3 seconds like the other opening screens", "redo the bear. it doesn't look nice" and "use a bear like ted").
- **The film** (`app/Resources/Opening.mp4`, 3840×2160, HEVC, 30 frames a second, 7.4 MB, no sound; its first picture `Opening.jpg`): a plush teddy bear on a grassy hill at night; a moon with the mark on it (two orbs, dark brown and orange, chasing round a play button, two turns in the three seconds) crosses from the right corner to the left, fading in and out at the ends; the bear's head and eyes follow it and look back to the right with a blink for the next one; it breathes, flicks an ear, lifts a paw, rocks a foot; two bands of trees slide past at two speeds (blurred as a camera would see them), the grass and the fuzz of its fur move in a travelling wind, the stars twinkle. Every movement goes round a whole number of times in the three seconds, so the loop has no seam (the last frame to the first differs no more than any two frames next to each other).
- **Drawn entirely in code**, `scripts/loading_video/render.swift` (system frameworks only): the bear is a soft 3D solid of rounded shapes melted together, each pixel found by following a ray into it and lit (a warm key, the sky, the moon as a cold rim, soft shadows, occlusion), with a plush pile texture and hairs standing out round its outline; everything else is Core Graphics; the frames go straight into an HEVC file. `scripts/make_loading_video.sh` makes it (a few minutes), and `--upright` a 2160×3840 one too. Neither picture the owner showed is in it or in the repository: the first is a watermarked stock picture and the second a film's bear, so the scene, the teddy and the moon are original in their spirit.
- **The loading screen** plays it in a loop through the window server (`OpeningFilm`, an `AVPlayerLayer` with `AVPlayerLooper`, its picture under it so nothing flashes), until the library is read and the first page made under it, and **never less than three seconds now** (`AppModel.bearAtLeast`: one whole play; five before). With macOS set to reduce motion, its first picture is shown still. `BearLayers` (the bear moved by Core Animation) is gone, and with it `BearDrawing`'s parts; the drawn bear stays as the icon's. `build_app.sh` and `package_app.sh` put the film in the app.
- **Checked:** the film's frames looked at, at 4K and as contact sheets of the loop, landscape and upright; AVFoundation reads it (3.0 s, 3840×2160, 30 fps, playable) and `AVPlayerLooper` loops it with no error (looped twice in 7.5 s); `swift build`, `swift test` (276).
- **Not seen:** the film on the loading screen of the running app (the owner's copy was open while this was made; it shows at the next start after `build_app.sh`).

2026-11-05, night. **The TMDB key goes to paired devices** (the owner: "make the TMDB api that was imputted into Bear Media, pass over to any synced apps ... This will account for all accounts. So for C, D, ion. They all connect to D's inputed api key").
- `GET /sync/v1/tmdb` (section 3): a device paired with any profile is given `{ "key" }`, the computer's key (null when none is saved). The key is the computer's already, so every profile's devices get the same one. Nothing else changes: it's never logged (the log says only "given" or "none saved"), never over RPC, never to a caller that isn't paired. `tmdb.for_devices` reads it.
- The rule under Secrets in CLAUDE.md and the privacy policy (`Legal`, `docs/PRIVACY.md`) say so.
- **Checked:** 6 new tests (`test_sharing_tmdb.py`: given to a device of this profile and of another, null with none saved, refused without a key or with a wrong one or after a device unpaired itself, never in the log); the sharing and TMDB tests (133); `ruff`.

2026-11-06. **A video app is set up from the Mac with one code** (the owner: "Is there a way to automatically pair the accounts to any new devices? So that i dont have to pair every new device to each account, and it grabs the plugins, etc from that account?"; asked, they chose that it still takes a code, and that every plugin is copied, one set up by its own address too).
- **Settings → Sync → Add a Device** shows one six-digit code (`sharing.setup`, with the app's profiles: each one's id, name, child mark and Australian ratings; `DeviceSetup` in the Kit). The engine keeps them only in memory, with the code.
- **`POST /sync/v1/setup`** (section 3, "Setting up a video app from the computer"): with the code, a device is told every profile (a hash for it, its name, child mark and ratings), the plugins (name and address, the set-up an address holds included; never one for adults only, nor one not read over the web) and a pass good for five minutes. **`POST /sync/v1/pair` with the pass** pairs each account with its profile, whichever is open, one key each, as by hand: a line of its own in each profile's list, and the old place kept by its key or its own id. `hello` says `"setup"` before `"forget"`; `sharing.status` says `setting_up`.
- A set-up code and a pairing code are apart (each request takes only its own, and says so of the other); wrong codes and passes count together; `sharing.stop_pairing` ends both, and a pass not used up.
- The sharing promise (CLAUDE.md, ENGINE_API section 3) and the privacy policy (`Legal`, `docs/PRIVACY.md`, dated 6 November 2026, which dates the terms too) say what's given: with the TMDB key, the plugins' addresses are the only secrets a device is given, and only one with a code.
- **The video app's side** (a separate project) sets itself up from the answer: each profile an account (the one set up from it before, else one of its name, else the untouched first account, else a new one; a child's profile makes a child's account), each paired, the plugins taken in the Mac's order.
- **Checked:** 12 new engine tests (`test_sharing_setup.py`: what a device is told, each account paired with its own profile, the pass's profiles and five minutes, wrong passes counted with wrong codes, the code once and running out, the two kinds of code apart, set up again keeps each line, nothing logged or kept, profiles that can't be read, sharing off, the RPC, `hello`); the whole engine suite (2,409 passed) and `ruff check`; the Kit's `DeviceSetup` and the newer status (2 tests), `swift build` and `swift test`. **End to end** on this Mac's loopback: the engine's own share in a scratch home with three made-up profiles (one a child's kept to G and PG) and made-up plugins (one adults only) served here, and the tablet app in a fresh simulator with only its first account: a wrong (run-out) code refused in words, then the right one made "Me" into D and added C and the child's account (G and PG), each profile's list on the computer had one line, only the two plugins that aren't for adults were read, D's and C's Watchlists came from their own profiles at their first syncs, and setting up again found the same three accounts and kept one line each. Settings → Sync and the Add a Device sheet looked at in the app's unseen copy (a temporary line showed the sheet with a made-up code; not committed); that showed the code and its time drawn over each other, now stacked.
- **Not tried:** the real Mac app with sharing on and a real device on the home network; Bonjour finding the Mac from Set Up From Your Mac.

2026-11-06, later. **The plugins at every sync** (the owner, told that plugins and profiles added on the Mac later wouldn't reach devices set up before: "you can do all the worth fixing or adding").
- **`GET /sync/v1/plugins`** (section 3, "The computer's plugins, at every sync"): a device paired with any profile is given the same plugins a set-up gives (never one for adults only), with the hashes of the computer's profiles and a revision. `hello` says `"plugins"` between `"setup"` and `"forget"`.
- **`sharing.profiles`** (section 2): the app gives the engine every profile whenever sharing is switched on and whenever the profiles change (`AppModel.giveProfiles`); only their hashes are kept, in memory.
- The tablet app keeps its plugins in step while its switch is on (on after a set-up): a plugin added on the Mac comes, one removed there goes, one added on the device stays; and it says when the Mac has a profile it hasn't been set up with (adding it still takes a code).
- The sharing promise (CLAUDE.md, section 3) records the widening: the plugins now go to any paired device that asks, not only one with a set-up code; nothing of a profile but its hash.

2026-11-06. **Download Season on a series' page** (the owner: "you can do all the worth fixing or adding"; until now the page built from the tablet app's had everything but this).
- Beside the season's menu: **Download Season**, for every episode of that season that's out and not on this Mac or on its way. The owner chooses a quality, and with it the plugin, from the ways to play the first of them (each quality once, best first); each episode is then taken by the next-episode rule among what can be downloaded (that quality from that plugin, else the next plugin in their list with it, else it's left and named: "Downloading 2 episodes of Season 1. Not found in 1080p: E03."). Each is kept as Download on its page keeps it (`PendingKeeps`, carried on after a reopen, listed in Downloads), into Series or Anime by the engine's naming rules. `SeasonDownload` in the Kit.
- **Episodes in one torrent wait their turn** (`SeasonQueue`, kept on this Mac): the engine keeps one film of a torrent at a time (a second keep of another file of it would have taken the first one's place), so the first is kept and each next is asked for once the one before has been kept, couldn't be, or was stopped, the torrent left first (`torrent.stop`) so its next file starts clean. Listed in Downloads as waiting, with a ✕; carried on when the app opens. Nothing new in the engine.
- Not in the Finder kept apart, and not while the plugins can't be reached (the page shows only what's here then). The summary is said as information, not as "That didn't work".
- **Checked:** 7 new Kit tests (`SeasonDownloadTests`); `swift build` and `swift test`. In the app's unseen copy, with a made-up series plugin served on this Mac and generated films, into a scratch Movies folder: the season wanted episodes 1 to 3 (4 wasn't out), offered 1080p then 720p, kept E01 and E02 byte for byte in `Series/Made-up Show/Season 1/` and named E03 as not found in 1080p; the waiting rows pictured in Downloads. Temporary lines for those pictures weren't committed.
- **Not tried:** a real season pack from a real torrent (the waiting turn was checked by tests and by reading, not with a torrent).

2026-11-06. **The loading screen is the name in particles** (the owner: "a 3 second 4k video, of particles, of various different colors swirling around to come together to resonate the name of Bear Media ... about 1 second for the name"; of four sketches of the name they chose "Honey"; then "make the swirls similar color to the yellow/brown title name ... replace this video with the loading screen on all bear media apps. Once the 3 seconds pass, it doesnt repeat, it just stays like that until the app is ready").
- **The film** (`app/Resources/Opening.mp4`, 3840×2160, HEVC, 30 frames a second, 11.9 MB, no sound; its first picture `Opening.jpg`): 30,000 particles in the name's browns, ambers and golds fade in, swirl round as a spiral galaxy of three arms, and spiral in onto the letters from left to right (about 1.3 to 2.0 s), each ringing as it lands while a wave of light runs along the name; the crisp name comes in under them, with its glow, and a band of light passes over it in the last second. The name is the "Honey" sketch: "Bear Media" in Arial Rounded MT Bold, two round ears on the B, deep brown (left) to honey yellow (right).
- **Drawn in code**, `scripts/loading_video/render.swift` (Core Graphics and Core Text, frames straight into HEVC), in place of the teddy's renderer (in the history at b82aa4c). `make_loading_video.sh` is unchanged; `--upright` makes the 2160×3840 one, with the name narrower so a tall phone's screen doesn't cut it.
- **Plays once and holds**: `OpeningFilm` is an `AVPlayer` that pauses on its last picture (no looping), and says when it has played through (`ended`); `RootView` keeps the screen up until then as well as until the app is ready (`AppModel.showingBear`), so the name is always whole before it fades, however late the film began. With macOS set to reduce motion, the name is shown still. A film that can't play holds the screen for at most five seconds.
- **Checked:** the film's frames looked at (contact sheets of both shapes, the last frame of each, a 4K crop); `swift build`.

2026-11-06, evening. **The unseen copy no longer waits for the loading film** (`Snapshot`, a developer's check): its window is never drawn, so since the name-in-particles opening (which waits for the film to play through) every picture said "Still getting ready". It now goes straight to the app, as a timing run (`Bench`) already did. The app as the owner sees it is unchanged.

2026-11-07. **A Finder loads more by itself** (the owner, after the same change in the video apps: "can you make the same changes to bear media. the automatic refresh"; there: "Instead of having to press show more, it automatically loads to fill the page. if the person is scrolling and hits the bottom, it automatically loads another set"). `MediaGrid` (Movie, Series, Anime and the adults' Finder, and Video Finder → Explore's channels) asks for the next set whenever its last dozen cards are in sight or nearly (each card noted as it comes into sight and goes, in the lazy grid), so a page that isn't full fills and scrolling to the end brings more. Show More is gone; a set that couldn't be had says why, with Try Again.
- **Checked:** `swift build`, `swift test` (285). In the unseen copy, against Cinemeta's Popular, with a temporary count line (removed): at the window's own size, 50 films and 21 in sight, nothing more was asked; made 5,000 points wide, with all 50 in sight, it asked for the next set (96), still at the end it asked again (142), then stopped once the end was out of sight. Not clicked in the owner's own copy.

2026-11-07. **Posters are decoded once and kept ready to show** (the owner, asked whether the iPad's new poster store should be used on the Mac too; the aim is smoothness, with nothing looking or working differently). `WebPicture` (every picture from the web: the Finders' and Home's posters, the Watchlist, Videos → Movies/Series, channels, videos' frames, cast photos, the calendar, a film page's background) no longer uses `AsyncImage`, which fetched and decoded a picture again, at its full size, every time its card came back into view. A new store, `Pictures` (modelled on the song covers' `Covers`), fetches each picture through URLSession as before, decodes it with ImageIO off the main thread, just big enough to fill the frame it's drawn in (each call site says its frame; a film page's background, which has none, no bigger than the screen), four at a time, and keeps it in memory (`NSCache`, 256 MB, about 260 posters), so a card scrolled back into a list shows its picture at once. The placeholder tile and `failed` (which channel cards use to find a new picture) are as they were; an answer that isn't a picture (a 404) counts as failed, as an address that has gone.
- **Checked:** `swift build`, `swift test` (285). In the unseen copy, with a temporary count line (removed): Movie Finder's, Series Finder's and Anime Finder's first screens loaded all 42 posters each, from the web and from URLSession's cache, none cancelled or failed, decoded at 300×450 (Cinemeta's own size: never enlarged); Anime Finder scrolled to its end and straight back up, all 14 cards that came back were ready at once, with nothing fetched or decoded; Popular, then Horror, 21 of Horror's 42 were already kept; a film's page drew its poster, then its 1920×1080 background, as before. The pictures looked as they did. In the very first run, on a new engine home, the first screen stayed as tiles until a scroll, with no record of why; it didn't happen again in five runs, cold or not. Not clicked in the owner's own copy.

2026-11-07. **A child's Finders, and the language filter, fill much faster** (the owner: with a child's ratings chosen, Movie Finder "is extremely slow to find movies"; asked, they chose to change `tmdb`'s rule: "Yes, change the rule").
- **The engine keeps what TMDB said of a title's facts** (its TMDB id, original language and Australian rating) in the app's cache folder, `tmdb/facts.json`, through `fileops.write_cached`, read the first time a fact is wanted and written after a question that learned something. So a title is asked about once, not again each time the app opens. "No rating" and "not known" are believed for two weeks, then asked again (a new film is often rated in Australia a few weeks after it's listed). Until now it was memory only.
- **Eight questions to TMDB at once** (four until now).
- **The app asks in tens** (`TitleFilter.together`, fifty until now: nothing of a page showed until all fifty were answered), and **a list asks its plugin for more while fewer than 40 of its titles are still waiting** (`waitingCount`, `MediaGrid`'s `mayAskMore`), so asking runs on across pages instead of a page at a time.
- Deviation: `CLAUDE.md`'s `tmdb` entry and `docs/ENGINE_API.md`'s `tmdb.facts` said memory only and four at once; both are changed, at the owner's word.
- **Checked:** `pytest` (a new test: kept across a restart with nothing asked again, "no rating" asked again after two weeks, a damaged file ignored), `ruff`, `swift build`. The same asking in the video apps was timed in the iPad simulator against a stand-in TMDB: a child's Movies had 3 films after a minute before, a full screen within 15 seconds after. Not timed on the Mac.

2026-11-09. **A child's Finders show what's rated for them, quickly** (the owner: "extremely slow to get ratings from movies for the kids accounts", then "on a TMDB ask, 3 movies have appeared, and its been over 5 minutes" and "it may record them, but they dont show up"). Three faults, and the asking made faster:
- **Lists ended at their first page.** Cinemeta's Popular now says `hasMore: false` on its first page of 48, with more pages after it saying `hasMore: true`. `addons.catalog` believed it, so every profile's Popular ended at 48 films, and a child (G and PG) saw the three among them. Now an add-on's "more" is believed and its "no more" isn't taken at its word on a page with films on it: the next page is asked for, and the app stops at a page with nothing new, as it did. One question more at a list's real end.
- **A question that failed hid its film.** The app took a `tmdb.facts` question that didn't come back (the engine restarting for a profile switch, TMDB busy, no connection) as "TMDB doesn't know it": the film was hidden from a child until the app was opened again. Now the engine leaves out of its answer a title TMDB couldn't be asked about just now, and the app puts it back in line (`FactsQueue` in the Kit): asked again a few seconds later, the engine being away never counting against it, given up as unknown after five tries of TMDB's own.
- **Asked steadily**, as the tablet app is since 2026-11-07: eight questions out at once, a title each, each taken up as soon as another is answered, and what's answered shown five times a second (each alone redrew the page of cards thirty times a second). Before, ten at a time, each ten waiting for its slowest.
- **TMDB over connections kept open** (`tmdb._session`): a question on a new connection took about 600 ms from this Mac, 230 ms on one kept open (measured). One stale connection is asked again afresh. Eight at once in all, however many ask (`tmdb._gate`).
- **A film in one question**: TMDB takes a film's IMDb id in `movie/<IMDb id>` with `append_to_response=release_dates` (checked with the owner's key: Fight Club R 18+, Finding Nemo G), giving its TMDB id, language and Australian rating at once, where `find` and then the releases were two questions in a row. A series is still `find`, then its ratings (TMDB takes no IMDb id there); a film TMDB has none by goes to `find` as before.
- **What's learned is written at most every two seconds**, and two seconds after the last answer (never put off, the tablet app's lesson), and when the engine stops (`tmdb.flush`).
- **Checked:** `pytest` (2,418), `ruff`, `swift build`, `swift test` (289, four new for `FactsQueue`). In the unseen copy against a stand-in TMDB on this Mac (230 ms an answer, about one film in five G or PG; a made-up key in a scratch engine home), as a child allowed G and PG: from a cold start the page had 9 films three seconds after the list came and 36 by eleven seconds, every film one question, about 290 checked in 18 seconds. Opened as an adult and switched to the child on Movie Finder (`MUSICORG_BENCH`'s `profile=`), with a temporary log line (removed): before the list fix, Popular stopped at 48 and the child's page kept 10 of them; after it, the list went on to 295 titles in 14 seconds and the page filled. Not tried with the owner's own profiles or the real TMDB in the app.

2026-11-09. **Play All, the closing credits skipped, and an orange tick with how far**, as the tablet and TV apps have them since 2026-11-07 (the owner: "implement the changes ... that havnt been implemented into bear media. mac version"; asked whether the first two could join torrents without a click, they chose "Yes, change it", recorded in CLAUDE.md's torrent promises).
- **Play All** beside Download Season on a series' page: the season showing from its first episode out, in a quality (and plugin) chosen once from that episode's ways to play (`SeasonDownload.choices(playing:)`), each next episode after it by the next-episode rule, on into the next season, whatever Settings' switch says, until the player is shut or something else is played (`AppModel.playAll`, `playingAll`). Not in the Finder kept apart, and not while only what's on this Mac can be shown.
- **The closing credits skipped**: with Settings → Player's next-episode switch on, or Play All, an episode over five minutes goes on to the next one out 45 seconds from its end (`FilmPlayer.onCredits`), and counts as watched then (45 seconds from the end of a short episode is short of nine tenths). After the last one out, nothing: it plays to its end and shuts, as before.
- **"✓ 56%"**, black on orange: how far a film or an episode begun and not watched got, beside each such episode in its series' list and before a movie's length on its page, and nowhere else (not on cards: the owner's word on the tablet). Kept on this Mac by the film's or episode's id (`PartWatched` in the Kit, the 500 latest, in the profile's settings like its other records); else the Continue Watching place a paired device shares (`AppModel.howFar`).
- Not brought over: the tablet's "a jump in a torrent waits" (its own torrent engine; the Mac's engine is another), and its Back after a binge (the Mac's ✕ already opens the series' page at the episode last played).
- **Checked:** `swift build`, `swift test` (291: `PartWatched`, Play All's choices). In the unseen copy: a series' page with Play All beside Download Season and "✓ 56%", "✓ 20%" on two episodes given a made-up record; a movie's page with "✓ 62%" before its length. Play All and the credits skip weren't played through (no film is played in the unseen copy): they follow the tablet's, checked there on the TV emulator.

2026-11-09. **Next Episode from 95% of an episode, and nothing moves on before the end** (the owner, for every app: "At 95% of runtime, it offers the play next episode" and "It doesnt move automatically to the next episode before the film ends"). Next Episode shows in the top right corner from 95% of an episode (`NextEpisode.isOffered` in the Kit, with a test), whether the controls show or not; until now it was there the whole episode, with the controls. The closing-credits skip of the same morning is gone (`FilmPlayer.onCredits`, `AppModel.creditsReached`): with Settings → Player's switch on, or Play All, the next episode starts by itself at the very end, as before the skip. Settings → Player's note and Play All's words say so.

2026-11-09. **A paired device's sync no longer holds the window up for seconds; switching to a big profile is quick again** (the owner: "is there a reason why swapping between C and Zion to D, takes 19 seconds?"). Recorded with `sample` while the owner switched: opening D took 0.6 s of the main thread, but every sync of a paired video app took it for seconds: the app takes what the device sent (`takeWatching`) and gives the engine every profile's watching (`giveWatching(all:)`), and `WatchSync.stamp` made a new ISO 8601 formatter for every date it wrote, two thousand and more for D's history (0.47 s for 2,400 on an idle run; seconds on the busy Mac, for each profile). A switch that came during one waited behind it. Now the formatter is made once (as `Released`'s readers are; `engineDate` and `SharingStatus.date` too), what's given is written out and encoded off the main thread, and `WatchSync.merge` finds a title it knows by its id at once (it searched the whole history for each line). D's records written out in 0.033 s. Also looked into: series without a poster in TMDB's Popular series are new ones (2026 and 2027) that neither TMDB nor the add-ons' picture service has artwork for yet (the service answers 404 for their poster and background); nothing to fix.

2026-11-09. **Previous Episode and Next Episode in the film player's controls, whatever the time** (the owner, for every app: "There should always be a button to skip to the next episode. incase it was loaded incorrectly. This would take the same quality, version, into consideration. This button is not considering the time of the show. A previous episode and after button"). Beside the skip buttons whenever the controls show, for an episode with one before or after it; each plays it by the next-episode rule (the same quality from the same add-on, else the next with it, else its page), from its file when it's on this Mac. The episode before is `NextEpisode.before` in the Kit (tested): the one before in its season, or the last of the season before, never a special. Next Episode's own button from 95% stays as it is. Checked: swift build, swift test (293); not looked at playing an episode in the app (the unseen copy opens a film, not an episode).

2026-11-09. **"Are you still watching?" after three episodes** (the owner, for every app: "add are you still watching on all apps, after 3 episodes"). Episodes that start by themselves at the end of the one before (Settings → Player's switch, or Play All) are counted; a click or a key in the player, or anything started by hand, starts the count again. Once three have started by themselves, the next one waits over the last picture under "Are you still watching?" (with what's next), Continue Watching (Return) playing it as Next Episode does, Stop shutting the player. `StillWatching` in the Kit (tested), `AppModel.filmEnded`, `keepWatching`, `stopWatching`; Play All's words say so. swift build, swift test (294); not looked at playing in the app (the unseen copy opens a film, not an episode).

2026-11-10. **Where Australia has no rating for a title, the UK's, then the US's** (the owner, for every app: "Australia primary, UK secondary, US tertiary. If 1 doesnt have, move onto the second, and then the third if second doesnt have it"). Asked why a child's Movies fill slowly, the TMDB facts the Mac had kept showed 30% of films with no Australian rating (8% of those from before about 2016; 38 to 44% since, and 57% of films not in English), and 83% of the rated ones M or higher. With the owner's yes, 200 films were asked of TMDB through the engine's own code: of 100 with no Australian rating, the UK rates 50 and the US 36, and in the 100 rated films, each time the UK or the US called a film U, G or PG, Australia rated it G or PG too (Canada's PG was an M or MA15+ here 7 times in 13, so no other country is taken). `tmdb._first_country` reads a film's `release_dates` and a series' `content_ratings` by that order, each country's rating counted as the Australian class it's closest to (`AS_AUSTRALIAN`), a film's cinema release first and of those the strictest (until now the first in the alphabet, so G beat M when Australia gave two). A "no rating" kept before is asked again (`facts.json`'s `rule`, 2); ratings kept are believed as they were. Settings → Profile's line under a child's ratings says so. Expect about 3 more films in 100 for a child kept to G and PG: most films without an Australian rating are rated older elsewhere. pytest (new tests for every class and the order), swift build.

2026-11-10. **New Episodes follow the Watchlist** (the owner, for every app: "New Episodes, should only follow watchlisted series. It can keep the 60 day new episode for just generally watched series, but it was primarily for watchlisted shows. Any unwatched episodes show up at +N", "it shouldnt matter based on dates"). A series on the Watchlist has every episode out after the last one watched as new, whenever it came out, and one not begun has none; one off it has what came out since it was last watched, if that was in the last 60 days, however long ago the series was first read (`SeriesProgress.learned`'s `listed`, `followingFor`; the same rule as the video apps, so every app shows the same New Episodes from the same synced watching). A series is worked out again when it's put on or taken off the Watchlist, and progress kept before this rule (`seriesProgressRule` below 3, per profile) has every series read again at the next look. First, the same afternoon, the computer was made to send its own New Episodes with the sync (a1c9a26); taken back (fb9619d) once the owner set this rule, which every app works out for itself. **Checked:** `swift test` (298, three tests from the video apps' Kit and one for the rule mark), `swift build`. **Not tried:** in the running app.

2026-11-10. **Bear Media no longer stays on its loading screen for good** (the owner: "doesn't open past loading screen"). `RPCConnection.call` wrote each request to the engine while holding the lock the reader thread needs to hand an answer over. A long request (a profile's watching, `watching.set`, for a paired device) written while the engine wrote long answers (the list of songs, a series' episodes) filled both pipes: the engine waited for its answer to be read before reading on, the reader waited for the lock, the request for the engine. A sample of the stuck app showed it: three `giveWatching` calls in `write`, the reader in `take`. Requests are now written under a lock of their own (`writing`), and the lock for who's waiting is held only for a moment (`tell` too). The many series read again at the first start under the Watchlist rule (above) made the long answers more likely at the start, which is when the owner met it. **Checked:** a new test, a long request written while the engine answers at length, fails with the old code (stuck, 30 s) and passes now; `swift test` (299).

2026-11-10. **A film cut off on its way into the Movies folder no longer looks like the film** (the owner: a film downloaded on the TV showed on the Mac "but its 0kb, with 0 ways to get it over"). A film a device sends is copied from the app's cache into the Movies folder by `fileops.keep_media`, which took the film's name first, as an empty file, then copied for minutes. On 7 November the app was quit five minutes into a copy: the empty file stayed, with 2.7 GB of the copy hidden beside it. The engine then told the TV it had the film already (`_named_already` went by the name alone), and the TV marked it sent and never sent it again; the Mac's Movies/Series page listed it at 0 KB. Now `keep_media` copies the whole film under a hidden name and takes its name only at the end; an empty file isn't a film to `_named_already`, and the app's lists leave empty files out (`VideoFiles.inside`; the engine's films list did already). The contract says so (section 1). **Checked:** new tests (the film's name isn't in the folder until it's copied whole; an empty file of its name isn't the film; the app's lists leave one out), pytest, `swift test` (299). **Not done here:** the TV still has the film marked as sent: getting it over needs the TV (the video apps' side).

2026-11-10. **Films on your devices, offered on the Mac** (the owner: "when a movie is downloaded on any of the devices. On bear media mac. it offers the ability to download from that device"). A paired video app says which films it has downloaded (`POST /sync/v1/device-films`, all of them at each sync; kept by `config` in `devicefilms.json`), and is told which of them the owner asked for (`wanted`), which it sends the usual way (an upload), even one it took to be here already: the computer never fetches from a device. Videos → Movies/Series has **On Your Devices** under its films, by kind of device: each film not on this Mac with its poster and size and **Get It** (`sharing.want`, every account of the device that has it, since the one open there sends), then "Waiting for your Android TV", then how much has arrived (`sharing.device_films`' `arriving`, from the upload's note). A film is offered once however many of a device's accounts say it, from the list said last (a device says its films from the account open on it, so an older list under another account's key may be out of date: `DeviceFilms.waiting`), and one asked for under any account of a device is sent by whichever account says its films next. The privacy policy says a video app tells the Mac which films are on it (both policies dated 10 November). The layout is mine, of the page's own pieces, until the owner draws it. **Checked:** the engine's tests (a device says its films, is told the wanted one, sends it, it arrives; the list's checks; the app's two requests), the Kit's (`DeviceFilmsTests`), `swift test` (301), `swift build`. **Not tried:** with a real device: the video apps' side is being built in their own project.

2026-11-11. **Back goes to the page you came from, scrolled where you left it** (the owner, for every app: "i want all apps to have a structure that pressing back takes it to its last page ... in watchlist, when clicking on a show and then pressing back it always goes to series finder ... Watchlist>Movie>(back)> Watchlist, in the same spot it was at. Or calendar> Series > (back) > Calendar"). A film's or a series' page, a channel's, and a series in the Movies folder no plugin knows are now opened **over the page they were clicked on**, which stays as it was left (scrolled to the same place, with the same season, episode and cast member open), and Back takes the top one away: from the Watchlist, the Calendar, Home (its cards and its channels), Movies/Series, the Finders, Video Finder and Channel, and a cast member's films. Until then a title clicked on the Watchlist, the Calendar or Home was opened in Movie Finder or Series Finder, so the sidebar changed and Back left it there, and a channel's or a series' Back made its list afresh. Each page of the sidebar has its own trail (`BackTrail` in the Kit, tested; `AppModel.trail`, `OverPages`), so going to another page and back finds it as it was. The film player's ✕ and the end of an episode still show its series' page at that episode (2026-10-18): the page it was played from when it was played from there, else the series' page opened over the page it was played from, whose Back goes there (Home's Continue Watching → ✕ → the series → Back → Home); this replaces `keptPageSeries`. A title asked of TMDB (a cast member's film, the Calendar's General) opens over the page it was clicked on, even if TMDB answers late. The Artists page's Back goes back to the page an artist was asked for from (Home, Music Finder, a song's Artist Info), once there's no artist before it. A click on a page's row in the sidebar shows that page itself, with nothing open over it, as a Finder's row did since 2026-10-17; Home's View More does the same. Home's arrow keys aren't Home's while a page is over it.

2026-11-11. **Every row of the sidebar can be moved, into any section** (the owner: "I want on bear media mac, to move the watchlist and calendar under home. Above Music finder. Playlists should be moved after Music, and before Videos", then "insatead of just moving them. allow all the options in the sidebar to be customized", "Moving to different subcategories, and mixing and matching outside of their predetermined spot"). The standard sidebar is now Music, Playlists, Videos, Media Discovery, with the Watchlist and the Calendar under Home, above Music Finder. Customise Sidebar has every section with ↑ and ↓ to put them in order, every row with its tick (shown or not, as before) and a menu (Move Up, Move Down, Move to another section), rows dragged within their section, and Standard Order; a row's right-click in the sidebar has Move To too, and each section's + puts back a row of its own taken out. Any row can go in any section, Music's own lists included; the owner's playlists stay at the top of Playlists. `SidebarLayout` in the Kit (tested; saved as `sidebarLayout`, carried in a profile's export), beside the choices of what's shown, which are kept as they were (`sidebarLibrary`, `sidebarHidden`), so the rows taken out before stay out. The sheet's layout is mine, until the owner draws it. **Checked:** `swift test` (311), `swift build`, and in the unseen copy (a scratch library, sixty made-up titles on the Watchlist, no network): the sidebar in the new order; the Watchlist scrolled 900 points, a series opened over it with the sidebar still on Watchlist, the ✕'s way to its series (`openepisode`) not opening it twice, a film over that, Back, Back, and the Watchlist at 900 points again; a series opened from the Calendar kept on the Calendar while the Watchlist was shown and back, then Back to the Calendar; rows moved into Music, Videos and Media Discovery and back, and Customise Sidebar's sheet. New `MUSICORG_BENCH` steps: `open=`, `openepisode=`, `back`, `trail`, `sidebar`, `customise`, `moverow=`. **Not tried:** dragging rows by hand, playing an episode and pressing ✕ in the app (the unseen copy can't click), and the owner's own app (waiting for their yes to a rebuild).

2026-11-11. **The series being watched stays in Continue Watching, and a series' page opens at the season reached** (the owner, on a video app: "continue watching. doesn't update accordingly. Watched a show ... continue watching didnt show that show first. and the series page of the show i was watching, didnt show the correct progressed watch"). Since 2026-11-10's Watchlist rule, a series on the Watchlist has every episode after the last one watched as new, and a series with new episodes was left out of Continue Watching Series for New Episodes: so a series being watched through, an episode at a time, left the row the moment its first episode was watched. Now a series with new episodes stays in Continue Watching when it has been watched since the newest of them came out (`WatchHistory.continuing`, `SeriesProgress.newSince`): it's in New Episodes with its "+N" too, as the Watchlist rule says. A series caught up with that has an episode out since it was last watched is still in New Episodes alone. A series' page opens at the season of the episode to carry on with (`NextEpisode.seasonReached`; the first season for one never played, and from Movies/Series the first with an episode here, as before), not always the first. The video apps had a second fault, which the Mac doesn't: the next episode was checked as watched the moment it began, from the last place of the one before. The Mac's film player already tells its last place before taking up the next episode. **Checked:** new Kit tests (the series being watched through is first, and fails with the old rule; the season reached), `swift test` (313), `swift build`. **Not tried:** in the running app.

2026-11-11. **Mark as Watched for a whole series, from its card** (the owner, for every app: "Mark every episode as watched should be included in options ... when i hold down on a series, it has add to watchlist, add to favourites, Add a new option as mark as watched, this would include every episode in it"). On the Mac the Finders' and Home's film and series cards now have a right-click menu (`TitleMenuItems`: Add to Watchlist, Add to Favourites, Mark as Watched), as the video apps' long press has; it isn't in the Finder kept apart. For a series, Mark as Watched marks every episode of it that's out (`SeriesProgress.everyOut`: by season and number, not specials or what's still to come), reading its episodes from its add-on when they haven't been, and works out its latest and new episodes again; on a watched series it's Mark as Not Watched, which unmarks them all as the owner's word (`Finished.unmarked`), so a paired device doesn't mark them again. The Watchlist page's card menu does the same. A film or an episode marked watched after it was left part way is no longer in Continue Watching (`WatchHistory.Entry.isPartWay`: it was, for a film, since there was a Mark as Watched), until it's watched part way again. Every app keeps its own watching without a Mac, so the video apps were checked for anything that only changed at a sync: nothing was (their records are their own and the sync only adds to them), and a test there plays it through with no sync at all. **Checked:** new Kit tests (a whole series marked and unmarked, through a sync; a film marked after it was left part way), `swift test` (333), `swift build`. **Not tried:** in the running app.

2026-11-11. **Two genres at once come in about a second, not half a minute** (Movie, Series and Anime Finder's "and …", and Home's rows by two genres). A plugin is asked for one genre at a time, so Crime + Documentary was found by reading the Crime list a page after another, up to 8 pages for each answer, keeping what was tagged Documentary too. Measured against Cinemeta, the plugin the Finders use, with that reading: Crime + Documentary in Series showed 2 series after 7 to 17 seconds; Comedy + Documentary 4 after 26 seconds; Thriller + Documentary nothing after 17 seconds ("Nothing with both genres near the top of the list": its six are 650 to 950 titles down the Thriller list's 976). A Cinemeta page it hasn't served lately takes 2 to 4 seconds, sometimes 9, and one page slower than the 8-second limit lost the whole answer, after which the list stopped asking (with TMDB's language filter on and nothing shown yet, "Looking through the list…" turned for good). And the Crime list had no documentary in its first 200 series, while the Documentary list's first page had ten crime series. Now (`addons._by_genres`) each genre's own list is read side by side, 8 pages asked at once, and the answer comes as soon as one of them has anything with both; that list is the only one read from then on (`addon.catalog`'s new `reading`, which the app gives back with `next_skip`). Being in a genre's list still counts as that genre. A page that fails is asked once more after half a second, and what was found before it is kept; the next answer starts at that page. With the same reading (measured the same day, cache cleared): Crime + Documentary 9 or 10 series in under a second, 60 to 80 within six; Comedy + Documentary 6 in under a second; Thriller + Documentary says "None of the first 400 series is both Thriller and Documentary." within a few seconds, and **Look Further** reads on (4 more, then 2, then the end). Nothing found in 8 pages of each list stops the list there with that note and Look Further, instead of reading on by itself; a list with some already says "No more series that are both … in the next 400."; both lists at their end with nothing says "None of these series is both …". A Finder whose titles are all held back by TMDB's language or a child's ratings now shows the list's problem with its button (Look Further or Try Again) instead of turning for ever, and asks on each time a set comes; a problem at the foot of a list shows while TMDB is still sorting what's there; Home's row by two genres stops asking while it has a problem (`TwoGenresNote`, `GenreReading` in the Kit). Add-ons are now asked over connections kept open (`addons._session`, as TMDB's are since 2026-11-09), keeping no cookie. **Checked:** pytest (the three tests of the new reading: the list with both near its top whichever genre is first, eight pages at once; nothing for a while and Look Further, the lists' end; a page that fails twice; and `reading` through `addon.catalog`; 2,428 passed, and one look-up that timed out while the Mac was busy building passed run again), ruff, new Kit tests for the wording and the answer's `reading`, `swift test` (315), `swift build`. Run against Cinemeta through the engine the same day: Crime + Documentary 10 series in 0.3 s and 83 by the second answer, Thriller + Documentary all six in three answers, Western + Documentary four and the end. **Not tried:** in the running app (it needs the engine restarted, and the app rebuilt).

2026-11-11. **TMDB is the standard plugin, first in the list** (the owner: "lets add standard plugin, TMDB. It wont work if not Connected to API, it will be number 1 on list. Anything it cant get will come from other plugins"; asked, they chose all three apps, lists with genres, title pages and search, and, with no key, listed and saying it needs one). Built here as on a video app the same day.
- **Settings → Plugins** has a fixed first row, TMDB, never moved or removed, saying what it gives and "Needs a TMDB key: Settings → Plugins → TMDB, below." without one. The plugins' note and TMDB's own say TMDB is first, and that a list's genres and language and a search's words now go to TMDB with the key, as a title's id did.
- **Its lists come first** in Movie Finder's and Series Finder's menus (so a Finder with no list chosen yet opens on TMDB – Popular), with a new one, **TMDB – Trending** (the week's), and **by TMDB's own genres** (`tmdb.genres`, TMDB's `genre/movie/list` and `genre/tv/list` as the engine reads them: the one list of names, for the menus and for the questions), one or two: **two genres are one question** (`discover` with `with_genres=80,99`, TMDB's comma being "and"), in the list's own order (Popular by popularity, Top Rated by score with at least 300 votes for a film and 200 for a series, Upcoming from today, a film's in Australian cinemas). With an original language chosen, TMDB is asked for only that language (`with_original_language`); the language filter still checks each title, and knows each one from the list. Trending takes no genre or language. A genre TMDB hasn't is an empty page, nothing asked. `tmdb.catalog` takes `genres` (two at most) and `language`.
- **A title's page is TMDB's first** (`tmdb.details` now gives the page from the same one question as its cast: name, poster, background, year, score, genres, summary, length, directors or a series' creators, trailer), the plugins asked at the same time filling in whatever TMDB hasn't, field by field (`MediaDetails.tmdbFirst` in the Kit). **A series' episodes stay the plugins'** whenever a plugin has any: the ways to play, what's watched, the next episode and the sync go by their numbering ("tt…:season:episode"), which TMDB's differs from for some series. TMDB's own seasons (`tmdb.episodes`, twenty seasons to a question, each episode by the IMDb id, season and number) only for a series no plugin has episodes of. A title no plugin could give a page for shows TMDB's. Ways to play are only ever the plugins'.
- **A search shows TMDB's finds first** (`tmdb.search`: its best twenty with a poster, by IMDb id), asked beside the plugins', each title once; if the plugins can't be asked, TMDB's alone.
- Home's rows are as they were (they go by the plugins' lists by name).
- Differences from the video app's: the engine asks TMDB in `en-US`, as all its TMDB questions do (the video app asks `en-AU`); TMDB's genres come from the engine (TMDB's own list, asked once a run) rather than a list written into the Kit; a series' cast is still `credits`, not `aggregate_credits`.
- **Checked:** pytest (2,434 passed; new tests: lists by one and two genres, a language, Trending, a genre TMDB hasn't, Upcoming and Top Rated's orders, a title's page, a series' episodes twenty seasons to a question, a search leaving out what has no poster, and the RPC's checks), ruff, the secret check, `swift build`, `swift test` (320; new Kit tests for the genres, `tmdbFirst` field by field, the episodes and the answers). Against the real TMDB through the engine's own code with the owner's key (never printed): Series' Crime + Documentary in one question (1.9 s, Mayday, Dateline, Snapped…), Top Rated by both in English (16, The Jinx and Making a Murderer among them), a genre TMDB hasn't answered empty at once, "the jinx" finds The Jinx first, its page (year, score, genres, creators, trailer, poster and background) in one question, its 12 episodes, and The Simpsons' 898 in two. **Not tried:** in the running app.

2026-11-11. **A film that won't start says so, and offers another way to play it** (the owner, on a video app: an episode "keeps loading as "finding film" for minutes on end without moving forward", then "a film couldn't be opened"; the Mac's film player had the same shape). The way to play was a torrent nobody was sharing: the player sat on its spinner while the engine waited up to two minutes for the torrent's details (`torrents.METADATA_WAIT_S`), with nothing to say whether anyone had been found, and ended on "This film couldn't be opened." with only the ✕. Now (`FilmStart` in the Kit), until a film from a torrent or the web has started, the line under the spinner says how long it has been looking and who has been found ("Finding the film… 0:32 · nobody sharing it found yet"), once a second; and it's let go once it plainly won't start: a torrent with nobody sharing it found after 45 seconds; one whose details haven't come though someone was found, or of which nothing has come with nobody to send it, after 90; a web address after 90; or at once when the player says it couldn't open it. A film that's arriving, however slowly, or whose torrent the engine is looking through (`checking`), is never let go, and nothing changes once a film has started. Letting go leaves the torrent (`torrent.stop`, which ends the engine's wait for its details within a quarter of a second) and the player says why, with **Try Another Way** (the film's or episode's ways asked for again with `addon.streams`, of the plugins for adults only for one from the Finder kept apart: the same quality from the same plugin first, then that quality from the next plugin, then any other, never one already tried; its quality and plugin under the button), which plays it as Play beside it on its page would, and **Back**, the ✕'s own way. The middle controls are hidden meanwhile. A torrent's "how is it going" that answers after its film was left is no longer taken for the next film's. Differences from the video app's: the Mac's engine has no "failed" or "full" state, so neither is here; a film counts as started when it has a length or has begun to play (one from the web may play with no length); Try Another Way says "Trying another way…" while the engine joins a torrent (the video app joins its own at once); and a film's page now hands the player its film (`play`'s `item`), so a film from the Finder for adults, of which nothing is remembered, is offered another way too. **Checked:** new Kit tests (`FilmStartTests`, 13: the times, the words, the line under the spinner, which other way is offered), `swift test` (333), `swift build`; and, with a stand-in torrent whose details never come, that `torrent.stop` ends the player's waiting request (504) a fifth of a second after it, not two minutes. **Not tried:** in the running app, or against a real torrent nobody shares.

2026-11-11. **A poster that doesn't come is asked for again** (the owner had reported Movie Finder's posters not loading: "Picture of movies and series dont load, 20% did"; tonight, after the app was reopened, most of Movie Finder stayed grey for minutes). Cinemeta's picture server held some requests until they timed out and dropped others (`-1005`), then answered every one within 2 seconds. But the Mac asked for each picture once, through URLSession's one-minute wait, and a card whose picture failed stayed grey until it was scrolled away and back. Now a picture is tried three times (at once, after 2 s, after 6 s), a request that's silent for 20 s is given up on and asked again, and a 4xx is believed at once (`PictureFetch` in the Kit, used by `Pictures`), as the video app does on the iPad. **Checked:** three new Kit tests (a dropped then stalled request, a 503 then a 404, giving up and a card that's gone), `swift test` (336); not seen against a failing server in the running app, since the server was answering again by then.

2026-11-11. **A series being rewatched is in Continue Watching** (the owner, on a video app: a series rewatched from its seventh season "not showing up as 1st option on continue watching on the Tv even after 20 minutes"). Every episode of it had been marked watched, the finale too, and a series watched to its latest episode was left out of Continue Watching Series between episodes, on every device and here. Now one whose latest episode out was watched and that has been played since at an earlier one is being rewatched (`SeriesProgress.isRewatching`): it's in the row, the one watched last first, and a click carries on with the episode it's at if that wasn't played to its end, else the one after it, watched before or not (`NextEpisode.toCarryOn` for a history entry; a series' page opens at that season). One last played before it was finished, or before Mark as Watched, stays out, and so does one played at its latest episode. New Episodes and the Watchlist's To Watch are as they were (it's still watched). The computer passed the device's change on at once (a device's sending is taken as it comes and given back, which answers every device waiting for a change); what kept it off the other devices' rows was this rule. **Checked:** a new Kit test with that shape (every episode marked, then one played to its end later; fails with the old rule), `swift test` (337), `swift build`. **Not tried:** in the running app.

2026-11-12. **Count says who really answered, and a film that won't start says the same** (the owner, on a video app: "when clicking count on a torrent, i get 12/7. but pressing play, it doesnt even find 1 seeder"). Count's "12/7" is a tracker's list: everyone who told it lately that they have the film or are fetching it. Play goes by those who really connect, and many listed never do: they've gone, or sit behind a router that lets no one in (as this Mac does: no port is opened on the router). Measured that day on open-licence films (Sintel, Big Buck Bunny, Tears of Steel, Cosmos Laundromat, with the video apps' settings): of the addresses a tracker hands out, a third or fewer (Sintel's, a sixth) connected within 30 seconds; the rest timed out or were refused. And a made-up torrent nobody has had 8 connect, with none of it. Asking all six of the video apps' public trackers instead of the first that answers (libtorrent's way) found no more who answered, so that stays. Now `torrent.count` also says `answered` (and `torrent.status` too): how many really answered this computer, by address, past the handshake with the film or some of it, a seeder let go of at once included (a count fetches nothing, so libtorrent lets a seeder go the moment the torrent's details are here; `_hear` hears it leave, while a count runs). A film's page shows it under the count: "12/7" and "none answered" in orange, or "3 answered". The player's line while a film is found says "12/7 listed, none answered yet", and a film let go of after 45 seconds says "12 seeders and 7 leechers are listed for this one, but none of them answered, so it can't start." (`Sharers`, `FilmStart.nobody` in the Kit); only those who answered keep it waiting longer. The video apps have the same. **Checked:** pytest (the count's answered with stand-in peers: a seeder, one with some of it, one with none, one still connecting), ruff, new Kit tests, `swift test` (340), `swift build`; pytest (2,434 passed); the engine's own Count run against open-licence films: Sintel 2 answered, Cosmos Laundromat 5, a made-up torrent 0 (this Mac adds no public trackers, so fewer are listed than on the video apps). **Not tried:** in the running app (it needs the engine restarted and the app rebuilt).

2026-11-12. **Films from a torrent arrive three to four times faster: sharers are reached over TCP only** (the owner: "think of a way to improve download speed from torrents if possible", then "Yes, build it"). libtorrent tries every sharer over uTP first (and TCP only if that fails), so nearly everything came over uTP, which gives way whenever the home line is busy: in the measurements more than nine tenths of a film came over it, requests piled up on uTP sharers that had slowed to a crawl, and the last fifth of every film took 12 to 20 seconds. Measured first by a helper with libtorrent 2.1 on the four open-licence Blender films, several interleaved runs each (about 6 GB in all): TCP only, Sintel 28 s to 9 s and Big Buck Bunny 42–50 s to 11.5 s; while playing, half the waiting. Every other setting tried (more connections, faster connecting alone, shorter or deeper request queues, replacing slow sharers sooner, end-game changes) was within the network's own spread (±18% between runs). So the engine now starts with uTP off (`enable_outgoing_utp`, `enable_incoming_utp`) and connects faster (`connection_speed` 150, `smooth_connects` off, `peer_connect_timeout` 7, `torrent_connect_boost` 100). **A few sharers take only uTP** (a small film's count found 1 seeder over TCP against 4–5 with uTP), so a joined film that has had nothing at all in its first 15 seconds, and wants some, has uTP let on while it's joined, and `min_reconnect_time` goes to 2 seconds meanwhile so the sharers TCP couldn't reach are tried again at once (libtorrent's own wait is a minute, then two: longer than a film waits to start); a count has uTP on while it runs, so it counts who a film would reach in the end (`UTP_AFTER_S`, `Player._tell_transport`, `_Joined.starving`). The video apps have the same. The catch: TCP fills the home line while a film arrives (25–50 MB/s on the measured films), so others in the house may notice until it's here. **Checked:** pytest (2,435 passed; the rule: TCP only for a film coming in, one too young, one all here, one stopped for room; uTP on for one with nothing in 15 s, told once, kept on while it's joined, off when it's left, on during a count), ruff; this engine against Sintel unthrottled, old settings against new, interleaved: 39.8, 40.6, 25.7 s against 16.0, 10.2, 10.9 s; Sintel at 1.5 MB/s, read over the film address in 256 KB ranges: 0 wrong of 494; a made-up film seeded on loopback by a seeder that takes uTP alone: started at 16.8 s, its bytes right. **Not tried:** in the running app (it needs the engine restarted).

2026-11-12. **Sharers reached over TCP first, then over uTP too, never TCP alone** (the owner, on a video app with the same change: a film shared 3/9 "starts on the mac version fine", and on the video app found nobody and didn't start; the Mac's engine was still the one from before the change, uTP first). The change above turned uTP off unless a film had had nothing at all in 15 seconds. But a sharer at home behind a router is reached only by libtorrent's hole punch, which is uTP's alone, both ways (`peer_connection::connect_failed`, `bt_peer_connection::on_holepunch`): with uTP off, a film that had a little from a sharer over TCP never reached the others. Made on loopback (a seeder taking uTP alone, a second sharer taking TCP alone and sending 4 KB a second), the change's rule started the film in 188 s, living on the trickle; a film's player gives up long before. Now uTP is always taken from sharers who reach us (`enable_incoming_utp` on), ours goes over TCP alone while a film is being joined and for its first 5 seconds (`TCP_HEAD_START_S`), so every sharer then listed is tried over TCP and those that answer stay on it, and then `enable_outgoing_utp` is on, with `min_reconnect_time` 2 s for 15 seconds (`RETRY_FOR_S`) so those TCP couldn't reach are tried over uTP at once; not during the head start, when a quick retry would still be TCP and would spend the three tries libtorrent gives a sharer. A count no longer switches uTP itself: it's on except during a film's head start. `_Joined.starving` and `wants_utp` are gone. The video apps have the same. **Checked:** pytest (the rule: TCP alone while joining and in the head start, told once; then uTP with quick retries, then libtorrent's own wait; a second film's own head start; a count changes nothing), ruff; with a video app's engine, which has the same rule: the trickle on loopback 11.6 s (was 188 s), a seeder taking uTP alone 11.6 s (both with the check's own 5 s wait between reads), Next Episode in one torrent; Sintel unthrottled, three interleaved runs: 9.3–12.1 s against 8.3–10.7 s for TCP alone (19–29 s with uTP first), 0 wrong. On the four Blender films every way connected within 1 to 4 seconds: their swarms have big seeders TCP reaches, so they can't show this. **Not tried:** this engine in the running app (it needs the engine restarted), and the 3/9 film itself (not an open-licence one).

2026-11-12. **Who has a torrent is asked of its trackers when a film's ways to play are shown; Count is gone** (the owner, after Stremio's person and number beside each way: "lets forget about the counter ... Replace a manual count, to an automatic person detector", and "the new Person(number) should be automatic when opening anything. not manual like the previous count we had"). Count read low because libtorrent asks a torrent's trackers one at a time: each tracker of a magnet link is a tier of its own, `announce_to_all_tiers` is off, so it asks the first and moves on only when that one fails, longer than Count's 8 seconds; and `scrape_tracker()` asks one tracker too. Measured on open-licence films with a dead tracker listed first: Count read 6/7 and 2/14 where every tracker asked said 251/67 and 412/164. Now the engine asks the trackers directly, with no torrent joined (`torrent.scrape`, `torrents.scrape`): a UDP tracker's scrape (BEP 15, written by hand: a question for a connection id, then one for up to 70 torrents, each sent again once after a second), of each way's own UDP trackers and six public ones, every tracker once with all the page's torrents in one question, all at once; it answers when every tracker is done, a second after the first answered, or at 3 seconds (one that never answers held the figure 3 s; those that answer do within about 0.7 s). Seeds are the most any tracker said, each figure's own largest (trackers know of the same people). The app asks when a film's or an episode's ways to play are shown, each torrent once in ten minutes (`SwarmBook`, in memory), and shows a person and the seeders where Count was (heading "Seeders"), with a spinner while asking and a dash when no tracker answered; while the film plays or downloads, the larger of that and the engine's own, with "answered" under it as before (`Sharers.seeds`). **This changes a promise:** from 2026-10-11 nothing was counted for a film that was only looked at; now the trackers are told the torrents' ids on every film page shown, and see this computer's address. Nobody connects to it for this, and nothing is fetched or written. The privacy policy says so. An add-on's own figure in a way's description is still never read. `torrent.count`, `Player.count`, its alert mask and what `_hear` heard for it are gone. The video apps have the same. **Checked:** pytest (made-up UDP trackers on loopback: each figure's largest, a tracker asked once about all its torrents, 70 at a time, a lost question sent again once, an error or silence gives nothing, 0/0 is an answer, a silent tracker no longer holds the answer past a second after the first, the whole over in its time, only UDP trackers, in replay mode only this computer's; the RPC's checks), ruff, Kit tests (`SwarmBook`: once in ten minutes, a failed asking asked again; `Sharers.seeds`), `swift build`, `swift test`; the engine's `scrape` live against the public trackers for four open-licence films, Sintel with a dead tracker of its own listed first: 1.1 s, Sintel 253 seeders, Big Buck Bunny 411, Tears of Steel 85, Cosmos Laundromat 70. **Not tried:** in the running app (it needs the engine restarted and the app rebuilt).

## 2026-11-14

- What's watched is held to **75,000** ids, not 50,000 (the owner: "Make the final value of
  series 75,000 instead of 50,000"). The engine's `sharing.MOST_WATCHED` is the same number, so a
  sync still carries everything an app keeps. The iPad and Android apps hold 75,000 too.
- `Bench`'s new `go=<page>` step shows a page of the sidebar, as a click on its row does, so a
  check can let a page do its own work (the Watchlist and Home read the series' episodes again).

### Paste a List in Settings (the Mac, as the iPad has it since 2026-11-13)

The owner, 2026-11-13, of the iPad, for every app: "copy/paste titles directly into a 'card'. On
this card it would read the movies/series listed on it, and mark them as already watched. And
another Card under it, for watchlisted shows. paste 50 shows you have in notes, and it detects and
adds them to the correct list"; and "Sometimes someone could say Law & order... The card will then
show, law and order, and the options under it, picture of the series/show and the correct title,
you can select several or just 1, 1 tap and it deselects or selects."

**Settings → Profile → Paste a List**, after Deleted Items: two cards, **Mark as Watched** and
**Add to Watchlist**. A box to paste into, Find These, what was found shown with its posters
**before** anything is added, then one button to add it. The summary reads as the owner put it:
"32 of 51 found exactly · 18 may be more than one — click the right ones · 1 found nothing".

- **Reading the lines** (`PastedList` in the Kit, copied from the iPad's, which is pure Swift):
  each line is tidied into a name to look for — a list's bullet, tick box or number before it
  ("1.", "(4)", "- [x]"), a tick, a star, a score or "watched" after it, quotes around it, a
  season or an episode ("S2", "Season 1-3", "S01E05", "2x05"), "(TV series)", "(movie)", and a
  year, "(2021)", "(2008–2013)" or one at the end. A number that's part of the name stays ("1917",
  "(500) Days of Summer", "Blade Runner 2049"), and a year at the end is kept both ways, since it
  may be the name's ("Wonder Woman 1984"). A heading ("TV Shows:") says what kind is under it until
  the next heading; blank lines, headings and the same title twice are skipped; 300 lines at most.
- **Looking them up:** four lines at a time, with "Looking… 12 of 51" and a Stop, so fifty never
  hold the app up. Each is asked of TMDB first where the computer has a key, then of every plugin,
  as a Finder's search is (`tmdb.search`, `addon.search`), for the kind the line says or for both.
- **What's shown:** the best title for each line, with the others under it as posters to click.
  A line is ticked at the start when it's sure (its name, and its year when it has one, with
  nothing else of that name to speak of) or likely (another has the name too, or the year is off:
  it says so and asks to be checked); nothing is ticked when only something close turned up ("Breking
  Bad"), and a line that found nothing says so. A click ticks or unticks each option, and several
  may be ticked for one line — "Law & Order" can add the series, Special Victims Unit and Criminal
  Intent at once. The lines wanting a look are shown first.
- **The adding, only what's ticked, and it only ever adds:** a film goes into `Finished`; a series
  has every episode of it that's out marked, as its card's Mark as Watched does, its episodes read
  from its plugin three at a time when they haven't been; the Watchlist card puts them on the list
  (those not on it first, in the order pasted) and never takes anything off. What's added is given
  to the paired devices at once, with the rest of the profile's watching.
- **`MarkedTitles`** (new, a profile's own, 2,000 at most, and it travels with an export's
  records): the titles marked this way that nothing else here knows, so the Watchlist's Watched
  shows them, a series among them keeps up with its new episodes, and its name and poster are known
  though it was never played, listed or hearted.
- **A child's profile** is shown only what its Australian ratings allow, asked of TMDB as a page's
  list does (`TitleFilter`), and nothing from a plugin for adults only is ever searched.
- **Engine:** `tmdb.search` now also answers `popularity`, how talked about each find is, by the
  same ids. It settles a pasted name with no year that several titles share — "Friends" is the
  series, not the film of that name — which the iPad gets from TMDB itself. Nothing else reads it,
  and a caller that ignores it is no worse off, since a search's own order is by popularity.
- Two small things found on the way: `markedTitles` and the Watched switch (`showsWatched`, added
  2026-11-13) are now read afresh when the profile is switched, as the other records are; without
  that the switch carried from one profile into the next.
- Deviations: the cards are a file of their own (`PasteListSettings.swift`) rather than inside
  `SettingsView.swift`, which is a dispatcher and already keeps its bigger parts apart
  (`SharingSettings`, `StremioImport`). `PastedList.said` takes the word for picking one, so the
  Mac says "click" where the owner's tablet says "tap"; the Kit's own default is still "tap".
- **Checked:** `pytest` on the engine's TMDB tests, `ruff`, `swift build` and `swift test` (376
  tests, 26 of them the iPad's pasted-list ones ported with the Mac's own names and one for its
  "click"). The Mac's speed work was being done in the same checkout at the same time, so this was
  built and tested in a worktree of its own holding only these changes.
- **Not tried yet:** the two cards in the running app, and so a real paste end to end. The owner's
  app was rebuilt from 2ee6a2e at 17:03 and does hold this (its own binary has the cards' words in
  it) and started clean with the records intact, but nobody has opened Settings → Profile → Paste a
  List and looked. The unseen copy (`MUSICORG_SNAPSHOT` with `MUSICORG_BENCH=settings,settings=paste`)
  can draw that page without taking anyone's screen, but it starts a second engine on the library
  the owner's app has open and changes their own `settingsTab`, so it waits on their word.

2026-11-14, afternoon. **Quick with a big account** (the owner, 2026-11-13, of the iPad: "On any
page, when looking at shows its slow to scroll up and down. and its specially slow when hovering
over a title... After doing 2-3 in a row, it feels like the app is going to crash"; then "all
recent changes to the ipad, add them to all apps"). The iPad's speed work of that night
(`00d080b` there) is now in the Mac app and the Android app too. Nothing of what either app does
or shows changed.

Measured first, on records the size of the owner's, made up by a new Bench step: 300 on the
Watchlist (150 series of 40 episodes, 150 films), 5,650 watched, 200 in the history, 150 series
read afresh from a made-up plugin on this computer that answers after a quarter of a second, as
one on the internet does. In the unseen copy, the same steps before and after:

| | before | after |
|---|---|---|
| The Watchlist opened | 428 ms busy, 84 cards and 168 menus drawn again | 270 ms, 42 cards, **no menus** |
| A swipe while its series are read | 227–354 ms, 98–201 cards, 118–217 menus | 149–188 ms, 45–54 cards, **no menus** |
| Mark as Watched, the second and third | 46–52 ms, 50 cards and 100 menus drawn again | 21–24 ms, **no card and no menu** |
| The mark itself | 10–12 ms on the main thread | 1–2 ms |
| Noting a helping of series read | 23–59 ms on the main thread | 1–3 ms |
| Home opened | 571 ms, 103 cards | 433 ms, 48 cards |

What was wrong is in `CLAUDE.md` under "Quick with a big account", with the rules that keep it
right. In short: every card read the model, so one mark redrew every card on the page; the
Watchlist's card menus were built with the cards; the records were written out as JSON inside
every click; what a paired video app sent was added up on the main thread; the hundred and fifty
series were noted one helping every two seconds, each noting redrawing every page and writing
every series out again; and the taste behind Recommended, what's being carried on and the
Watchlist's own lists were worked out afresh for every row at every redraw.

- **`Records`** (new): the profile's records written off the main thread a quarter of a second
  after they change, each kind once. **Nothing is lost by the wait** — it's written at once before
  the app quits, before a profile is left, before the settings themselves are read (an export, an
  import) and before a paired video app is given this profile's watching.
- **Kit:** `SeriesProgress.sameToShow` (whether two stand the same as far as a page shows) and
  `learning` (several series worked out on a copy, so it can be done off the main thread).
- **`MUSICORG_BENCH`:** `seed=<series>x<episodes>+<films>` (records the size of the owner's, only
  ever a scratch copy's own profile) and `mark=<n>`; every step's line now says how many cards,
  menus and rows were drawn again, and what `markWatched` and `learn` cost on the main thread.
- **The Android app** got the same: `CardMarks` and `AppModel.marks`, `RecordWriter` (the same
  rule, flushed when the app leaves the screen, when the account changes and before a sync sends),
  `learnAway` forty at a time with `sameToShow`, the sync's merge off the main thread, and the
  `worked`/`recordsChanged` cache, which there also covers `follows` (asked for every card, it went
  through the three hundred on the Watchlist each time).
- **Checked:** `swift build`, `swift test` (380: three new for the series read together),
  `./gradlew :kit:test` and `:app:compileDebugKotlin` with three new Kotlin tests of the same
  three things. In the unseen copy with that account: Home's "+1" badges, its green checks and its
  progress bars, and the Watchlist's cards, all as before. The Android app was looked at on the
  Pixel Tablet emulator with the same records (pushed into its own settings): Home and the
  Watchlist draw exactly as the build before it.
- **Not measured:** the Android app's frames before and after. The emulator on this Mac was at 650
  ms a frame on both builds, its own graphics being the whole of it, so it could see nothing; what
  the change takes off the main thread was timed on this Mac's JVM instead, with the same records —
  writing what's watched out as JSON 9.8 ms, a hundred and fifty series learned one at a time 10 ms
  (6 ms in helpings of forty), building the watching a sync sends 14.6 ms — all of which a tap used
  to wait for, and a tablet's own processor is several times slower than this Mac's.
- **Not seen:** the owner's own copy of the Mac app, and the owner's tablet and TV (they haven't
  been asked). Their copy was rebuilt onto this commit and reopened at 17:04 by the session doing
  the round of builds, and it started cleanly with its records whole (C's 6,885 marks, D's 1,895);
  but nobody has looked at the change in it, and the one path no check here covers is a card's
  right-click menu by hand, which the unseen copy can't open.

2026-11-14, evening. **Paste a List: an arrow at each end of a line's options** (the owner, looking
at the card in their own app: "cant move the option further to the right to see more than the
options available"). A line's options were a row that only scrolls sideways, with no scroll bar;
in the middle of the Settings page a mouse can't move it, because the wheel scrolls the page under
it, so everything past the right edge could be reached only with a trackpad. The row now has an
arrow at each end, as Home's rows of cards have had since 2026-10-08: beside the posters, never
over one, a whole page at a time with the first brought to the left edge, the room for them kept
whether they're there or not, and hidden where everything fits. How many fit is measured from the
row's own width. **Checked in the owner's own app** (b443524, with their leave): forward moved the
row to options that couldn't be reached before, back came home, and what was ticked stayed ticked.
**The lesson for any row of cards here:** a sideways scroll view on its own can't be reached with a
mouse.

- **Also looked at in their app, after the speed work** (the same visit): a card's right-click menu
  on the Watchlist, which no check here can open (the unseen copy can't open a menu) and which the
  speed work rewrote to be built when it opens — Open Its Page, Remove From Watchlist, Mark as
  Watched, the words right for the title, opening at once. Nothing was chosen, nothing was marked,
  and the app was left on the page it was found on.

2026-11-14, evening, later. **A pasted list marks its series in helpings** (the Android session
found the same fault in their own, and passed the Mac's on). `markWatched(pasted:)` marked each
series as its episodes came, and noted them one at a time: for fifty pasted titles that was fifty
marks, fifty notes of a series' episodes, fifty roundings-up of what's watched and fifty redraws
of every page — beside the batching written this afternoon for exactly that. Now the series are
put back forty at a time (`AppModel.markWatched(_ read:)`), which does the same work in the same
order on copies and puts it back in one go. Nothing it marks or shows changed: `learned` only ever
consults what's finished for its own series' episodes, and what's watched is rounded up once at
the end of a helping instead of once a series. `swift build`, `swift test` (380).

2026-11-14, evening, later still. **Two small things in Paste a List, both found by reading rather
than by use.**

- **The options row counts what fits Home's way** (751d310). The arrows added that evening worked
  out how many options fit with their own copy of the formula, and the Kit has it already, tested,
  as `HomePaging.fitting`. The copy left out one of its guards: `Int()` of a width that isn't a
  real number stops the app rather than giving a wrong answer, and a `GeometryReader` can hand out
  such a width while a view is being taken down — so the copy could have stopped the app where the
  Kit's own version would have said "one". Nothing anyone sees changed. The lesson, and the reason
  it's written here: **a reckoning that already exists in the Kit, tested, is the one to call, even
  where it's three lines.**
- **The Watchlist card learns its series in one pass too** (6395b9e). The batching written for
  Mark as Watched left `addToWatchlist(pasted:)` as it was, and it had the same shape: for fifty
  pasted series whose episodes were already read, fifty saves of the records and fifty redraws of
  every page. Now one pass. The ordering it quietly depended on is unchanged and now said out
  loud in the code: the titles go on the list **before** their episodes are worked out, because
  `learned` asks the list whether each series is listed, and that is what decides whether its
  episodes count as new.

`swift build`, `swift test` (380) for both. Neither has been in front of the owner: their app is on
b443524, so these wait for the next device round with the rest.

2026-11-16, evening. **The loading film fits the window** (the owner: "The loading video. doesnt
match a small window. it should sync to the size of the window"). The film always filled the
window by cropping whatever didn't fit, and it's 16:9 with the name across 68% of its width, so any
window narrower than about 3:2 lost the ends of the name. The owner's window is the left half of
the screen (1269 × 1399, taller than wide): there it read "ear Medi".

- **Two films now, one for each shape of window.** The upright one (2160×3840) was already in
  `render.swift` for the phone and iPad apps; it's now made with the wide one and kept beside it
  (`app/Resources/Opening-upright.mp4` and `.jpg`, 12 MB). A window the wide film can fill with the
  whole name in it, keeping a twelfth of the window clear either side, plays the wide film (about
  1.45 to 1 and wider: the app's smallest window, its first size, the whole screen); any other
  plays the upright one, which fills it with the name across three quarters of it. Which is chosen
  again if the window changes shape before anything of the film is on the screen, as when it takes
  its saved place as the app opens.
- **It follows the window.** At every resize the film fills the window again, never stretched,
  never cutting the name (`OpeningFit` in the Kit, with tests). Once it has started, the same film
  stays: resized from tall to wide, the upright film still fills it; resized from wide to narrow
  while the wide film plays or holds, it's as big as the name allows, in the middle, with its top
  and bottom fading into the film's own night sky (a gradient of its edge colours behind it). It
  still plays once, holds its last picture, and the screen still waits for it to play through.
- `scripts/make_loading_video.sh` makes both shapes into `app/Resources` (its `--upright` now only
  adds copies named as the other apps keep them); `build_app.sh` and `package_app.sh` copy all
  four files. The wide film wasn't made again: it's the file the owner has been seeing.
- Found on the way: a layer's picture changed while it's on screen fades in over a quarter of a
  second by itself, stretched to its new place. The film's whole layout is now done with that off.

**Checked:** `swift build`, `swift test` (389, 9 new). The real `OpeningFilm` in a bench of
off-screen windows (880×540, 1180×760, 2560×1415, the owner's 1269×1399, 880×1300, 1000×1000,
2560×600, and windows resized while it plays and after): the film each gets, where it lies, that
it plays to 3.00 s and holds, and pictures of the name in place (before: cut in the half-screen,
tall and square windows; after: whole in all). A copy of the app under another id, with its own
settings, on the screen: the upright film playing and holding in the owner's window shape, then
resized short and wide and narrow by its corner and edge; the wide film in a wide window, narrowed
to near square (the sky above and below, no seam). **Not yet:** the owner's own app, which needs
rebuilding and reopening.

2026-11-17, night. **A busy Mac makes a song slower, not a failure** (the owner: "even if the mac
is busy. It shouldn't limit bear media on the mac from opening songs on music finder"). A song
from Music Finder failed with "This computer is very busy just now: deno … took more than 20
seconds to start" while other sessions' builds kept the Mac at a load of about 15.

- **What was wrong.** Before its first look-up at YouTube in each run, the engine checks that deno
  (the helper yt-dlp needs) starts, and allowed it twenty seconds (`tools.VERSION_TIMEOUT_S`). The
  Mac's start-up disk is a spinning one, already at its limit of about 150 reads and writes a
  second from other work, and deno is a 98 MB program: its first start after a while, read from
  that disk, took **35.7 s** (the real one, at a load of 3) and **20.0 s** (a copy not yet in
  memory). The fix of 2026-10-13 remembers a good deno for the rest of the engine's run, but every
  start of the app is a new run, so the first song after each one still paid for it, and failed.
  Nothing else on the way has a limit: yt-dlp starts deno itself with none, and the app waits for
  the engine as long as it takes.
- **The check may take two minutes** (`VERSION_TIMEOUT_S = 120`), over three times the slowest
  start measured. A deno that hasn't answered by then is taken as stuck and said to be, in the same
  words ("took more than 2 minutes to start"), so the app never waits for good.
- **It's done before anyone asks.** Ten seconds after `musicorg serve` starts (the app's own start
  has the disk first), deno is looked for in the background (`tools.warm_up`), and how long it took
  goes in the log ("tools: deno is ready … (14.2 s)"). A song asked for meanwhile waits for that
  same look, not a second one: one look for each tool at a time (`require`'s lock), since a song's
  sound, video and lyrics are asked for within moments and two starts at once on a busy disk are
  each slower. Not when answers are only replayed (`MUSICORG_REPLAY_DIR`).
- **The app says it's coming.** Eight seconds into looking for a song, a grey line under the
  player says "Still finding “…”: it's taking longer than usual, which happens when the Mac is busy.
  It'll play as soon as it's found." (`StillLooking` in the Kit), in the place a problem is said in
  red. It goes as soon as the song plays, fails or another is chosen. A real failure (the service
  refusing, no network, a missing deno) is said as before. The layout is mine, made of the bar's own
  pieces, until the owner draws it.

**Checked:** the failure reproduced, then gone, under the same load. A fresh engine process given
only a copy of deno not yet in memory (written past the file cache, as after hours of other work),
with six low-priority CPU burners running (load 7 to 12), asked for a song as Music Finder's play
does (`youtube.stream`): before, **failed after 20.3 s** with the owner's message; after, **played
after 33.0 s**. As the engine now starts (the look-ahead first, then a click), at a load of 17: deno
ready in the background after 14.2 s, then the song **played 12.6 s after the click**. The real
`musicorg serve` (scratch settings, cold deno) logged "deno is ready … (13.3 s)" 23 s after it
started, with nothing asked. `pytest` (2448 passed, 4 new), `ruff check`, `swift build`,
`swift test` (391, 3 new). **Not yet:** the owner's own app, which needs rebuilding and reopening.

Later the same morning: the owner's app was rebuilt from a clean copy of 54680da and reopened; its
engine said "deno is ready" ten seconds after it started, with nothing clicked. And one engine
test had the same fault (the audit session found it): `test_replay_mode_never_downloads` started
the real deno and ffmpeg before replay mode refused the download, and with a deno not yet in
memory its own run took 40.6 s, which failed under the old twenty seconds and only passed slowly
under the new two minutes. It now has stand-ins for both, as the other download tests do, and
takes no time at all.

2026-11-17. **Duplicates and leftovers, found and taken out** (the owner: "go through the code,
and see if there is anything that is duplicate, or extra. and what needs to be deleted and what is
needed to perform normally"). A read-only audit of the whole code came first. In it, a script
counted where every name is used, vulture ran over the engine (outside the project, never added
to it), and the code was read. The owner then chose the fixes and the low-risk deletions. The
merges it found (download planning written three times, What's New and Covers & Remixes the same
view, and others) wait for their word.

Fixed: five places where two copies of one thing had drifted apart.
- **The film player's clock** was its own copy, without the Kit's `isFinite` guard: a NaN or an
  infinite time from mpv would have stopped the app (`Int(.nan)`). It's `clockTime` now.
- **A profile's import** read back the records, but not Home's layout or the channels' pictures,
  which it brings too; they showed only after a reopen. The switch and the import now share one
  list (`AppModel.readRecords`).
- **An episode with no title** was remembered as "S1 E3 · " (`WatchHistory.Entry.watching` joined
  an empty title). Now it's "S1 E3". The same rule was fixed in a video app's two copies.
- **Settings, sign-ins, paired devices and plugins** were saved with a plain `fsync`, which on
  macOS reaches only the drive's cache. `state.json` used `F_FULLFSYNC`. `config` now uses
  `state`'s flush, and its weaker copy is gone.
- **A .3gp or .ogv film** could be moved or put in the Trash, but a profile's export left it out:
  each kept its own list of video endings. Both use `naming.KEPT_VIDEO_ENDINGS` now.
  - Deviation: `torrents` and `fetch` keep their own list of what a download may be. Those two
    agree with each other, and a change to `torrents` needs the real-torrent check.

Taken out (nothing called them; each was checked for callers by name first):
- **The app:**
  - the Swift copy of the browser window's video finder, which only its test used (the window
    runs the JavaScript)
  - downloads grouped by genre (replaced on 2026-10-03)
  - the old half of `MoviesView`, with its Open File…, since only the 18+ page makes it now
  - the sidebar's `musicExplore` and `videoExplore` (old saved keys still read)
  - `playCount`, `listenedSeconds`, `favouriteSongs` and `ComingPage`
  - in the Kit, `needsSearch`, `hasWatched`, `leadingGenre`, `fileCount`, `longestOutputDelay`,
    `deviceEndings` and a spare `inside` (and their tests)
- **The bear's drawing** left the app for `scripts/` (350 lines out of the app). Its moving parts
  and `make_icon`'s loading-pictures mode went too: the loading screen has been a film since
  2026-11-05. The icon is the same: all ten sizes rendered byte for byte, old against new, at the
  same moment.
- **The engine:**
  - `scripts/move_library.py` (unused since the music folders stayed put)
  - `tmdb.LIST_NAMES`, `tags.NOT_ADOPTED_SUFFIXES`, `addons.RESOURCES` and `deezer.KINDS`
  - four loggers nothing logged to
- **`CLAUDE.md`** no longer describes the torrents' `counting/` folder, gone with Count.

**Checked:**
- `swift build` and `swift test`: 391, with 0 failures.
- `ruff check` and format: clean.
- `pytest`: 2443 passed, with 2 new tests. One failed during a run shared with three other builds
  (load about 15): `test_download.py::test_replay_mode_never_downloads`. It passed alone, but took
  194 s. The test started the real deno and ffmpeg before replay mode refused it: under load,
  deno's old 20-second limit ran out. It stands in for them now (222c33b).
- **Not yet:** the owner's own app, which needs rebuilding and reopening.

2026-11-17, evening. **The lyrics panel stays while the next song's lyrics are found, and a page
of cards keeps its place** (the owner: "when clicking a new song, it seems to close the lyrics,
and because of that it tosses the lineup all over the place … not keeping in order or even
showing the one selected"). With the lyrics showing beside Music Finder's What's New, pressing
play on another card left the grid somewhere else entirely, with the card pressed out of sight.

- **What was wrong.** The lyrics panel beside the pages showed only while the song had lyrics *right
  now*, and while the next song's lyrics are looked for it has none yet. So at every song the panel
  went (for seconds, for a song from the music service, whose lyrics are looked up on the web) and
  came back. The page beside it was 320 points wider meanwhile: What's New went from three columns
  to five, which made it shorter, the scroll view was pushed back up to fit, and when the panel
  came back the three columns were shown from that new point. The list itself was never changed:
  What's New isn't asked again when a song starts. (Music Finder's Playlists is, by design, once a
  song has played to its end: it follows what's being listened to.)
- **The fix.** The panel goes by the lyrics as last known (`LyricsModel.settled`, which the player
  page already used for the same reason), so it stays, with a spinner, while the next song's are
  found, and the pages beside it never change width when a song with lyrics follows another.
- **And when the panel does go** (a song with no lyrics, as the owner chose on 2026-10-01), or the
  window is made wider or narrower, **a page of cards keeps its place** (`KeepsItsPlace`): it's
  scrolled to the same share of its length, which in a grid of even cards is the same card at the
  top, and back at the width before, exactly where it was. On What's New, Find, Covers & Remixes,
  Playlists, Albums, the Finders, channel search, Movies/Series, the Watchlist and a person's page.
  It needs macOS 15 (being told where to scroll by a distance); on macOS 14 a page is as before.
  The layout is unchanged.
- **For checking it unseen,** `MUSICORG_BENCH` has `picks` (What's New, Find and Covers & Remixes
  filled with cards made from the library's own songs, with no look-up) and `playpick=<n>` (the nth
  card played silently), and writes out each time the lyrics panel comes or goes.

**Checked** in the unseen copy, on a scratch library of 40 songs (every seventh with no lyrics),
the same steps on the build before and after: scrolled 3,500 points down What's New, then a card
in view played.
- Before: the panel went ("looking for lyrics") and came back, and the grid was at 1,904, showing
  songs from a third of the way up the list, the card pressed out of sight.
- After: the panel stayed and the grid stayed at 3,500. A song with no lyrics (the panel goes,
  five columns) and then one with lyrics came back to 3,485. A window made wider and narrower again
  came back to exactly where it was (before: 404, then 534). A resize step costs the same as before
  (45–60 ms, measured twice each).
- `swift build` and `swift test` (391, 0 failures).
- **Not yet:** the owner's own app, which needs rebuilding and reopening.

2026-11-17, night. **A film that has all arrived plays and jumps at once** (the owner, with a
picture of a film stopped at 7:36 under "All of the film is here": "all the film is there. but
its stuck, for over 30 seconds ... its slow to play even if all the film is there and you skip
ahead, 20-30 seconds ... even now its been stuck on the same spot for over 2 minutes").

- **What was wrong.** Since 2026-10-14 every piece of a film from a torrent has been asked of
  libtorrent (`read_piece`), never read from its file, because a piece libtorrent "has" may not be
  written yet. That stayed so once all of the film was here. Each piece was then a job in
  libtorrent's disk queue, read 16 KB at a time, behind whatever else libtorrent was doing with the
  disk: writing out the last of what had arrived (which it does before anything else of a film is
  read, the moment the film is complete), and reading pieces back to check them. On this Mac's
  spinning disk, already at its limit with the songs downloading beside it, that is slow: while the
  owner's film stood still, the engine's two disk workers were each held in a single read and a
  single write for over ten seconds at a time, and a plain read of 8 MB of the same film's file took
  anything from 1 ms to 18 s. A piece libtorrent hadn't handed over in 30 seconds ended the film
  player's answer early; the player asked again a few times, then took the film for ended, and the
  picture stood still.
- **The fix.** Once all of a film's file has arrived, its pieces are read from the file, as any
  film on the disk is (`_Joined.read_file`), and nothing more is asked for first. A piece is used
  only if it has the torrent's own fingerprint for it (the SHA-1 every torrent carries for each of
  its pieces, which libtorrent checks as they arrive), so nothing that isn't on the disk yet is ever
  given as film: those last few, and a piece the film shares with a file beside it in the torrent,
  are still asked of libtorrent. While a film arrives nothing changes: libtorrent hands over every
  piece. The engine's log now says when a film starts being read from its file, when the disk took
  over two seconds for a piece, and when libtorrent didn't hand one over in 30.

**Checked** with Blender's Sintel from the real swarm, through the engine's own player in a scratch
cache, its file dropped from the Mac's memory before each jump (as a 6.5 GB film isn't in memory),
and 2 MB read after each of 12 jumps, as the film player asks:
- Before: **0.80 s** a jump (median; the slowest 1.64 s), against 0.07 s for the same 2 MB read
  straight from the file. The whole finished film read back: **48.8 s** (2.6 MB/s).
- After: **0.03 s** (the slowest 0.14 s), against 0.01 s from the file. The whole film read back:
  **1.1 s**, every part the same as the file.
- At the moment a film is complete, one jump still waited for libtorrent (2.2 s before, 1.6 s
  after): the piece it wanted wasn't written yet.
- A film in big pieces, as the owner's is (a 6.5 GB film has pieces of 4 to 16 MB): a 1 GB test
  film in 8 MB pieces, shared by a second libtorrent on this computer only, old and new engine in
  turn. The first jump the moment it was all here: **7.7 s** before (libtorrent writing out the
  last of it first), **0.12 s** after. Reading on in order after a jump: 36 MB/s before, 111 MB/s
  after. Jumps once things were quiet were about the same (0.07 s and 0.10 s: a whole 8 MB piece
  is read either way, and now checked too); what's gone is the wait on libtorrent's queue, which
  on the owner's busy disk was the 20 to 30 seconds.
- The check of 2026-10-14, after: Sintel arriving no faster than it's read (1.5 MB/s), read in
  256 KB parts each on its own connection: 494 parts served, **none** different from the finished
  file; then read straight from its file once it was all here.
- `pytest` and `ruff check`. The app is unchanged.

**Not yet:** the owner's own app, which needs rebuilding and reopening (and the film opened again).
Seen in passing, not changed: twice today a film was left "without its state saved: the disk was
slow" (what libtorrent knows of a film is noted only once its last parts are on the disk, and three
seconds weren't enough), so played again it would be checked through from 0% first.

2026-11-17, late. **A thumbs down, and Home's Recommended From Your Favourites** (the owner: "add a
thumbs down on series page, and movie page, if thumbed down, dont recommend them. for example, if
marked as watched, But thumbed down, it wont show as recommended and wont say when theres new
episodes. If hearted, on home add a list of recommendations based on those likes"). The Mac app only.

- **The thumbs down** sits beside the heart on a film's and a series' page, and in a card's
  right-click menu (the Finders', Home's and the Watchlist's): one click on, one off. Never in the
  Finder kept apart. Kept per profile on this Mac (`ThumbsDown` in the Kit, `mediaThumbsDown`), put
  away with the rest when the profile is switched, and in an export's records. Not sent to paired
  devices: the owner is being asked.
- **A heart and a thumbs down take each other off** (my choice: a title is liked or it isn't, and a
  title hearted and disliked would feed both the taste and the leaving out).
- **What it does:** the title is never in a Recommended row, and doesn't count towards the taste
  they're made from (`Recommending.taste`). A series never says it has new episodes: no "+N", no
  NEW EPISODE, not in Home's New Episodes, not back in the Watchlist's To Watch, not on the calendar
  (its episodes are still read every six hours, so whether it's watched stays right).
- **A series the owner had finished stays watched when a new episode comes out**
  (`SeriesProgress.isWatched`'s `quietly`: the episode they had caught up with is still marked
  watched). Without this it would have lost its green check and come back to To Watch, which is
  saying there's a new one. Marked Not Watched, it isn't watched. It isn't carried on with in
  Continue Watching for a new episode either (`WatchHistory.continuing`'s `quiet`).
- Everything else stays: on the Watchlist, watched, in searches and the Finders' lists.
- **Recommended From Your Favourites**, a new Home row (`HomeSection.liked`, under "Movies and
  Series" in Customise Home, to show, hide and move), put once on existing Home pages after their
  Recommended rows (`HomeLayout.addLiked`, `homeLikedAdded`). It asks the films' and the series'
  popular lists by the three leading genres of each among the hearted ones (`Recommending.liked`),
  puts them together closest to what's hearted first, and leaves out anything watched, listed,
  hearted, in the history or thumbed down. Anime has its own Recommended row and isn't asked. A
  child's profile sees only what its Australian ratings allow, as on Home's other plugin rows.
- **Every Recommended row now leaves out what's watched by the owner's word too**
  (`AppModel.isLeftOutOfRecommended`): before, only what was in the taste was left out, so a title
  marked watched from a pasted list or a sync, and never played here, could still be suggested.
- Speed, by "Quick with a big account": a card neither shows nor reads a thumbs down; the menus
  read it as they open; it's written off the main thread (`Records`); the taste, the ids left out
  and the calendar's series are worked out once and kept until the records change. A thumbs down
  is 1 ms of work on a seeded account.
- **Layout is mine**, made of the app's pieces: the thumbs down is the heart's own look beside the
  heart; the row is Home's own cards. Until the owner draws them.
- `MUSICORG_BENCH`: `thumbsdown=<id>` and `favourite=<id>` (a title's thumbs down or heart, as its
  page's buttons do, then where it stands written out), `open=<id>` (its page), and `records` says
  what has a thumbs down and what the Watchlist and New Episodes come to. `seed=` starts with no
  thumbs downs.

**Checked:** `swift build` and `swift test` (397, six new in `ThumbsDownTests`: kept and toggled,
the quiet rule, Continue Watching, the taste and ranking, what the new row asks, the row put on
Home once). In the unseen copy, against a made-up plugin on this computer with films and series by
genre and every seeded series given a new episode yesterday, on a seeded account (`seed=40x40+30`:
70 on the Watchlist, 1,500 watched, 60 hearted):
- A series watched to its end, then given a new episode: with a thumbs down, watched, "+0", no NEW
  EPISODE, not in New Episodes, not in To Watch, not on the calendar; taken off, "+1", NEW EPISODE,
  in New Episodes and To Watch and on the calendar again.
- A series part way through: with a thumbs down, still in To Watch (it's on the Watchlist), with no
  "+N"; and it was gone from Home's New Episodes in the picture.
- The new row asked films Action, Drama, Comedy and series Comedy, Action, Drama and showed 72
  titles, none of them listed or thumbed down; a title in it given a thumbs down was left out.
- The page's buttons: the thumbs down filled and the heart emptied, then the heart given and the
  thumbs down gone.
- The engine is unchanged, so `pytest` wasn't run again.

**Not yet:** the owner's own app (it needs rebuilding); the iPad and Android apps, and whether a
thumbs down should go with the sync to paired devices (the owner is being asked).

2026-11-18. **A torrent whose film isn't a video is refused** (found on 2026-11-17 in the
films' cache: two torrents with a film's name, each holding only a program, a 1.3 GB and a
1.9 GB `.exe`, fetched in full and shared on, though never run).

- **What was wrong.** A torrent's film is the file its way names, or else its biggest video
  file. When nothing in it was a video, the biggest file was taken instead, whatever it was
  (`choose_file`, so since the first version, with no reason given). So a program with a film's
  name was joined, fetched to the last byte and shared with others, and the film player was
  handed it to open. Nothing the film player can play was found that way: a torrent of
  subtitles, sound, a compressed folder or a program can't be played.
- **The fix.** The file chosen must have a video file's ending (`VIDEO_ENDINGS`, which now also
  has the older and rarer kinds the film player plays: `.3gp`, `.3g2`, `.ogv`, `.ogm`, `.divx`,
  `.vob`, `.rm`, `.rmvb`, `.asf`, `.mts`, `.m2v`, `.f4v`, so a film in one of those, played
  before by the old rule, still plays). If it hasn't, the moment the torrent's details arrive:
  nothing more of it is fetched, it's left, and what arrived is deleted from the films' cache
  (by libtorrent, its own files there; nothing of the owner's is touched). The owner is told
  why in plain words, by its kind and never its name: "That isn't a film: it's a program
  (.exe), so it wasn't downloaded." (or subtitles, sound only, a compressed folder, a disc
  image, a picture, a document). A file a way names is taken at its word only if it's a video
  too. Asked to play it again while the engine runs, it's refused at once, without joining it.
- **What the owner sees.** The film player lets go at once and shows those words where it
  shows a film that won't start, with Try Another Way and Back as before (`FilmStart`). The
  film's address answers the player with a refusal a moment before the app next asks the
  engine how the film is doing, so on a refused film the app asks the engine for its reason
  then, and shows that rather than the player's own "This film couldn't be opened." A film
  being downloaded says "Couldn't download it: That isn't a film: …" in Downloads.
- **API:** `torrent.status` has `refused` (why, or null) and a new Torrent state, `refused`;
  `keep_error` says the same for a film being kept (`docs/ENGINE_API.md`). The app reads
  `refused` (`TorrentStatus.refused`); an older app, not knowing the state, would have let it
  go after 90 seconds as if nobody shared it.
- **A disc image (`.iso`) is refused too,** as the task asked, though it was the one kind the
  old rule might have played in part: FFmpeg reads a simple made-up DVD image as one MPEG
  stream (all of the disc in order, menus and all, with none of the disc's own choices), and
  a kept one would be saved in Movies as an `.iso` the app doesn't list. Whether disc images
  should play is the owner's to say.

**Checked:**
- `pytest` (5 new tests: what's refused and the words for it, a lone program's torrent fetching
  nothing, the address answering 415 and the status saying why, played again and downloaded
  after, a download with no player refused within two seconds, another file of a kept torrent
  that isn't a video not fetched) and `ruff check`; `swift build` and `swift test` (398; one
  new, for `FilmStart` and `refused`).
- With real libtorrent on this computer only (made-up torrents shared over loopback, DHT off,
  nothing of anyone's): a 64 MB made-up program named as a film, shared at 4 MB/s, was refused
  0.85 s after its details arrived, with 2 MB of it here by then, and the cache then held
  nothing of it; played again, refused at once; downloaded with no player, refused in 2.1 s
  with `keep_error`, and the Movies folder untouched. A made-up film torrent (an `.nfo`, an
  `.srt` and an `.mkv`): the `.srt` named, refused; nothing named, the `.mkv` chosen and served
  byte for byte; the `.mkv` named, served right.
- Blender's Sintel from its swarm, through the engine's player in a scratch cache: a way naming
  its first subtitles was refused in 1.9 s with nothing left in the cache; with no file named
  the film (`Sintel.mp4`) was chosen and its start and end served; named, the same.

**Not yet:** the owner's own app, which needs rebuilding and reopening. Only libtorrent's first
moment of a refused torrent is fetched (all of its files, until it's told otherwise, a fraction
of a second); starting every torrent with nothing wanted would save even that, but changes how
every film is joined. The video apps' own torrent engines (on the iPad and Android) are separate;
they were given the same refusal later the same day, in their own project.

**Later the same day** (the owner: what isn't a film "gets deleted from the cache as soon as
possible"): **a film being downloaded with no player is chosen the moment its details arrive**,
as a film that's playing is, not at the next look two seconds on (`Player._choose_soon`, a
thread `torrent.keep` starts while the torrent's details are awaited). Until a torrent's film
is chosen, libtorrent fetches every file in it; so a program with a film's name, downloaded,
was fetched for up to two seconds before it was refused and deleted. Checked: one new test (the
two-second look kept from running, so only the quick one can leave it; it fails without the
change), `pytest` and `ruff check`; and on loopback as above, a made-up program downloaded with
no player was refused 0.52 s after it was asked for, its details' arrival included (2.1 s
before), with nothing of it left in the cache, and a made-up film downloaded the same way was
kept in Movies byte for byte. Nothing else of a torrent is ever kept: a film's other files
(an `.nfo`, subtitles, a sample, a program) are never fetched; only their share of the pieces
at the film's two ends is held, inside libtorrent's own piece file (`.<hash>.parts`), never as
a file of theirs, and goes with the film after its day.

2026-11-18. **A film's state is saved when it's left, however slow the disk** (from the "Not yet" of
the night before: twice that evening a 6.5 GB film was "left without their state saved: the disk
was slow", so played again it would be checked through from 0% first, for minutes).

- **What was wrong.** What libtorrent knows of a film (`.<hash>.resume`) is noted only once
  everything it holds of the film is written to the disk, and that was given 3 seconds, whether the
  film was closed or the engine was stopping. libtorrent does its disk work at macOS's lowest
  priority (its own `low_prio_disk`), behind everything else on a start-up disk that's often busy.
  The engine's log has it nine times since 18 Oct, every one while the app was open, none at
  quitting. Found on the way: when the 3 seconds ran out, the film was taken out of libtorrent with
  part of it still to be written; with the disk made slow, a film closed at 55% was found at 41%
  the next time.
- **Closing a film.** The film is paused (nothing more of it fetched or sent), libtorrent is asked
  to write it all out, and that's waited for as long as it takes, up to two minutes
  (`LEAVE_FLUSH_S`), on the thread it was already left on: the app is answered at once, as before.
  Only what was here when the write-out was asked for is noted (`_trimmed`). The log says how long
  the write-out took, or that two minutes weren't enough.
- **Played again while it's still being left** (closed by mistake, opened again from Continue
  Watching): it carries on as it was, with nothing noted and nothing taken out
  (`Player._take_back`). Until now it waited up to 8 seconds, then was joined afresh; with a longer
  wait it would have met itself, still in libtorrent.
- **Quitting.** What's here is asked of libtorrent before it ends, and written only after it has:
  libtorrent writes out everything it holds before it ends (measured with a made-up 512 MB film on
  this Mac: ending it took as long as a write-out asked for, 6.7 s with 256 MB waiting, 50 s with
  the disk kept out of the file cache, and every piece it had said was here was in the file after).
  So the engine no longer waits up to 3 seconds for a write-out before it stops, and notes every
  film whatever the disk. Only if nothing else still holds libtorrent at that moment (otherwise it
  ends later, who knows when, and nothing is noted). A film being left a moment before is taken
  over from its thread and noted with the rest.
- **Telling libtorrent's answers apart.** libtorrent says a film is written out in the same words
  when it was asked and when it did so by itself, which it does each time a torrent finishes
  arriving: a word that came just after a film finished could have been taken for the answer to a
  question asked a moment later. Now every write-out it owes is counted (a finish says so first:
  `torrent_finished_alert`, so libtorrent's status alerts are heard too), answers come in the order
  the write-outs began, and an answer about the same film's torrent from before (still being let go
  of) isn't taken for this one's. Measured on libtorrent 2.1 with a made-up season shared on this
  Mac: through files wanted and unwanted, pieces read, pausing, finishing twice and upload mode,
  every answer was one asked for or one after a finish (4 asked, 2 finishes, 6 answers). If one
  ever isn't, nothing more is noted of that film, and the log says so. Keeping a film waits the
  same way (`_save_kept`).
- A film joined again from its note is put in libtorrent's own queue, as one joined afresh is (it's
  noted paused and out of it); and when libtorrent doesn't take a note, the log says so.

**Checked** with Blender's Sintel from the real swarm, through the engine's own player in a scratch
cache, the disk made slow for the test (libtorrent keeping nothing in the Mac's file cache, and 64
MB allowed to wait to be written), the engine as committed and then this:
- Closed part way. Before: "left without their state saved"; played again, **70.7 s** checking,
  and 41% found of the 55% that had arrived. After: the app answered at once, the write-out took
  **7.6 s** (more than the old 3), the state was saved; played again, 68% there **at once**, with no
  check.
- The engine stopping part way. Before: **9.3 s** to stop (3.1 s of it waiting), nothing saved;
  played again, 14.8 s checking. After: **4.8 s** to stop, saved, there at once.
- With the engine's own disk settings: closed, written out in 0.7 s; stopping, 1.3 s; both noted
  all that had arrived (59% and 60%), and played again at once. (With the disk out of the file
  cache, stopping noted 30% of 61%: libtorrent then counts a piece as here only once it's read it
  back. The rest is fetched again.)
- Closed and played again 0.3 s later, part way (before the write-out was done): carried on,
  its first megabyte in 0.01 to 0.46 s, fetching on, ramping up as a film joined afresh does (it's
  given the same head start over TCP). On the slowed disk, in 3 of 32 tries (all in one busier
  stretch), the first megabyte waited 30 s or more instead: libtorrent's reads of a film wait
  behind its writes, at its lowest disk priority (measured alone, with the same disk: a read after
  a pause and a write-out took up to 9.8 s, and none was lost). The engine as committed, in the
  same case, joined the film afresh: 3.5 s when its 3 s write-out had finished in time, else a
  full check (70.7 s above).
- Every time, each piece libtorrent said was here when the film was played again was checked
  against the torrent's own fingerprint in the file: **none** different (292 to 985 pieces a run).
- The check of 2026-10-14: Sintel arriving no faster than it's read, 494 parts served, none
  different from the finished file.
- `pytest` and `ruff check`. The app is unchanged.

**Not yet:** the owner's own app (the engine changes when the app is rebuilt and reopened).
**Not changed, and the owner's to decide:** libtorrent's lowest disk priority, which is why its
write-outs (and, on 17 Nov, its reads) are so slow on the busy disk. At normal priority films would
arrive and be written out sooner, but compete with everything else on the disk.

2026-11-18. **A thumbs down hides a title from the Watchlist, and thumbs downs travel with the
sync** (the owner, the day after the thumbs down came: "Anything that is thumbed down, but
Watchlisted doesnt appear on the watchlist"; asked "Should thumbs downs travel with the sync to
paired devices, the way the Watchlist and what's watched do?": "yes"; and yes to the thumbs down
on the video apps too, which are a separate project).

- **The Watchlist page leaves out what has a thumbs down**: not in To Watch, not in Watched, and
  not in the Finders' list-menu Watchlist (`AppModel.watchlistPage`, `listed`;
  `ThumbsDown.without` in the Kit). My reading of "doesn't appear on the watchlist": the page
  doesn't show it, but it **stays on the list itself**, so the sync still carries it and taking
  the thumbs down off brings it straight back. Worked out once with the records, as the page's
  lists already were (`worked`), never in a card. The Finders' own Watched list still shows it.
- **Thumbs downs in the sync** (`docs/ENGINE_API.md`, section 3): a fourth list in a profile's
  watching, `thumbsDown`, the same titles as the Watchlist's, given by the app (`watching.set`),
  to a paired video app (`GET /sync/v1/watching`) and taken from one (`POST`), checked as the
  Watchlist's titles are, 5,000 at most (`sharing.check_watching`). An engine or a device from
  before simply hasn't the list: nothing else changes for them. The Kit: `WatchSync.State`'s
  `thumbsDown`, `WatchSync.mergeThumbsDown`, given and taken for the open profile and for the
  others where they're put away.
- **Adding up, as the Watchlist does**: a title with a thumbs down on the device gets one here,
  after the ones here; nothing is ever taken off. **One the owner took off here isn't put back**
  (`ThumbsDown.takenOff`, a profile's own record, in an export's records; taking it off by giving
  a heart counts too). **One that arrives for a title hearted here isn't taken** (my choice): a
  heart and a thumbs down take each other off, a sync never takes anything away, and the heart is
  this side's own word; it isn't remembered as taken off, so the thumbs down comes with the next
  sync once the heart is gone. Hearts still don't travel. One that arrives acts exactly as one
  given here (no new episodes, never recommended, off the Watchlist page).
- The privacy policy says so ("and what you've given a thumbs down", and that the device is given
  the same of the profile's; `Legal`, `docs/PRIVACY.md`, dated 18 November), and CLAUDE.md's
  sharing promise records the owner's yes.
- The unseen copy (`MUSICORG_SNAPSHOT`) never announces a share on the home network: the owner's
  devices would find a second Mac. Its checks of the sync can't be seen from outside this Mac now.
- Deviation, docs only: `docs/ENGINE_API.md` said a device may send 50,000 watched; it's 75,000
  since 2026-11-14 (`MOST_WATCHED`).

**Checked:** Kit tests (`ThumbsDownTests`: the page's filter, what's taken off, the list sent and
read back, a state from before, the merge's rules, one that arrives acting as one given here);
`pytest` (the new list checked, given, taken, a watching kept before it) and `ruff check`. **End to
end on loopback**, in a scratch home: the unseen copy with the made-up plugin and records the size
of the owner's (`seed=40x40+30`), its engine's share on 127.0.0.1 and a port of its own (never the
owner's share), and a stand-in iPad paired by a key made for the run, syncing as a video app does:
- a thumbs down on Made-up Series 1 (caught up, a new episode out): off the Watchlist page, still
  watched, no +1, no NEW EPISODE, its heart off; the device was given it within seconds;
- the device sent four: a film (taken, and gone from the page's Watched: 20 films to 19), a series
  the Mac had never seen (taken), one hearted on the Mac (**not** taken, still hearted), and one the
  Mac had given and taken off (**not** put back);
- the thumbs down taken off Made-up Series 1: back on the page with its +1 and NEW EPISODE; the
  device, which still had it, sent it again, and it **wasn't** put back. The device's last copy of
  the Mac's: the film and the series it sent, nothing else.

**Not yet:** the owner's own app (the engine's part is live at the app's next start; the app's
part at its next build). The video apps' side is the video apps' project.

2026-11-26. **Recommended on a film's and a series' page** (the owner: "under that, can we add a
row of recommended movies, that go by the genre and also the movie that was watched, not just the
genre but also closest related to the movie or series being watched"; one spec for every app, from
the main chat).

- **The row** (`PageRecommendedRow`, after the ways to play in `MovieView`): poster cards headed
  Recommended at the very bottom of every film's and series' page, anime's too, made of Home's own
  `PagedCards` (no longer private to Home) and `MediaCard`, their marks worked out once for the row.
  A click opens that title over this page; Back comes back to it, scrolled where it was. Never on a
  page from the Finder kept apart. With nothing to show, no row and no heading.
- **Engine: `tmdb.recommendations`** (read-only, `docs/ENGINE_API.md`): TMDB's recommendations for
  a title, then its similar, page 1 of each, asked at once, each title once by its IMDb id, never
  the title itself or one of the other kind. A list TMDB can't give is left out and the other
  given; an anime (`kitsu:`) has none and asks nothing.
- **The Kit: `Recommending.forTitle`**: TMDB's that share a genre with the title, the most of its
  genres shared first (a tie keeps TMDB's order); then, with fewer than twelve of those showing (no
  key, anime, or few), the plugins' popular lists of up to three of its genres, as Home's
  Recommended rows ask them (`Recommending.asks`), after TMDB's, by the same count; twenty at most.
  Left out as Home's Recommended rows leave out (`AppModel.isLeftOutOfRecommended`), and as the
  Finders' lists do by the original language chosen and a child's ratings (`TitleFilter`; an
  unknown is never shown).
- **Asked only once the page's own details and ways to play have come**, and kept for the title
  while the app runs (`AppModel.pageRecommendedKept`; an answer that failed isn't kept). TMDB is
  still asked eight at a time at most (the engine's gate).
- Deviations from the spec, and why: **genre names are matched by their words**
  (`Recommending.genreWords`): TMDB says "Science Fiction" and, for series, "Action & Adventure" or
  "Sci-Fi & Fantasy", where the plugins say "Sci-Fi", "Action", "Adventure"; compared as written,
  a TMDB title's page shared no genre with any plugin's card, and the popular lists couldn't be
  asked by its genres. A card from a popular list counts the genre it was asked by as its own. The
  engine leaves out what TMDB gives with no poster (blank cards, as `tmdb.search` does).
- The unseen copy's `open=` step had a second form, `open=series:tt0000001:Name`, that never ran
  (the first `open=` caught every step): one branch now takes both, and `open=series|kitsu:12|Name|anime`
  for an id with a colon. It writes out each Recommended row it draws (`BENCH recommended row`).

**Checked:** `pytest` (2470 passed; the two lists in order, each once, without the title, no
poster or IMDb id; one list missing; an anime, an unknown title, a film TMDB knows only as a
series; over RPC) and `ruff check`; `swift build` and `swift test` (408, with `PageRecommendedTests`:
overlap order, ties, fill, leave-outs, twenty at most, the title itself). **In the unseen copy**,
with a scratch engine home, a made-up plugin (with a list of anime) and a stand-in TMDB on this
computer (never the real one, no real key): a film (Action, Drama, Science Fiction: the one
sharing all three first, a Horror one and one given a thumbs down left out, the page's own title
not in its fill, twenty cards), a series (TMDB's "Action & Adventure" meeting the plugin's
"Action"), an anime (no TMDB: the two sharing both its genres first, itself left out), and a film
TMDB gave fifteen for (no popular list asked); a card clicked opened its page over the series',
and Back came back to the series scrolled to its row.

**Not checked:** the real TMDB (its `recommendations` and `similar` answers are read as its
documentation shows them); the language filter and a child's ratings on this row (the Finders'
own `TitleFilter`, unchanged). **Not yet:** the owner's app (the engine's part at the app's next
start, the row at its next build).

Later the same evening (asked by the main chat): **the row keeps to the page's own kind.** A list
of anime holds films and series both, each saying which, and the anime fill took the list as it
came, so an anime film's page could show anime series (the stand-in list had only series, and
so does the recorded Kitsu list). `Recommending.forTitle` (and `wantsFill`) now takes the page's
`type` and keeps only titles of it, from TMDB too. Test: a mixed list of anime, from an anime
film's page and an anime series' page. `swift build` and `swift test` (409) pass.

2026-11-30. **The bear in the menu bar** (the owner: "an icon in the top right corner of the mac,
that even with the bear media mac closed, it will still sync last watched, watched time from
other devices without having the bear media app open"). With Settings → Sync's new switch, "Keep
syncing from the menu bar when Bear Media is closed" (on as standard, shown while the library is
shared), closing Bear Media (its red button, ⌘W, ⌘Q, a picture's red button in full screen) puts
the window away instead of quitting: what's playing stops, the Dock's icon and the menus go, and
the app keeps running with its engine, so paired devices keep syncing through the Mac exactly as
with the window open (the app takes what one sends and gives it to the others). A bear's head (the
icon's own, drawn in code as one shape, as menu bar icons are) sits in the menu bar; its menu says
whether devices can sync and when each last did, with Open Bear Media, Sync Settings… and Quit Bear
Media. Opening the app from the Finder brings the window back as it was left. Bear Media's menu
then has Close to the Menu Bar (⌘Q) and Quit Bear Media Completely (⌥⌘Q); macOS's own quit
(shutting down, logging out, a script) quits as ever. While away, App Nap is held off (the Mac may
still sleep). With the switch off, or nothing shared, closing quits as before.

How: the window is only ever put away (`orderOut`), never closed, so it comes back as it was; its
red button is given to the app (`AppModel.takeCloseButton`, taken again when the window comes
forward or leaves full screen); ⌘W and ⌘Q are the app's own commands (`.saveItem`,
`.appTermination`); the bear is SwiftUI's `MenuBarExtra`, never shown by the unseen copy.
`MenuBarSync` in the Kit says when closing stays and what the menu says (tests: when it stays, the
first line, each device's line). Privacy policy and terms: one sentence, that syncing goes on from
the menu bar until it's quit there.

Checked in the unseen copy (a scratch engine home and library, its share on this computer's
loopback only, two made-up devices paired): the red button put the window away (the engine still
answering and sharing, App Nap held off), and with it away the made-up TV, waiting for a change,
had the made-up iPad's watched episode 0.5 s after the iPad sent it; opening the app again
(macOS's own question to the app's delegate) brought the window back whole; ⌘Q put it away and
back the same way; the menus have one ⌘W, Close to the Menu Bar ⌘Q and Quit Bear Media Completely
⌥⌘Q; with the switch off, the red button quit the app and its engine as before. **Not checked:**
the bear itself and its menu in the menu bar (the unseen copy never shows it), and the Dock's icon
and the menus going and coming back on the real screen; both wait for the owner's app.

2026-11-30, later. **The bear starts with the Mac** (the owner: "bear media the whole app shouldnt
start on startup, but the menu bar, should so that it syncs no matter what"). Settings → Sync has a
second switch under the menu bar's, "Start syncing from the menu bar when the Mac starts" (on as
standard). With both on and the library shared, the app puts an agent of its own in macOS's login
items (`SMAppService.agent`, `app/Resources/LaunchAgents/org.musicorganizer.app.menubar.plist`,
copied into `Contents/Library/LaunchAgents` by `scripts/build_app.sh` and `scripts/package_app.sh`)
and takes it out when they're not (`LoginStart`, kept in step whenever the settings change). At
login macOS runs the app's own program with `--menu-bar-at-login`: the app starts as ever, engine
and all, with no Dock icon, and its window is unseen from its first moment and put away as soon as
it's on the screen (`AppModel.startInMenuBar`), so there's only the bear, and devices sync through
the Mac from then on. Opening Bear Media brings the window, the app ready in it (no loading film).
A start at login with nothing to do stops before anything of it is made: Bear Media open already
(macOS also runs the agent the moment it's added), or the switches turned off since
(`MenuBarSync.launch`). If macOS has it switched off in System Settings → Login Items, Settings →
Sync says so, with Open Login Items. The uninstaller asks each copy of the app to take itself out
of the login items first (`--forget-login-start`). Privacy policy: one sentence more.

The agent runs the app's own program rather than asking macOS to open the app by its id, so it's
always this copy that starts. Tried first with a copy under another id: macOS knows a copy started
that way as the app, and opening it from the Finder went to that copy rather than starting another.

Checked in the unseen copy, started as the agent starts it: straight into the menu bar (window
away, engine answering and sharing, App Nap held off, the app ready), and opening it again brought
the window back showing the app; with sharing off, or either switch off, it stopped at once and
started no engine; and a copy with an id of its own, started at login while another was open,
stopped at once and left the other running. Kit tests: when it starts at login, and what a start
does.

Then on the owner's app, rebuilt: on its first start macOS added the agent (`launchctl print
gui/<uid>/org.musicorganizer.app.menubar`: run at load, the app's program with
`--menu-bar-at-login`; Login Items: enabled, allowed), and the copy macOS ran as it was added found
the app open and stopped (exit 0). Quit, then started by macOS as at login (`launchctl
kickstart`): the bear was in the menu bar in 0.2 s, and the window was on the screen only fully
see-through (35 ms, and 0.4 s the second time) before it was put away; no Dock icon (macOS: a
"UIElement"), the engine running and sharing. Opened from the Finder's way (`open`), the same copy
showed its window whole, its Dock icon back. **Not tried:** a real logout and login, which the
`kickstart` stands in for.

Started this way, the app's program is named only from inside the app ("Contents/MacOS/
MusicOrganizer", as the agent gives it), so a search for "Bear Media.app/Contents/MacOS/…" among
the running programs misses it: `scripts/build_app.sh --open` and the uninstaller now ask macOS by
the app's id (`lsappinfo`).

2026-12-01. **Closing the window no longer crashes Bear Media when the bear isn't to stay** (the
family audit of 1 December, B2, the owner's yes to its top ten). With Settings → Sync's menu bar
switch off, nothing shared, or on a new install, the red button, ⌘W and a picture's red button in
full screen called `performClose`, which presses the red button, and the red button is
`closeWindow` itself (`takeCloseButton`): it went round until the stack ran out and macOS said
"Bear Media quit unexpectedly", so the normal quit was skipped (records waiting to be written, and
listening time not yet told, were lost). It's `close()` now, which shuts the window without
pressing anything, and the app quits by macOS's own way (`applicationShouldTerminateAfterLastWindowClosed`),
which writes what's waiting. The same fault was in the unseen run of 30 November with the switch
off, read then as "switch-off quits": its crash report is from that run. Checked in the unseen copy
with the switch off: the red button closed the window and the app ended by itself (exit 0, no
crash report, its engine gone).

2026-12-01. **An engine that has gone no longer leaves a core at 100%** (audit B1). The app read
the engine's log stream with a `readabilityHandler` that was never let go: once the engine ended,
Foundation called it with nothing, hundreds of thousands of times a second, for as long as the app
ran, one core for each engine ever started (each profile switch, Choose Library, Make a New
Library, Try Again, a crash). Now the stream's end lets it go (`EngineProcess`). Kit test: an
engine that writes a line and ends; a second later the app has used next to nothing (with the old
reader, the test fails), and the line is kept for the error screen.

2026-12-01. **A film played while downloads run is no longer kept waiting by libtorrent** (audit
B12). libtorrent runs three torrents at a time unless it's told otherwise, and every torrent here
is in its queue: with three downloading (Download Season fills that at once), a film played was
paused at the back with nobody connected, and after 45 s the player said "Nobody is sharing this
one". Every torrent joined now runs at once (`QUEUE_SETTINGS`: 20 downloading, 20 sharing, 40 in
all, slow ones counted, as the iPad and Android have had since they began), and a film that's
played goes first in the queue (`queue_position_top`), before those only being downloaded. Tests:
the settings libtorrent is given, and a film played goes first while one being downloaded
doesn't. Not tried against a real swarm (it's libtorrent's own queue).

2026-12-01. **Kept healthy for days in the menu bar** (audit B3, B4 and B14: three faults that
showed only once the app stopped quitting, 30 November).
- **Syncing that stops says so, and is tried again** (B3). An engine that stopped with the window
  away, or a library that didn't open at a login start, left nothing syncing while the bear's menu
  said "Bear Media is starting…" for good. Now it says "Syncing has stopped", with Try Again; and
  while the window is away the app tries again by itself, after half a minute, then two, ten, and
  every half hour after, until it works or the window is back (`MenuBarSync.retryWait`,
  `AppModel.retryWhileAway`). With the window showing, the page's own Try Again is the owner's.
- **Series are read again while the app stays open** (B4). Only the pages read them (Home, the
  Watchlist, the calendar), and a page is kept as it was left (`PageHost`), so each read once a
  session: in the menu bar for days, New Episodes, "+N", NEW EPISODE and the calendar fell days
  behind the devices. Now the app looks every hour, and when the window comes back from the menu
  bar (`AppModel.readAgain`): series whose episodes are six hours old are read again, and the
  calendar's videos an hour old, those only while the window shows (they're asked of YouTube).
- **The cache clear-outs run every hour** (B14). They ran only as the engine started (and the
  films' every ten minutes while a film was open), so with the engine running from login for weeks,
  a stopped web download, a film a device stopped sending or an old torrent stayed for weeks on the
  start-up disk, past the one-day and two-day promises. Now the engine clears all three as it
  starts and every hour after, sparing what's in use as each does already (`Server.sweep_caches`;
  `Share.sweep` spares the films devices are sending now).

Tests: the bear's "Syncing has stopped" and the waits between tries (Kit); the engine's caches
cleared of what's old, a film that's open spared, as it starts and then every hour until it stops.

2026-12-01. **A jump in a film still arriving lets go of the place it left** (audit S1, as the iPad
and Android have done since 7 November). Each question the film player asks of a file is now a
reader with a number (`_Joined.film`), the newest the highest. A newer reader that starts before
where the newest was reading, or more than 2 MB after it (`JUMP_BYTES`), is a jump: every deadline
goes, and what came after the place left goes back to the film's own priority (`_jumped`); then the
new place is asked for first. A reader the player has left for a newer one asks for nothing more,
and stops waiting at once. Until now the place left kept its deadlines and its bands, and its
reader asked for it again every two seconds for up to two minutes.

**Measured with Sintel** (a scratch cache, arriving at 1.5 MB/s, a reader left behind waiting at
each jump, as a player leaves one): the first 256 KB after jumps to 60%, 30% and 85% came in 5.5,
6.4 and 4.5 s with the engine before, and 5.7, 6.5 and 5.1 s with this one. **No quicker**: the
reader left behind wasn't what the jump waited on there. Even the film's first read, with nothing
to let go, took 4 to 4.5 s in both. One lead, not taken: with libtorrent's `request_queue_time` at
1 s (its own is 3: it keeps three seconds of requests waiting at each sharer, and a new one goes
behind them), the same jumps came in 4.5, 3.0 and 2.0 s, but the first read in 8.8 s, so one run
says nothing yet. Then every 256 KB part of the film read over its address, each its own
connection, as it arrived: 494 parts, none short, **0 wrong** against the finished file.

Test: a jump lets go of the place left (its deadlines, its bands back to the film's priority, its
reader stops waiting and asks for nothing more), and a newer question just on from the last isn't
a jump.

2026-12-01. **A download under way is never cleared from the films' cache** (audit B13; the owner's
yes, asked directly, to changing CLAUDE.md's one-day rule). The engine cleared what had arrived of
a torrent a day after it was last touched, as it started, before the app had asked for the
downloads under way again: one the Mac was off (or Bear Media closed) for over a day started
again from 0%. Now the app names the torrents of every profile's unfinished downloads
(`torrent.keeping`: Download, Download Season's waiting episodes; the open profile's as saved and
the others' as put away, `DownloadsUnderWay` in the Kit), as it opens, before they carry on, and
whenever they change; the engine spares each one's note, its parts file and the files and folders
its note names (`torrents.kept_names`), and doesn't clear the films' cache as it starts until the
app has said (or the hour is up, for an engine with no app). A film that was only played still
goes a day after it was last played. One thing it can't spare: a download cut off before it was
ever left has no note, so its folder isn't known by its id, and goes after its day as before (it
would be checked from 0% then anyway). CLAUDE.md (rule 3's torrents line, `torrents`, and the
torrent promises) and `docs/ENGINE_API.md` say so.

Tests: the torrents named are spared, with their note's folder, while a film only played goes; a
torrent with no note has only its id's names; the film player spares what the app named; the
engine doesn't clear the films' cache as it starts until the app has named the downloads, then
clears it sparing them, and refuses an id that isn't one (engine); the downloads under way of
every profile, the open one's own put-away copy left out (Kit).


2026-12-07. **Timed lyrics are checked for the length they were really made for** (the owner: the
lyrics were wrong for many songs, with a list of twenty). LRCLIB is written by its users, and the
same timed lyrics are uploaded again under other lengths: a music video's, a compilation's, a
remix's. The 2-s check took a record's own length on trust, so the album's timing passed under a
video rip's length and every line came early or late. What was wrong with the songs on the list:

- **The album's timing under a music video's length** (Knock Knock, Float, Santeria, Wicked
  Games, Hang Me Up To Dry): the owner's rips of the videos are longer than the album track, the
  song starting 5 to 29 s in (Knock Knock's video also pauses 4 s at 1:57), and LRCLIB had the
  album's timing copied under the video's length.
- **Lines that run past the end of the song** (Dark Fantasy: a record of 3:20 whose lines run to
  4:37; Right On Time: a record of 1:53 with lines from 0:44 to 2:36).
- **Another version's timing** (Bury A Friend's Zeds Dead remix, Gold's bootleg, Wicked Game's
  Sonny Alven remix, Lose It's Jerry Folk remix): the lyrics batch of 2026-10-01 looked these up
  under titles that had lost their version, and when the version was put back on 2026-10-04 the
  `.lrc` moved with the file and was never looked up again. The version guard also only knew a
  few kinds, one way round.
- **A live take given the studio timing** (Secrets, from One Night In Malibu), **a minority
  record** (Pursuit Of Happiness's extended remix: two records 4 s early, thirteen that agree),
  and **records timed to the video's own intro** passed over for the album's (Frick Park Market,
  Clean Bandit's I Miss You: right on 2026-10-01, replaced on 2026-10-04 by a copy).
- No fault was found in Life Goes On, Freakin' Out, Everything I Wanted, Don't Stop Me Now, She
  Knows or blink-182's I Miss You: their timing passes every check, and a lookup now gives the
  same again.

What the lookup does now (`lyrics`, its docstring says it in full):

- Every record of the song LRCLIB has is asked for (its title as it is, and without its versions
  and featured artists), and the same timing (the same words within a second, in order) is looked
  for under other lengths. Timing is trusted only if at least half the records carrying it are of
  the file's length (within 3 s, for LRCLIB's whole seconds), and not if a record of the official
  track's length carries it while the file isn't that length. For a file that is the official
  track, copies under other lengths say nothing against it (Faded's album timing is on LRCLIB
  eleven times under its video's length), unless its title names a take of its own and most
  records carrying the timing are another name's at another length (Secrets, from One Night In
  Malibu: the studio song's timing, on seventeen records of "Secrets").
- Timed lines must end before the file does.
- The version guard is every version kind but clean, explicit and remastered, both ways round.
- When the own record's timing isn't trusted, or three times as many records of the length carry
  another, YouTube Music's timing for the exact track comes next, then another record of the same
  name, version and length whose timing is trusted.
- A lookup says whether every source answered (`Found.complete`): YouTube Music failing isn't "no
  timed lyrics".

**A song that's another cut than its official track is timed by its sound, never by guessing
from the lengths.** Measured on 85 of the owner's rips against the research's offsets, 54 begin
exactly where the official track does (In Da Club only runs on 48 s longer: the album's timing
fits it) and 31 don't (from 1 to 75 s away). By the lengths alone the two can't be told apart, so
a rule that set aside the album's timing for every longer rip would have taken correct timing
from three songs for each one it put right. Instead:

- A file whose length differs from its known official track's by more than 2 s is another cut
  (`lyrics.another_cut`). When nothing is timed for the file itself, the lookup hands back the
  official track's timing (YouTube Music's first, else LRCLIB's record of the track's length) as
  `Found.line_up`.
- `musicorg lyrics --line-up` (`plan.create`'s `line_up`) has the lyrics job line the two sounds
  up as Karaoke lines up a video (`videolyrics.line_up`, the same time map) and move each line to
  where it's sung in the file; a line the file leaves out isn't shown. Offline, against the
  research's own fingerprints of the official tracks, the map agreed with the measured offsets on
  82 of the 85 rips, and the other three are rips cut differently from the track (a verse
  missing, a shorter edit, a pause in the middle), where its several pieces are the right answer.
- The track's whole sound is fetched for it, which counts as a download (the owner, 2026-10-03):
  the job waits its turn and keeps to the daily cap like a download (`JobContext.spend_download`;
  with the cap reached it waits for the next run). Its fingerprint is kept 30 days. The plan's
  summary counts the songs as `another_cut`, and as `downloads` when lining up.
- Without `--line-up` (Find Missing Lyrics in the app, which runs at once without asking), such a
  song keeps the timed lyrics it has, and gets plain ones if it has none: no download is spent
  unasked. A sound that can't be fetched leaves its timing as it is too; a file whose sound isn't
  the official track's has its timing set aside.
- A timed text with an `[offset:]` of its own isn't lined up: players read it differently.

And the library side (`pipeline`):

- A lyrics job sets aside a `.lrc` the lookup no longer trusts, in `_Replaced/`, journaled and
  undoable; the words in the tags stay. A `.lrc` replaced by new timing is kept the same way. So
  does a found copy whose upgrade's lookup has no trusted timing (it used to keep the `.lrc` it
  moved with).
- `musicorg lyrics --recheck` (and `plan.create`'s `lyrics` option `recheck`): only songs that have
  lyrics, looked up again.
- Lyrics the owner set by hand in Edit Details (typed, pasted or taken away) are never looked up
  again over them (`browse.owner_lyrics`, from the journal); a lyrics plan counts them in
  `skipped.owner_lyrics`. Find Missing Lyrics used to put back lyrics the owner had taken away.
- A download's lookup knows it is the official track (its own length).

What a re-check would do to the owner's library (`musicorg lyrics --recheck --line-up`, worked
out read-only against a copy of its index and the lookups' answers, lining up against the
research's own fingerprints of the official tracks; nothing was written): of 1,639 songs with
lyrics, 1,137 stay as they are; 314 are another cut and are lined up (222 retimed, 79 timed for
the first time, 13 not measured here: a download each); 77 get trusted timing from elsewhere and
8 are timed for the first time; 97 have their timing set aside, keeping their words; 6 are the
owner's own and are left alone. Of the lined-up songs the research had measured, 283 of 299
start where it found the song within half a second, and the other 16 are cut in pieces, starting
at another place it measured. The plan waits for the owner's yes: about 314 downloads, two days
of the daily limit.

`docs/LIBRARY_CONTRACT.md` (Lyrics), `docs/ENGINE_API.md` and CLAUDE.md's `videolyrics` line say
so.

Tests (every lyric in them is made up): the album's timing under a video's length; the official
track's timing for a longer rip; lines past the end; LRCLIB's whole seconds; another record timed
for the rip; a timing far more records carry, and one only a few more do; YouTube Music's before
another record, and after it when it has none; the official track's own timing copied under other
lengths; a live album's take, and a take's own track given the plain song's timing; versions both
ways; YouTube Music's lines past the end; another cut is handed the official timing to line up,
YouTube Music's first; which files are another cut (lyrics). Timing with an `[offset:]` isn't
lined up; a rip with a scene in the middle is lined up in two pieces (videolyrics). A re-check
sets aside timing it no longer trusts and undo brings it back; nothing is set aside when
YouTube Music couldn't be asked; new timing keeps the old; the owner's own lyrics are skipped,
until undone; a re-check is only for songs with lyrics; a found copy's old `.lrc` goes when its
lookup has none; a download is looked up as the official track; a rip's timing is lined up with
its own sound and counted as a download; it waits for room under the daily cap; its timing stays
when the track's sound can't be had, or when the plan doesn't line up; it's set aside when the rip
isn't the same recording; the plan counts the rips it may line up (pipeline).

2026-12-04. **A rebuilt Bear Media adds its login item again** (the owner: "bear media on the mac
crashed on mac startup"). macOS killed the agent's copy at login before it began ("Launch
Constraint Violation", `OS_REASON_CODESIGNING`): Bear Media is signed by the owner's own
certificate, with no team behind it, so macOS holds the agent to the fingerprint (cdhash) of the
build that added it, and the rebuild of 1 December changed it. `LoginStart` left an agent that was
already on alone, so it never caught up. Now the app notes the build that added it
(`MenuBarSync.addedByKey`, the running code's cdhash, read with Security.framework; the computer's
setting, not a profile's), and a build opened by the owner that isn't that one takes the login item
out and adds it again (`MenuBarSync.loginItemStep`). It's never done by the agent's own copy, and
it's left alone while macOS has it switched off in System Settings. One added before this was noted
counts as another build's, so the owner's next open of the app puts it right.

Kit test: what's done for each state of the login item, this build or another, the agent's copy or
the owner's start; and which build added it isn't a profile's. Checked that the fingerprint read
this way is the one `codesign` shows (a scratch program). **Not yet tried on the owner's app**: that
needs a rebuild, an open, then a start as at login (`launchctl kickstart`).

2026-12-07. **Bear Media no longer waits on macOS's login items with its window, and keys don't
reach the page under the loading screen** (the owner: "the startup was painfully slow, and the app
was running at a app not responding after that", and the same morning "it opened playing vision
quest episode").

- **The hang.** macOS's report of the app not responding (11:51 that day) had the main thread in
  Settings → Sync asking whether macOS has the login start switched off (`SMAppService.status`, a
  message to macOS's own login items service, waited for). That page is kept while it's out of
  sight (`PageHost`), and it asked each time the app came to the front; the app asked the same as it
  started, before its engine (47 s passed that morning between the app starting and its engine
  starting). Every question for the login items is now asked on a queue of its own
  (`LoginStart.queue`), never on the main thread, and Settings → Sync asks only when its line could
  show. Normally the answer takes a millisecond; with the disk busy it held the window.
- **Why the disk was busy.** That morning, from 10:38 to 11:09, every one of the library's 1,425
  MP3s was being measured with ffmpeg from the same spinning disk (the 256 kbps question), and Bear
  Media was opened at 10:59. Its memory wasn't the trouble (292 MB, on a Mac with 40 GB).
- **The episode that started by itself.** It was the Mac's: the history has VisionQuest S1 E2
  started at 11:01:18.349, in the second the app became ready, behind the loading screen (a time the
  Mac makes itself; those a device syncs are whole seconds). Its torrent found nobody so soon after
  the start (the way kept had no trackers) and the player said so. Nothing in the app starts a film
  as it opens, and a click on the loading screen doesn't get through to the page under it (tried
  in the unseen copy: the same click on a Continue Watching card played it with the loading screen
  away, and did nothing with it up). But keys did: the page under the loading screen is made and
  live, an arrow and Return open a card on Home, and keys pressed while the app wasn't answering
  all arrive at once when it is. That's the one way left, and it's closed: while the loading screen
  shows, every key but a ⌘ one is let go unanswered. Not proved to be what happened.
- For the bench: `bear` and `nobear` put the loading screen back over the page and take it away, and
  `play()` says `BENCH play: <title>`.

Checked: `swift build`, `swift test` (418); the unseen copy through Settings → Sync and a held
loading screen (a click and keys under it play nothing; after it, the same click opens the card).
**Not yet on the owner's app**: that needs a rebuild.

2026-12-07. **Songs at 256 kbps with YouTube Music Premium, and the 256 swap** (the owner: "keep
only the 39, and redo the rest ... Build the 256 swap, including in settings, 128,256 download
preference and a Swap 128 to 256 conversion in settings ... incase someone gets a youtube premium
account after downloading many 128 kbps songs").

- **The sign-in stays in the owner's browser.** In Settings → Downloads → Song Quality the owner
  picks the browser signed in to YouTube Music with Premium; the engine looks at one of the
  library's songs with it (`account.connect`, service `youtube`: `youtube.premium_check`, through
  the limiter, downloading nothing) and keeps only which browser it is (`accounts.json`, each
  profile's own). At each download yt-dlp reads that browser's sign-in (`cookiesfrombrowser`); it's
  never given a cookie file, so it writes none. It copies Chrome's and Firefox's cookie databases
  into a temporary folder of the system's while it reads them (rule 3 says so now); Safari's is only
  read, and needs Full Disk Access for Bear Media. A sign-in window inside Bear Media wasn't built:
  Google turns away sign-ins in a browser inside an app (and the rule is that nothing pretends to be
  a browser), and the app would have had to keep a copy of the login, which YouTube keeps changing.
- **128 or 256** (`settings.set`'s `song_quality`, the computer's, 128 as standard): at 256 with a
  sign-in, a new song asks for 141, else 140, at its YouTube Music address, and either is accepted.
  SoundCloud is as before.
- **The swap** (plan kind `swap`): every song with a YouTube Music track, but not a video, a copy
  whose match is unconfirmed, or one already 141. Each is downloaded again as 141 and nothing else,
  checked (AAC, format 141, at least 192 kbps, a download's own length), put through the
  fingerprint gate against the song (anything but `match` stays as it is, with the reason, for
  review), given every tag the song had (its MUSICORG_ID, so its hearts, plays and playlists), and
  committed in its place, the old file to `_Replaced/`. A rip stays linked to its song, and undo
  puts everything back. Before anything is downloaded, a lossless file, and an MP3 above 260 kbps
  whose sound reaches past 20 kHz (`tags.sound_reaches_khz`: ffmpeg's level in each band from 8 to
  21 kHz against the 4–8 kHz band, over 30 s), is kept as it is. Run read-only over the owner's
  1,425 MP3s, it keeps the same 39 as the morning's measurement, no more and no fewer.
- **Timed lyrics follow the sound** (`lyrics.shifted`): a song whose old file was another cut than
  its track had its timed lyrics lined up with that file, and when the gate finds the track's sound
  a quarter of a second or more apart from it, they're moved by that much (`GateResult.offset_s`).
  Any other song's are the track's own timing already, and stay.
- **A sign-in that stops working pauses the queue** (`SignInError`; `queue.status` says why and
  resume clears it), and the song waits. A song not offered at 256 goes to review
  (`format_256_unavailable`) and stays as it is.
- `queue.tally` says how the newest swap stands, since a swap isn't in Downloads.
- App: Settings → Downloads → Song Quality (`SongQualitySection`; its words are `SongQuality` in the
  Kit): 128 or 256, the browser (Use This Browser, Check Again, Forget), and Swap Songs to 256
  kbps…, which says what the plan will do before anything starts, then how far it's got. The
  Accounts row says whether Premium is signed in. The layout is mine until the owner draws it.

Deviation: whether YouTube saw Premium is learned by wrapping yt-dlp's private
`_is_premium_subscriber` (checked against 2026.09.27); if a later yt-dlp drops it, the check goes
by whether 141 was offered. **Never tried against a real Premium account**: yt-dlp is a stand-in in
every test. First on the owner's: Use This Browser, then a swap of a few songs. A list of every
song before the swap was left on the owner's Desktop (outside the repository).

Tests: `test_swap.py` (the download, the sign-in, the plan, the swap and its undo, the keep rule,
the gate, lyrics moved, the pause, the tally, over RPC); the old download stand-ins take `premium`;
Kit: `SongQualityTests`.

2026-12-07, later. **The swap doesn't keep a converter site's copy of a YouTube video** (the
owner: "Yes, keep 37"). Two of the 39 MP3s the keep rule kept, labelled 320 kbps with a little
sound past 20 kHz, were Y2meta's copies of YouTube's own (Opus) sound, as the main chat's
measurement had found. An MP3 whose encoder tag is ffmpeg's (`Lavf…`) or whose name, or name
before it was copied in, carries a converter's (Y2meta) is now swapped like any other
(`tags.converter_mark`). Run read-only over the 39, it keeps 37 and swaps exactly those two.
The swap plan's sign-in message names Settings → Downloads → Song Quality, the section's real
name. Tests: `test_swap.py`.

2026-12-07, evening. **Bear Media starts in the menu bar at login from a file of its own** (the
owner: "we can start the bear media menu at login thats fine, not the whole app"). The fix of 4
December wasn't enough: built and opened on the owner's Mac today, the app took its agent out of
the login items and added it again, and macOS still killed the agent's copy as it was added
("Launch Constraint Violation") and refused it when started by hand. (Correction, 8 December:
after the Mac restarted it did run at login, exit 0, so macOS takes the new build only from the
next login, with a crash report at every rebuild till then. A plain file needs neither.)
- **The login file** (`MenuBarSync.loginFile`, `LoginStart`): while Settings → Sync's two
  switches are on and the library is shared, the app keeps a plain launchd file in the owner's
  `~/Library/LaunchAgents`, naming its own program by its full path with `--menu-bar-at-login`;
  macOS holds it to nothing else, so a rebuilt app starts as the last one did. Tried before it
  was built: the build that macOS had refused ran from such a file and stopped as it should,
  with the window open. It's written only by the owner's own start, only when it's missing or
  names another place (the app moved), never from a place macOS made up for an app that wasn't
  moved out of its download (App Translocation), and deleted when the switches go off. Never
  asked of launchd to let go: that would stop the copy started at login.
- **The old agent goes**: the owner's next start takes it out of the login items (it stays in
  the app for that alone, never added again), and forgets which build added it.
- System Settings' switch for it is read by `SMAppService.statusForLegacyPlist`, still away from
  the main thread; the uninstaller's `--forget-login-start` deletes the file too, and the
  uninstaller puts it in the Trash if the app couldn't.
- Deviation: `CLAUDE.md` said the app keeps an agent in the login items through `SMAppService`,
  and that the browser window's file is the one file the app writes outside its settings; both
  now say so of the login file.

Tests: Kit `MenuBarSyncTests` (the file's contents, when it's written, left or deleted, a
translocated program, the old agent taken out by the owner's start only).

2026-12-07, night. **The 256 swap, gone over by five reviewers** (the owner: "use several
agents to go over what was just added ... there are always bugs"). What they found, and what
changed:
- **A sign-in problem no longer stops the queue.** It held every job behind it (Edit Details,
  Delete, downloads) behind a pause nothing in the app could lift. Now only the swap's jobs wait
  (`queue.SIGN_IN_KINDS`; `queue.status`'s `sign_in_problem`, `queue.tally`'s `held`, a run's
  `held`), the rest goes on, and a check that finds Premium (`account.connect`) lets them go on
  at once. Settings → Song Quality shows why the swap waits, beside Check Again.
- **A new song at 256 never waits on the sign-in**: one that can't be read just then means the
  song comes at 128 as it always did, and the log says why.
- **Premium is told by what's offered**: yt-dlp's own reading looks for YouTube Premium's logo,
  which YouTube Music Premium alone hasn't, so it's only ever taken as a yes. The check looks at
  up to three songs, downloads first, passing over one that can't be had; a check of the saved
  browser that finds no Premium is kept (`premium` false), and new songs come at 128 until one
  finds it. Five songs in a row not offered at 256 hold the swap (`SWAP_MISSES_TO_HOLD`) instead
  of the whole library going to review.
- **A crash part way can't duplicate or lose a song**: an MP3's new M4A goes in before the MP3 is
  set aside, and a job that runs again after its new file is in finishes what was left,
  downloading nothing (`_swapped_in`). A name another file has (`X.m4a` beside `X.mp3`), or a
  song whose track changed since the plan, stays as it is (`file_changed`).
- **What the song keeps**: its date added (Recently Added and the phone player's order didn't
  survive the swap), and a cover whatever an MP3's label said its type was (one that isn't a
  JPEG or PNG is left for the album's `cover.jpg`).
- **Timed lyrics**: an old file of another length gets the track's own timed lyrics, looked up
  as a download's are, rather than the old ones moved on the guess that they fit the old file;
  moving is left for when there are none, or the owner set them in Edit Details. A line with two
  times moves both; an `.lrc` that isn't UTF-8 isn't touched.
- **The converter check is the scan's** (`scan.youtube_converted`, by which the scan and tidy
  rank a rip's quality), not a second one of its own: run read-only over the 39 again, it keeps the
  same 37. `tags.converter_mark` is gone.
- **Planning and applying**: the plan is made off the app's main line (it reads every
  download's tags); it leaves out songs a swap still going will do (`in_queue`), and Swap is
  off while one goes; it's applied even if a song's bytes changed while the owner read it (a
  lyrics job of the re-check under way), each job checking its song by its id
  (`pipeline.IDENTITY_CHECKED`). The swap's progress is counted in SQL, and the app reads the
  library again as songs are swapped (`library.changed`, at most every 30 s), not hours later.
- **Smaller**: a sign-in that couldn't be read spends nothing of the daily limit; YouTube's
  "rate-limited ... try again later" pauses downloads as a refusal does; the owner's home folder
  is never in a sign-in error ("~"); a rip no scan has is linked to its swapped copy, and undo
  unlinks it; the Keychain's Always Allow is named when a Chromium browser reads as signed out;
  the engine's sign-in sentences are put in the app's words (`Wording.premium`); counts in the
  swap's words have their thousands marked, one song is "It", the disk it needs is said as
  more; Forget asks first while a swap is waiting; the section's modifiers are its first row's.
- Not changed, and why: a crash in the moment between an M4A at 128 going to `_Replaced/` and
  its new file going in can still leave the song there if the try after it fails (fileops has
  no way for a job to put a file back; undo does). The Keychain question, if never answered,
  holds the download that asked (yt-dlp waits on it).

Tests: `test_swap.py` (the hold and the queue going on, misses in a row, a run finished after a
stop, names taken, a changed track, date added and cover, lyrics looked up or moved, the
check's three songs, the plan made aside); Kit `SongQualityTests`.

2026-12-08. **The 256 swap keeps the owner's iTunes rips** (the owner: "sure keep the 22 itunes
256 KBPS songs"). 25 of the owner's own M4A files in the swap are AAC at 256-271 kbps, encoded
by iTunes; 22 of them have sound up to 19 kHz or more, so they're as good as what Premium gives,
and downloading them again gained nothing. A job now keeps an AAC file of 256 kbps or more
(`SWAP_KEEP_AAC_FROM_KBPS`, 250) whose sound reaches 19 kHz (`SWAP_KEEP_AAC_REACHES_KHZ`) and
that no converter site made, as it keeps a real 320 kbps MP3. Run read-only over the owner's 344
M4A copies in the swap, it keeps those 22 and no other; the three that stop at 15-18 kHz are
still swapped. The plan's `to_check` now counts the owner's own M4A files too, since those are
measured first as well. The app's words before a swap say so.

Tests: `test_swap.py` (what's better than 256, a converter's AAC, what the plan counts as
checked first); Kit `SongQualityTests`.

2026-12-09. **Bear Media makes its window if macOS didn't** (the owner: "Yes, fix it", of the
app opening with only the bear in the menu bar). Opened after the rebuild of 8 December, the app
had no window: SwiftUI hadn't made it, so nothing of the app started (no engine, no library, no
login file) until it was opened a second time. Why isn't known: a test app made the same way made
its window after every kind of quit tried (its window put away, closed, its Dock icon gone,
killed), and macOS keeps no saved window state on the owner's Mac.
- Three seconds after the owner's own start (never at login, never in the unseen copy), the app
  looks for its main window, and if it isn't showing, isn't put away in the menu bar and the app
  isn't hidden, it makes it by the Window menu's own item for it (else brings the window
  forward, else asks itself to reopen), and says so in the system log (`launch`).
  `MenuBarSync.mainWindowMissing`, `AppDelegate.makeMainWindowIfMissing`.

Tests: Kit `MenuBarSyncTests` (when the window is made by hand).

2026-12-09, later. **The loading screen goes sooner** (the owner: "is there any way to improve
the opening time of the app, it normally take quite a while"). The engine log of the last
fortnight's openings: the engine itself starts in under a second, but from the library being
opened to sharing being switched on took 13-23 s on an ordinary day and 47 s to 3 min 20 s
while the disk was busy (after the Mac restarted, during the 256 swap's scan), and the loading
screen waited for that and more.
- **It waits only for what the first page shows**: the songs listed and sorted, and what paired
  devices sent while the app was shut (Home's Continue Watching). Downloads, accounts, sharing,
  a phone's shared songs and every profile's watching given to the engine are done behind the
  first page, as they always were after a switch of profile. CLAUDE.md's rule is unchanged: the
  film plays through, three seconds at least, and the library is read under it.
- **Each opening says where its time went**, in the system log (category `opening`): the moment
  of each step since the app started, the same marks `MUSICORG_BENCH` writes. And the engine
  logs any request that takes a second or more, by its method's name alone (`rpc:
  library.tracks took 7.9 s`; `SLOW_CALL_LOG_S`), never what it was asked.
- **Measured, not yet changed:** `library.tracks` looks at every song's file, its `.lrc` and its
  folder's cover on the disk (2,016 songs in 1,378 folders, about 5,400 looks); read-only on the
  owner's library that took 7.9 s with the disk's cache cold and 0.1 s warm. The disk is a
  spinning one with APFS, which is slow at this. Whether it's worth changing waits on the
  owner's next openings' own figures.

Tests: engine `test_rpc.py` (a slow request logged by its name, a quick one not).

2026-12-11. **The owner's black look, Black and Gold, and its white version** (the owner:
"I think i would like Bear media on ALL apps, to be in this style, black, solid square bars, it
also has a white version in settings", with two pictures of their photo app's look; the Mac
first). Two more choices in Settings → General → App Layout, beside Apple Native Build and the
Warm Look: **Black and Gold** and **White and Gold** (`AppLook.blackGold`, `.whiteGold`). Its
values are copied from that app, not shared with it (`GoldPalette` in the Kit).
- **What it is:** a near-black window (white in White and Gold), the sidebar the page's own
  colour, the player bar and panels a shade apart. **Every button with no style of its own is a
  card** (`GoldCard`): black (white), almost square corners, a hairline of gold round it, its
  words small capitals in New York, spaced out; a page's main button (Play) has a gold edge,
  gold words and a soft glow, and a button that takes something away a red edge. **The chosen
  row is a solid gold bar**, in the sidebar and in the song lists, whether the window is in
  front or not: macOS's own highlight is turned off there and the bar drawn under the row
  (`chosenRow`, `SidebarHighlightOff`, `LinedRow.drawSelection`); and in Settings' list of
  groups. (`listRowBackground` draws nothing in a sidebar on macOS 15: tried.) Headings, and the sidebar's
  rows, in New York (built into every Mac, nothing bundled). What macOS colours (a ticked box, a
  slider) is gold, and its own highlight is yellow, the nearest of its colours to gold.
- **Not yet: no grey words**, as the owner's photo app has it ("a lot of lettering that is grey,
  please turn these letters white so it's easier to read"). Here the quieter words are the
  look's own let through less, as in the Warm Look: SwiftUI makes `.secondary` from the first
  colour whatever second one is given (measured), so it would be a change at each of the
  three hundred places that use it.
- **Deviation from the owner's picture:** in White and Gold their picture has black words on
  the chosen row's dark gold bar, which reads poorly (2.4 to 1); here they're white there (7.5
  to 1). A test checks every surface and the bar.
- **The title bar is see-through in every look but the native one**, so what was done for the
  Warm Look's (lists stopping below it, macOS's plain title bar while a film or picture has the
  whole screen) is done for the black look too (`AppLook.seeThroughTitleBar`). Not checked on
  the real screen in full screen yet.
- Nothing is re-laid out, and the native and Warm looks are as they were. Not yet: the other
  Bear Media apps (one at a time, at the owner's word), and switches of two or three choices
  drawn as a row of cards in place of macOS's segmented control, as the photo app has them.

Tests: Kit `testTheBlackLooksWordsCanBeReadOnEverySurface`, and the looks' names and versions in
`testTheLookIsReadBackAndIsTheComputersOwn`.

2026-12-11, later. **Black and White, and White and Black: gold only for what's chosen** (the
owner, on the look above: "it should be blck nd white, nd white nd blck, goldish color for
selected items"). The two looks are now **Black and White** and **White and Black**
(`AppLook.blackWhite`, `.whiteBlack`; `MonoPalette`, `MonoCard`), and nothing but what's chosen
is gold.
- **A button** is a black card with a white edge (a white card with a black edge in White and
  Black), its words the edge's colour. A page's main button (Play) has the whole edge and a soft
  glow of it (`MonoCard(.main)`), no longer gold. A card that's on or chosen is gold
  (`MonoCard(.chosen)`), and one that takes something away keeps its red edge.
- **Gold is for what's chosen:** the chosen row's bar (the sidebar, the song lists, Settings'
  groups), the chosen segment of a segmented switch (macOS draws it grey: `goldSegments()`, on
  the nine there are), a ticked box, a switch that's on, the chosen radio button (the window's
  tint). A list's lines are the words' colour, faint.
- **Sliders and progress bars aren't chosen things:** they're the words' colour (`levelTint()`,
  on the five sliders and every progress bar that shows how far along it is).
- Nothing else changed: the cards' shape, the small capitals, the serif headings, the layout.

2026-12-11. **The app no longer opens on an empty page when it starts quickly.** Found while
taking pictures of the looks above: on a quick start (the engine and the disk warm) the window
showed the sidebar and nothing beside it, about one start in three, in every look, and stayed
so until another page was chosen. SwiftUI made a new room for the pages, gave it the first page,
updated the old room once more (which took the page back), took the old room apart with the page
in it, and never updated the new room again: the page went to the window where pages wait
unseen (`PageHost`). A room taken apart now gives the page it's showing to the newest room still
there that was told to show it (`PageStore.rooms`). Checked with twelve quick starts of the
unseen copy: none empty, and the race happened in four of them. The owner's own starts are slow
(the library is read from a busy spinning disk), so it would have been rare for them.

2026-12-12. **Remove From Continue Watching, and Remove From New Episodes, and they travel with
the sync** (the owner, after a series sampled for forty-six seconds stayed in an account's New
Episodes on the iPad with no way to clear it: "maybe we just add an option on holding down, to
remove from the list, targeting continue watching, new episodes"; asked whether a removal should
reach their other devices: "Yes, sync it").
- **Home's cards:** a right-click on a card in Continue Watching Movies or Series gives Remove From
  Continue Watching, in place of Remove From This Row there (which forgot the history entry, and
  the next sync brought it back); a card in New Episodes gives Remove From New Episodes. Recently
  Watched keeps Remove From This Row.
- **Each ends by itself** (`RowRemovals` in the Kit): a title is back in Continue Watching once
  it's played after its removal, here or on a device; a series is back in New Episodes once an
  episode of it comes out on a later day than its removal (the day in UTC, as the plugins date
  episodes, by `SeriesProgress.newSince`). A removal changes nothing else: not the Watchlist,
  what's watched, where a film got to, a thumbs down, or a series' "+N" on its other cards.
- **A profile's own**, put away with the rest when the profile is switched, in an export's records
  (`SettingsCarrier.records`), written off the main thread (`Records`), never in the Finder kept
  apart (it has no Home).
- **The sync:** a fifth list in a profile's watching, `hidden`: `{ "id", "list":
  "continueWatching" | "newEpisodes", "at" }`, one line a title and a row, the later `at` kept,
  never deleted by either side (`sharing.check_watching`, `WatchSync.mergeHidden`; ENGINE_API
  section 3). The engine keeps 10,000 at most (`MOST_HIDDEN`, twice a Watchlist's), cutting to the
  newest rather than refusing a sending. A watching kept, or a device, from before has none. The
  privacy policy says so (dated 12 December 2026, the terms too).
- **The unseen copy:** `seed=12x12+6~3` gives three of the made-up series a new episode, and
  `rowremove=movies:1`, `series:1` or `new:1` takes a card out of its row as its menu does.

Tests: engine `test_removals_from_homes_rows_travel_with_the_watching`; Kit `RowRemovalsTests`.

2026-12-17. **A double click on a film goes into full screen, and out of it again** (the owner:
"id like double click to open and close a full screen"). The film player has had a double click
for full screen since it was built, and it worked in October, but from 2026-11-09 it was never
heard: "Are you still watching?" added a click of SwiftUI's own to the whole player, to hear that
the owner was there, and SwiftUI gave every click to it, so the player's double click never
completed. Found in the unseen copy before the fix: a film open, a double click in its middle, and
no request for full screen.
- **The fix:** the player's double click is its only click of SwiftUI's own again. That the owner
  is there is heard by the model's own watch on the mouse (`installSpaceBar`), at the press, for
  any press in the film's window while a film is open. With the two clicks nested the other way
  round, SwiftUI held a single click back until the next one came.
- **The film's window, not whichever is in front**: the double click and the Full Screen button
  ask `AppModel.toggleFilmFullScreen`, which puts the film's own window into full screen or takes it
  out. In the unseen copy it only writes that it was asked: it never takes the screen.
- **Unchanged:** a double click on a control (the skip buttons, the bars) is the control's, as
  before; Esc and a double click still bring a song's video or the visualizer back from the whole
  screen, and a double click on either still gives it the screen (nothing around those had
  changed since they last worked).
- **The unseen copy:** `double=<x>x<y>` is a double click there, as one by hand arrives, and a
  press in the film's window writes "the owner is here". With a test film open: a double click in
  the middle and one higher up each asked for full screen; one beside the volume didn't; the pause
  button and single clicks were each heard as the owner there, and the pause button still paused.
- **Not seen:** the real thing on the owner's screen (the unseen copy never takes the screen).

2026-12-17, later. **A film no longer waits minutes behind the sync** (the owner: "on the latest
opening of bear media, i get a black screen, no video", then "now its showing, but its been 2
minutes+"). The film was a torrent's, and the engine's log said why it was black: while a film
plays the app gives the engine the profile's watching every ten seconds (where it got to), and
each `watching.set` reads and writes watching.json (1.1 MB for the owner) on the spinning disk.
With the disk busy (another project's builds), each took from 10 to 68 seconds; every ten-second
tick started another, they piled up, and the engine answers requests in turn, so the film's own
waited behind all of them. Slow ones (a second or more) went from 5 on 15 December to 29 on the
16th and 218 on the 17th.
- **The app gives one at a time** (`AppModel.giveWatching`): asked while one is under way, it's
  given once that one ends, however many ask meanwhile, and each ask returns once its own has
  been given.
- **The engine answers the watching on a lane of its own** (`rpc.WATCHING_LANE`: `watching.set`,
  `watching.sent`, `watching.done`), in the order they came, on one thread of its own, never on
  the main line: the app's other requests, a film's among them, never wait behind them.
- **The watching sent before the engine stops is written first** (`rpc.Server._drain_watching`,
  for up to 10 s), as the main line's requests always were: on its own lane, a `watching.set`
  still waiting there would have been refused once the engine began to stop (a reviewer's find; nothing was
  lost, since the app gives every profile's watching again as it opens).
- **Not changed:** what's given, how often, and what a device is given. Each `watching.set`
  still rewrites the whole file, about a second when the disk is quiet; making that cheaper is
  apart from this.

Tests: engine `test_the_watching_has_a_lane_of_its_own` (a watching.set held for as long as it
takes doesn't hold up another request, and the watching's own are answered in order).
`test_the_watching_sent_before_the_engine_stops_is_written_first`.

2026-12-17, later still. **A film from a torrent no longer stops dead part way** (the owner: "all
the film is there, but it stalled for over a minute", then "its completly stuck, even if i
backtrack, and press play, or tryh to fastforward the show"). The episode (the sixth of a season
in one torrent) arrived while it played, from 21:52:53 to 22:00:02 by its file's own dates, and
stopped at 9:00, which is exactly the first byte of one of the torrent's 16 MB pieces (piece 227,
150.12 MB into the file). Why:
- **The engine gave a piece up after 30 seconds.** libtorrent's disk work is at macOS's lowest
  priority, and with the spinning disk at its limit (builds) it didn't hand over a piece it had
  within the 30 s the engine gave it, five times: 21:54:21, :54:51, :55:22, :55:56 and :56:33.
  Each time the engine cut the player's answer short.
- **The player takes the fifth answer cut short for the film's end.** FFmpeg, inside the film
  player, asks again after 0, 1, 3 and 7 seconds (the five waits above are 30 s plus exactly
  those apart), then decides the film ends there. From then on the player holds what it has read
  as the whole film and asks for nothing more: not when the rest has arrived, not at a jump either
  way (each is made inside what it holds), not when Play is pressed. It played on for the nine
  minutes it held, and stopped. The engine was never asked for that episode again, so it never
  even noticed it had all arrived.
- **Proved** in the unseen copy, with the app's own player and a scratch film whose address gave
  nothing at one place for a minute: five answers cut short, "EOF reached", the film stopped at
  that place for good, and jumps forward and back changed nothing, all as the owner saw.

What changed:
- **The engine waits for a piece that's only slow** (`torrents._Joined._piece`): it asks
  libtorrent again every 30 s (`READ_WAIT_S`), while the player still wants it, until 150 s after
  the player's question came (`HANDOVER_MOST_S`, waiting for the piece to arrive included, so the
  answer is never quiet past the player's own 180 s), and gives up at once on a question the
  player has left for a newer one (`_note_reader`, so this is known of a film that has all arrived
  too). Only the question that asked libtorrent asks again, so the busy disk isn't asked once for
  each question waiting. If the film has all arrived meanwhile, the piece is read from its file,
  as such a film's are. A film still arriving is still never read from its file (CLAUDE.md).
- **The app opens a film again where it stopped** (`FilmPlayer.reopen`): a film from a web
  address (a torrent's, a plugin's) that the player takes for ended far from its real end is
  opened again at that place, with the sound and subtitles it had, playing or paused as the owner
  left it; once every ten seconds at most, and three times at most at the same place (a film
  whose file overstates its length ends there each time, and is then left on its last picture, as
  before). One that can't be opened again says "This film couldn't be opened", where it would
  have stayed black with nothing said. Seen in the unseen copy with the same scratch film, three
  ways: its stretch back after a minute ("taken for ended at 22 s of 360: opened again there",
  and it played on past 89 s); its address gone ("This film couldn't be opened"); and its stretch
  never back (opened again three times, then left on its last picture). Whether it plays or
  waits paused is given with the film as it's opened again: set before, the player met the same
  end and paused itself again first. It's in macOS's log (category `film`) whenever it happens.
- **Not changed:** libtorrent's disk work is still at macOS's lowest priority (`low_prio_disk`),
  which is the owner's call (offered on 18 November); and a piece that hasn't arrived is still
  waited for up to two minutes before the answer is cut short, as before.
- **Checked with the owner's own episode** (a copy of the film cache, offline): its first and
  last pieces, which it shares with the episodes either side and which hold the MP4's index, came
  through libtorrent, and the stretch round 9:00 from its file, unchanged.

Tests: engine `test_a_piece_slow_to_be_handed_over_is_asked_for_again`,
`test_a_piece_never_handed_over_is_given_up_in_the_end`,
`test_waiting_for_a_piece_to_arrive_counts_towards_the_wait`,
`test_only_the_question_that_asked_asks_again`,
`test_a_question_the_player_has_left_isnt_waited_on`,
`test_a_film_that_arrives_while_a_piece_is_awaited_is_read_from_its_file`.

2026-12-20. **A film opens where it was left last, here or on a paired device** (the owner: "Fix
the sync", after the iPad died part way through an episode on 14 December and the tablet that
took over wasn't where they were up to; the same was checked here, since a hand-over to this Mac
could go the same way).
- **The later place wins** (`FilmPositions.start`). A film opened by a way to play it had been
  opened by before always started where it was left that way on this Mac, however much later it
  was watched on a paired device, or here another way. Now it starts at whichever was left later:
  that way's own place, or the history's for the same film or episode (`WatchHistory.Entry.place`:
  only part way through; one only started, with no place or length yet, is never a place). The
  history's time is read as the film is played, before being watched now changes it
  (`AppModel.placeBefore`). Starting from the beginning (the next episode started by itself) and
  the rules for near the start and the end are as they were. Every place this Mac keeps has had
  its time since it was first kept (2026-10-08), so none counts as older for having none.
- **A start alone doesn't wipe a place** (`WatchHistory.merge`): a paired device's newer entry
  with no place or length yet (an episode started there, the device dying before it said where it
  got to) keeps the place here when it's the same episode, as one started on this Mac always has
  (`watched`); its time is the device's. Before, it replaced the place, and the film's card left
  Continue Watching.
- **Not changed: how often this Mac gives where a film has got to.** While one plays, its place is
  noted every 10 s and the profile's watching is given to the engine for paired devices whenever
  it has changed (`giveWatching`, one at a time since 2026-12-17), so a device taking over is at
  most about ten seconds behind; it was never only at the film's close.
- The unseen copy can play a film as Home's Continue Watching does, with the history's place set
  (`MUSICORG_BENCH`'s `playwatched=<seconds>@<minutes ago>`).

Tests: Kit `testAFilmOpensWhereItWasLeftLatest`, `testOnlyAnEntryLeftPartWayIsAPlace`,
`testAnEntryOnlyStartedElsewhereKeepsThePlaceHere`.

2026-12-20, later. **The engine test that failed one run in four passes every time** (the main
chat, at the owner's word: "fix everything you can"). `test_a_programs_torrent_being_downloaded_
is_left_with_why` read the torrent as left the moment its status said `refused`, but a refused
torrent is taken out of the films being played (so its status says `refused`) and only then told
to libtorrent to leave, by whichever thread found it out (`Player._refuse`); asked in between,
nothing had been removed yet. Nothing in the app waits on that order. The test now waits for the
removal too (`removed_soon`), as does `test_a_programs_torrent_is_left_and_the_app_is_told_why`,
which could meet the same moment more rarely. 30 runs of both in a row passed; before, 2 of 12
and 1 of 8 failed.

2026-12-20, later. **Bear Media's window comes when SwiftUI doesn't make it, by SwiftUI's own
way** (the main chat, at the owner's word: "fix everything you can"; the app opening with only
the bear in the menu bar, 8 December). The net of 9 December, which makes the window three
seconds after the owner's own start if it's missing, began with the Window menu's item for it,
then asked the app to open again. Tried on a test app whose window SwiftUI was told not to make
at launch (`defaultLaunchBehavior(.suppressed)`), neither worked: the Window menu has no item for
a window that was never made, and the reopen message (macOS's, or LaunchServices') made nothing.
- **SwiftUI's `openWindow` comes first now** (`MainWindowNet.make`). It's kept as the app starts
  by the Settings… menu item (`SettingsCommand`, a view of its own for this) and the bear's menu,
  whose views SwiftUI reads then to build the menus. On the test app it made the window every
  time; in the unseen copy, the main window closed for good and opened again by it showed
  (`MUSICORG_BENCH`'s new last step `windownet`). The menu item and the reopen message stay
  after it, for a start where it wasn't kept.
- Why SwiftUI sometimes doesn't make the window is still not known: the test app made its window
  after the 8 December sequence too (started at login with its window put away, quit, opened
  again), as it did after every kind of quit tried on 9 December. The net has never had to work
  since it was added (the system log's `launch` lines).
- The unseen copy's window is see-through from the moment it's made (`MainWindowHook`), so a
  window made again there is never seen.

2026-12-20, later. **A film from a torrent starts sooner when the first tracker its way names is
dead** (the main chat, at the owner's word: "fix everything you can"; on another app the owner
saw a jump to the middle of a torrent film play within seconds where ours waited). Two leads
from the notes of 12 November and 1 December, each measured on Blender's open film Sintel in a
scratch cache, run in turns with libtorrent's own setting:
- **Adopted: every tracker a way names is asked at once** (libtorrent's `announce_to_all_trackers`
  and `announce_to_all_tiers`). A magnet's trackers are each a tier of their own, and libtorrent's
  own way asked only the first until it failed. With a first tracker nobody answers at, the
  film's details came in a median of 1.8 s against 5.3 s, and its first part in 3.3 s against
  6.4 s (five runs each; with the DHT off, details in 1.7 s against 12 s). The engine's stop
  took no longer (about 1.3 s). Read through at film pace afterwards, all 494 parts matched the
  finished film. Only the trackers the way named are asked; a way with none (the DHT alone) is
  as it was.
- **Not adopted: a shorter request queue at each sharer** (libtorrent's `request_queue_time`, 3 s
  of requests). At 1 s, jumps at film pace (1.5 MB/s) came in 2.0 to 6.1 s against 4.4 to 9.5 s
  (medians about 3.6 s and 7 s), and a download at full speed was no slower; but the first part
  of a film became erratic: at 1 s or 2 s, four of fifteen starts waited 12, 24, 29 and 49 s for
  it, against 6.1 to 9.6 s in all fifteen at 3 s. A start that sometimes takes half a minute is
  worse than jumps a few seconds quicker.
- Seen in passing, not changed: at full speed, the first part of the film sometimes came only
  once nearly all of it had arrived (3 of 19 starts, with either setting).

Tests: `test_every_tracker_a_way_names_is_asked_at_once`.

2026-12-21. **A film from a torrent no longer waits for all of itself to arrive before it
starts** (the main chat, at the owner's word: "fix everything you can"). Found while measuring
the request queue and the disk's priority on Blender's open film Sintel: now and then the
film's first part came only once nearly all of the film had arrived (at film pace, 1.5 MB/s,
the start waited 50 to 93 s; 3 of 30 starts), with either setting. The film's first piece had
every block here but one, and that one was asked of a seed sending 0 to 4 kB/s. libtorrent
asks for a film's first blocks before it knows which sharers are quick, one block to a sharer,
and it never asked anyone else for that block, since every quick sharer's queue was full. The
engine's own nudge every two seconds (`_again`) only set the piece's deadline again, which
doesn't take back a request already sent.
- **Now, a piece the player has waited 3 s for** (`STUCK_S`) **has the sharers its missing
  blocks were asked of let go, if they're sending under 16 kB/s** (`_Joined._free_stuck`). Only
  while at least three other sharers that have the piece are sending faster (a film shared by a
  slow few still waits on them), never a sharer on the home network or this computer, and each
  for ten minutes (`LET_GO_FOR_S`). Python's libtorrent can't drop one sharer, so it's done with
  libtorrent's IP filter (`Player._let_go_of`), which disconnects them at once; their blocks are
  asked of others. The addresses are never logged, only how many.
- Measured at film pace, the first part came in 3.5 to 12.7 s in all of 30 starts with it
  (median about 8 s, as before), against 3 of 30 that waited 50 to 93 s without it. At full
  speed it waited for nearly all of the film in 2 of 25 starts with it, against 5 of 25 without
  it (but there that's 8 to 13 s). Jumps took the same time (median about 5.5 s). Three to six
  of about fifty sharers were let go in a run with three jumps, and about fifty stayed connected.
  Read through at film pace, all 494 parts matched the finished film.

Tests: `test_a_sharer_sending_almost_nothing_of_a_waited_for_piece_is_let_go`,
`test_a_read_held_up_lets_go_of_who_holds_it_up`,
`test_sharers_let_go_are_turned_away_for_a_while_then_let_back`.

2026-12-21. **libtorrent's disk work stays at macOS's lowest priority** (`low_prio_disk`, its
own setting; measured at the main chat's word, nothing changed). Sintel, run in turns with the
setting on (as it is) and off, on this Mac's spinning start-up disk kept busy by a scratch writer
(16 MB written and synced, read back, a rest of 0.3 s, over and over):
- Starts at film pace (21 each): the same, 3.8 to 17 s either way, apart from the starts that
  waited for a sharer sending almost nothing (fixed above), which came with either setting.
- Jumps at film pace (15 each): no quicker off (median about 5.4 s on, 7 s off).
- Leaving a film part way until what's here was noted (4 each): 1.2 to 3.3 s on, 1.9 to 2.7 s
  off; played again, it was all there at once either way.
- What else on the disk felt it, while all of Sintel arrived at full speed (three times each):
  random reads of 64 KB from a file not in memory took a median of 8.7 to 9.5 ms with nothing
  else running, 8.8 to 9.1 ms on, 8.9 to 9.3 ms off; a song's 6 MB saved and synced took at
  most 0.04 to 0.13 s, 0.03 to 0.2 s, 0.04 to 0.13 s. The download took 8.1 to 8.6 s on, 7.5 to
  11.1 s off.

Films gained nothing clear and nothing else suffered, so it's left as it is.

2026-12-21, later. **A slow sharer is let go only when others that have the piece are quick**
(found by a review of the change above). Whether a sharer is a seed was read from libtorrent's
`peer_info.seed`, which is the flag's number (1024) and the same for every sharer, so every quick
sharer counted as having the piece. A thin torrent's only seed, slow, could have been turned
away for ten minutes while three quick sharers that hadn't the piece yet were counted in its
place. Now it's read from the sharer's flags, as `who_has` does (`_has_piece`). Also, a sharer
libtorrent's filter couldn't be told of isn't counted as turned away, and a new libtorrent
session starts with nobody turned away.

Tests: `test_a_sharer_sending_almost_nothing_of_a_waited_for_piece_is_let_go` (the quick sharers
without the piece), `test_sharers_let_go_are_turned_away_for_a_while_then_let_back` (a filter
turned down).

2026-12-21. **The window net looks again after SwiftUI's `openWindow`** (found by a review of
the change of 20 December). `openWindow` is always kept before the net's look three seconds
in, so its other ways (the window brought forward, the Window menu, the reopen message that
brought the window back on 8 December) were never reached, even if `openWindow` made nothing.
Now, a second after `openWindow`, if no window shows, they're tried (`MainWindowNet.make`'s
`withoutOpenWindow`). Checked in the unseen copy: the bench step `windownet` now closes the
window again and makes it without `openWindow` ("without openWindow, 0 showing after closing,
1 after the net (shown)").

2026-12-21, later. **Taking things off travels with the sync, and New Episodes follow the
Watchlist** (the owner, 2026-12-20: "yes, taking things off watchlist affect other devices, that
rule so that nothing important was lost in music"; asked whether Mark as Not Watched and taking a
thumbs down off should too: "Yes, all three"; and of New Episodes: "new epiodes if followed in
general, watched or unwatched", following being on the Watchlist). The same rule, by the same
names, as the paired video apps.

- **The engine** keeps a new list in a watching, `takenOff` (`{ "id", "list", "at" }`, `list`
  "watchlist", "watched" or "thumbsDown"), one line an id and a list, the later kept, cut to the
  newest 20,000 (`MOST_TAKEN_OFF`) and never refused; and a Watchlist title's and a thumbs down's
  optional `at` (of two for one title, the later). A line or an `at` that isn't a time is left
  out (the title is kept). It reckons with none of it: the app does. docs/ENGINE_API.md,
  section 3.
- **The app's records** (`Watchlist`, `Finished`, `ThumbsDown`) keep when each title was put on
  (`added`), when each was taken off (`takenOffAt`, `Finished.unmarkedAt`), and for a Watchlist
  title with no time of its own, when this Mac first saw it there (`firstSeen`, kept here only:
  never sent, never weighed against a take-off). What was taken off before has no time: it stays
  on this Mac, isn't sent, and still keeps that title from being put back here, as before.
- **The newer word wins, both ways** (`TakenOff`, `WatchSync.merge`, `mergeThumbsDown`): another
  side's take-off takes a title off here when it's later than it was put on here (one with no
  time is older); another side's title isn't taken when it was taken off here later; a tie goes
  to the title; a take-off taken is kept, so it goes on to the other devices; putting something
  back gives it a new time and forgets the take-off. A series' card's Mark as Not Watched is a
  line for each episode. A thumbs down sent for a title hearted here still isn't taken.
- **Deviation from the iPad's version, told to its chat:** a film or episode watched on both
  sides keeps the later of the two times (the spec's "keep the later"), so a take-off passed on
  between two watchings, met here after the second, doesn't unmark it. The iPad kept the earlier.
- **New Episodes only for a series on the Watchlist** (`SeriesProgress.learned`'s rule 4: every
  series is read again once). Begun: every episode out after the last one watched, as before.
  Not begun: those out on a later UTC day than it was put on (`Watchlist.since`: when it was put
  on, else first seen). The 60 days off the Watchlist are gone (how a series sampled for 46
  seconds came into New Episodes). A series taken off the Watchlist, here or by a sync, loses its
  new episodes at once (`SeriesProgress.onlyFollowing`); one put on or off by a sync has them
  worked out again. **The Watchlist page's NEW EPISODE is its own rule** (`hasNewEpisode`: caught
  up, on the list or not) and is unchanged.
- **Records**: `watchlistAdded`, `watchlistTakenOffAt`, `watchlistFirstSeen`,
  `finishedUnmarkedAt`, `mediaThumbsDownAdded`, `mediaThumbsDownTakenOffAt`, a profile's own,
  put away with it and in an export's records.
- **The privacy policy and the terms** (`Legal`, docs/PRIVACY.md, docs/TERMS.md) say that what's
  taken off is sent with when and taken off on the others; dated 21 December 2026.

- **Found by a review before it was committed, and fixed:** a click while a device's watching
  was being added up off the main thread (a title taken off, a film marked) was lost under it,
  and its take-off never sent: it's added up again with what's here now when anything changed
  meanwhile (the comment that nothing could change was wrong since 2026-11-14). Series read in
  the background are put with what's here now (`SeriesProgress.take`, the iPad's, after it took
  the same review): only the series read change, another series changed meanwhile keeps its
  change, and one read whose footing changed meanwhile (on or off the Watchlist, an episode
  marked) is worked out again, instead of everything being put back as it was when the reading
  began. A settings
  import follows the Watchlist (`followWatchlist`). An import from Stremio never puts back a
  title taken off here. Times are weighed to the second, as the sync sends them (`TakenOff.second`):
  a fraction kept here made the same moment win on one side and lose on the other. A series put
  back on the Watchlist whose episodes weren't read since the app opened is read at once, so its
  "+N" comes back then and not up to six hours later.
- **Left as they are, with the video apps:** a film played through again where it's already
  watched keeps its first time (a take-off timed between the two, met after the second, still
  unmarks it: rare, and moving the time on every report would change the records every few
  seconds); and a device whose clock is ahead wins, and moves its times on, until its clock's
  error has passed (times later than now count as now, as places already did).
- **Checked in the unseen copy** (a made-up plugin, records seeded, the new bench step
  `watchlist=<id>`): taken off, a series is sent as a take-off, leaves New Episodes and stays in
  Continue Watching; put back, it's sent with its time, the take-off is gone and its "+N" is
  back at once (read from the plugin).

Tests: `test_what_was_taken_off_travels_with_the_watching`,
`test_a_watchlist_title_and_a_thumbs_down_may_say_when` (engine); `TakenOffTests` (17) and
`NewEpisodesFollowTheWatchlistTests` (7) in the Kit, and the older tests moved to the new rule.

2026-12-21, later. **A file that doesn't say its length has it read, not guessed** (CI had
failed on every push since 7 December on `test_probe[aac]`: 3.34 s for a 3 s raw AAC stream on
Windows, 3.33 on macOS). ffprobe guesses the length of a raw AAC stream (ADTS), or of an MP3
with no Xing or VBRI header, from its bitrate, and says so ("Estimating duration from
bitrate"). `tags.probe` now listens for that and reads the length from the audio's packets
instead (`_packets_length`: where the first starts to where the last ends; ffprobe demuxes,
nothing is decoded), never for a video. Made of two seconds of silence and two of noise, a raw
AAC file had been guessed at 72 s and an MP3 at a varying bitrate at 8 s; both read 4.0 now.
**An MP3 at a steady bitrate keeps its guess**, which is right for it: the frames found at a
quarter, a half and three quarters of the way through the file, by its bytes (8 KB each, read
and parsed by the engine), are all at the bitrate the guess was made from (`_steady_bitrate`,
`_layer3_bitrates`). Not by time: ffprobe finds a time in such a file by the guess, so for one
that starts quietly the middle was past the end, and a first try at it took one such file in
six for steady. Of 120 of the owner's MP3s taken at random, 37 have no header and all 37 are
steady, guessed within a quarter of a second, so nothing changes for them (one has a cover
picture a quarter of the file's size at the front, whose window is skipped). Reading their
packets would have cost 0.13 s each (0.5 at most) on the spinning disk, a whole index rebuild
about a minute more; a probe of one of them is now 60 ms.

Tests: `test_a_length_ffprobe_would_guess_is_read_from_the_packets` (a raw AAC stream, a varying
MP3 without a header), `test_a_steady_mp3s_guessed_length_is_kept_without_reading_it_all`.

2026-12-21, later. **CI's Intel Mac gets its tools as release builds, nothing built.** Homebrew
had stopped offering Intel bottles for ffmpeg's dependencies and built them from source, so
the macos-15-intel engine job ran out of its hour installing (it had taken about ten minutes on
8 December). It now downloads pinned builds and checks each one's SHA-256: evermeet.cx's
ffmpeg and ffprobe 9.0.2 (signed, with no published checksum: pinned from the zips, whose
programs are byte for byte the iMac's own), Chromaprint's fpcalc 1.6.1 and deno 2.9.7 (as
their releases publish them), the same four as on the iMac. The Apple Silicon job keeps
Homebrew, which still has bottles there.

2026-12-21, evening. **Playing a film asks the trackers its seeder figure came from** (the
owner: an episode "with 163? seeds, but it came back as no one is sharing right now"). The
figure beside a way to play is asked of the way's own trackers and six public ones; Play and
Download joined with only the way's own, and most ways name none,
which left finding anyone to the DHT, started from nothing at the first film. Now
both are joined with the way's own trackers, then the six (`torrents.every_tracker`), as the
video apps have always done. Measured with Sintel, a new session each time: over the DHT alone
its details came in 5.6 s once and not within 45 s twice, when the app gives up; with the
trackers in 1.2 to 1.5 s, four times of four. The privacy policy says that playing one tells
the trackers too. Tests: `test_a_film_is_given_the_public_trackers_after_its_own`,
`test_playing_asks_the_trackers_the_figure_came_from`.

2026-12-21, night. **Four more ways a film from a torrent didn't start or stopped, found by going
through each step of one** (the owner: "should we look for more ways as to why a torrent wouldnt
ply correctly?"). Each was made to happen with open films first, then again with the change.

- **It stopped for good when the engine ran out of files.** macOS gives an app opened from the
  Dock 256 open files, connections counted; libtorrent takes up to 188 for sharers and the engine
  has some forty of its own. Three open films arriving slowly had 245 open, and 257 when let.
  Past it libtorrent couldn't open a film's file, stopped the torrent with that error and never
  tried again, nothing heard it, and the app said nobody was sharing it. `serve` now allows itself
  1,024 (`rpc.FILES_OPEN`), and a film stopped over its files is started again (`Player._mend`).
  With files run out for ten seconds: before, two films of two never sent their first part; now
  both carried on.
- **A full disk was said as nobody sharing it.** It's a state of its own now, `full`, said on the
  picture and in Downloads, and the film carries on by itself once there's 256 MB. One whose file
  can't be read or written, tried three times, is `failed`, and Try Another Way is offered. The
  iPad and Android apps had both states already.
- **Play waited behind the engine's other work.** `torrent.play` and `torrent.status` were
  answered on the main line, behind `queue.status` (1 to 20 s sixty-six times since 18 December),
  `queue.downloads` (28 s that day) and `library.tracks` (43 s). A film's requests have a lane of
  their own (`FILM_LANE`), as the watching's have, answered in the order they came.
- **With the internet out, "nobody is sharing" was said.** When not one tracker answered and
  nobody was reached, the app says to check the Mac's connection (`trackers_answered`).
  A film played before, whose details are here already, says so too; and one whose sharers were
  there but sent nothing says that, where it said nobody was sharing it.
- **The log says how each film's start went**, and of one that never came, what was found of it
  (listed, connected, answered, trackers): until now a failed start left nothing to look into.
  Never the film's name or id, nor an address.

A second reading of the change found, before it was committed: a tracker's refusal in words that
aren't UTF-8 would have failed a film's status and its leaving (`_trackers`); a film stopped while
what's here was looked through is paused by libtorrent as well, so it's resumed too (from
libtorrent's code and a test with a stand-in: it couldn't be made to happen with a real film); and
a Play still waiting as the engine stops joins nothing.

Ruled out, by trying them: a film played while another downloads (its details in 1.5 s all the
same), torrents with fewer sharers (five open ones joined at once: someone answered in 1.1 s,
details within 2.1 s), and ways that don't say which file to play (none of the 60 remembered).
A paced play of Sintel matched in all 494 parts.

2026-12-21, later still. **Songs download again.** From the build of 7 December (the 256 swap) no
song could be downloaded from the app: its button turned to Try Again at once, with nothing in the
log. The swap brought the app a new number from a plan's summary, `disk_mb`, read as a whole one,
as the swap's always is; a download's is a decimal ("3.1"), so the app couldn't read the plan and
never applied it. It's read as a decimal now, with the engine's own answer for one of the songs as
the test (the swap's tests had whole numbers only), and the reason a download couldn't be started
is written in the app's log (category `download`; never which song). The other numbers the app reads
as whole ones were gone through against what the engine sends: this was the only one that wasn't.

2026-12-21, night. **Songs no longer start again by themselves, and Video belongs to the big player.**
The owner: "it keeps restarting without any prompt" (She Knows, at about 15, 35 and 150 seconds),
then "video should only play when selected when the BIG player is open".

- **Why it restarted.** Video, once pressed, stayed on for every song after it. The song's own file
  started at once, its official video was looked for meanwhile, and took over when it was ready: at
  the song's place when it's the song second for second, and from its own beginning when it isn't. She
  Knows is 4:57 and its video 5:47, so the video taking over was the song starting again; and a video
  that then failed put the song back to its beginning once more. The lyrics went grey for the same
  reason: they're timed to the song, and another cut of it was playing.
- **Now a song's video plays only while the big player is open** (the player's page, the Visualizer
  page, or the picture on the whole screen). A song started from anywhere else plays the owner's own
  copy, or the song itself when it isn't in the library, and the switch is back at Song. Closing the
  big player while a video plays carries the song on from its own file, at the same place.
- **A video of another cut never cuts in by itself** once the song is five seconds in
  (`SongVideo.takesOver`): the page says so, with Play the Video. A click on Video still starts it
  at once, from its beginning, whatever its length. A video that stops working leaves the song
  where it was, not at 0 (`placeInSong`).

**Official videos named with the artist were missed.** The app said Molly (Lil Dicky) has no official
video. The service marks it official, but it's called "Lil Dicky - Molly feat. … (Official Video)",
and the whole name was compared with "Molly". The artist's own name, before the title or after it, is
set aside now, and spaces don't count ("5 A.M." is "5AM"). Tried on the 196 songs whose answers were
kept: 144 had a video, 150 do now, each of the six gained looked at and right, none lost. A video by
somebody the song doesn't credit is still nobody's but a remixer's: "Hello - Adele" may be a cover.

**Lyrics timed to a video stay.** Karaoke's answer was kept for 30 days, a figure of mine the owner
was never told of, so a month after it was pressed each video lost its lyrics ("the lyric sync to
unmatched videos disappeared did we agree to this?" They hadn't). Kept for good now, and the ones
that had run out are back.

**Lyrics time themselves.** The owner, of Damage (Mashup): "so the song … would be able to sync if
downloaded, or when played?"

- **`heard`** (new module): words timed by what's heard in a song. The service's automatic captions
  give each word it heard and its moment; they're used as a clock and never shown. A song's known
  words are lined up with them, and each line starts where its first words are heard. At least half
  the lines have to be heard, with no more than eight in a row that weren't (four at either end,
  where nothing holds them), or nothing is given.
  Captions belong to an upload, so for a file of the owner's the two sounds are lined up first
  (Karaoke's time map), which counts as one download; an upload of the same name and length whose
  sound is another version is refused.
- **A mashup** is pieced together: the songs its maker names under the video, then songs found by
  phrases heard in it, each song's own published timed lyrics placed where it's sung, at one steady
  speed for each stretch. Six in ten of the words heard have to be accounted for. Damage: Faint, Nero
  Forte and No Love, 11 stretches, 94% accounted for, 109 lines. Checked against the voice in the
  file: of the 77 lines heard clearly, 73 were within half a second.
- **A song published only for another cut** ("shoulda known, childish gambino doesnt have lyrics": the
  owner's copy is 3:47, the published words are for 4:28) is tried the same way: its timed lines are
  placed where they're heard in the owner's cut (`lyrics.Found.other_cuts`). The words alone are never
  shown on the strength of the name.
- **When:** a song or video that's playing with its lyrics wanted on the screen for ten seconds, and
  none in time with it (`lyrics.time`, `lyrics.for_video` with `by_itself`; `LyricsTiming`), once
  every six hours at most, never with less than a fifth of the day's downloads left; a video or a
  mashup as it's downloaded, from its own captions, which costs nothing more; and Find Missing Lyrics
  (`--untimed`), which now also takes songs with words that aren't timed. Settings → Sync → Lyrics
  has a switch, on as standard. This changes the owner's choice of 2 October, that only the Karaoke
  button lines a video's lyrics up: what's left of it is that nothing is asked for lyrics nobody is
  looking at.
- **Tried on 41 of the owner's songs with no timed lyrics** (read only, nothing saved): 26 were timed.
  The others say so honestly: mostly the captions didn't hear the words, or there's no upload the
  same as the file. The files' own voices agree with the times where they can be told.

**Fans' mashups in Music Finder** (`search.uploads`): "why couldnt this song be found", of a mashup
only ever put up as a video. The song search has releases only. When none of them has every word
typed, or a mashup, remix or bootleg is asked for, Music Finder shows a Fan Mashups and Remixes
section above the songs, each to play or download like a song. It's named the library's way, and has
the video's picture for its cover, having no album.

**Songs has its own search bar**, solid, over the top of the list, always there (the owner: "a solid
search bar which sticks with the scroll"); ⌘F goes to it.

**The song lists' columns can be dragged** wider or narrower by the line between two headings (the
owner: "id like for these titles to be able to click and separate, to close space or separate it").
What one takes the next gives (`ColumnWidths`), so the list always fills the window and the title has
what's left. Kept for every list, as their order is; Standard Widths, in the headings' right-click
menu, puts them back.

**Most Played and Most Listened show 25, 50, 100 or 200 songs** (the owner, as the phone player has it:
"should be on the mac version too"): Settings → Player → Songs. 200 as standard, as it always was.

**Found by two reviews before any of this was used**, and put right: a song's timing begun before its
video took over left the page saying "Timing the lyrics" for good; closing the big player while a broken
video was being fetched again put the song back to 0; nothing timed itself over an open album; a timed
song played again within six hours had lost its lines; the words typed in Songs' bar opened a bar on the
next page that took the space bar; a waiting video said nothing in full screen; a channel's videos were
"timed" too; a mashup downloaded from Up Next lost its names. In the engine: a rip matched to a video
got the video's times and picture; a lyrics job that waited days for its turn could write over words the
owner had set meanwhile; a look-up that failed was remembered as "can't be timed" for two weeks; words
put right never reached a video timed before; sung lines in round brackets were taken for headings;
different mashups of one length were shown as one.

**A song from the music service starts in under a second once it's found, not 13 to 30** (the owner:
"songs... are taking about ... 33 seconds to play after pressing play on a music finder song"). Finding
one takes 2.3 seconds, and its sound arrives at some 5 MB a second; the rest was macOS's player, which
given the web address asks for each of the fifty pieces inside the file in a request of its own before
it plays a note. The app fetches the file into memory now, a million bytes at a time (the service
refuses some addresses to anyone asking for the whole at once), and hands it over as it comes
(`FetchedMedia`), what the player wants next first, so a jump doesn't wait for all before it. Measured on
this Mac: songs 0.5 to 0.9 s; a video 0.5 s at 360p and 1.5 to 2.7 s at 1080p (once 11 s with the Mac
busy), where they took 20 to 23; a jump to 3:20 0.4 s. Nothing is written to the disk. While the sound
goes to an AirPlay device a song keeps its own address, as before (not tried on one). Files over 160 MB, long videos' playlists and
SoundCloud's sound are the player's own to fetch, as before. The next song's sound, when it comes from
the service, is fetched in the last half minute of the one before it, so there's no silence between.

**What's New doesn't look at every file of the library first** (the owner: "been over 30 seconds +, 1
minute at the time this is sent, no others loading"): that Looking further took 3 min 41 s, of which the
four questions to the service were six seconds. The rest was asking a busy disk whether each of 2,016
songs was still there, and reading the whole journal. A song seen within the hour is taken as there
(`browse.there`; the app's own list of songs counts as seeing it), and the journal is read again only
when there's more in it (`browse._from_journal`), which a lyrics job asks too. Looking further says how
far it is. A card's time is on one line again in the black look.

**A paired device waiting for a change could hear of it up to 50 seconds late**: when the computer's
save took long, and the request's own second of waiting ran out while it was being written, it wasn't
woken. It goes by whether anything was given now (`sharing.wait_for_watching`). Found by a test that
failed while the disk was busy, which was right.

**A piece of a film that comes back wrong from the disk is never played** (2026-12-22, `torrents`;
found by the iPad's and Android's side of "should we look for more ways as to why a torrent wouldn't
play correctly?"). libtorrent has a piece as soon as it adds up, before it's written; when it then can't
be (no room, a file that can't be opened), a read in that moment is answered with zeros and no error.
Tried here with 300 made-up files, half of them not writable: 4 of 506 pieces handed over were blank.
Each is checked by the torrent's own SHA-1 now, and one that's wrong is waited for again; one wrong six
times running is what's on the disk, and is played as it is, as before. A download is looked at again
before it's kept, too. With Sintel at film pace and a jump: 240 parts, none wrong. Through the player
itself the blank piece was never caught happening with one film, so it's rare.

2026-12-23. **A sync that changes nothing writes nothing** (the owner: "look for ways to improve, cut
down memory, resources"). A paired device syncs every two minutes, all night, and each sync rewrote
watching.json (about a megabyte, flushed right to the disk) several times, devicefilms.json and
devices.json once each, and put five lines in the log; on 22 December `watching.set` was slow 1,201
times (2.4 s on average, 68 s at worst) and the sync's thread used 12 of the engine's 26 minutes.
Now watching.json is kept in memory (`sharing`): what the app gives is written at most once a minute
and as the engine stops, outside the lock a device's sync waits on, and the same watching given again
changes nothing; what a device sends is on the disk before it's told it was kept, so none of it is
ever lost; the very sending the app took last from a device, with nothing new given since, isn't kept
again. A device waiting for a change still hears of it at once. devicefilms.json is written only when
a device's list changes, and when a device last synced at most every ten minutes (shown as it is all
the same). A routine part of a sync is logged at debug when it's what that device said or was told
last time: those lines were nine tenths of the log, which reached back only five weeks.

2026-12-23. **How the queue stands is asked on a lane of its own.** The app asks every minute
(`queue.status`), and on the busy disk it held up every other request of the app's 228 times in a
fortnight, 563 s in all and 20 s at worst. `queue.status`, `queue.downloads` and `queue.tally`, which
only read, are now answered in turn on their own thread, as the watching's and the films' are.

2026-12-23. **The library's index tidies itself, and lyrics timed for good survive a rebuild.** The
owner's index was 737 MB, 658 MB of it LRCLIB's answers, three quarters of those a field the engine
never reads (`lyricsfile`, the same words again); 5,619 answers were past any time they're believed,
and the library's own table was spread through the whole file. LRCLIB's answers are now kept with only
the fields read, compressed (`put_search(packed=True)`, in a column of its own, `response_z`, added
without a new version: an engine from before reads such a row as nothing kept, and asks LRCLIB again).
A thread of the engine's (`_care_for_index`), never in its first ten minutes and only once nothing has
been asked of it for half a minute and no job or download is running, keeps the answers kept before
the same way, 25 at a time; lets go every hour of answers past their time (30 days, the longest any
is believed), never a song's lyrics timed to its video or by what's heard (`video lyrics `, `heard `);
and, when there's a fifth of the file and 64 MB to give back and room on the disk, VACUUMs it, which
anything else in the engine that wants the index stops at once (nothing is lost; it's tried again an
hour later). Measured on a copy of the owner's index: 737 MB to 36 MB; the 5,438 answers took 64 s
in all (a batch 3 ms at the median, up to 25 s when this disk flushed the index's log as a batch
closed the index, which held off whatever asked for it meanwhile: put right the same day, below), the
pruning 4 s, the VACUUM 2.2 s with the copy in memory. `index
rebuild` now keeps the lyrics kept for good (the contract, section 5).

2026-12-23. **One batch is read from its own days of the journal.** Each job of the queue, as it
started, read all of the journal to find its own batch (`resume_batch`): the owner's is 22 MB, 13,202
operations, 0.34 s each time with its files in memory. One batch is now read from the journal's files
of the day before its id was made and after (`fileops.read_batch`, also for `close_batch` and the
pipeline's looks at its own batch): every line of a batch, and of whatever undid it, is written after
its id is made, each into the file of the day it's written, by the same clock (UTC), and the day
before is for a clock put back a little over midnight. 14 ms for the owner's latest batch. An id of
another form is looked for in all of it; recovery after a crash, undo and the lists of batches still
read all of it.

2026-12-23. **`library.status` and `queue.downloads` ask SQLite.** `library.status` read every track,
its details and all, to count the only copies, and worked out two figures it never gives (the sources,
from `state.json`, and the parses of low confidence, from every item): SQLite counts the only copies
now (`Index.only_copy_count`) and the other two aren't worked out for it (`status.get_status(brief=
True)`; `musicorg status` gives them as before). `queue.downloads` read all of the owner's 8,559 jobs
to keep those still under way (none, that day): SQLite finds them by the jobs' index (`jobs(states=)`).
Measured on copies of the owner's index and queue, each on a disk image attached afresh so nothing of
it was in memory, on this busy disk (medians of four): `library.status` 45 s as it was, 33 s with the
count, 15 s with the old code on the tidied index (the day's other change) and 4 s with both;
`queue.downloads` 19 s to 1.6 s. With the files in memory it's 94 to 71 ms, and 84 to 63 ms. The
review's third, one look at each album folder for its cover and lyrics in place of a look for each
(5,406 looks to 2,016 and 1,374 folders), was measured and left out: the same 4.9 s with nothing in
memory (medians of eight, on a disk image of the library's names) and slower with it (120 to 150 ms).

2026-12-23. **The day's sync and index changes, put right after a review.** A device's list of films
the same as before is written again when another account of that device has said its list since: the
app takes the newest by `at` as what the device has now, and an account switched back to, saying the
same list, stayed older than the other's list naming a film deleted since, which the Mac would have
offered. Tidying the index gives way by a flag it asks between SQLite's steps, where it was
interrupted from another thread, which missed a want that came before its first step and could meet
a connection closed meanwhile; letting go and repacking give way the same way (on the busy disk one
batch of letting go held the index for 100 s), and a batch that gave way changes nothing. What's past
its time is found in one reading and then let go by key, 25 at a time, before anything is repacked;
the repacking reads only what isn't packed yet, so once it's done it's one look. The write-back after
a VACUUM waits for nobody (PASSIVE), and the room for one is looked for in the temporary folder too,
where SQLite makes its copy. An unexpected failure to write `watching.json` leaves what's given
waiting to be written, at the next change or as the engine stops.

2026-12-23. **The index's tidying and the queue's lane, put right after a second review.**
- **A rebuild stopped part way loses nothing** (`Index.reset`). Each table dropped was its own
  transaction, and the lyrics kept for good were only in memory until the last of it: a Ctrl-C or a
  crash there lost them. It's one transaction now, so the index stays as it was until all of it is done.
- **Tidying the index holds nobody off as it closes it.** Each batch opened and closed the index, and
  the engine's last connection to close writes what's in the index's log back into the file, holding off
  everyone else meanwhile: with a 42 MB log a reader was told the index was locked, and past 30 s a
  request would fail. Each batch now writes the log back first, waiting for nobody (PASSIVE). Measured on
  a made-up index with a 41 MB log and a reader opening it every 5 ms: the close took 1.4 and 1.7 s and
  the reader was turned away 82 and 110 times; with the write-back first the close took 0.07 and 0.14 s,
  and the reader was turned away once, then not at all.
- **Once the tidying is done the index isn't opened just to look.** It was opened for writing every quiet
  minute; now only when an hour's letting go is due or under way, the repacking isn't done, or a VACUUM
  is to be weighed (once after each, and an hour after one that gave way).
- **Two engines opening an index from before at once** both added the new column, and the second was told
  the index was damaged and to rebuild it. The column is looked for again once nobody else can be adding
  it (`BEGIN IMMEDIATE`).
- **A download taken off the list** (`queue.dismiss`) is answered on the queue's lane too, in turn with
  `queue.downloads`, so a list asked for before it can't arrive after it and put the row back for a
  moment.
- **A slow sharer let go from a film is left be while a download under way is connected to it**
  (`torrents`, the iPad's review, which the Mac shares). libtorrent's filter turns a sharer away from
  every torrent joined, so one holding up the film's next piece was turned away from a download beside it
  too, for ten minutes, though it might have been sending that all it had. Now
  a sharer that any other torrent joined (not one being left) is connected to isn't let go. With Sintel
  at film pace in a scratch cache beside Big Buck Bunny being kept: up to 11 sharers were connected to
  both at once, the first part came in 5.5 s (3.4 s with Sintel alone), and every byte read matched the
  finished file.

2026-12-23. The owner: "look for ways to improve, cut down memory, resources ... improve functionality, smoothness". Each app was read through by a reviewer of its own; this is the Mac app's part (the engine's is with it).

- **The app no longer grows while it's open.** Left running for 36 hours it held 4.4 GB. The thread that reads the engine's answers never emptied its autorelease pool, so every answer ever read stayed in memory. Each piece read now has a pool of its own (a test sends 5,000 answers and looks at what's kept: 66 MB of the first 1,500 stayed before).
- **An engine answer is handed over as it came** when nothing in it needs rewording (`RPCConnection.cut`): it was read, written out again and read a third time, a megabyte at each list of the songs. "Add-on" is looked for too now, so its rewording isn't missed.
- **What's watched is given to the engine only when it has changed** (its bytes were written in no fixed order, so they always looked changed), and at most once a minute while a film plays; at a pause, an end and a close it's given at once, as before. A device's change counts even where it leaves every count and newest time the same, and an engine that's started again is given everything.
- **A Finder's page does less while it scrolls:** which cards are in sight is no longer something every card's coming and going redraws the page for.
- **Posters are kept on the disk**, up to 300 MB in the app's cache folder (macOS's own cache, used until now, held 6 MB in all). Never the pictures of the Finder kept apart, of a page opened from it, or of the URL page: those are in memory only.
- **Put away to the menu bar**, the app lets go of the pictures it had ready and stops asking for the day's download count.
- **The film player** redraws its bar as the time passes, not the whole of itself, and opens at the volume it was left at (never under a tenth).
- **Home's rows are read again once they're six hours old**, in their place: the app runs for days now, and a row stayed as it was when the app was opened. A list that can't be had leaves the old one there.
- Song Quality in Settings asks how the swap is going only while Settings is showing.
- **A film from a web address whose connection is away is tried again** every ten seconds for three minutes, with a line saying so, and then another way to play it is offered. It had one try, and then nothing would start it.
  - It counts as open once it has a length and isn't at an end: for a moment after it's asked for again, the player still answers for the film as it was, and a try that then failed stood there for good.
- **A reading of the series' episodes is one profile's.** Another profile chosen while they were being read had to wait for the old one's to end, and what was read of the old one's series went into the new one's records. Now the old one stops there and the new one's own can start at once (tried in the unseen copy with a slow made-up plugin and two profiles: nothing more of the first's was asked for, and the second's six series were read within two seconds). A pasted list and an import from Stremio stop there too: the rest of either would have gone into the new profile's records.
- A test of clearing `_Staging` failed on Windows once in a while: its clock moves in steps, so scratch made just before wasn't always older than "now". The test makes it an hour old.

2026-12-23, afternoon. The owner asked for a full audit of every app by agents, and for what it
found to be built at once. These are the engine's pieces, each proved against the code as it was
before it was changed.

- **A film's ways to play, and a Finder's search, ask every plugin at once** (`addons.streams`,
  `addons.search`). They were asked one after another, so choosing an episode, opening a film, Next
  Episode, Play All, Download Season and Try Another Way all waited for every plugin's time added
  up, eight seconds more for each one that was down. Now the wait is the slowest plugin's. The ways
  are in the owner's order of plugins, never the order the answers came in (the next episode's rule
  and the three of a quality go by it), and one that fails is still named in `problems`. Measured with
  four made-up plugins taking 1, 0.6, 0.3 and 0.8 s: 2.7 s before, about 1 s now; a search of three:
  2.3 s before, 1.2 s now. Up to 16 at once, each kept connected. A search's plugin reads its own
  pages until it gives nothing it hadn't given already (it stopped at a page whose titles another
  plugin had found first, so a few more titles may be found now).
- **The queue's worker hears of new work while it waits, and as a run ends** (`queue.run`'s
  `wake`, `Server.start_queue`). Waiting for a retry (up to half an hour, and a refused song waits
  a quarter of one) or for the pause between two downloads, it heard only of a stop or a pause, so an
  Edit Details or a Delete asked for meanwhile waited as long, though edits and deletes are meant to
  go first; and work given between a run finding the queue empty and its thread's end waited until
  something else started the queue (a Delete of several downloads, a batch a song, could meet it).
  Now the engine tells the worker, which chooses again, and a run ending goes round again if it was
  told. A download chosen again still waits for its own time: the pace doesn't change. Measured with
  the queue's stand-in clock: an edit asked for 3 s into a minute's wait for a retry ran at 3 s
  (at 1 min before); one asked for 30 s into a 100 s pause between downloads ran at 30 s (at 100 s,
  after the download, before), and the downloads stayed 100 s apart.
- **No internet isn't the service refusing us** (`errors.OfflineError`, `youtube.is_offline`,
  `queue.OFFLINE_WAIT`). A look-up or a download that couldn't reach the internet (a name that can't
  be looked up, a network that can't be reached: the Wi-Fi off, the router restarting) was taken
  for YouTube slowing us down: three such look-ups paused every look-up for half an hour with "YouTube
  is slowing us down", and a download counted as a refusal, so the third song in a row paused the
  downloads for six hours. Now it has its own error and words ("The internet can't be reached just
  now. Try again in a moment."), -32000 over RPC rather than -32004 with a time to wait; after three
  in a row, look-ups say so at once for 15 seconds rather than half an hour; a download waits a
  minute, its attempt not counted, and the queue's next download as long; nothing is paused and no
  refusal is counted. Only signs YouTube itself can't cause are taken for it (the operating system's
  words for a failed name look-up or an unreachable network, on macOS, Windows and Linux, taken from
  real failures with the look-ups cut off); a refusal, a timeout or a dropped connection still
  counts towards a pause as before. The audit asked for a pause after ten such holds in a row: with
  only those signs taken, none is needed. Measured with the limiter's stand-in clock: three look-ups
  without internet paused look-ups until 30 minutes on with YouTube's words before, and now say the
  internet can't be reached and hold 15 seconds; two songs without internet downloaded at the third
  minute with one attempt each, nothing paused.
- **A SoundCloud track heard to its end is remembered** (`listening.heard`). The app tells the engine
  of every pick or search result played through, SoundCloud's too, and the engine took only a
  YouTube id: each SoundCloud track heard to its end answered "That isn't a YouTube video id.", which
  the app showed as "That didn't work". Now "sc:" and the track's number are taken as everywhere
  else; any other id is still refused, in words that no longer name YouTube.
- **A journal line cut short no longer takes the next one with it** (`fileops._append`). A line left
  without its end (the disk full, the power cut as it was written) had the next batch's first line
  written on the end of it, and the reading that skips a damaged line skipped both, so that batch's
  first operation was lost to undo and to recovery. Now a line is ended before another is added after
  it. Proved first: today a second batch after a cut-short line was missing from the journal.
- **The computer's clock put right no longer holds the queue** (`queue.CLOCK_SLACK`,
  `QueueStore.bring_forward`). A pause, a retry or a counted download written while the clock was
  ahead (a year, say), then put right, was waited for until that date: the downloads paused for a
  year, a job waiting a year to retry, the daily limit full for a year. The queue never writes a
  pause longer than its setting (six hours) or the 30-minute rest, nor a retry later than two hours
  on, so one further ahead than that is let go of: the pause is lifted (with a line in the log), the
  job is tried now, and a download more than a minute ahead of the clock isn't counted. A test of
  the CLI that set a pause until 2999 now sets one five hours on. Proved first with the queue's
  stand-in clock: a pause, a retry and three downloads a year ahead held the queue and the count.
- **A 256 swap that can't finish puts the song back** (`fileops.put_back`, `pipeline.swap_job`). A
  song that's an M4A already (an iTunes rip, a download at 128 kbps) makes way for its new file of
  the same name: it was set aside in `_Replaced/` first, and when the new file couldn't go in (the
  disk full), it was left there, the song gone from the library until a later try went through,
  and for good if none did. Now it's put back at once, journaled as undo's own restore
  (`restore`), and the job's next try starts again from the song in its place; the folders it
  leaves empty in `_Replaced/` go, as undo's do. An MP3 was safe already: its new file has another
  name and goes in first. `put_back` has the full set of tests each of `fileops`' operations has
  (it works, a collision, the engine stopping at each point, a refusal, undo). Proved first: a
  swap of an M4A song whose new file couldn't go in left the song only in `_Replaced/`. Before
  anybody runs a swap, as asked.
- **The queue holds downloads itself when every song would fail** (queue state `held`,
  `queue.HELD_UNTIL`, `SAME_FAILURES`, `ROOM_TO_DOWNLOAD`). An error that isn't the network's was
  tried five times, a minute, five minutes, half an hour and two hours apart, then `failed`, and
  nothing noticed that every song was failing the same way: after a change at the service, a
  list of 200 burnt down song by song, each try counted in the day's limit. Now the third
  different song in a row to fail the same way (its words, without the song's own id) holds the
  downloads for an hour, with the reason in `queue.status` and `queue.state` ("3 songs in a row
  couldn't be downloaded, each the same way…"); then one song tries again, and holds them again
  if it fails alike; a song that comes, or fails another way, ends the run. And a download no
  longer starts with under 1 GB free on the library's drive: the downloads are held, looked at
  again every ten minutes, the attempt not counted and nothing counted in the day's limit. Edits
  and deletes go on meanwhile; `queue.resume` lifts a hold. A new queue state, `held`, put in
  docs/ENGINE_API.md first; the app installed today reads the state as words and shows nothing for
  one it doesn't know. Proved first: five songs failing the same way all went on to their retries
  (`waiting`), and nothing looked at the room.
- **A queue worker that stops on a problem says so and starts again** (`rpc.WORKER_RESTARTS`,
  `WORKER_RESTART_S`). A worker in `serve` that met an error of its own (the queue's file locked or
  damaged, the disk full) logged it and stopped, and `queue.state` said `idle` with nothing to say
  why: downloads stood until the app was opened again. Now it's `held`, with the problem in plain
  words and when it tries again; it starts again a minute later, five times in a row at most
  (not `held` while it runs again), and stopping a sixth time it stays stopped, saying so ("…6
  times in a row, and are left stopped…"), with no time to try again, until `queue.resume` (which
  gives it five more) or the engine starts again. A run that ends as it should starts the count
  again. Proved first: a worker whose run raised `No space left on device` ran once and said
  `idle`, and was never started again.
- **A download can be tried again from its own job** (`queue.retry`, `queue.retry_downloads`). The
  app's Try Again asked for a new download by the video id alone, so a song of an imported
  playlist, tried again, came into no playlist, and one found by its own names lost them. Now
  `queue.retry` with `job_id` tries that one again, and with `failed: true` every download that
  ended `failed` (one that needs review stays as it is): each is a new job made from the old
  job's own operation, in one new batch, the old ones cancelled (taken off the list, as
  `queue.dismiss` does) once the new ones are in, and the queue started. It answers as
  `queue.downloads` does. Proved first: there was no way to try one again but asking anew.
- **An index that can't be read is made again, from the app too** (`library.rebuild`,
  `index.open_for_rebuild`). A damaged `index.sqlite` (cut short by a full disk, say) failed every
  request with "…run `musicorg index rebuild`", and that command failed on it the same way: it
  opened the file before making it again. Now the rebuild sets a file that can't be opened aside
  beside it (`index.sqlite.damaged-<time>`, with its `-wal` and `-shm`; never over another) and
  makes a new one; and `library.rebuild` does it for the app's button, as a job (`job.progress`,
  `job.finished` with the rebuild's summary, then `library.changed`), the queue waiting
  meanwhile: a download under way finishes first, and the queue starts again when the rebuild
  ends, whether it worked or not. Proved first: `musicorg index rebuild` on an index that isn't
  a database ended with exit code 1 and the same words.
- **A test holds rule 8 and rule 3's programs** (`test_gates.py`, the audit's section 4). They were
  true by search, and nothing would have noticed one stop being so. Read with Python's `ast`, as
  `test_write_rules.py` reads: only `youtube` imports yt-dlp and ytmusicapi; only the queue calls
  `youtube`'s song and video downloads (with the two the rule names apart: the URL page's video
  from `fetch`, and a song's sound for its lyrics from `videolyrics`), and every download function
  `youtube` has is named in the test; only seven named modules run a program, each with what
  for, and of those only `convert` and `fetch` (ffmpeg, writing the file rule 3 names) and
  `doctor` (pip) run one that writes: the rest's ffmpeg writes only to its own output, never
  with `-y`. One thing it found: `discover` imported ytmusicapi for its error, to catch it; it
  now has it from `youtube` (`youtube.ytmusic_error`). Proved: with `discover` as it was, the
  test fails.
- **A rebuild says how far it has got through the library's songs** (`scan.scan_library`'s
  `progress`). Its first part reads every song's tags and length (ffprobe, each file), minutes on
  the owner's spinning disk, and said nothing until the sources' files; meanwhile the index has
  none of the songs. Now each song read is a `job.progress` ("Reading the library's songs:
  <path>", out of how many), for `library.rebuild` and `musicorg index rebuild` alike.

2026-12-23, later still. The owner asked for a full audit of every app by several readers of the code, with what needs no decision built. **The Mac app's part** (not seen running yet: that's for when the Mac can spare it):

- **Films carry on from what's here, and from the newest place:**
  - Continue Watching and New Episodes play the file on this Mac, whatever way it was played before (`KeptShelf.here`), and a file that has gone opens its title's page.
  - **A film left paused no longer writes its old place over a newer one.** It was noted every ten seconds, and as it was shut, each time as watched just now, so the place another device had got to since was lost everywhere. A place that hasn't moved isn't noted again (`FilmPositions.hasMoved`), and playing on goes to the newer place and says so.
  - An episode begun on another device plays at a click, from its place, like the series was last played on this Mac (`Entry.lastPlayed`, never sent), and its page opens only when that finds nothing.
  - A series on the Watchlist with new episodes opens at the first of them. The Watchlist's new episodes are the newest first.
- **What's being asked, and what couldn't be, is said:** a page says it's asking the plugins; "couldn't be asked" isn't "nobody has it"; lists, ways to play and failed film downloads have Try Again, and ask again by themselves when the internet is back (`BackOnline`). ⌘R is Refresh, for the page showing too. The engine is started again by itself, twice.
- **Edit → Undo** takes back Mark as Watched and Not Watched, a pasted list and the Watchlist's changes. What's put back is marked now, so it wins over the take-off on the other devices.
- **Subtitles and sound:** later or earlier by half a second (kept with the film's place), a subtitle file of the owner's, their size and a black box (`SubtitleLook`), a film's speed in the Controls menu, and **Clearer voices** (`ClearerVoices`, off as standard): in surround sound the centre is lifted 4.3 dB and the rest lowered 2.2 (measured with made-up sound). Dragging the bar of a film that's a file here shows the picture under it. The display stays awake while a film plays.
- **Downloads of films:** a failed one stays in the list with its reason, Try Again and Open Its Page; something here already is asked about before a second copy; another profile's downloads are let go of as it's left (they were shown and followed in the next one).
- **Kept apart stays apart:** a video from the music service played from the Finder kept apart went into Home's history. It doesn't now.
- Home offers Your Downloaded Movies, Series and Anime (off as standard). Good news is no longer under "That didn't work". Words that were no longer true are put right (what a sync takes off, what removing a profile takes with it), and the accounts that aren't built are out of Settings.
- **The queue follows the library:** an edited song plays from where it is now, a deleted one leaves the queue, and an open album page stays up to date.
- **A song that can't be played no longer ends the music.** One that came by itself is passed over, three in a row at most (`PassingOver`); one that was clicked still stops and says why.
- **Play Next and Add to Queue**, for a song, several or an album. Songs put next stay next when shuffle is switched, and removed ones stay out.
- **The queue is there when the app is opened again** (`KeptQueue`, a profile's own): its place, shuffle and repeat, paused. Up Next has Clear, an ✕ on each song and a handle to move it.
- **The media keys, Control Centre and the Controls menu work the film** while one is open (`NowPlayingCentre`); a film from the Finder kept apart is only "Bear Media" there.
- A third click on a heading puts a list back in its own order. A playlist with a missing song can be changed, says how many are missing and offers to remove them. An album page's songs have the full menu. Search finds genre and year, and says how many more are in Downloads.
- If the library can't be read again, the page stays and it's tried twice more before anything is said. Clear on the Queue page also empties what plays next. Pause works while a song is being looked for. Listening time isn't lost when the engine can't be told. Timed lyrics follow their own offset. Swap Audio… is out of the menu until it does something.
- **Downloads says why the queue holds them** (`held`), with Resume; Try All Again asks for every one that failed, and Try Again now goes by the job itself, so a song of an imported playlist still joins it. **Settings → Downloads has Rebuild** for the library's index (`library.rebuild`), and a library that won't open because its index is damaged offers it there and then: until now nothing in the app could mend it.
- **Two second readers of the new code found 22 more faults, all put right**, among them: a failed film download taken off the list was still remembered, and its torrent joined again later; holding the bar of a film past nine tenths marked it watched; an episode that couldn't be opened made the next film start at 0 and lose its place (older than this work); the last song from the service played again from its start, and couldn't be paused (older too); a trailer from the Finder kept apart was named in Control Centre; listening time was lost when the engine stopped by itself; a reading of the library that came late could wipe the next profile's kept queue.
- Not built, and why: opening a film from the Finder (it can't be tried here without touching the owner's own app), the trailer in the film player, and the calendar's episodes kept on disk.

2026-12-23, evening. **What a second reader found in the engine's part of the audit, put right.** Each was proved on the code first, by a test that failed.

- **A swap stopped after the song made way puts it back first** (`pipeline.swap_job`). The engine
  stopped after an M4A song went to `_Replaced/` and before its new file of the same name was in:
  the next try carried on from `_Replaced/`, and when it ended any way but in the new file (not
  offered at 256 by then, the sign-in, the fingerprints, five failures) nothing put the song back.
  Now that try puts it back first (journaled, as undo's `restore`), so however it ends the song is
  in the library; one whose place has another file in it now goes to review, saying where the song
  is. That also covers a put-back that failed itself (its own journal line, on a truly full disk).
  And a new file that went in, whose commit failed only after (its last journal line), is no
  longer joined by the old song as "(2)": the next try finds the new file and ends the job.
- **A rebuild reads the songs before it empties the index** (`scan.read_library`,
  `Index.reset(library_tracks=)`). Emptied first, then minutes of reading, a rebuild stopped in
  between left a valid index with no songs: no error, nothing to refill it, and "already in the
  library" missed, so songs downloaded again. The songs are read first, and put in within the
  transaction that empties the index; `library.tracks` and a paired device's list keep every song
  throughout (docs/ENGINE_API.md corrected: it said they'd have fewer). The sources' files are
  still read after, as a scan reads them. `serve` doesn't start one while the engine is stopping.
- **Tries that meet no internet don't use the day's limit, and end** (`JobContext.download`,
  `download_video`, `queue._reached_since_offline`, `RateLimiter.reached`). A download was counted
  before its request and only a sign-in problem took it back: offline, each minute's try used one
  of the day's 250, all of them in about five and a half hours. Now it's taken back, for songs and
  videos. And a song whose own address never resolved was tried every minute for ever: once a
  request has got through since that song first met no internet (another download, a search), it's
  its own address, and its tries count, ending `failed` after five, with nothing paused.
- **Songs not offered at 256 kbps hold only the swap, at five.** The third in a row was taken for
  songs failing alike and held every download for an hour, before the swap's own rule. The test
  that should have shown it ran the swap as a kind that isn't the network's; it's as the real one
  now.
- **An index damaged further in is set aside, and a busy one never** (`Index.reset`,
  `index._is_damage`). One that opens but is damaged further in failed every rebuild at its first
  DROP TABLE ("malformed"); now it's set aside and made anew. Only SQLite's own word that a file is
  damaged or isn't a database (SQLITE_CORRUPT, SQLITE_NOTADB) sets one aside: "database is locked"
  did too, and a healthy index was moved away. And an index that fails to open closes its
  connection first, so on Windows its file can be set aside.
- **A queue file that can't be read holds the worker and says so.** The worker said how the queue
  stood before its run, outside what catches a stop, so a queue file that couldn't be read ended
  the worker with no `held` and no restart, though the entry for that change said it was covered.
- **A clock put back while the engine runs doesn't lengthen the queue's waits**
  (`_sleep_until`'s `longest`, `queue.longest_wait`). The pause between downloads, a retry within a
  run and `serve`'s time to start the queue again were dates looked at against the clock: put back
  three hours, they waited three hours more. The time waited is measured too, capped at the longest
  each can be, and whichever comes first ends it; the clock still counts, so a Mac that was asleep
  starts the queue as it wakes.
- **Another way to play an episode that was to start at its beginning does too** (Try Another Way in the film player): Next Episode's or Play All's episode that wouldn't start opened, by another way, where it had been left once before. Found by a second reader of a paired video app's code, which had the same fault.

2026-12-23, night. **Imports finished: Apple Music and the Music app, SoundCloud, the owner's own
playlists on the music service, Spotify's own copy of their data, and a folder of song files
copied in.** The owner: "finish working on the music conversion from spotify and the rest, the
things we havnt done, or even import music from imusic". Asked, they said "imusic" is Apple Music
and the Music app, and chose every way in offered: the Music app's playlists, its exported file, a
music.apple.com link, and copying its song files in; and also Spotify's data export, private
YouTube playlists, and SoundCloud playlist links.

- **Apple Music by its link** (`applemusic`, new; source `apple_music`): a public playlist or
  album, one request, read from the data Apple's page carries for its own player. A link to the
  owner's own library is refused with how to share it. Recorded pages in `fixtures/applemusic/`.
- **The Music app's playlists** (`musicapp`, new; source `music_app`, and `import.playlists`):
  read with osascript (JavaScript), each property asked of every track at once; macOS asks once
  whether Bear Media may control Music (the app's Info.plist says why:
  `NSAppleEventsUsageDescription`). Nothing in the Music app is changed. Podcasts, films and the
  like are left out.
- **Files** (`playlistfile`): the Music app's library export (XML, every playlist, smart ones too,
  then the whole library), its text export (UTF-16; its lone carriage returns made the reader
  fail with a raw `csv.Error` before), an M3U from it that names the title first (told apart by
  the folder and file names), and Spotify's copy of the owner's data (the zip or a JSON file from
  it: playlists, Liked Songs, and "Most Played on Spotify" from the listening history, 30 seconds
  or more counted). A file read is kept in memory while it's unchanged.
- **SoundCloud playlists** (`youtube.soundcloud_playlist`, source `soundcloud`): the list, then
  each track through the limiter (yt-dlp's flat listing of a set has only ids); a track named as
  an upload is; one SoundCloud only plays locked (DRM) or as a preview is named but never offered
  from SoundCloud. In `import.find`, a SoundCloud track is YouTube Music's song when that's certain
  and itself otherwise. Recorded: a six-track EP, three of them locked.
- **The owner's own YouTube playlists and Liked Music**, with the YouTube sign-in already set up
  for 256 kbps: yt-dlp reads the browser's own sign-in (`cookiesfrombrowser`), as it does for
  downloads, so nothing of it is copied, kept or given out (`youtube.account_playlists`,
  `account_playlist`; `import.playlists` source `youtube`). Each video is looked for as Spotify's
  songs are.
- **A folder of song files copied in** (`import.folder`, a job; `imports.copy_in_folder`): the
  folder becomes a source (read only), is scanned and matched, and an adopt plan is made of **its
  songs alone** (`match.run` and `plan_adopt` gained `source_ids`; `match.run` can skip its
  listening sample). Found songs come in with their details and their own sound; the rest under
  their own names, unconfirmed, waiting in Review. Nothing is copied until the owner clicks Copy
  In.
- **Songs already on their way join an imported playlist** (`playlist.add_arriving`,
  `listening.wait_for` and `arrived`, `state.json`'s `playlist_waits`): before, a song already
  in the download queue when a playlist was imported never joined it.
- **The app** (Import Playlists): Apple Music (its four ways), SoundCloud, "Your own" playlists
  under YouTube once the sign-in is set up, Choose Spotify's Data… under Spotify, and Amazon
  Music's place is now "A File". The layout is mine, made of the page's own pieces, until the
  owner draws it.
- **Checked:** the engine's tests of all this (142 in the files touched, no network: recorded
  pages and listings, the Music app and the browser stood in for), `swift build`, the Kit's tests
  (`ImportWaysTests`), the Music app's two scripts compiled by `osacompile`.
- **Not tried against the real services:** the Music app (it would have opened the owner's Music
  app and asked macOS's question), the YouTube sign-in's playlists (no account to try with; the
  listing's shape is yt-dlp's as read in its code), a real Spotify data zip (the shape is
  Spotify's documented one), Apple's pages beyond the two recorded (Apple can change them: then
  the import says so and names the other ways in). The app's page hasn't been looked at running.

### 2026-12-23, night: no visualizer

- **The visualizer is gone from the Mac app** (the owner: "Remove visualizer from bear media mac, and all that comes along with it. things in settings, the visualizers themselves, etc"): the three moving visuals, Settings → Player → Custom Visualizer (which one, in place of the cover, quality), the listener that heard the music for them, the Particle Accelerator package they came from, and the Visualizer button in the top bar with its page. Music plays with nothing listening to it, and the app is one package smaller.
- **What else that page did is kept, in the big player:** the song that's playing with its cover or its video, its lyrics, the heart, Karaoke and the downloads, opened by a click on the cover in the bar at the bottom, as before. Its switch is now Song | Video, and a video can still have the whole screen. Its options are under Settings → Player → Big Player, and what was chosen there still counts.
- The plan for it (`docs/roadmap/0.2-visualizer.md`) went with it; git and the Particle Accelerator project have it.

2026-12-23, night, later. **What two second readers found in the imports, put right.** Each was
shown by a test first where it could be.

- **Spotify's "Most Played" kept songs in other scripts apart.** Plays were added up by a name
  cut down to a to z and digits, so every song named wholly in Japanese, Russian and the like
  was one song (five songs came out as three). Names are now compared in any script
  (`playlistfile._name`), which also tells a Music app M3U's title from its artist for them.
- **A song arriving while a playlist was imported can't miss it.** `playlist.add_arriving`
  looked for what was here, then recorded the waits: a song that arrived in between joined
  nothing. The waits are recorded first now, and what's here joins in one save
  (`listening.arrived_all`), however many.
- **One SoundCloud track that won't come leaves only that one out.** A refusal or a timeout on
  one track ended the whole playlist's reading.
- **A private SoundCloud playlist's private tracks** are read by the address the playlist gives
  them, and are looked for by their names, since a download wouldn't have the playlist's secret
  part.
- **The owner's own YouTube lists:** a music video's length is left out (it isn't its song's,
  and made every music video "unsure"), and a playlist neither way shows says the public read's
  reason, not a word about the sign-in.
- **The app's Import page:** Try Again asks for what was asked last (on YouTube it read the
  link box after a failed "Your own" list, on Spotify the data zip after a failed playlist);
  each place is asked for its playlists on its own (the Music app waiting on macOS's question
  held up Spotify's list); one default button on the YouTube tab; the owner's own playlists are
  forgotten when the sign-in changes; a folder being copied in no longer keeps its spinner for
  good when the profile or the library changes or the engine starts again (it says to choose
  the folder again, which carries on where it stopped); and Rebuild in Settings and copying a
  folder in refuse each other while one runs (their progress came in the same notes, and a
  folder's end could be taken for the index's).

2026-12-23, night. **The song downloader is the newest one** (the owner: "Update it"): yt-dlp
2026.12.12 with yt-dlp-ejs 0.9.0 in the `.venv`, in place of the nightly of 27 September. The
whole engine suite passed with it (2,803). It wasn't the cause of that evening's refusals: the
music service had put a hold on the connection, and that lifts by itself. `musicapp` (osascript)
is named among the modules that start another program (`test_gates.py`).

2026-12-24. **Imports: what a second look at copying a folder in and reading private
playlists found, put right.** Nothing of the sign-in reached a log as a cookie, and nothing got
past a child's profile unchecked; these are the edges:
- **A drive pulled out while a folder's songs are copied in** no longer sends what's left to
  Review as changed files, to come back unconfirmed: each song waits in the queue, still found,
  and comes in by itself if the drive is back within the queue's few hours of trying again;
  after that, choosing the folder again copies in what's left (`pipeline._source_away`). A drive gone between
  choosing the folder and reading it says so, instead of finding no songs.
- **A drive going away while a folder is read** loses nothing: a file that couldn't be read is
  read again at the next look (it kept its size and date, so it never was; one still unreadable
  keeps its place and state), and a folder or file that couldn't be looked at keeps its songs
  in the index instead of being taken for gone.
- **Another Bear Media library chosen as the folder** (another profile's) is refused, with its
  Music folder to choose instead: its `_Replaced/` and `_Staging/` were read as songs, the old
  copies of a 256 swap among them. This goes for `sources add` too.
- **A folder with two names** (macOS's `/System/Volumes/Data/Users/...` is `/Users/...`) is
  known to be inside the library, or inside a source, by the disk's own identity of the
  folder, not only its name (`scan.inside`; a disk with no ids for its files is gone by name).
  **The same folder typed in another case, or by its second name,** is the source it already is
  (`scan.same_folder`), not refused as being inside itself nor made a second source.
- **A sign-in that can't be read** says so in a sentence of Bear Media's, never yt-dlp's own
  words, which named the browser's folders; the log has those words with every path left out.
- **A child's profile:** a song already waiting in the queue goes through the clean-songs check
  as a found one does (it would have joined the child's imported playlist when it came), and an
  import looks for the clean version of a song that has both, even where the playlist marks it
  explicit (Spotify, Deezer, Apple Music, a YouTube Music playlist's own song): it took the
  explicit one and then said there was no clean version.

### 2026-12-23, night: the engine's side for devices, films and what it costs

From the second audit's reports on the apps together, resources and the Mac's films. Everything
is added beside what was there: an app or a device from before works as it did.

- **A film deleted or moved on the Mac isn't taken back from a device.** The places films were
  kept at are remembered in `devicefilms.json` (`places`: pieces of SHA-256, never a name; the
  newest 20,000), and a device sending one the owner deleted is told the Mac has it. Get It still
  brings it back.
- **A video app's list has every kind of film** a device may send (MKV, AVI and WebM as well), and
  says **which title each is** (`item`), once the app has said so (`sharing.film_titles`; kept in
  memory only). Films for adults are in it as little as ever.
- **A sync with nothing new is one line:** `GET /sync/v1/watching?unless=<revision>` is 304, and an
  answer over 4 KB is gzipped for a device that says it reads that.
- **A removed profile takes its devices with it** (`sharing.forget_profile`): their keys stop
  working, and its watching, their film lists and what was arriving from them go.
- **`hidden` has a third list, `recentlyWatched`.**
- **Converting:** films wait their turn instead of being refused, any can be stopped
  (`media.stop_converting`, `media.converted` with `stopped`), and ffmpeg runs at a low priority. An
  MP4 whose H.265 is marked `hev1`, which Apple's players don't open, is repacked as `hvc1`, its
  picture untouched.
- **A video downloaded into one folder can be downloaded into another:** the one kept before only
  counts in the folder that was asked for.
- **The Mac stays awake while a film is downloaded or converted** (`tools.AwakeWhile`), and not for
  a torrent nothing more has come of for ten minutes.
- **The film engine rests:** with nothing open, being kept or being left for thirty minutes,
  libtorrent and the address films play at are ended until the next film. Run against Blender's
  Sintel in a scratch cache at 1.5 MB/s: 494 parts, none wrong; played again as it was being ended
  (answered in 0.5 s) and after it had rested, the same bytes, from its file at once. Resting: no
  thread or connection of libtorrent's left.
- **One line a day in the log about what the engine costs** (`costs`): its memory and the app's,
  processor time, syncs, what was written of the watching, questions to plugins, the index's size.
  A warning when the app is over 1 GB or the index over 200 MB. Only numbers.
- **Checked:** the engine's tests; each new one that has a rule in it fails on the engine as it was.
  Not tried with real devices, or with the app's side of `sharing.film_titles`,
  `sharing.forget_profile`, `media.stop_converting` and `unless`.

### 2026-12-23, night: the engine's half of four of the owner's yeses

The owner said yes to eighteen ideas from the second audit; these four need the engine.

- **Hearts on films and series travel with the watching** (`hearts`, and `hearts` in `takenOff`),
  checked, kept and given as thumbs downs are. A watching without them, from an app or a device from
  before, leaves what's kept as it was.
- **A child's ratings set on the Mac reach its devices:** `sharing.profiles` and `sharing.setup`
  take `changed` for a profile, and `GET /sync/v1/plugins` answers `own`: whether the asking
  device's own profile is a child's, its ratings, and when they were changed. No other profile's,
  and no name. The answer's `revision` is each profile's own since. A child kept to ratings the
  engine doesn't know has no `changed`, so a device never takes it for one with no limit.
- **A film's Australian days** (`tmdb.facts`' `days`): the first in cinemas (limited or full
  release) and the first at home (digital or disc), never another country's. They come with the
  rating in one question, are kept in the same file, and are asked again after a week until both
  have come: one still ahead may be moved.
- **A copy of each day's records** (`records.copy`, `records.copies`, `records.read`):
  `backups/records-<profile>-<day>.json` in the app's settings folder, never written over, the
  newest seven of each profile, gone with a removed profile. On a lane of its own, since it's some
  megabytes flushed to the disk as the app opens.
- **Checked:** the engine's tests, each new rule's failing without it. Not tried with the owner's
  TMDB key, with real devices, or with the app's side of any of the four.

### 2026-12-24: what a second reader found in the engine's side of both, put right

- **A removed profile is gone whole, and stays gone.** A part of its removal that failed (a full
  disk) left the parts after it for good, and a request on its way at that moment, the app's or a
  device's, brought its watching, a device's films or a copy of its records back. Every part is
  done, then `sharing.forget_profile` says what couldn't be, so the app asks again; nothing is kept
  for that profile until the app names it again; and it waits behind the watching, not in front of
  the library's requests.
- **A child's profile whose ratings the engine can't tell** (`[]`, or words it doesn't know) gets no
  set-up code, and the app is told which profile to look at: a set-up's answer is taken as it is, so
  that child's account would have had no limit.
- **A film's known rating and language are given though TMDB can't be asked for its days again.**
  The whole film was left out, so one known to be G went from a child's lists while TMDB was away.
  One whose rating isn't known is still never given as one a child may see. With no days ever said,
  `days` is left out.
- **A change of ratings dated ahead** (the Mac's clock was wrong that day) is one moment, not a later
  one at every sync, which took the Mac's ratings again over a choice made on the device.
- **A deleted film doesn't come back after a full disk:** where it was is written again at the next
  look, not taken as written.
- **Daily copies, of the library's records and the profiles', survive a clock that was once ahead.**
  Copies of days to come counted as the newest, so each day's own was deleted as it was made. They
  go first now, and never the one just made.
- **Take-offs past their limit:** what was marked Not Watched makes way first. A few dozen series
  marked so pushed out a heart or a title taken off, which the next device brought back.
- **A refused Trash or move changes nothing:** the film keeps its turn to be converted, and isn't
  noted as gone. Both are done once it has gone.
- **A conversion stopped while its copy goes into the Movies folder stops there,** and leaves nothing
  (`fileops.keep_media`'s `should_stop`).
- **One failed look never ends the keeping awake for good** (`tools.AwakeWhile`).
- **Left as they are:** more than 5,000 hearts are refused, as the Watchlist is; and where films were
  is remembered relative to the Movies folder, so a folder changed in Settings is taken for the same.
- **Checked:** the engine's tests; each new one fails on the engine as it was.

### 2026-12-23, night: the engine's side of the music pages, after the second audit

- **The song list no longer waits for the disk.** `library.tracks` looked at every song, its `.lrc` and its cover before each answer (22 seconds on average on the owner's busy disk). It's answered from the index now; a look at the disk follows on a thread of its own, one at a time and never within a minute of the last, and `library.changed` is sent only if something isn't as the list had it. `"look": true` (File → Refresh) looks first. What the engine changes itself is noted as it's written (`fileops.changed_since`) and looked at in the next answer. The first list after this update still looks at every song, once.
- **Look-ups of new songs don't ask the disk either:** what the owner has (`discover.owned_songs`) is kept until the index's songs or the journal change.
- **A refused play is remembered for ten minutes** (`youtube.REFUSED_FOR_S`): `youtube.stream`, `youtube.video` and `youtube.sources` then give the same answer with no request sent, `fresh` or not, until something comes through. -32004 with `resume_at` null, in words about playing, not downloads. SoundCloud isn't touched by it. The queue makes its own requests, by its own rule and words (`youtube.own_requests`). Never worked around.
- **`library.status` looks for its warnings only with `"warnings": true`** (macOS was asked about its backups after every change, and the app showed none).
- **`listening.favourite` takes `track_ids`:** many songs in one save.
- **A song put back from Deleted Items has its heart, plays, listening time and places in playlists again.** What a deleted song takes is kept in `state.json` (`taken_with_songs`, the newest 500 songs); what's been done since is added to, never replaced.
- **Timed lyrics:** a heading such as `[al:…]` or `[by:…]` is left out instead of refusing the whole set (LRCLIB's, and ones pasted into Edit Details); and when LRCLIB's first answer has no times, its other records of the song are asked for once.
- **A timing worked out by what's heard is there from the first line**, given by `library.lyrics` with `how`, `source` and `note`. It's kept by the song's id, length and sound's format, so Edit Details doesn't lose it; those kept by a file's name are still found, and filed under their songs while the engine is quiet.
- **Covers & Remixes** gives its picks as each search finds them (`discover.progress`'s `picks`).
- **What a second reader found in it, put right the same night:**
  - **A folder away for a moment loses no song.** With `Music/` or an artist's folder renamed, or its disk slow to come back, a look kept every song in it as gone, and they stayed out of the list, the next engine's too, and could be offered or downloaded again. A look now keeps nothing while `Music/` can't be read, and takes a missing folder's songs as gone only at a second look, 20 seconds later or more. The missed songs are looked for again by themselves (after 30 seconds, then two minutes), and the list asks the disk about those that had gone. So a folder deleted in the Finder leaves the list half a minute later.
  - **A song that has gone still counts as the owner's for a day** (`browse.owners`), so Download Automatically and What's New never take "gone a moment ago" for "not owned".
  - Only a cover or a `.lrc` that really isn't there counts as none: a passing fault of the disk was kept as "no cover" or "no lyrics".
  - LRCLIB failing at the last search costs a song its times, not the words already found.
  - Songs hearted together keep their order once saved: each `since` is a millionth of a second before the one above it.
  - Covers & Remixes in a child's profile shows only clean picks while it searches; one let through as it is comes with the answer. Cleaning what's been found so far each time would still have shown an explicit one until a later search found its clean version.
  - A timing worked out by what's heard is there right after Edit Details, before the list has been asked for again.
- **Checked** with the engine's tests only, no request made to any service. Not timed on the owner's disk.

### 2026-12-23, night: the Mac app's music pages, after the second audit

- **The newest search wins** (Music Finder): an answer to a search typed over, or put away, is dropped; Show More keeps the songs already found when it fails, and says why.
- **Discover's songs are asked for again on a later day**, and when a page holds fewer than its menu says (Home's row asks for twenty, and What's New then showed twenty of its fifty): What's New, Covers & Remixes, Home's Recommended Songs, and the artists beside the Artists page. Only when the page is come to, never while it's looked at and never with songs ticked; the old ones stay until the new ones are here, and one that fails isn't tried again by itself for half an hour. `DiscoverPage` moved into the Kit for this, with tests.
- **The Playlists tab** never changes while it's looked at, nor when it's come back to from an artist; only when it's come to afresh, with something played since.
- **A song the service won't give out just now** ("Sign in to confirm you're not a bot"): playing by itself goes on to the next song in the queue that isn't the service's (one in the library, or SoundCloud's), never to another it would be asked for; with none, it stops and says why, once. Nothing is asked for ahead while that lasts (`ServiceHold`, ten minutes).
- **Go to Album** in a song's right-click menu, on every song list but the album's own page.
- **Don't Suggest This** in the right-click menu of a song Discover found: it leaves the page and isn't suggested again. Deleting a download says the same of it; downloading it, or putting it back, takes that back. Kept for each profile on this Mac (`NotSuggested`, the newest 2,000), in its export's records.
- **Hearts for several songs at once** are one question to the engine (`track_ids`), one at a time only with an engine that doesn't know it.
- **The library folder's warnings** (it's in a folder iCloud syncs, no Time Machine disk, little room left) are shown under it in Settings → Downloads. Until now the engine looked for them at every reading of the library and nobody was shown them. The ordinary status is read after the first page shows, not before.
- **File → Refresh** has the engine look at every file (`library.tracks` with `look`); any other reading is answered from what it knows.
- **The Artists page's two sides agree:** your songs by an artist are those on their own albums, then the others that credit them ("A feat. B", "A, B & C"), and the count beside their page is the same one. Someone who only features on songs has those. Artist Info in a song's menu offers each name on it; a name that could be one artist or two ("A & B", with no album here by either) is taken as both.
- **Lyrics timed by ear are shown for a song whose file has no words**, asked for only for the song that's playing; Edit Details is only ever filled from the words the file has.
- **Undo beside what Find Missing Lyrics found** (Settings → Lyrics), for as long as that's shown there: every song's lyrics as they were before that run, one that stopped part way too. It, Rebuild and copying a folder in wait for each other.
- **Covers & Remixes shows its songs as they're found**, with how far it has got under them; the finished answer puts them in order, and what was ticked meanwhile stays ticked.
- **Settings → Deleted Items** says that a song put back has its heart, plays, listening time and places in playlists again.

### 2026-12-23, night: the Mac app's films and devices, after the second audit

- **An import adds, and never replaces** (`SettingsCarrier.join`). Bringing back a profile's
  export used to write its Watchlist, what's watched, the history, hearts, thumbs downs and
  removals over the profile's own. They're now joined by the sync's own rules: the newer word wins
  to the second; what was taken off since stays off; a title hearted here keeps its heart. A profile
  with nothing of its own takes the export as it came. An episode a series is at, and how it was
  played (the plugin and quality, never the address), now travel in an export (`cleaned()`). The
  settings part says how much watching it carries ("300 on the Watchlist, 5,200 watched").
- **A playing film notes its place in one small file** (`PlaceNow`, `place-now.json` in the app's
  cache folder). Until now every ten seconds of a film rewrote the whole history, and with it
  macOS's copy of every setting. The history takes the note:
  - at a pause, the end, a close, a quit or a profile switch;
  - once a minute, and before the watching is given to a device;
  - after a crash, at the next start or the next time that profile is opened.
- **A title arriving from a device goes on the Watchlist by when it was put on**, the newest first
  (`TakenOff.place`, `Watchlist.putInOrder`), word for word the rule the iPad and Android apps
  build. Until then it went first on the device it was added on and last everywhere else. A list
  that has already landed at the bottom is put in that order once.
- **Series known here only by their watched episodes are named** (`UnnamedWatched`). A series
  marked watched on another device came only as its episodes' ids, so here it had no green check,
  wasn't in Watched and was still recommended. The app now looks each one up:
  - by its id, among the plugins: forty at most a round, one at a time, never while a film plays;
  - after each sync, and hourly;
  - only Cinemeta's and Kitsu's ids, so nothing of a plugin for adults.
  Each one found is kept by name, as a pasted list's titles are. One not found is looked for again
  a week later. Nothing new is sent between devices.
- **What can't be read isn't empty, and is never saved over** (`KeptRecords`, the iPad's rule):
  - The history, Watchlist, watched, hearts, thumbs downs, removals, marked titles, places and
    series are read entry by entry, and so are the profiles.
  - A record that isn't a list or table at all is put aside as "<key>.unreadable", never over one
    put aside before.
  - The same holds for a profile that's put away.
  Until now one entry a newer build wrote emptied a whole record, and the next save made it so.
- **Paired video apps are told which title each film here is** (`sharing.film_titles`,
  `KeptShelf.filmTitles`). The whole set is given when the engine starts and whenever the notes
  change. It includes only titles the app is sure of: noted when downloaded from their page, or
  found by name with nothing else they could be (`KeptTitles.sure`). A title noted before this is
  looked up once more to say. 18+ is never included.
- **What a second reader found in these, put right before they were committed:**
  - The next video or episode in a queue folds the last one's place into the history first; its
    last minute was lost.
  - A file played with no title known (Open File…, a kept film not yet looked up) keeps its place
    every ten seconds, as before, and a film still open when the app quits is noted as if shut.
  - A series not found is looked for again a week later whenever the internet was there, not only
    when something else was found in the same round (it was asked for every hour for good).
  - Titles named this way go only in the room left beside the owner's pasted titles, never in
    place of one (`MarkedTitles.noteSpare`).
  - A profile list whose open profile can't be read is put aside whole. It isn't taken with
    another profile open, which would have put that profile's records away over its own. A list
    put aside stays the computer's.
  - What's watched, made again from the history, keeps the Not Watched marks beside it.
  - A second record put aside in a profile that's put away goes beside the first
    ("….unreadable2"), not in place of it.
- **Move Watched Episodes to Trash…** (a series' card in Videos → Movies/Series): every episode of
  it here that's watched by the owner's own rule goes to the Trash after a yes, which names how
  many and how much room they free. **Move to Trash…** is on an episode's row of its series' page
  too, for one at a time. The page's top line says how much room is left on the Movies folder's
  disk. Which files go is worked out on the click, never in the card (`KeptShelf.Card.watchedFiles`,
  `KeptFile.episodesHeld`: a file holding two episodes goes only when both are watched).
- **The calendar knows the day** (`AppModel.dayNow`, from macOS's own day-changed note). Left open
  overnight, it showed yesterday ringed as today, and the month it was on stayed, a month behind
  on the first. Now today moves at midnight and the month comes with it when it was showing the
  month that just ended (`MonthGrid.carriedOn`). ⌘R reads its General list again; that list is
  kept for a day, not for good, and is read again when the internet comes back.
- **A video goes on from its place.** A channel's video played to half way started again from the
  beginning the next time (only a film kept its place). Now a video opened again starts where it
  was left, unless it was watched to the end. The history keeps the place it had when the same
  video is played again from its start and stopped at once (`WatchHistory.watched`). Each row of
  a channel's videos shows how far it was watched, with a green check once it's watched.
- **New videos from every followed channel, in turn** (`ChannelNews`). The calendar read only the
  first eight channels by name, Home's New Videos the first six, so a channel further down the
  list was never read. Now one reader serves both: each round reads the eight read longest ago (a
  channel never read first), at most once an hour or at ⌘R. What it finds is kept with when, in
  the app's cache folder for each profile, so both show it at once when the app opens. A round in
  which nothing could be read (the internet away) isn't taken for one.
- **Settings → Sync and the bear's menu say when this profile has syncing off and others have it
  on** (`MenuBarSync.offHere`). The switch is each profile's own, so leaving the Mac on a child's
  or a new profile stopped every device's sync with nothing said. The sentence under the switch now
  says it works "as long as the profile that's open has syncing switched on". Nothing else changes:
  making the switch the computer's waits for the owner's yes.
- **A profile removed has its devices unpaired** (`sharing.forget_profile`): its keys stopped
  working only for lack of a profile, and its devices stayed paired in `devices.json` for good.
  Asked again at the next start if the engine wasn't running (`profilesToForget`, the computer's).
  The question before a profile is removed says so.
- **The browser window's Stop stops.** WebKit tells only the one who cancels a download that it
  ended, never its delegate, so a whole file being saved stayed at "Saving: 43%" for good after
  Stop. Going to another page while a stream is being saved from this one now asks first, since the
  stream's parts come from the page's own frames.
- **An episode is out by its own moment, not its day in London** (`isOut(by:)`, the iPad's). Next
  Episode, Play All and Download Season offered an episode coming out that evening from the morning
  of its day in Australia, and Next Episode ended on a page with nothing to play.
- **A Movies folder on a disk that isn't connected says so** with its path, where it said there
  was nothing in it yet (`KeptShelf.onDiskAway`).
- **Try Again on a film from a plugin's own web address that has run out** (HTTP 401, 403, 404 or
  410) asks the plugin once more for its ways and takes the one of the same quality, the same size
  first. A keep now remembers the way's quality and the episode's id for this; one remembered
  before goes on asking the same address.
- **Stop Converting** in a kept film's menu while it's converted or waiting its turn
  (`media.stop_converting`). A film asked for while another converts says "Waiting to convert",
  and a row's note goes when the engine no longer knows of it (it stayed at "Converting… 42%" for
  good after the engine started again).
- **Recently Watched has Remove From This Row**, as Continue Watching and New Episodes do
  (`RowRemovals` list `recentlyWatched`). It travels with the sync; it isn't the history's Forget.
  A video still has Forget, since videos don't sync.
- **A series that ended over a year ago is read about once a week, not every six hours**
  (`SeriesProgress.Known.newest`), spread over the week by its id. Its page, ⌘R and Mark as Watched
  still read it at once.
- **The film player holds less of a film on this Mac or from a torrent** (`FilmMemory`: 64 MB ahead
  and 16 behind, not mpv's own 150 and 50). A torrent's film is on this disk already, so it was held
  twice. One from the web keeps mpv's own.
- **Small copies of covers not read in 90 days are cleared**, once a month, a minute after the app
  opens (`CoverCopies`). A changed cover got a new copy and the old one stayed for good. A copy read
  has its date moved on at most once a month.
- **What a second reader found in the last of these, put right before they were committed:**
  - Leaving a page asks only while a stream's parts are still being fetched from it. It asked,
    and Leave and Stop threw the save away, while a whole file was being put together, or once
    every part was with the engine.
  - A whole file's download is cancelled once, and a cancel nobody waits for is kept for nobody, so
    a later download can't find itself ended before it begins. A reload asks too.
  - A list of followed channels that couldn't be had never empties what's kept of them, and a
    channel just followed is read at once rather than at the next round.
  - The unplugged-disk check is made off the main thread.
  - The calendar's General list is kept for the day it was read on.
  - Try Again takes the same plugin's address first (a keep remembers its plugin).
- **The URL page's player from another site that couldn't be read has Try Again**, which reads
  that player again on its own; it took reading the whole page again.

### 2026-12-23, night: the owner's yes-list, the Mac's half

The owner said "All of them" to the second audit's ideas. These are the Mac's. Those that need the
engine's half (hearts, a child's ratings, the films' days, the daily copy) ask for it and change
nothing with an engine from before.

- **The film player's keys** (`FilmKey`): Esc leaves full screen, and shuts the player when it isn't
  in full screen; F goes in and out of full screen; M silences the sound and brings it back as it
  was; S turns subtitles on (the standard language's, else the first) and off. They never act while
  a field is being typed in, with ⌘, ⌥ or ⌃, or outside the film's window, so a menu's or a sheet's
  own Esc stays theirs. The speaker beside the sound slider silences too.
- **The Watchlist has the Finders' search box and a genre menu** (`WatchlistFilter`): the box narrows
  To Watch and Watched by name as it's typed, and the menu lists only the genres its own titles have.
  Worked out once per change, never in a card. Kept while the page is kept, empty at the next start.
- **When a film or an episode won't start, the next way is tried by itself** (`FilmStart.startsAnother`,
  the rule the Android app has): five in a row at most since the click, never when the trouble is
  this Mac's own (no internet, a film the player can't read), never while the window is away, and a
  way its trackers say nobody has goes last. The player says which: "That one couldn't play. Trying
  720p · Plugin (2 of 4)…". Settings → Player → Series has the switch, on as standard.
- **The moon** (`SleepTimer`): the player's menu has Off, After This Episode (an episode only), In
  30 Minutes and In 60 Minutes, showing the time left. When it's time, the sound fades over five
  seconds and the film pauses where it is, its place kept; the Mac itself is not put to sleep. It
  goes on over Play All and the next episode, and the clock goes on while paused. It's off once it
  has gone off or the player is shut, and it's never remembered.
- **Clearer Voices is in the player's Sound menu**, for this film only, even for a film with one
  sound track. Settings → Player keeps the standing choice.
- **Hearts on films and series travel with the sync** (`hearts` in `watching.set`, always given,
  `[]` for none): each heart given from now on has its time, and each taken off is remembered
  (`takenOff`, list `hearts`), so the newer word wins both ways, as for the Watchlist. **A heart and
  a thumbs down for one title are settled the same way on every side** (`Likes`): the later wins,
  and the other is taken off at the winner's time; if only one has a time, it wins; if neither has,
  or both share a moment, the heart stays. A heart is never taken away because a list came without
  it, and a device from before (no `hearts`) changes no heart. An import joins hearts the same way.
  *Deviation:* until now an import kept this profile's word when its heart met the export's thumbs
  down; it now goes by the same rule as the sync. The privacy policy says hearts travel (`Legal`,
  `docs/PRIVACY.md`, held together by their test).
- **A child's ratings changed on the Mac reach the paired devices**: each profile in
  `sharing.profiles` and `sharing.setup` says when its child mark or ratings last changed here
  (`changed`), noted from this version on (`Profile.ratingsChanged`). The privacy policy says so.
- **The Watchlist's films are on the calendar's Watchlisted**, with a TMDB key: "In cinemas" and "At
  home" on their first days in Australia (`tmdb.facts` with `days`). Asked once a day, for films of
  this year and next and those with no year; none with a thumbs down; a child's profile only those
  its ratings allow.
- **A daily copy of the records** (`records.copy`): the Watchlist, what's watched, hearts, thumbs
  downs and the rest an export carries, cleaned as an export is (no address a film was played from),
  given once a day after the records are read and before anything changes them, and again at
  midnight. **Settings → Profile → What Was Watched, on Another Day** lists the days the engine kept
  (the newest seven), each with how many were on the Watchlist and watched, and adds a day's to what's
  here now, by the sync's rules, after a yes. Putting a day back exactly as it was isn't offered now.
- **What a second reader found, put right before it was committed:**
  - Once the moon has gone off, no episode or way starts by itself until something is pressed: an
    episode whose ways were being asked for at that moment opened playing.
  - The next way starts by itself only for a film that never started, never for one lost part way
    (an episode would have started again at 0:00), and never while this Mac is offline or when
    the film player itself couldn't start or draw.
  - The moon's menu starts a time already on again from now; choosing it did nothing.
  - The calendar asks again for a film TMDB couldn't answer just then, rather than the next day.
  - The day's copy is kept until the engine takes it, so it's never taken again from records
    changed since. What's been watched is cleaned entry by entry, for exports too: one entry a newer
    build wrote made the whole history go as it was, with the addresses films were played from.
- **The privacy policy also says which title each film in the Movies folder is goes to a paired
  video app** (`sharing.film_titles`, built earlier tonight), when films are shared.

### 2026-12-24: the two halves of the Mac app put together, and what that showed

- **An import, and a day's copy added back, bring the songs not to be suggested too**: each record is
  joined by name, and this one, new the same night, had no line there, so it was dropped.
- **A watching with no `hearts` is handed on without them** (`watching.sent`, `GET
  /sync/v1/watching`): the engine wrote an empty list for a device from before hearts travelled, so
  the app took it for one that has none, and a thumbs down from it could take a heart off everywhere.
- **What two readers of the joined app and engine found, put right:**
  - **Rebuild never drops songs that are only away.** With a folder of `Music/` that can't be read
    just then, it's refused, naming the folder, and the list is left as it was; the songs of a folder
    that isn't there at all stay as the index had them, unless they're found under another name or
    have been gone for more than a day; and so does a song whose tags can't be read just then. Until
    then they left the list for good, even once the folder was back, and could be downloaded again.
  - Songs waiting to join an imported playlist that arrived with nobody to say so (the engine stopped
    as one was put in place) join it as the library opens.
  - A second profile chosen while the first one's library is still opening: what's left of the first
    opening is let go, from the moment its engine starts. Its failing was said over the second's page,
    and the rest of it was done with the second's engine.
  - A removed profile the engine couldn't forget whole no longer keeps the ones removed after it from
    being forgotten.
  - The take-offs an app sends are cut as the engine cuts them (`TakenOff.cut`): the oldest films and
    episodes marked Not Watched go first, never a heart or a title taken off.
  - A record being written on another thread as a profile is left is finished or taken back first
    (`Records`, `RecordWriter` in the Kit), so it can't land among the next profile's, and an old value
    never lands on top of a newer one. Handing a record over never waits, and the ones that are small
    files of their own (where the film playing has got to) go apart.
  - The green checks are counted again after a profile's import. The switch for the next way to play
    travels with an export. The daily copy's limit fits the engine's.

2026-12-24, morning. **The joined Mac app looked at in an unseen copy.** Two faults found and put right:
  - **Switching profiles quickly stopped the app.** A request asked of the engine just before a switch
    stopped it went on to be written, on another thread, while the engine's input was being closed under
    it: Foundation answers that with an exception no `try` catches. As old as the connection (1 Oct).
    `RPCConnection` now closes our end only under its write lock: a write after it says it couldn't be
    sent, and one under way is finished first and closes it, so `close()` never waits. Three tests, the
    third crashing the old code.
  - **The browser window's Stop went back to "Saving: 18%".** The save ended, but the round of its
    progress under way when Stop was pressed wrote its line over "Stopped.", for good: a loop that looked
    for a stop only before each round. `Rounds` in the Kit shows a round's finding only while it hasn't
    been stopped; its test fails without that.
  - Settings → Sync's note says hearts and thumbs downs go with a video app's sync, as they do.
  - The bench carries on after a step that switched profiles (it began again from the first, for ever),
    and has steps for what no click can do in an unseen copy (`switches=`, `rebuildnow`, `library`,
    `playkept=`, `bigplayer`, `playway=`, `convert=`, `browserstop=`, `snap=`, the moon, Clearer Voices and
    others; `Bench.swift` lists them).

2026-12-24, later. **What the main chat's reading of the morning's work found, put right**:
  - **A close could still be lost**: one asked as a request finished found the writer still holding
    the lock, and the writer had already looked. It looks again once it lets go (a test that waits
    in that very moment). And a request asked after a close is refused at once, not after waiting
    for a long one to finish.
  - **A device's sync could be lost at a profile switch**: what it sent to the profile being left,
    while it was being added up, was let go of in the engine anyway. Now only what was added up is
    (`WatchSync.isTaken`); the rest waits for the next look, which adds it to that profile's
    put-away records.
  - **"Rebuilt: 2 songs." with 4 listed** now says the other two couldn't be read just now and were
    kept as they were (`kept_tracks`, in the engine's summary and its own line).
  - **An unseen copy shares on this computer only** (`MUSICORG_SHARE_LOOPBACK`, 47840 as standard,
    never the devices' 38521; no Bonjour), after a scratch profile with syncing on answered on the
    real port that morning.
  - With it, hearts, a heart taken off, a thumbs down taking a heart off and a child's ratings were
    checked both ways with a made-up device paired by Add a Device, on both profiles.
  - A second reader's finds: the long-write test waited on a guess at how soon a write starts (it
    could spin for ever on a busy runner); the CLI's line said "they were" of one song; the
    bench's steps that change files or switch libraries act only on folders outside the real home
    (`UnseenCopy.isScratch`); `codes=` writes codes only while the share is on this computer only;
    `switches=` holds the steps until its last switch; `snap=` names each window's picture.

2026-12-24, afternoon. **Two faults the main chat found through a video app's look, and others of the
same kind**:
  - **A film played again had "No other way to play it was found."** The ways tried in place of one that
    couldn't play were kept after the player was shut, so the next Play of the same film began with its
    working ways already tried. They're one go's only now (`TriedWays` in the Kit): a way played by the
    owner's click begins a new go, only another way in place of one that couldn't play goes on with it,
    and shutting the player forgets them.
  - **A title marked watched from a card wasn't under Watched** until the app had asked the plugins who
    it was, up to an hour or a restart later, unless it had been played, listed or hearted. Its name is
    kept at once, since the card has it (`MarkedTitles.follow`), after a pasted list's and never in place
    of one. The name goes with the mark: Mark as Not Watched, or Undo, with nothing of it watched any
    more, and it can be recommended again and leaves the calendar.
  - The same for a watched title taken off the Watchlist, or its heart taken off, when nothing else here
    knew it: it left Watched. It keeps its name now.
  - In Anime Finder and Home's rows of anime, what a card's menu put on the Watchlist, hearted or marked
    wasn't marked as anime (its page did it), so it went under Series.
  - **The ✕ pressed while a torrent was still being joined** shut the player only for the film to open it
    again (another way starting by itself, or the next episode). An answer to an earlier asking is let go
    of now and its torrent left (`AppModel.letGoOfAsked`), also when the window is put away in the menu
    bar or another profile is chosen.
  - The ✕ pressed while Next Episode was looking left the next film's own Next Episode button waiting for
    that look to end.
  - The bench has `markcard=`, `watchedpage`, `undo` and `redo`.

2026-12-24, later that afternoon. **"Are you still watching?" for episodes from torrents, and names left
behind by a mark**:
  - **It never asked when the episodes came from torrents.** An episode that started by itself was counted
    only if it was open the moment it was asked for, which a file here or a web address is and a torrent,
    joined first, never is; and asking for one had just put the count back to nothing. Six episodes in a
    row played on with nothing pressed. An episode counts once it has really started now, whatever it's
    played from, and once however many ways to play it were tried first (`StillWatching.Row` in the Kit).
    A click or a key in the player starts the count again as before, now also while the next episode is
    being looked for or joined.
  - **A pasted list undone left its titles' names behind**, so a film pasted by mistake was never
    recommended and a series stayed on the calendar. The names go with the marks now, by the rule a card's
    mark has (`MarkedTitles.follow`): one with anything of it still watched keeps its name. Redo brings
    them back.
  - The same when **a paired device's Not Watched** takes a mark off here, in the open profile or another
    (`MarkedTitles.unmarked`).
  - The bench's `film` line says how many started by themselves and whether it asks; `paste=` marks titles
    as a pasted list does.

2026-12-24, evening. **What a device sends is added the same way to every profile**, open or put away
(`SyncedRecords` in the Kit). The app had the steps twice, once for the profile that's open and once for
the others, and the two had come to differ. One now, for both:
  - **A watched title stays under Watched when a device takes it off the Watchlist, or takes its heart
    off.** Its name is kept, as it is when that's done here. Until now it could leave Watched until the
    plugins had been asked who it was, an hour or more.
  - **A series a device puts on the Watchlist has its "+N" at once.** If its episodes hadn't been read
    since the app opened, that waited for their next reading: up to six hours, or a week for a series that
    has ended. For a profile that's put away, it's as the profile is opened.
  - **A series a device sent only as its watched episodes, to a profile that's put away,** is looked for by
    name as that profile is opened, not at the next hour.
  - **Another profile's records are read, added to and written out away from the window**, as the open
    one's already were, when a device sends to it and when every profile's is given. If that profile is
    opened meanwhile, what was sent waits and is added as it opens; if its settings changed, it's added
    again to them as they are then.
  - **A title watched on a device but taken off the Watchlist here** since it was put on there, comes in
    with its name, so it's under Watched at once.
  - Only what a sync changed is saved and drawn again; until now the Watchlist, what's watched and the
    history all were.
  - An import, and a day's copy added back, had the same two faults with names (one lost by a take-off, one
    left behind by a Not Watched): they go by the same rule now (`SyncedRecords.followNames`).

2026-12-24, night. **A film that was asked for and let go of leaves nothing behind** (`FilmTurn` in the
Kit). A film from a torrent opens a moment after Play is pressed. In that moment, closing the window,
switching profile or opening a file stopped it from opening, but the app went on thinking it was the one
playing. What's asked for is now kept in one piece, and taken up only by the film that opens for it:
  - **The next file opened isn't taken for it.** Its place was written as that film's or series', and near
    its end that film or episode was marked watched, on the paired devices too, and in the other
    profile's records after a switch. The same happened when the torrent couldn't be joined.
  - **An episode that never opened doesn't take the place of the one left part way.** It went into Continue
    Watching as Play or Next Episode was pressed; now it does as it opens.
  - **The film still in the player goes on being noted as itself** until the next one opens. Next Episode
    pressed while a film wouldn't start could play that film's other way as the next episode, and mark
    that one watched.
  - **Another card clicked on Home, or a video played, lets go of a film still being joined.** It opened
    all the same, over what was clicked last.
  - **Switching profile shuts a film that's open.** Where it got to goes in the records of the profile
    it was played in, and nothing of it in the next one's.
  - The moon, once it has gone off, also stops an episode whose torrent was being joined by itself.

**Next Episode pressed in an episode's last seconds plays the next episode** (`FilmEnd` in the Kit). If the
episode ended while the next one was being looked for or joined, the player shut and the series' page came
up instead. It now stays on its last picture until the next one opens, with the button waiting as it does
while the next is looked for, and never looks for it twice. Only if it can't be had does the player shut and
the series' page open, with the reason. Three more of the same kind:
  - The next episode following by itself: if it couldn't be joined, the last picture stayed up for good.
  - Next Episode pressed part way: if it couldn't be joined, the episode in the player, whose own torrent
    had been left for it, stopped a little later and looked for its connection for three minutes. It shuts
    then too, and its place is kept.
  - A film gone back into from its last picture plays on by itself, and ends again as any film does. "Are you
    still watching?" goes away then: somebody is.

**An import, and a pasted list undone:**
  - A title marked Not Watched here since an export was made isn't named by it any more. Its mark was
    refused, but its name came in all the same, which kept the film out of Recommended, or the series on
    the calendar, for good. A pasted series that has no marks at all keeps its name.
  - A series an import puts on the Watchlist has its episodes read again, as one a device puts there does,
    so its "+N" doesn't wait hours, or a week for one that has ended.
  - Two or more titles taken off the Watchlist by Undo keep their names if they're watched, as one does.

For developers: the unseen copy's steps that change files or switch profiles act only in a folder for
temporary files (`UnseenCopy.isScratch`). Anywhere outside the home was taken for scratch until now, a
library on an external drive too. New steps: `playall=`, `resume=`, `nextepisode`, `pastelist=`.

2026-12-24, late. **A film or an episode lost part way carries on where it was by Try Another Way**
(`FilmOpening` in the Kit, one rule with the video apps). One that was started by Next Episode, by Play All
or by itself starts at its beginning, and so does another way to play it if it doesn't start. That held even
when the connection was lost half an hour in: it began again at 0:00, and that place went over the right one,
on the paired devices too. It holds at both ends as well, where no place is kept: one lost past nine tenths,
or in its first seconds, began again at 0:00 or went to where the other way had been left some other day.
What's been watched further since on another device still counts.
Four more of what's asked for and what's playing:
  - **Play All is put on only by Play All** (`PlayAll` in the Kit). With its first episode's torrent still
    being joined, another episode of that series played by hand, from its page or its card on Home, was
    taken for one of Play All's: at its end the next one's torrent was joined, with no click and the
    switch off.
  - **An episode gone back into from its last picture isn't covered by the next one**, if that was coming
    by itself and its torrent was still being joined. It follows again at the end. (Where the episode's
    own torrent was left for the next one's, there's nothing more of it to watch, and the next one opens.)
  - **A film that wouldn't start isn't tried again by the same way** after Next Episode was pressed and
    that couldn't be had: the ways tried go with the film they're of.
  - **Another way whose torrent can't be joined isn't offered again:** the next one is looked for.

For developers: a new step for the unseen copy, `tryanother`, and its `film` step says when Play All is on.

2026-12-24, late. **Eighteen faults a reading of the film pages found, put right**:

- **Several episodes in one torrent** (`KeepTurns` in the Kit). With one episode of a season's torrent
  downloaded, or on its way, every other episode's page took that one's state for its own, and there was no way
  to download them. Each page now shows its own episode's. The engine fetches one film of a torrent at a time,
  so another one asked for waits its turn ("Waiting for another episode, which comes in the same torrent"),
  and each has its own line in Downloads, which could name the wrong one. A downloaded file that's gone since
  (moved to the Trash, or in the Finder) can be downloaded again.
- **Try Again** on a film's or series' page, a channel's, a person's and Explore's search when they
  couldn't be read. They ask again by themselves when the internet is back. A second search in Video Finder
  while a slow one was going on was dropped without a word.
- **Paste a List** adds nothing until it has finished looking. What wasn't added stays in the box, with why; a
  line nobody answered for says that, and not that nothing was found; Stop and Find These again no longer
  trip over each other; and in a child's profile a slow answer about a rating isn't taken for no.
- **Home.** A row none of the plugins gives a list for says so, where it said "Loading…" for good. In a
  child's profile a row reads on past a first page with nothing for it. A row by two genres at its end isn't
  read again each time it's scrolled to.
- **The calendar** takes up a heart put on or taken off at once, waits for Home's reading of the series instead
  of going without, and no longer puts one month's trouble on another.
- **The browser window says why a page couldn't be opened**, and that an address is a file and not a page.
  The URL page no longer puts a slow answer on the page looked at since. A series moved to the Trash goes on
  past a file that won't go, and says which.
- **A child's profile kept to some ratings stays kept to them with no TMDB key** (`TitleRules.of` in the Kit).
  Without a key, or when the question about it failed as the app opened, such a profile was shown everything.
  A title whose rating isn't known isn't shown, so with no key it's shown nothing, and the page says why. Only
  the language filter goes with the key. A question that fails leaves the answer from before.
- **A film finished on another device starts at its beginning here.** Half of it watched here and the rest on
  a device, it opened at the old half months later: the history gave no place for a finished film, so this
  Mac's own won. Its place is its beginning now, when it was finished later than it was left here.
- **A short loss of the internet no longer hides a child's titles until the app is next opened**
  (`FactsQueue`). Being offline isn't counted as a try any more: `tmdb.facts` names the titles TMDB wasn't
  reached for (`unreached`), and they're asked about until it is, the page saying why it waits. A title given
  up because TMDB answered with errors is asked about again after ten minutes, when a page shows it.
- **Paste a List reads every alphabet**, where a name in Russian, Greek or Japanese found nothing, and keeps
  the lines past the first 300 in the box, saying so, where they were dropped without a word.
- **A child's ratings also go by what's here already** (the owner's yes, 2026-12-24, to "a child's age ratings
  also hide films in your Movies folder, on Home and in Video Finder"; `ChildsProfile` in the Kit). In a child's
  profile kept to some ratings, Videos → Movies/Series, On Your Devices, and Home's downloaded rows, Continue
  Watching and New Episodes show only what those ratings allow, by the Finders' own rule: a file no plugin
  knows, or one with no rating known, isn't shown, and nothing shows while the answer is on its way. Under the
  shelf: "4 more aren't shown in this profile." There's no Move To, Move to Trash… or Open File… there, and a
  next episode is by the same rule. Nothing is moved or deleted: the next profile sees everything as before.
  - **Video Finder, Explore and channels aren't in a child's profile** unless its ⋯ menu lets them in ("Video
    Finder in This Profile", off as standard, for one made before too): no video there carries a rating. The
    engine refuses them too (`kids.set`'s `videos`). Songs and the library's music videos are as they were.
  - **A new child's profile starts at G and PG**, ticked in the sheet that makes it, with a line on what they do.
- **A title never played starts straight away in the usual quality** (the owner's yes, 2026-12-24, to "a film
  you've never played starts straight away in your usual quality. It may join a torrent you didn't pick
  yourself"; `UsualWay` in the Kit). The usual is the quality and plugin last chosen by a click on Play or
  Download beside a way to play, kept on this Mac for each profile. A card whose click means "play" (Continue
  Watching, New Episodes, the player's Next Episode) with no way of its own yet plays by it, where it opened
  the title's page; and a title's page has one Play at the head of its ways, saying what it plays ("Play ·
  1080p"). It's chosen by the next episode's rule, a way its trackers say nobody has passed over; with nothing
  that fits, the page opens to choose, as before. What's on this Mac still comes first, an episode that follows
  by itself is as it was, and there's none of it in the Finder kept apart. The privacy policy says that a
  torrent's trackers are asked at such a click too.

2026-12-25. **Downloads of films, looked through and put right** (the engine).
- A film watched again while it was downloading no longer stops for good when the download finishes: its
  torrent is left when the player is shut. And the next episode from the same torrent is really
  downloaded, where it was said to be here already, as the first one's file.
- A film that comes in parts (from a plugin's address, or a web page) is never kept with a part missing.
  Each part is asked for ten times over, and then the download says that not all of it came. One whose
  site stops sending ends after three minutes, where it could stay at its percentage for ever and keep
  the Mac awake.
- Stop works while a film is being converted. Pressing Download again straight after Stop waits for the
  one just stopped.
- A film with many faults in it can no longer hold the converter up for good.
- Quitting while a film is being copied into Movies leaves no hidden half of it there.
- A way to play that names a file its torrent hasn't got plays the film that's chosen in its place.

2026-12-25. **A settings file that can't be read is never written over** (the engine). The owner's plugins,
sign-ins (with the TMDB key), paired devices, and what the devices say they have, are each kept in a
file of their own.
- One that couldn't be read for a moment was taken for an empty one, and the next change saved over all
  of it. Now nothing is changed, and what was asked says so: "Try again in a moment."
- A damaged one is put aside by another name in the same folder and a new one is begun. The engine
  tells the app once, in words for the owner (`settings.put_aside`).
- Two sign-ins saved at the same moment are both kept.

2026-12-25. **Smaller faults of plugins, sharing and the export** (the engine), from the same look through.
- Half an emoji in a plugin's words, or a rating that isn't a number, no longer leaves the page waiting
  for ever.
- Changing the Movies or Videos folder in Settings reaches every kind of download at once.
- A video saved from the browser window no longer holds up everything else the app asks.
- Switching sharing on doesn't look up this computer's name on the network any more, which could take
  many seconds with everything else waiting.
- The same film sent by two devices at once is kept once. Switching sharing off, or quitting, as one is
  copied leaves no hidden half of it.
- With one of the app's own starting plugins down, the others are kept at once and it's tried again every
  few minutes. A plugin removed or moved while another is being read stays as the owner left it.
- In a child's profile an export neither names nor holds a plugin for adults only, and the engine
  refuses a download for the 18+ folder.
- An import says which film it's copying, and quitting in the middle of one leaves no half of it.

2026-12-25. **Ways to play as each plugin answers** (the engine's half). `addon.streams` asked with a `token`
tells what each plugin gave the moment it answers or fails (`addon.answered`), with its place in the
owner's order, so a page can fill as they come. The request's own answer is as it was, and an app that
gives no token hears nothing new.
- **On a title's page** (the app's half): the ways to play are there about a second after it opens, with a
  line saying the rest are still being asked, and one that answers late is put at the end, so nothing moves
  under the pointer (`WaysComing`, a video app's rule). What's chosen by itself, or for a whole season, still
  goes by your order of plugins.
- A plugin that took too long is given two seconds, not eight, for the next five minutes: one that was
  down added eight seconds to every title's page.

2026-12-24, night. **How the Mac app starts, runs and stops** (rules in `MenuBarSync`, `ProfileList` and
`TransferStatus`, in the Kit):
  - **Syncing starts whether or not the window does.** The engine, sharing and the login file waited for
    the window's own first moment. On 8 December SwiftUI made no window, and at a start at login nothing
    would have noticed. The app now starts them itself, once, and is in the menu bar from the first moment
    of a start at login. The first Open Bear Media then shows the window, where one that came late was
    hidden under the click, and it's looked for a second later in case none came.
  - **macOS is told not to open the whole app again at login** ("Reopen windows when logging back in")
    while the bear's own start is on. The built app only.
  - **An export or import that's cut off says so.** It said "Exporting… 120 of 1,013", with its buttons off,
    until the app was quit. Switching profile while one runs says it too.
  - **An export chosen in one profile is looked at again in the next**: what it would have brought to the
    first one stood under the second one's name.
  - **"That didn't work" shows before a library is open too.** Make a New Library, Choose Library Folder…
    and Rebuild the Index did nothing at all when they failed.
  - **A wrong folder chosen as the library doesn't lose the right one**: the page for it offers the last
    folder that opened (`Profile.openedRoot`). Another profile's folder is known however it's written.
  - **A film from this Mac keeps its picture while an engine that stopped is started again.** Only its sound
    went on.
  - "What Was Watched, on Another Day" lists the days since it was first opened.
  - The bear dragged out of the menu bar with the window away quits the app, as closing it does with the
    switch off. It went on running, with nothing of it to see.
  - What a device sent is written here before the engine lets go of it.
  - A window closed while it's still going into full screen is asked out of it once more, two seconds on,
    then left open. Closing did nothing from then on. (Not seen happen: a guard.)
  - A channel's picture that couldn't be had is asked for again when the internet is back.
  - Opened again while its last engine is still finishing, the app waits a minute and a half for the library
    before it calls that a problem, not half a minute.

For developers: `MUSICORG_BENCH_NO_WINDOW=<seconds>` starts the unseen copy with no window (macOS 15).

2026-12-24, night. **"+N" and New Episodes don't wait hours on the Mac** (`SeriesProgress.learned`'s
`reading`, `AppModel.relearnKept`; as the paired video apps have it). Which episodes are new was worked out
only as a series was read: every six hours, or once a week for one that has ended. So a Watchlist series
begun, here or on another device, showed no "+N" until then, and nor did an episode that came out in
between:
  - The episodes in memory are worked through again after an episode is watched or marked here, after a sync
    that marked one, and whenever series are read (each at most every quarter of an hour). Nothing is asked
    for, it isn't counted as a reading, and a series that says what it said before changes nothing on
    the screen.
  - A Watchlist series whose episodes aren't in memory, or in a profile that's put away, is read again
    after a sync marked one of them (`SyncedRecords.Change.goneOn`), or once an episode it listed as coming is
    out (`SeriesProgress.hasOneOutSince`).

2026-12-25. **A damaged file of the app's own is told of in the app** (`OwnerNews` in the Kit). The engine
puts it aside and says so (`settings.put_aside`), and the app only had it in its log: the sign-ins, plugins
or paired devices were gone with no word why. It's now an alert, once for each file, over whichever page is
showing, a library open or not. Two at once are told one after the other. It waits while another alert is up,
under the loading screen, and while the app is only in the menu bar.

2026-12-25. **A film opened with Bear Media from the Finder** (Open With), or dropped on its icon, plays in
the film player, as Open File… plays one (`OpenWith` in the Kit, `AppDelegate.open`):
  - It opens the kinds of video the app's pages list, and never as the standard app for them. A kind that no
    other app on the Mac opens may still open with it on a double click.
  - The window comes first: from the menu bar, the Dock, or behind another. When the film is what started the
    app, it waits for the library and for the loading screen to go.
  - Several opened together play the first that's a video. A film that's playing is shut first, as its ✕ does.
  - A film from the 18+ folder opened this way, or with Open File…, leaves nothing remembered, as on its own
    page. Open File… remembered where it had got to.
  - Not in a child's profile kept to some ratings, as Open File… isn't there: it says so. Nor a film from the
    18+ folder in any child's profile.

2026-12-24, night. **The music side, read through and put right.** Fourteen things a read of the code
found:
  - **Download Video works whatever the video's shape.** A size is now the picture's real number of lines:
    800 for a wide film's 1080p, 1920 for an upright one's. Only 144, 240, 360, 480, 720 and 1080 were
    taken, so a wide-screen video failed every time. The size chosen is still the only one fetched.
  - **A video that couldn't be looked for just now can be tried again.** One failed look-up greyed the
    button out for that song until the app was quit.
  - **Download and Find Missing Lyrics hold up nothing else.** Plans for downloads, lyrics and covers are
    made on a thread of their own, and applied on another, one after another; hearts, plays and the playing
    song's lyrics waited behind them. A song found by a search is handed back as it was found, so it isn't
    looked up a second time.
  - **Songs picked in a list stay picked when the list changes** (`PickedSongs` in the Kit). The highlight
    stayed at the same places, over other songs, and Delete Downloads would have taken those.
  - **Closing "What music would you like today?" stops it.** Its picks started to play later, over whatever
    was on by then.
  - **Why a download didn't start is on the screen**, under the song or on its card, not only in a tooltip;
    from a page with no Try Again it's said in a box.
  - **An answer of the engine's that can't be read says which and where** (`UnreadAnswer` in the Kit), in
    the log and on the screen, by the request's and the field's names. Never what the answer said.
  - Deleting a download while another is under way waits for it. It said it hadn't worked after a minute,
    and then the song went.
  - A song that joins a playlist while the owner changes it stays in it (`playlist.set_tracks`'s `was`).
  - A download tried again keeps the playlist it was for, and isn't lost if it can't be queued.
  - **Import Playlists has Stop**, while a playlist is read and while its songs are looked for. What's been
    found is kept, and Carry On looks for the rest.
  - **Lyrics that couldn't be looked up say so**, not that there are none, and are looked for again when
    the internet or the engine is back. Such a try no longer counts as the song's one in six hours.
  - In the player: a place chosen on the bar while a song is still being found is where it starts; the last
    song of the queue is counted once; a connection lost for half a minute isn't the end of a song that's
    part way through (`FetchTries`); fan uploads are asked for again after a search that failed.
  - After a switch of profile, an import's failure isn't said on the next profile's page, and Find doesn't
    start from a playlist that isn't there.

2026-12-24, night. **Update the Downloader, with a way back** (the owner's "All ten", to "an Update the
Downloader button, with a way back. It fetches a new downloader from the internet when songs stop
working"). Settings → Plugins, at the end of Downloads, says which downloader (yt-dlp) is in use and the
day it came out, with **Update the Downloader…** and, once it has been updated, **Go Back to the One
Before…**. The first is also beside a sentence that says the downloader may be why: songs failing one after
another the same way, in Downloads and the player. Never beside a bot check, an age limit or the internet's
trouble, which an update doesn't mend.
  - Only from a click, after a question; the app never looks for a newer one by itself.
  - **The new one goes beside the one in use, never over it.** `doctor --update-ytdlp` ran pip in the
    engine's own Python until now: cut off half way (the Mac switched off), that leaves no downloader, or
    half of one, and going back needed the internet. Now it's fetched into a folder of its own, loaded once
    to see that it can be, and only then named in the settings, in one write. Cut off anywhere before that,
    nothing has changed. Going back fetches nothing.
  - So the engine goes on while it's fetched, and is stopped and started again only at the end, once a film
    that's open is over. If it doesn't start with the new one, the app goes back by itself and says so.
  - Only yt-dlp and its own part are fetched; what else it uses stays the engine's.
  - Not promised: that a downloader that loads gets a song out of the service. That's what going back is for.
  - Not in the packed app, whose engine is inside it: there's no button.

2026-12-24, night. **Subtitles from your plugins, for a film that has none** (the owner's "All ten", to
"subtitles from your plugins when a film has none. Your plugins would be told which film it is"). When a
film or an episode opens with no subtitles in the standard language (Settings → Player → Language), the
plugins that say they offer subtitles are asked for some. At most three are in the player's subtitles menu,
under the film's own, each with its plugin's name. The first shows by itself only when the film's sound says
it's in another language; otherwise they wait in the menu, or for S.
  - A plugin is told which film or episode it is, as when it's asked for ways to play, and nothing of the
    file. The privacy policy says so. Never for a film from the Finder kept apart, and never asked of a
    plugin for adults only.
  - New: `addon.subtitles` and `addon.subtitle_text`, and the module `subtitles`, which makes a stranger's
    file into text that's surely subtitles (SRT, WebVTT or ASS), in whatever alphabet it was written, or
    says plainly that it can't. The text goes to the player from memory; nothing is written.
  - Tried only with made-up plugins.

### 2026-12-24, night: one code to sync, and the paste boxes at the bottom of Settings

The owner: "currently theres 2 ways to sync right? i always type the 6 code into the wrong one. Is it
possible to make it only one 6 code to sync? instead of having so many options? ... also, the big boxes of
shows already watched, and watchlisted and those that are in settings should be at the bottom, and not
taking up so much space right at the top".

**One code for every device:**
- **The engine:** the code of `sharing.setup` is taken by `POST /sync/v1/pair` as well as by
  `POST /sync/v1/setup`. Sent to `setup`, a video app is told every profile and given the plugins, as
  before. Sent to `pair` (a phone player, an older video app, or one asked to pair only the account in
  use), that device is paired with the profile that's open, and the answer names no other profile.
- It works once, whichever way it's used, and of two devices sending it at the same moment one wins. The
  five minutes, the wrong tries counted together, the minute's lock and the pass are as they were. A set-up
  already begun goes on when the code after it pairs a phone.
- No code is refused for being "the other kind" any more. A code that can't work now says so, and that
  Add a Device shows one that does.
- `sharing.status` has `code_used`: how the last code was used (`paired` or `set_up`), and the kind of
  device. The list of devices couldn't always say: a device paired again takes its old place in it.
- `sharing.pair` stays for an older app. Its code is taken by `POST /sync/v1/pair` alone.
- **The app:** Settings → Sync has one button, Add a Device…, one code and one window. Pair a Device and
  its window are gone, and the two notes are one. Afterwards the page says "iPhone is paired with “D”, and
  can sync now", or that the device has every profile.
- Closing the code's window as the code was used can't cut off the set-up it began, once the app knows of it.
- The unseen copy's `codes=` step writes the one code, under both names the scripts read.

**Paste a List** (Mark as Watched, Add to Watchlist) is the last thing in Settings now, at the end of
General, and one closed row. Opened, it comes to the top of the window with the two cards as they were.
- What's pasted and found is kept while it's closed, and the row says what's under way: "Adding… 12 of 40".
- It's all put away when another profile is chosen: what was found went by the last one's ratings. Titles
  still being added then are no longer said to have been marked in the next profile.
- Stop, then Find These again, no longer shows the second look as finished when the first one ends.
- The page's groups and their order are in the Kit now (`SettingsGroup`), so a test holds them.

2026-12-24, night. **The queue goes on with what it can, and a finished download is kept.**
  - **A folder copied in doesn't wait for downloads that can't go.** While the music service has paused us, or
    downloads are held, songs are still copied in, edited and tidied; at the daily limit lyrics and covers are
    looked up too. Songs are also copied in during the pause between two downloads. Nothing that asks the
    service anything goes ahead of a pause, and its pace is the same.
  - **A download that has arrived is kept when its lyrics or cover can't be asked for** (the internet gone, a
    refusal, an answer that can't be read). It was thrown away and downloaded again, each time one of the
    day's. Find Missing Lyrics finds them later. A refusal still pauses the queue. The album is asked for
    before the download, so what stops the queue there costs none.
  - An answer from the service that can't be read is a plain error now. Raw, it ended a whole folder's
    matching; now that song comes in under its own name, and three in a row stop the matching, saying so. A
    cover's server in trouble of its own (HTTP 5xx) is asked three times and pauses nothing.
  - **Timed lyrics are asked for by a client of their own** (`_timed_lyrics`). For that request ytmusicapi
    1.12.3 turns its client into the phone app's, and two at once could leave every later search asked as the
    phone app until the engine stopped. A search that found nothing isn't kept for 30 days any more.
  - **An MP3 with two genres or two artists in one field can be copied in and edited** (`tags._save`): written
    to ID3v2.3 they came back joined another way, and the write was refused.
  - **A song deleted in the Finder can be downloaded again**, and its rip copied in. It was "already in the
    library" until the index was rebuilt. One on a drive that's away still counts as the library's.
  - One song whose lyrics need a download, met at the daily limit, waits for room and lets the hundreds behind
    it go on. With the internet gone, Find Missing Lyrics waits for it instead of failing its songs. A job that
    met no internet once isn't failed for it days later. A full drive holds what's copied in too, not only
    downloads. A download the journal knows nothing of stays in the list, saying so.

2026-12-25. **A folder copied in says how it ended, and a job stopped part way is finished.**
  - **The Import page follows a folder being copied in** (`queue.copied`): how many are in so far, then how many
    came and which couldn't, each with why. It said they were "being copied" and nothing more. Try Again reads
    the folder again and offers what's left. A copying still under way when the app was closed is shown again.
  - **It says before anything is copied when the songs won't all fit** (`room_mb`). What fits is copied, and the
    rest waits until there's room: at least 1 GB of the drive stays free. The songs show up in the lists as they
    arrive, every half a minute, not once all are in.
  - **A song whose job stopped once it was in isn't fetched or copied again** (`_put_in_by_this_batch`). The engine
    stopping, or the index busy, between the two landed it twice, the second as " (2)"; one step later it never
    got its `.lrc` and cover. Run again, the job finds its file in the journal and does what's left.
  - **An edit or a delete stopped part way is finished too.** The song had its new name, or was gone, and the
    lists still had the old one until the index was rebuilt; a deleted song's `.lrc`, heart and places in
    playlists stayed.
  - AIFF, WMA and protected `.m4p` files in the folder are counted as left out. The page named AIFF and counted
    none.
  - Find Missing Lyrics looks for a song's `.lrc` before it opens the song, and each of its jobs reads only
    what's new in the journal (`fileops.read_edits`), not all of it.
  - A song whose tags couldn't be read once, for a disk's error, is read again. It stayed nameless until its file
    changed.
  - A song that can't be downloaded because its video is saved, or the other way round, says which one is here.
    What can be kept is as it was.

2026-12-25. **Trailer shows the trailer, and the songs lined up come back after it** (`TrailerTurn` in the Kit).
On a film's or a series' page it was only heard, until the big player was opened and put on Video by hand,
and it took the place of the songs that were playing, for good. It opens the big player now, with its
picture. At its end, by Next or when the big player is shut, the page it was clicked on is back, and the
song from where it was: playing if it was playing, paused if it was paused. With nothing lined up, nothing
is left in the player. A picture still plays only while the big player is open.

2026-12-25. **Mark Season 2 as Watched** on an episode's right-click menu: every episode of its season that's
out. Not for the specials, or a season with only one episode out.

2026-12-25. **A click on a genre opens it.** The genres on a film's or a series' page looked like buttons and did
nothing. Each opens its Finder's list of that genre now, over the page, and Back returns to it. It's the list
chosen in that Finder if it has the genre, else the first that has; the Finder itself stays at the list and
genre it was left at. One no list has is plain words, and so are they all on a page from the Finder kept apart.

2026-12-25. **A plugin gone quiet is named** under it in Settings → Plugins: "Hasn't answered since 3 December"
(`PluginAnswers` in the Kit). Until now the pages only went without it. It's named after a week without an
answer, and only the times another plugin did answer count, so a home without internet names none. Never for a
plugin for adults only. Kept in the app's own settings on this Mac.
  - Engine: `addon.streams` and `addon.search` say who was asked and who answered (`asked`). Saying it
    hasn't what was asked for (an HTTP 4xx) is an answer.
  - One that was late a moment ago is given 2 seconds instead of 8 for five minutes. Failing in those 2 isn't
    counted, either way: it wasn't given its time.

2026-12-25. **The engine, read once more from end to end:** nine small faults put right, none of which had
harmed the library.
  - A video from the browser window, stopped while it was being put together and downloaded again at once, lost
    the second download's pieces.
  - What's watched (`watching.json`) and the day's count of downloads (`downloads.json`) were written over when
    they couldn't be read. A damaged one is put aside and the owner told, as the other files are; while the
    count can't be read nothing is downloaded, and the queue says why.
  - The engine is gone within its 20 seconds however it stops (it could take 36), and what's watched is written
    before the films are let go of, which on a slow disk could use up all of it.
  - The downloader in use was cleared with the old ones when the settings couldn't be read at that hour.
  - A plugin's subtitles are waited for 8 seconds, however slowly they come (35 were measured), and a name on
    the internet that leads to this computer or the home network isn't asked for them.
  - A film's Download pressed as the player let go of the episode before could be dropped; two films converted
    at once could have had two converters; and a fault in the songs waiting for a playlist left the queue off.

2026-12-25. **Update the Downloader waits for what it would cut off, and six smaller things put right.**
  - It waited for an open film, but not for a profile's export or import, a film being converted, a video being
    saved from the browser window, Find Missing Lyrics, or a playlist, a season or a pasted list being looked
    up. It waits for each now, and says which (`EngineWork` in the Kit).
  - Another profile chosen while the engine was starting again was taken for a downloader that didn't work, and
    a good new one was gone back from.
  - Films on their way are asked for again once the engine is back. One still being followed said "That didn't
    work" of a download that was carrying on.
  - A film being converted when the engine stopped no longer says "Converting… 42%" for good.
  - Update the Downloader, in the alert that a song couldn't be downloaded, asks once that alert has gone.
  - Import Playlists: Carry On is off while a download is being queued. With Stop after it, the page stayed busy.
  - What an Add a Device that failed had said goes when it's pressed again.

2026-12-25. **Six small things for the music.**
  - **Pause Downloads**, on the Downloads page beside Cancel Waiting…, for a film night: the song or video
    downloading finishes and the rest wait for Resume, which stays on the page while they're paused, with
    nothing waiting too. Songs, videos and the 256 swap; what comes from a torrent carries on, and the button's
    help says so. `queue.pause` was in the engine from the start and the app never called it. It holds
    downloads only now: it held everything, so an Edit Details or a Delete would have waited for Resume as well.
    `queue.status` says `paused` before a refusal or a hold, which would have promised to carry on by itself.
  - **Find Missing Covers**, in Settings under Find Missing Lyrics: each song with no cover, or only a picture out
    of a video, is given its album's own. The engine's plan for it (`artwork`, `missing`) was there and the app
    never ran it. Undo beside what it found puts them all back. A cover the owner chose by hand in Edit Details
    is left (`browse.owner_covers`): one that isn't square was taken for a video's picture.
  - **Edit → Undo (⌘Z) after Edit Details**, and after Karaoke saved a song's lyrics: the file as it was before,
    its names, cover, lyrics and place in the library (`journal.undo` of that edit's batch). The Edit Details
    window says so at the bottom. Several are taken back newest first. One that can't be is said, in plain words,
    and if trying again may help it's offered again. No Redo.
  - **Songs dragged onto a playlist in the sidebar** go at its end, from any list, as Add to Playlist puts them (it
    asks first about ones already there). The playlist they'd go in is marked while they're over it. Known by the
    file each row carries already, or the ids a line of the Downloads page does; only the playlist changes.
  - **How much room songs set aside take** is said in Settings → Downloads, under the library's folder: the old
    copies a better one replaced and the downloads deleted but kept, all in `_Replaced` (`library.set_aside`).
    Only said: nothing clears it, and there's no line with nothing in it.
  - **A shorter silence between two songs of the library.** A song's file was read from the disk only as it started:
    measured on this Mac's spinning disk with made-up songs (AAC and MP3), the silence before one that hadn't
    been read lately was 0.3 to 1.7 seconds, 0.8 as a rule (26 times). The next song's file is read once in the last
    half minute of the one before it now (`ReadAhead`), and it's 0.2, the player's own (13 times of 13). Nothing is
    kept by the app: macOS holds what was read. A song chosen by hand starts as it did.

2026-12-25. **Import Playlists: each song is on its line as it's found, and Stop keeps them.** The lines waited
for fifty at a time, two minutes or more, so Stop at 17 of 40 left all forty waiting to be looked for, though
the page says what's been found is kept. The engine's `import.progress` carries each song's answer now
(`found`), for a child's profile as its answer has it.

2026-12-25. **A folder copied in: how it ended is said whole.** With a song that couldn't be copied listed
under it, the words above were cut to one line. While the copying goes on the page has a folder, not the
check that says it's done. Read again with Try Again, it said "1 you have already" when nine had come: the
engine counts those settled the time before too (`already`).

2026-12-25. **Paste a List says once that nothing was found** by a name. Every such line said it twice.

2026-12-25. For whoever looks at the app: the unseen copy starts silent (a made-up film was heard on the Mac)
and never takes the whole screen. New steps: `rightclick=`, `nextsong`, `savevideo`, `importfolder=` and
`importcopy`; `click=` reaches a sheet, and `subs=` a plugin's subtitles.

2026-12-25. **Songs let go of anywhere on a row of the sidebar are taken.** Only the middle 16 of a row's 28
points took them, a playlist's and Music's own alike, though the mark goes across the whole row: let go near
its edge, they went nowhere.

2026-12-25. For whoever looks at the app: more steps in the unseen copy. `dragover=` holds songs over a spot of
the window as a hand does, and `letgo` drops them; `menu=<row>|<item>` chooses from a song's menu; `fill=`
types in a sheet's box; `gaps` writes out the silence between two songs by the player's own clock (0.19 s,
fifteen times of sixteen, on made-up songs put out of the Mac's memory first); `undo` says the Edit menu's words.

2026-12-25. **A season that's been watched offers Mark Season 1 as Not Watched** in an episode's menu, as a
card's menu does. It went on offering Mark Season 1 as Watched, which did nothing.

2026-12-25. **Settings stays where it was after Update the Downloader** and Go Back to the One Before. The engine
starts again and every page is made anew, and Settings came back at the top of Downloads, with the
downloader's own row far out of sight.

2026-12-25. **A short film carries on from where it was left, up to nine tenths of it.** Its last minute and a half
was taken for its end as well, so a film under fifteen minutes left there was in Continue Watching, part watched,
and opened at its beginning. Nine tenths is the owner's own mark, and now the only one. When the player shuts
itself at a film's end, and when it opens a stream again that stopped part way, are as they were.

2026-12-25. **In a child's profile kept to some ratings, the calendar looks again when a rating is ticked.** It
asked how its films are rated only just after reading a month, or the Watchlist's days, so with those read
already the films newly allowed stayed away, on General and on Watchlisted.
  - So does an actor's page, left open while a rating is ticked in Settings (2026-12-26).
  - A series' page looks through its season once, not twice, for Play All and Download Season.

2026-12-26. **The engine heeds being told to stop every time, and only once.**
  - A SIGTERM that came just as the engine went back to waiting for the app, or that macOS handed to another of its
    threads, wasn't acted on until the app next said something: about one stop in a hundred, and what made
    `test_sigterm_shuts_down_cleanly` fail now and then. The loop's own thread is told again until it has heard.
  - A second one while it was already stopping (the Mac shutting down tells every program, the engine whose app has just
    closed it too) cut the stopping short, the last of the watching unsaved. It changes nothing now.
  - Told to stop with no library open, it stops its films, its conversion and its sharing too, and keeps their records; it
    left at once before, all of that skipped.

2026-12-26. **When the library can't be opened, the app says your devices can't sync until it can** (only where syncing is
on). Settings, where Sync says how it is, can't be reached then.

2026-12-26. **A card in Continue Watching or Recently Watched loses its bar once it's marked watched.** It kept it, under
the green check, since the bar went by where the film was left and not by what's watched. And a series between episodes
in Continue Watching says its name when the pointer rests on it, no longer the episode that's been watched.

2026-12-26. **A series carried on with after its next episode was marked watched by hand plays the first one not watched.**
Off the Watchlist, where a series has no new episodes by the records, there was nothing to carry on with, and a click on
its card opened its page.

2026-12-26. **Downloads can use your own sign-in when the service asks for one** (the owner: "Build the sign-in", after
five songs waited more than a day behind "Sign in to confirm you're not a bot"). Settings → Downloads → Sign-In for
Downloads: choose a browser that's signed in to the music service, with any account. It's the way in built for Premium
on 7 December, opened to every account; that one still gets songs at 256 kbps, and the owner's own playlists are read
with either.
  - Downloads go without an account as before. When the service asks for a sign-in, the same song is asked for again
    with the owner's after the usual gap, and so is every one after it for six hours; then one goes without it again.
    So the account is used only while it's wanted: the service can limit one that's used to download a lot, and
    Settings says so. The pace and the day's limit are the same signed in.
  - The sign-in is read from the browser each time by yt-dlp, and nothing of it is copied, kept or logged. Only the
    queue's own work uses it: never a song played or searched for, and never SoundCloud.
  - Turned away signed in as well, told to slow down (HTTP 429), or with a sign-in that can't be read, downloads rest as
    before, and say why. Checking a sign-in in Settings ends a rest that was waiting for one, and checking another
    browser's ends one that came with a sign-in given. A sign-in the last check couldn't use isn't tried.
  - A song the service only asked a sign-in for no longer counts towards the day's limit: nothing of it was fetched.
  - A sign-in that can't be read stops a run of lyrics too, and keeps its songs waiting: it's never taken for songs
    with nothing to hear in them.
  - The Downloads page says when it's a sign-in the service wants, with a button to where it's set up.

2026-12-26. **Downloads: Try Now, and how long the list takes** (the owner: "try to improve the download aspect as much
as possible").
  - While downloads rest because the service wants to know who's asking, the Downloads page has Try Now: the next one is
    asked for at once. If it comes, the rest follow; turned away again, they rest until the same time as before, so a try
    costs nothing. One in ten minutes (`queue.try_now`). It isn't there after "too many requests", which only time ends.
  - The Mac is kept awake through a rest or a wait of up to three hours while something is waiting, as it is while the
    queue downloads. One that sleeps when it's left idle slept through it, and the list stood still until somebody came
    back. Not through the six-hour rest, nor most of a day at the daily limit, nor while the drive is full or songs
    keep failing the same way: those waits follow one another until something changes.
  - "40 downloads on the way · about an hour to go": reckoned from the pace and the day's limit (`time_left_s`).

2026-12-26. **Turned away, downloads try again after an hour, then three, then six**, and from an hour again once a song
has come. It was six hours every time. On 25 December a try made eleven minutes into one of those brought three songs.

2026-12-26. **Forward 30 Seconds near a film's end no longer leaves it standing still.** The button lands on the next
keyframe after the place it goes to, and past a film's last one there's none: the player paused itself there, neither
at its end nor playing, until Play was pressed twice. In the last minute it goes to the very place now, and never past
the last second, as the arrows do (`FilmSkip`).
  - **How far the skip buttons go was measured, and left as it is.** On a made-up film with a keyframe every 10 seconds,
    a press of 10 went 10 to 19 seconds, and two went 25 to 35. To the very place costs 0.1 to 0.25 s more in a 1080p
    file and 0.8 s in a 4K one; from a web address a place not read yet waits for the film from the keyframe before it:
    4.6 to 7.6 s, not about one, on a line one and a half times the film's speed.
    (The arrows and the bar have always gone to the very place.)
  - For whoever looks at the app: `skip=` moves the open film and writes out how far it went and how long until it
    played on.

2026-12-26. **Three small things found by looking at every page:**
  - With no plugin that lists channels, Video Finder's Explore said "Loading…" for good, and Home's Recommended Channels
    "Finding channels…". Both say what's missing and where to add it (`PluginLists`).
  - Sentences in Settings, Downloads, Find and the guide named places the sidebar hasn't had since October ("Discover →
    Downloads", "Library → Videos"). They name the pages as they are now, and the choice of where downloads go says "The
    Downloads page", not "Discover Downloads".
  - A click in the sidebar with nothing open over that page no longer draws about twenty cards of the other pages again:
    each page kept reads what's open over it, and an empty trail was emptied at every click.

2026-12-26. **A long list of downloads costs next to nothing while it waits.** The app asked for all of it every second:
390 kB a time for a thousand songs, which take three or four days. It's told only what has changed (`queue.downloads`'s
`mark` and `seen`; `DownloadsSince` in the Kit): how far the one under way has got, or the list again when a song starts,
arrives or fails. While all of it waits (the service's rest, the day's limit, Pause) it asks every five seconds.

2026-12-27. **A song the service turns away goes behind the others.** Asked who's asking, the queue rests and then asks for
one download: the same one each time. On the owner's list that was one song, turned away on three days running, with four
behind it that were never asked for, though others had come within a minute of a refusal. Now a different one is asked for
at the end of each rest (and by Try Now), as many requests as before and no more; the ones turned away are asked for
again after the others, the one longest ago first, and before the 256 swap's songs once one of those has come. Turned
away again though another has come since, it's that song's own trouble: the try is counted, and at the fifth it ends as
not downloaded, saying a sign-in may bring it (`TURNED_AWAY` in `queue`). The same while the sign-in set up can't be
read; and a sign-in just checked gives each its place back. Told that it's too many requests (HTTP 429), nothing
changes: any song would be. Checked with a thousand pretend songs, thirty of them always turned away: the queue used to
stop for good at the first of them.

2026-12-27. **Songs from SoundCloud go on while the service rests.** When the service turned this computer away, every
download waited for hours, SoundCloud's too, though SoundCloud was never asked. They go on now, at the usual pace, and
wait only for what any download waits for: Pause, the day's limit, a full drive, the queue's own hold. Nothing that
happens to one changes the service's rest, how long the next is, or which song is asked for after it. Downloads says so
under the reason ("Songs from SoundCloud go on meanwhile."; `soundcloud_goes_on` in `queue.status`). Found on the way,
and mended:
  - SoundCloud turning two songs away in a row rested every download for half an hour, and three stopped them for six,
    as if the service had. Now each is tried again in a quarter of an hour, and three in a row are held for an hour, as
    songs that fail alike are.
  - A song from SoundCloud that arrived between two of the service's refusals started their count again.
  - While look-ups wait for half an hour (three in a row not answered), a song from SoundCloud was taken for one the
    service had turned away. It waits with them, its try not counted, nor in the day's limit.

2026-12-27, evening. **The sign-in for downloads, used for real, and its menu put right.** With the owner's browser
chosen, the songs that had been turned away since Christmas Day came in, one after another. Until a browser is chosen,
the menu now says "Choose a Browser": it stood at Safari, the first of the list, with nothing in use, and the owner took
it that downloads were going through Safari. The engine's log says which browser was tried and how it went, by its name
alone.

2026-12-27, evening. **A download dragged onto Songs moves there again** (the owner: "now i cant even drag them to
songs"). Since 10 October a line of the Downloads page has carried its song's file as well, for the Finder, as macOS's
promise of a copy; and beside a promise, macOS gives SwiftUI's drop nothing else that's carried. So Songs, the other
lists under Music, Downloads and the playlists took the drop with an empty list, and nothing moved or was said. The drag
is now marked with a kind of the app's own and remembered as it begins (`CarriedDownloads`); the Finder is still only
promised a copy (a plain file would have let it take the library's own). Several picked lines dropped on a playlist all
go in, too. The right-click item is now "Move to Songs" (or Music Videos), first after the ones that play: as "Move to
Library", further down, the owner couldn't find it. For whoever looks at the app: `pull=700x255@100x84` in the unseen
copy begins a real drag from a page SwiftUI draws and holds it over a spot, for `letgo`; `dragover` had only tried the
song lists, which AppKit draws and which make no promise.

2026-12-27, night. **Clicks that did nothing and said nothing.** After the drag above, every other thing the owner
does by hand was read through for the same fault, and the everyday ones were done in the unseen copy, looking each
time at what had really changed. Hearts, playlists (made, renamed, reordered, taken from, deleted), Delete from
Library and its Undo, and Edit Details all did what they say. Put right:

- A link into Settings (the profile's name under the sidebar, Open Settings… for Spotify, for Last.fm and in Anime
  Finder) went nowhere when Settings had last been sent to that same part: each now goes there every time
  (`OpenSettings(at:)`).
- A downloaded video can be dropped on Music Videos, which took none; a song dropped there is told it holds only videos,
  and anything that can't go in Favourites or a playlist says why (macOS takes a drop before the row can turn it away,
  so it isn't seen to go back). Any song dropped on Favourites gets its heart, a download as well as moving in: it
  wasn't in that list otherwise. With "All Library" chosen, where there's nothing to move, the other rows take none.
- Next is greyed out when nothing follows, and Play, Next and Previous in the Controls menu when nothing is playing.
- Karaoke on a video with no artist's name (a trailer) says that's why nothing can be found.
- Sign Out (Spotify), Forget (Last.fm, the sign-in for downloads), Remove the Key (TMDB) and Get It (a film on a
  device) say so when the engine refuses. The screen went back as though never pressed.
- The arrow at the end of a row on Home shows that it's looking, and says so when nothing more came; and ⌘R on a list
  that couldn't be read again says it's as it was before (`MediaList.notRefreshed`), and it's read again by itself once
  the internet is back.
- In the film player: S with no subtitles, Clearer Voices ticked on a film in stereo, and a chosen subtitle file that
  can't be read each say why nothing changed.
- The "Other" boxes for how many songs (the guide's, Find's) both take 600 as the 500 they're kept to, and say what to
  type for anything that isn't a number.
- An artist's album clicked while another is opening is the one that opens; Try Again on a Finder shows it's asking; and
  a song put in the library by hand, which has no mark to be remembered by, has Add to Favourites and Add to Playlist
  greyed out.
- The words named places that aren't there: "Review" for the songs copied in under their own names is the sidebar's
  Not Identified Yet, and the count at the foot of the sidebar is that page's own (it was the engine's of source files
  still to be decided, 103 beside the page's 110); "Settings → Downloads" is Settings → Plugins → Downloads; Music
  Videos is headed by its own name.
- Download on a second way to play a film or episode that's still arriving said nothing and fetched both, the second put
  beside the first as "… (2)": nothing more is begun, and it's said which to stop first (`KeepTurns.arriving`), as on the
  tablets, and a way that had failed is let go of as another begins, so it can't come back beside it. Only a way that's really begun is the usual one from then on.
- Mark as Watched on a series with no episode out yet said it had marked every one. It says nothing was; and one
  announced with none listed at all, which was said to be a matter of trying again in a moment, says the same.
- Paste a List counted a series with no episode out yet as marked, and took its line out of the box. The line stays now,
  saying why, and it's counted apart (`PastedList.NotMarked`), one with none listed at all too. A series nothing was
  marked of (that kind, or one whose episodes couldn't be read) had its name kept as a watched one's is, so it would
  never be recommended and stayed on the calendar, with no mark to take off: only what's watched keeps its name.
- A poster, a photo or a song's picture there was no answer for (the Mac just awake, its Wi-Fi not up yet) stayed a
  plain tile for as long as its page was kept, which is until the app quits. Those that were missed, and only those, are
  asked for again when the internet is back, at ⌘R, and as the app comes forward (`PictureTurns`, as on the iPad); one
  its server says isn't there isn't, but a server that's too busy (429) or waited too long (408) hasn't said that. The
  Warm Look's colours at the top go plain while a slow cover comes, where they were the last song's. A song's picture
  from the web is tried three times, as a poster is, and fetched before it takes its turn: four that stalled held up
  every cover for 20 seconds, the library's own too.
- In the browser window: a page's own Download link did nothing and said nothing, and says now where Download is; Search
  Again says what it found, or that nothing more was; and a page WebKit lets go of twice in a minute, left white, says it
  stopped (the first time it's loaded again, as before).
- Settings → Plugins: Put Back the App's Own Plugins says which it put back, or that none was missing. Settings → Player
  said a film stays on its last frame when it ends; the player has shut there since 2026-10-15. What Was Watched, on
  Another Day says when a day's copy couldn't be read (its button was only greyed out), and Copy, for Spotify's address,
  says Copied.
- A film clicked on the calendar's General shows a spinner while its page is found; of two clicked, the second opens.
- Several songs dragged onto a playlist together go in as their list had them (`DraggedSongs.ordered`): macOS hands them
  over in whatever order it has them ready, and they went in either way round.

**A check of the everyday clicks, before every new Mac app** (`scripts/check_clicks.py`, about a minute and a half): on
a library of test tones, in a copy of the app that isn't seen, fourteen things are done by made-up drags and clicks
(downloads moved into the library and back, playlists, hearts, a new order, Delete from Library and its Undo), and after
each the library's own records are read. No test opened the app until now, so a drag that did nothing passed them all.
It found the songs' order above the first time it was run, and the version with the dead drag fails eleven of them.

For whoever looks at the app: `answer=<button>` in the unseen copy presses a button of macOS's own question, and
`menu=` goes into an inner menu (`menu=0|Add to Playlist > Test`); `refresh` is ⌘R.

2026-12-28, morning. **What's typed stays as it was typed, and four small things the tablets' look turned up here too.**

- macOS corrected the spelling of whatever was typed in the app: a name put right in Edit Details, a search in any
  Finder or the song list, a title in Paste a List, a playlist's or a profile's name. What's typed here is names, links
  and codes, so it's off in every box, said once where the window, a page or the browser window begins
  (`typedAsTyped`), and so in the sheets they open. The owner's own text replacements in macOS still work.
- **Try Again beside a plugin that couldn't answer while others did** (a film's or an episode's ways to play; only a page
  with nothing to play had one). The ways here stay until the new answer is; then nothing that's shown moves, what's new
  comes after it, and a plugin that still can't be asked keeps what it gave (`WaysComing.again`,
  `StreamsAnswer.keeping`). An episode clicked again, with no way found and not everybody heard, is asked about again.
  Every Try Again here gives a plugin that was slow lately its whole time (`addon.streams`'s `again`): it was given two
  seconds for five minutes, so one that needed three failed at every press.
- **Download Season and Play All no longer say "None of your plugins has it" when some couldn't be asked**
  (`SeasonDownload.said`'s `unasked`): they say so, to try again, and a second press asks again. A plugin that answers
  that it has none (an HTTP 404 or 410) hasn't failed: the page said its "error", and offered to ask it again, and a
  search that found nothing said the same instead of "Nothing was found".
- **A series only TMDB has episodes for is read as any other** (`AppModel.episodesToRead`, as the video apps have had
  since 23 December): its episodes were on its page alone, so it had no "+N", no day on the calendar and no next
  episode, and its card's Mark as Watched said to try again, for ever.
- **A series' page never writes down what isn't the series' own.** With a plugin out of reach it showed TMDB's episodes,
  or only those on this Mac, and took them for all there is: TMDB numbers some series otherwise, and the last one
  downloaded, once watched, gave the whole series its green check, until the next reading. Now what was last read shows
  if there is any, else those, and nothing is noted. The engine says when no plugin has a title (`has_none`), which
  isn't the same as one not answering. While the episodes shown are TMDB's for want of the plugin's, the page says so,
  with Try Again, and marks none of them; and with none to show, it says why.
- **A series' episodes are from the first plugin that lists any** (`addon.details`): one that had the series' name and no
  episodes hid them, and with the plugin that has them out of reach it was taken for the whole answer
  (`episodes_unasked` now says so). Mark as Watched on a series nobody has says that, not to try again. A plugin that
  hasn't answered for a week (`PluginAnswers`) holds none of this up.
- **A series' page showing only the episodes on this Mac goes on by all of them, wherever they're known.** Next Episode
  went to the next one here, past any between; and Mark Every Episode Before This marked only those showing. Now both go
  by the list last read; with none read, marking several at once isn't offered. Try Again leaves the season showing and
  the episode chosen as they were (`MediaDetails.keeping`).
- **What's in a Movies folder of the owner's own choosing is found every time the app starts.** The first look could go to
  the Mac's own Movies folder, before the engine had said another was chosen, and nothing looked again until
  Movies/Series was opened: a series' page showed none of its episodes as downloaded. And **a series' page knows at once
  when one of its files has gone**: moved to the Trash from that page, it stayed "Downloaded" there with a Play that
  couldn't; one deleted in the Finder goes when the app comes forward, or the page is opened. Played before that, it's
  said to have gone, where the player said only that it couldn't be opened.
- **A page left open doesn't grow old.** With the app open for days, a series' page kept the episodes it was opened with:
  an episode out since wasn't on it with "+1" on the series' card, and Next Episode knew of none after. Now it takes the
  list as soon as the series is read again anywhere, and asks for it when it's come back to after six hours; the ways to
  play are asked for again after ten minutes (their addresses don't last), and a channel's videos after an hour: when the
  app comes forward, at Back, and once a film over the page is shut, never while it plays. What's showing stays until the
  new has come, with the season and the episode chosen (`MediaDetails.isOld`). Every way to play stays in its place, as
  its plugin has it now, with what's new after them, and one being downloaded keeps its line (`WaysComing.again`; Try
  Again beside them put them in the plugins' newest order, under the mouse).
- **A downloaded season plays on without the internet.** An episode opened from its card in Movies/Series, or from
  Continue Watching, had no Next Episode or Previous Episode when the plugins couldn't be reached, and the one after it,
  here too, didn't follow it. The series is now gone on through as it was last read, or else by the episodes on this Mac
  (`NextEpisode.list`), and asked for again at each episode until it can be read, so nothing is passed over once the
  internet is back. As it was last read, it's there at once: until now a slow plugin kept both buttons away until it
  had answered, and was asked at every episode.
- **An episode asked for that isn't on this Mac is said not to be.** With the plugins out of reach a series' page lists only
  the ones here, and Next Episode, or a click in the calendar, on another one opened it with nothing chosen and nothing
  said. The page is read again first, and goes to that episode once it's listed, unless another has been chosen.
- **⌘R reads the page that's open**, a title's, a channel's or a genre's, not only the list under it.
- The calendar asks for the days of the Watchlist's films again when the internet comes back, as it did for a month's
  releases.
- What's kept of a downloaded series' episodes isn't lost when a plugin answers with its name alone, and an episode of
  Kitsu's made up from its file's name has the id Kitsu gives it.
- More, under the words about an artist, is there only when there's more to read.
- A title's page with no picture behind it has no film symbol in the middle of its words.
- The films on the owner's devices are lined up by their pictures: what's under one is one line, or three.

For whoever looks at the app: `boxes` in the unseen copy names every box that can be typed in, and whether macOS would
change what's typed there.

**A playlist copied to another profile waits until it really has been copied.** It was taken off the waiting list before
the copying began, so one the engine stopped in the middle of, or whose drive wasn't there that day, was lost, with an
empty playlist left behind. It's tried again when that profile is next opened, into the playlist already made for it, three
times at most; then it says to copy it once more, and the empty one goes (`PendingShare.afterFailing`). A profile chosen
in the middle of it no longer shows the last one's playlists until its own are read.

2026-12-28, afternoon. **None is said only once everybody asked has answered.** The same rule, for what the plugins and TMDB are asked:
- **The film player**, with no other way to play a film: "No other way to play it was found." was also said when a plugin couldn't be asked. It says so now, with Try Again beside Back, which asks once more, a slow plugin given its whole time (`FilmStart.noOther`, `Stuck.unsure`). Where its own words say to check the internet and try again, Try Again plays the way that didn't start once more; there was only Back (`FilmStart.triesTheSameAgain`).
- **A Finder's search**: with TMDB not answering, or one of the app's own plugins with such titles never read, it was "Nothing was found". It says which (`NothingFound`), and Try Again reads that plugin first. TMDB's failure was dropped until now.
- **Home**: a Recommended row with some of its lists not answering and nothing new in the rest said "Nothing new to suggest just now." It's said that some couldn't be read, the row is asked for again, and a row read again keeps its cards while any would show. A row whose plugin hasn't been read yet says that, not that none of them gives the list, and comes by itself once it has.
- **A child's profile**: with TMDB away, Home's rows said "Loading…" for as long as it was, and a person's page only turned a spinner; once it had been asked in vain, both, and Movies/Series, said nothing there was rated. They say that TMDB couldn't be asked. Which titles it gave no answer about, and of what, is known title by title (`FactsUnknown`): the last answer, about any other title, used to clear the reason. Each is asked about again after ten minutes, not only the first.
- **Paste a List**: a line left out because TMDB couldn't say what it's rated, or with TMDB asked and not answering, says it couldn't be looked for.
- **A series in the Movies folder with no page**: "None of your plugins has a series of this name" was said while they were being asked, when they couldn't be, and for a week after only some of them had answered. Each is said as it is, with Try Again, or Open Its Page once it's found (`KeptTitles.whyFilesOnly`). One that couldn't be asked about is looked for again an hour later, or with the internet back.
- **The app's own plugins**: one that couldn't be read at a first start stayed missing until the app was opened again, and Anime Finder said no plugin lists anime. The engine says which kinds of list aren't read yet (`unread`, with every answer that gives the list), and `addon.list` with `again` asks for them at once: Try Again, ⌘R, and by itself when the internet is back. A plugin taken out meanwhile stays out, and doesn't wait for the one being read. And with the app's own unread at a first start, one plugin the owner added kept the first three out for good.
- **A film's page** with nothing to play it, while the app's own plugin with films to play hasn't been read, says that, with Try Again, which reads it too; so does the film player.
- Put Back in Settings → Plugins, and adding a plugin, give a slow one its whole time too.
- An artist's page no longer says the service lists no songs for them under the reason they couldn't be had.

2026-12-28, midday. **Nothing is said to be empty before it's been looked at.**

- **Try Again on a film's download whose plugin address had run out** asked the plugin for a new one with nothing to see, for as long as the plugin took. A second click could fetch the film twice, its ✕ was undone when the answer came, and one still being asked about when another profile was chosen began in that profile's Downloads. Its row now says "Finding it…" at once, its ✕ ends it, and it's remembered meanwhile.
- **Settings' lists** (Deleted Items, the days' copies of what was watched, the paired devices) said there was nothing in them until the engine had answered, and for good when it couldn't. They say "Looking…", and "This couldn't be read just now." with Try Again (`ListAsked`).
- **Home's new videos** said "Nothing new was found." when no channel could be asked, or when every new one had been watched already. Each is said as it is. The row of the ones not watched yet looks again when a channel is followed, as the other row did, and ⌘R reads the channels beside the series, not after all of them.
- **Edit Details** showed an empty lyrics box when a song's lyrics couldn't be read, as if it had none. It says so, and leaves them as they are.

2026-12-28, afternoon. **What the music half said that wasn't so, or didn't say.**

- **A profile's import that was cut short** put its songs in the folder and in no list, and the next import brought every one of them in a second time, though the app said what was here already would be left out. Each song is in the library's list as it lands now, songs left by an earlier import are recognised, and an import that ends part way says how many came in.
- **Find Missing Lyrics and Find Missing Covers** went on in the queue when the app was closed, but Settings had forgotten them when it was opened again: no progress, no Undo, and a second press put every song in the queue twice. They're shown again, with their Undo, and a second run leaves out what the first has still to do.
- **"12 have none to be found"** counted songs nobody could be asked about just now, and songs left alone because their lyrics had been set meanwhile. Each is said apart.
- **Import Playlists:** a song whose download had failed was "already on its way", so it was left out of the download and never came. It's offered again, and takes the failed one's place in Downloads. One song whose search couldn't be read stopped the whole import, at the same song each time Carry On was pressed; it's "Not looked for yet" now, and Carry On looks for it again (three in a row still stop it).
- **Import as a Playlist…** did nothing while another playlist was being imported. It's greyed out then, and says why.
- **Copy to Profile** refused the whole playlist if one of its songs had been deleted since, and said nothing of a song that couldn't be copied. The rest are copied, and both are said.
- **Delete from Library** with several songs picked stopped at the first that was refused, leaving the ones after it with no word. The others go, and what's left is counted.
- **Download Automatically, and an import,** said the songs were on their way before the queue had taken them.
- **Edit Details' Cancel** while a change was being saved closed the window, and the change was made all the same, or failed with nothing said. It says Close then, and a failure after it is told.
- **Karaoke** put what came of one song's lyrics under the next song. "Duplicates removed" was said before they were.
- **Switching to another profile** while an export, an import, or anything else that can't carry on by itself was under way stopped it part way with nothing said. It's asked first.

2026-12-28, afternoon. **What the home sync said that wasn't so.**

- **A pairing the Mac couldn't save** (a full disk) used up the code, told the device nothing, and Settings said the device was paired. The device is told why, the code still works, and Settings says nothing of it. A code taken off the screen meanwhile isn't put back, and one whose pairing is still being saved isn't taken for one that ran out.
- **Two devices of one kind** (two televisions) hid each other's films from On Your Devices: only the list said last was shown, so nine films went whenever the other television synced. Each one's are shown, whether or not they have a film in common.
- **A Movies folder on a disk that isn't connected** was an empty one to a video app, the Mac offered films that were on that disk as "not on this Mac yet", and a device sent a whole film before it was refused. All three say the disk isn't connected, or offer nothing. A film being fetched when the disk goes away is told to wait, not that it's gone, so what had arrived of it is kept.
- **Get It** was taken while sharing was off, with no room, or with that disk away, and waited for ever. It says why it can't, and a film being waited for can be let go (right-click, Don't Get It).
- **No room for a film** names the film, so the device's owner knows which.
- **After Update the Downloader** the new engine wasn't given the profiles, so a child's ratings changed since didn't reach a device until the app was opened again.
- **A profile's watching the engine couldn't take** was dropped with nothing said, and for a profile that isn't open it wasn't tried again. It's tried again, and Settings → Sync says why.
- When a device last synced not being saved (a full disk) ended a phone's whole sync. It doesn't now.

2026-12-28, evening. **Clicks that did nothing, or not what they said.**

- **Play Next, Add to Queue and Music Finder's Queue** did nothing once the last song had played to its end, and Play then played that last song again. What's added plays now (`PlayQueue.ranOut`), and the last song goes to Played Already as the queue ends, not when another song starts.
- **A new cover chosen in Edit Details** didn't show, nor the old one after Undo, until the page had been left: its file has the same name. Every place that shows a cover reads it again (`Covers.changes`), and the old one stays until the new one has been read.
- **Deleting the song that's playing** stopped the music and emptied Up Next. The next song plays, or waits paused if it was paused.
- **Deleting a song while another is downloading** waits for that one to finish, and nothing said so; deleted again meanwhile, it ended in "The file has moved or changed since the plan". It's said, and asked for once.
- **Raising Downloads per day** didn't start the downloads the old limit had stopped: they waited for the next day. They go on at once, and a queue that's running obeys a changed limit (`settings.set`). Two quick clicks on its arrows count as two.
- **A download to be tried again by itself** (no internet, say) said "Waiting its turn…". It says it'll be tried again, and why it didn't come.
- **"N downloads didn't arrive" and Try All Again** left out the songs that ended for a reason of their own (another length, say). Both have them all (`queue.retry`).
- **After Update the Downloader** the songs that had failed still said it might need updating. They're asked for again.
- **A quick second click** on Try Again, or on a download's ✕, said "That didn't work", after it had.
- **Move To on a film with a copy beside it** (its converted one) moved one of the two.
- **The URL page** said "Starting…" for good of a download that had been stopped, and Download pressed again for another folder did nothing. It says where the first is going, and how to change it.
- **A folder on a disk that isn't connected** was said to have nothing in it: Videos → 18+, Channel's downloaded videos and Home's row of them say what Movies/Series does.
- **"Everything found here has been watched"** was said with the Watched switch off of titles left out for their language, or by a child's ratings. It's said only when they have been.
- The 256 swap said it was waiting for the sign-in when downloads were paused. "Nothing to do (not on youtube music)." is a sentence. Customise Sidebar's Move Up and Move Down go past a row a child's profile hasn't. Home's rows whose plugin is out of reach keep their places when another is dragged. Channels followed that couldn't be read as the app opened are asked for again.

2026-12-28, evening, later. **Twenty-one more of the same**, found by two more readings of the app.

- **⌘F and the magnifying glass** opened the library's search bar over Home, Settings, the Calendar and every Finder, where what was typed searched nothing. Over a page of the library's songs it's as it was. On a page with a search box of its own the cursor goes in that, and from any other page it's Songs, with the cursor in its bar (`PageSearch`). The Artists page has its own box, and the library's search doesn't narrow it any more.
- **A video saved from the browser window** whose site doesn't say how big it is was kept as finished after its first 8 MB when a page fetched it. It's asked for to its end. One the window downloads whole shows how much has come, not a line that stands still.
- **Stop, on a film that had all come and was being put in its folder,** took it off the page, and it turned up there. It's said that it's kept (`finishing`, from `stream.stop` and `torrent.stop_keeping`).
- **Quitting, choosing another library, and Reopen Now** stopped an export, an import or a film being converted part way with nothing said. They ask first, as switching to another profile does. macOS shutting down isn't held up. And where closing quits (no bear in the menu bar), the red button quits with the browser's window open too: the app stayed, with no window of its own.
- **Sync by Tapping** left its song in the player, and what was playing, with Up Next, was gone. It's put back, paused where it was.
- **The calendar** was an empty month when no series could be asked about. It says so, and asks again once the internet is back.
- **Every plugin taken out:** the pages said the lists couldn't be reached, and Settings said "Looking…". Both say what's so. Adding one that's in the list already says that it is.
- **Paste a List:** lines typed after Find These went from the box with the rest.
- **Songs put in the library's folder by hand** were left out of a playlist or Favourites without a word when picked with others.
- **A song and its video with the same id** on the music service: with one of them here, both were said to be.
- A playlist saved under another name was told under "That didn't work". Undo clicked twice in Deleted Items said the playlist couldn't be put back, after it had been. A song with no artist's name was said to have no video. Karaoke's answer was hidden by a note about the video. Look Up on the Artists page kept an older page for Back. An empty library's Albums said "No Results", and its Artists that none is called that. Discover on the Artists page, and the lyrics button in full screen, say when they couldn't be read. Import from Stremio said nothing had been watched when it couldn't open Stremio's storage.

2026-12-28, evening, last. Three more of the same, found while the tablet's lists were put right.

- **A list read again (⌘R) that came back with as many titles never showed them.** In a Finder kept to a language, or a child's profile kept to some ratings, each title waits for TMDB's word, and TMDB was asked again only when the *number* of titles changed: the page said "Looking through the list…" for good. It goes by what's in the list now (`MediaList.filled`), and so does the Recommended row on a title's page. Seen in a hidden copy with a made-up TMDB, before and after.
- **"Nothing here was first made in English"** was said of a list with a watched English film in it, left out only by the Watched switch. It says "Nothing here you haven't watched…" then, and says both reasons when a list is kept to a language and to ratings.
- **While TMDB is failing, a list stops where it is** instead of reading on to its end for titles that couldn't be shown (`FactsQueue.asksForMore`); it goes on once TMDB answers.

2026-12-28, night. **What writes the library, the first day with it, and finding new music:** seventeen more, from three readings.

- **An edit or a deletion that couldn't be done** was tried again for hours, as a download is, with Edit Details saying nothing meanwhile; and a deletion tried again when its song had gone already left it in the lists. It's tried twice, five seconds apart, and then says why. The song leaves (or changes in) the list as soon as its file has.
- **A new album name with a new cover** put the cover on the old album. It goes with the song.
- **Songs with no album** all showed the one picture kept in the folder they share. Each shows its own, on paired devices too, and a picture an earlier version left in that folder no longer goes with the last song to an album that isn't its own.
- **Timed lyrics with a line whose time can't be read** were saved, and that line was never shown. The line is named instead (`lyrics.trouble`). Lines with several times in front of them, a common way to write a chorus, are saved as one for each (`lyrics.each_time_a_line`).
- **A song's file is flushed to the disk before it takes its place** (`fileops._flush`): a power cut just after could leave an empty one.
- **A video that's downloaded already** was fetched again and kept beside itself as " (2)". It's said that it's here.
- **An export with no room for it** filled the disk and stopped. The room is checked first, and a folder that was left part made is named. **An import** takes the playlists, favourites and listening before the songs, so one cut short hasn't lost them; and one that ended part way shows what it did bring.
- **The 256 swap said it could be undone,** and nothing in the app did it. Settings → Song Quality has Undo, once it's over, and Stop while it's going (`queue.dismiss` `swap`, `queue.tally` `undone`).
- **A profile whose library's disk wasn't connected** shut everybody out: the other profiles were in Settings, which can't be reached from there. That page opens any of them.
- **A new library that couldn't be made** couldn't be made anywhere else either: the next folder chosen was "not a library", with a command for Terminal. It's made in the folder chosen, or in the Music folder (Make a New Library, once however often it's pressed, and always for the profile it was pressed for), and the page is in plain words.
- **The uninstaller** says which libraries it couldn't find, before it's told yes.
- **Several songs to delete, some refused:** how many is said. **The engine stopping in the middle of an edit or a deletion** was said to have failed, and it's finished when the library is next open: that's said.
- **Paste a List** left the lines it hadn't found without the headings they were under, so "Law & Order" under "Films:" was a series the next time. The headings stay (`PastedList.box`).
- **A child's profile** was given every explicit song of a playlist opened in Music Finder, to play and to download. Only clean ones (`import.playlist` `to_play`). Marking the profile that's open as a child's left the explicit songs already found on the pages: they go. A song with a clean version met after its explicit one was said to have none. An artist's songs left out are named, not "lists no songs for them", and Show More is there though some of a page were left out.
- **Sync by Tapping at the end of the song:** −5 s cleared every line, and a tap was a line at 0:00 (`TapTimes`). Repeat is off while it's used.
- **A song from an artist's Top Songs** had no lyrics: it's listed without its length, which tells published words apart. The player's is used.
- **What's New with the music service's answers unreadable** asked about every starting song in turn, for up to 25 minutes, then said none of them could be found. It stops after six in a row and says it isn't answering. Find does too when it had only one thing to ask, where it said there's no such artist.

2026-12-29. **The app left open for days, and every setting, menu and key:** fourteen, from two readings and a second reader's corrections.

- **A phone that synced while the library's drive was unplugged** lost its plays, hearts and listening for good (they were answered as taken), and was given a list with nothing in it. It's told the library isn't there, and keeps them (`sharing._must_be_here`).
- **A film that arrived with the Movies disk full or away** was forgotten, and what had arrived was deleted a day later. It stays in Downloads, saying so, and is put in its folder by Try Again or when the app is next opened (`keep_waits`), without its address being asked again or its season's others going first, and before it's converted, not after. One from a web address stays a month.
- **The internet going for two minutes** ended a film's download from a web address, and the address was blamed. Once some of it has come, it's waited for, twelve hours at most, its row says so, and the Mac may sleep meanwhile (`fetch.OFFLINE_WAIT_S`, `unreached`).
- **A video for a videos folder whose disk is full or away** was fetched whole five times, each counted towards the day. Nothing is fetched now, it says why, and the songs after it don't wait (`queue.no_room_for_videos`).
- **A film whose connection was lost while it played** could only be tried another way, or not at all. Try Again plays the same way from where it was (`FilmStart.lost`).
- **A film paused while it was being found** started another way by itself, aloud, when its own couldn't be played. It's only offered now (`FilmStart.startsAnother`).
- **A film from a disk that went away** stayed on its last picture. It says the disk isn't connected (`FilmStart.fileGone`).
- **Series read while this Mac's clock was ahead** weren't read again until that day came (`SeriesProgress.isDue`).
- **Bear Media's browser window** never got a space typed in a web page: it played and paused the music. Its keys are its page's now. In a sheet or a question, the space bar no longer plays the music either.
- **⌘← and ⌘→ while typing** changed the song. They move the cursor (`ArrowKeys.isFields`).
- **Settings… (⌘,) over a film** opened under it, unseen, and shutting the film came back to Settings. It's greyed out there.
- **Right-click, Play with several songs picked** played the list from the first of them. It plays those songs (`PickedSongs.toPlay`).
- **A profile's export** left eleven choices behind, with nothing said: the films' language, subtitles' size and box, Clearer Voices, lyrics timing themselves, where downloads go, the original language, the lists' columns, a Finder's Watched switch and the Music rows of the sidebar.
- **The sound's level and the videos' picture size** stayed the last profile's after a switch, until the app was reopened. And Settings says which things are the same for every profile (the plugins, song quality, upload speed, and where movies and videos are kept), as Remove beside a plugin does.

2026-12-29, morning. **Bringing a profile in, moving a film, converting, and downloads from web pages:** sixteen, from two readings and a second reader's corrections.

- **An import that met one file it couldn't read** stopped there, with the plugins and what's been watched left behind and nothing said of them. The file is passed over and named (`unread`); the records, the plugins and the watching come before the songs; what a stopped import had brought is shown under why it stopped, and Import is there again for the rest. The disk is looked at first, for all of it. The library's own followed channels and deleted playlists stay beside the export's, and followed channels and plugins that came show at once.
- **Import clicked twice** said an import was going already, in place of how it was going. The button and the tick-boxes wait.
- **An import from Stremio** marked watched again what had been marked Not Watched here since. It goes by a sync's rules (`Finished.take(imported:)`). A series whose last episode watched isn't in the plugin's list is counted among those that couldn't be matched, not passed over.
- **A row put on Home from one of TMDB's lists** asked a plugin's list by TMDB's name for the genre, which it hasn't, and showed the whole Popular list under it. It's asked by the list's own name ("Sci-Fi"), or says the lists have no such genre (`GenreChoice.asked`).
- **What Was Watched, on Another Day** counted every anime of Kitsu's as one title.
- **Move To, to another drive:** it takes minutes, and nothing said so; clicked again it copied the film twice, and the engine stopping left an empty file by the film's name. The row says "Moving to Videos…", nothing else is asked of the film meanwhile, quitting asks first, the room is looked at, and the name is given only once the copy is whole. A disk with no Trash is said to have none, in place of the computer's own words.
- **An undo that carried on where an earlier one stopped** counted what that one had taken back as songs changed since, and said what to type in Terminal.
- **A page whose video changes:** downloaded from twice within two days, the second was said to be downloaded already. Which video it was goes with it (`mark`).
- **Subtitles that are pictures** were dropped by a conversion with nothing said, and a film that needed nothing else was remade only to lose them. It's left as it is, or it's said. **A film that couldn't be read to its end** was called converted, cut short (looked for only in the kinds of file that say how long they are: a TV recording with its adverts cut out doesn't). **One with an odd number of dots across** was never converted. **The room** is looked at before a conversion, for both copies where the cache and the film's folder share a disk; a download that can't be converted for it is kept as it came, and says so.
- **Bear Media's browser window:** a stream's list with an empty byte range stopped the whole app; one that says "as many as there's time for" gave a single part, kept as the film. What's made is compared with how long the page says it is. A save that had all come as its window was shut is said to be kept.
- **A film opened from a disk that isn't there** said only that it couldn't be opened. It says the disk isn't connected.

2026-12-29, morning, later. **Channels' videos, and a child's mark taken off or put on:** four, from one reading, and one of the morning's said better.

- **A video left part way goes on from there whenever its turn comes**: by Next, or after the one before it, as it did when it was clicked. It began again, and ten seconds later an hour into a podcast was written over with the first seconds of it. One that took more than half a minute to be found lost its place too. Played as a song afterwards (Music Finder's, by the same id), it's a song again: it stayed a video until the app was opened again.
- **Download Both on a channel's video downloads both.** The song and the video have one id there: the video was never asked for, and its line gave the song's progress as its own. With the song in the library the video could not be asked for at all, and with only its sound playing Download Video said nothing of how it went.
- **A child's mark put on or taken off the profile in use changes its plugins at once**, and what was being downloaded in the Finder kept apart carries on when the mark goes. Both waited until the app was opened again.
- **A short video watched to its end is watched.** How far it had got was noted every ten seconds and never at its end, so one of a minute could stay part way through.
- **A channel with only short videos or live ones says so**, and so does one that's gone: both were told to check the internet connection.
- A row on Home by two genres, one of which its list hasn't got, names only that one.

**2026-12-29, 10:00. How the queue stands, quicker:** `queue.tally`, which the app asks as it opens since 28 December (is a run of Find Missing Lyrics or Covers still going?), took 25 seconds on the busy disk the first time the new version was opened, and the Downloads page waited behind it. It read every job there ever was, each with its plan. `queue.sqlite` has two more indexes now (`jobs_kind`, `jobs_batch_kind`), given to a queue made before them the first time it's opened for writing. Its version is the same, so an older engine opens it as before; if they can't be made (a full disk, another writer), it's only slower. The same answers on a copy of the owner's queue.

2026-12-29, midday. **Lyrics, playlists and Settings → Downloads:** twelve, from two readings and a second reader's corrections.

- **Karaoke and Find Timed Lyrics on a rip of a music video** took the album's timing and Karaoke saved it with the song, every line as early as the video's introduction is long. The app sent the file's own length as the official track's, which switched the check off. It says which song it is now, and the engine knows the rest, as Find Missing Lyrics does (`lyrics.find`'s `path`, `pipeline.lyrics_query`).
- **Wrong lyrics a song is only shown with can be taken away** (timed by ear, or found as it played). A song with none of its own had an empty box in Edit Details, "Empty the box to remove the lyrics" under it, and they were back at every play. They're in the box, which says what they are; emptied, the song has none until it's given some, or that's undone (`listening.refuse_lyrics`).
- **Times written `[01:23:45]`** were saved as timed and never lit up (`LRC.seconds`).
- **Karaoke said no lyrics were found** with the song's words on the screen. It says nothing timed was found.
- **Space held down in Sync by Tapping** timed a line at each repeat. It's one tap.
- **Lyrics that couldn't be looked up** are looked up again when the song is played again, however it is, as the panel says.
- **Play Next and Add to Queue did nothing** after a song whose file has gone was clicked with nothing else playing. They play.
- **Songs picked in a playlist** that then left it (deleted from the library, or taken off on a paired phone) left the highlight on the songs that moved up, and Remove from This Playlist, which asks nothing, took those (`PickedSongs.following`).
- **A folder this computer can only read** was taken for movies or videos, and each video was then fetched whole five times. It's refused in Settings, no video of the service's is fetched for one, and no device is asked to send a film to it (`config.is_read_only`).
- **A song that arrived while its playlist was in Deleted Items** was never in it once it was put back, nor was one put in it then.
- **A 256 swap stopped and started again is two**, and only the second could be undone. With it undone, or stopped before it had swapped a song, Settings says how the one before it stands, and that one can be undone too (`queue.tally`'s `earlier`).
- **Export Playlist left out music videos** saved in the library, saying their files had gone.

2026-12-29, afternoon. **Artists, covers and the day's limit:** four, from another reading.

- **Find Missing Covers gives a download its cover.** One that came without it (the internet dropped, or it was refused) was passed over at every run, since only a rip's cover was looked for, and the app said every song had its cover. It's found as it would have been when the song came: its album's, or a SoundCloud track's or a fan's upload's own picture (`plan_artwork`, `artwork_job`'s `video_id`).
- **An artist clicked in Mine keeps their songs on the left.** The service has no page for some of them (somebody who uploads their own, two artists together): it gives its nearest, whose name was then looked for in the library, which said "You have none of their songs yet." The page says it's the nearest that was found (`Library.whose`, `ArtistBrowser.nearestTo`).
- **The question before several downloads says what's left of the day's limit**, as Download Automatically and imports do once they've started. With the limit used up it said "It takes about 50 minutes" (`Guided.takes`).
- **A song deleted while its artist's page is open isn't "In your library" there any more**, and can be downloaded again (`ArtistSongs.after`).

2026-12-29, evening. **The film player, films from devices, and odd answers from outside:** from three more readings, and
from breaking good answers at random.

- **Play All plays from the files on this Mac.** Its first episode was fetched again though it was here, and with no plugin to be reached it wouldn't start at all. With every episode from there on here, no quality is asked for (`SeasonDownload.allHere`).
- **Play goes on after the moon's After This Episode.** It had paused on the episode's last picture, and Play did nothing: the next one is played now, as it would have been.
- **S puts on English subtitles marked `en-US`.** It took them for another language and put on the first in the file.
- **Next Episode leaves the film playing when the plugins can't be reached**, and says why over it. It shut the one being watched for a page with nothing to choose from (`NextEpisode.staysPlaying`, one rule with the paired video apps).
- **Why a film couldn't be converted can be read** on its card in Videos → Movies/Series. It was cut off after its first words.
- **A film whose length is never known shuts at its end.** It stood on its last picture for good, with the screen kept on, and showed the wheel while it was paused.
- **Get It shows how far the film has come, and that it's here.** The engine told the app nothing after the first moment, so the card said "Waiting" until its page was opened again, with the film already in the Movies folder.
- **A film that stopped coming says so.** With the app closed on the device half way, the card said "Arriving 43%" for two days. After two minutes with nothing new it's "43% here. Waiting for your iPad", and Don't Get It lets go of what had come (`sharing.device_films`'s `stopped`). One that's all here and being copied into the Movies folder, which can take longer, hasn't stopped.
- **A film half sent under one of a device's accounts goes on under another.** It was all sent again. The same film, to the byte, from the same kind of device is one upload now.
- **A phone player is still told of films whose disk isn't connected.** Its sync went well and left it none to choose from. What was there when the engine last looked is named, and one asked for meanwhile is refused with why. (After the engine has started again it knows nothing of them until the disk is back.)
- **An episode left part way is gone on with whichever way it's played.** With another episode played since, its place was
  known only for the one way it had been played: in another quality or from another plugin it started at 0:00, though
  its page said how far it had got. One watched to its end since, another way, starts at its beginning
  (`WatchHistory.left`; `PartWatched` keeps the seconds too).
- **Another way to play a film that stopped in its last tenth goes on from there.** Being watched by then, it could begin
  again at 0:00 (`FilmOpening.anotherWay`).
- **A series' card on Home goes on with an episode where it was left.** One begun some other day, with the one before it
  watched since, started again at 0:00 and its place went (`NextEpisode.startsWhereLeft`, as in the video apps).
- **A film that doesn't say how long it is isn't marked watched minutes in.** The player gives how much of it has been
  read so far; nine tenths of that is soon there on a slow connection, and the film was marked watched everywhere, its
  place let go of, and Next Episode offered (`FilmLength`, as in the video apps).
- **A film watched a second time was watched then.** Its mark kept the first day, so a Not Watched given on another device between the two took the mark off everywhere when it arrived (`Finished.playedAgain`). The paired video apps have the same rule to change.
- The bear in the menu bar says when syncing couldn't start. It said "Bear Media is starting…" for good.
- A web page or a stream that gives an absurd length or part number can't stop the app (`Int(bounded:)`,
  `Int(listed:)`; `BrokenAnswersTests` breaks what the app itself reads at random, the same way each run).
- A profile opened for the first time doesn't start with the last one's shuffle and repeat, and Return pressed
  twice in New Playlist makes one playlist.
- **One odd entry from a plugin or a website no longer loses the rest** (`outside`, a new small module: a
  shape that isn't one is nothing). One address of "http://[" from one plugin hid every plugin's ways to play; a
  name, a genre or a number of the wrong kind lost a whole list or page, TMDB's too. Found by breaking good
  answers at random, tens of thousands of times, which `test_outside.py` now does a little of each time.
- **Half an emoji from a paired device, or in lyrics found, is a "?".** One in a change's id, a playlist's name or a
  film's title left the device with no answer, so it sent the same again at every sync (`outside.from_json`, `as_json`).
- A link pasted that isn't one ("https://[…") is refused in the same plain words as any other.
- A plugin's "2h 5min" is two hours and five minutes; it was read as 2 minutes. "0 min" is no length. An episode whose
  season or number, or a torrent's file whose place, comes written as words ("1") isn't left out.
- A playlist file's song in a folder like "[2019] Album", or named "Track #1", is found by its name (`file://` lines).
- Import from Stremio counts a series whose watched record can't be read among those it couldn't line up.
- **Play All starts only while you're still there.** With the plugins slow to answer, it could begin its first episode from the file here after another page, film or profile had been opened.
- A paired device offering a film that's in the Movies folder already is told so when the folder can only be read, as before.
- **A film for adults is never a video, whichever folders are chosen.** With one folder for movies and videos, or a
  videos folder that holds the Movies folder, the 18+ folder's films were on Home and Videos → Channel, remembered,
  opened in a child's profile, and in a profile's export (`transfer.gather`, `KeptPlace.of`, `VideoFiles.ofVideos`). The
  phone's list always had this right.
- **The privacy policy says everything that's asked without a click:** your plugins, every few hours, about the series you
  follow, and which film each file in the Movies folder is; TMDB, about what your plugins list; the table torrent
  programs share (the DHT). It also names the folders to delete, and says what the home network is told while syncing
  is on. A camera's or a screen recorder's own file names are no longer asked of plugins (`KeptShelf.Card.isHomeMade`).
- **A picture whose address may hold a key isn't in an export or a day's copy** (`SettingsCarrier.mayHoldAKey`): some
  plugins give posters from an address with the owner's set-up in it. And the browser window leaves no note of where a
  saved video was.
- **What's waiting in the queue is found among what's waiting again.** The index `queue.tally` was given that morning was
  taken by SQLite for every question naming a kind of job, each second while something downloads, so all the downloads
  ever made were read (never installed). A plan's jobs, asked for by every Download, Edit Details and Delete, have an
  index too: they were read out of every job there is.
- **Films and series aren't pushed out of the watch history by videos.** It keeps a thousand; with a few videos a day, a
  film left part way was gone from Continue Watching in some months, its place with it (`WatchHistory.fitting`).
- Settings no longer holds up the rest of the app while the engine reads the log of what was deleted (`library.removed`).
- **Gone on with, a film that doesn't say its length isn't watched ten seconds later.** Opened at 50:00, it says it's
  50:01 long (`FilmLength(openedAt:)`).
- A film marked watched by hand starts at its beginning by every way to play it. After one that never started, the next
  opened at the old place, and it was back in Continue Watching (`WatchHistory.watched`'s `over`).
- A page's orange tick says where the episode will open. One watched further on a paired device said this Mac's older
  place. And Edit → Undo of Mark as Not Watched keeps the place of an episode being watched again.
- **A soundtrack's songs are their own artists'.** Opened from an album's page, each was credited to the album's artist, so
  one downloaded from there was kept as "Various Artists" and no lyrics were found for it; a guest on an album was left
  out too (`youtube.AlbumTrack.artists`). An album's answer kept without them is asked for again when its page is opened.
- **GitHub's own runs of the tests pass again, as they hadn't since 27 December.** (The iMac's always had.) One was a fault
  to be: with ffmpeg 9.1, newer than the iMac's, a film without its last part said "couldn't be downloaded: no details"
  where it now says not all of it came (`fetch._Parts.left_out`; it wasn't kept either way). Two came of Chocolatey's
  launcher on Windows, which can be stopped with the real ffmpeg going on: the real one is used there. The rest were the
  tests' own: too tight for a slow machine, or names and moves Windows doesn't allow.
- **A film picked up again in its last tenth isn't noted as half watched.** While its length is in doubt, for its first
  twenty seconds, where it is was weighed by twice that length; it isn't noted meanwhile, and a jump back doesn't keep the
  doubt (`FilmLength.isInDoubt`, found by the tablet).

### The turn of the year, and the music pages with no internet (2026-12-30)

- **The Watchlist's films stay on the calendar over the new year.** Only films of this year and next were asked about, so on
  1 January every film of 2026 left it, its day at home still to come. Last year's are asked about too (`ReleaseDays.wanted`).
- **Each plugin is read again once a week** (`PluginsAgain`, `addon.read_again`), as the video apps do: what a plugin has was
  read when it was added and never again, so in January "New" stayed on 2026, and a list its maker added was never seen. It keeps
  its place, its id and the owner's word on whether it's for adults only, both ways (`not_adult`: "Not Adults Only" was undone
  when the plugin was added again); one that doesn't answer stays as it was. The privacy policy says so.
- **A channel's video is on the calendar on this Mac's own day**: one put up between midnight and ten in the morning was a day
  early (`youtube._day_here`).
- **A film whose Australian day moves is on its new one** within a day, where it stayed on the old one, or left the calendar's
  General altogether, until the app was quit (`tmdb._film_releases`).
- **An export made before ten in the morning has today's date** in its name, not yesterday's.
- **A search in Music Finder that couldn't be made has Try Again**, and so has one for an artist: made as the Mac woke, each said
  only why. What's New, Find, Playlists, Covers & Remixes and both searches ask again by themselves when the internet is back, as the
  film pages did (`againWithTheInternet`).
- A clip edited on an iPhone and an iPad's screen recording are known as home-made too, so their names aren't asked of
  plugins; "Untitled" only when that's the whole name, so a film that begins with it is found (`KeptShelf.Card.isHomeMade`).
- **A double episode a plugin gives twice by one id is no longer the next one after itself.** It would have played again at each end,
  and Play All with it on this Mac would have stopped the app (`NextEpisode.after`, `before`; found by the iPad's second reader).
- A film that didn't say its length, played to its end and gone back into, isn't noted as half watched: once all of it has been
  read, its length stays known.

**A phone is told which disk is unplugged (2026-12-30, the same day).** A song asked for while the library's drive was away was answered with the Movies folder's sentence; a video in a Videos folder of its own now has its own too. And a file asked for while the list couldn't be made (an engine just started, the drive away) was 404, "The computer doesn't have that file any more", which a device may take as gone: it's 500 `unavailable`, so what a device has is kept.

**What's playing pauses when the Mac is put to sleep (2026-12-30, the same day).** A film, a video or a song went on by itself the moment the Mac woke, before anybody had signed in, and a film then played on unseen (after a night, on to its end, and the next episode after it). It pauses now as the Mac goes to sleep, a film's place noted, and nothing follows it by itself until somebody presses something. Played on, a film goes on from where another device has left it since, as after any pause. The hidden copy has a step for it (`macsleeps`).

2026-12-30, bringing playlists in. A second reader went through Import Playlists from the owner's side; eight things were wrong, all put right:

- **A long YouTube Music playlist said nothing of its songs past the first thousand.** It says it's longer than can be read at once, as a long Spotify one does.
- **SoundCloud's refusals were left out in silence**, and what was left was counted as all of it. The page says how many couldn't be read just now; and after five in a row the rest aren't asked for (each was a turn of the limiter, for nothing).
- **A song here only as a saved video** was "In your library" and then left out of the playlist, with nothing said. The song is looked for, and downloaded when YouTube Music has it for certain; otherwise the video goes in the playlist.
- **A playlist whose name has two spaces together** (or a space that isn't one) was made a second time at each press: names are tidied as they're read.
- **A playlist saved from Bear Media and read back** didn't know its own songs: its saved videos were looked for as songs, and rips nothing else knows by name weren't found. A line that names a file of this library is that song, and the list has its own name, not its second file's.
- **The Mac slept through a long import**: it's kept awake while songs are looked for, and while a folder is read (and through every other long job: a scan, the index made again).
- **An import named like one of the owner's playlists** was mixed into it while the page said "Makes your playlist". The page says so before the button is pressed: "You already have a playlist called “Summer”, with 34 songs: these join it."
- **A single in an M3U** ("Artist - Title", in a folder named after the song) was read as the title and then the artist.
- Pressing the button with nothing that can go in a playlist did nothing; it says so.

2026-12-30, Customise Home: a row made in a Finder from two genres, taken off the page (or lost to Start Again), was in no list any more, so a slip couldn't be put right and nothing said it had gone. It stays among the ticks for as long as the sheet is open, to be put back; it goes once the sheet is shut. Nothing kept is changed.
