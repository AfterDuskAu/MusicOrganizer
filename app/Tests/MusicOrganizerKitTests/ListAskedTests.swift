import XCTest

@testable import MusicOrganizerKit

/// A list that hasn't been read, or couldn't be, is never said to be empty (2026-12-28).
final class ListAskedTests: XCTestCase {
    func testOnlyAnAnswerSaysThereIsNothing() {
        let none = "No device is paired yet."
        XCTAssertEqual(ListAsked.answered.said(none: none), none)
        XCTAssertEqual(ListAsked.asking.said(none: none), "Looking…")
        XCTAssertEqual(ListAsked.failed.said(none: none), "This couldn't be read just now.")
    }

    func testNoNewVideosSaysWhy() {
        func said(_ reading: Bool, _ unasked: Bool, _ allWatched: Bool) -> String {
            ChannelNews.noneSaid(reading: reading, unasked: unasked, allWatched: allWatched)
        }
        XCTAssertEqual(said(true, true, true), "Looking at your channels…")
        XCTAssertEqual(said(false, false, false), "Nothing new was found.")
        XCTAssertEqual(said(false, true, false), "Your channels couldn't be looked at just now. ⌘R looks again.")
        // There are new ones, kept from before: they've all been watched, whether or not anybody answered.
        XCTAssertEqual(said(false, true, true), "You've watched or started all the newest ones.")
    }
}
