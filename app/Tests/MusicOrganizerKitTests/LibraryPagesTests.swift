import XCTest

@testable import MusicOrganizerKit

/// The Artists page's two sides agreeing, the library folder's warnings, and a lyrics run taken
/// back (2026-12-23).
final class LibraryPagesTests: XCTestCase {
    private func song(
        _ title: String, by artist: String, on album: String, of albumArtist: String? = nil, video: Bool? = nil
    ) -> Track {
        Track(
            path: "Music/\(albumArtist ?? artist)/\(album)/\(title).m4a", title: title, artist: artist,
            albumArtist: albumArtist ?? artist, album: album, trackId: "id-\(title)", video: video)
    }

    // MARK: the names in a credit

    func testACreditsNamesAreTakenApart() {
        let here: Set<String> = ["artista", "a", "d"]
        func names(_ line: String) -> [String] { ArtistNames.credited(line) { here.contains($0) } }
        XCTAssertEqual(names("Artist A, Artist B"), ["Artist A", "Artist B"])
        XCTAssertEqual(names("A feat. B"), ["A", "B"])
        XCTAssertEqual(names("B (feat. A)"), ["B", "A"])
        XCTAssertEqual(names("B [ft. A & C]"), ["B", "A", "C"])
        XCTAssertEqual(names("A, B & C Featuring D"), ["A", "B", "C", "D"])
        XCTAssertEqual(names(" Solo "), ["Solo"])
        XCTAssertEqual(names(""), [])
        // Not a cut: a word that only starts so, and a name with "&" and no spaces.
        XCTAssertEqual(names("Daft Punk"), ["Daft Punk"])
        XCTAssertEqual(names("R&B Kid"), ["R&B Kid"])
        XCTAssertEqual(names("Name (Band)"), ["Name (Band)"])
    }

    func testAnArtistAsItStandsIsOneNameWhateverIsInIt() {
        let whole: Set<String> = [ArtistNames.key("Earth, Wind & Fire"), ArtistNames.key("Simon & Garfunkel")]
        func names(_ line: String) -> [String] { ArtistNames.credited(line) { whole.contains($0) } }
        XCTAssertEqual(names("Earth, Wind & Fire"), ["Earth, Wind & Fire"])
        XCTAssertEqual(
            names("Guest, Earth, Wind & Fire feat. Simon & Garfunkel"),
            ["Guest", "Earth, Wind & Fire", "Simon & Garfunkel"])
    }

    func testACreditThatCouldBeOneNameOrSeveralIsBoth() {
        // Nobody of these has an album here, so nothing says which it is.
        XCTAssertEqual(
            ArtistNames.credited("Tyler, The Creator feat. B"),
            ["Tyler, The Creator", "Tyler", "The Creator", "B"])
        let library = Library(tracks: [
            song("Guests", by: "Simon & Garfunkel", on: "Collection", of: "Various Artists")
        ])
        XCTAssertEqual(library.songs(of: "Simon & Garfunkel").words, "You have 1 of their songs")
        XCTAssertEqual(library.names(on: library.tracks[0]).first, "Simon & Garfunkel")
    }

    // MARK: an artist's songs

    private lazy var library = Library(tracks: [
        song("Own", by: "Ann", on: "First"),
        song("Shared", by: "Ann feat. Bo", on: "First", of: "Ann"),
        song("Together", by: "Cy, Ann", on: "Second", of: "Cy"),
        song("Annex", by: "Annex", on: "Third"),
        song("Film", by: "Cy & Ann", on: "Second", of: "Cy", video: true),
    ])

    func testSongsThatCreditAnArtistComeAfterTheirOwn() {
        let ann = library.songs(of: "ANN")
        XCTAssertEqual(ann.artist?.name, "Ann")
        XCTAssertEqual(ann.alsoOn.map(\.title), ["Together"])  // not Annex's, nor the video, nor her own twice
        XCTAssertEqual(Set(ann.tracks.prefix(2).map(\.title)), ["Own", "Shared"])
        XCTAssertEqual(ann.tracks.last?.title, "Together")
        XCTAssertEqual(ann.words, "You have 3 of their songs")
    }

    func testAnArtistWhoOnlyFeaturesHasThoseSongs() {
        let bo = library.songs(of: "Bo")
        XCTAssertNil(bo.artist)
        XCTAssertEqual(bo.tracks.map(\.title), ["Shared"])
        XCTAssertEqual(bo.words, "You have 1 of their songs")
        let stats = ArtistStats(
            of: bo, plays: ["id-Shared": PlayCount(count: 3)], listened: [:], favourites: ["id-Shared", "id-Own"])
        XCTAssertEqual([stats.songs, stats.albums, stats.plays, stats.favourites], [1, 0, 3, 1])
        XCTAssertEqual(stats.have, "1 song")
    }

