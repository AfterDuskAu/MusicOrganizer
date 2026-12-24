import XCTest

@testable import MusicOrganizerKit

/// What the film player is playing and what it's been asked for (`FilmTurn`), and what it does as a film
/// ends (`FilmEnd`), 2026-12-24.
final class FilmTurnTests: XCTestCase {
    func testWhatWasLetGoOfIsntTheNextFileToOpen() {
        // An episode's torrent is being joined, and the window is closed, or another profile chosen.
        var turn = FilmTurn<String>()
        let episode = turn.ask("an episode", torrent: "abc")
        XCTAssertEqual(turn.asked, "an episode")
        XCTAssertEqual(turn.torrent, "abc")
        XCTAssertTrue(turn.wants(episode))
        turn.letGo()
        XCTAssertFalse(turn.wants(episode))
        XCTAssertNil(turn.film(episode))
        XCTAssertNil(turn.torrent)
        // A file opened by itself after that is no episode of anything.
        turn.opens()
        XCTAssertNil(turn.playing)
    }

    func testAFileOpenedWhileAnEpisodeIsBeingJoinedIsOnlyItself() {
        var turn = FilmTurn<String>()
        let episode = turn.ask("an episode", torrent: "abc")
        XCTAssertNil(turn.film(nil))
        turn.opens()
        XCTAssertNil(turn.playing)
        XCTAssertFalse(turn.wants(episode))  // nor does the episode open over it once it's joined
        XCTAssertNil(turn.asked)
    }

    func testTheFilmInThePlayerIsItselfUntilAnotherOpens() {
        var turn = FilmTurn<String>()
        turn.opens(turn.ask("the first"))
        XCTAssertEqual(turn.playing, "the first")
        // The next one is being joined: what's noted meanwhile is still the first's.
        let next = turn.ask("the second", torrent: "abc")
        XCTAssertEqual(turn.playing, "the first")
        // Not wanted after all: the first plays on.
        turn.letGo()
        XCTAssertEqual(turn.playing, "the first")
        XCTAssertFalse(turn.wants(next))
        turn.opens(turn.ask("the second", torrent: "abc"))
        XCTAssertEqual(turn.playing, "the second")
        XCTAssertNil(turn.asked)
        XCTAssertNil(turn.torrent)
    }

    func testOnlyTheNewestAskingIsWanted() {
        var turn = FilmTurn<String>()
        let (first, second) = (turn.ask("the first", torrent: "abc"), turn.ask("the second", torrent: "def"))
        XCTAssertFalse(turn.wants(first))
        XCTAssertNil(turn.film(first))
        XCTAssertTrue(turn.wants(second))
        XCTAssertEqual(turn.film(second), "the second")
        XCTAssertEqual(turn.torrent, "def")
        // One from before anything was asked for is an earlier asking too.
        let looking = turn.number
        _ = turn.ask("the third")
        XCTAssertFalse(turn.wants(looking))
        // Shut: nothing plays and nothing is wanted.
        turn.opens(turn.number)
        let last = turn.ask("the fourth")
        turn.shut()
        XCTAssertNil(turn.playing)
        XCTAssertNil(turn.asked)
        XCTAssertFalse(turn.wants(last))
    }

    // MARK: as a film ends

    private func end(
        coming: Bool = false, next: Bool = false, moon: Bool = false, asleep: Bool = false, asks: Bool = false
    ) -> FilmEnd {
        FilmEnd.of(coming: coming, next: next, moon: moon, asleep: asleep, asks: asks)
    }

    func testAnEpisodeEndingWithTheNextOnItsWayStaysForIt() {
        // Next Episode pressed in the last seconds, the switch off: not the series' page.
        XCTAssertEqual(end(coming: true), .stays)
        // The switch on: it isn't looked for a second time, asked about, or stopped by the moon.
        XCTAssertEqual(end(coming: true, next: true), .stays)
        XCTAssertEqual(end(coming: true, next: true, asks: true), .stays)
        XCTAssertEqual(end(coming: true, next: true, moon: true), .stays)
    }

    func testTheNextEpisodeCantBeHad() {
        func after(open: Bool = true, ended: Bool = false, stuck: Bool = false, cutOff: Bool = false) -> FilmEnd {
            FilmEnd.after(open: open, ended: ended, stuck: stuck, cutOff: cutOff)
        }
        XCTAssertEqual(after(ended: true), .leaves)  // not its last picture for good
        XCTAssertEqual(after(ended: true, cutOff: true), .leaves)
        // Pressed part way: it plays on, unless its own torrent was left for the next one's.
        XCTAssertEqual(after(), .stays)
        XCTAssertEqual(after(cutOff: true), .leaves)
        // A film that won't start: the player goes on saying so, with another way to play it.
        XCTAssertEqual(after(stuck: true, cutOff: true), .stays)
        XCTAssertEqual(after(ended: true, stuck: true), .stays)
        XCTAssertEqual(after(open: false), .leaves)
    }

    func testAFilmsEnd() {
        XCTAssertEqual(end(), .leaves)
        XCTAssertEqual(end(moon: true, asks: true), .leaves)  // nothing follows it by itself
        XCTAssertEqual(end(next: true), .goesOn)
        XCTAssertEqual(end(next: true, asks: true), .asks)
        XCTAssertEqual(end(next: true, moon: true, asks: true), .sleeps)
        XCTAssertEqual(end(next: true, asleep: true, asks: true), .stays)
    }
}
