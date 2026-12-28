import XCTest

@testable import MusicOrganizerKit

/// Up Next changed by hand, and the queue kept between openings of the app (2026-12-23).
final class QueueKeptTests: XCTestCase {
    private func song(_ name: String) -> Track {
        Track(path: "Music/A/B/\(name).m4a", title: name, trackId: "t_\(name)")
    }
    private func songs(_ names: String) -> [Track] { names.map { song(String($0)) } }
    private func coming(_ queue: PlayQueue) -> String { queue.upNext.map(\.title).joined() }
    /// Saved and read back as the settings do.
    private func again(_ kept: KeptQueue) throws -> KeptQueue {
        try JSONDecoder().decode(KeptQueue.self, from: JSONEncoder().encode(kept))
    }

    // MARK: Up Next

    func testALineIsTakenOutAndTheRestStay() {
        var queue = PlayQueue()
        queue.play(songs("abab"), startAt: 0)  // the same song twice: two lines
        let lines = queue.coming(100)
        XCTAssertEqual(lines.map(\.track.title), ["b", "a", "b"])
        XCTAssertEqual(Set(lines.map(\.id)).count, 3)
        queue.remove(coming: [lines[2].id])
        XCTAssertEqual(coming(queue), "ba")
        XCTAssertEqual(queue.coming(1).map(\.track.title), ["b"])
        // Never the one playing, nor one that has played.
        queue.remove(coming: [0])
        XCTAssertEqual(queue.current?.title, "a")
        // Clear: everything to come, and the song playing carries on.
        queue.remove(coming: Set(queue.coming(.max).map(\.id)))
        XCTAssertEqual(coming(queue), "")
        XCTAssertEqual(queue.current?.title, "a")
        XCTAssertNil(queue.advance())
    }

    func testLinesAreDraggedToAnotherPlace() {
        var queue = PlayQueue()
        queue.play(songs("abcde"), startAt: 0)
        queue.move(coming: [3], to: 1)
        XCTAssertEqual(coming(queue), "becd")
        queue.move(coming: [0, 2], to: 4)
        XCTAssertEqual(coming(queue), "edbc")
        // Kept when shuffle goes on and off, with the list as it was put.
        queue.setShuffle(true)
        queue.setShuffle(false)
        XCTAssertEqual(coming(queue), "edbc")
        // Places that aren't there change nothing.
        queue.move(coming: [9], to: 0)
        queue.move(coming: [0], to: 9)
        queue.move(coming: [], to: 0)
        XCTAssertEqual(coming(queue), "edbc")
    }

    func testDraggedToTheFrontIsNextAndDraggedAwayIsNot() {
        var queue = PlayQueue()
        queue.play(songs("abcde"), startAt: 0)
        _ = queue.queueNext(songs("xy"))
        queue.move(coming: [5], to: 0)  // e, above both
        XCTAssertEqual(coming(queue), "exybcd")
        queue.setShuffle(true)
        XCTAssertEqual(coming(queue).prefix(3), "exy")
        queue.setShuffle(false)
        XCTAssertEqual(coming(queue), "exybcd")
        queue.move(coming: [1], to: 5)  // x, down past b and c
        XCTAssertEqual(coming(queue), "eybcxd")
        _ = queue.queueNext(songs("z"))
        XCTAssertEqual(coming(queue), "eyzbcxd")
        // Dropped where it was: nothing has been asked for.
        var still = PlayQueue()
        still.play(songs("abc"), startAt: 0)
        still.move(coming: [0], to: 1)
        _ = still.queueNext(songs("z"))
        XCTAssertEqual(coming(still), "zbc")
    }

    func testDraggedWhileShuffledTheListKeepsItsOwnOrder() {
        var queue = PlayQueue()
        queue.setShuffle(true)
        queue.play(songs("abcdef"), startAt: 0)
        let last = queue.upNext[4].title
        queue.move(coming: [4], to: 3)
        XCTAssertEqual(queue.upNext[3].title, last)
        queue.setShuffle(false)
        XCTAssertEqual(coming(queue), "bcdef")
    }

    // MARK: kept

    func testTheQueueComesBackAsItWas() throws {
        var queue = PlayQueue()
        queue.play(songs("abcdef"), startAt: 1)
        queue.setShuffle(true)
        queue.repeatMode = .all
        _ = queue.advance()
        let found = SearchResult(
            videoId: "DuQGokwsWF8", title: "Found", artists: ["A", "B"], album: "C", durationS: 130,
            isExplicit: true, thumbnail: "https://example.com/a.jpg")
        _ = queue.queueNext([found.track, song("x")])
        let library = Library(tracks: songs("abcdefx"))
        let kept = try again(queue.kept(at: 61.5))
        XCTAssertTrue(kept.needsLibrary)
        let back = PlayQueue.putBack(kept, from: library)
        XCTAssertEqual(back.seconds, 61.5)
        XCTAssertEqual(back.queue.current, queue.current)
        XCTAssertEqual(back.queue.upNext, queue.upNext)
        XCTAssertTrue(back.queue.shuffle)
        XCTAssertEqual(back.queue.repeatMode, .all)
        // And goes on as it would have: what was put next is still next, shuffle still goes off.
        var (one, other) = (queue, back.queue)
        XCTAssertEqual(one.queueNext(songs("v")), other.queueNext(songs("v")))
        one.setShuffle(false)
        other.setShuffle(false)
        XCTAssertEqual(one.upNext, other.upNext)
        XCTAssertEqual(one.current, other.current)
        XCTAssertEqual(one.back(), other.back())
    }