    func testTwoWhoMadeAnAlbumTogetherAreEachOnItWhenOneIsAnArtistHere() throws {
        let library = Library(tracks: [
            song("Alone", by: "Ann", on: "First"),
            song("Duet", by: "Ann & Bo", on: "Both"),
            song("Reasons", by: "Earth, Wind & Fire", on: "Spirit"),
        ])
        XCTAssertEqual(library.songs(of: "Ann").tracks.map(\.title), ["Alone", "Duet"])
        XCTAssertEqual(library.songs(of: "Bo").tracks.map(\.title), ["Duet"])
        XCTAssertEqual(library.songs(of: "Ann & Bo").tracks.map(\.title), ["Duet"])
        XCTAssertNil(library.songs(of: "Fire").words)  // a band's name isn't three people
        let band = try XCTUnwrap(library.tracks.first { $0.title == "Reasons" })
        XCTAssertEqual(library.names(on: band), ["Earth, Wind & Fire"])
        let duet = try XCTUnwrap(library.tracks.first { $0.title == "Duet" })
        XCTAssertEqual(library.names(on: duet), ["Ann & Bo", "Ann", "Bo"])
    }

    func testNobodysNameHasNoSongs() {
        XCTAssertNil(library.songs(of: "Dee").words)
        XCTAssertNil(library.songs(of: "").words)
        XCTAssertEqual(library.songs(of: "An").tracks.count, 0)
    }

    func testArtistInfoIsOfferedForEachNameOnASong() throws {
        let together = try XCTUnwrap(library.tracks.first { $0.title == "Together" })
        XCTAssertEqual(library.names(on: together), ["Cy", "Ann"])
    }

    // MARK: what could lose the library's files

