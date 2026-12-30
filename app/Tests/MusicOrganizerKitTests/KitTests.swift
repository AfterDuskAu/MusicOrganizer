import XCTest

@testable import MusicOrganizerKit

final class LRCTests: XCTestCase {
    func testParsesTimesTagsAndRepeats() {
        let lines = LRC.parse(
            """
            [ar:Band]
            [00:12.50]First line
            [00:01.00][01:05]Chorus
            [00:20.00]
            not a timed line
            [1:30.25] Last
            """)
        XCTAssertEqual(lines.map(\.time), [1, 12.5, 20, 65, 90.25])
        XCTAssertEqual(lines.map(\.text), ["Chorus", "First line", "", "Chorus", "Last"])
        XCTAssertEqual(lines.map(\.id), [0, 1, 2, 3, 4])
    }

    /// `[offset:…]` is in thousandths of a second, and more than nothing is sooner (2026-12-23).
    func testTheLyricsOwnOffsetMovesEveryLine() {
        let sooner = LRC.parse("[ar:Band]\n[offset:+500]\n[00:10.00]a\n[00:00.20]b")
        XCTAssertEqual(sooner.map(\.time), [0, 9.5])  // never before the start
        XCTAssertEqual(sooner.map(\.text), ["b", "a"])
        let later = LRC.parse("[00:10.00]a\n[Offset: -250 ]")  // wherever it's written
        XCTAssertEqual(later.map(\.time), [10.25])
        for nothing in ["[offset:0]", "[offset:]", "[offset:soon]", "[length:03:10]"] {
            XCTAssertEqual(LRC.parse("\(nothing)\n[00:10.00]a").map(\.time), [10], nothing)
        }
        // Tapping along starts from the words alone, so it isn't counted twice.
        XCTAssertEqual(LRC.words(of: "[offset:500]\n[00:10.00]a"), ["a"])
    }

    func testWordsAndBackToTimedText() {
        let words = LRC.words(of: "[ar:Band]\n[00:12.50]First line\n\n  Second line  \n[00:01.00][01:05]Chorus")
        XCTAssertEqual(words, ["First line", "Second line", "Chorus"])
        let text = LRC.text(of: [(1.0, "First line"), (65.257, "Second line"), (600, "Chorus")])
        XCTAssertEqual(text, "[00:01.00]First line\n[01:05.26]Second line\n[10:00.00]Chorus")
        XCTAssertEqual(LRC.parse(text).map(\.text), ["First line", "Second line", "Chorus"])
    }

    func testCurrentLine() {
        let lines = LRC.parse("[00:10.00]a\n[00:20.00]b\n[00:30.00]c")
        XCTAssertNil(LRC.current(at: 5, in: lines))
        XCTAssertEqual(LRC.current(at: 10, in: lines), 0)
        XCTAssertEqual(LRC.current(at: 29.9, in: lines), 1)
        XCTAssertEqual(LRC.current(at: 500, in: lines), 2)
        XCTAssertNil(LRC.current(at: 5, in: []))
    }
}

final class LibraryTests: XCTestCase {
    let tracks = [
        Track(path: "Music/The Band/First (2001)/02 Second Song.mp3", title: "Second Song",
              artist: "The Band", album: "First", year: 2001, track: 2),
        Track(path: "Music/The Band/First (2001)/01 Opening.mp3", title: "Opening",
              artist: "The Band feat. Guest", albumArtist: "The Band", album: "First",
              year: 2001, track: 1, cover: "Music/The Band/First (2001)/cover.jpg"),
        Track(path: "Music/Ábel/Singles/Élan.m4a", title: "Élan", artist: "Ábel"),
        Track(path: "Music/the band/Later (2010)/01 Zed.mp3", title: "Zed", artist: "the band",
              album: "Later", year: 2010, track: 1),
    ]

    func testAlbumsAreFoldersWithTracksInOrder() {
        let library = Library(tracks: tracks)
        XCTAssertEqual(library.albums.map(\.title), ["Singles", "First", "Later"])
        let first = library.albums[1]
        XCTAssertEqual(first.tracks.map(\.title), ["Opening", "Second Song"])
        XCTAssertEqual(first.artist, "The Band")
        XCTAssertEqual(first.year, 2001)
        XCTAssertEqual(first.coverTrack?.title, "Opening")
    }

    func testArtistsIgnoreCaseAndSortWithoutThe() {
        let library = Library(tracks: tracks)
        XCTAssertEqual(library.artists.map(\.name), ["Ábel", "The Band"])
        XCTAssertEqual(library.artists[1].albums.map(\.title), ["First", "Later"])
        XCTAssertEqual(library.artists[1].trackCount, 3)
    }

    func testSearchIgnoresCaseAndAccents() {
        let library = Library(tracks: tracks)
        XCTAssertEqual(library.search("elan").map(\.title), ["Élan"])
        XCTAssertEqual(library.search("BAND first").map(\.title), ["Opening", "Second Song"])
        XCTAssertEqual(library.search("  ").count, 4)
        XCTAssertEqual(library.search("nothing like this"), [])
        XCTAssertEqual(library.albums(matching: "zed").map(\.title), ["Later"])
        XCTAssertEqual(library.artists(matching: "abel").map(\.name), ["Ábel"])
        XCTAssertEqual(library.tracks.map(\.title), ["Élan", "Opening", "Second Song", "Zed"])
    }

    /// A search finds a genre and a year too, on their own or with other words (2026-12-23).
    func testSearchFindsGenreAndYear() {
        let library = Library(tracks: tracks + [
            Track(path: "Music/C/Singles/Night.m4a", title: "Night", artist: "C", year: 2010, genre: "Électro Pop")
        ])
        XCTAssertEqual(library.search("electro").map(\.title), ["Night"])
        XCTAssertEqual(library.search("2010").map(\.title), ["Night", "Zed"])
        XCTAssertEqual(library.search("2010 pop").map(\.title), ["Night"])
        XCTAssertEqual(library.albums(matching: "2001").map(\.title), ["First"])
        XCTAssertNil(Library.moreInDownloads(0))
        XCTAssertEqual(Library.moreInDownloads(3), "3 more in Downloads")
    }

    /// The right-click item that takes downloads into the main library says where they go
    /// (2026-12-27: the owner couldn't find "Move to Library").
    func testDownloadsMoveToTheListTheyGoTo() {
        let song = Track(path: "Music/A/Singles/One.m4a", title: "One", artist: "A")
        let video = Track(path: "Music/Videos/A - One.mp4", title: "One", artist: "A", video: true)
        XCTAssertEqual(Library.moveIn([song]), "Move to Songs")
        XCTAssertEqual(Library.moveIn([video]), "Move to Music Videos")
        XCTAssertEqual(Library.moveIn([song, video]), "Move to Songs and Music Videos")
    }

    func testDecodesTheEnginesTrack() throws {
        let json = """
            {"root": "/library", "tracks": [{"track_id": "t_1", "path": "Music/A/B (2020)/01 S.m4a",
            "title": "S", "artist": "A", "album_artist": null, "album": "B", "year": 2020,
            "track": 1, "disc": null, "genre": null, "duration_s": 228.1, "explicit": true,
            "only_copy": false, "match": "auto_details", "format": "mp3", "bitrate_kbps": 320,
            "cover": null, "embedded_cover": true, "lyrics": "synced"}]}
            """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let list = try decoder.decode(TrackList.self, from: Data(json.utf8))
        let track = list.tracks[0]
        XCTAssertEqual(track.durationS, 228.1)
        XCTAssertEqual(track.bitrateKbps, 320)
        XCTAssertEqual(track.lyrics, .synced)
        XCTAssertTrue(track.explicit && track.embeddedCover && track.hasCover)
        XCTAssertEqual(track.folder, "Music/A/B (2020)")
    }

    func testCollections() throws {
        let songs = [
            Track(path: "Music/A/B/1.mp3", title: "One", trackId: "t_1", acquired: "2026-09-01T00:00:00Z"),
            Track(path: "Music/A/B/2.mp3", title: "Two", match: "unconfirmed", trackId: "t_2",
                  acquired: "2026-10-01T00:00:00Z"),
            Track(path: "Music/A/B/3.mp3", title: "Three", trackId: "t_3"),
        ]
        let library = Library(tracks: songs)
        XCTAssertEqual(library.tracks(withIDs: ["t_3", "gone", "t_1", "t_3"]).map(\.title),
                       ["Three", "One", "Three"])
        XCTAssertEqual(library.recentlyAdded().map(\.title), ["Two", "One"])
        XCTAssertEqual(library.unconfirmed.map(\.title), ["Two"])
        let plays = ["t_1": PlayCount(count: 2), "t_3": PlayCount(count: 5), "t_2": PlayCount(count: 0)]
        XCTAssertEqual(library.mostPlayed(plays).map(\.title), ["Three", "One"])
        // By time listened, not by plays: the longest first, and none with no time kept.
        let listened = ["t_1": 600.0, "t_2": 15324.5, "t_3": 0.4, "gone": 99]
        XCTAssertEqual(library.mostListened(listened).map(\.title), ["Two", "One"])
        XCTAssertEqual(library.mostListened(listened, limit: 1).map(\.title), ["Two"])
        XCTAssertEqual(library.mostListened([:]).map(\.title), [])
        XCTAssertEqual(library.filter(library.recentlyAdded(), "one").map(\.title), ["One"])

        let json = """
            {"favourites": ["t_2"], "plays": {"t_1": {"count": 3, "last_played": "2026-10-01T03:00:00Z"}},
             "playlists": [{"id": "pl_1", "name": "Mix", "created_at": null, "track_ids": ["t_1", "t_2"]}]}
            """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let listening = try decoder.decode(Listening.self, from: Data(json.utf8))
        XCTAssertEqual(listening.plays["t_1"], PlayCount(count: 3, lastPlayed: "2026-10-01T03:00:00Z"))
        XCTAssertEqual(listening.playlists, [Playlist(id: "pl_1", name: "Mix", trackIds: ["t_1", "t_2"])])
        XCTAssertEqual(listening.playlists[0].trackIds, ["t_1", "t_2"])
    }

    func testASearchResultBecomesAPlayableSong() throws {
        let json = """
            {"results": [{"candidate_id": "c_1", "video_id": "abcdefghijk", "title": "Song",
              "artists": ["A", "B"], "album": "Album", "album_browse_id": "MPRE", "duration_s": 187,
              "is_explicit": null, "is_official_audio": true, "thumbnail": "https://example.invalid/t.jpg",
              "score": null, "reasons": [], "version_tokens": []}]}
            """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let result = try decoder.decode(SearchAnswer.self, from: Data(json.utf8)).results[0]
        let track = result.track
        XCTAssertEqual(track.videoId, "abcdefghijk")
        XCTAssertEqual(track.artistName, "A, B")
        XCTAssertEqual(track.durationS, 187)
        XCTAssertTrue(track.hasCover)
        XCTAssertNil(track.trackId)
        XCTAssertNil(Track(path: "Music/A/B/1.mp3", title: "One").videoId)
        let library = Library(tracks: [Track(path: "Music/A/B/1.mp3", title: "One", sourceId: "abcdefghijk")])
        XCTAssertTrue(library.videoIDs.contains(result.videoId))
    }

    func testSidebarChoices() {
        XCTAssertEqual(SidebarChoice.read(nil), SidebarChoice.all)
        XCTAssertEqual(SidebarChoice.read(""), SidebarChoice.all)
        XCTAssertEqual(SidebarChoice.read("songs,nonsense,artists,songs"), ["songs", "artists"])
        XCTAssertEqual(SidebarChoice.hidden(["songs", "artists"]),
                       ["albums", "videos", "favourites", "mostPlayed", "mostListened", "recentlyAdded",
                        "unconfirmed"])
        XCTAssertEqual(SidebarChoice.adding("albums", to: ["songs", "artists"]),
                       ["songs", "albums", "artists"])
        XCTAssertEqual(SidebarChoice.write(["songs", "artists"]), "songs,artists")
    }

    func testANewSidebarEntryIsShownOnceWithoutAsking() {
        // A choice saved before Videos and Most Listened existed gains them, each in its
        // standard place.
        let first = SidebarChoice.catchUp(saved: "songs,artists,favourites", seen: nil)
        XCTAssertEqual(first.entries, "songs,artists,videos,favourites,mostListened")
        XCTAssertEqual(first.seen, SidebarChoice.write(SidebarChoice.all))
        // One saved since Videos, with Most Played showing: Most Listened comes after it.
        let seenVideos = "songs,albums,artists,videos,favourites,mostPlayed,recentlyAdded,unconfirmed"
        let second = SidebarChoice.catchUp(saved: "songs,mostPlayed,recentlyAdded", seen: seenVideos)
        XCTAssertEqual(second.entries, "songs,mostPlayed,mostListened,recentlyAdded")
        // Removed by the owner afterwards, it stays removed.
        let later = SidebarChoice.catchUp(saved: "songs,artists,favourites", seen: first.seen)
        XCTAssertEqual(later.entries, "songs,artists,favourites")
        // Nothing saved at all: every entry.
        XCTAssertEqual(SidebarChoice.catchUp(saved: nil, seen: nil).entries,
                       SidebarChoice.write(SidebarChoice.all))
    }

    /// A channel's video kept in the videos folder and the song of it have one id, and are two
    /// downloads (2026-12-29: Download Both said the song's progress of the video, and never asked for it).
    func testASongsDownloadIsntTheKeptVideosOfTheSameId() {
        let song = PendingDownload(jobId: 1, state: "running", videoId: "a")
        let kept = PendingDownload(jobId: 2, state: "queued", videoId: "a", video: true, kept: true)
        XCTAssertEqual([song].of("a", kept: true), [])
        XCTAssertEqual([song, kept].of("a", kept: true), [kept])
        XCTAssertEqual([kept, song].of("a", kept: false), [song])
        XCTAssertEqual([song, kept].of("b", kept: false), [])
    }

    func testUnfinishedDownloads() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
            {"downloads": [
              {"job_id": 7, "batch_id": "b_1", "state": "running", "reason": null, "message": null,
               "video_id": "abcdefghijk", "title": "Song", "artists": ["Band", "Guest"],
               "video": true, "height": 720, "fps": 30, "thumbnail": null},
              {"job_id": 6, "batch_id": "b_0", "state": "needs_review", "reason": "duration_mismatch",
               "message": null, "video_id": "zyxwvutsrqp", "title": null, "artists": [],
               "video": false, "height": null, "fps": null, "thumbnail": null}]}
            """
        let found = try decoder.decode(DownloadsAnswer.self, from: Data(json.utf8)).downloads
        XCTAssertEqual(found.map(\.id), [7, 6])
        XCTAssertTrue(found[0].isActive && found[0].isRunning && found[0].video)
        XCTAssertEqual(found[0].artistName, "Band, Guest")
        XCTAssertEqual(found[0].progressNote, "Downloading…")
        XCTAssertNil(found[0].problem)
        XCTAssertFalse(found[1].isActive)
        XCTAssertEqual(found[1].name, "zyxwvutsrqp")
        XCTAssertEqual(found[1].problem, "duration mismatch")
        XCTAssertEqual(PendingDownload(jobId: 1, state: "queued").progressNote, "Waiting its turn…")
        XCTAssertEqual(PendingDownload(jobId: 1, state: "failed", message: "No.").problem, "No.")
        // What kind of download the list says it is; one kept outside the library says so.
        XCTAssertEqual(PendingDownload(jobId: 1, state: "queued").kind, "Song")
        XCTAssertEqual(
            PendingDownload(jobId: 1, state: "queued", video: true, height: 720).kind, "Video, 720p")
        XCTAssertEqual(
            PendingDownload(jobId: 1, state: "queued", video: true, height: 1080, kept: true).kind,
            "Video, up to 1080p · to Videos")
    }

    func testListeningReadsMovedDownloadsAndOlderAnswers() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let now = try decoder.decode(
            Listening.self,
            from: Data(#"{"favourites": [], "plays": {}, "playlists": [], "library": ["t_1"]}"#.utf8))
        XCTAssertEqual(now.library, ["t_1"])
        let older = try decoder.decode(
            Listening.self, from: Data(#"{"favourites": [], "plays": {}, "playlists": []}"#.utf8))
        XCTAssertNil(older.library)
    }

    func testASavedVideoIsMarked() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
            {"track_id": "t", "path": "Music/Videos/Band/Song.mp4", "title": "Song",
             "explicit": false, "only_copy": false, "embedded_cover": true, "lyrics": "none",
             "source": "youtube_music", "video": true, "height": 720}
            """
        let video = try decoder.decode(Track.self, from: Data(json.utf8))
        XCTAssertTrue(video.isVideo)
        XCTAssertEqual(video.height, 720)
        XCTAssertTrue(video.isDownload)
        // An engine answer from before videos existed still reads: it's a song.
        let old = json.replacingOccurrences(of: #", "video": true, "height": 720"#, with: "")
        XCTAssertFalse(try decoder.decode(Track.self, from: Data(old.utf8)).isVideo)
    }

    func testDownloadsAndLyricsTally() {
        XCTAssertTrue(Track(path: "a", title: "A", source: "youtube_music").isDownload)
        XCTAssertFalse(Track(path: "a", title: "A", match: "auto_exact", source: "youtube_music").isDownload)
        XCTAssertFalse(Track(path: "a", title: "A", source: "rip_copy").isDownload)
        let jobs = [
            JobsAnswer.Job(state: "done", message: "synced from LRCLIB"),
            JobsAnswer.Job(state: "done", message: "plain from YouTube Music"),
            JobsAnswer.Job(state: "done", message: "not_found"),
            JobsAnswer.Job(state: "failed", message: "synced"),
            JobsAnswer.Job(state: "done", message: "instrumental"),
            JobsAnswer.Job(state: "done", message: "unasked: not everybody who may have them answered"),
            JobsAnswer.Job(state: "done", message: "left as they are: its lyrics were set by hand since"),
        ]
        let tally = LyricsTally(jobs)
        XCTAssertEqual([tally.timed, tally.plain, tally.none, tally.unasked, tally.left], [1, 1, 2, 2, 1])
    }

    func testClockTime() {
        XCTAssertEqual(clockTime(187.9), "3:07")
        XCTAssertEqual(clockTime(3765), "1:02:45")
        XCTAssertEqual(clockTime(nil), "–:––")
        // A time that isn't a real number is a dash, never `Int()` of it (which stops the app).
        XCTAssertEqual(clockTime(.nan), "–:––")
        XCTAssertEqual(clockTime(.infinity), "–:––")
        // The film player's clock, `clockTime(max(seconds, 0))`: before the start is 0:00, and
        // `max` hands a time that isn't a number on as it is, to be a dash.
        XCTAssertEqual(clockTime(max(-4, 0)), "0:00")
        XCTAssertEqual(clockTime(max(.nan, 0)), "–:––")
        XCTAssertEqual(clockTime(max(.infinity, 0)), "–:––")
    }
}

/// A generator that always gives the same numbers, so a shuffle can be checked.
struct Fixed: RandomNumberGenerator {
    var state: UInt64 = 42
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

final class PlayQueueTests: XCTestCase {
    let songs = (1...5).map { Track(path: "Music/A/B/\($0).mp3", title: "Song \($0)") }

    func testPlaysInOrderAndStopsAtTheEnd() {
        var queue = PlayQueue()
        XCTAssertNil(queue.current)
        queue.play(songs, startAt: 3)
        XCTAssertEqual(queue.current?.title, "Song 4")
        XCTAssertEqual(queue.upNext.map(\.title), ["Song 5"])
        XCTAssertEqual(queue.advance()?.title, "Song 5")
        XCTAssertNil(queue.advance())
        XCTAssertEqual(queue.current?.title, "Song 5")
        XCTAssertEqual(queue.back()?.title, "Song 4")
    }

    /// A queue played to its end isn't playing (2026-12-28: Play Next, Add to Queue and Queue did
    /// nothing then). Next pressed on its last song isn't its end: that song plays on.
    func testAQueuePlayedToItsEndHasRunOut() {
        var queue = PlayQueue()
        queue.play(songs, startAt: 4)
        XCTAssertNil(queue.advance())
        XCTAssertFalse(queue.ranOut)
        XCTAssertNil(queue.advance(finished: true))
        XCTAssertTrue(queue.ranOut)
        // What's put in it then is what plays.
        XCTAssertTrue(queue.queueNext(songs[0]))
        XCTAssertEqual(queue.advance()?.title, "Song 1")
        XCTAssertFalse(queue.ranOut)
        // Play pressed again on the last song, another list played, and a song gone back to: playing.
        for goesOn: (inout PlayQueue) -> Void in [
            { $0.playsAgain() }, { $0.play(self.songs) }, { _ = $0.back() },
        ] {
            XCTAssertNil(queue.advance(finished: true))
            XCTAssertTrue(queue.ranOut)
            goesOn(&queue)
            XCTAssertFalse(queue.ranOut)
            queue.play(songs, startAt: 4)
        }
        queue.repeatMode = .all
        XCTAssertNotNil(queue.advance(finished: true))
        XCTAssertFalse(queue.ranOut)
    }

    /// Next is greyed out when a press of it would do nothing, and only then (2026-12-27).
    func testNextIsOnlyOfferedWithSomewhereToGo() {
        var queue = PlayQueue()
        XCTAssertFalse(queue.canAdvance)
        queue.play(songs, startAt: 3)
        XCTAssertTrue(queue.canAdvance)
        _ = queue.advance()
        XCTAssertFalse(queue.canAdvance)
        for mode in [PlayQueue.Repeat.all, .one] {
            queue.repeatMode = mode
            XCTAssertTrue(queue.canAdvance)
            var pressed = queue
            XCTAssertNotNil(pressed.advance())
        }
    }

    func testRepeat() {
        var queue = PlayQueue()
        queue.play(songs, startAt: 4)
        queue.repeatMode = .all
        XCTAssertEqual(queue.advance(finished: true)?.title, "Song 1")
        XCTAssertEqual(queue.back()?.title, "Song 5")
        queue.repeatMode = .one
        XCTAssertEqual(queue.advance(finished: true)?.title, "Song 5")
        XCTAssertEqual(queue.advance()?.title, "Song 1")  // pressing Next still moves on
    }

    func testShuffleKeepsTheSongThatIsPlayingAndPlaysEverySongOnce() {
        var queue = PlayQueue()
        var generator = Fixed()
        queue.play(songs, startAt: 2)
        queue.setShuffle(true, using: &generator)
        XCTAssertEqual(queue.current?.title, "Song 3")
        var heard = [queue.current!.title]
        while let next = queue.advance() { heard.append(next.title) }
        XCTAssertEqual(heard.sorted(), songs.map(\.title))
        XCTAssertNotEqual(heard, songs.map(\.title))
        queue.setShuffle(false, using: &generator)
        XCTAssertEqual(queue.current?.title, heard.last)
        XCTAssertEqual(queue.order, [0, 1, 2, 3, 4])
    }

    func testJumpAndEmpty() {
        var queue = PlayQueue()
        queue.play(songs)
        XCTAssertEqual(queue.jump(toUpNext: 2)?.title, "Song 4")
        XCTAssertNil(queue.jump(toUpNext: 9))
        queue.play([])
        XCTAssertNil(queue.current)
        XCTAssertNil(queue.advance())
    }
}

final class LineBufferTests: XCTestCase {
    /// An answer arrives in pieces of any size: the lines come out whole, in order.
    func testLinesComeOutWholeHoweverTheyArrive() {
        let text = "first\n\nsecond line\n" + String(repeating: "x", count: 5_000) + "\nlast"
        for size in [1, 2, 7, 64, 4_096, 100_000] {
            var buffer = LineBuffer()
            var lines: [String] = []
            var rest = Data(text.utf8)
            while !rest.isEmpty {
                let piece = rest.prefix(size)
                rest = rest.dropFirst(size)
                lines += buffer.add(Data(piece)).map { String(decoding: $0, as: UTF8.self) }
            }
            XCTAssertEqual(
                lines, ["first", "second line", String(repeating: "x", count: 5_000)], "pieces of \(size)")
            // What's left has no line end yet: it comes out when its end arrives.
            XCTAssertEqual(buffer.add(Data("\n".utf8)).map { String(decoding: $0, as: UTF8.self) }, ["last"])
        }
    }

    /// A long answer in many pieces is read in a time that goes with its length, not
    /// its length squared (a megabyte in pieces of a kilobyte took seconds before).
    func testALongAnswerInManyPiecesIsReadQuickly() {
        let piece = Data(repeating: 0x61, count: 1_024)
        var buffer = LineBuffer()
        let began = Date()
        for _ in 0..<4_096 { XCTAssertTrue(buffer.add(piece).isEmpty) }
        let lines = buffer.add(Data("\n".utf8))
        XCTAssertEqual(lines.first?.count, 4_096 * 1_024)
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
    }
}

final class RPCConnectionTests: XCTestCase {
    /// A pretend engine on the other end of two pipes.
    func makePair() -> (RPCConnection, toEngine: FileHandle, fromEngine: FileHandle) {
        let requests = Pipe(), answers = Pipe()
        let connection = RPCConnection(
            writeTo: requests.fileHandleForWriting, readFrom: answers.fileHandleForReading)
        return (connection, requests.fileHandleForReading, answers.fileHandleForWriting)
    }

