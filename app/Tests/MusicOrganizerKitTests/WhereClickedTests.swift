import XCTest

@testable import MusicOrganizerKit

/// After a wait, only what's still meant (2026-12-30).
final class WhereClickedTests: XCTestCase {
    private func at(
        _ page: String, over: String? = nil, profile: String = "one", films: Int = 0, away: Bool = false
    ) -> WhereClicked<String> {
        WhereClicked(profile: profile, films: films, page: page, over: over, away: away)
    }

    func testACardStartsOnlyWhereItWasClicked() throws {
        var card = CardClicked<WhereClicked<String>>()
        let click = try XCTUnwrap(card.clicked("tt1", at: at("home")))
        XCTAssertEqual(card.id, "tt1")
        XCTAssertTrue(card.isWanted(click, at: at("home")))
        for elsewhere in [
            at("watchlist"), at("home", over: "tt9"), at("home", profile: "two"), at("home", films: 1),
            at("home", away: true),
        ] {
            XCTAssertFalse(card.isWanted(click, at: elsewhere))
        }
    }

    func testAnotherPageLookedAtLetsItGoForGood() throws {
        var card = CardClicked<WhereClicked<String>>()
        let click = try XCTUnwrap(card.clicked("tt1", at: at("home")))
        card.moved(to: at("home"))  // the same page said again changes nothing
        XCTAssertEqual(card.id, "tt1")
        card.moved(to: at("watchlist"))
        XCTAssertNil(card.id)
        // Back where it was clicked: it was let go of, and nothing starts by itself.
        XCTAssertFalse(card.isWanted(click, at: at("home")))
    }

    func testTheSameCardClickedTwiceIsAskedForOnce() throws {
        var card = CardClicked<WhereClicked<String>>()
        let first = try XCTUnwrap(card.clicked("tt1", at: at("home")))
        XCTAssertNil(card.clicked("tt1", at: at("home")))
        XCTAssertTrue(card.isWanted(first, at: at("home")))
    }

    func testClickedAgainAfterAnotherPageOnlyTheNewClickCounts() throws {
        var card = CardClicked<WhereClicked<String>>()
        let first = try XCTUnwrap(card.clicked("tt1", at: at("home")))
        card.moved(to: at("watchlist"))
        let second = try XCTUnwrap(card.clicked("tt1", at: at("home")))
        XCTAssertFalse(card.isWanted(first, at: at("home")))  // or the episode would be played twice
        XCTAssertTrue(card.isWanted(second, at: at("home")))
        card.ends(first)  // the first one's answer has come: the second's spinner stays
        XCTAssertEqual(card.id, "tt1")
        card.ends(second)
        XCTAssertNil(card.id)
    }

    func testAnotherCardTakesItsPlaceAndPlayingAnythingEndsIt() throws {
        var card = CardClicked<WhereClicked<String>>()
        let first = try XCTUnwrap(card.clicked("tt1", at: at("home")))
        let second = try XCTUnwrap(card.clicked("tt2", at: at("home")))
        XCTAssertFalse(card.isWanted(first, at: at("home")))
        XCTAssertTrue(card.isWanted(second, at: at("home")))
        card.letGo()
        XCTAssertFalse(card.isWanted(second, at: at("home")))
    }

    func testAQuestionIsAskedOnItsOwnPage() {
        let clicked = at("series", over: "tt1")
        XCTAssertEqual(clicked.question(at: clicked, filmOpen: false, open: ["tt1"]), .now)
        // A film opened and shut again since: its page is there, so it's asked.
        XCTAssertEqual(clicked.question(at: at("series", over: "tt1", films: 3), filmOpen: false, open: ["tt1"]), .now)
    }

    func testAQuestionWaitsForItsPage() {
        let clicked = at("series", over: "tt1")
        XCTAssertEqual(clicked.question(at: at("series", over: "tt1", films: 1), filmOpen: true, open: ["tt1"]), .later)
        XCTAssertEqual(clicked.question(at: at("home"), filmOpen: false, open: ["tt1"]), .later)
        XCTAssertEqual(clicked.question(at: at("series", over: "tt2"), filmOpen: false, open: ["tt1", "tt2"]), .later)
        XCTAssertEqual(clicked.question(at: at("series", over: "tt1", away: true), filmOpen: false, open: ["tt1"]), .later)
    }

    func testAQuestionWhosePageIsShutIsntAsked() {
        let clicked = at("series", over: "tt1")
        XCTAssertEqual(clicked.question(at: at("series"), filmOpen: false, open: []), .never)
        XCTAssertEqual(clicked.question(at: at("series", over: "tt1", profile: "two"), filmOpen: false, open: ["tt1"]), .never)
    }
}
