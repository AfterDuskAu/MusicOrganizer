import XCTest

@testable import MusicOrganizerKit

/// Sync by Tapping at a song's end (2026-12-28).
final class TapTimesTests: XCTestCase {
    private func tapped(_ places: Double...) -> TapTimes {
        var times = TapTimes()
        for place in places { times.tap(at: place) }
        return times
    }

    func testATapIsALittleBeforeItWasHeard() {
        XCTAssertEqual(tapped(0.1, 10).times, [0, 9.85])
        // Never before the line it follows, however quick the two.
        XCTAssertEqual(tapped(10, 10.05).times, [9.85, 9.9])
        XCTAssertEqual(tapped(10, 9.9).times, [9.85, 9.85])
    }

    func testBackFromTheEndKeepsTheLinesBefore() {
        var times = tapped(10, 100, 178)
        // It ended at 180 and stands at its start.
        XCTAssertTrue(times.isPastEnd(at: 0))
        times.tap(at: 0)
        XCTAssertEqual(times.count, 3)  // not a line at 0:00
        XCTAssertEqual(times.move(by: -5, from: 0, length: 180), 175)
        XCTAssertEqual(times.count, 2)
        XCTAssertFalse(times.isPastEnd(at: 175))
        times.tap(at: 177)
        XCTAssertEqual(times.times.last, 176.85)
    }

    func testBackAndOnWhileItPlays() {
        var times = tapped(10, 20, 30)
        XCTAssertEqual(times.move(by: 5, from: 31, length: 180), 36)
        XCTAssertEqual(times.count, 3)
        XCTAssertEqual(times.move(by: -5, from: 32, length: 180), 27)
        XCTAssertEqual(times.count, 2)
        // It came down a little before where it was asked to: still from where it is.
        XCTAssertEqual(times.move(by: -5, from: 19.5, length: 180), 14.5)
        XCTAssertEqual(times.times, [9.85])
        XCTAssertEqual(times.move(by: -5, from: 14, length: 180), 9)
        XCTAssertEqual(times.count, 0)
        times.backOne()  // nothing to take back
        XCTAssertEqual(times.move(by: -5, from: 3, length: 180), 0)
        XCTAssertEqual(times.count, 0)
    }
}