    /// One request read from the engine's end, after what of it was read already (`start`). A
    /// pipe closed before a whole one came fails the test, never spins for ever.
    func readRequest(_ handle: FileHandle, after start: Data = Data()) throws -> [String: Any] {
        var line = start
        while !line.contains(0x0A) {
            let more = handle.availableData
            guard !more.isEmpty else {
                XCTFail("our end was closed before a whole request was written")
                throw RPCError(code: RPCError.closed, message: "ended early")
            }
            line.append(more)
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
    }

    /// 2026-12-24: from 7 to 21 December no download could be started, and all anyone was told was
    /// that "the data couldn't be read because it isn't in the correct format". Now it says which
    /// request's answer it was and where in it, and never anything the answer said.
    func testAnAnswerThatCantBeReadSaysWhere() async throws {
        struct Plan: Decodable {
            struct Summary: Decodable { let diskMb: Int }
            struct Song: Decodable { let title: String }
            let planId: String
            let summary: Summary
            let songs: [Song]?
            let plays: [String: Int]?
        }
        let (connection, toEngine, fromEngine) = makePair()
        connection.start()
        func said(_ result: String) async throws -> String {
            let asked = Task { try await connection.call("plan.create", as: Plan.self) }
            let id = try XCTUnwrap(readRequest(toEngine)["id"] as? Int)
            fromEngine.write(Data("{\"jsonrpc\": \"2.0\", \"id\": \(id), \"result\": \(result)}\n".utf8))
            do {
                _ = try await asked.value
                XCTFail("it was read")
                return ""
            } catch let error as RPCError {
                XCTAssertEqual(error.code, RPCError.unread)
                return error.message
            }
        }
        let decimal = try await said(#"{"plan_id": "p", "summary": {"disk_mb": "a secret"}}"#)
        XCTAssertTrue(decimal.contains("(plan.create: summary.diskMb isn't what was expected)"), decimal)
        XCTAssertFalse(decimal.contains("secret"))
        let gone = try await said(#"{"plan_id": "p"}"#)
        XCTAssertTrue(gone.contains("(plan.create: summary is missing)"), gone)
        let empty = try await said(#"{"plan_id": null, "summary": {"disk_mb": 1}}"#)
        XCTAssertTrue(empty.contains("(plan.create: planId is empty)"), empty)
        let song = try await said(
            #"{"plan_id": "p", "summary": {"disk_mb": 1}, "songs": [{"title": "A Song"}, {"title": 7}]}"#)
        XCTAssertTrue(song.contains("(plan.create: songs[].title isn't what was expected)"), song)
        // A name in a table of names came with the answer: it isn't given.
        let table = try await said(
            #"{"plan_id": "p", "summary": {"disk_mb": 1}, "plays": {"A Song": "often"}}"#)
        XCTAssertTrue(table.contains("(plan.create: plays.… isn't what was expected)"), table)
        XCTAssertFalse(table.contains("A Song"))
        try? fromEngine.close()
    }

    /// How much memory this process holds, in bytes, as Activity Monitor counts it.
    private func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let size = Int(count)
        let said = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: size) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return said == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    /// 2026-12-23: an answer with nothing to reword is handed over as the engine wrote it.
    func testAnAnswerIsCutOutOfItsLine() async throws {
        func cut(_ line: String) -> (Int, String)? {
            RPCConnection.cut(Data(line.utf8)).map { ($0.id, String(decoding: $0.result, as: UTF8.self)) }
        }
        let whole = try XCTUnwrap(cut(#"{"jsonrpc": "2.0", "id": 27, "result": {"a": [1, {"b": "}"}]}}"#))
        XCTAssertEqual(whole.0, 27)
        XCTAssertEqual(whole.1, #"{"a": [1, {"b": "}"}]}"#)
        XCTAssertEqual(cut(#"{"jsonrpc": "2.0", "id": 3, "result": null}"#)?.1, "null")
        // Anything else is read whole, as before.
        XCTAssertNil(cut(#"{"jsonrpc": "2.0", "id": 3, "error": {"code": 1, "message": "No"}}"#))
        XCTAssertNil(cut(#"{"jsonrpc": "2.0", "method": "library.changed", "params": {}}"#))
        XCTAssertNil(cut(#"{"id": 3, "jsonrpc": "2.0", "result": {}}"#))
        XCTAssertNil(cut(#"{"jsonrpc": "2.0", "id": , "result": {}}"#))
        XCTAssertNil(cut(#"{"jsonrpc": "2.0", "id": 3, "result": }"#))
        XCTAssertNil(cut(""))

        // Through the connection: a piece of a longer line's bytes too, and a sentence that names
        // an add-on still put in the app's words.
        let (connection, toEngine, fromEngine) = makePair()
        connection.start()
        struct Said: Decodable { let note: String; let countS: Int }
        let plain = Task { try await connection.call("one", as: Said.self) }
        let one = try XCTUnwrap(try readRequest(toEngine)["id"] as? Int)
        let reworded = Task { try await connection.call("two", as: Said.self) }
        let two = try XCTUnwrap(try readRequest(toEngine)["id"] as? Int)
        try fromEngine.write(contentsOf: Data(
            (#"{"jsonrpc": "2.0", "id": \#(one), "result": {"note": "Café \u00e9", "count_s": 4}}"# + "\n"
                + #"{"jsonrpc": "2.0", "id": \#(two), "result": {"note": "That add-on is off.", "count_s": 5}}"# + "\n").utf8))
        let first = try await plain.value, second = try await reworded.value
        XCTAssertEqual(first.note, "Café é")
        XCTAssertEqual(first.countS, 4)
        XCTAssertEqual(second.note, "That plugin is off.")
        try fromEngine.close()
    }

    /// 2026-12-23: what's read from the engine is let go once it's been handled. The reading
    /// thread's own pool is only emptied when it ends, with the app: after a day and a half
    /// the owner's app held 4.4 GB, nearly all of it answers read long before.
    func testWhatIsReadFromTheEngineIsLetGo() throws {
        let (connection, _, fromEngine) = makePair()
        let all = 5_000
        let heard = expectation(description: "every message was heard")
        heard.expectedFulfillmentCount = all
        connection.start(onNotification: { _, _ in heard.fulfill() })
        let songs = (0..<200).map { ["title": "A song with a name \($0)", "artist": "Someone \($0)"] }
        var line = try JSONSerialization.data(
            withJSONObject: ["jsonrpc": "2.0", "method": "told", "params": ["songs": songs]] as [String: Any])
        line.append(0x0A)
        let before = footprint()
        XCTAssertGreaterThan(before, 0)
        for _ in 0..<all { try fromEngine.write(contentsOf: line) }
        wait(for: [heard], timeout: 60)
        // Measured without the pool: 66 MB kept of 1,500 such messages, and more of more.
        XCTAssertLessThan((footprint() - before) / 1_000_000, 60, "MB kept of \(all) messages")
        try fromEngine.close()
    }

    /// 2026-11-10: a long request written while the engine writes long answers, as when the
    /// app gives a profile's watching while the list of songs comes in. The request was
    /// written under the lock the reader needs to hand an answer over: the engine waited for
    /// its answer to be read, the reader for the lock, the request for the engine, for good,
    /// and the app stayed on its loading screen.
    func testALongRequestAndLongAnswersDontWaitForEachOther() async throws {
        let (connection, toEngine, fromEngine) = makePair()
        connection.start()
        let long = String(repeating: "x", count: 2_000_000)  // far more than a pipe holds
        let first = Task { try await connection.call("first") }
        let idA = try XCTUnwrap(try readRequest(toEngine)["id"] as? Int)
        let second = Task { try await connection.call("second") }
        let idB = try XCTUnwrap(try readRequest(toEngine)["id"] as? Int)
        let third = Task { try await connection.call("long", ["text": long]) }
        // The engine, on its own thread: it answers the first two (the second at length)
        // before it reads the long request, which meanwhile can't all be written.
        DispatchQueue.global().async {
            Thread.sleep(forTimeInterval: 0.3)
            fromEngine.write(Data("{\"jsonrpc\":\"2.0\",\"id\":\(idA),\"result\":1}\n".utf8))
            fromEngine.write(Data("{\"jsonrpc\":\"2.0\",\"id\":\(idB),\"result\":\"\(long)\"}\n".utf8))
            var line = Data()
            while line.last != 0x0A { line.append(toEngine.availableData) }
            let asked = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
            let idC = asked?["id"] as? Int ?? 0
            fromEngine.write(Data("{\"jsonrpc\":\"2.0\",\"id\":\(idC),\"result\":3}\n".utf8))
        }
        let answered = expectation(description: "all three answered")
        Task {
            let got = try await [first.value, second.value, third.value]
            XCTAssertEqual(got[0], Data("1".utf8))
            XCTAssertEqual(got[1].count, long.count + 2)  // the text, in its quotes
            XCTAssertEqual(got[2], Data("3".utf8))
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: 30)
    }

    func testCallAnswerErrorAndNotification() async throws {
        let (connection, toEngine, fromEngine) = makePair()
        let noted = expectation(description: "notification")
        connection.start(onNotification: { method, params in
            if method == "library.changed", params["tracks_added"] as? Int == 2 { noted.fulfill() }
        })
        async let answer = connection.call(
            "library.status", as: LibraryStatus.self)
        let request = try readRequest(toEngine)
        XCTAssertEqual(request["method"] as? String, "library.status")
        let id = try XCTUnwrap(request["id"] as? Int)
        fromEngine.write(Data(
            """
            {"jsonrpc":"2.0","method":"library.changed","params":{"tracks_added":2}}
            {"jsonrpc":"2.0","id":\(id),"result":{"items_by_state":{"review":7},"tracks":3}}

            """.utf8))
        let status = try await answer
        XCTAssertEqual(status.tracks, 3)
        XCTAssertEqual(status.itemsByState["review"], 7)
        await fulfillment(of: [noted], timeout: 5)

        async let failing = connection.call("library.lyrics", ["path": "x"])
        let second = try readRequest(toEngine)
        XCTAssertEqual((second["params"] as? [String: Any])?["path"] as? String, "x")
        fromEngine.write(Data(
            """
            {"jsonrpc":"2.0","id":\(second["id"] as! Int),"error":{"code":-32006,"message":"Gone."}}

            """.utf8))
        do {
            _ = try await failing
            XCTFail("expected an error")
        } catch let error as RPCError {
            XCTAssertEqual(error, RPCError(code: RPCError.notFound, message: "Gone."))
        }

        // The service turning us away says until when (2026-12-23).
        async let refused = connection.call("youtube.stream", ["video_id": "x"])
        let third = try readRequest(toEngine)
        fromEngine.write(Data(
            """
            {"jsonrpc":"2.0","id":\(third["id"] as! Int),"error":{"code":-32004,"message":"Later.",\
            "data":{"resume_at":"2026-12-23T11:10:00.123456+00:00"}}}

            """.utf8))
        do {
            _ = try await refused
            XCTFail("expected an error")
        } catch let error as RPCError {
            XCTAssertTrue(ServiceHold.isRefusal(error))
            let until = try XCTUnwrap(error.resumeAt)
            XCTAssertEqual(until.timeIntervalSince1970, 1_798_024_200, accuracy: 1)
            XCTAssertFalse(error.hasNone)
        }

        // Every plugin answered that it has none, not that it couldn't be asked (2026-12-28).
        async let none = connection.call("addon.details", ["type": "series", "id": "tt1"])
        let fourth = try readRequest(toEngine)
        fromEngine.write(Data(
            """
            {"jsonrpc":"2.0","id":\(fourth["id"] as! Int),"error":{"code":-32000,"message":"None has it.",\
            "data":{"has_none":true}}}

            """.utf8))
        do {
            _ = try await none
            XCTFail("expected an error")
        } catch let error as RPCError {
            XCTAssertTrue(error.hasNone)
        }
    }

    func testAClosedEngineFailsWaitingAndLaterCalls() async throws {
        let (connection, toEngine, fromEngine) = makePair()
        let closed = expectation(description: "closed")
        connection.start(onClose: { closed.fulfill() })
        async let waiting = connection.call("library.tracks")
        _ = try readRequest(toEngine)
        try fromEngine.close()
        do {
            _ = try await waiting
            XCTFail("expected an error")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, RPCError.closed)
        }
        await fulfillment(of: [closed], timeout: 5)
        // Told without waiting, it says that it couldn't be: listening time is held then.
        XCTAssertFalse(connection.tell("listening.listened", ["track_id": "t_1", "seconds": 42.5]))
        do {
            _ = try await connection.call("library.tracks")
            XCTFail("expected an error")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, RPCError.closed)
        }
    }

    /// The last thing said as the app closes: sent at once, with nobody left to wait for
    /// the answer, and there for the engine to read after our end has been closed.
    func testSomethingToldAsTheAppClosesIsSentWithoutWaiting() throws {
        let (connection, toEngine, fromEngine) = makePair()
        connection.start()
        XCTAssertTrue(connection.tell("listening.listened", ["track_id": "t_1", "seconds": 42.5]))
        connection.close()
        let request = try readRequest(toEngine)
        XCTAssertEqual(request["method"] as? String, "listening.listened")
        let params = try XCTUnwrap(request["params"] as? [String: Any])
        XCTAssertEqual(params["track_id"] as? String, "t_1")
        XCTAssertEqual(params["seconds"] as? Double, 42.5)
        // Its answer, when one comes, is nobody's: it's let go without a fuss.
        fromEngine.write(Data(
            """
            {"jsonrpc":"2.0","id":\(try XCTUnwrap(request["id"] as? Int)),"result":{"seconds":42.5}}

            """.utf8))
        try fromEngine.close()
    }

    /// 2026-12-24: once our end is closed (the engine stopped, as a profile is switched to), a
    /// request still on its way says it couldn't be sent. It was written to the closed handle,
    /// which Foundation answers with an exception no `try` catches, and the app stopped.
    func testNothingIsWrittenOnceOurEndIsClosed() async throws {
        let (connection, toEngine, fromEngine) = makePair()
        connection.start()
        connection.close()
        XCTAssertFalse(connection.tell("listening.listened", ["track_id": "t_1", "seconds": 1]))
        do {
            _ = try await connection.call("torrent.keeping", ["hashes": []])
            XCTFail("expected an error")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, RPCError.closed)
        }
        XCTAssertTrue(toEngine.availableData.isEmpty)  // the engine is told to stop, and nothing else
        try fromEngine.close()
    }

    /// Our end closed while requests are being written, from other threads, as a profile is
    /// switched to while the app asks the engine things: each says it couldn't be sent, or was,
    /// and nothing stops the app (2026-12-24: one stopped it, the handle closed inside
    /// Foundation's own write).
    func testOurEndClosedWhileRequestsAreWrittenStopsNothing() throws {
        signal(SIGPIPE, SIG_IGN)  // as the app has it (`EngineProcess`)
        for _ in 0..<400 {
            let (connection, toEngine, fromEngine) = makePair()
            connection.start()
            DispatchQueue.concurrentPerform(iterations: 8) { which in
                if which == 3 {
                    connection.close()
                } else {
                    for _ in 0..<12 { _ = connection.tell("torrent.keeping", ["hashes": [String(which)]]) }
                }
            }
            try fromEngine.close()
            try toEngine.close()
        }
    }

    /// A close asked just after a writer looked for one, while it still holds the writing lock,
    /// finds that lock held and leaves the closing to the writer: the writer closes our end once
    /// it lets go (2026-12-24: nobody closed it, and the old engine was never told to stop).
    func testACloseAskedAsAWriterLetsGoStillClosesOurEnd() async throws {
        let (connection, toEngine, fromEngine) = makePair()
        connection.start()
        var once = true
        connection.betweenLookAndLetGo = {
            guard once else { return }
            once = false
            connection.close()  // on the writer's own thread: `writing.try()` fails, as on another
        }
        XCTAssertTrue(connection.tell("torrent.keeping", ["hashes": []]))
        let request = try readRequest(toEngine)
        XCTAssertEqual(request["method"] as? String, "torrent.keeping")
        let ended = expectation(description: "our end closed")
        let handle = toEngine
        DispatchQueue.global().async { if handle.availableData.isEmpty { ended.fulfill() } }
        await fulfillment(of: [ended], timeout: 3)
        try fromEngine.close()
    }

    /// A long request being written when our end is closed is written whole, then our end is
    /// closed by its writer; `close()` doesn't wait for it meanwhile (an engine that has stopped
    /// reading would keep the window waiting).
    func testARequestBeingWrittenIsFinishedBeforeOurEndCloses() async throws {
        let (connection, toEngine, fromEngine) = makePair()
        connection.start()
        let long = String(repeating: "a", count: 1_000_000)  // far more than a pipe holds
        let call = Task { try await connection.call("watching.set", ["watching": long]) }
        // Its first bytes are here, so it's writing; and with the pipe full again behind them it
        // can't finish until more is read (no guess at how soon it starts: a busy runner).
        let first = toEngine.availableData
        XCTAssertFalse(first.isEmpty)
        let began = Date()
        connection.close()
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.2)
        let request = try readRequest(toEngine, after: first)
        XCTAssertEqual(request["method"] as? String, "watching.set")
        XCTAssertEqual((request["params"] as? [String: Any])?["watching"] as? String, long)
        let ended = expectation(description: "our end closed once it was written")
        let handle = toEngine
        DispatchQueue.global().async { if handle.availableData.isEmpty { ended.fulfill() } }
        await fulfillment(of: [ended], timeout: 5)
        try fromEngine.close()  // the engine goes without answering
        do {
            _ = try await call.value
            XCTFail("expected an error")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, RPCError.closed)
        }
    }

    /// Asked after a close, a request is refused at once: not after waiting for a long one under
    /// way to be written (an engine that has stopped reading would keep it waiting for ever).
    func testARequestAfterACloseIsRefusedAtOnceWhileALongOneIsBeingWritten() async throws {
        let (connection, toEngine, fromEngine) = makePair()
        connection.start()
        let long = String(repeating: "a", count: 1_000_000)
        let call = Task { try await connection.call("watching.set", ["watching": long]) }
        let first = toEngine.availableData  // it's writing, and can't finish until more is read
        XCTAssertFalse(first.isEmpty)
        connection.close()
        let refused = expectation(description: "refused at once")
        DispatchQueue.global().async {
            if !connection.tell("torrent.keeping", ["hashes": []]) { refused.fulfill() }
        }
        await fulfillment(of: [refused], timeout: 2)
        _ = try readRequest(toEngine, after: first)  // the long one, written whole
        try fromEngine.close()
        _ = try? await call.value
    }
}

final class ListeningTimeTests: XCTestCase {
    /// Time counts while the song plays, at whatever pace the player says where it is.
    func testOnlyTimeThatWasPlayedIsCounted() {
        var played = PlayedTime()
        for place in stride(from: 0.0, through: 10.0, by: 0.2) { played.moved(to: place) }
        XCTAssertEqual(played.seconds, 10, accuracy: 0.001)

        // Paused: the player says the same place again and again.
        for _ in 0..<50 { played.moved(to: 10) }
        XCTAssertEqual(played.seconds, 10, accuracy: 0.001)

        // Moved along the bar to 3:00, then played for two seconds: only those count.
        played.jumped()
        for place in stride(from: 180.0, through: 182.0, by: 0.2) { played.moved(to: place) }
        XCTAssertEqual(played.seconds, 12, accuracy: 0.001)

        // A jump nobody announced (forward, or back to the start) isn't playing either.
        played.moved(to: 240)
        played.moved(to: 240.2)
        played.moved(to: 0)
        played.moved(to: 0.2)
        XCTAssertEqual(played.seconds, 12.4, accuracy: 0.001)

        // A held-up moment (the Mac was busy) still counts as the playing it was.
        played.moved(to: 1.9)
        XCTAssertEqual(played.seconds, 14.1, accuracy: 0.001)

        // What was counted is taken once, and counting goes on from there.
        XCTAssertEqual(played.take(), 14.1, accuracy: 0.001)
        XCTAssertEqual(played.take(), 0)
        played.moved(to: 2.1)
        XCTAssertEqual(played.seconds, 0.2, accuracy: 0.001)
    }

    func testListeningTimeIsWrittenInMinutesAndSeconds() {
        XCTAssertEqual(listenedTime(255 * 60 + 24), "255 min 24 sec")  // the owner's own example
        XCTAssertEqual(listenedTime(15324.5), "255 min 24 sec")
        XCTAssertEqual(listenedTime(24.9), "24 sec")
        XCTAssertEqual(listenedTime(60), "1 min 0 sec")
        XCTAssertEqual(listenedTime(0), "")
        XCTAssertEqual(listenedTime(0.9), "")
        XCTAssertEqual(listenedTime(-5), "")
        XCTAssertEqual(listenedTime(.nan), "")
        XCTAssertEqual(listenedTime(.infinity), "")
    }

    func testListeningTimeComesWithTheRestOfWhatsKept() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let found = try decoder.decode(
            Listening.self,
            from: Data(
                #"""
                {"favourites": [], "plays": {}, "playlists": [], "library": [],
                 "listened": {"t_1": 15324.5, "t_2": 12}}
                """#.utf8))
        XCTAssertEqual(found.listened, ["t_1": 15324.5, "t_2": 12])
        // An engine from before listening time was kept says nothing of it.
        let older = try decoder.decode(
            Listening.self, from: Data(#"{"favourites": [], "plays": {}, "playlists": []}"#.utf8))
        XCTAssertNil(older.listened)
        let total = try decoder.decode(ListenedTotal.self, from: Data(#"{"seconds": 203.5}"#.utf8))
        XCTAssertEqual(total.seconds, 203.5)
    }
}

final class EngineLocateTests: XCTestCase {
    func testOrder() {
        let app = URL(fileURLWithPath: "/work/project/app/build/Bear Media.app")
        let inProject = "/work/project/.venv/bin/musicorg"
        XCTAssertEqual(
            EngineProcess.locate(
                environment: ["MUSICORG_ENGINE": "/given"], appLocation: app, recorded: "/recorded",
                exists: { _ in true })?.path, "/given")
        XCTAssertEqual(
            EngineProcess.locate(
                environment: [:], appLocation: app, recorded: "/recorded",
                exists: { $0 == inProject || $0 == "/recorded" })?.path, inProject)
        XCTAssertEqual(
            EngineProcess.locate(
                environment: [:], appLocation: URL(fileURLWithPath: "/Applications/M.app"),
                recorded: "/recorded", exists: { $0 == "/recorded" })?.path, "/recorded")
        XCTAssertNil(
            EngineProcess.locate(
                environment: [:], appLocation: app, recorded: nil, exists: { _ in false }))
        // A packed app (for another Mac) uses the engine inside it, before any other.
        let packed = "/Applications/Bear Media.app/Contents/Resources/engine/musicorg"
        XCTAssertEqual(
            EngineProcess.locate(
                environment: [:], appLocation: URL(fileURLWithPath: "/Applications/Bear Media.app"),
                recorded: "/recorded", exists: { $0 == packed || $0 == "/recorded" })?.path, packed)
    }

    /// An engine that has gone leaves nothing running in the app (2026-12-01: its log
    /// stream's reader went on being called with nothing, hundreds of thousands of times a
    /// second, for good: a core at 100% for each engine ever started).
    func testAnEngineThatHasGoneLeavesNothingRunning() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("musicorg")
        try "#!/bin/sh\necho 'the engine stopped' >&2\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let gone = expectation(description: "the engine has gone")
        let engine = try EngineProcess(executable: script)
        engine.connection.start(onClose: { gone.fulfill() })
        wait(for: [gone], timeout: 10)
        Thread.sleep(forTimeInterval: 0.5)

        func processorSeconds() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        }
        let before = processorSeconds()
        Thread.sleep(forTimeInterval: 1)
        let used = processorSeconds() - before
        withExtendedLifetime(engine) {
            XCTAssertLessThan(used, 0.3, "the app kept working after its engine had gone")
            XCTAssertTrue(engine.lastErrors.contains("the engine stopped"))
        }
    }
}

final class SongVideoTests: XCTestCase {
    private func answer(_ sizes: [(String, Int)] = [("1080p60", 1080), ("1080p", 1080), ("720p", 720), ("360p", 360)])
        -> VideoAnswer
    {
        VideoAnswer(
            found: true, videoId: "abcdefghijk", title: "Song", durationS: 245,
            httpHeaders: ["User-Agent": "x"], audioUrl: "https://example.invalid/a",
            qualities: sizes.map {
                .init(label: $0.0, height: $0.1, fps: 30, url: "https://example.invalid/\($0.0)")
            })
    }

    func testReadsTheEnginesAnswer() throws {
        let data = Data(
            """
            {"found": true, "video_id": "abcdefghijk", "title": "Song", "duration_s": 245.0,
             "http_headers": {"User-Agent": "x"}, "audio_url": "https://example.invalid/a",
             "qualities": [{"label": "720p", "height": 720, "fps": 24, "url": "https://example.invalid/v"}]}
            """.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let video = try XCTUnwrap(SongVideo(try decoder.decode(VideoAnswer.self, from: data)))
        XCTAssertEqual(video.videoId, "abcdefghijk")
        XCTAssertEqual(video.length, 245)
        XCTAssertEqual(video.headers, ["User-Agent": "x"])
        XCTAssertEqual(video.qualities.map(\.label), ["720p"])
        XCTAssertNil(video.likes)  // an answer from before likes were sent

        let none = try decoder.decode(VideoAnswer.self, from: Data(#"{"found": false}"#.utf8))
        XCTAssertNil(SongVideo(none))
    }

    func testThumbsUpCountsComeWithWhatPlaysFromYouTube() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let stream = try decoder.decode(
            StreamAnswer.self,
            from: Data(
                #"{"url": "https://example.invalid/a", "http_headers": {}, "duration_s": 199, "likes": 899796}"#
                    .utf8))
        XCTAssertEqual(stream.likes, 899_796)
        let hidden = try decoder.decode(
            StreamAnswer.self,
            from: Data(
                #"{"url": "https://example.invalid/a", "http_headers": {}, "duration_s": 199, "likes": null}"#
                    .utf8))
        XCTAssertNil(hidden.likes)
        let video = VideoAnswer(
            found: true, videoId: "abcdefghijk", durationS: 245,
            audioUrl: "https://example.invalid/a",
            qualities: [.init(label: "720p", height: 720, fps: 24, url: "https://example.invalid/v")],
            likes: 5200)
        XCTAssertEqual(SongVideo(video)?.likes, 5200)
        // Written as YouTube writes them.
        let written = [
            0: "0", 950: "950", 1000: "1K", 5200: "5.2K", 9949: "9.9K", 9950: "10K",
            899_796: "900K", 999_499: "999K", 999_500: "1M", 1_250_000: "1.3M",
            12_000_000: "12M", 2_100_000_000: "2.1B", -5: "0",
        ]
        for (count, words) in written {
            XCTAssertEqual(CompactCount.text(count), words, "\(count)")
        }
    }

    func testAnAnswerThatCantBePlayedIsNoVideo() {
        XCTAssertNil(SongVideo(answer([])))  // no picture
        // A long video says its pictures are playlists with the sound in them.
        XCTAssertEqual(SongVideo(answer())?.segmented, false)
        let long = VideoAnswer(
            found: true, videoId: "abcdefghijk", durationS: 3479,
            audioUrl: "https://example.invalid/sound.m3u8",
            qualities: [.init(label: "720p", height: 720, fps: 30, url: "http://127.0.0.1:1/k/n.m3u8")],
            segmented: true)
        XCTAssertEqual(SongVideo(long)?.segmented, true)
        XCTAssertNil(SongVideo(VideoAnswer(found: true, videoId: "abcdefghijk", durationS: 245)))
        let noLength = VideoAnswer(
            found: true, videoId: "abcdefghijk", audioUrl: "https://example.invalid/a",
            qualities: [.init(label: "720p", height: 720, fps: 24, url: "https://example.invalid/v")])
        XCTAssertNil(SongVideo(noLength))
    }

    func testThePictureThatsChosen() throws {
        let video = try XCTUnwrap(SongVideo(answer()))
        XCTAssertEqual(video.quality(for: nil).label, "1080p60")  // the sharpest
        XCTAssertEqual(video.quality(for: .init(height: 1080, label: "1080p")).label, "1080p")
        XCTAssertEqual(video.quality(for: .init(height: 720, label: "720p")).label, "720p")
        // Not on offer for this video: the sharpest that's no bigger, else the smallest.
        XCTAssertEqual(video.quality(for: .init(height: 480, label: "480p")).label, "360p")
        XCTAssertEqual(video.quality(for: .init(height: 720, label: "720p60")).label, "720p")
        XCTAssertEqual(video.quality(for: .init(height: 144, label: "144p")).label, "360p")
    }

    func testOnlyAVideoAsLongAsTheSongKeepsItsTime() throws {
        let video = try XCTUnwrap(SongVideo(answer()))  // 245 s
        XCTAssertTrue(video.keepsTime(with: 245))
        XCTAssertTrue(video.keepsTime(with: 243.4))
        XCTAssertFalse(video.keepsTime(with: 236))  // the video has an intro
        XCTAssertFalse(video.keepsTime(with: nil))
    }

    func testAVideoNeverStartsASongAllOverAgainByItself() throws {
        let video = try XCTUnwrap(SongVideo(answer()))
        // The song second for second: it takes over where the song is.
        XCTAssertEqual(video.takesOver(at: 37, keepsTime: true, asked: false), 37)
        // Another cut can only start from its own beginning: at once, or when it's asked for.
        XCTAssertEqual(video.takesOver(at: 2, keepsTime: false, asked: false), 0)
        XCTAssertNil(video.takesOver(at: 15, keepsTime: false, asked: false))
        XCTAssertNil(video.takesOver(at: 150, keepsTime: false, asked: false))
        XCTAssertEqual(video.takesOver(at: 150, keepsTime: false, asked: true), 0)
    }

    func testTheSongGoesOnFromWhereItsVideoWas() throws {
        let video = try XCTUnwrap(SongVideo(answer()))
        XCTAssertEqual(video.placeInSong(at: 80, keepsTime: true, songLength: 245), 80)
        XCTAssertEqual(video.placeInSong(at: 80, keepsTime: false, songLength: 200), 80)
        XCTAssertEqual(video.placeInSong(at: 230, keepsTime: false, songLength: 200), 0)
        XCTAssertEqual(video.placeInSong(at: 230, keepsTime: false, songLength: nil), 230)
    }

    // MARK: Discover

    func testAPickIsPlayableAndGoesBackAsTheEngineGaveIt() throws {
        let json = """
            {"picks": [{"video_id": "abcdefghijk", "title": "Song", "artists": ["A", "B"],
              "album": "Album", "album_browse_id": "MPRE", "duration_s": 187, "is_explicit": null,
              "is_official_audio": true, "video_type": "MUSIC_VIDEO_TYPE_ATV", "year": "2003",
              "thumbnail": "https://example.invalid/t.jpg",
              "why": "On the radio for 3 of your songs", "hits": 3, "genre": "Hip Hop"}],
             "wanted": 10, "radios": 4, "seeds": [], "note": null}
            """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let answer = try decoder.decode(DiscoverAnswer.self, from: Data(json.utf8))
        let pick = answer.picks[0]
        XCTAssertEqual(pick.why, "On the radio for 3 of your songs")
        XCTAssertEqual(pick.artistName, "A, B")
        XCTAssertEqual(pick.result.track.videoId, "abcdefghijk")
        XCTAssertEqual(pick.result.track.durationS, 187)
        XCTAssertNil(answer.note)
        let back = pick.candidate
        XCTAssertEqual(
            Set(back.keys),
            ["video_id", "title", "artists", "album", "album_browse_id", "duration_s",
             "video_type", "year", "thumbnail", "genre"])
        XCTAssertEqual(back["video_id"] as? String, "abcdefghijk")
        XCTAssertEqual(back["duration_s"] as? Int, 187)
        XCTAssertEqual(back["artists"] as? [String], ["A", "B"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(back))
    }

    func testDiscoverSeeds() {
        XCTAssertEqual(DiscoverSeed.library.params, ["kind": "library"])
        XCTAssertEqual(DiscoverSeed.mostPlayed.params, ["kind": "most_played"])
        XCTAssertEqual(DiscoverSeed.topArtist.params, ["kind": "top_artist"])
        XCTAssertEqual(
            DiscoverSeed.playlist("pl_1").params, ["kind": "playlist", "playlist_id": "pl_1"])
        XCTAssertEqual(DiscoverSeed.genre("hip hop").params, ["kind": "genre", "name": "hip hop"])
        XCTAssertEqual(DiscoverSeed.lastfm.params, ["kind": "lastfm"])
        XCTAssertEqual(FindChoice(start: .lastfm).seeds(playlists: []), [.lastfm])
        XCTAssertEqual(
            DiscoverSeed.artists(" Linkin Park, Korn ;linkin park,, "),
            [.artist("Linkin Park"), .artist("Korn")])
        XCTAssertEqual(DiscoverSeed.artists("  "), [])
    }

    func testFindsStartingPointsTogether() {
        let playlists: Set<String> = ["pl_1"]
        let trip = FindChoice(start: .playlist, playlistId: "pl_1")
        let rock = FindChoice(start: .genre, genre: " Rock ")
        XCTAssertEqual(
            FindChoice.seeds(of: [trip, rock], playlists: playlists),
            [.playlist("pl_1"), .genre("Rock")])
        // Several artists in one box, and the same thing asked for twice.
        let artists = FindChoice(start: .artist, artist: "Linkin Park, Korn")
        XCTAssertEqual(
            FindChoice.seeds(of: [artists, rock, rock, FindChoice(start: .library)], playlists: []),
            [.artist("Linkin Park"), .artist("Korn"), .genre("Rock"), .library])
        // A box that's still empty, or a playlist that has gone: nothing is asked yet.
        XCTAssertEqual(FindChoice.seeds(of: [rock, FindChoice(start: .artist)], playlists: []), [])
        XCTAssertEqual(FindChoice.seeds(of: [trip], playlists: []), [])
        XCTAssertEqual(FindChoice.seeds(of: [], playlists: []), [])
        // Its playlist deleted, or another profile's: the first there is takes its place.
        XCTAssertEqual(trip.among(playlists: ["pl_2", "pl_1"]), trip)
        XCTAssertEqual(trip.among(playlists: ["pl_2", "pl_3"]).playlistId, "pl_2")
        XCTAssertEqual(trip.among(playlists: ["pl_2", "pl_3"]).id, trip.id)
        XCTAssertEqual(trip.among(playlists: []), trip)
        XCTAssertEqual(FindChoice(start: .mostPlayed).seeds(playlists: []), [.mostPlayed])
        XCTAssertEqual(FindChoice(start: .topArtist).seeds(playlists: []), [.topArtist])
        // Never more than the engine takes.
        let many = FindChoice(start: .artist, artist: (1...12).map { "Band \($0)" }.joined(separator: ","))
        XCTAssertEqual(FindChoice.seeds(of: [many], playlists: []).count, 8)
    }

    func testLinksToASongElsewhere() {
        XCTAssertEqual(
            ElsewhereLink.spotify.url(title: "What's New?", artist: "AC/DC")?.absoluteString,
            "https://open.spotify.com/search/AC/DC%20What's%20New%3F")
        XCTAssertEqual(
            ElsewhereLink.appleMusic.url(title: "Numb", artist: "Linkin Park")?.absoluteString,
            "https://music.apple.com/search?term=Linkin%20Park%20Numb")
        XCTAssertEqual(
            ElsewhereLink.soundCloud.url(title: "A & B", artist: "C")?.absoluteString,
            "https://soundcloud.com/search?q=C%20A%20%26%20B")
        XCTAssertNil(ElsewhereLink.spotify.url(title: " ", artist: ""))
    }

    func testADownloadSaysHowFarAlongItIs() throws {
        let json = """
            {"downloads": [
              {"job_id": 1, "batch_id": "b", "state": "running", "reason": null, "message": null,
               "video_id": "abcdefghijk", "title": "Song", "artists": ["A"], "video": false,
               "height": null, "fps": null, "thumbnail": null, "progress": 0.428},
              {"job_id": 2, "batch_id": "b", "state": "queued", "reason": null, "message": null,
               "video_id": "lmnopqrstuv", "title": "Other", "artists": [], "video": true,
               "height": 720, "fps": 30, "thumbnail": null, "progress": null}]}
            """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let found = try decoder.decode(DownloadsAnswer.self, from: Data(json.utf8)).downloads
        XCTAssertEqual(found[0].percent, 42)
        XCTAssertEqual(found[0].progressNote, "Downloading… 42%")
        XCTAssertNil(found[1].percent)
        XCTAssertEqual(found[1].progressNote, "Waiting its turn…")
        XCTAssertEqual(
            PendingDownload(jobId: 3, state: "running").progressNote, "Downloading…")
        XCTAssertEqual(
            PendingDownload(jobId: 3, state: "running", progress: 1).progressNote,
            "Checking and naming it…")
        // Asked for once already: why it didn't come, not that it's waiting its turn (2026-12-28).
        let again = PendingDownload(
            jobId: 4, state: "queued", message: "The internet can't be reached just now. Try again in a moment.")
        XCTAssertEqual(
            again.progressNote, "It will be tried again by itself. The internet can't be reached just now.")
        XCTAssertNil(PendingDownload(jobId: 4, state: "running", message: "It was refused.").tryingAgain)
        XCTAssertNil(PendingDownload(jobId: 4, state: "failed", message: "It was refused.").tryingAgain)
        XCTAssertNil(PendingDownload(jobId: 3, state: "queued", progress: 0.5).percent)
        XCTAssertEqual(PendingDownload(jobId: 3, state: "running", progress: 1.7).percent, 100)
    }

    func testDownloadsAreGroupedIntoVideosAndSongs() throws {
        func track(_ path: String, _ title: String) throws -> Track {
            Track(path: path, title: title, video: path.hasSuffix(".mp4") ? true : nil)
        }
        let newest = try track("Music/Videos/Band/Clip.mp4", "Clip")
        let song = try track("Music/Band/Album/01 Tune.m4a", "Tune")
        let older = try track("Music/Videos/Band/Old Clip.mp4", "Old Clip")
        XCTAssertTrue(newest.isVideo)
        XCTAssertFalse(song.isVideo)
        let videosFirst = DownloadGroups.byKind([newest, song, older], videosFirst: true)
        XCTAssertEqual(videosFirst.map(\.name), ["Videos", "Songs"])
        XCTAssertEqual(videosFirst[0].tracks.map(\.title), ["Clip", "Old Clip"])  // order kept
        XCTAssertEqual(
            DownloadGroups.byKind([newest, song], videosFirst: false).map(\.name), ["Songs", "Videos"])
        // An empty box isn't shown.
        XCTAssertEqual(DownloadGroups.byKind([song], videosFirst: true).map(\.name), ["Songs"])
    }

    func testTheGuidesWords() {
        XCTAssertEqual(DiscoverSeed.typed("Hip hop").params, ["kind": "typed", "name": "Hip hop"])
        XCTAssertEqual(Guided.count(from: " 250 "), 250)
        XCTAssertNil(Guided.count(from: "0"))
        XCTAssertEqual(Guided.count(from: "501"), 500)  // the most at once (2026-12-27: Return did nothing)
        XCTAssertEqual(Guided.count(from: "1,000"), 500)
        XCTAssertNil(Guided.count(from: "-5"))
        XCTAssertNil(Guided.count(from: "lots"))
        typealias Seed = DiscoverAnswer.Seed
        XCTAssertEqual(
            Guided.what(237, from: [Seed(kind: "genre", label: "Hip hop")]), "237 hip hop songs")
        XCTAssertEqual(
            Guided.what(50, from: [Seed(kind: "artist", label: "Linkin Park")]),
            "50 songs by Linkin Park and artists like them")
        XCTAssertEqual(
            Guided.what(1, from: [Seed(kind: "library", label: "your library")]),
            "1 song like the ones in your library")
        XCTAssertEqual(
            Guided.what(10, from: [Seed(kind: "most_played", label: "your most played")]),
            "10 songs like the ones you play most")
        XCTAssertEqual(
            Guided.what(25, from: [Seed(kind: "lastfm", label: "your Last.fm")]),
            "25 songs like your most played on Last.fm")
        XCTAssertEqual(Guided.what(10, from: []), "10 songs")
    }

    func testWhatADownloadTakesIsSaidBeforeItStarts() {
        let roomy = Guided.takes(25, minutes: 150, allowance: 25, limit: 250)
        XCTAssertTrue(roomy.contains("about 2½ hours") && !roomy.contains("limit"))
        XCTAssertTrue(Guided.downloadNote(takes: roomy).hasSuffix("anything you already have. " + roomy))
        // 2026-12-29: the day's limit was used up, and the question said how many minutes it takes.
        XCTAssertEqual(
            Guided.takes(25, minutes: 50, allowance: 0, limit: 250),
            "Your limit of 250 downloads in 24 hours is used up for now, so they start by themselves as it frees up.")
        XCTAssertTrue(
            Guided.takes(400, minutes: 800, days: 2, allowance: 250, limit: 250)
                .hasSuffix("the other 150 start by themselves as it frees up, over about 2 days."))
        XCTAssertTrue(
            Guided.takes(1, minutes: 2, allowance: -4, limit: 250).contains("so it starts by itself as it frees up"))
    }

    private func song(_ n: Int, _ title: String, artist: String) -> Track {
        Track(
            path: "Music/\(artist)/\(n) \(title).m4a", title: title, artist: artist, albumArtist: artist,
            trackId: "t_\(n)")
    }

    func testTheOwnersSideOfAnArtistsPageIsTheArtistTheyClicked() {
        let library = Library(tracks: [song(1, "One", artist: "Some Uploader"), song(2, "Two", artist: "JAY-Z")])
        // The service has no page for an uploader: what it found is the nearest, somebody else.
        XCTAssertEqual(library.whose("Some Loader", asked: "Some Uploader"), "Some Uploader")
        XCTAssertEqual(library.whose("JAY-Z", asked: "jayzee"), "JAY-Z")
        XCTAssertEqual(library.whose("Air", asked: nil), "Air")
        XCTAssertEqual(library.whose("Air", asked: "Nobody Here"), "Air")
    }

    func testASongDeletedIsNotInTheLibraryOnItsArtistsPage() {
        func on(_ id: String, _ title: String, owned: Bool = true) -> ArtistSong {
            ArtistSong(candidate: ImportCandidate(videoId: id, title: title, artists: ["Air"]), owned: owned)
        }
        let (one, two, twin) = (song(1, "One", artist: "Air"), song(2, "Two", artist: "Air"), song(3, "two", artist: "Air"))
        let songs = [on("a", "One"), on("b", "Two"), on("c", "Three")]
        let marks = { (gone: [Track], left: [Track]) in
            ArtistSongs.after(losing: gone, songs, library: Library(tracks: left)).map(\.owned)
        }
        XCTAssertEqual(marks([one], [two]), [false, true, true])
        XCTAssertEqual(marks([two], [one, twin]), [true, true, true])  // the other copy of it is still here
        XCTAssertEqual(marks([song(4, "One", artist: "Phoenix")], []), [true, true, true])
        // By the service's own id too, whatever its title is in the library now.
        func renamed(_ id: String) -> Track {
            Track(
                path: "Music/Air/\(id).m4a", title: "Another Name", artist: "Somebody", albumArtist: "Somebody",
                trackId: "t_\(id)", sourceId: id)
        }
        XCTAssertEqual(marks([renamed("a")], [two]), [false, true, true])
        XCTAssertEqual(marks([one], [renamed("a")]), [true, true, true])
    }

    func testWhatADownloadStartedAutomaticallySays() {
        typealias Seed = DiscoverAnswer.Seed
        let hipHop = [Seed(kind: "genre", label: "Hip hop")]
        let all = Guided.startedNote(
            250, from: hipHop, wanted: 250, minutes: 95, allowance: 250, limit: 250)
        XCTAssertTrue(all.hasPrefix("250 hip hop songs are on the way. It takes about 1½ hours"))
        XCTAssertTrue(all.hasSuffix("the Mac stays awake while they download."))
        XCTAssertFalse(all.contains("limit"))
        // Fewer were new than were asked for.
        let fewer = Guided.startedNote(
            37, from: hipHop, wanted: 50, minutes: 20, allowance: 250, limit: 250)
        XCTAssertTrue(fewer.hasPrefix("37 hip hop songs are on the way (50 were asked for;"))
        // Some of today's limit is used already: the rest wait, and that's said.
        let some = Guided.startedNote(
            250, from: hipHop, wanted: 250, minutes: 95, allowance: 120, limit: 250)
        XCTAssertTrue(some.contains("has room for 120 now; the other 130 start by themselves"))
        XCTAssertFalse(some.contains("It takes"))
        let none = Guided.startedNote(
            10, from: [], wanted: 10, minutes: 5, allowance: -3, limit: 250)
        XCTAssertTrue(none.hasPrefix("10 songs are on the way. Your limit of 250"))
        XCTAssertTrue(none.contains("used up for now"))
        let one = Guided.startedNote(1, from: [], wanted: 1, minutes: 1, allowance: 9, limit: 250)
        XCTAssertTrue(one.hasPrefix("1 song is on the way. It takes about a minute"))
    }

    func testHowManyAreOnTheWayAndHowLongThatIs() {
        XCTAssertEqual(QueueStatus().onTheWay(3), "3 downloads on the way")
        XCTAssertEqual(QueueStatus(timeLeftS: 60).onTheWay(1), "1 download on the way")
        XCTAssertEqual(
            QueueStatus(timeLeftS: 480).onTheWay(5), "5 downloads on the way · about 8 minutes to go")
        XCTAssertTrue(
            QueueStatus(timeLeftS: 3 * 86400 + 6 * 3600).onTheWay(1000).hasSuffix("about 3½ days to go"))
        XCTAssertEqual(roughTime(minutes: 47 * 60), "about 47 hours")
        XCTAssertEqual(roughTime(minutes: 48 * 60), "about 2 days")
    }

    func testWhyWaitingDownloadsAreNotMoving() {
        let clock: (Date) -> String = { _ in "3:10 pm" }
        XCTAssertNil(QueueStatus(state: "running", queued: 40, running: 1).holdUp(clock: clock))
        XCTAssertNil(QueueStatus().holdUp(clock: clock))
        let limit = QueueStatus(
            queued: 30, dailyCount: 250, dailyCap: 250,
            dailyResumeAt: "2026-10-03T05:10:00.250000Z")
        XCTAssertEqual(
            limit.holdUp(clock: clock),
            "That's 250 downloads in 24 hours, your daily limit. The rest carry on by "
                + "themselves from 3:10 pm.")
        let refused = QueueStatus(state: "paused_by_youtube", resumeAt: "2026-10-03T05:10:00Z")
        XCTAssertTrue(refused.holdUp(clock: clock)?.contains("resting until 3:10 pm") == true)
        XCTAssertTrue(
            QueueStatus(state: "paused_by_youtube").holdUp(clock: clock)?
                .contains("for a few hours") == true)
        // Songs from SoundCloud go on in it (2026-12-27), and it says so.
        XCTAssertEqual(
            QueueStatus(
                state: "paused_by_youtube", soundcloudGoesOn: true, resumeAt: "2026-10-03T05:10:00Z"
            ).holdUp(clock: clock),
            "The service is slowing this Mac down, so downloads are resting until 3:10 pm. They carry on "
                + "by themselves after that. Songs from SoundCloud go on meanwhile.")
        XCTAssertEqual(
            QueueStatus(
                state: "paused_by_youtube", signInNote: "Set one up.", soundcloudGoesOn: true,
                resumeAt: "2026-10-03T05:10:00Z"
            ).holdUp(clock: clock),
            "The service wants to check this Mac isn't a bot, so downloads are resting until 3:10 pm, then "
                + "one tries again. Songs from SoundCloud go on meanwhile. Set one up.")
        XCTAssertFalse(refused.holdUp(clock: clock)?.contains("SoundCloud") == true)
        XCTAssertEqual(QueueStatus(state: "paused").holdUp(clock: clock), "Downloads are paused.")
        // The queue's own hold says why itself, and can be lifted; the service's refusal can't.
        let held = QueueStatus(state: "held", reason: "The drive that holds the library is full.")
        XCTAssertEqual(held.holdUp(clock: clock), "The drive that holds the library is full.")
        XCTAssertNotNil(QueueStatus(state: "held").holdUp(clock: clock))
        XCTAssertEqual(
            QueueStatus(state: "held", reason: "Three songs failed alike.", resumeAt: "2026-10-03T05:10:00Z")
                .holdUp(clock: clock),
            "Three songs failed alike. Downloads carry on by themselves from 3:10 pm.")
        XCTAssertTrue(held.canResume)
        // Try Now: only while it wants to know who's asking, which one more song may pass.
        XCTAssertFalse(refused.canTryNow)
        XCTAssertFalse(held.canTryNow)
        XCTAssertTrue(
            QueueStatus(state: "paused_by_youtube", signInNote: "Set one up.").canTryNow)
        XCTAssertTrue(QueueStatus(state: "paused").canResume)
        XCTAssertFalse(refused.canResume)
        XCTAssertFalse(limit.canResume)
        // Pause Downloads (2026-12-25): while they're going, or at the day's limit; not while
        // they're paused, held or refused already, which is what the page says then.
        XCTAssertTrue(QueueStatus(state: "running", queued: 40, running: 1).canPause)
        XCTAssertTrue(limit.canPause)
        for stopped in [QueueStatus(state: "paused"), held, refused] { XCTAssertFalse(stopped.canPause) }
        XCTAssertTrue(QueueStatus(state: "paused").isPaused)
        XCTAssertFalse(held.isPaused)
        // The engine's times, with and without parts of a second.
        XCTAssertNotNil(engineDate("2026-10-03T05:10:00.250000Z"))
        XCTAssertEqual(
            engineDate("2026-10-03T05:10:00.000000Z"), engineDate("2026-10-03T05:10:00Z"))
        XCTAssertNil(engineDate(nil))
        XCTAssertNil(engineDate("soon"))
    }

    func testQueueStatusIsRead() throws {
        let json = """
            {"state": "idle", "reason": null, "resume_at": null, "queued": 12, "running": 0,
             "done": 240, "failed": 0, "needs_review": 1, "daily_count": 250, "daily_cap": 250,
             "daily_resume_at": "2026-10-03T05:10:00.250000Z", "soundcloud_goes_on": true}
            """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let status = try decoder.decode(QueueStatus.self, from: Data(json.utf8))
        XCTAssertEqual(status.queued, 12)
        XCTAssertEqual(status.dailyCount, 250)
        XCTAssertNotNil(engineDate(status.dailyResumeAt))
        XCTAssertEqual(status.soundcloudGoesOn, true)
    }

    func testAnImportIsRead() throws {
        let json = """
            {"source": "youtube", "name": "Road Trip", "tracks": [
              {"title": "Tune", "artists": ["Band", "Guest"], "album": null, "duration_s": 214,
               "is_explicit": true,
               "candidate": {"video_id": "songCCCCCCC", "title": "Tune", "artists": ["Band"],
                             "album": "Tunes", "album_browse_id": "MPREb_1", "duration_s": 214,
                             "is_explicit": true, "video_type": "MUSIC_VIDEO_TYPE_ATV",
                             "year": null, "thumbnail": null, "is_official_audio": true}}]}
            """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let playlist = try decoder.decode(ImportedPlaylist.self, from: Data(json.utf8))
        XCTAssertEqual(playlist.name, "Road Trip")
        let track = try XCTUnwrap(playlist.tracks.first)
        XCTAssertEqual(track.artistName, "Band, Guest")
        // It goes back to the engine as it came.
        let back = track.params
        XCTAssertEqual(back["title"] as? String, "Tune")
        XCTAssertEqual(back["duration_s"] as? Int, 214)
        XCTAssertEqual(back["is_explicit"] as? Bool, true)
        XCTAssertNil(back["album"])
        let candidate = try XCTUnwrap(back["candidate"] as? [String: Any])
        XCTAssertEqual(candidate["video_id"] as? String, "songCCCCCCC")
        XCTAssertEqual(candidate["video_type"] as? String, "MUSIC_VIDEO_TYPE_ATV")
        XCTAssertEqual(candidate["album_browse_id"] as? String, "MPREb_1")
        XCTAssertEqual(track.candidate?.result.videoId, "songCCCCCCC")

        let answer = try decoder.decode(
            ImportFindAnswer.self,
            from: Data(
                """
                {"found": [{"state": "owned", "track_id": "t_1"}, {"state": "not_found"},
                           {"state": "something new"}]}
                """.utf8))
        XCTAssertEqual(answer.found.map(\.kind), [.owned, .notFound, .notFound])
        XCTAssertEqual(answer.found.first?.trackId, "t_1")
    }

    func testUpNextPlaysAfterTheSongPlayingInTheOrderAsked() {
        func song(_ title: String) -> Track { Track(path: "yt:\(title)", title: title) }
        var queue = PlayQueue()
        XCTAssertFalse(queue.queueNext(song("lonely")))  // nothing playing to put it after
        queue.play([song("a"), song("b"), song("c")], startAt: 0)
        XCTAssertTrue(queue.queueNext(song("x")))
        XCTAssertTrue(queue.queueNext(song("y")))
        XCTAssertEqual(queue.upNext.map(\.title), ["x", "y", "b", "c"])
        XCTAssertEqual(queue.advance()?.title, "x")
        // Asked for while x plays: after y, which was asked for first.
        XCTAssertTrue(queue.queueNext(song("z")))
        XCTAssertEqual(queue.upNext.map(\.title), ["y", "z", "b", "c"])
        // Pressed again: it comes back out; the song playing stays where it is.
        XCTAssertTrue(queue.removeUpcoming(song("y").id))
        XCTAssertEqual(queue.upNext.map(\.title), ["z", "b", "c"])
        XCTAssertFalse(queue.removeUpcoming(song("x").id))  // playing now
        XCTAssertFalse(queue.removeUpcoming(song("nope").id))
        XCTAssertTrue(queue.queueNext(song("v")))  // still after z, the other one asked for
        XCTAssertEqual(queue.upNext.map(\.title), ["z", "v", "b", "c"])
        // A new list starts afresh.
        queue.play([song("d")], startAt: 0)
        XCTAssertTrue(queue.queueNext(song("w")))
        XCTAssertEqual(queue.upNext.map(\.title), ["w"])
        // A result is kept and read back whole (the YouTube Queue is saved this way).
        let result = SearchResult(videoId: "DuQGokwsWF8", title: "T", artists: ["A"], durationS: 130)
        let saved = try? JSONEncoder().encode([result])
        XCTAssertEqual(saved.flatMap { try? JSONDecoder().decode([SearchResult].self, from: $0) }, [result])
    }

    func testProfilesKeepPeopleApart() throws {
        // Before profiles there was one library: it becomes the first profile's.
        var list = ProfileList(firstNamed: "  D ", libraryRoot: "/Volumes/Music/Library")
        XCTAssertEqual(list.current, Profile(id: "default", name: "D", libraryRoot: "/Volumes/Music/Library"))
        XCTAssertEqual(ProfileList(firstNamed: " ", libraryRoot: nil).current.name, "Me")

        // A new profile gets a folder of its own in the Music folder, named after it.
        let music = "/Users/someone/Music"
        XCTAssertEqual(list.suggestedRoot(for: " C ", in: music), "/Users/someone/Music/Music C")
        XCTAssertEqual(
            list.suggestedRoot(for: "Kids / 1:2", in: music), "/Users/someone/Music/Music Kids  12")
        XCTAssertNil(list.suggestedRoot(for: " . ", in: music))
        XCTAssertNil(list.suggestedRoot(for: "C", in: nil))
        // Even with no library of its own yet, the first profile's list can suggest one.
        XCTAssertEqual(
            ProfileList(firstNamed: "D", libraryRoot: nil).suggestedRoot(for: "C", in: music),
            "/Users/someone/Music/Music C")
        // A folder that's there already is never suggested: the next free name is.
        XCTAssertEqual(
            list.suggestedRoot(for: "C", in: music) { $0.hasSuffix("/Music C") },
            "/Users/someone/Music/Music C 2")
        let made = try list.add(name: "  C  ", libraryRoot: "/Volumes/Music/Library (C)") { "p_1" }
        XCTAssertEqual(made, Profile(id: "p_1", name: "C", libraryRoot: "/Volumes/Music/Library (C)", isNew: true))
        XCTAssertFalse(made.isChild)
        // Nor one that's another profile's, however it's written.
        var two = ProfileList(firstNamed: "D", libraryRoot: "/Users/someone/Music/music kids")
        XCTAssertEqual(
            two.suggestedRoot(for: "Kids", in: music), "/Users/someone/Music/Music Kids 2")
        // A child's profile is marked as one, and the mark can be changed.
        let kids = try two.add(name: "Kids", libraryRoot: "/k", isChild: true) { "p_k" }
        XCTAssertTrue(kids.isChild)
        two.setChild("p_k", false)
        XCTAssertEqual(two.profile("p_k")?.isChild, false)
        two.setChild("p_k", true)
        // A list saved before the mark existed still reads, with nobody a child.
        let old = Data(
            #"{"profiles":[{"id":"default","name":"D","libraryRoot":"/x","isNew":false}],"currentId":"default"}"#
                .utf8)
        XCTAssertEqual(try JSONDecoder().decode(ProfileList.self, from: old).current.isChild, false)
        XCTAssertEqual(
            try JSONDecoder().decode(ProfileList.self, from: JSONEncoder().encode(two)), two)
        XCTAssertEqual(list.current.id, "default")  // adding doesn't switch

        // Names are one each, whatever their capitals; and so are folders.
        XCTAssertThrowsError(try list.add(name: "c", libraryRoot: "/x")) {
            XCTAssertEqual($0 as? ProfileList.Problem, .taken("C"))
        }
        XCTAssertThrowsError(try list.add(name: "", libraryRoot: "/x")) {
            XCTAssertEqual($0 as? ProfileList.Problem, .noName)
        }
        XCTAssertThrowsError(try list.add(name: String(repeating: "n", count: 41), libraryRoot: "/x")) {
            XCTAssertEqual($0 as? ProfileList.Problem, .tooLong)
        }
        XCTAssertThrowsError(try list.add(name: "Kids", libraryRoot: "/Volumes/Music/library/")) {
            XCTAssertEqual($0 as? ProfileList.Problem, .sameFolder("D"))
        }
        XCTAssertTrue(
            ProfileList.Problem.sameFolder("D").localizedDescription.contains("would be mixed"))
        try list.add(name: "Kids", libraryRoot: "/Volumes/Music/Library (Kids)") { "p_1" }  // an id in use
        XCTAssertEqual(Set(list.profiles.map(\.id)).count, 3)

        // Switching, and what can't be removed.
        list.switchTo("p_1")
        XCTAssertEqual(list.current.name, "C")
        list.libraryMade(for: "p_1")  // the engine has made it
        XCTAssertFalse(list.current.isNew)
        XCTAssertEqual(list.current.libraryRoot, "/Volumes/Music/Library (C)")
        // Another chosen while it was being made: only the one it was made for is changed.
        XCTAssertEqual(list.profiles.first { $0.name == "Kids" }?.isNew, true)
        list.switchTo("nobody")
        XCTAssertEqual(list.current.id, "p_1")
        XCTAssertThrowsError(try list.remove("p_1")) {
            XCTAssertEqual($0 as? ProfileList.Problem, .inUse)
        }
        try list.rename("default", to: "Dad")
        XCTAssertThrowsError(try list.rename("default", to: "kids"))
        try list.rename("default", to: "dad")  // its own name, in other capitals
        try list.remove("default")
        XCTAssertEqual(list.profiles.map(\.name), ["C", "Kids"])
        var one = ProfileList(firstNamed: "D", libraryRoot: nil)
        XCTAssertThrowsError(try one.remove("default")) {
            XCTAssertEqual($0 as? ProfileList.Problem, .lastOne)
        }

        // It's saved and read back whole.
        let saved = try JSONEncoder().encode(list)
        XCTAssertEqual(try JSONDecoder().decode(ProfileList.self, from: saved), list)
        XCTAssertTrue(ProfileList.newId().hasPrefix("p_"))
        XCTAssertEqual(ProfileList.newId().count, 10)
    }

    func testAPlaylistSentToAnotherProfileIsNamedSoNothingIsMixed() {
        let sent = PendingShare(sourceRoot: "/L (C)", paths: ["Music/A/B/01 T.m4a"], playlistName: "Road Trip", fromName: "C")
        XCTAssertEqual(sent.nameHere(among: ["Chill"]), "Road Trip")
        // One that couldn't be copied waits for the next opening, three times at most.
        XCTAssertEqual(sent.afterFailing(engineStopped: true), sent)
        let second = sent.afterFailing(engineStopped: false)
        XCTAssertEqual(second?.failures, 1)
        XCTAssertNotNil(second?.afterFailing(engineStopped: false))
        XCTAssertNil(second?.afterFailing(engineStopped: false)?.afterFailing(engineStopped: false))
        XCTAssertEqual(sent.nameHere(among: ["road trip"]), "Road Trip (from C)")
        XCTAssertEqual(sent.nameHere(among: ["Road Trip", "Road Trip (from C)"]), "Road Trip (from C 2)")
        // What's waiting to be copied isn't any one profile's setting.
        XCTAssertFalse(ProfileSettings.belongsToProfile("pendingShares"))
        let saved = try? JSONEncoder().encode(["p_1": [sent]])
        XCTAssertEqual(
            saved.flatMap { try? JSONDecoder().decode([String: [PendingShare]].self, from: $0) },
            ["p_1": [sent]])
    }

    func testWhichSettingsBelongToAProfile() {
        let saved: [String: Any] = [
            "findArtist": "Linkin Park", "sidebarLibrary": "songs,albums", "importSource": "spotify",
            "profiles": Data(), "libraryRoot": "/somewhere", "profileSettings.default": ["a": 1],
            "NSWindow Frame main": "0 0 800 600", "AppleLanguages": ["en"],
        ]
        XCTAssertEqual(
            Set(ProfileSettings.toKeep(saved).keys), ["findArtist", "sidebarLibrary", "importSource"])
        // Switching to someone with other settings: theirs are set, and what only the
        // first person had goes back to the app's own default.
        let theirs: [String: Any] = ["findArtist": "Phoenix", "libraryRoot": "/not theirs to set"]
        let changes = ProfileSettings.changes(from: saved, to: theirs)
        XCTAssertEqual(changes.set.keys.sorted(), ["findArtist"])
        XCTAssertEqual(changes.set["findArtist"] as? String, "Phoenix")
        XCTAssertEqual(changes.remove, ["importSource", "sidebarLibrary"])
        // A brand new profile starts from the app's defaults.
        XCTAssertEqual(
            ProfileSettings.changes(from: saved, to: [:]).remove,
            ["findArtist", "importSource", "sidebarLibrary"])
    }

    func testTheLookIsReadBackAndIsTheComputersOwn() {
        XCTAssertEqual(AppLook(saved: nil), .native)
        XCTAssertEqual(AppLook(saved: "warm"), .warm)
        // A look from a newer version, or a typo: the app opens as it always did.
        XCTAssertEqual(AppLook(saved: "neon"), .native)
        XCTAssertEqual(
            AppLook.allCases.map(\.title), ["Apple Native Build", "Warm Look", "Black and White", "White and Black"])
        XCTAssertEqual(AppLook(saved: "blackWhite"), .blackWhite)
        XCTAssertEqual(AppLook(saved: "whiteBlack"), .whiteBlack)
        // Only the black-and-white look has these colours, and only the native look keeps
        // macOS's title bar.
        XCTAssertEqual(AppLook.allCases.filter(\.isMono), [.blackWhite, .whiteBlack])
        XCTAssertEqual(AppLook.blackWhite.mono, .black)
        XCTAssertEqual(AppLook.whiteBlack.mono, .white)
        XCTAssertNil(AppLook.warm.mono)
        XCTAssertEqual(AppLook.allCases.filter { !$0.seeThroughTitleBar }, [.native])
        // The look is put on when the app opens, so it isn't put away with a profile's
        // settings; nor is the highlight colour macOS keeps for the app.
        XCTAssertFalse(ProfileSettings.belongsToProfile(AppLook.key))
        XCTAssertFalse(ProfileSettings.belongsToProfile("AppleAccentColor"))
    }

    func testTheWarmLooksWordsCanBeReadOnEverySurface() {
        XCTAssertEqual(RGB(0xFFFFFF).contrast(with: RGB(0x000000)), 21, accuracy: 0.01)
        XCTAssertEqual(RGB(0x808080).contrast(with: RGB(0x808080)), 1, accuracy: 0.01)
        XCTAssertEqual(RGB(0xFF8000).red, 1)
        XCTAssertEqual(RGB(0xFF8000).green, 128.0 / 255, accuracy: 0.0001)
        for surface in WarmPalette.surfaces {
            // 7 is "comfortable" for words; the quieter words on a page are drawn at
            // about half strength, so the full-strength ones need plenty to spare.
            XCTAssertGreaterThan(WarmPalette.text.contrast(with: surface), 12)
            // And every surface is warm: more red than green, more green than blue.
            XCTAssertGreaterThan(surface.red, surface.green)
            XCTAssertGreaterThan(surface.green, surface.blue)
        }
    }

    func testTheBlackAndWhiteLooksWordsCanBeReadOnEverySurface() {
        for mono in [MonoPalette.black, MonoPalette.white] {
            for surface in mono.surfaces {
                // The words are as strong everywhere, quieter ones included (no dimmed grey).
                XCTAssertGreaterThan(mono.text.contrast(with: surface), 15)
                // What's chosen is gold: words in it are readable on every surface.
                XCTAssertGreaterThan(mono.gold.contrast(with: surface), 4.5)
                XCTAssertGreaterThan(mono.danger.contrast(with: surface), 4.5)
            }
            // The words on the chosen row's bar: a sidebar row's name is large enough for
            // 3 to read well (WCAG's mark for large words); the owner's own picture of the
            // black version has 4.
            XCTAssertGreaterThan(mono.textOnBar.contrast(with: mono.bar), 3.5)
        }
        // The white version is the black one with black and white swapped: a button's
        // face and its words.
        XCTAssertLessThan(MonoPalette.black.page.luminance, 0.01)
        XCTAssertGreaterThan(MonoPalette.white.page.luminance, 0.9)
        XCTAssertEqual(MonoPalette.black.card, RGB(0x000000))
        XCTAssertEqual(MonoPalette.white.card, RGB(0xFFFFFF))
        XCTAssertGreaterThan(MonoPalette.black.text.luminance, 0.85)
        XCTAssertLessThan(MonoPalette.white.text.luminance, 0.01)
        // A plain button's edge shows: on its own face, its strength of the words' colour
        // still reads apart from the face.
        for mono in [MonoPalette.black, MonoPalette.white] {
            XCTAssertGreaterThan(mono.lineStrength, 0.3)
            XCTAssertLessThanOrEqual(mono.ruleStrength, mono.lineStrength)
        }
        // And its gold is deeper, so words in it stay readable on white.
        XCTAssertLessThan(MonoPalette.white.gold.luminance, MonoPalette.black.gold.luminance)
    }

    func testWhatACoverGivesTheGlow() {
        let amber = WarmPalette.glow
        // Black, white and grey have no colour to give: the look's own amber.
        XCTAssertEqual(RGB(0x000000).glow(plain: amber), amber)
        XCTAssertEqual(RGB(0x0A0503).glow(plain: amber), amber)
        XCTAssertEqual(RGB(0xFFFFFF).glow(plain: amber), amber)
        XCTAssertEqual(RGB(0x777777).glow(plain: amber), amber)
        // A dark red glows red, bright enough to see on a dark page.
        let red = RGB(0x3C0A0A).glow(plain: amber)
        XCTAssertEqual(red.red, 0.5, accuracy: 0.001)
        XCTAssertEqual(red.green, red.blue, accuracy: 0.001)
        XCTAssertLessThan(red.green, 0.1)
        // A pale pink keeps its hue, and doesn't glare.
        let pink = RGB(0xF7C6D0).glow(plain: amber)
        XCTAssertEqual(pink.red, 0.72, accuracy: 0.001)
        XCTAssertGreaterThan(pink.blue, pink.green)
        XCTAssertGreaterThan(pink.green, 0.5)
        // Every hue comes back as itself: green stays green, blue stays blue.
        let green = RGB(0x1E7A2C).glow(plain: amber)
        XCTAssertTrue(green.green > green.blue && green.blue > green.red)
        let blue = RGB(0x2040C0).glow(plain: amber)
        XCTAssertTrue(blue.blue > blue.green && blue.green > blue.red)
        let yellow = RGB(0xC8B400).glow(plain: amber)
        XCTAssertTrue(yellow.red > yellow.green && yellow.green > yellow.blue)
        let purple = RGB(0x7020A0).glow(plain: amber)
        XCTAssertTrue(purple.blue > purple.red && purple.red > purple.green)
    }

    func testSpotifyAccountsAndPlaylistsAreRead() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let status = try decoder.decode(
            AccountStatus.self,
            from: Data(
                """
                {"spotify": {"client_id": null, "signed_in": false, "name": null,
                             "redirect_uri": "http://127.0.0.1:36463/callback"}}
                """.utf8))
        XCTAssertFalse(status.spotify.signedIn)
        XCTAssertEqual(status.spotify.redirectUri, "http://127.0.0.1:36463/callback")
        XCTAssertNil(status.lastfm)  // an engine from before Last.fm
        let lists = try decoder.decode(
            SpotifyPlaylistsAnswer.self,
            from: Data(
                """
                {"playlists": [
                  {"id": "liked", "name": "Liked Songs", "owner": "Me", "total": 1412, "readable": true},
                  {"id": "theirs000001", "name": "Top Hits", "owner": "spotify", "total": 1,
                   "readable": false},
                  {"id": "mine00000001", "name": "Unknown Size", "owner": null, "total": null,
                   "readable": true}]}
                """.utf8))
        XCTAssertEqual(lists.playlists[0].label, "Liked Songs (1,412 songs)")
        XCTAssertEqual(
            lists.playlists[1].label,
            "Top Hits (1 song): someone else's, so Spotify won't give its songs")
        XCTAssertEqual(lists.playlists[2].label, "Unknown Size")
        XCTAssertEqual(
            ImportRequest.spotify(playlistId: "liked").params,
            ["source": "spotify", "playlist_id": "liked"])
        XCTAssertEqual(
            ImportRequest.youtube(link: "PLabc").params, ["source": "youtube", "link": "PLabc"])
        // Only Spotify's own sign-in page is ever opened.
        func page(_ address: String) throws -> URL? {
            try decoder.decode(
                SignInAnswer.self, from: Data("{\"authorize_url\": \"\(address)\"}".utf8)
            ).spotifyPage
        }
        XCTAssertNotNil(try page("https://accounts.spotify.com/authorize?client_id=x"))
        XCTAssertNil(try page("http://accounts.spotify.com/authorize"))
        XCTAssertNil(try page("https://accounts.spotify.com.example.org/authorize"))
        XCTAssertNil(try page("not an address"))
        // Made up here, so no file holds something shaped like a real id.
        let half = "0123456789abcdef"
        XCTAssertTrue(Imports.looksLikeSpotifyClientId(" \(half)\(half.uppercased())\n"))
        XCTAssertFalse(Imports.looksLikeSpotifyClientId(half))
        XCTAssertFalse(Imports.looksLikeSpotifyClientId(half + half.dropLast() + "!"))
    }

    func testDeezerLastfmAndFilesAreAskedFor() throws {
        XCTAssertEqual(
            ImportRequest.deezer(link: "deezer.com/playlist/1").params,
            ["source": "deezer", "link": "deezer.com/playlist/1"])
        XCTAssertEqual(
            ImportRequest.lastfm(list: LastfmList.top6month.rawValue).params,
            ["source": "lastfm", "list": "top_6month"])
        XCTAssertEqual(
            ImportRequest.file(path: "/tmp/list.csv", playlist: nil).params,
            ["source": "file", "path": "/tmp/list.csv"])
        XCTAssertEqual(
            ImportRequest.file(path: "/tmp/list.csv", playlist: "Gym").params,
            ["source": "file", "path": "/tmp/list.csv", "playlist": "Gym"])
        // The lists as the engine names them.
        XCTAssertEqual(
            LastfmList.allCases.map(\.rawValue),
            ["loved", "top_7day", "top_1month", "top_3month", "top_6month", "top_12month",
             "top_overall"])

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let status = try decoder.decode(
            AccountStatus.self,
            from: Data(
                """
                {"spotify": {"client_id": null, "signed_in": false, "name": null, "redirect_uri": ""},
                 "lastfm": {"user": "Listener", "has_key": true, "connected": true}}
                """.utf8))
        XCTAssertEqual(status.lastfm, .init(user: "Listener", hasKey: true, connected: true))
        let read = try decoder.decode(
            ImportedPlaylist.self,
            from: Data(
                """
                {"source": "file", "name": "Road Trip", "more": false, "playlists": ["Road Trip", "Gym"],
                 "tracks": [{"title": "One", "artists": ["Band"], "album": null, "duration_s": null,
                             "is_explicit": null}]}
                """.utf8))
        XCTAssertEqual(read.playlists, ["Road Trip", "Gym"])
        XCTAssertEqual(read.tracks.map(\.title), ["One"])
        // Made up here, so no file holds something shaped like a real key.
        let half = "0123456789abcdef"
        XCTAssertTrue(Imports.looksLikeLastfmKey(" \(half)\(half)\n"))
        XCTAssertFalse(Imports.looksLikeLastfmKey(half))
        XCTAssertFalse(Imports.looksLikeLastfmKey(half + half.dropLast() + "g"))
    }

    func testKaraokeSaysWhatItCosts() throws {
        // A song that's a file: only the video's sound is fetched.
        XCTAssertEqual(KaraokeCost.downloads(songIsAFile: true), 1)
        XCTAssertEqual(KaraokeCost.words(songIsAFile: true), "Uses 1 download from your daily limit.")
        // A song played from YouTube: its sound is fetched as well.
        XCTAssertEqual(KaraokeCost.downloads(songIsAFile: false), 2)
        XCTAssertTrue(KaraokeCost.words(songIsAFile: false).hasPrefix("Uses 2 downloads"))
        // The engine's answer says why, when it couldn't.
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let answer = try decoder.decode(
            TrackLyrics.self,
            from: Data(
                #"{"synced": null, "plain": null, "how": null, "source": null, "note": "Today's download limit is used up."}"#
                    .utf8))
        XCTAssertNil(answer.synced)
        XCTAssertEqual(answer.note, "Today's download limit is used up.")
        let older = try decoder.decode(
            TrackLyrics.self, from: Data(#"{"synced": "[00:01.00]La", "plain": null}"#.utf8))
        XCTAssertNil(older.note)
    }

    func testAChangeMadeOnAPageIsOnlyForNow() {
        // The page shows what was switched on it, or else the setting.
        XCTAssertTrue(PageChanges.shown(nil, setting: true))
        XCTAssertFalse(PageChanges.shown(false, setting: true))
        XCTAssertTrue(PageChanges.shown(true, setting: false))
        // How long, as Settings lists it and as a tip says it.
        XCTAssertEqual(
            PageChanges.options.map(PageChanges.label),
            ["5 minutes", "30 minutes", "1 hour", "Until the app is next opened"])
        XCTAssertEqual(PageChanges.goesBack(30), "in 30 minutes")
        XCTAssertEqual(PageChanges.goesBack(60), "in 1 hour")
        XCTAssertEqual(PageChanges.goesBack(120), "in 2 hours")
        XCTAssertEqual(PageChanges.goesBack(1), "in 1 minute")
        XCTAssertEqual(PageChanges.goesBack(0), "when the app is next opened")
        XCTAssertTrue(PageChanges.options.contains(PageChanges.standard))
    }

    func testWhatCountsAsAnOutputWithALongDelay() {
        // As measured: the iMac's speakers, Bluetooth headphones, an Apple TV over AirPlay.
        XCTAssertFalse(LongDelayOutput.isOne(delay: 0.026))
        XCTAssertFalse(LongDelayOutput.isOne(delay: 0.195))
        XCTAssertTrue(LongDelayOutput.isOne(delay: 2.012))
        XCTAssertTrue(LongDelayOutput.isOne(delay: LongDelayOutput.threshold))
        XCTAssertFalse(LongDelayOutput.isOne(delay: nil))
        // After Pause the output stays muted until what was already sent has run out.
        XCTAssertEqual(LongDelayOutput.silenceAfterPause(delay: 2.012), 2.212, accuracy: 0.0001)
        XCTAssertGreaterThan(LongDelayOutput.silenceAfterPause(delay: 2.012), 2.012)
    }

    func testTheBigPlayersSwitch() {
        XCTAssertEqual(PagePicture.allCases.map(\.label), ["Song", "Video"])
    }

    func testWhatStandsWhereTheCoverWouldBe() {
        // A video, once its picture is ready; until then, and for a song, the cover.
        XCTAssertEqual(PagePicture.showing(videoReady: true), .video)
        XCTAssertEqual(PagePicture.showing(videoReady: false), .song)
        // The whole screen is for a video, never for a cover.
        XCTAssertTrue(PagePicture.video.canFillTheScreen)
        XCTAssertFalse(PagePicture.song.canFillTheScreen)
    }

    func testAnArtistsPageIsRead() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
            {"found": true, "artist_id": "UCaaaaaaaaaaaaaaaaaaaaaa", "name": "Band",
             "description": "About them.", "subscribers": "25.4M", "monthly_audience": "170M",
             "views": "22,614 views", "thumbnail": "https://example.invalid/a.jpg",
             "songs": [
               {"video_id": "abcdefghijk", "title": "Song", "artists": ["Band"], "album": "Record",
                "album_browse_id": "MPREb_1", "duration_s": null, "is_explicit": false,
                "video_type": "MUSIC_VIDEO_TYPE_ATV", "year": null, "thumbnail": null,
                "plays": null, "is_official_audio": true, "owned": true},
               {"video_id": "lmnopqrstuv", "title": "Other", "artists": ["Band"], "owned": false}],
             "songs_playlist_id": "OLAK5uy_x",
             "albums": [{"browse_id": "MPREb_1", "title": "Record", "year": "2024", "kind": null,
                         "is_explicit": true, "thumbnail": null}],
             "singles": [{"browse_id": "MPREb_2", "title": "One", "year": "2025", "kind": "Single",
                          "is_explicit": null, "thumbnail": null}],
             "related": [{"artist_id": "UCbbbbbbbbbbbbbbbbbbbbbb", "name": "Others",
                          "monthly_audience": "28.3M", "thumbnail": null}],
             "owned_songs": 31}
            """
        let info = try decoder.decode(ArtistInfo.self, from: Data(json.utf8))
        XCTAssertEqual(info.name, "Band")
        XCTAssertEqual(info.numbers, "25.4M subscribers · 170M monthly audience · 22,614 views")
        XCTAssertEqual(info.ownedWords, "You have 31 of their songs")
        XCTAssertEqual(info.songs?.map(\.owned), [true, false])
        XCTAssertEqual(info.songs?.first?.result.track.videoId, "abcdefghijk")
        XCTAssertEqual(info.albums?.first?.caption, "2024")
        XCTAssertEqual(info.singles?.first?.caption, "Single · 2025")
        XCTAssertEqual(info.related?.first?.monthlyAudience, "28.3M")
        // A song goes back to the engine as it came, for a download plan.
        let back = try XCTUnwrap(info.songs?.first?.candidate.params)
        XCTAssertEqual(back["video_id"] as? String, "abcdefghijk")
        XCTAssertEqual(back["album_browse_id"] as? String, "MPREb_1")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(back))

        // Nobody of that name: only the name comes back.
        let none = try decoder.decode(
            ArtistInfo.self, from: Data(#"{"found": false, "name": "Zzyzx"}"#.utf8))
        XCTAssertFalse(none.found)
        XCTAssertEqual(none.numbers, "")
        XCTAssertNil(none.ownedWords)

        let album = try decoder.decode(
            ArtistAlbum.self,
            from: Data(
                """
                {"browse_id": "MPREb_1", "title": "Record", "year": "2024", "artists": ["Band"],
                 "thumbnail": null,
                 "songs": [{"video_id": "abcdefghijk", "title": "Song", "artists": ["Band"],
                            "duration_s": 187, "owned": false}]}
                """.utf8))
        XCTAssertEqual(album.songs.first?.result.durationS, 187)
    }

    func testArtistsOnTheDiscoverSideAndWhoseTheyAre() throws {
        // One artist, however a name is written.
        XCTAssertEqual(ArtistNames.key("JAY-Z"), ArtistNames.key("Jay Z"))
        XCTAssertEqual(ArtistNames.key("The Beatles"), ArtistNames.key("beatles"))
        XCTAssertEqual(ArtistNames.key("Beyoncé"), ArtistNames.key("BEYONCE"))
        XCTAssertNotEqual(ArtistNames.key("Phoenix"), ArtistNames.key("Phoenix Rising"))
        XCTAssertEqual(ArtistNames.key(" - "), "")

        // The artists behind a page of picks: the one with most picks first, then as met.
        let json = """
            {"picks": [
              {"video_id": "aaaaaaaaaaa", "title": "One", "artists": ["Snoop Dogg"], "why": "w", "hits": 1,
               "thumbnail": "https://example.invalid/snoop.jpg"},
              {"video_id": "bbbbbbbbbbb", "title": "Two", "artists": ["Jay-Z", "Linkin Park"], "why": "w", "hits": 1,
               "thumbnail": null},
              {"video_id": "ccccccccccc", "title": "Three", "artists": ["JAY Z"], "why": "w", "hits": 1,
               "thumbnail": "https://example.invalid/jay.jpg"},
              {"video_id": "ddddddddddd", "title": "Four", "artists": [], "why": "w", "hits": 1},
              {"video_id": "eeeeeeeeeee", "title": "Five", "artists": ["Dr. Dre"], "why": "w", "hits": 1}],
             "wanted": 5, "radios": 1, "seeds": [], "note": null}
            """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let picks = try decoder.decode(DiscoverAnswer.self, from: Data(json.utf8)).picks
        let behind = ArtistNames.behind(picks)
        XCTAssertEqual(behind.map(\.name), ["Jay-Z", "Snoop Dogg", "Dr. Dre"])
        XCTAssertEqual(behind.map(\.picks), [2, 1, 1])
        XCTAssertEqual(behind[0].thumbnail, "https://example.invalid/jay.jpg")  // their first with one
        XCTAssertEqual(behind[0].caption, "2 songs in What's New")
        XCTAssertEqual(behind[1].caption, "1 song in What's New")
        XCTAssertNil(behind[0].artistId)
        XCTAssertEqual(ArtistNames.behind([]), [])
        // A search's artist has no picks to count, and is opened by its id.
        let found = ListedArtist(name: "Linkin Park", artistId: "UCx")
        XCTAssertNil(found.caption)
        XCTAssertEqual(found.id, "UCx")
        let answer = try decoder.decode(
            ArtistSearchAnswer.self,
            from: Data(
                #"{"artists": [{"artist_id": "UCx", "name": "Linkin Park", "monthly_audience": null, "thumbnail": null}]}"#
                    .utf8))
        XCTAssertEqual(answer.artists.map(\.name), ["Linkin Park"])
    }

    func testWhatTheOwnersListeningSaysAboutAnArtist() {
        func song(
            _ n: Int, _ title: String, artist: String = "Jay Z", album: String = "Album",
            seconds: Double = 180, added: String = "2026-10-01T10:00:00Z"
        ) -> Track {
            Track(
                path: "Music/\(artist)/\(album)/\(n) \(title).m4a", title: title, artist: artist,
                albumArtist: artist, album: album, durationS: seconds, trackId: "t_\(n)",
                acquired: added)
        }
        let library = Library(tracks: [
            song(1, "Often", seconds: 240, added: "2026-09-30T08:00:00Z"),
            song(2, "Once", album: "Other", seconds: 200),
            song(3, "Never"),
            song(4, "Theirs", artist: "Phoenix"),
            song(5, "Unplayed", artist: "Air"),
        ])
        let plays = [
            "t_1": PlayCount(count: 12, lastPlayed: "2026-10-02T09:30:00Z"),
            "t_2": PlayCount(count: 1, lastPlayed: "2026-10-03T01:00:00.250000Z"),
            "t_4": PlayCount(count: 20),
        ]
        // Found however the name is written.
        let jay = try! XCTUnwrap(library.songs(of: "JAY-Z").artist)
        XCTAssertEqual(jay.name, "Jay Z")
        XCTAssertNil(library.songs(of: "Linkin Park").artist)
        XCTAssertNil(library.songs(of: "").artist)

        // The time is what was really listened, kept by song: not the plays times the
        // songs' lengths. Another artist's time, and a song that's gone, don't count.
        let time = ["t_1": 2880.0, "t_2": 150, "t_3": 50, "t_4": 999, "gone": 5]
        let stats = ArtistStats(
            of: library.songs(of: "JAY-Z"), plays: plays, listened: time, favourites: ["t_2", "t_3", "t_4"])
        XCTAssertEqual(stats.songs, 3)
        XCTAssertEqual(stats.albums, 2)
        XCTAssertEqual(stats.plays, 13)
        XCTAssertEqual(stats.secondsListened, 2880 + 150 + 50)
        XCTAssertEqual(stats.listened, "51 min")
        XCTAssertEqual(stats.mostPlayed, .init(title: "Often", plays: 12))
        XCTAssertEqual(stats.favourites, 2)  // only theirs
        XCTAssertEqual(stats.lastPlayed, engineDate("2026-10-03T01:00:00.250000Z"))
        XCTAssertEqual(stats.firstAdded, engineDate("2026-09-30T08:00:00Z"))
        // Phoenix was played more: Jay Z is the owner's second.
        XCTAssertEqual(ArtistStats.rank(of: jay, among: library.artists, plays: plays), 2)
        let phoenix = try! XCTUnwrap(library.songs(of: "phoenix").artist)
        XCTAssertEqual(ArtistStats.rank(of: phoenix, among: library.artists, plays: plays), 1)

        // Nothing played yet: no time, no most played, no place among the artists.
        let air = try! XCTUnwrap(library.songs(of: "Air").artist)
        let quiet = ArtistStats(
            of: library.songs(of: "Air"), plays: plays, listened: time, favourites: [])
        XCTAssertEqual(quiet.plays, 0)
        XCTAssertNil(quiet.listened)
        XCTAssertNil(quiet.mostPlayed)
        XCTAssertNil(quiet.lastPlayed)
        XCTAssertNil(ArtistStats.rank(of: air, among: library.artists, plays: plays))
        // Listened to, though never to a song's end: there's time and still no play.
        let skipped = ArtistStats(
            of: library.songs(of: "Air"), plays: plays, listened: ["t_5": 125], favourites: [])
        XCTAssertEqual(skipped.plays, 0)
        XCTAssertEqual(skipped.listened, "2 min")
        // How long, in words.
        func listened(_ seconds: Double) -> String? {
            ArtistStats(
                of: Library(tracks: [song(9, "S", artist: "X")]).songs(of: "X"),
                plays: ["t_9": PlayCount(count: 1)], listened: ["t_9": seconds], favourites: []
            ).listened
        }
        XCTAssertEqual(listened(20), "under a minute")
        XCTAssertEqual(listened(3600), "1 hr")
        XCTAssertEqual(listened(9060), "2 hr 31 min")
    }

    func testWhatAnArtistsPageWouldDownload() {
        func song(_ id: String, owned: Bool = false) -> ArtistSong {
            ArtistSong(candidate: ImportCandidate(videoId: id, title: id), owned: owned)
        }
        let songs = [song("a"), song("b", owned: true), song("c"), song("a"), song("d")]
        XCTAssertEqual(ArtistSongs.missing(songs).map(\.videoId), ["a", "c", "d"])
        // One already in the library by its id, or on its way, isn't fetched again.
        XCTAssertEqual(ArtistSongs.missing(songs, skip: ["c"]).map(\.videoId), ["a", "d"])
        XCTAssertEqual(ArtistSongs.missing([]).count, 0)
        // Whose page "Artist Info" opens for a song.
        XCTAssertEqual(ArtistSongs.names(["Jay-Z", " Linkin Park ", "jay-z", ""]), ["Jay-Z", "Linkin Park"])
        XCTAssertEqual(ArtistSongs.names(["A", "B", "C", "D"]), ["A", "B", "C"])
        XCTAssertEqual(ArtistSongs.names([]), [])
    }

    /// 2026-12-30: SoundCloud's refusals were left out in silence, a friend's "Summer" was mixed
    /// into the owner's own with the page saying it "makes" one, and a line of a file that is one of
    /// the owner's own songs lost which one it was on its way to be looked for.
    func testWhatAnImportSaysBeforeItsButton() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func read(_ more: String) throws -> ImportedPlaylist {
            let json = "{\"source\":\"file\",\"name\":\"P\",\"tracks\":[{\"title\":\"A\",\"artists\":[]\(more)}]"
            return try decoder.decode(ImportedPlaylist.self, from: Data((json + (more.isEmpty ? "" : ",\"unread\":2") + "}").utf8))
        }
        let known = try read(",\"track_id\":\"t_1\"")
        XCTAssertEqual(known.tracks[0].params["track_id"] as? String, "t_1")
        XCTAssertEqual(known.unread, 2)
        let plain = try read("")
        XCTAssertNil(plain.tracks[0].params["track_id"])
        XCTAssertNil(plain.unread)

        XCTAssertNil(Imports.unreadNote(0))
        XCTAssertEqual(
            Imports.unreadNote(1),
            "One of its tracks couldn't be read just now, and isn't in this list. Read the playlist again to look for it.")
        XCTAssertEqual(
            Imports.unreadNote(51),
            "51 of its tracks couldn't be read just now, and aren't in this list. Read the playlist again to look for them.")

        let mine = [
            Playlist(id: "1", name: "Gym"), Playlist(id: "2", name: "Summer", trackIds: ["a", "b"]),
            Playlist(id: "3", name: "Slow", trackIds: ["a"]),
        ]
        XCTAssertNil(Imports.playlist(named: "Summer 2", in: mine))
        XCTAssertEqual(Imports.playlist(named: "SUMMER", in: mine)?.id, "2")
        XCTAssertEqual(
            Imports.joinsNote(mine[1]),
            "You already have a playlist called \"Summer\", with 2 songs: these join it.")
        XCTAssertEqual(
            Imports.joinsNote(mine[2]), "You already have a playlist called \"Slow\", with 1 song: these join it.")
        XCTAssertEqual(
            Imports.joinsNote(mine[0]),
            "You already have a playlist called \"Gym\", with nothing in it: these join it.")
    }

    func testWhatAnImportWillDownload() {
        func song(_ id: String) -> ImportCandidate { ImportCandidate(videoId: id, title: id) }
        let rows = [
            ImportRow(id: 0, track: ImportTrack(title: "A"), found: ImportFound(state: .owned, trackId: "t_1")),
            ImportRow(id: 1, track: ImportTrack(title: "B"), found: ImportFound(state: .found, candidate: song("b"))),
            ImportRow(id: 2, track: ImportTrack(title: "C"), found: ImportFound(state: .unsure, candidate: song("c"), why: "The length is different.")),
            ImportRow(id: 3, track: ImportTrack(title: "D"), found: ImportFound(state: .unsure, candidate: song("d"))),
            ImportRow(id: 4, track: ImportTrack(title: "E"), found: ImportFound(state: .notFound)),
            ImportRow(id: 5, track: ImportTrack(title: "F"), found: ImportFound(state: .queued, candidate: song("f"))),
            ImportRow(id: 6, track: ImportTrack(title: "B again"), found: ImportFound(state: .found, candidate: song("b"))),
            ImportRow(id: 7, track: ImportTrack(title: "A again"), found: ImportFound(state: .owned, trackId: "t_1")),
            ImportRow(id: 8, track: ImportTrack(title: "No id"), found: ImportFound(state: .owned)),
            ImportRow(id: 9, track: ImportTrack(title: "Not looked for")),
        ]
        let counts = Imports.counts(rows)
        XCTAssertEqual(
            counts,
            Imports.Counts(owned: 3, queued: 1, found: 2, unsure: 2, notFound: 1, waiting: 1))
        // Certain ones, and the unsure ones that are ticked; the same track only once.
        XCTAssertEqual(Imports.toDownload(rows, ticked: []).map(\.videoId), ["b"])
        XCTAssertEqual(Imports.toDownload(rows, ticked: [3, 4, 5]).map(\.videoId), ["b", "d"])
        XCTAssertEqual(Imports.ownedIds(rows), ["t_1"])
        XCTAssertEqual(
            Imports.summary(counts),
            "10 songs: 3 in your library, 2 to download, 1 already on the way, 2 not sure, "
                + "1 not found")
        XCTAssertEqual(
            Imports.summary(counts, ticked: 2),
            "10 songs: 3 in your library, 4 to download, 1 already on the way, 1 not found")
        XCTAssertEqual(Imports.summary(Imports.Counts(waiting: 1)), "1 song")
    }

    func testWhatAnImportSaysOnceStarted() {
        let all = Imports.startedNote(
            180, playlist: "Road Trip", owned: 20, minutes: 70, allowance: 250, limit: 250)
        XCTAssertTrue(
            all.hasPrefix(
                "180 songs are on the way, and join your playlist \"Road Trip\" as they arrive "
                    + "(20 you already had are in it now). It takes about 70 minutes"))
        let one = Imports.startedNote(
            1, playlist: "Mix", owned: 0, minutes: 1, allowance: 5, limit: 250)
        XCTAssertTrue(
            one.hasPrefix(
                "1 song is on the way, and joins your playlist \"Mix\" as it arrives. It takes"))
        let over = Imports.startedNote(
            400, playlist: "Everything", owned: 1, minutes: 150, allowance: 250, limit: 250)
        XCTAssertTrue(over.contains("(1 you already had is in it now)"))
        XCTAssertTrue(over.contains("has room for 250 now; the other 150 start by themselves"))
    }

    func testTheDailyLimitCounter() {
        XCTAssertEqual(DailyUse(used: 1, limit: 250).text, "1/250")
        XCTAssertEqual(DailyUse(used: 10, limit: 400).text, "10/400")
        XCTAssertEqual(DailyUse(used: 0, limit: 250).level, .safe)
        XCTAssertEqual(DailyUse(used: 149, limit: 250).level, .safe)
        XCTAssertEqual(DailyUse(used: 150, limit: 250).level, .middling)
        XCTAssertEqual(DailyUse(used: 212, limit: 250).level, .middling)
        XCTAssertEqual(DailyUse(used: 213, limit: 250).level, .nearlyOut)
        XCTAssertEqual(DailyUse(used: 250, limit: 250).level, .nearlyOut)
        // The limit was lowered below what's been used: still red, and it says so.
        XCTAssertEqual(DailyUse(used: 300, limit: 250).level, .nearlyOut)
        XCTAssertTrue(DailyUse(used: 300, limit: 250).explained.contains("limit is reached"))
        // A bigger limit moves the colours with it.
        XCTAssertEqual(DailyUse(used: 213, limit: 400).level, .safe)
        let fromStatus = DailyUse(QueueStatus(queued: 3, dailyCount: 12, dailyCap: 250))
        XCTAssertEqual(fromStatus, DailyUse(used: 12, limit: 250, waiting: 3))
        XCTAssertTrue(fromStatus.explained.hasPrefix("12 of your 250 downloads"))
        XCTAssertTrue(fromStatus.explained.contains("3 more are waiting"))
        XCTAssertFalse(fromStatus.explained.contains("limit is reached"))
        XCTAssertFalse(DailyUse(used: 1, limit: 250).explained.contains("waiting to download"))
    }

    /// A download there's nothing to do for says why in the app's words (2026-12-28).
    func testADownloadWithNothingToDoSaysWhy() throws {
        func said(_ skipped: String) throws -> String {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let plan = #"{"plan_id": "p", "summary": {"operations": 0, "skipped": \#(skipped)}}"#
            return try decoder.decode(PlanAnswer.self, from: Data(plan.utf8)).summary.nothingToDo
        }
        XCTAssertEqual(try said(#"{"not_on_youtube_music": 1}"#), "The music service doesn't have it any more.")
        XCTAssertEqual(try said(#"{"already_in_library_as_a_song": 1}"#), "It's in your library already, as a song.")
        XCTAssertEqual(try said(#"{"some_other_reason": 1}"#), "There's nothing to do (some other reason).")
        XCTAssertEqual(try said("{}"), "There's nothing to do.")
    }

    func testHundredsOfDownloadsAreListedShortly() {
        func download(_ id: Int, _ state: String) -> PendingDownload {
            PendingDownload(jobId: id, state: state, videoId: "v\(id)")
        }
        // A handful are all listed, as they came.
        let few = [download(3, "queued"), download(2, "running"), download(1, "failed")]
        let short = DownloadsShown(few)
        XCTAssertEqual(short.rows, few)
        XCTAssertEqual([short.moreWaiting, short.moreEnded], [0, 0])
        // Hundreds, newest first as the engine gives them: the one downloading, then the
        // next three in line (the oldest), then two that didn't arrive.
        let many =
            (5...250).reversed().map { download($0, "queued") }
            + [download(4, "running"), download(3, "failed"), download(2, "needs_review"),
               download(1, "failed")]
        let shown = DownloadsShown(many)
        XCTAssertEqual(shown.rows.map(\.jobId), [4, 5, 6, 7, 3, 2])
        XCTAssertEqual(shown.moreWaiting, 243)
        XCTAssertEqual(shown.moreEnded, 1)
    }

    func testRoughTime() {
        XCTAssertEqual(roughTime(minutes: 0), "under a minute")
        XCTAssertEqual(roughTime(minutes: 1), "about a minute")
        XCTAssertEqual(roughTime(minutes: 25), "about 25 minutes")
        XCTAssertEqual(roughTime(minutes: 89), "about 89 minutes")
        XCTAssertEqual(roughTime(minutes: 130), "about 2 hours")
        XCTAssertEqual(roughTime(minutes: 150), "about 2½ hours")
        XCTAssertEqual(roughTime(minutes: 90), "about 1½ hours")
        XCTAssertEqual(roughTime(minutes: 600), "about 10 hours")
    }
}

/// Sharing with a phone player at home. No address or pairing code is written here:
/// each is put together while the test runs.
final class SharingTests: XCTestCase {
    private let address = [192, 168, 1, 20].map(String.init).joined(separator: ".")
    private let code = (1...6).map(String.init).joined()

    func testWhatTheEngineSaysIsRead() throws {
        let json = """
            {"on": true, "port": 40000, "address": "\(address)", "name": "A Library",
             "service": "_homemusicsync._tcp", "pairing": true, "pairing_seconds_left": 280,
             "devices": [{"id": "d_1", "device": "iPhone", "paired_at": "2026-01-31T09:30:00Z",
                          "last_synced": null}]}
            """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let status = try decoder.decode(SharingStatus.self, from: Data(json.utf8))
        XCTAssertEqual(status.whereToFind, "\(address):40000")
        XCTAssertEqual(status.devices.map(\.device), ["iPhone"])
        XCTAssertEqual(status.pairingSecondsLeft, 280)
        XCTAssertTrue(status.pairing)

        let off = try decoder.decode(
            SharingStatus.self,
            from: Data(
                """
                {"on": false, "port": null, "address": null, "name": "A Library", "service": "s",
                 "devices": [], "pairing": false, "pairing_seconds_left": 0}
                """.utf8))
        XCTAssertNil(off.whereToFind)
    }

    func testASetUpCodeIsReadAndAnOlderEngineSaysNothing() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
            {"on": true, "port": 40000, "address": null, "name": "A Library", "service": "s",
             "devices": [], "pairing": false, "pairing_seconds_left": 0,
             "setting_up": true, "setting_up_seconds_left": 280}
            """
        XCTAssertEqual(try decoder.decode(SharingStatus.self, from: Data(json.utf8)).settingUp, true)
        let older = """
            {"on": true, "port": 40000, "address": null, "name": "A Library", "service": "s",
             "devices": [], "pairing": false, "pairing_seconds_left": 0}
            """
        XCTAssertNil(try decoder.decode(SharingStatus.self, from: Data(older.utf8)).settingUp)
    }

    /// What the engine is given of each profile with a set-up code (2026-11-06): its id,
    /// its name, its child mark, and a child's ratings when it's kept to some.
    func testEveryProfileIsGivenForASetUp() throws {
        var list = ProfileList(firstNamed: "D", libraryRoot: "/made/up/D")
        let other = try list.add(name: "C", libraryRoot: "/made/up/C") { "c-profile" }
        let kid = try list.add(name: "Made-up Kid", libraryRoot: "/made/up/Kid", isChild: true) { "kid" }
        let free = try list.add(name: "Older Kid", libraryRoot: "/made/up/Older", isChild: true) { "older" }
        list.setRating(kid.id, "PG", allowed: true)
        list.setRating(kid.id, "G", allowed: true)
        list.setRating(other.id, "M", allowed: true)  // not a child's: nothing is kept to it
        let given = DeviceSetup.profiles(list)
        XCTAssertEqual(given.map { $0["id"] as? String }, [Profile.firstId, "c-profile", "kid", "older"])
        XCTAssertEqual(given.map { $0["name"] as? String }, ["D", "C", "Made-up Kid", "Older Kid"])
        XCTAssertEqual(given.map { $0["child"] as? Bool }, [false, false, true, true])
        XCTAssertEqual(given[2]["ratings"] as? [String], ["G", "PG"])
        XCTAssertNil(given[1]["ratings"])
        XCTAssertNil(given[3]["ratings"], "\(free.name) is kept to no ratings")
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: ["profiles": given]))
    }

    func testTheAddressIsOnlyShownWhenThereIsOne() {
        XCTAssertNil(SharingStatus(on: true, port: 40000, address: nil).whereToFind)
        XCTAssertNil(SharingStatus(on: false, port: 40000, address: address).whereToFind)
        XCTAssertNil(SharingStatus(on: true, port: nil, address: address).whereToFind)
    }

    /// One code for every device (2026-12-24): the engine says how the last one was used, and
    /// Settings → Sync says who was paired, or that the device has every profile.
    func testHowTheCodeWasUsedIsSaid() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func said(_ used: String) throws -> String? {
            let json = """
                {"on": true, "port": 40000, "address": null, "name": "A Library", "service": "s",
                 "devices": [], "pairing": false, "pairing_seconds_left": 0,
                 "setting_up": false, "setting_up_seconds_left": 0, "code_used": \(used)}
                """
            return try decoder.decode(SharingStatus.self, from: Data(json.utf8)).codeUsed?.said(profile: "D")
        }
        XCTAssertEqual(
            try said(#"{"how": "paired", "device": "iPhone"}"#), "iPhone is paired with “D”, and can sync now.")
        XCTAssertEqual(
            try said(#"{"how": "set_up", "device": "iPad"}"#),
            "The device has every profile, and is pairing an account for each.")
        XCTAssertNil(try said("null"), "nobody used it: it's still showing, or it ran out")
    }

    func testADevicesLine() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_GB")
        let never = SharingStatus.Device(
            id: "d_1", device: "iPhone", pairedAt: "2026-01-31T09:30:00Z")
        XCTAssertEqual(
            never.about(calendar: calendar, locale: locale),
            "Paired 31 Jan 2026. Not synced yet.")
        let synced = SharingStatus.Device(
            id: "d_1", device: "iPhone", pairedAt: "2026-01-31T09:30:00Z",
            lastSynced: "2026-02-01T18:05:00Z")
        let line = synced.about(calendar: calendar, locale: locale)
        XCTAssertTrue(line.hasPrefix("Paired 31 Jan 2026. Last synced 1 Feb 2026"), line)
        XCTAssertTrue(line.contains("18:05"), line)
        XCTAssertEqual(
            SharingStatus.Device(id: "d_1", device: "iPhone").about(), "Not synced yet.")
    }

    func testAPairingCodeOnTheScreen() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let shown = try decoder.decode(
            PairingCode.self, from: Data("{\"code\": \"\(code)\", \"seconds\": 300}".utf8))
        XCTAssertEqual(shown, PairingCode(code: code, seconds: 300))
        XCTAssertEqual(shown.spaced, "\(code.prefix(3)) \(code.suffix(3))")
        XCTAssertEqual(PairingCode(code: "12", seconds: 1).spaced, "12")
        XCTAssertEqual(PairingCode.clock(300), "5:00")
        XCTAssertEqual(PairingCode.clock(61), "1:01")
        XCTAssertEqual(PairingCode.clock(7), "0:07")
        XCTAssertEqual(PairingCode.clock(-3), "0:00")
    }

    func testTheSwitchIsAProfilesOwnSetting() {
        // Each profile has its own switch: one person sharing doesn't share the next's.
        XCTAssertTrue(ProfileSettings.belongsToProfile("shareWithDevices"))
    }

    func testAnAnnouncerThatWasNeverStartedAnnouncesNothing() {
        let announcer = HomeAnnouncer()
        XCTAssertNil(announcer.port)
        XCTAssertFalse(announcer.start(type: "_homemusicsync._tcp", port: 0))
        XCTAssertFalse(announcer.start(type: "_homemusicsync._tcp", port: 70000))
        XCTAssertNil(announcer.port)
        announcer.stop()  // twice is fine
    }
}

final class RowSelectionTests: XCTestCase {
    private let order = ["a", "b", "c", "d", "e"]

    func testAClickPicksOneAndCommandClickAddsAndDrops() {
        var selection = RowSelection()
        selection.click("b", .one, in: order)
        selection.click("d", .toggle, in: order)
        XCTAssertEqual(selection.chosen, ["b", "d"])
        selection.click("b", .toggle, in: order)
        XCTAssertEqual(selection.chosen, ["d"])
        selection.click("a", .one, in: order)
        XCTAssertEqual(selection.chosen, ["a"])
    }

    func testShiftClickPicksTheRunEitherWay() {
        var selection = RowSelection()
        selection.click("d", .one, in: order)
        selection.click("b", .extend, in: order)
        XCTAssertEqual(selection.chosen, ["b", "c", "d"])
        // Measured from the same line again, not from the last Shift-click.
        selection.click("e", .extend, in: order)
        XCTAssertEqual(selection.chosen, ["d", "e"])
    }

    func testShiftClickWithNothingPickedIsAPlainClick() {
        var selection = RowSelection()
        selection.click("c", .extend, in: order)
        XCTAssertEqual(selection.chosen, ["c"])
    }

    func testLinesThatLeaveThePageAreForgotten() {
        var selection = RowSelection()
        selection.click("b", .one, in: order)
        selection.click("d", .toggle, in: order)
        selection.keep(only: ["a", "b", "c"])
        XCTAssertEqual(selection.chosen, ["b"])
        // "d" was where Shift measured from, and it's gone.
        selection.click("a", .extend, in: ["a", "b", "c"])
        XCTAssertEqual(selection.chosen, ["a"])
        selection.clear()
        XCTAssertTrue(selection.isEmpty)
    }

    func testARightClickIsAboutThePickedLinesOnlyWhenItIsOnOne() {
        var selection = RowSelection()
        selection.click("d", .one, in: order)
        selection.click("b", .toggle, in: order)
        XCTAssertEqual(selection.acting(on: "b", in: order), ["b", "d"])
        XCTAssertEqual(selection.acting(on: "e", in: order), ["e"])
    }

    func testSeveralSongsTravelInOneDrag() {
        let text = DraggedSongs.text(of: ["one", "two"])
        XCTAssertEqual(DraggedSongs.ids(in: [text, "three"]), ["one", "two", "three"])
        XCTAssertEqual(DraggedSongs.ids(in: ["only"]), ["only"])
    }

    /// Dropped on a playlist in the sidebar (2026-12-25): a row of a list carries its song's file,
    /// a line of the Downloads page its songs' ids, and nothing else is a song.
    func testSongsDroppedOnAPlaylistAreFoundByTheirFileOrId() {
        let root = URL(fileURLWithPath: "/Volumes/Made Up/Library", isDirectory: true)
        let mine = Track(path: "Music/Béa/One/1 Söng?.mp3", title: "Söng?", trackId: "a")
        let got = Track(path: "Music/B/Two/2.m4a", title: "Two", trackId: "b")
        func found(_ dropped: DraggedSongs.Dropped...) -> [String?] {
            DraggedSongs.songs(in: dropped, of: [mine, got], root: root).map(\.trackId)
        }
        XCTAssertEqual(found(.file(got.file(in: root)!), .file(mine.file(in: root)!)), ["b", "a"])
        XCTAssertEqual(found(.text("b\na"), .text("gone")), ["b", "a"])
        // The Finder may write an accent as two letters: it's the same file.
        let apart = root.path + "/" + mine.path.decomposedStringWithCanonicalMapping
        XCTAssertEqual(found(.file(URL(fileURLWithPath: apart))), ["a"])
        XCTAssertEqual(
            found(
                .file(URL(fileURLWithPath: "/Volumes/Made Up/Library 2/Music/B/Two/2.m4a")),
                .file(root), .file(URL(fileURLWithPath: "/etc/hosts")), .text("words of another app")),
            [])
        XCTAssertEqual(DraggedSongs.songs(in: [.text("a")], of: [mine], root: nil), [])
        // Several go in as their list had them, however macOS handed them over.
        let other = Track(path: "Music/C/Three/3.m4a", title: "Three", trackId: "c")
        let rows = [mine.path, got.path]
        XCTAssertEqual(DraggedSongs.ordered([got, mine], asRows: rows).map(\.trackId), ["a", "b"])
        XCTAssertEqual(DraggedSongs.ordered([other, got, mine], asRows: rows).map(\.trackId), ["a", "b", "c"])
        XCTAssertEqual(DraggedSongs.ordered([got, other, mine], asRows: []).map(\.trackId), ["b", "c", "a"])
    }

    func testATablesColumnsKeepTheOrderTheyWereDraggedInto() {
        let all = ["title", "artist", "album", "year", "time"]
        // Nothing dragged yet: the usual order, the heart first.
        XCTAssertEqual(
            ColumnOrder.arranged(kept: [], all: all, first: "favourite"),
            ["favourite", "title", "artist", "album", "year", "time"])
        // Dragged: that order, and a column added since goes on the end.
        XCTAssertEqual(
            ColumnOrder.arranged(kept: ["time", "title", "artist", "album"], all: all, first: "favourite"),
            ["favourite", "time", "title", "artist", "album", "year"])
        // A column that's gone, the heart saved by mistake, and a name twice: left out.
        XCTAssertEqual(
            ColumnOrder.arranged(
                kept: ["favourite", "gone", "year", "year", "title"], all: all, first: "favourite"),
            ["favourite", "year", "title", "artist", "album", "time"])
    }
}

final class ColumnWidthsTests: XCTestCase {
    /// The heart, the title, the artist, the year and the time.
    private let columns = [
        ColumnWidths.fixed(20), .init(width: 500, least: 200), .init(width: 190, least: 60),
        .init(width: 46, least: 46), .init(width: 80, least: 46),
    ]

    func testWhatOneColumnTakesTheNextGives() {
        // The line between the title and the artist, to the left: the title gives it up.
        XCTAssertEqual(ColumnWidths.dragged(columns, line: 1, by: -100), [20, 400, 290, 46, 80])
        XCTAssertEqual(ColumnWidths.dragged(columns, line: 1, by: 100), [20, 600, 90, 46, 80])
        // The year is as narrow as it goes: the time gives instead, and then there's no more.
        XCTAssertEqual(ColumnWidths.dragged(columns, line: 2, by: 30), [20, 500, 220, 46, 50])
        XCTAssertEqual(ColumnWidths.dragged(columns, line: 2, by: 900), [20, 500, 224, 46, 46])
        XCTAssertEqual(ColumnWidths.dragged(columns, line: 1, by: -900), [20, 200, 490, 46, 80])
        // The list is always filled exactly.
        for line in 0..<4 {
            for by in stride(from: -700.0, through: 700, by: 35) {
                let widths = ColumnWidths.dragged(columns, line: line, by: by)
                XCTAssertEqual(widths.reduce(0, +), 836)
                XCTAssertEqual(widths[0], 20)  // the heart's never changes
            }
        }
        XCTAssertEqual(ColumnWidths.dragged(columns, line: 4, by: 50), [20, 500, 190, 46, 80])
    }

    func testHowManyOfTheMostPlayed() {
        XCTAssertEqual(MostCount.choices, [25, 50, 100, 200])
        XCTAssertEqual([25, 200, 0, 33].map(MostCount.count), [25, 200, 200, 200])
    }
}

final class ChildProfileTests: XCTestCase {
    func testAllowingExplicitIsSavedWithTheProfileAndOffUntilSwitchedOn() throws {
        var list = ProfileList(firstNamed: "Me", libraryRoot: nil)
        let id = list.current.id
        XCTAssertFalse(list.current.allowsExplicit)
        list.setChild(id, true)
        list.setAllowsExplicit(id, true)
        let saved = try JSONEncoder().encode(list)
        let read = try JSONDecoder().decode(ProfileList.self, from: saved)
        XCTAssertTrue(read.current.isChild)
        XCTAssertTrue(read.current.allowsExplicit)
    }

    func testAProfileSavedBeforeTheSwitchReadsAsNotAllowing() throws {
        let old = Data(#"{"id":"default","name":"Me","isChild":true}"#.utf8)
        let profile = try JSONDecoder().decode(Profile.self, from: old)
        XCTAssertTrue(profile.isChild)
        XCTAssertFalse(profile.allowsExplicit)
    }

    func testASearchAnswerCarriesWhatWasLeftOut() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let said = Data(#"{"results":[],"kids_note":"No clean version was found for: Loud (Band)."}"#.utf8)
        XCTAssertEqual(
            try decoder.decode(SearchAnswer.self, from: said).kidsNote,
            "No clean version was found for: Loud (Band).")
        let plain = Data(#"{"results":[]}"#.utf8)
        XCTAssertNil(try decoder.decode(SearchAnswer.self, from: plain).kidsNote)
    }
}

final class AddonTests: XCTestCase {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    func testTheExplorePageOffersTheOwnersSectionsThatTheAddonCanFill() {
        let genres = ["Animation", "Gaming", "News & Politics", "Sports"]
        let sections = VideoExplore.sections(for: genres)
        XCTAssertEqual(
            sections.map(\.name),
            ["Channels", "Gaming", "News", "Sports", "Learning", "Podcasts", "Animation"])
        // The owner's five are searched afresh, whatever the add-on lists (its lists are old).
        XCTAssertEqual(sections.map(\.genre), [nil, nil, nil, nil, nil, nil, "Animation"])
        XCTAssertEqual(
            sections.map(\.search), [nil, "gaming", "news", "sports", "educational", "podcast", nil])
        XCTAssertEqual(VideoExplore.sections(for: []).count, 6)
    }

    func testAnAddonAndItsListsAreRead() throws {
        let said = Data(
            #"""
            {"addons":[{"id":"a","name":"A","version":"1","description":null,"address":"https://a.example/manifest.json",
            "base":"https://a.example","types":["channel"],"resources":[],
            "catalogs":[{"type":"channel","id":"top","name":null,"extra":[
              {"name":"genre","required":false,"options":["Gaming"]},{"name":"skip","required":false,"options":[]}]},
             {"type":"channel","id":"videos","name":null,"extra":[{"name":"search","required":true,"options":[]}]}]}]}
            """#.utf8)
        let addon = try XCTUnwrap(decoder.decode(AddonsAnswer.self, from: said).addons.first)
        // As Settings shows it, and moved about in the list.
        XCTAssertEqual(addon.version, "1")
        XCTAssertEqual(addon.offers, "Channels")
        XCTAssertEqual(addon.shownName, "A")
        XCTAssertEqual(Addon.order([addon, addon], moving: 0, by: 1), ["a", "a"])
        XCTAssertNil(Addon.order([addon], moving: 0, by: 1))
        XCTAssertNil(Addon.order([addon, addon], moving: 0, by: -1))
        XCTAssertEqual(addon.catalogs[0].genres, ["Gaming"])
        XCTAssertTrue(addon.catalogs[0].takes("skip"))
        XCTAssertFalse(addon.catalogs[0].takes("search"))
        // A list with genres offers "every genre" and asks with none until one is chosen.
        XCTAssertTrue(addon.catalogs[0].offersEveryGenre)
        XCTAssertNil(addon.catalogs[0].genre(chosen: ""))
        XCTAssertEqual(addon.catalogs[0].genre(chosen: "Gaming"), "Gaming")
        XCTAssertNil(addon.catalogs[0].genre(chosen: "Left over from another list"))
    }

    func testAListByYearStartsAtTheLatestYearAndHasNoEveryGenre() throws {
        let said = Data(
            #"""
            {"type":"movie","id":"year","name":null,"extra":[
              {"name":"genre","required":true,"options":["2026","2025","2024"]}]}
            """#.utf8)
        let byYear = try decoder.decode(Addon.Catalog.self, from: said)
        XCTAssertFalse(byYear.offersEveryGenre)
        XCTAssertEqual(byYear.genre(chosen: ""), "2026")
        XCTAssertEqual(byYear.genre(chosen: "2024"), "2024")
        XCTAssertEqual(byYear.genre(chosen: "Drama"), "2026")
    }

    func testAStreamSaysWhatItIsInPlainWords() throws {
        let said = Data(
            #"""
            {"sources":[{"addon_id":"a","addon":"A","streams":[
              {"kind":"torrent","name":"1080p","title":"1.5 GB","quality":"1080p","url":null,"video_id":null,
               "info_hash":"ab","file_index":0,"trackers":["udp://t.example:80"]},
              {"kind":"url","name":null,"title":null,"quality":"cam","url":"https://v.example/a.mp4","video_id":null,
               "info_hash":null,"file_index":null,"trackers":[]}]}],
             "problems":[{"addon":"B","message":"b.example took too long to answer."}]}
            """#.utf8)
        let answer = try decoder.decode(StreamsAnswer.self, from: said)
        let streams = answer.sources[0].streams
        XCTAssertEqual(streams.map(\.qualityLabel), ["1080p", "Cam"])
        XCTAssertEqual(streams.map(\.kindLabel), ["Torrent", "Direct"])
        XCTAssertEqual(answer.problems.first?.addon, "B")
    }

    func testAChannelsVideoIsReadWithItsDay() throws {
        let said = Data(
            #"""
            {"id":"yt_id:C","type":"channel","name":"C","poster":null,"poster_shape":"square","year":null,
             "rating":null,"genres":[],"description":null,"background":null,"logo":null,"runtime_min":null,
             "cast":[],"directors":[],"trailer_video_id":null,
             "videos":[{"id":"yt_id:C:abcdefghijk","title":"T","thumbnail":null,
               "released":"2023-10-25T21:00:15.000Z","season":null,"episode":null,"video_id":"abcdefghijk"}]}
            """#.utf8)
        let details = try decoder.decode(MediaDetails.self, from: said)
        XCTAssertEqual(details.videos.first?.day, "2023-10-25")
        XCTAssertEqual(details.videos.first?.videoId, "abcdefghijk")
    }
}

final class PlaylistAddingTests: XCTestCase {
    func testADeletedPlaylistSaysWhatItWasAndWhereItWasDeleted() throws {
        let answer = Data(
            #"""
            {"favourites": [], "plays": {}, "playlists": [],
             "deleted_playlists": [
               {"id": "pl_2", "name": "Evening", "songs": 1, "deleted_at": "2026-10-11T04:00:00Z", "by": "device"},
               {"id": "pl_1", "name": "Road Trip", "songs": 12, "deleted_at": null, "by": "computer"}]}
            """#.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let found = try decoder.decode(Listening.self, from: answer)
        let deleted = try XCTUnwrap(found.deletedPlaylists)
        XCTAssertEqual(deleted.map(\.name), ["Evening", "Road Trip"])
        let day: (String) -> String = { _ in "11 Oct 2026" }
        XCTAssertEqual(deleted[0].detail(day: day), "1 song · deleted 11 Oct 2026 · on a phone")
        XCTAssertEqual(deleted[1].detail(day: day), "12 songs · deleted")
        // An engine from before playlists were kept says nothing of them: none, not a fault.
        let older = Data(#"{"favourites": [], "plays": {}, "playlists": []}"#.utf8)
        XCTAssertNil(try decoder.decode(Listening.self, from: older).deletedPlaylists)
        let said = Data(#"{"playlists": []}"#.utf8)
        XCTAssertNil(try decoder.decode(PlaylistsAnswer.self, from: said).deletedPlaylists)
    }

    func testAnExportedPlaylistSaysWhatTheOwnerNeedsToKnow() throws {
        let answer = Data(#"{"path": "/tmp/Road Trip.m3u8", "songs": 12, "left_out": 0}"#.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let saved = try decoder.decode(PlaylistExport.self, from: answer)
        XCTAssertEqual(saved.songs, 12)
        XCTAssertNil(saved.note(asked: "/tmp/Road Trip.m3u8"))  // nothing to say: it's shown
        // The name was taken: the engine never writes over a file.
        let second = PlaylistExport(path: "/tmp/Road Trip (2).m3u8", songs: 12, leftOut: 0)
        XCTAssertEqual(
            second.note(asked: "/tmp/Road Trip.m3u8"),
            "There was already a file of that name, so the playlist was saved as “Road Trip (2).m3u8”.")
        let fewer = PlaylistExport(path: "/tmp/Road Trip.m3u8", songs: 10, leftOut: 2)
        XCTAssertEqual(
            fewer.note(asked: "/tmp/Road Trip.m3u8"),
            "2 songs were left out: their files aren't in the library any more.")
        let one = PlaylistExport(path: "/tmp/Road Trip (2).m3u8", songs: 11, leftOut: 1)
        XCTAssertTrue(one.note(asked: "/tmp/Road Trip.m3u8")?.hasSuffix(
            "1 song was left out: its file isn't in the library any more.") ?? false)
    }

    func testLinesDraggedInAPlaylistLandTogetherWhereTheyWereDropped() {
        let playlist = Playlist(id: "p", name: "Road Trip", trackIds: ["a", "b", "c", "d", "e"])
        // One line down: dropped above "e", it lands after "d".
        XCTAssertEqual(playlist.moving([1], to: 4).ids, ["a", "c", "d", "b", "e"])
        XCTAssertEqual(playlist.moving([1], to: 4).at, 3)
        // One line up, to the top, and to the very end.
        XCTAssertEqual(playlist.moving([3], to: 0).ids, ["d", "a", "b", "c", "e"])
        XCTAssertEqual(playlist.moving([0], to: 5).ids, ["b", "c", "d", "e", "a"])
        XCTAssertEqual(playlist.moving([0], to: 5).at, 4)
        // Several, not beside each other, land together in the order they were.
        let several = playlist.moving([0, 2, 4], to: 2)
        XCTAssertEqual(several.ids, ["b", "a", "c", "e", "d"])
        XCTAssertEqual(several.at, 1)
        // Dropped where they are, or on themselves: nothing changes.
        XCTAssertEqual(playlist.moving([2], to: 2).ids, playlist.trackIds)
        XCTAssertEqual(playlist.moving([2], to: 3).ids, playlist.trackIds)
        XCTAssertEqual(playlist.moving([1, 2], to: 2).ids, playlist.trackIds)
        // A song that's in twice: the line dragged is the one that moves.
        let doubled = Playlist(id: "d", name: "Doubled", trackIds: ["a", "b", "a"])
        XCTAssertEqual(doubled.moving([2], to: 1).ids, ["a", "a", "b"])
        // Nonsense changes nothing and never crashes.
        XCTAssertEqual(playlist.moving([9], to: 0).ids, playlist.trackIds)
        XCTAssertEqual(playlist.moving([1], to: 99).ids, ["a", "c", "d", "e", "b"])
        XCTAssertEqual(playlist.moving([1], to: -3).ids, ["b", "a", "c", "d", "e"])
        XCTAssertEqual(playlist.moving([], to: 2).ids, playlist.trackIds)
        XCTAssertEqual(Playlist(id: "e", name: "Empty").moving([0], to: 0).ids, [])
    }

    func testSongsAlreadyInAPlaylistAreToldApartBeforeTheyreAddedAgain() {
        let playlist = Playlist(id: "p", name: "Road Trip", trackIds: ["a", "b", "c", "d"])
        let sorted = playlist.sorting(adding: ["x", "a", "y", "d", "x", "a"])
        XCTAssertEqual(sorted.new, ["x", "y"])  // each once, in the order given
        XCTAssertEqual(sorted.already, ["a", "d"])
        XCTAssertEqual(playlist.sorting(adding: ["z"]).already, [])
        XCTAssertEqual(Playlist(id: "e", name: "Empty").sorting(adding: ["a", "a"]).new, ["a"])

        // Remove Duplicates: each song once, where it first came.
        let doubled = Playlist(id: "d", name: "Doubled", trackIds: ["a", "b", "a", "c", "b", "a"])
        XCTAssertEqual(doubled.duplicates, 3)
        XCTAssertEqual(doubled.withoutDuplicates, ["a", "b", "c"])
        XCTAssertEqual(playlist.duplicates, 0)
        XCTAssertEqual(playlist.withoutDuplicates, playlist.trackIds)

        XCTAssertNil(Playlist.alreadyQuestion(already: 0, of: 5, in: "Road Trip"))
        XCTAssertEqual(
            Playlist.alreadyQuestion(already: 1, of: 1, in: "Road Trip"),
            "This song is already in “Road Trip”.")
        XCTAssertEqual(
            Playlist.alreadyQuestion(already: 4, of: 4, in: "Road Trip"),
            "All 4 songs are already in “Road Trip”.")
        XCTAssertEqual(
            Playlist.alreadyQuestion(already: 2, of: 2, in: "Road Trip"),
            "Both songs are already in “Road Trip”.")
        XCTAssertEqual(
            Playlist.alreadyQuestion(already: 4, of: 1886, in: "Road Trip"),
            "4 of these 1886 songs are already in “Road Trip”.")
        XCTAssertEqual(
            Playlist.alreadyQuestion(already: 1, of: 3, in: "Road Trip"),
            "1 of these 3 songs is already in “Road Trip”.")
    }
}

final class MusicFinderTests: XCTestCase {
    func testPlaylistsShownLatelyAreRememberedOldestForgottenFirst() throws {
        let name = "playlistsseen-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var seen = PlaylistsSeen.load(from: defaults)
        XCTAssertEqual(seen.ids, [])
        seen.add(["a", "b"])
        seen.add(["b", "c"])  // shown again: counted as shown now
        XCTAssertEqual(seen.ids, ["a", "b", "c"])
        seen.add((0..<PlaylistsSeen.most).map { "p\($0)" })
        XCTAssertEqual(seen.ids.count, PlaylistsSeen.most)
        XCTAssertFalse(seen.ids.contains("a"))  // the oldest can come round again
        seen.save(to: defaults)
        XCTAssertEqual(PlaylistsSeen.load(from: defaults), seen)
        seen.forget()
        XCTAssertEqual(seen.ids, [])
    }

    func testThePlayedStampChangesWhenASongIsPlayed() {
        var listening = Listening(favourites: [], plays: [:], playlists: [])
        XCTAssertEqual(listening.playedStamp, "")
        listening.plays["t1"] = PlayCount(count: 1, lastPlayed: "2026-10-08T01:00:00Z")
        listening.plays["t2"] = PlayCount(count: 9)  // counted, but never dated
        let first = listening.playedStamp
        XCTAssertTrue(first.hasPrefix("t1 "))
        listening.plays["t3"] = PlayCount(count: 1, lastPlayed: "2026-10-08T02:00:00Z")
        XCTAssertNotEqual(listening.playedStamp, first)
        XCTAssertTrue(listening.playedStamp.hasPrefix("t3 "))
    }

    func testAnAddOnSaysWhetherItsForAdultsOnly() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let said = Data(
            #"[{"id": "a", "name": "Films", "address": "https://x.invalid/manifest.json", "types": [], "catalogs": []}, {"id": "b", "name": "Grown", "address": "https://y.invalid/manifest.json", "types": [], "catalogs": [], "adult": true}]"#
                .utf8)
        let addons = try decoder.decode([Addon].self, from: said)
        XCTAssertEqual(addons.map(\.isAdult), [false, true])  // one kept before the mark isn't
        XCTAssertTrue(SidebarRows.all.contains { $0.key == "adultFinder" })
    }

    func testTheTabIsRememberedAndTheOldPagesChoiceIsRead() {
        XCTAssertEqual(MusicFinderTab(saved: "remixes"), .remixes)
        XCTAssertEqual(MusicFinderTab(saved: nil), .whatsNew)
        XCTAssertEqual(MusicFinderTab(saved: "", showedFind: true), .find)  // from before the tabs
        XCTAssertEqual(MusicFinderTab(saved: "playlists", showedFind: true), .playlists)
        XCTAssertEqual(
            MusicFinderTab.allCases.map(\.title), ["What's New", "Find", "Playlists", "Covers & Remixes"])
    }

    func testAFoundPlaylistIsReadAndHasALinkToOpen() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let said = Data(
            #"{"playlists": [{"playlist_id": "PLabc123", "title": "Band best songs", "author": null, "thumbnail": null, "why": "For “Melody” by Band"}], "note": null}"#
                .utf8)
        let found = try decoder.decode(FoundPlaylistsAnswer.self, from: said)
        XCTAssertEqual(found.playlists.first?.link, "https://music.youtube.com/playlist?list=PLabc123")
        XCTAssertNil(found.playlists.first?.author)
        XCTAssertNil(found.note)
    }

    func testSidebarRowsCanBeTakenOutAndPutBack() {
        XCTAssertEqual(SidebarRows.hidden(nil), [])
        var saved = SidebarRows.write(nil, "animeFinder", shown: false)
        saved = SidebarRows.write(saved, "home", shown: false)
        XCTAssertEqual(saved, "home,animeFinder")  // in the sidebar's order
        XCTAssertEqual(SidebarRows.hidden(saved + ",nonsense"), ["home", "animeFinder"])
        XCTAssertEqual(SidebarRows.write(saved, "home", shown: true), "animeFinder")
        XCTAssertEqual(SidebarRows.write("animeFinder", "animeFinder", shown: true), "")
    }
}

final class PendingKeepsTests: XCTestCase {
    func testFilmsStillBeingKeptAreRememberedUntilTheyreDone() throws {
        let name = "pendingkeeps-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(PendingKeeps.load(from: defaults).keeps, [])

        var pending = PendingKeeps()
        let hash = String(repeating: "AB", count: 20)
        pending.add(.init(infoHash: hash, trackers: ["udp://tracker.invalid:1"], title: "The Kid", year: "1921", fileIndex: 2))
        pending.add(.init(infoHash: "cd", trackers: [], title: "Other", convert: false))
        pending.add(.init(infoHash: hash.lowercased(), trackers: [], title: "The Kid", year: "1921"))  // again: once
        pending.save(to: defaults)

        let found = PendingKeeps.load(from: defaults)
        XCTAssertEqual(found.keeps.map(\.title), ["Other", "The Kid"])
        XCTAssertEqual(found.keeps[1].infoHash, hash.lowercased())
        let asked = found.keeps[0].asked
        XCTAssertEqual(asked["info_hash"] as? String, "cd")
        XCTAssertEqual(asked["convert"] as? Bool, false)
        XCTAssertNil(asked["year"])
        XCTAssertNil(asked["file_index"])
        XCTAssertEqual(found.keeps[1].asked["year"] as? String, "1921")

        // One kept from the Finder for adults says so, and isn't listed with the downloads;
        // one remembered before that was noted isn't such a one.
        XCTAssertFalse(found.keeps[0].isApart)
        XCTAssertTrue(PendingKeeps.Keep(infoHash: "ef", trackers: [], title: "X", apart: true).isApart)
        let old = try JSONDecoder().decode(
            PendingKeeps.Keep.self,
            from: Data(#"{"infoHash": "ab", "trackers": [], "title": "Old", "convert": true}"#.utf8))
        XCTAssertFalse(old.isApart)
        // How far along a keep is, for the bar on Downloads.
        XCTAssertNil(TorrentStatus(state: "finding", peers: 0, bytesPerSecond: 0, progress: 0, keeping: true).keepProgress)
        XCTAssertEqual(
            TorrentStatus(state: "fetching", peers: 3, bytesPerSecond: 1, progress: 0.34, keeping: true).keepProgress, 0.34)
        XCTAssertEqual(
            TorrentStatus(state: "complete", peers: 0, bytesPerSecond: 0, progress: 1, keeping: true, converting: 0.5)
                .keepProgress, 0.5)

        var after = found
        after.remove(hash)  // kept, or stopped: forgotten, whatever case its id was given in
        XCTAssertEqual(after.keeps.map(\.title), ["Other"])
    }

    func testAKeepSaysWhatItIsSoItsFiledInItsOwnFolder() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func item(_ type: String, _ name: String) throws -> MediaItem {
            let said = #"{"id":"x:1","type":"\#(type)","name":"\#(name)","poster":null,"poster_shape":"poster","year":"1998-1999","rating":null,"genres":[]}"#
            return try decoder.decode(MediaItem.self, from: Data(said.utf8))
        }
        func part(_ title: String, _ season: String, _ episode: String) throws -> MediaDetails.Video {
            let said = #"{"id":"x:1:2","title":"\#(title)","thumbnail":null,"released":null,"season":\#(season),"episode":\#(episode),"overview":null,"video_id":null}"#
            return try decoder.decode(MediaDetails.Video.self, from: Data(said.utf8))
        }
        func keep(_ item: MediaItem, _ part: MediaDetails.Video? = nil, year: String? = nil) -> [String: Any] {
            PendingKeeps.Keep(infoHash: "ab", trackers: [], of: item, part: part, year: year).asked
        }
        func said(_ asked: [String: Any]) -> [String] {
            ["kind", "title", "year", "show", "season", "episode"].map { key in
                asked[key].map { "\(key)=\($0)" } ?? "-"
            }
        }

        // A film: its own name and year, and nothing of a show.
        let film = try item("movie", "The Kid")
        XCTAssertEqual(said(keep(film, year: "1921-05-01")), ["kind=movie", "title=The Kid", "year=1921", "-", "-", "-"])
        // An episode: its show, where it comes in it, and its own title. No year.
        let series = try item("series", "East of Eden")
        XCTAssertEqual(
            said(keep(series, try part("Pilot", "1", "2"), year: "2026")),
            ["kind=series", "title=Pilot", "-", "show=East of Eden", "season=1", "episode=2"])
        // What the add-on didn't say isn't sent: here, no title and no season.
        XCTAssertEqual(
            said(keep(series, try part("", "null", "5"))),
            ["kind=series", "title=", "-", "show=East of Eden", "-", "episode=5"])

        // Anime is what was opened from a list of anime: the engine's item doesn't say.
        XCTAssertNil(series.anime)
        XCTAssertEqual(series.keptKind, "series")
        let anime = try item("series", "Cowboy Bebop").asAnime
        XCTAssertEqual(
            said(keep(anime, try part("Asteroid Blues", "1", "1"))),
            ["kind=anime", "title=Asteroid Blues", "-", "show=Cowboy Bebop", "season=1", "episode=1"])
        // An anime that's a film stands on its own.
        XCTAssertEqual(
            said(keep(try item("movie", "A Film").asAnime, year: "2001")),
            ["kind=anime", "title=A Film", "year=2001", "-", "-", "-"])

        // A favourite, or what's been watched, carries the mark; one saved before doesn't have it.
        let kept = try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(anime))
        XCTAssertEqual(kept.keptKind, "anime")
        XCTAssertEqual(kept.id, series.id)
        let before = #"{"id":"x:1","type":"series","name":"N","posterShape":"poster","genres":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(MediaItem.self, from: Data(before.utf8)).keptKind, "series")

        // A keep remembered before there were folders is asked for as it was: a movie.
        let name = "pendingkeeps-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let old = #"{"keeps":[{"infoHash":"cd","trackers":[],"title":"East of Eden S01E02","convert":true}]}"#
        defaults.set(Data(old.utf8), forKey: PendingKeeps.key)
        let carried = try XCTUnwrap(PendingKeeps.load(from: defaults).keeps.first)
        XCTAssertEqual(said(carried.asked), ["-", "title=East of Eden S01E02", "-", "-", "-", "-"])
        // Where keeps are listed (Downloads), an episode goes by its show and number, and
        // one kept from the Finder for adults is still marked as apart.
        XCTAssertEqual([carried.name, carried.kindName], ["East of Eden S01E02", "Movie"])
        let listed = PendingKeeps.Keep(
            infoHash: "ab", trackers: [], apart: true, of: anime, part: try part("Asteroid Blues", "1", "1"))
        // (Since 2026-10-17 it's kept in the 18+ folder, whatever its list called it.)
        XCTAssertEqual([listed.name, listed.kindName], ["Cowboy Bebop S01E01", "18+"])
        XCTAssertTrue(listed.isApart)
        XCTAssertEqual(
            said(listed.asked), ["kind=adult", "title=Asteroid Blues", "-", "show=Cowboy Bebop", "season=1", "episode=1"])
        let plain = PendingKeeps.Keep(infoHash: "ab", trackers: [], of: film, year: "1921")
        XCTAssertEqual([plain.name, plain.kindName], ["The Kid", "Movie"])
        XCTAssertFalse(plain.isApart)
        XCTAssertEqual(
            PendingKeeps.Keep(infoHash: "ab", trackers: [], of: series, part: try part("Late", "null", "5")).name,
            "East of Eden E05")
        // And one with a show comes back as it was saved.
        var pending = PendingKeeps()
        pending.add(.init(infoHash: "ef", trackers: [], of: anime, part: try part("Asteroid Blues", "1", "1")))
        pending.save(to: defaults)
        XCTAssertEqual(
            said(try XCTUnwrap(PendingKeeps.load(from: defaults).keeps.first).asked),
            ["kind=anime", "title=Asteroid Blues", "-", "show=Cowboy Bebop", "season=1", "episode=1"])
    }
}

final class VideoFilesTests: XCTestCase {
    func testAConversionsProgressAndEndAreRead() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let going = try decoder.decode(
            FilmConversion.self,
            from: Data(
                #"{"converting": {"path": "/m/a.mkv", "progress": 0.416, "remakes_picture": true}, "last": null}"#
                    .utf8))
        XCTAssertEqual(going.converting?.remakesPicture, true)
        XCTAssertEqual(FilmConversion.note(progress: going.converting?.progress ?? 0), "Converting… 42%")
        XCTAssertEqual(FilmConversion.note(progress: 7), "Converting… 100%")
        let ended = try decoder.decode(
            FilmConversion.self,
            from: Data(#"{"converting": null, "last": {"path": "/m/a.mkv", "saved": "/m/a.mp4"}}"#.utf8))
        XCTAssertNil(ended.converting)
        XCTAssertEqual(ended.last?.saved, "/m/a.mp4")
        XCTAssertNil(ended.last?.error)
        let started = try decoder.decode(
            FilmConversion.Started.self, from: Data(#"{"needed": false, "remakes_picture": false}"#.utf8))
        XCTAssertFalse(started.needed)
    }

    func testOnlyVideoFilesAreListedByNameFromFoldersInsideToo() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("videofiles-\(UUID().uuidString)")
        let inner = folder.appendingPathComponent("Old Films")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["b film.MKV", "notes.txt", ".hidden.mp4", "Old Films/a film.avi"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        // An empty file isn't a film: one left by a copy cut off part way (2026-11-10).
        try Data().write(to: folder.appendingPathComponent("c film (2026).mkv"))
        let found = VideoFiles.inside(folder)
        XCTAssertEqual(found.map(\.name), ["a film", "b film"])
        XCTAssertEqual(found.map(\.kind), ["AVI", "MKV"])
        XCTAssertEqual(found.first?.bytes, 1)
        XCTAssertEqual(VideoFiles.inside(folder.appendingPathComponent("missing")), [])
        // One folder inside can be left out (Videos, in Movies: it has a page of its own).
        XCTAssertEqual(VideoFiles.inside(folder, leavingOut: [inner]).map(\.name), ["b film"])
        XCTAssertEqual(VideoFiles.inside(inner, leavingOut: [inner]).map(\.name), ["a film"])
    }
}

final class UploadSpeedTests: XCTestCase {
    func testTheSpeedShownWhileUploadIsSwitchedToNothing() {
        // The picker offers speeds; "none" is the switch under it.
        XCTAssertEqual(EngineSettings.torrentUploadSpeeds.map(\.value), ["max", "5", "3", "1"])
        // The engine's own choice, when it's a speed.
        XCTAssertEqual(EngineSettings.torrentUploadSpeed(engine: "3", remembered: "5"), "3")
        // Switched to nothing: the speed last chosen, to go back to; Max if none ever was.
        XCTAssertEqual(EngineSettings.torrentUploadSpeed(engine: "none", remembered: "5"), "5")
        XCTAssertEqual(EngineSettings.torrentUploadSpeed(engine: "none", remembered: nil), "max")
        XCTAssertEqual(EngineSettings.torrentUploadSpeed(engine: nil, remembered: "1"), "1")
        // Nonsense kept from somewhere is no speed.
        XCTAssertEqual(EngineSettings.torrentUploadSpeed(engine: "none", remembered: "none"), "max")
        XCTAssertEqual(EngineSettings.torrentUploadSpeed(engine: "fast", remembered: "7"), "max")
    }
}

final class WaysToPlayTests: XCTestCase {
    private func way(_ quality: String?, _ name: String) -> MediaStream {
        let text = #"{"kind": "torrent", "name": "\#(name)", "quality": \#(quality.map { "\"\($0)\"" } ?? "null"), "trackers": []}"#
        return try! JSONDecoder().decode(MediaStream.self, from: Data(text.utf8))
    }

    private func source(_ id: String, _ streams: [MediaStream]) -> StreamsAnswer.Source {
        let named = streams.map { "{\"kind\": \"torrent\", \"name\": \"\($0.name ?? "")\", "
            + "\"quality\": \($0.quality.map { "\"\($0)\"" } ?? "null"), \"trackers\": []}" }
        let text = "{\"addon_id\": \"\(id)\", \"addon\": \"\(id)\", \"streams\": [\(named.joined(separator: ","))]}"
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try! decoder.decode(StreamsAnswer.Source.self, from: Data(text.utf8))
    }

    private func names(_ ways: [StreamsAnswer.Way]) -> [String] {
        ways.map { "\($0.addon):\($0.stream.name ?? "")" }
    }

    func testAtMostThreeOfAQualityByTheOrderOfTheAddOns() {
        // Four add-ons in the owner's order, each with the film in 1080p; two have 4K.
        let answer = StreamsAnswer(
            sources: [
                source("A", [way("1080p", "a1"), way("1080p", "a2"), way("4k", "a3")]),
                source("B", [way("1080p", "b1"), way("720p", "b2")]),
                source("C", [way("4k", "c1"), way("1080p", "c2"), way("1080p", "c3")]),
                source("D", [way("1080p", "d1"), way(nil, "d2")]),
            ], problems: [])
        XCTAssertEqual(answer.ways.count, 10)
        // 1080p: the first from A, B and C, the three highest in the list; not A's
        // second, and nothing of D's. Everything else has three or fewer, and stays.
        XCTAssertEqual(
            names(answer.shortlist()),
            ["A:a1", "A:a3", "B:b1", "B:b2", "C:c1", "C:c2", "D:d2"])
        // In the order they'd have had with nothing left out.
        XCTAssertEqual(answer.shortlist().map(\.id), [0, 2, 3, 4, 5, 6, 9])
    }

    func testOneAddOnsOwnThreeWhenNoOtherHasThatQuality() {
        // Only one add-on has it, five times: its first three, in its own order.
        let alone = StreamsAnswer(
            sources: [source("A", (1...5).map { way("1080p", "a\($0)") })], problems: [])
        XCTAssertEqual(names(alone.shortlist()), ["A:a1", "A:a2", "A:a3"])
        // Two add-ons: one from each first, then the higher one's second.
        let two = StreamsAnswer(
            sources: [
                source("A", [way("720p", "a1"), way("720p", "a2")]),
                source("B", [way("720p", "b1"), way("720p", "b2")]),
            ], problems: [])
        XCTAssertEqual(names(two.shortlist()), ["A:a1", "A:a2", "B:b1"])
        // Twenty-five add-ons with the same film in 1080p: three lines, from the top three.
        let many = StreamsAnswer(
            sources: (1...25).map { source("N\($0)", [way("1080p", "x")]) }, problems: [])
        XCTAssertEqual(many.ways.count, 25)
        XCTAssertEqual(names(many.shortlist()), ["N1:x", "N2:x", "N3:x"])
        // Ways that don't say their quality are one kind too.
        let quiet = StreamsAnswer(
            sources: [source("A", (1...4).map { way(nil, "a\($0)") })], problems: [])
        XCTAssertEqual(quiet.shortlist().count, 3)
        XCTAssertEqual(StreamsAnswer(sources: [], problems: []).shortlist().count, 0)
        XCTAssertEqual(names(two.shortlist(most: 1)), ["A:a1"])
    }
}

final class TorrentStatusTests: XCTestCase {
    func testHowAFilmFromATorrentIsGettingOnInOneLine() {
        XCTAssertEqual(
            TorrentStatus(state: "finding", peers: 0, bytesPerSecond: 0, progress: 0).line,
            "Finding the film…")
        XCTAssertEqual(
            TorrentStatus(state: "fetching", peers: 6, bytesPerSecond: 4_665_073, progress: 0.0948).line,
            "6 sources · 4.7 MB/s · 9% here")
        XCTAssertEqual(
            TorrentStatus(state: "fetching", peers: 1, bytesPerSecond: 0, progress: 0).line,
            "1 source · 0.0 MB/s · 0% here")
        // Looking through what's already here: how far it has looked isn't how much is here.
        let checking = TorrentStatus(state: "checking", peers: 0, bytesPerSecond: 0, progress: 0.05, keeping: true)
        XCTAssertEqual(checking.line, "Checking what's here… 5% looked through")
        XCTAssertEqual(checking.keepLine, "Downloading: checking what's here…")
        XCTAssertNil(checking.keepProgress)
        // The engine's own count of who has the film: seeds have all of it, peers are
        // the others it's connected to.
        XCTAssertEqual(
            TorrentStatus(state: "fetching", peers: 6, bytesPerSecond: 4_665_073, progress: 0.0948, seeds: 2)
                .line,
            "2 seeds · 4 peers · 4.7 MB/s · 9% here")
        XCTAssertEqual(
            TorrentStatus(state: "fetching", peers: 2, bytesPerSecond: 0, progress: 0, seeds: 1).sources,
            "1 seed · 1 peer")
        XCTAssertEqual(
            TorrentStatus(state: "fetching", peers: 0, bytesPerSecond: 0, progress: 0, seeds: 0).sources,
            "0 seeds · 0 peers")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let said = Data(
            #"{"state": "fetching", "peers": 9, "seeds": 3, "bytes_per_second": 0, "progress": 0.5}"#.utf8)
        XCTAssertEqual(try? decoder.decode(TorrentStatus.self, from: said).sources, "3 seeds · 6 peers")
        // A way to play says its size when the add-on does, and the app writes it as the
        // Finder would.
        let way = Data(
            #"{"kind": "torrent", "name": "1080p", "title": "💾 859.37 MB", "quality": "1080p", "size": 901115781, "info_hash": "abab", "file_index": 1, "trackers": []}"#
                .utf8)
        let stream = try? decoder.decode(MediaStream.self, from: way)
        XCTAssertEqual(stream?.size, 901_115_781)
        XCTAssertEqual(stream?.sizeLabel?.replacingOccurrences(of: ",", with: "."), "901.1 MB")
        // Seeders and leechers as a film's page writes them: those with all of it, then
        // the others; from a film that's open, and from a count asked for by a click.
        XCTAssertEqual(
            TorrentStatus(state: "fetching", peers: 30, bytesPerSecond: 0, progress: 0, seeds: 25).swarm,
            "25/5")
        XCTAssertNil(TorrentStatus(state: "fetching", peers: 30, bytesPerSecond: 0, progress: 0).swarm)
        // A film that's open says who has it as libtorrent knows it (a tracker's own
        // figures, here); the player's own line still says who it's fetching from.
        let open = TorrentStatus(
            state: "fetching", peers: 45, bytesPerSecond: 0, progress: 0, seeds: 40,
            swarmSeeds: 1500, swarmPeers: 1700)
        XCTAssertEqual(open.swarm, "1500/200")
        XCTAssertEqual(open.sources, "40 seeds · 5 peers")
        let told = Data(
            #"{"state": "fetching", "peers": 9, "seeds": 7, "swarm_seeds": 7, "swarm_peers": 9, "bytes_per_second": 0, "progress": 0.1}"#
                .utf8)
        XCTAssertEqual(try? decoder.decode(TorrentStatus.self, from: told).swarm, "7/2")
        let scraped = Data(#"{"counts": [{"info_hash": "abab", "seeds": 25, "peers": 30}]}"#.utf8)
        XCTAssertEqual(
            try? decoder.decode(TrackerCounts.self, from: scraped).counts,
            [TrackerCount(infoHash: "abab", seeds: 25, peers: 30)])
        XCTAssertEqual(WayToPlayColumns.swarmStart, 170 + 64 + 90 + 48)
        let silent = Data(#"{"kind": "youtube", "video_id": "O5WXokyub-4", "trackers": []}"#.utf8)
        XCTAssertNil((try? decoder.decode(MediaStream.self, from: silent))?.sizeLabel)
        XCTAssertEqual(
            TorrentStatus(state: "complete", peers: 3, bytesPerSecond: 0, progress: 1).line,
            "All of the film is here")
    }

    func testAFilmBeingKeptSaysHowFarItIsAndWhereItWent() {
        let playing = TorrentStatus(state: "fetching", peers: 6, bytesPerSecond: 0, progress: 0.3)
        XCTAssertNil(playing.keepLine)
        XCTAssertFalse(playing.isKeeping)
        let keeping = TorrentStatus(
            state: "fetching", peers: 6, bytesPerSecond: 5_200_000, progress: 0.34, keeping: true)
        XCTAssertTrue(keeping.isKeeping)
        XCTAssertEqual(
            keeping.keepLine, "Downloading: 34% here · 5.2 MB/s. It carries on while the app is open, and picks up again when it's reopened.")
        let kept = TorrentStatus(
            state: "complete", peers: 0, bytesPerSecond: 0, progress: 1, keeping: false,
            keptPath: "/Users/someone/Movies/The Kid (1921).mp4")
        XCTAssertFalse(kept.isKeeping)
        XCTAssertEqual(kept.keepLine, "Downloaded to your Movies folder as “The Kid (1921).mp4”")
        let failed = TorrentStatus(
            state: "complete", peers: 0, bytesPerSecond: 0, progress: 1, keepError: "No room.")
        XCTAssertEqual(failed.keepLine, "Couldn't download it: No room.")
        let converting = TorrentStatus(
            state: "complete", peers: 0, bytesPerSecond: 0, progress: 1, keeping: true, converting: 0.42)
        XCTAssertEqual(
            converting.keepLine,
            "Converting it for phones and tablets: 42%. It carries on while the app is open, and picks up again when it's reopened.")
        XCTAssertTrue(converting.isKeeping)
        let noted = TorrentStatus(
            state: "complete", peers: 0, bytesPerSecond: 0, progress: 1, keeping: false,
            keptPath: "/Users/someone/Movies/Old.avi", keepNote: "It was left as it arrived: no.")
        XCTAssertEqual(
            noted.keepLine, "Downloaded to your Movies folder as “Old.avi”. It was left as it arrived: no.")
    }
}

final class VideoHitTests: XCTestCase {
    private func videos() throws -> [VideoHit] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let said = Data(
            #"""
            {"videos":[
             {"video_id":"aaaaaaaaaaa","title":"A","channel":null,"channel_id":null,
              "duration_s":100,"views":50,"published":"2026-10-01","thumbnail":null},
             {"video_id":"bbbbbbbbbbb","title":"B","channel":null,"channel_id":null,
              "duration_s":null,"views":null,"published":null,"thumbnail":null},
             {"video_id":"ccccccccccc","title":"C","channel":null,"channel_id":null,
              "duration_s":900,"views":7000,"published":"2024-10-08","thumbnail":null},
             {"video_id":"ddddddddddd","title":"D","channel":null,"channel_id":null,
              "duration_s":100,"views":50,"published":"2026-10-07","thumbnail":null}]}
            """#.utf8)
        return try decoder.decode(VideosAnswer.self, from: said).videos
    }

    func testVideosArrangedEachWay() throws {
        let found = try videos()
        func order(_ sort: VideoSort) -> String { sort.arranged(found).map(\.title).joined() }
        XCTAssertEqual(order(.bestMatch), "ABCD")
        // One with nothing to go by is last; ties keep the search's order.
        XCTAssertEqual(order(.newest), "DACB")
        XCTAssertEqual(order(.oldest), "CADB")
        XCTAssertEqual(order(.mostViews), "CADB")
        XCTAssertEqual(order(.leastViews), "ADCB")
        XCTAssertEqual(order(.longest), "CADB")
        XCTAssertEqual(order(.shortest), "ADCB")
        XCTAssertEqual(VideoSort.allCases.map(\.title).count, 7)
    }

    func testAVideosAgeInWords() throws {
        let found = try videos()
        var day = DateComponents()
        (day.year, day.month, day.day, day.hour) = (2026, 10, 7, 12)
        day.timeZone = TimeZone(identifier: "UTC")
        let now = Calendar(identifier: .gregorian).date(from: day)!
        XCTAssertEqual(
            found.map { $0.age(now: now) }, ["6 days ago", "", "1 year ago", "today"])
    }

    func testAVideosLengthAndViewsInRoundNumbers() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let said = Data(
            #"""
            {"videos":[{"video_id":"abcdefghijk","title":"T","channel":"NASA","channel_id":"UCx",
              "duration_s":144,"views":1643948,"published":null,"thumbnail":null},
             {"video_id":"abcdefghijl","title":"Long","channel":null,"channel_id":null,
              "duration_s":3723,"views":null,"published":"2026-10-01","thumbnail":null}]}
            """#.utf8)
        let videos = try decoder.decode(VideosAnswer.self, from: said).videos
        XCTAssertEqual(videos.map(\.length), ["2:24", "1:02:03"])
        XCTAssertEqual(videos.map(\.viewsLabel), ["1.6M views", ""])
        XCTAssertEqual(videos[0].result.artists, ["NASA"])
        XCTAssertEqual(videos[1].result.artists, [])
        XCTAssertEqual(
            [950, 1000, 12_400, 999_999, 2_000_000, 2_100_000_000].map(VideoHit.round),
            ["950", "1K", "12K", "999K", "2M", "2.1B"])
    }

    func testAChannelFromAnAddonIsKnownByItsOwnId() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func item(_ id: String) throws -> MediaItem {
            let said = #"{"id":"\#(id)","type":"channel","name":"N","poster":"https://p.example/a.jpg","poster_shape":"square","year":null,"rating":null,"genres":[]}"#
            return try decoder.decode(MediaItem.self, from: Data(said.utf8))
        }
        let channel = try XCTUnwrap(ChannelRef(item: item("yt_id:UCLA_DiR1FfKNvjuUpBHmylQ")))
        XCTAssertEqual(channel.channelId, "UCLA_DiR1FfKNvjuUpBHmylQ")
        XCTAssertEqual(channel.thumbnail, "https://p.example/a.jpg")
        XCTAssertNil(ChannelRef(item: try item("tt0012349")))
    }
}

final class WebPicturesTests: XCTestCase {
    func testAChannelsPictureIsAskedForAtTheSizeShown() {
        XCTAssertEqual(
            WebPictures.sized("https://yt3.ggpht.com/abc=s800-c-k-c0x00ffffff-no-rj", points: 200),
            "https://yt3.ggpht.com/abc=s400-c-k-c0x00ffffff-no-rj")
        XCTAssertEqual(
            WebPictures.sized("https://yt3.googleusercontent.com/abc=s900-c-k", points: 56),
            "https://yt3.googleusercontent.com/abc=s112-c-k")
        // Anything else is left as it is.
        XCTAssertEqual(
            WebPictures.sized("https://images.metahub.space/poster/small/tt1/img", points: 200),
            "https://images.metahub.space/poster/small/tt1/img")
        XCTAssertEqual(WebPictures.sized("https://yt3.ggpht.com/no-size", points: 200), "https://yt3.ggpht.com/no-size")
        XCTAssertNil(WebPictures.sized(nil, points: 200))
    }
}

final class WordingTests: XCTestCase {
    func testTheEnginesSentencesArePutIntoTheAppsWords() {
        XCTAssertEqual(
            Wording.plain("YouTube is slowing us down; try again after 3:10am."),
            "The service is slowing us down; try again after 3:10am.")
        XCTAssertEqual(
            Wording.plain("Not found. YouTube Music has no such song on YouTube."),
            "Not found. The music service has no such song on the service.")
        XCTAssertEqual(Wording.plain("Nothing about it"), "Nothing about it")
        // The owner's word for an add-on is "plugin".
        XCTAssertEqual(
            Wording.plain("An add-on didn't answer. None of your add-ons has it."),
            "A plugin didn't answer. None of your plugins has it.")
        XCTAssertEqual(Wording.plain("That isn't an add-on's address."), "That isn't a plugin's address.")
    }

    func testOnlySentencesAreChangedNeverANameOrAnId() throws {
        let answer: [String: Any] = [
            "note": "YouTube Music gave 3 radios.",
            "picks": [["title": "YouTube Poop", "why": "Like a song on YouTube Music"]],
            "channel": "YouTube Movies",
        ]
        let plain = try XCTUnwrap(Wording.plain(answer: answer) as? [String: Any])
        XCTAssertEqual(plain["note"] as? String, "The music service gave 3 radios.")
        XCTAssertEqual(plain["channel"] as? String, "YouTube Movies")
        let pick = try XCTUnwrap((plain["picks"] as? [[String: Any]])?.first)
        XCTAssertEqual(pick["title"] as? String, "YouTube Poop")
        XCTAssertEqual(pick["why"] as? String, "Like a song on the music service")
    }
}

final class FilmExtrasTests: XCTestCase {
    func testATracksNameInAMenu() {
        XCTAssertEqual(FilmTrack.label(number: 2, title: nil, language: nil), "Track 2")
        XCTAssertEqual(FilmTrack.label(number: 1, title: "Commentary", language: "und"), "Commentary")
        XCTAssertEqual(FilmTrack.label(number: 1, title: " ", language: "zz-nothing"), "zz-nothing")
        let english = FilmTrack(id: 3, kind: .subtitles, title: "SDH", language: "en", selected: true)
        XCTAssertTrue(english.label.hasSuffix(" · SDH") && english.label.count > 6)
        XCTAssertEqual(FilmTrack.Kind(rawValue: "audio"), .sound)
        XCTAssertNil(FilmTrack.Kind(rawValue: "video"))
    }

    func testAMenuIsThereOnlyWhenTheresSomethingToChoose() {
        let english = FilmTrack(id: 1, kind: .sound, title: "Main", language: nil, selected: true)
        let other = FilmTrack(id: 2, kind: .sound, title: "Commentary", language: nil, selected: false)
        let words = FilmTrack(id: 1, kind: .subtitles, title: "Signs", language: nil, selected: false)
        // One sound track can't be switched for anything; two can.
        XCTAssertFalse(FilmTrack.offersChoice([english], of: .sound))
        XCTAssertTrue(FilmTrack.offersChoice([english, other], of: .sound))
        // Any subtitles can be switched on and off; none at all is no menu.
        XCTAssertFalse(FilmTrack.offersChoice([english, other], of: .subtitles))
        XCTAssertTrue(FilmTrack.offersChoice([english, words], of: .subtitles))
        XCTAssertFalse(FilmTrack.offersChoice([], of: .sound))
    }

    func testAMenusButtonSaysWhatsChosen() {
        let english = FilmTrack(id: 1, kind: .sound, title: "Main", language: nil, selected: true)
        let other = FilmTrack(id: 2, kind: .sound, title: "Commentary", language: nil, selected: false)
        let words = FilmTrack(id: 1, kind: .subtitles, title: "Signs", language: nil, selected: false)
        let shown = FilmTrack(id: 2, kind: .subtitles, title: "Full", language: nil, selected: true)
        XCTAssertEqual(FilmTrack.chosen([english, other, words], of: .sound), "Sound: Main")
        XCTAssertEqual(FilmTrack.chosen([english, other, words], of: .subtitles), "Subtitles: Off")
        XCTAssertEqual(FilmTrack.chosen([english, words, shown], of: .subtitles), "Subtitles: Full")
    }

    func testAFilmOpensWhereItWasLeft() {
        var places = FilmPositions()
        let start = Date(timeIntervalSince1970: 1_000_000)
        places.watched("a", to: 32, of: 6000, now: start)
        XCTAssertEqual(places.place(of: "a"), 32)
        XCTAssertNil(places.place(of: "b"))
        // Hardly begun, in its credits, or of no known length: it starts again.
        places.watched("b", to: 5, of: 6000)
        places.watched("c", to: 5950, of: 6000)
        places.watched("d", to: 300, of: 0)
        XCTAssertEqual(places.places.keys.sorted(), ["a"])
        places.watched("a", to: 5990, of: 6000)
        XCTAssertNil(places.place(of: "a"))
        // The film watched longest ago is forgotten first.
        for number in 0...FilmPositions.most {
            places.watched("f\(number)", to: 100, of: 6000, now: start.addingTimeInterval(Double(number)))
        }
        XCTAssertEqual(places.places.count, FilmPositions.most)
        XCTAssertNil(places.place(of: "f0"))
        XCTAssertEqual(places.place(of: "f1"), 100)
        // It survives being put away and read back.
        let defaults = UserDefaults(suiteName: "film-positions-test")!
        defaults.removePersistentDomain(forName: "film-positions-test")
        places.save(in: defaults)
        XCTAssertEqual(FilmPositions.saved(in: defaults), places)
        defaults.removePersistentDomain(forName: "film-positions-test")
    }

    func testAFilmOpensWhereItWasLeftLatest() {
        // 2026-12-20: this Mac's own place, or the history's (another way, a paired device),
        // whichever was left later. This Mac's no longer always wins.
        let early = Date(timeIntervalSince1970: 1_000_000)
        let later = early.addingTimeInterval(3600)
        let own = FilmPositions.Place(seconds: 1800, at: early)
        let device = FilmPositions.Place(seconds: 2700, at: later)
        XCTAssertEqual(FilmPositions.start(own: own, history: device), 2700)
        let deviceEarlier = FilmPositions.Place(seconds: 2700, at: early)
        XCTAssertEqual(FilmPositions.start(own: FilmPositions.Place(seconds: 1800, at: later), history: deviceEarlier), 1800)
        XCTAssertEqual(FilmPositions.start(own: own, history: nil), 1800)
        XCTAssertEqual(FilmPositions.start(own: nil, history: device), 2700)
        XCTAssertNil(FilmPositions.start(own: nil, history: nil))
        // Left at the same moment (the history is this Mac's own, noted with it): this way's.
        XCTAssertEqual(FilmPositions.start(own: own, history: FilmPositions.Place(seconds: 1700, at: early)), 1800)
    }

    func testAFilmFinishedElsewhereSinceStartsAtItsBeginning() {
        // 2026-12-24: half of it here, the rest on a device. Months later it opened here at the half.
        let early = Date(timeIntervalSince1970: 1_000_000)
        let later = early.addingTimeInterval(3600)
        func entry(_ seconds: Double, _ length: Double, _ at: Date) -> WatchHistory.Entry {
            WatchHistory.Entry(id: "tt1", kind: .movie, name: "A Film", seconds: seconds, length: length, at: at)
        }
        let own = FilmPositions.Place(seconds: 3000, at: early)
        XCTAssertNil(FilmPositions.start(own: own, history: entry(5900, 6000, later).place))
        XCTAssertNil(FilmPositions.start(own: own, history: entry(5500, 6000, later).place))  // past nine tenths
        // Under nine tenths of a short film, though in its last minute and a half: part way (2026-12-25).
        XCTAssertEqual(FilmPositions.start(own: own, history: entry(520, 600, later).place), 520)
        XCTAssertNil(FilmPositions.start(own: nil, history: entry(5900, 6000, later).place))
        // Watched again here since, part way: there.
        let again = FilmPositions.Place(seconds: 1200, at: later.addingTimeInterval(60))
        XCTAssertEqual(FilmPositions.start(own: again, history: entry(5900, 6000, later).place), 1200)
        // Only started there, or hardly begun: this Mac's own place stays.
        XCTAssertEqual(FilmPositions.start(own: own, history: entry(0, 0, later).place), 3000)
        XCTAssertEqual(FilmPositions.start(own: own, history: entry(10, 6000, later).place), 3000)
        // Paused here while it was finished there: played on, it isn't sent back to its beginning.
        XCTAssertNil(FilmPositions.elsewhere(entry(5900, 6000, later), playedTo: 3000, pausedAt: early))
    }

    func testAFilmOfAnyLengthIsWatchedAtNineTenthsAndNotBefore() {
        // 2026-12-25: the last minute and a half was taken for the end too, so a film under fifteen
        // minutes left there was in Continue Watching, part watched, and opened at its beginning.
        // (minutes, left under nine tenths of it, left at nine tenths or past it), in seconds
        let films: [(minutes: Double, partWay: [Double], over: [Double])] = [
            (5, [200, 211, 269], [270, 295]), (14, [740, 751, 755], [756, 800]), (90, [4800, 4859], [4860, 5350]),
        ]
        let at = Date(timeIntervalSince1970: 1_000_000)
        for film in films {
            let length = film.minutes * 60
            for (seconds, isOver) in film.partWay.map({ ($0, false) }) + film.over.map({ ($0, true) }) {
                let which = "\(seconds) s of \(film.minutes) minutes"
                var places = FilmPositions()
                places.watched("a", to: seconds, of: length, now: at)
                XCTAssertEqual(places.place(of: "a"), isOver ? nil : seconds, which)
                let entry = WatchHistory.Entry(
                    id: "tt1", kind: .movie, name: "A Film", seconds: seconds, length: length, at: at)
                XCTAssertEqual(entry.place?.seconds, isOver ? 0 : seconds, which)
                XCTAssertEqual(
                    FilmPositions.start(own: places.placed("a"), history: entry.place), isOver ? nil : seconds, which)
                // What the rows and the tick say of it is what opening it does.
                XCTAssertEqual(entry.isUnfinished, !isOver, which)
                var parts = PartWatched()
                parts.noted("tt1", at: seconds, of: length, now: at)
                XCTAssertEqual(parts.progress(of: "tt1") == nil, isOver, which)
            }
        }
    }

    func testAnEntrysPlaceIsWhereItWasLeftOrItsBeginning() {
        let at = Date(timeIntervalSince1970: 1_000_000)
        var entry = WatchHistory.Entry(id: "tt1", kind: .movie, name: "A Film", seconds: 1800, length: 6000, at: at)
        XCTAssertEqual(entry.place, FilmPositions.Place(seconds: 1800, at: at))
        // Only started (no place and no length yet), or hardly begun: not a place.
        for (seconds, length) in [(0.0, 0.0), (10, 6000)] {
            (entry.seconds, entry.length) = (seconds, length)
            XCTAssertNil(entry.place, "\(seconds) of \(length)")
        }
        // Watched: its beginning.
        (entry.seconds, entry.length) = (5500, 6000)
        XCTAssertEqual(entry.place, FilmPositions.Place(seconds: 0, at: at))
    }

    func testAnEntryOnlyStartedElsewhereKeepsThePlaceHere() {
        // 2026-12-20: a device that died just after starting an episode sent only that: newer,
        // with no place or length. The place here stays, the time is the device's.
        let early = Date(timeIntervalSince1970: 1_000_000)
        let later = early.addingTimeInterval(3600)
        func episode(_ id: String, _ seconds: Double, _ length: Double, _ at: Date) -> WatchHistory.Entry {
            var entry = WatchHistory.Entry(
                id: "tt9", kind: .series, name: "A Series", seconds: seconds, length: length, at: at)
            entry.episodeId = id
            return entry
        }
        var history = WatchHistory([episode("tt9:1:3", 1500, 2600, early)])
        history.merge([episode("tt9:1:3", 0, 0, later)])
        XCTAssertEqual(history.entries.map(\.seconds), [1500])
        XCTAssertEqual(history.entries.map(\.length), [2600])
        XCTAssertEqual(history.entries.map(\.at), [later])
        // The next episode, only started there: it's the one to carry on with, from its start.
        history.merge([episode("tt9:1:4", 0, 0, later.addingTimeInterval(60))])
        XCTAssertEqual(history.entries.map(\.episodeId), ["tt9:1:4"])
        XCTAssertEqual(history.entries.map(\.seconds), [0])
        // A newer place there is taken whole, as before.
        history.merge([episode("tt9:1:4", 900, 2600, later.addingTimeInterval(120))])
        XCTAssertEqual(history.entries.map(\.seconds), [900])
    }
}

final class SeriesTests: XCTestCase {
    func testASeriesSeasonsAndEpisodes() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func video(_ season: Int, _ episode: Int) -> String {
            #"{"id":"tt1:\#(season):\#(episode)","title":"E\#(episode)","thumbnail":null,"released":"2026-10-01T11:00:00.000Z","season":\#(season),"episode":\#(episode),"overview":"What happens","video_id":null}"#
        }
        let said = #"{"id":"tt1","type":"series","name":"East of Eden","poster":null,"year":"2026","rating":null,"genres":[],"description":null,"background":null,"logo":null,"runtime_min":59,"cast":[],"directors":[],"trailer_video_id":null,"videos":[\#([video(2, 1), video(0, 1), video(0, 2), video(1, 2), video(1, 1)].joined(separator: ","))]}"#
        let series = try decoder.decode(MediaDetails.self, from: Data(said.utf8))
        // In order, with the specials last.
        XCTAssertEqual(series.seasons, [1, 2, 0])
        XCTAssertEqual(series.seasons.map(MediaDetails.seasonName), ["Season 1", "Season 2", "Specials"])
        let first = series.episodes(in: 1)
        XCTAssertEqual(first.map(\.id), ["tt1:1:1", "tt1:1:2"])
        XCTAssertEqual(first[1].number, "S1 E2")
        // Mark Season 1 as Watched: what's out of it. Not for a season with only one episode, nor
        // the specials, nor episodes still to come (2026-12-25).
        XCTAssertEqual(series.markable(season: 1, by: "2026-10-02").map(\.id), ["tt1:1:1", "tt1:1:2"])
        XCTAssertTrue(series.markable(season: 1, by: "2026-10-01T10:59:00Z").isEmpty)
        XCTAssertTrue(series.markable(season: 2, by: "2026-10-02").isEmpty)
        XCTAssertTrue(series.markable(season: 0, by: "2026-10-02").isEmpty)
        // With all of it watched it's Not Watched that's offered, as on a card (2026-12-25).
        func offered(_ watched: [String], by now: String = "2026-10-02") -> MediaDetails.SeasonMarking? {
            series.marking(
                season: 1, finished: Finished(Dictionary(uniqueKeysWithValues: watched.map { ($0, Date()) })), by: now)
        }
        XCTAssertEqual(offered([])?.words, "Mark Season 1 as Watched")
        XCTAssertEqual(offered(["tt1:1:1"])?.watched, true)
        XCTAssertEqual(offered(["tt1:1:1"])?.ids, ["tt1:1:1", "tt1:1:2"])
        XCTAssertEqual(offered(["tt1:1:1", "tt1:1:2"])?.words, "Mark Season 1 as Not Watched")
        XCTAssertEqual(offered(["tt1:1:1", "tt1:1:2"])?.watched, false)
        XCTAssertEqual(offered(["tt1:1:1", "tt1:1:2"])?.ids, ["tt1:1:1", "tt1:1:2"])
        XCTAssertNil(offered([], by: "2026-10-01T10:59:00Z"))
        XCTAssertEqual(first[1].name(in: series.name), "East of Eden S01E02")
        XCTAssertEqual(first[1].overview, "What happens")
        XCTAssertEqual(first[1].day, "2026-10-01")
        XCTAssertTrue(series.episodes(in: 9).isEmpty)
    }

    func testOnlyListsThatNeedNothingAreOffered() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func list(_ id: String, _ extra: String) -> String {
            #"{"type":"series","id":"\#(id)","name":null,"extra":[\#(extra)]}"#
        }
        let all = [
            list("top", #"{"name":"genre","required":false,"options":[]},{"name":"search","required":false,"options":[]}"#),
            list("year", #"{"name":"genre","required":true,"options":["2026"]}"#),
            list("last-videos", #"{"name":"lastVideosIds","required":false,"options":[]}"#),
            list("found", #"{"name":"search","required":true,"options":[]}"#),
        ].joined(separator: ",")
        let lists = try decoder.decode([Addon.Catalog].self, from: Data("[\(all)]".utf8))
        XCTAssertEqual(lists.map(\.canBeBrowsed), [true, true, false, false])
    }
}

final class HomeTests: XCTestCase {
    private func item(_ id: String, _ type: String, _ genres: [String]) -> MediaItem {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let list = genres.map { "\"\($0)\"" }.joined(separator: ",")
        let said = #"{"id":"\#(id)","type":"\#(type)","name":"N \#(id)","poster":null,"poster_shape":"poster","year":null,"rating":null,"genres":[\#(list)]}"#
        return try! decoder.decode(MediaItem.self, from: Data(said.utf8))
    }

    func testTheRowsOnOfferAndTheOwnersChoiceOfThem() {
        let all = HomeSection.all(movieGenres: ["Action", "Comedy"], seriesGenres: ["Crime"])
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)  // no two the same
        XCTAssertTrue(all.contains { $0.id == "movies.genre.Action" && $0.title == "Action Movies" })
        XCTAssertTrue(all.contains { $0.id == "series.genre.Crime" && $0.genre == "Crime" })
        XCTAssertEqual(all.first { $0.id == "series.continue" }?.kind, "continue")
        XCTAssertEqual(all.first { $0.id == "movies.genre.Action" }?.kind, "genre")
        // The page starts as the owner drew it, and every row of that is on offer.
        var layout = HomeLayout()
        XCTAssertEqual(layout.sections(from: all).map(\.id), HomeSection.standard)
        layout.set("movies.genre.Action", shown: true)
        layout.set("movies.genre.Action", shown: true)  // once is once
        layout.set("songs.favourites", shown: false)
        layout.move("movies.genre.Action", by: -1)
        layout.move("songs.recommended", by: -1)  // already first: stays
        XCTAssertEqual(layout.shown.first, "songs.recommended")
        XCTAssertEqual(layout.shown.suffix(2), ["movies.genre.Action", "series.popular"])
        // A search by two genres, added from its Finder, is a row too.
        let custom = HomeSection.custom(.series, "Documentary", "Crime")
        XCTAssertEqual(custom.title, "Custom Search Documentary + Crime")
        XCTAssertEqual(custom.kind, "custom")
        XCTAssertEqual([custom.genre, custom.also], ["Documentary", "Crime"])
        XCTAssertEqual(HomeSection(customID: custom.id), custom)
        XCTAssertEqual(
            HomeSection(customID: HomeSection.custom(.movies, "Sci-Fi", "Film & TV").id)?.also, "Film & TV")
        for wrong in ["movies.genre.Action", "songs.custom.A|and|B", "movies.custom.A", "movies.custom.|and|B"] {
            XCTAssertNil(HomeSection(customID: wrong))
        }
        layout.set(custom.id, shown: true)
        XCTAssertEqual(layout.sections(from: all).last, custom)
        // Customise Home lists what was made as it opened: taken off, it can be put back (2026-12-30).
        XCTAssertEqual(layout.made, [custom])
        XCTAssertFalse(all.contains(custom))
        XCTAssertEqual(HomeLayout().made, [])
        // Dragged into another order; a chosen row that isn't listed just now stays, last.
        var dragged = HomeLayout(["a", "b", "c", "d"])
        dragged.arrange(["c", "a", "c", "x", "b"])
        XCTAssertEqual(dragged.shown, ["c", "a", "b", "d"])
        // Not last when it wasn't: the plugins out of reach, their rows keep their places.
        dragged.arrange(["d", "c"])
        XCTAssertEqual(dragged.shown, ["d", "a", "b", "c"])
        layout.set(custom.id, shown: false)
        // A row that's no longer on offer (its genre went from the add-on) isn't drawn.
        XCTAssertFalse(
            layout.sections(from: HomeSection.all(movieGenres: [], seriesGenres: []))
                .contains { $0.id == "movies.genre.Action" })
        let defaults = UserDefaults(suiteName: "home-test")!
        defaults.removePersistentDomain(forName: "home-test")
        XCTAssertEqual(HomeLayout.saved(in: defaults), HomeLayout())
        layout.save(in: defaults)
        XCTAssertEqual(HomeLayout.saved(in: defaults), layout)
        defaults.removePersistentDomain(forName: "home-test")
    }

    func testARowShowsOnlyWholeCards() {
        // Five cards of 122 with 16 between need 674; a point less and it's four.
        XCTAssertEqual(HomePaging.fitting(674, card: 122, gap: 16), 5)
        XCTAssertEqual(HomePaging.fitting(673, card: 122, gap: 16), 4)
        XCTAssertEqual(HomePaging.fitting(1400, card: 122, gap: 16), 10)
        XCTAssertEqual(HomePaging.fitting(50, card: 122, gap: 16), 1)  // never none
        XCTAssertEqual(HomePaging.fitting(-40, card: 122, gap: 16), 1)
    }

    func testWhatsBeenWatched() {
        var history = WatchHistory()
        let start = Date(timeIntervalSince1970: 2_000_000)
        history.watched(.init(id: "v1", kind: .video, name: "One", detail: "Channel", at: start))
        history.watched(.init(id: "m1", kind: .movie, name: "Film", item: item("m1", "movie", ["Drama"])))
        history.place("v1", seconds: 300, length: 3000)
        XCTAssertEqual(history.recent(.video).map(\.id), ["v1"])
        XCTAssertEqual(history.unfinished(.video).first?.progress, 0.1)
        XCTAssertTrue(history.unfinished(.movie).isEmpty)  // not begun
        // Started again from a list, it keeps its place and comes to the front.
        history.watched(.init(id: "v1", kind: .video, name: "One"))
        XCTAssertEqual(history.entries.map(\.id), ["v1", "m1"])
        XCTAssertEqual(history.entries[0].seconds, 300)
        // Hardly begun, or nearly over: not something to carry on with.
        history.place("v1", seconds: 5, length: 3000)
        XCTAssertTrue(history.unfinished(.video).isEmpty)
        history.place("v1", seconds: 2990, length: 3000)
        XCTAssertTrue(history.unfinished(.video).isEmpty)
        // A short video's last stretch is a share of it, not a minute and a half.
        history.place("v1", seconds: 60, length: 100)
        XCTAssertEqual(history.unfinished(.video).count, 1)
        history.forget("v1")
        XCTAssertEqual(history.entries.map(\.id), ["m1"])
        for number in 0...WatchHistory.most { history.watched(.init(id: "x\(number)", kind: .video, name: "X")) }
        XCTAssertEqual(history.entries.count, WatchHistory.most)
        let defaults = UserDefaults(suiteName: "history-test")!
        defaults.removePersistentDomain(forName: "history-test")
        history.save(in: defaults)
        XCTAssertEqual(WatchHistory.saved(in: defaults).entries.count, WatchHistory.most)
        defaults.removePersistentDomain(forName: "history-test")
    }

    func testFavouriteFilmsAndWhatTheySuggest() {
        var favourites = MediaFavourites()
        let (film, show) = (item("m1", "movie", ["Crime", "Drama"]), item("s1", "series", ["Crime"]))
        favourites.toggle(film)
        favourites.toggle(show)
        XCTAssertTrue(favourites.contains(film))
        XCTAssertEqual(favourites.of(type: "movie").map(\.id), ["m1"])
        let defaults = UserDefaults(suiteName: "media-favourites-test")!
        defaults.removePersistentDomain(forName: "media-favourites-test")
        favourites.save(in: defaults)
        XCTAssertEqual(MediaFavourites.saved(in: defaults), favourites)
        favourites.toggle(film)
        XCTAssertFalse(favourites.contains(film))
        defaults.removePersistentDomain(forName: "media-favourites-test")
    }
}

/// Rounds of something looked at again and again (a save's progress): once stopped, a round
/// already under way shows nothing (2026-12-24: the browser window's Stop said "Stopped.", and the
/// round asking the engine just then put "Saving: 18%" back over it).
@MainActor
final class RoundsTests: XCTestCase {
    private final class Seen {
        var shown: [Int] = []
        var round = 0
        var waiting: CheckedContinuation<Void, Never>?
    }

    func testARoundUnderWayWhenStoppedShowsNothing() async throws {
        let seen = Seen()
        let rounds = Rounds.start(every: .milliseconds(10)) { () -> Int? in
            seen.round += 1
            let round = seen.round
            if round == 2 { await withCheckedContinuation { seen.waiting = $0 } }
            return round
        } show: { seen.shown.append($0) }
        // Round 1 is shown; round 2 is waiting on its question.
        let until = Date().addingTimeInterval(5)
        while seen.waiting == nil, Date() < until { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(seen.waiting, "round 2 never started")
        XCTAssertEqual(seen.shown, [1])
        rounds.cancel()
        seen.waiting?.resume()
        await rounds.value
        XCTAssertEqual(seen.shown, [1], "the round under way when it was stopped showed what it found")
        XCTAssertEqual(seen.round, 2, "no round starts once it's stopped")
    }

    func testEachRoundShowsWhatItFindsAndNothingWhenItFindsNothing() async throws {
        let seen = Seen()
        let rounds = Rounds.start(every: .milliseconds(5)) { () -> Int? in
            seen.round += 1
            return seen.round.isMultiple(of: 2) ? nil : seen.round
        } show: { seen.shown.append($0) }
        let until = Date().addingTimeInterval(5)
        while seen.shown.count < 3, Date() < until { try await Task.sleep(for: .milliseconds(5)) }
        rounds.cancel()
        await rounds.value
        XCTAssertEqual(Array(seen.shown.prefix(3)), [1, 3, 5])
    }
}

/// A device's sending is let go of in the engine only once it's been added up for its profile.
final class SentWatchingTests: XCTestCase {
    func testASendingIsTakenUnlessItsProfileWasSwitchedFromWhileItWasAddedUp() {
        // The open profile's, still open once added up: taken.
        XCTAssertTrue(WatchSync.isTaken(for: "a", openWhenLooked: "a", openNow: "a"))
        // A put-away profile's, added to its records: taken, whatever was opened meanwhile.
        XCTAssertTrue(WatchSync.isTaken(for: "b", openWhenLooked: "a", openNow: "a"))
        XCTAssertTrue(WatchSync.isTaken(for: "b", openWhenLooked: "a", openNow: "c"))
        // The open profile's, switched from while it was being added up: skipped, so it waits for
        // the next look, which adds it to that profile's put-away records (2026-12-24).
        XCTAssertFalse(WatchSync.isTaken(for: "a", openWhenLooked: "a", openNow: "b"))
        // One whose profile was opened while it was added up as put away: its records aren't put away
        // any more, so it wasn't added, and waits for the next look too.
        XCTAssertFalse(WatchSync.isTaken(for: "b", openWhenLooked: "a", openNow: "b"))
    }
}

/// An unseen copy's engine shares on this computer only (2026-12-24).
final class UnseenCopyTests: XCTestCase {
    func testTheOwnersCopyAddsNothing() {
        XCTAssertFalse(UnseenCopy.isOn([:]))
        XCTAssertEqual(UnseenCopy.engineEnvironment([:]), [:])
        XCTAssertEqual(UnseenCopy.engineEnvironment(["MUSICORG_SNAPSHOT": "", "MUSICORG_BENCH": ""]), [:])
        // A shell's loopback setting alone doesn't make it unseen: the engine reads that itself.
        XCTAssertEqual(UnseenCopy.engineEnvironment(["MUSICORG_SHARE_LOOPBACK": "5000"]), [:])
    }

    func testAnUnseenCopySharesOnThisComputerOnlyWhateverTheShellSaid() {
        let key = UnseenCopy.loopbackKey
        let standard = String(UnseenCopy.standardPort)
        XCTAssertEqual(UnseenCopy.engineEnvironment(["MUSICORG_SNAPSHOT": "/tmp/shots"]), [key: standard])
        XCTAssertEqual(UnseenCopy.engineEnvironment(["MUSICORG_BENCH": "wait/5"]), [key: standard])
        XCTAssertEqual(UnseenCopy.engineEnvironment(["MUSICORG_BENCH": "wait/5", key: "47850"]), [key: "47850"])
        for wrong in ["", "no", "0", "70000", "-3", "38521"] {  // 38521: the devices' port
            XCTAssertEqual(UnseenCopy.engineEnvironment(["MUSICORG_SNAPSHOT": "x", key: wrong]), [key: standard], wrong)
        }
    }

    /// The bench changes files only in a folder for temporary files, whatever `HOME` says.
    func testOnlyAFolderInANamedPlaceIsScratch() throws {
        let home = "/Users/someone"
        XCTAssertTrue(UnseenCopy.isScratch("/private/tmp/look/eng/Movies", realHome: home))
        XCTAssertTrue(UnseenCopy.isScratch("/tmp/look/eng/Movies", realHome: home))
        XCTAssertTrue(UnseenCopy.isScratch(NSTemporaryDirectory() + "look/Movies", realHome: home))
        // Outside the home isn't enough: another disk's library is a real one, and so is another account's.
        XCTAssertFalse(UnseenCopy.isScratch("/Volumes/Music Disk/Library", realHome: home))
        XCTAssertFalse(UnseenCopy.isScratch("/Users/someone2/Movies", realHome: home))
        XCTAssertFalse(UnseenCopy.isScratch("/Users/Shared/Movies", realHome: home))
        XCTAssertFalse(UnseenCopy.isScratch("/tmpfiles/Movies", realHome: home))
        // Nor is the place itself, a way out of it, a link in it to somewhere else, or a home there.
        XCTAssertFalse(UnseenCopy.isScratch("/private/tmp", realHome: home))
        XCTAssertFalse(UnseenCopy.isScratch("/private/tmp/../../Volumes/Disk/Movies", realHome: home))
        XCTAssertFalse(UnseenCopy.isScratch("/tmp/home/Movies", realHome: "/tmp/home"))
        let link = FileManager.default.temporaryDirectory.appendingPathComponent("link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/Users/Shared"))
        addTeardownBlock { try? FileManager.default.removeItem(at: link) }
        XCTAssertFalse(UnseenCopy.isScratch(link.path, realHome: home))
        XCTAssertFalse(UnseenCopy.isScratch(link.path + "/Movies/Not Made Yet", realHome: home))
        XCTAssertFalse(UnseenCopy.isScratch("/Users/someone", realHome: home))
        XCTAssertFalse(UnseenCopy.isScratch("/Users/someone/Movies", realHome: home))
        XCTAssertFalse(UnseenCopy.isScratch("/Users/SomeOne/Desktop/Music", realHome: home))  // a disk that ignores case
        XCTAssertFalse(UnseenCopy.isScratch("/Users/someone/../someone/Movies", realHome: home))
        XCTAssertFalse(UnseenCopy.isScratch(nil, realHome: home))
        XCTAssertFalse(UnseenCopy.isScratch("", realHome: home))
        XCTAssertFalse(UnseenCopy.isScratch("/private/tmp/x", realHome: ""))
        XCTAssertFalse(UnseenCopy.realHome.isEmpty)
    }

    /// 2026-12-26: a list of a thousand songs takes days, and all of it came to the app every second.
    func testOnlyWhatChangedOfTheDownloadsIsTold() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func answer(_ json: String) throws -> DownloadsSince {
            try decoder.decode(DownloadsSince.self, from: Data(json.utf8))
        }
        let last = [
            PendingDownload(jobId: 2, state: "queued", title: "Second"),
            PendingDownload(
                jobId: 1, state: "running", videoId: "v", title: "First", artists: ["Band"], video: true,
                height: 720, fps: 30, thumbnail: "t", progress: 0.1, kept: true),
        ]
        let same = try answer(#"{"downloads": null, "mark": "m", "under_way": [{"job_id": 1, "progress": 0.5}]}"#)
        XCTAssertEqual(same.mark, "m")
        let now = same.now(last)
        XCTAssertEqual(now[0], last[0])
        XCTAssertEqual(
            now[1],
            PendingDownload(
                jobId: 1, state: "running", videoId: "v", title: "First", artists: ["Band"], video: true,
                height: 720, fps: 30, thumbnail: "t", progress: 0.5, kept: true))
        XCTAssertEqual(try answer(#"{"downloads": null, "mark": "m", "under_way": []}"#).now(last), last)
        XCTAssertEqual(try answer(#"{"downloads": [], "mark": "n", "under_way": []}"#).now(last), [])
        // An engine from before it: the whole list, and no mark.
        let old = try answer(#"{"downloads": []}"#)
        XCTAssertNil(old.mark)
        XCTAssertEqual(old.now(last), [])

        XCTAssertEqual(DownloadsSince.askAgainS(last, heldUp: false), 1)
        XCTAssertEqual(DownloadsSince.askAgainS(last, heldUp: true), 1)  // one is on its way
        XCTAssertEqual(DownloadsSince.askAgainS([last[0]], heldUp: true), 5)
    }
}
