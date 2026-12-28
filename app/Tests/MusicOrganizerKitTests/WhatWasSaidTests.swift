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

    func testWhatsTypedAfterFindTheseStaysInTheBox() {
        XCTAssertEqual(PastedList.typedSince("Fargo\nHeat\nAlien\n", was: "Fargo\nHeat"), "Alien")
        XCTAssertEqual(PastedList.typedSince("Fargo 1996\nHeat", was: "Fargo\nHeat\n"), "Fargo 1996")
        XCTAssertEqual(PastedList.typedSince(" Heat \n\n", was: "Fargo\nHeat"), "")
        // Added once, with "Heat" left over: the box is "Heat" and "Alien", and only "Heat" was looked for.
        XCTAssertEqual(PastedList.typedSince("Heat\nAlien", was: "Heat"), "Alien")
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
}
