import XCTest

@testable import MusicOrganizerKit

/// What's put next stays next through shuffle, what's taken out stays out, and songs added
/// to the queue go after everything else (2026-12-23).
final class QueueOrderTests: XCTestCase {
    private func song(_ name: String) -> Track { Track(path: "Music/A/B/\(name).m4a", title: name) }
    private func songs(_ names: String) -> [Track] { names.map { song(String($0)) } }
    private func coming(_ queue: PlayQueue) -> String { queue.upNext.map(\.title).joined() }

    func testSongsPutNextStayNextWhenShuffleGoesOnAndOff() {
        var queue = PlayQueue()
        queue.play(songs("abcde"), startAt: 1)
        XCTAssertTrue(queue.queueNext(songs("xy")))
        XCTAssertEqual(coming(queue), "xycde")
        queue.setShuffle(true)
        XCTAssertEqual(queue.current?.title, "b")
        XCTAssertEqual(coming(queue).prefix(2), "xy")
        XCTAssertEqual(coming(queue).suffix(4).sorted(), ["a", "c", "d", "e"])
        // Off with one of them playing: on through the list, from where they were put in it.
        XCTAssertEqual(queue.advance()?.title, "x")
        queue.setShuffle(false)
        XCTAssertEqual(queue.current?.title, "x")
        XCTAssertEqual(coming(queue), "ycde")
        XCTAssertEqual(queue.back()?.title, "b")
        XCTAssertEqual(queue.back()?.title, "a")
    }

    func testSongsPutNextWhileShuffledGoAfterTheOnePlayingInTheListToo() {
        var queue = PlayQueue()
        queue.setShuffle(true)
        queue.play(songs("abcde"), startAt: 3)
        XCTAssertTrue(queue.queueNext(songs("xy")))
        XCTAssertTrue(queue.queueNext(songs("z")))
        XCTAssertEqual(coming(queue).prefix(3), "xyz")
        queue.setShuffle(false)
        XCTAssertEqual(queue.current?.title, "d")
        XCTAssertEqual(coming(queue), "xyze")
        // The last of the list playing: there's room after it.
        var last = PlayQueue()
        last.setShuffle(true)
        last.play(songs("abc"), startAt: 2)
        XCTAssertTrue(last.queueNext(songs("x")))
        last.setShuffle(false)
        XCTAssertEqual(coming(last), "x")
        // Put next early in the shuffled order, with the one playing late in the list.
        var early = PlayQueue()
        early.setShuffle(true)
        early.play(songs("abc"), startAt: 0)
        XCTAssertTrue(early.queueNext(songs("xyz")))
        while early.advance() != nil {}
        XCTAssertTrue(early.queueNext(songs("v")))
        XCTAssertEqual(coming(early), "v")
        early.setShuffle(false)
        XCTAssertEqual(early.upNext.first?.title, "v")
        XCTAssertEqual(early.order.count, 7)
    }

    func testASongGonePastIsPartOfTheListFromThenOn() {
        var queue = PlayQueue()
        queue.play(songs("abcd"), startAt: 0)
        XCTAssertTrue(queue.queueNext(songs("xy")))
        XCTAssertEqual(queue.jump(toUpNext: 2)?.title, "b")  // past both of them
        XCTAssertTrue(queue.queueNext(songs("z")))
        XCTAssertEqual(coming(queue), "zcd")
        queue.setShuffle(true)
        XCTAssertEqual(coming(queue).first, "z")
        XCTAssertEqual(coming(queue).sorted(), ["a", "c", "d", "x", "y", "z"])
    }

    func testASongTakenOutStaysOut() {
        var queue = PlayQueue()
        queue.play(songs("abcd"), startAt: 0)
        XCTAssertTrue(queue.removeUpcoming(song("c").id))
        queue.setShuffle(true)
        XCTAssertEqual(coming(queue).sorted(), ["b", "d"])
        queue.setShuffle(false)
        XCTAssertEqual(coming(queue), "bd")
        // Nor does it come round again.
        queue.repeatMode = .all
        XCTAssertEqual((1...4).compactMap { _ in queue.advance()?.title }.joined(), "bdab")
    }

    func testAddToQueueGoesAfterEverythingElse() {
        var queue = PlayQueue()
        XCTAssertFalse(queue.queueLast(songs("x")))  // nothing playing: the player plays it
        queue.play(songs("abc"), startAt: 0)
        XCTAssertTrue(queue.queueLast(songs("xy")))
        XCTAssertTrue(queue.queueNext(songs("n")))
        XCTAssertTrue(queue.queueLast(songs("z")))
        XCTAssertEqual(coming(queue), "nbcxyz")
        // Shuffled with the rest, and back at the end afterwards.
        queue.setShuffle(true)
        XCTAssertEqual(coming(queue).first, "n")
        XCTAssertEqual(coming(queue).sorted(), ["b", "c", "n", "x", "y", "z"])
        queue.setShuffle(false)
        XCTAssertEqual(coming(queue), "nbcxyz")
    }
}