    func testSongsGoneSinceAreLeftOut() throws {
        var queue = PlayQueue()
        queue.play(songs("abcd"), startAt: 1)
        let kept = try again(queue.kept(at: 40))
        let without = PlayQueue.putBack(kept, from: Library(tracks: songs("bd")))
        XCTAssertEqual(without.queue.current?.title, "b")
        XCTAssertEqual(coming(without.queue), "d")
        XCTAssertEqual(without.seconds, 40)
        // The one playing has gone: the next one, from its start.
        let next = PlayQueue.putBack(kept, from: Library(tracks: songs("ad")))
        XCTAssertEqual(next.queue.current?.title, "d")
        XCTAssertEqual(next.seconds, 0)
        // Nothing after it is left: the one before.
        XCTAssertEqual(PlayQueue.putBack(kept, from: Library(tracks: songs("a"))).queue.current?.title, "a")
        XCTAssertNil(PlayQueue.putBack(kept, from: .empty).queue.current)
    }

    func testAVideoWatchedAsItselfIsNotKept() throws {
        let video = SearchResult(videoId: "DuQGokwsWF8", title: "A video", artists: []).track
        var queue = PlayQueue()
        queue.play([video])
        let only = queue.kept(at: 300) { $0.videoId == nil }
        XCTAssertNil(PlayQueue.putBack(only, from: .empty).queue.current)
        XCTAssertFalse(only.needsLibrary)
        // Among songs, the next song is where it starts.
        queue.play([song("a"), video, song("b")], startAt: 1)
        let kept = try again(queue.kept(at: 300) { $0.videoId == nil })
        let back = PlayQueue.putBack(kept, from: Library(tracks: songs("ab")))
        XCTAssertEqual(back.queue.current?.title, "b")
        XCTAssertEqual(back.seconds, 0)
    }

    func testShuffleAndRepeatAreKeptWithNothingPlaying() throws {
        var queue = PlayQueue()
        queue.setShuffle(true)
        queue.repeatMode = .one
        let back = PlayQueue.putBack(try again(queue.kept(at: 0)), from: .empty)
        XCTAssertNil(back.queue.current)
        XCTAssertTrue(back.queue.shuffle)
        XCTAssertEqual(back.queue.repeatMode, .one)
    }

    func testWhatIsKeptIsAProfilesOwnAndReadsBackFromTheSettings() throws {
        XCTAssertTrue(ProfileSettings.belongsToProfile(KeptQueue.key))
        let name = "QueueKeptTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertNil(KeptQueue.saved(in: defaults))
        var queue = PlayQueue()
        queue.play(songs("ab"), startAt: 1)
        queue.kept(at: 12).save(in: defaults)
        XCTAssertEqual(KeptQueue.saved(in: defaults), queue.kept(at: 12))
        // An order that isn't one: the list's own is used.
        var odd = queue.kept(at: 12)
        odd.order = [1, 1]
        XCTAssertEqual(PlayQueue.putBack(odd, from: Library(tracks: songs("ab"))).queue.order, [0, 1])
    }

    /// One that had played to its end is still at its end when the app is opened again: what's put
    /// in it then plays (2026-12-28).
    func testAQueueThatRanOutIsKeptSo() throws {
        let all = songs("ab")
        let library = Library(tracks: all)
        var queue = PlayQueue()
        queue.play(all, startAt: 1)
        XCTAssertFalse(PlayQueue.putBack(try again(queue.kept(at: 3)), from: library).queue.ranOut)
        XCTAssertNil(queue.advance(finished: true))
        XCTAssertTrue(PlayQueue.putBack(try again(queue.kept(at: 0)), from: library).queue.ranOut)
        // One kept by the version before reads as it was.
        var old = queue.kept(at: 0)
        old.ranOut = nil
        XCTAssertFalse(PlayQueue.putBack(try again(old), from: library).queue.ranOut)
        // Something put in since: there's more to come.
        _ = queue.queueNext(all[0])
        XCTAssertEqual(queue.advance()?.title, "a")
        XCTAssertFalse(PlayQueue.putBack(try again(queue.kept(at: 0)), from: library).queue.ranOut)
    }
}
