import XCTest

@testable import MusicOrganizerKit

/// Series read together, and a re-read that says what it said before (2026-11-14, the speed
/// work ported from the iPad): `SeriesProgress.learning` and `sameToShow`.
final class SeriesReadTogetherTests: XCTestCase {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    /// Episodes of a series, "<id>:<season>:<episode>", each out on its day.
    private func episodes(_ id: String, _ numbers: [(Int, Int, String)]) throws -> [MediaDetails.Video] {
        let list = numbers.map { season, episode, day in
            #"{"id":"\#(id):\#(season):\#(episode)","title":"E\#(episode)","season":\#(season),"episode":\#(episode),"released":"\#(day)T01:00:00.000Z"}"#
        }
        return try decoder.decode([MediaDetails.Video].self, from: Data(("[" + list.joined(separator: ",") + "]").utf8))
    }

    private func day(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text + "T12:00:00Z")!
    }

    /// Several series worked out on a copy come out exactly as they do one at a time: the
    /// same thing, off the main thread.
    func testSeriesReadTogetherSayTheSameAsOneAtATime() throws {
        let now = day("2026-11-14")
        var read: [(id: String, episodes: [MediaDetails.Video], listed: Bool)] = []
        for number in 1...3 {
            let id = "s\(number)"
            read.append(
                (
                    id: id,
                    episodes: try episodes(id, [(1, 1, "2026-10-01"), (1, 2, "2026-10-08"), (1, 3, "2026-10-15")]),
                    listed: number != 2
                ))
        }
        var done = Finished()
        done.mark("s1:1:1", watched: true, now: now)
        done.mark("s2:1:1", watched: true, now: now)

        var oneAtATime = SeriesProgress()
        for one in read {
            oneAtATime.learned(one.id, episodes: one.episodes, finished: done, now: now, listed: one.listed)
        }
        let together = SeriesProgress().learning(read, finished: done, now: now)
        XCTAssertEqual(together, oneAtATime)
        XCTAssertTrue(together.sameToShow(as: oneAtATime))
    }

    /// A series read again with the same episodes changes only when it was read, so the pages
    /// aren't drawn again for it; a new episode, or one watched since, is a real change.
    func testAReReadThatFindsNothingNewIsTheSameToShow() throws {
        let (first, later) = (day("2026-11-14"), day("2026-11-15"))
        let shown = try episodes("s", [(1, 1, "2026-10-01"), (1, 2, "2026-10-08")])
        var done = Finished()
        done.mark("s:1:1", watched: true, now: first)
        let before = SeriesProgress().learning([(id: "s", episodes: shown, listed: true)], finished: done, now: first)

        // The same episodes a day later: only its reading time differs.
        let again = before.learning([(id: "s", episodes: shown, listed: true)], finished: done, now: later)
        XCTAssertTrue(again.sameToShow(as: before))
        XCTAssertNotEqual(again, before)  // `read` moved on, which is why it's kept
        XCTAssertEqual(again.series["s"]?.read, later)

        // An episode out since: a real change, and the pages are drawn again for it.
        let withMore = try episodes("s", [(1, 1, "2026-10-01"), (1, 2, "2026-10-08"), (1, 3, "2026-11-01")])
        let fresh = before.learning([(id: "s", episodes: withMore, listed: true)], finished: done, now: later)
        XCTAssertFalse(fresh.sameToShow(as: before))

        // One watched since: a real change too.
        done.mark("s:1:2", watched: true, now: later)
        let caught = before.learning([(id: "s", episodes: shown, listed: true)], finished: done, now: later)
        XCTAssertFalse(caught.sameToShow(as: before))
    }

    /// A series the owner didn't have before is never "the same to show".
    func testASeriesNotThereBeforeIsAChange() throws {
        let now = day("2026-11-14")
        let one = try episodes("s1", [(1, 1, "2026-10-01")])
        let two = try episodes("s2", [(1, 1, "2026-10-01")])
        let before = SeriesProgress().learning([(id: "s1", episodes: one, listed: true)], finished: Finished(), now: now)
        let after = before.learning([(id: "s2", episodes: two, listed: true)], finished: Finished(), now: now)
        XCTAssertFalse(after.sameToShow(as: before))
        XCTAssertFalse(before.sameToShow(as: after))
    }

    /// The episodes in memory worked through again (2026-12-24): one out since they were read is new at
    /// once, and so is what's left of a series just begun; and it doesn't count as a reading.
    func testKeptEpisodesWorkedThroughAgainSayWhatsNewButArentAReading() throws {
        let (read, later) = (day("2026-11-14"), day("2026-11-15"))
        let kept = try episodes("s", [(1, 1, "2026-10-01"), (1, 2, "2026-10-08"), (1, 3, "2026-11-15"), (1, 4, "2026-11-22")])
        var done = Finished()
        done.mark("s:1:1", watched: true, now: read)
        done.mark("s:1:2", watched: true, now: read)
        let asked = [(id: "s", episodes: kept, listed: true)]
        let before = SeriesProgress().learning(asked, finished: done, now: read)
        XCTAssertEqual(before.newEpisodes("s", finished: done), [])

        // The next day the third is out: said, and still due when it was.
        let after = before.learning(asked, finished: done, now: later, reading: false)
        XCTAssertEqual(after.newEpisodes("s", finished: done), ["s:1:3"])
        XCTAssertFalse(after.sameToShow(as: before))
        XCTAssertEqual(after.series["s"]?.read, read)
        // Again: it says what it said, so nothing is drawn.
        XCTAssertTrue(after.learning(asked, finished: done, now: later, reading: false).sameToShow(as: after))

        // Followed and not begun, with nothing out since: none. Its first watched: the rest are new.
        let new = SeriesProgress().learning(asked, finished: Finished(), now: later, since: ["s": later])
        XCTAssertEqual(new.newEpisodes("s", finished: Finished()), [])
        var begun = Finished()
        begun.mark("s:1:1", watched: true, now: later)
        let on = new.learning(asked, finished: begun, now: later, since: ["s": later], reading: false)
        XCTAssertEqual(on.newEpisodes("s", finished: begun), ["s:1:2", "s:1:3"])

        // One never read stays due.
        let never = SeriesProgress().learning(asked, finished: done, now: later, reading: false)
        XCTAssertTrue(never.isDue("s", every: 6 * 3600, now: later))
    }

    /// Read afresh while the kept ones were being worked through: what was read stays.
    func testKeptEpisodesDontTakeThePlaceOfOnesReadMeanwhile() throws {
        let (first, later) = (day("2026-11-14"), day("2026-11-15"))
        let kept = try episodes("s", [(1, 1, "2026-10-01")])
        let list = Watchlist([MediaItem(
            id: "s", type: "series", name: "S", poster: nil, posterShape: "poster", year: nil, rating: nil, genres: [])])
        var done = Finished()
        done.mark("s:1:1", watched: true, now: first)
        let old = [(id: "s", episodes: kept, listed: true)]
        let before = SeriesProgress().learning(old, finished: done, now: first)
        let worked = before.learning(old, finished: done, now: later, reading: false)

        let fresh = try episodes("s", [(1, 1, "2026-10-01"), (1, 2, "2026-11-10")])
        var here = before.learning([(id: "s", episodes: fresh, listed: true)], finished: done, now: later)
        let read = here
        here.take(
            worked, read: old, from: before, finished: done, since: [:], finished: done, watchlist: list, now: later,
            reading: false)
        XCTAssertEqual(here, read)
        XCTAssertEqual(here.newEpisodes("s", finished: done), ["s:1:2"])
    }

    /// Read at five with an episode out at seven, and the app opened again at eight, with no episodes in
    /// memory: it's read again then, not at eleven.
    func testAnEpisodeOutSinceItWasReadIsKnownWithoutItsEpisodes() throws {
        let (read, later) = (day("2026-11-14"), day("2026-11-15"))
        let list = try episodes("s", [(1, 1, "2026-10-01"), (1, 2, "2026-11-15"), (1, 3, "2026-11-22")])
        let asked = [(id: "s", episodes: list, listed: true)]
        let before = SeriesProgress().learning(asked, finished: Finished(), now: read)
        XCTAssertFalse(before.hasOneOutSince("s", now: read))
        XCTAssertTrue(before.hasOneOutSince("s", now: later))
        XCTAssertFalse(before.hasOneOutSince("other", now: later))
        let after = before.learning(asked, finished: Finished(), now: later)
        XCTAssertFalse(after.hasOneOutSince("s", now: later))
        XCTAssertTrue(after.hasOneOutSince("s", now: day("2026-11-23")))
        // Kept for the next start; and one kept before this was noted says nothing.
        let known = try XCTUnwrap(before.series["s"])
        XCTAssertEqual(try JSONDecoder().decode(SeriesProgress.Known.self, from: JSONEncoder().encode(known)), known)
        let old = Data(#"{"latest":"s:1:1","read":0,"seen":"s:1:1"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(SeriesProgress.Known.self, from: old).next)
    }
}
