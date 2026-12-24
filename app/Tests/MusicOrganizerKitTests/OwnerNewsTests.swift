import XCTest

@testable import MusicOrganizerKit

/// A damaged file of the app's own, said to the owner once, when they can see it (2026-12-25).
final class OwnerNewsTests: XCTestCase {
    func testTwoAtOnceAreBothToldOneAfterTheOther() {
        var news = OwnerNews()
        news.came("Your sign-ins were in it.")
        news.came("Your plugins were in it.")
        news.came("Your sign-ins were in it.")  // the same again isn't another
        XCTAssertEqual(news.next(alertUp: false, seen: true), "Your sign-ins were in it.")
        // The first is still up: the second would take its place.
        XCTAssertNil(news.next(alertUp: true, seen: true))
        XCTAssertEqual(news.next(alertUp: false, seen: true), "Your plugins were in it.")
        XCTAssertNil(news.next(alertUp: false, seen: true))  // each once
    }

    func testItWaitsForTheWindow() {
        var news = OwnerNews()
        news.came("Your paired devices were in it.")
        XCTAssertNil(news.next(alertUp: false, seen: false))  // in the menu bar, or under the loading screen
        XCTAssertEqual(news.waiting.count, 1)
        XCTAssertEqual(news.next(alertUp: false, seen: true), "Your paired devices were in it.")
    }

    func testNothingIsToldOfNothing() {
        var news = OwnerNews()
        news.came("")
        XCTAssertNil(news.next(alertUp: false, seen: true))
    }
}