    func testTheWarningsAreInTheAppsWordsAndAnOlderEngineHasNone() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let told = try decoder.decode(LibraryStatus.self, from: Data(
            #"{"items_by_state": {}, "tracks": 2, "warnings": ["Only 2 GB is free. YouTube songs need room."]}"#.utf8))
        XCTAssertEqual(told.saysOfTheFolder, ["Only 2 GB is free. The service songs need room."])
        let old = try decoder.decode(
            LibraryStatus.self, from: Data(#"{"items_by_state": {}, "tracks": 2}"#.utf8))
        XCTAssertEqual(old.saysOfTheFolder, [])
        // What's to be typed for the engine isn't the app's to say.
        let typed = try decoder.decode(LibraryStatus.self, from: Data(
            #"{"items_by_state": {}, "tracks": 2, "warnings": ["Run `musicorg index rebuild`."]}"#.utf8))
        XCTAssertEqual(typed.saysOfTheFolder, [])
    }

    // MARK: a song's own lyrics

    func testEditDetailsHasTheLyricsTheFilesHaveNotATimingWorkedOutByEar() throws {
        func saved(_ json: String) throws -> String {
            try JSONDecoder().decode(TrackLyrics.self, from: Data(json.utf8)).saved
        }
        XCTAssertEqual(try saved(#"{"synced": "[00:01.00]One", "plain": "One"}"#), "[00:01.00]One")
        XCTAssertEqual(try saved(#"{"synced": "[00:01.00]One", "plain": "One", "how": "heard"}"#), "One")
        XCTAssertEqual(try saved(#"{"synced": null, "plain": null}"#), "")
    }

    func testASongWithNoWordsInItsFileIsAskedAboutToo() {
        XCTAssertTrue(Track(path: "a.m4a", title: "A", lyrics: .none).mayHaveLyrics)
        XCTAssertTrue(Track(path: "a.m4a", title: "A", lyrics: .synced).mayHaveLyrics)
        XCTAssertFalse(Track(path: "a.mp4", title: "A", lyrics: .none, video: true).mayHaveLyrics)
        XCTAssertTrue(Track(path: "a.mp4", title: "A", lyrics: .none, sourceId: "v1", video: true).mayHaveLyrics)
    }

    // MARK: Find Missing Lyrics, taken back

    func testUndoIsOfferedOnlyWhenSomethingWasSaved() {
        let some = LyricsRun(
            jobs: [.init(state: "done", message: "synced from LRCLIB"), .init(state: "done", message: "not_found")],
            batch: "b_1")
        XCTAssertEqual(some.batch, "b_1")
        XCTAssertTrue(some.words.hasPrefix("Looked at 2 songs: 1 got timed lyrics"))
        XCTAssertNil(LyricsRun(jobs: [.init(state: "done", message: "not_found")], batch: "b_2").batch)
    }

    /// 2026-12-28: a song nobody could be asked about was one of those with "none to be found".
    func testASongThatCouldntBeLookedUpIsSaidApart() {
        func words(_ messages: [String]) -> String {
            LyricsRun(jobs: messages.map { .init(state: "done", message: $0) }, batch: "b").words
        }
        XCTAssertEqual(
            words(["synced from LRCLIB", "plain from LRCLIB", "not_found", "not_found"]),
            "Looked at 4 songs: 1 got timed lyrics, 1 has its words but no timing, and 2 have none to be found.")
        XCTAssertEqual(
            words(["unasked: not everybody who may have them answered"]),
            "Looked at 1 song: 0 got timed lyrics, 0 have their words but no timing, and 0 have none to be "
                + "found. 1 couldn't be looked up just now: Find Missing Lyrics tries it again.")
        XCTAssertTrue(
            words(["not_found", "left as they are: it has timed lyrics now"]).hasSuffix(
                "1 had been given lyrics since, and was left as it is."))
    }

    func testARunWithNothingToLookForSaysWhy() {
        XCTAssertTrue(LyricsRun.nothing(["on_its_way": 3, "timed": 9], covers: false).contains("earlier run"))
        XCTAssertEqual(LyricsRun.nothing(["has_cover": 3], covers: true), LyricsRun.noCovers)
        XCTAssertTrue(LyricsRun.nothing(["owner_lyrics": 1], covers: false).hasPrefix("Every song has timed"))
    }

    /// 2026-12-28: a run still going when the app was closed was forgotten, and asked for twice.
    func testARunStillInTheQueueIsKnown() {
        let going = QueueTally(batchId: "b_1", total: 10, states: ["done": 6, "failed": 1, "queued": 2, "running": 1])
        XCTAssertTrue(going.isUnderWay)
        XCTAssertEqual(going.over, 7)
        XCTAssertFalse(QueueTally(batchId: "b_1", total: 10, states: ["done": 10]).isUnderWay)
        XCTAssertFalse(QueueTally(batchId: nil, total: 0, states: [:]).isUnderWay)
    }

    func testARunThatStoppedPartWayCanStillBeUndone() {
        let begun = LyricsRun(stopped: "The engine stopped.", batch: "b_1")
        XCTAssertEqual(begun.batch, "b_1")
        XCTAssertTrue(begun.words.hasPrefix("The engine stopped.\n\nUndo takes back"))
        XCTAssertEqual(LyricsRun(stopped: "No.", batch: nil), LyricsRun(words: "No."))
    }

    func testHowAnUndoWentIsSaid() {
        let run = LyricsRun(words: "Looked at 2 songs", batch: "b_1")
        func ended(_ steps: [(String, String)]) -> LyricsRun {
            run.undone(
                UndoEnd(["ok": true, "summary": ["operations": steps.map { ["status": $0.0, "path": $0.1] }]]))
        }
        XCTAssertEqual(
            ended([("done", "a.lrc"), ("done", "b.lrc")]).words,
            "Undone: your songs' lyrics are as they were before it.")
        XCTAssertNil(ended([("done", "a.lrc")]).batch)  // it can't be undone twice
        // A song's tags and its lyrics file are one song.
        XCTAssertEqual(
            ended([("done", "a.lrc"), ("skipped", "b.lrc"), ("skipped", "b.m4a")]).words,
            "Undone, but for one song changed or deleted since: it was left as it is.")
        XCTAssertEqual(
            ended([("skipped", "a.lrc"), ("skipped", "b.lrc")]).words,
            "Undone, but for 2 songs changed or deleted since: they were left as they are.")
        // What an earlier try took back, and a working file's place, aren't songs changed since (2026-12-29).
        let again = UndoEnd([
            "ok": true,
            "summary": ["operations": [
                ["status": "done", "path": "a.lrc"],
                ["status": "skipped", "path": "b.lrc", "note": "Already undone (batch b_7)."],
                ["status": "skipped", "path": "_Staging/b_1/c.m4a", "note": "Not there any more."],
            ]],
        ])
        XCTAssertEqual(again, .done)
        let half = UndoEnd([
            "ok": false,
            "error": "The undo stopped at Music/a.m4a: The disk is full. 3 operations were undone (as batch b_7). "
                + "Once that's sorted out, run `musicorg undo b_1` again: it carries on where it stopped.",
        ])
        XCTAssertEqual(
            half,
            .failed(
                "The undo stopped at Music/a.m4a: The disk is full. 3 changes were undone. Once that's sorted out, "
                    + "undo it again: it carries on where it stopped."))
        let failed = run.undone(UndoEnd(["ok": false, "error": "The disk is full."]))
        XCTAssertEqual(failed.words, "It couldn't be undone: The disk is full.")
        XCTAssertEqual(failed.batch, "b_1")  // so it can be tried again
        // The engine's words for this are about batches and commands, which aren't the app's.
        let moved = run.undone(UndoEnd([
            "ok": false,
            "error": "Batch b_1 can't be undone yet. One of its files was renamed or moved by a later "
                + "batch: Music/A/One/1.m4a. Undo batch b_2 first (`musicorg undo b_2`), then this one.",
        ]))
        XCTAssertEqual(
            moved.words,
            "It can't be undone: some of its songs have been renamed or moved since. Nothing was changed.")
        XCTAssertNil(moved.batch)
    }

    /// The next song read before it starts (2026-12-25): a song whole, of a saved video only the
    /// parts asked for first, and a file that isn't there is nothing to read.
    func testTheNextSongIsReadBeforeItStarts() throws {
        XCTAssertEqual(ReadAhead.parts(ofSize: 4_000_000), [0..<4_000_000])
        XCTAssertEqual(
            ReadAhead.parts(ofSize: 300_000_000), [0..<8_000_000, 298_000_000..<300_000_000])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
        XCTAssertEqual(ReadAhead.read(file), 0)
        try Data(count: 2_500_000).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(ReadAhead.read(file), 2_500_000)
        XCTAssertEqual(try Data(contentsOf: file).count, 2_500_000)
    }

    /// The room songs set aside take (2026-12-25): more bytes than a small number holds, and
    /// nothing said with none.
    func testTheRoomSongsSetAsideTakeIsSaid() throws {
        func said(_ answer: String) throws -> String? {
            try JSONDecoder().decode(SetAside.self, from: Data(answer.utf8)).words
        }
        XCTAssertEqual(try said(#"{"files": 1204, "bytes": 5200000000}"#), "5.2 GB, \(1204.formatted()) files")
        XCTAssertEqual(try said(#"{"files": 1, "bytes": 4000000}"#), "4 MB, 1 file")
        XCTAssertNil(try said(#"{"files": 0, "bytes": 0}"#))
    }

    /// Edit → Undo after Edit Details (2026-12-25): said only when the song isn't as it was, and
    /// offered again only when trying again can help.
    func testAnEditTakenBackSaysOnlyWhatWentWrong() {
        XCTAssertNil(UndoEnd.done.saidOfAnEdit)
        XCTAssertFalse(UndoEnd.done.mayBeTriedAgain)
        for end in [UndoEnd.butFor(1), .movedSince] {
            XCTAssertNotNil(end.saidOfAnEdit)
            XCTAssertFalse(end.mayBeTriedAgain)
        }
        let failed = UndoEnd(["ok": false, "error": "The disk is full."])
        XCTAssertEqual(failed.saidOfAnEdit, "That edit couldn't be undone: The disk is full.")
        XCTAssertTrue(failed.mayBeTriedAgain)
    }

    /// Find Missing Covers (2026-12-25): the engine's words for a cover it saved, and for none.
    func testHowARunForCoversWentIsSaid() {
        let got = JobsAnswer.Job(state: "done", message: "cover 1200×1200")
        let none = JobsAnswer.Job(state: "done", message: "none: no cover could be fetched")
        let gone = JobsAnswer.Job(state: "needs_review", message: "The file has moved or changed since the plan.")
        let some = LyricsRun(covers: [got, got, none, gone], batch: "b_1")
        XCTAssertEqual(some.words, "Looked for 4 covers: 2 songs have theirs now, and 2 couldn't be had.")
        XCTAssertEqual(some.batch, "b_1")
        XCTAssertEqual(LyricsRun(covers: [got], batch: "b_1").words, "Looked for 1 cover: 1 song has its now.")
        XCTAssertNil(LyricsRun(covers: [none], batch: "b_1").batch)  // nothing to undo
        // Taken back, it's covers that are said to be as they were; the album's picture isn't a song.
        let steps = [["status": "skipped", "path": "Music/A/One/cover.jpg"], ["status": "done", "path": "a.m4a"]]
        XCTAssertEqual(
            some.undone(UndoEnd(["ok": true, "summary": ["operations": steps]])).words,
            "Undone: your songs' covers are as they were before it.")
        XCTAssertTrue(some.undone(.failed("No.")).covers)
    }
}
