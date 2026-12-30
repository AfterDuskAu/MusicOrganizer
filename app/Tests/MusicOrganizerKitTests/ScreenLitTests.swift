import XCTest

@testable import MusicOrganizerKit

final class ScreenLitTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAFilmHoldsTheScreenAsLongAsItPlays() {
        XCTAssertTrue(ScreenLit.isHeld(moves: true, waitingSince: nil, now: now))
        // Paused, at its end or unable to play.
        XCTAssertFalse(ScreenLit.isHeld(moves: false, waitingSince: nil, now: now))
        XCTAssertFalse(ScreenLit.isHeld(moves: false, waitingSince: now, now: now))
    }

    func testOneThatWaitsForMoreOfItselfHoldsItFiveMinutes() {
        let since = now.addingTimeInterval(-299)
        XCTAssertTrue(ScreenLit.isHeld(moves: true, waitingSince: since, now: now))
        XCTAssertFalse(ScreenLit.isHeld(moves: true, waitingSince: since, now: now.addingTimeInterval(1)))
        // It plays on.
        XCTAssertTrue(ScreenLit.isHeld(moves: true, waitingSince: nil, now: now.addingTimeInterval(2)))
    }
}
