import XCTest

@testable import MusicOrganizerKit

/// The media keys and the menu bar's Now Playing, for a song or a film (2026-12-23).
final class NowPlayingTests: XCTestCase {
    func testAPressOnlyStartsOrStopsWhenItWouldChangeSomething() {
        XCTAssertTrue(MediaPress.toggle.startsOrStops(playing: true))
        XCTAssertTrue(MediaPress.toggle.startsOrStops(playing: false))
        XCTAssertTrue(MediaPress.play.startsOrStops(playing: false))
        XCTAssertFalse(MediaPress.play.startsOrStops(playing: true))
        XCTAssertTrue(MediaPress.pause.startsOrStops(playing: true))
        XCTAssertFalse(MediaPress.pause.startsOrStops(playing: false))
        for press in [MediaPress.next, .previous, .place(30)] {
            XCTAssertFalse(press.startsOrStops(playing: true))
        }
    }

    func testAFilmPlayingOnIsToldOnce() {
        let told = NowPlaying(id: "film", title: "A Film", length: 5400, place: 100, playing: true)
        func later(_ place: Double, _ change: (inout NowPlaying) -> Void = { _ in }) -> NowPlaying {
            var now = told
            now.place = place
            change(&now)
            return now
        }
        XCTAssertFalse(told.isOutOfDate(by: later(160), after: 60))
        XCTAssertFalse(told.isOutOfDate(by: later(159), after: 60))  // it waited a moment
        XCTAssertTrue(told.isOutOfDate(by: later(150), after: 60))  // it waited ten seconds
        XCTAssertTrue(told.isOutOfDate(by: later(900), after: 60))  // a jump
        XCTAssertTrue(told.isOutOfDate(by: later(160) { $0.playing = false }, after: 60))
        XCTAssertTrue(told.isOutOfDate(by: later(160) { $0.title = "Another" }, after: 60))
        XCTAssertTrue(told.isOutOfDate(by: later(160) { $0.length = 6000 }, after: 60))
        XCTAssertFalse(told.isOutOfDate(by: later(160) { $0.length = 5400.4 }, after: 60))
        // At another speed the place goes on by that much.
        var fast = told
        fast.speed = 1.5
        XCTAssertFalse(fast.isOutOfDate(by: later(190) { $0.speed = 1.5 }, after: 60))
        XCTAssertTrue(fast.isOutOfDate(by: later(160) { $0.speed = 1.5 }, after: 60))
        XCTAssertTrue(told.isOutOfDate(by: later(160) { $0.speed = 1.5 }, after: 60))
    }

    func testAPausedFilmStaysWhereItIs() {
        let told = NowPlaying(id: "film", title: "A Film", length: 5400, place: 100, playing: false)
        XCTAssertFalse(told.isOutOfDate(by: told, after: 3600))
        var moved = told
        moved.place = 110
        XCTAssertTrue(told.isOutOfDate(by: moved, after: 1))
    }
}
