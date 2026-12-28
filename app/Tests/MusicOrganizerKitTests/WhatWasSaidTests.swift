import XCTest

@testable import MusicOrganizerKit

/// Clicks that ended with nothing said, or something that wasn't so (2026-12-28).
final class WhatWasSaidTests: XCTestCase {
    private func song(_ title: String, id: String?, source: String? = nil, video: Bool = false) -> Track {
        Track(path: "Music/\(title).m4a", title: title, trackId: id, sourceId: source, video: video)
    }

    func testTheLibrarysSearchIsOnlyOverPagesOfItsSongs() {
        for page in SidebarChoice.all where page != "artists" {
            XCTAssertEqual(PageSearch(page: page), .library, page)
        }
        XCTAssertEqual(PageSearch(page: "downloads"), .library)
        XCTAssertEqual(PageSearch(page: "playlist:abc"), .library)
        for page in ["artists", "youtube", "videoFinder", "movieFinder", "watchlist"] {
            XCTAssertEqual(PageSearch(page: page), .own, page)
        }
        for page in ["home", "calendar", "settings", "movies", "channels", "import", "url", "youtubeQueue"] {
            XCTAssertEqual(PageSearch(page: page), .none, page)
        }
        XCTAssertEqual(PageSearch.library.help(searching: true), "Close search")
        XCTAssertEqual(PageSearch.none.help(searching: true), "Search your library (⌘F)")
    }

    func testSongsPutInByHandAreSaidWhenLeftOut() {
        let (mine, other) = (song("Mine", id: "a"), song("By Hand", id: nil))
        XCTAssertNil(PutInByHand.leftOut(of: [mine]))
        XCTAssertNil(PutInByHand.leftOut(of: []))
        XCTAssertEqual(
            PutInByHand.leftOut(of: [other]),
            "“By Hand” was put in the library's folder by hand, so it can't have a heart or go in a playlist.")
        XCTAssertTrue(PutInByHand.leftOut(of: [mine, other])!.hasPrefix("“By Hand” was left out: "))
        XCTAssertTrue(PutInByHand.leftOut(of: [mine, other, other])!.hasPrefix("2 of these 3 songs were left out: "))
        XCTAssertTrue(PutInByHand.leftOut(of: [other, other])!.hasPrefix("These songs were put in "))
        // And under the question about songs that are in the playlist already, with others to add or none.
        XCTAssertEqual(
            Playlist.alreadyAbout(already: 1, new: 0, leftOut: "One was left out."),
            "Add Again puts it in a second time. One was left out.")
        XCTAssertEqual(
            Playlist.alreadyAbout(already: 2, new: 1, leftOut: nil),
            "Skip adds only the 1 song that isn't there yet. Add Again puts every one in, the ones already there a second time.")
    }

    func testAFileWhoseSizeIsntSaidIsAskedForToItsEnd() {
        // Until 2026-12-28 the first piece was taken for the whole film.
        func next(_ at: Int, _ came: Int, of whole: Int?, alone: Bool = true) -> ClosedRange<Int>? {
            FilePieces.next(at: at, came: came, piece: 8, whole: whole, alone: alone)
        }
        XCTAssertEqual(next(8, 8, of: nil), 8...15)
        XCTAssertEqual(next(8, 8, of: 11), 8...10)
        // A site that sends less at a time than it's asked for.
        XCTAssertEqual(next(4, 4, of: 11), 4...10)
        XCTAssertEqual(next(4, 4, of: nil), 4...11)
        XCTAssertNil(next(11, 3, of: 11))
        // One of a stream's many small parts isn't asked about twice.
        XCTAssertNil(next(3, 3, of: nil, alone: false))
        XCTAssertEqual(next(8, 8, of: nil, alone: false), 8...15)

        func isTheEnd(_ at: Int, _ came: Int, first: Int, of whole: Int? = nil) -> Bool {
            FilePieces.isTheEnd(at: at, came: came, first: first, piece: 8, whole: whole)
        }
        // Refused after the only piece, a short one, or after one shorter than the rest: that was the end.
        XCTAssertTrue(isTheEnd(3, 3, first: 3))
        XCTAssertTrue(isTheEnd(11, 3, first: 8))
        // After one like those before it, or with some known to be still to come, it's a fault.
        XCTAssertFalse(isTheEnd(8, 8, first: 8))
        XCTAssertFalse(isTheEnd(8, 4, first: 4))
        XCTAssertFalse(isTheEnd(3, 3, first: 3, of: 20))
    }

