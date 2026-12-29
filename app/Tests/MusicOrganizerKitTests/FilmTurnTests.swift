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

    private let then = Date(timeIntervalSince1970: 1_798_000_000)
    private func minutes(_ at: Double, _ after: TimeInterval) -> FilmPositions.Place {
        FilmPositions.Place(seconds: at * 60, at: then.addingTimeInterval(after))
    }
    /// Where the player opens it: the other way to play it was left at 25 minutes two days ago.
    private func starts(_ opening: FilmOpening, left: FilmPositions.Place? = nil) -> Double? {
        opening.afresh ? nil : FilmPositions.start(own: minutes(25, -2 * 86_400), history: opening.reached ?? left)
    }

    func testAnotherWayBeginsAtTheBeginningOnlyWhenNoneHasStarted() {
        // The next episode, by itself, was once left at 20 minutes. Its way never starts, and by hand or by
        // itself the next is played: still at its beginning.
        var turn = FilmTurn<String>()
        let first = turn.ask("an episode", way: "1", of: "e2", afresh: true)
        XCTAssertTrue(turn.opening(first, left: minutes(20, 0), now: then).afresh)
        turn.opens(first)
        turn.lost(begun: false, at: 0, when: then)
        // (The next episode asked for meanwhile, and let go of, changes nothing of it.)
        _ = turn.ask("the next one", way: "1", of: "e3")
        turn.letGo()
        let second = turn.ask("an episode", way: "2", of: "e2", instead: true)
        XCTAssertTrue(turn.opening(second, left: minutes(20, 0), now: then).afresh)
        turn.opens(second)
        // Half an hour in, and its connection lost: from there.
        turn.lost(begun: true, at: 1800, when: then.addingTimeInterval(1800))
        let third = turn.ask("an episode", way: "3", of: "e2", instead: true)
        XCTAssertEqual(starts(turn.opening(third, left: nil, now: then.addingTimeInterval(1801))), 1800)
        turn.opens(third)
        // The episode after it starts at its own beginning, and one played by hand where it was left.
        let next = turn.ask("the next one", way: "1", of: "e3", afresh: true)
        XCTAssertTrue(turn.opening(next, left: nil).afresh)
        let byHand = turn.ask("an episode", way: "1", of: "e2")
        XCTAssertEqual(turn.opening(byHand, left: minutes(20, 0)), FilmOpening())
        // One left part way that never starts opens where it was left, as it was to.
        turn.opens(byHand)
        turn.lost(begun: false, at: 0)
        let again = turn.ask("an episode", way: "2", of: "e2", instead: true)
        XCTAssertEqual(starts(turn.opening(again, left: minutes(20, 0)), left: minutes(20, 0)), 1200)
        // A file opened by itself is no part of this.
        XCTAssertEqual(turn.opening(nil, left: nil), FilmOpening())
        turn.opens()
        XCTAssertEqual(turn.opening, FilmOpening())
    }

    func testOneLostNearItsBeginningOrItsEndGoesOnFromThereToo() {
        for at in [8.0, 2760, 2950] {
            // No place is kept for either: the history has none to start at.
            var places = FilmPositions()
            places.watched("this", to: at, of: 3000, now: then)
            XCTAssertNil(places.placed("this"))
            let lost = FilmOpening(afresh: true).lost(begun: true, at: at, when: then)
            XCTAssertEqual(starts(lost.anotherWay(left: nil, now: then.addingTimeInterval(1))), at)
        }
    }

    func testOneThatNeverStartsInBetweenDoesntLoseThePlaceAndAnotherDevicesLaterOneWins() {
        let lost = FilmOpening(afresh: true).lost(begun: true, at: 8, when: then)
        // The second way is opened, which marks the history's old place watched now, and never starts.
        let second = lost.anotherWay(left: minutes(20, -60), now: then.addingTimeInterval(2)).lost(begun: false, at: 0)
        XCTAssertEqual(starts(second.anotherWay(left: minutes(20, 2), now: then.addingTimeInterval(48))), 8)
        // Left there, and carried on with on another device meanwhile: from there, through one that never
        // starts too.
        let further = second.anotherWay(left: minutes(40, 3600), now: then.addingTimeInterval(7200))
        XCTAssertEqual(starts(further), 2400)
        let last = further.lost(begun: false, at: 0).anotherWay(left: minutes(40, 7199), now: then.addingTimeInterval(7246))
        XCTAssertEqual(starts(last), 2400)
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

    /// 2026-12-29: Play, on the last picture where the moon had left it, did nothing: the owner is there now, so
    /// it ends as it would have.
    func testPlayAfterTheMoonGoesOnToTheNextEpisode() {
        XCTAssertEqual(FilmEnd.of(coming: false, next: true, moon: true, asleep: false, asks: false), .sleeps)
        XCTAssertEqual(FilmEnd.of(coming: false, next: true, moon: false, asleep: false, asks: false), .goesOn)
    }

    func testAFilmIsAtItsEndInItsLastMinute() {
        XCTAssertTrue(FilmEnd.isReached(time: 5990, length: 6000))
        XCTAssertTrue(FilmEnd.isReached(time: 5880, length: 6000))  // its last fiftieth
        XCTAssertFalse(FilmEnd.isReached(time: 5000, length: 6000))  // its stream stopped part way
        XCTAssertFalse(FilmEnd.isReached(time: 100, length: 120))  // never more than its last tenth
        // Its length is never known: having played, it's at its end (2026-12-29: it stood there for good).
        XCTAssertTrue(FilmEnd.isReached(time: 300, length: 0))
        XCTAssertFalse(FilmEnd.isReached(time: 0, length: 0))  // it never started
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

    /// 2026-12-29: a film that doesn't say its length has the player say how much of it has been read: nine
    /// tenths of that is minutes in, on a slow connection, and it was marked watched.
    func testAFilmThatDoesntSayItsLengthIsntWatchedMinutesIn() {
        var length = FilmLength()
        for said in [2.09, 4.09, 6.04, 8.08, 9.8] { length.said(said) }
        XCTAssertTrue(length.isSoFar)
        let weighed = length.weighed(630, at: 600, whole: false)
        XCTAssertFalse(600 >= weighed * Finished.mark)
        XCTAssertFalse(NextEpisode.isOffered(time: 600, duration: weighed))
        // All of it read, or played to its end: what's said is its length.
        XCTAssertEqual(length.weighed(630, at: 600, whole: true), 630)
    }

    /// 2026-12-29: the same film gone on with at 50:00 says it's 50:01 long, and was marked watched ten
    /// seconds on.
    func testAFilmThatDoesntSayItsLengthIsntWatchedWhenItsGoneOnWith() {
        var length = FilmLength(openedAt: 3000)
        for second in 0...10 { length.said(3001 + Double(second), at: 3000 + Double(second)) }
        XCTAssertTrue(length.isSoFar)
        XCTAssertFalse(FilmPositions.isOver(3010, of: length.weighed(3011, at: 3010, whole: false)))
        XCTAssertEqual(length.weighed(3011, at: 3010, whole: true), 3011)
        for second in 11...100 { length.said(3001 + Double(second), at: 3000 + Double(second)) }
        XCTAssertTrue(length.isSoFar && !length.isInDoubt)  // it grows: its place is noted by a length that says so
        // Opened again in its last tenth, its connection lost: a length that stays is its own.
        var lost = FilmLength(openedAt: 5700)
        lost.said(6000, at: 0)
        XCTAssertTrue(lost.isSoFar)
        for second in 0...19 { lost.said(6000, at: 5700 + Double(second)) }
        XCTAssertTrue(lost.isSoFar && lost.isInDoubt)  // where it is isn't noted: it'd be half way
        lost.said(6000, at: 5720)
        XCTAssertFalse(lost.isSoFar || lost.isInDoubt)
        XCTAssertEqual(lost.weighed(6000, at: 5720, whole: false), 6000)
        // Jumped back meanwhile: what has played is counted, wherever that is, and never the jump.
        var back = FilmLength(openedAt: 5700)
        for second in 0...10 { back.said(6000, at: 5700 + Double(second)) }
        for second in 0...9 { back.said(6000, at: 60 + Double(second)) }
        XCTAssertTrue(back.isInDoubt)
        back.said(6000, at: 5000)
        XCTAssertTrue(back.isInDoubt)
        back.said(6000, at: 5001)
        XCTAssertFalse(back.isInDoubt)
        // Gone on with part way, as any film is.
        var film = FilmLength(openedAt: 3000)
        film.said(6000, at: 3000)
        XCTAssertFalse(film.isSoFar)
    }

    func testAFilmsOwnLengthStaysAsItIs() {
        var length = FilmLength()
        for said in [0, 6000, 6000, 6000, 6000.9] { length.said(said) }  // a packet past it, at its end
        XCTAssertFalse(length.isSoFar)
        XCTAssertEqual(length.weighed(6000.9, at: 5500, whole: false), 6000.9)
        var short = FilmLength()
        for said in [3.0, 3.02] { short.said(said) }
        XCTAssertFalse(short.isSoFar)
    }

    /// 2026-12-29: a series' card on Home goes on with an episode begun some other day, where it was left.
    func testAnEpisodeBegunAnotherDayGoesOnFromItsCard() {
        var finished = Finished()
        _ = finished.played("tt9:1:3", to: 1190, of: 1200)
        XCTAssertTrue(NextEpisode.startsWhereLeft("tt9:1:4", finished: finished))
        // One watched before starts at its beginning: the series is being watched again.
        XCTAssertFalse(NextEpisode.startsWhereLeft("tt9:1:3", finished: finished))
    }

    /// 2026-12-29: one lost in its last tenth is watched, which is noted a moment after: another way to play it
    /// goes on from there all the same, and not from its beginning.
    func testAnotherWayToPlayAFilmLostNearItsEndGoesOnFromThere() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let lost = FilmOpening().lost(begun: true, at: 1140, when: now)
        let watched = FilmPositions.Place(seconds: 0, at: now.addingTimeInterval(1))
        XCTAssertEqual(lost.anotherWay(left: watched, now: now.addingTimeInterval(2)).reached?.seconds, 1140)
        // Another device's place, later than that, is still gone on from.
        let elsewhere = FilmPositions.Place(seconds: 1150, at: now.addingTimeInterval(1))
        XCTAssertEqual(lost.anotherWay(left: elsewhere, now: now.addingTimeInterval(2)).reached?.seconds, 1150)
    }
}
