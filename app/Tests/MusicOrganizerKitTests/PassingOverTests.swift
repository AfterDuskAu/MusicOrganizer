import XCTest

@testable import MusicOrganizerKit

/// A song that can't be played doesn't end the music (2026-12-23).
final class PassingOverTests: XCTestCase {
    func testNothingIsPassedOverWithTheLibrarysDiskAway() {
        // 2026-12-30: three songs were, and "Try File → Refresh" was said of the fourth.
        var passing = PassingOver()
        passing.starting(byItself: true)
        for _ in 0..<5 { XCTAssertFalse(passing.goesOn(diskAway: true)) }
        XCTAssertTrue(passing.goesOn())  // and those tries weren't counted
        let away = "The disk your music is on isn't connected. Connect it, then press Play."
        XCTAssertEqual(PassingOver.why("One", missing: true, diskAway: true), away)
        XCTAssertEqual(PassingOver.why("One", missing: false, diskAway: true), away)
        XCTAssertEqual(PassingOver.why("One", missing: false, diskAway: false), "“One” couldn't be played.")
        XCTAssertTrue(PassingOver.why("One", missing: true, diskAway: false).hasSuffix("Try File → Refresh."))
    }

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

    // MARK: the service turning us away

    private func queue(_ songs: [Track], startAt: Int = 0) -> PlayQueue {
        var queue = PlayQueue()
        queue.play(songs, startAt: startAt)
        return queue
    }

    private func own(_ name: String) -> Track { Track(path: "Music/A/B/\(name).m4a", title: name) }
    private func found(_ name: String) -> Track { Track(path: "yt:\(name)", title: name) }

    func testWhileTurnedAwayTheMusicGoesOnToTheNextSongInTheLibrary() {
        var queue = queue([found("one"), found("two"), found("three"), own("four"), own("five")])
        XCTAssertEqual(queue.goOn(turnedAway: true)?.title, "four")
        XCTAssertEqual(queue.current?.title, "four")
        XCTAssertEqual(queue.upNext.map(\.title), ["five"])
        // For any other trouble, the next one, whatever it is.
        var other = self.queue([found("one"), found("two"), own("three")])
        XCTAssertEqual(other.goOn(turnedAway: false)?.title, "two")
    }

    func testASoundCloudSongIsntTheServicesToRefuse() {
        var queue = queue([found("one"), found("two"), found("sc:3"), own("four")])
        XCTAssertEqual(queue.goOn(turnedAway: true)?.title, "sc:3")
        XCTAssertEqual([found("one"), found("sc:3"), own("four")].map(\.isTheServices), [true, false, false])
    }

    func testWithNoneInTheLibraryItStopsWhereItIs() {
        var queue = queue([own("before"), found("one"), found("two")], startAt: 1)
        XCTAssertNil(queue.goOn(turnedAway: true))
        XCTAssertEqual(queue.current?.title, "one")
        XCTAssertEqual(queue.upNext.map(\.title), ["two"])
        // Round again, if the queue repeats.
        queue.repeatMode = .all
        XCTAssertEqual(queue.goOn(turnedAway: true)?.title, "before")
        // Never back to the one that couldn't be played.
        var alone = self.queue([found("one")])
        alone.repeatMode = .all
        XCTAssertNil(alone.goOn(turnedAway: true))
    }

    func testNothingIsLookedForAheadUntilTheHoldIsOver() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var hold = ServiceHold()
        XCTAssertFalse(hold.isOn(at: now))
        // A song that can't be had says nothing of the others.
        hold.failed(RPCError(code: -32000, message: "This video is private."), at: now)
        XCTAssertFalse(hold.isOn(at: now))
        // As long as the engine says, or ten minutes.
        hold.failed(RPCError(code: RPCError.paused, message: "", resumeAt: now + 60), at: now)
        XCTAssertTrue(hold.isOn(at: now + 59))
        XCTAssertFalse(hold.isOn(at: now + 60))
        hold.failed(RPCError(code: RPCError.paused, message: ""), at: now)
        XCTAssertTrue(hold.isOn(at: now + 599))
        XCTAssertFalse(hold.isOn(at: now + 601))
        hold.answered()
        XCTAssertFalse(hold.isOn(at: now))
    }

    func testTheReasonIsSaidOnce() {
        let refused = RPCError(code: RPCError.paused, message: "The service is turning requests away.")
        XCTAssertEqual(
            ServiceHold.why("Song", refused), "“Song” can't be played just now: The service is turning requests away.")
        XCTAssertEqual(
            ServiceHold.why("Song", RPCError(code: -32000, message: "It's private.")),
            "“Song” can't be played from the service: It's private.")
    }
}
