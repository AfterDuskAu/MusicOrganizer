import XCTest

@testable import MusicOrganizerKit

/// A film's trailer played over the songs lined up, which come back after it (2026-12-25).
final class TrailerTurnTests: XCTestCase {
    private func song(_ name: String) -> Track {
        Track(path: "Music/A/B/\(name).m4a", title: name, trackId: "t_\(name)")
    }
    private let trailer = SearchResult(videoId: "trailer0001", title: "Sintel (Trailer)", artists: []).track
    private func queue(startAt place: Int = 1) -> PlayQueue {
        var queue = PlayQueue()
        queue.play([song("a"), song("b"), song("c")], startAt: place)
        return queue
    }

    func testTheSongComesBackFromWhereItWas() {
        let turn = TrailerTurn(trailer, place: 73, wasPlaying: true)
        XCTAssertEqual(turn.after(queue()), .plays(song("b"), from: 73))
        // What was lined up after it is still there: the trailer never went into the queue.
        XCTAssertEqual(queue().upNext.map(\.title), ["c"])
    }

    func testASongThatWasPausedComesBackPaused() {
        XCTAssertEqual(TrailerTurn(trailer, place: 73, wasPlaying: false).after(queue()), .waits(from: 73))
    }

    func testOneTrailerAfterAnotherStillGivesTheSongBack() {
        // The second starts while the first plays, twelve seconds into it.
        let first = TrailerTurn(trailer, place: 73, wasPlaying: false)
        let other = SearchResult(videoId: "trailer0002", title: "Tears of Steel (Trailer)", artists: []).track
        let second = TrailerTurn(other, place: 12, wasPlaying: true, over: first)
        XCTAssertEqual(second.trailer, other)
        XCTAssertEqual(second.after(queue()), .waits(from: 73))
    }

    func testWithNothingLinedUpNothingComesBack() {
        XCTAssertEqual(TrailerTurn(trailer, place: 0, wasPlaying: false).after(PlayQueue()), .nothing)
    }

    func testASongQueuedMeanwhileFollowsTheOneThatComesBack() {
        let turn = TrailerTurn(trailer, place: 73, wasPlaying: true)
        var lined = queue()
        XCTAssertTrue(lined.queueNext(song("x")))
        XCTAssertEqual(turn.after(lined), .plays(song("b"), from: 73))
        XCTAssertEqual(lined.upNext.map(\.title), ["x", "c"])
    }
}
