import XCTest

@testable import MusicOrganizerKit

/// A song that can't be played doesn't end the music (2026-12-23).
final class PassingOverTests: XCTestCase {
    func testASongThatWasClickedStopsWithItsMessage() {
        var passing = PassingOver()
        XCTAssertFalse(passing.goesOn())
        passing.starting(byItself: false)
        XCTAssertFalse(passing.goesOn())
    }

    func testThreeInARowArePassedOverAndNoMore() {
        var passing = PassingOver()
        for _ in 1...3 {
            passing.starting(byItself: true)
            XCTAssertTrue(passing.goesOn())
        }
        passing.starting(byItself: true)
        XCTAssertFalse(passing.goesOn())  // the drive is unplugged, say
        // Clicked, and followed by others: a count of its own.
        passing.starting(byItself: false)
        passing.starting(byItself: true)
        XCTAssertTrue(passing.goesOn())
    }

    func testTheCountStartsAgainOnceASongHasPlayed() {
        var passing = PassingOver()
        for _ in 1...3 {
            passing.starting(byItself: true)
            XCTAssertTrue(passing.goesOn())
        }
        passing.starting(byItself: true)
        passing.played(to: 4.9)
        XCTAssertFalse(passing.goesOn())
        passing.played(to: 5)
        XCTAssertTrue(passing.goesOn())
    }
}
