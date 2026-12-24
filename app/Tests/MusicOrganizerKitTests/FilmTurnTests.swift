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

    // MARK: another way to play it

    func testAnEpisodeLostPartWayIsntStartedAgain() {
        // The next episode, by itself: from its beginning. Its way won't start: so is another.
        var turn = FilmTurn<String>()
        let first = turn.ask("an episode", way: "1", of: "e2", afresh: true)
        XCTAssertTrue(turn.startsAfresh(first))
        XCTAssertFalse(turn.startsAfresh(nil))  // a file opened by itself opens where it was left
        turn.opens(first)
        XCTAssertTrue(turn.afresh)
        let second = turn.ask("an episode", way: "2", of: "e2", instead: true, afresh: turn.afresh)
        XCTAssertTrue(turn.startsAfresh(second))
        turn.opens(second)
        // Lost a few seconds in, there's no place to carry on from: still from its beginning.
        turn.got(to: 5)
        XCTAssertTrue(turn.afresh)
        // Lost half an hour in: from there.
        turn.got(to: 1800)
        XCTAssertFalse(turn.afresh)
        let third = turn.ask("an episode", way: "3", of: "e2", instead: true, afresh: turn.afresh)
        XCTAssertFalse(turn.startsAfresh(third))
        // And from there too if that way doesn't start either.
        turn.opens(third)
        XCTAssertFalse(turn.afresh)
        // The episode after it starts at its own beginning.
        turn.opens(turn.ask("the next one", way: "1", of: "e3", afresh: true))
        XCTAssertTrue(turn.afresh)
        turn.opens()
        XCTAssertFalse(turn.afresh)
    }

    func testTheWaysTriedAreTheFilmsInThePlayer() {
        // A way that won't start, and the next episode asked for, which can't be had: another way to play
        // the film that's still in the player isn't the one that wouldn't start.
        var turn = FilmTurn<String>()
        turn.opens(turn.ask("an episode", way: "1", of: "e1"))
        let next = turn.ask("the next one", torrent: "abc", way: "a", of: "e2")
        XCTAssertEqual(turn.tried.keys, ["1"])
        turn.letGo()
        XCTAssertEqual(turn.tried.keys, ["1"])
        XCTAssertFalse(turn.wants(next))
        turn.opens(turn.ask("an episode", way: "2", of: "e1", instead: true))
        XCTAssertEqual(turn.tried.keys, ["1", "2"])
        // Another way that can't even be joined has been tried all the same.
        _ = turn.ask("an episode", torrent: "def", way: "3", of: "e1", instead: true)
        turn.letGo()
        XCTAssertEqual(turn.tried.keys, ["1", "2", "3"])
        // The next one opens: its own way, and none of these.
        turn.opens(turn.ask("the next one", torrent: "abc", way: "a", of: "e2"))
        XCTAssertEqual(turn.tried.keys, ["a"])
        // Played again by hand, it's a new go; a file opened by itself, or the player shut, none.
        turn.opens(turn.ask("an episode", way: "1", of: "e1"))
        XCTAssertEqual(turn.tried.keys, ["1"])
        turn.shut()
        XCTAssertEqual(turn.tried, TriedWays())
        turn.opens(turn.ask("an episode", way: "1", of: "e1"))
        turn.opens()
        XCTAssertEqual(turn.tried, TriedWays())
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

    func testGoneBackIntoFromItsLastPicture() {
        // The next one was coming by itself: it doesn't open over what's being watched again.
        XCTAssertTrue(FilmEnd.letsGo(byItself: true, cutOff: false))
        // Next Episode was pressed: it still comes.
        XCTAssertFalse(FilmEnd.letsGo(byItself: false, cutOff: false))
        // The film's own torrent was left for it: there's no more of it to watch.
        XCTAssertFalse(FilmEnd.letsGo(byItself: true, cutOff: true))
    }

    func testAFilmsEnd() {
        XCTAssertEqual(end(), .leaves)
        XCTAssertEqual(end(moon: true, asks: true), .leaves)  // nothing follows it by itself
        XCTAssertEqual(end(next: true), .goesOn)
        XCTAssertEqual(end(next: true, asks: true), .asks)
        XCTAssertEqual(end(next: true, moon: true, asks: true), .sleeps)
        XCTAssertEqual(end(next: true, asleep: true, asks: true), .stays)
    }

    // MARK: Play All

    func testPlayAllGoesOnFromOneEpisodeToTheNext() {
        var all = PlayAll()
        XCTAssertNil(all.series)
        all.plays("a series", over: nil)  // an episode played by hand never puts it on
        XCTAssertNil(all.series)
        all.begins("a series")
        XCTAssertEqual(all.series, "a series")
        all.goesOn(with: "a series")  // its first has opened
        all.plays("a series", over: "a series")  // the next, by itself or by Next Episode
        all.goesOn(with: "a series")
        XCTAssertEqual(all.series, "a series")
        all.ends()
        XCTAssertNil(all.series)
    }

    func testAnEpisodePlayedByHandIsntPlayAlls() {
        // Its first episode's torrent is still being joined, nothing in the player, and another episode of
        // that series is played: the ones after that one don't follow.
        var all = PlayAll()
        all.begins("a series")
        all.plays("a series", over: nil)
        XCTAssertNil(all.series)
        // The same over another film.
        all.begins("a series")
        all.plays("a series", over: "another series")
        XCTAssertNil(all.series)
        // A film, or another series, over one of its episodes.
        for played in [nil, "another series"] {
            all.begins("a series")
            all.plays(played, over: "a series")
            XCTAssertNil(all.series)
        }
        // Let go of before anything of it opened.
        all.begins("a series")
        all.goesOn(with: nil)
        XCTAssertNil(all.series)
    }
}