    func testASongAndItsVideoByTheSameIdAreToldApart() {
        let library = Library(tracks: [
            song("Song", id: "a", source: "v1"), song("Its Video", id: "b", source: "v2", video: true),
        ])
        XCTAssertEqual(library.videoIDs, ["v1", "v2"])
        XCTAssertEqual(library.songIDs, ["v1"])
        XCTAssertEqual(library.savedVideoIDs, ["v2"])
    }

    /// The box after these of its titles are added.
    private func box(_ now: String, adding: [String], of asked: String? = nil) -> String {
        PastedList.box(now, without: PastedList.lines(asked ?? now).filter { adding.contains($0.name) }).text
    }

    func testWhatsTypedAfterFindTheseStaysInTheBox() {
        XCTAssertEqual(box("Fargo\nHeat\nAlien\n", adding: ["Fargo", "Heat"], of: "Fargo\nHeat"), "Alien")
        XCTAssertEqual(box("Fargo (1996)\nHeat", adding: ["Fargo", "Heat"], of: "Fargo\nHeat\n"), "Fargo (1996)")
        XCTAssertEqual(box(" Heat \n\n", adding: ["Fargo", "Heat"], of: "Fargo\nHeat"), "")
        // One taken out by hand meanwhile doesn't come back, and isn't counted as left there.
        let made = PastedList.box("Heat", without: [])
        XCTAssertEqual(made.text, "Heat")
        XCTAssertEqual(made.keys, Set(PastedList.lines("Heat").map(\.key)))
    }

    func testTheLinesLeftInTheBoxKeepTheirHeading() {
        let pasted = "Movies:\nHeat\nAlien\n\nTV Shows:\nFargo\nThe Wire\nOther:\nDune"
        XCTAssertEqual(
            box(pasted, adding: ["Heat", "Alien", "The Wire"]), "TV Shows:\nFargo\nOther:\nDune")
        XCTAssertEqual(
            PastedList.lines(box(pasted, adding: ["Heat", "Alien", "The Wire"])).map(\.kind), ["series", nil])
        XCTAssertEqual(box(pasted, adding: ["Heat", "Alien", "Fargo", "The Wire", "Dune"]), "")
        // Typed since, under a heading that's there already: it keeps that one, not the last left.
        XCTAssertEqual(
            box("Movies:\nHeat\nUp\nTV Shows:\nFargo", adding: ["Heat"], of: "Movies:\nHeat\nTV Shows:\nFargo"),
            "Movies:\nUp\nTV Shows:\nFargo")
        // Pasted twice, or season by season, is one title: all its lines go with it.
        XCTAssertEqual(box("Fargo S1\nFargo S2\nHeat\nheat", adding: ["Fargo", "Heat"]), "")
    }

    func testTheCalendarSaysWhenNobodyCouldBeAsked() {
        XCTAssertNil(CalendarEntry.unread(series: false, videos: false))
        XCTAssertEqual(
            CalendarEntry.unread(series: true, videos: false),
            "Your series couldn't be looked at just now, so days may be missing. ⌘R looks again.")
        XCTAssertTrue(CalendarEntry.unread(series: true, videos: true)!.hasPrefix("Your series and channels "))
    }

    func testWhatQuittingWouldStopIsSaid() {
        XCTAssertEqual(
            EngineWork.export.stopped(by: "Quitting"),
            "This profile's export isn't finished. Quitting stops it part way.")
        // The film is on the screen, and lyrics and covers go on when the app is opened again.
        XCTAssertEqual(Set(EngineWork.allCases.filter { $0.stopped(by: "Quitting") == nil }), [.film, .lyrics, .covers])
    }

    func testAFilmStoppedTooLateIsKept() throws {
        func read(_ text: String) throws -> KeepStopped {
            try JSONDecoder().decode(KeepStopped.self, from: Data(text.utf8))
        }
        XCTAssertEqual(try read(#"{"finishing": true}"#).finishing, true)
        XCTAssertNil(try read("{}").finishing)  // an engine from before it said
    }

    // MARK: a deletion, a download that's here, and an engine that stopped (2026-12-28)

    func testHowManyCouldntBeDeletedIsSaid() {
        XCTAssertEqual(JobsAnswer.notDeleted(1, of: 1, why: "It's open."), "It's open.")
        XCTAssertEqual(
            JobsAnswer.notDeleted(1, of: 20, why: "It's open."),
            "1 of the 20 songs couldn't be deleted, and it's still in your library. It's open.")
        XCTAssertEqual(
            JobsAnswer.notDeleted(3, of: 20, why: "No."),
            "3 of the 20 songs couldn't be deleted, and they're still in your library. No.")
        XCTAssertEqual(
            JobsAnswer.notDeleted(4, of: 4, why: "No."),
            "None of the 4 songs could be deleted, and they're still in your library. No.")
        XCTAssertEqual(JobsAnswer.Job(state: "failed", reason: "file_operation_error").why, "file operation error")
    }

    func testAnEngineThatStoppedHalfWayFinishesItLater() {
        let stopped = RPCError.whileWaiting(RPCError(code: RPCError.closed, message: "The engine stopped."))
        XCTAssertEqual((stopped as? RPCError)?.code, RPCError.leftForLater)
        XCTAssertTrue(stopped.localizedDescription.contains("done by itself"))
        let other = RPCError(code: RPCError.busy, message: "Busy.")
        XCTAssertEqual(RPCError.whileWaiting(other) as? RPCError, other)
    }

    func testAVideoThatsHereAlready() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let plan = try decoder.decode(
            PlanAnswer.self,
            from: Data(#"{"plan_id":"p","summary":{"operations":0,"skipped":{"already_downloaded":1}}}"#.utf8))
        XCTAssertEqual(plan.summary.nothingToDo, "It's downloaded already: it's under Videos → Channel.")
    }

    // MARK: what a child's profile left out (2026-12-28)

    func testWhatWasLeftOutIsCarried() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func read<Answer: Decodable>(_ kind: Answer.Type, _ words: String) throws -> Answer {
            try decoder.decode(kind, from: Data(words.utf8))
        }
        let note = #""kids_note":"No clean version was found for: Loud (Band).""#
        XCTAssertNotNil(try read(ArtistInfo.self, "{\"found\":true,\"name\":\"Band\",\"songs\":[],\(note)}").kidsNote)
        XCTAssertNotNil(try read(ArtistSongsAnswer.self, "{\"songs\":[],\"more\":false,\(note)}").kidsNote)
        XCTAssertNotNil(
            try read(ArtistAlbum.self, "{\"browse_id\":\"b\",\"title\":\"T\",\"artists\":[],\"songs\":[],\(note)}")
                .kidsNote)
        XCTAssertNotNil(
            try read(ImportedPlaylist.self, "{\"source\":\"youtube\",\"name\":\"P\",\"tracks\":[],\(note)}").kidsNote)
        XCTAssertEqual(try read(SearchAnswer.self, #"{"results":[],"more":true}"#).more, true)
        XCTAssertNil(try read(SearchAnswer.self, #"{"results":[]}"#).more)
    }
}
