import XCTest

@testable import MusicOrganizerKit

/// A title taken out of Home's Continue Watching or New Episodes (the owner, 2026-12-12: "maybe
/// we just add an option on holding down, to remove from the list, targeting continue watching,
/// new episodes", and of it reaching their other devices: "Yes, sync it").
final class RowRemovalsTests: XCTestCase {
    /// A moment on 12 December 2026, hours after midnight UTC.
    private func at(_ hours: Double) -> Date {
        Date(timeIntervalSince1970: 1_797_033_600 + hours * 3600)  // 2026-12-12T00:00:00Z
    }

    private func entry(_ id: String, at moment: Date, kind: WatchHistory.Entry.Kind = .movie) -> WatchHistory.Entry {
        let item = MediaItem(
            id: id, type: kind == .series ? "series" : "movie", name: "N \(id)", poster: nil,
            posterShape: "poster", year: nil, rating: nil, genres: [])
        var made = WatchHistory.Entry.watching(item)
        (made.seconds, made.length, made.at) = (600, 5400, moment)
        return made
    }

    func testTheMomentIsTheOneTheSyncUses() {
        XCTAssertEqual(WatchSync.stamp(at(0)), "2026-12-12T00:00:00Z")
    }

    // MARK: kept

    func testATitleIsTakenOutOfARowAndKept() throws {
        var removals = RowRemovals()
        XCTAssertNil(removals.removed("tt1", from: .continueWatching))
        removals.remove("tt1", from: .continueWatching, now: at(1))
        removals.remove("tt1", from: .newEpisodes, now: at(2))
        removals.remove("tt2", from: .newEpisodes, now: at(3))
        // One line a title and a row.
        XCTAssertEqual(removals.count, 3)
        XCTAssertEqual(removals.removed("tt1", from: .continueWatching), at(1))
        XCTAssertNil(removals.removed("tt2", from: .continueWatching))
        // The newest first.
        XCTAssertEqual(removals.all.map(\.id), ["tt2", "tt1", "tt1"])
        // Taken out again, the later time; an earlier one never takes its place.
        removals.remove("tt1", from: .continueWatching, now: at(5))
        removals.remove("tt1", from: .continueWatching, now: at(4))
        XCTAssertEqual(removals.removed("tt1", from: .continueWatching), at(5))

        let name = "row-removals-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(RowRemovals.saved(in: defaults), RowRemovals())
        removals.save(in: defaults)
        XCTAssertEqual(RowRemovals.saved(in: defaults), removals)
        // A profile's own record, put away when the profile is switched, and in an export's.
        XCTAssertTrue(SettingsCarrier.records.contains(RowRemovals.key))
        XCTAssertTrue(ProfileSettings.belongsToProfile(RowRemovals.key))
    }

    func testOnlyTheNewestAreKeptPastTheMost() {
        let many = (0..<(RowRemovals.most + 5)).map {
            RowRemovals.Removal(id: "tt\($0)", list: .newEpisodes, at: at(-Double($0)))
        }
        let removals = RowRemovals(many)
        XCTAssertEqual(removals.count, RowRemovals.most)
        XCTAssertNotNil(removals.removed("tt0", from: .newEpisodes))
        XCTAssertNil(removals.removed("tt\(RowRemovals.most)", from: .newEpisodes))
        // One older than every one kept is cut at once: nothing changed.
        var full = removals
        XCTAssertFalse(full.add([RowRemovals.Removal(id: "tt-old", list: .newEpisodes, at: at(-100_000))]))
        XCTAssertEqual(full, removals)
        XCTAssertTrue(full.add([RowRemovals.Removal(id: "tt-new", list: .newEpisodes, at: at(1))]))
        XCTAssertEqual(full.count, RowRemovals.most)
    }

    // MARK: when a removal ends

    func testContinueWatchingHasItBackOnceItsPlayedAfter() {
        var removals = RowRemovals()
        let film = entry("tt1", at: at(1))
        XCTAssertFalse(removals.hides(film))
        removals.remove("tt1", from: .continueWatching, now: at(2))
        XCTAssertTrue(removals.hides(film))
        // At the same moment (the sync writes whole seconds): still out.
        XCTAssertTrue(removals.hides(entry("tt1", at: at(2))))
        // Played after it, here or on a device: back.
        XCTAssertFalse(removals.hides(entry("tt1", at: at(2.01))))
        // Only that row: New Episodes is as it was.
        XCTAssertFalse(removals.hidesNewEpisodes(of: "tt1", newestOut: at(-100)))
        // A series is the same, by its own id.
        removals.remove("tt5", from: .continueWatching, now: at(3))
        XCTAssertTrue(removals.hides(entry("tt5", at: at(2.5), kind: .series)))
    }

    func testNewEpisodesHasItBackOnceAnEpisodeComesOutOnALaterDay() {
        var removals = RowRemovals()
        removals.remove("tt7", from: .newEpisodes, now: at(10))  // 12 Dec, 10:00 UTC
        XCTAssertTrue(removals.hidesNewEpisodes(of: "tt7", newestOut: at(-24 * 30)))  // a month before
        XCTAssertTrue(removals.hidesNewEpisodes(of: "tt7", newestOut: at(0)))  // that day
        XCTAssertTrue(removals.hidesNewEpisodes(of: "tt7", newestOut: at(23.9)))  // later that day
        XCTAssertTrue(removals.hidesNewEpisodes(of: "tt7", newestOut: nil))
        XCTAssertFalse(removals.hidesNewEpisodes(of: "tt7", newestOut: at(24)))  // 13 Dec
        XCTAssertFalse(removals.hidesNewEpisodes(of: "tt8", newestOut: at(0)))  // another series
        XCTAssertEqual(RowRemovals.dayAfter(at(23.99)), at(24))
        XCTAssertEqual(RowRemovals.dayAfter(at(0)), at(24))
    }

    /// Account C's VisionQuest (2026-12-12): its eighth episode, out on 11 November, was new
    /// after a forty-six-second sample. Taken out, it stays out until the next one comes out.
    func testASeriesWithANewEpisodeStaysOutUntilTheNextComesOut() throws {
        let format = ISO8601DateFormatter()
        func episodes(_ days: [Double]) throws -> [MediaDetails.Video] {
            let list = days.enumerated().map { place, day in
                let number = place + 1
                return #"{"id":"tt9:1:\#(number)","title":"E\#(number)","season":1,"episode":\#(number),"released":"\#(format.string(from: at(day * 24)))"}"#
            }
            return try JSONDecoder().decode(
                [MediaDetails.Video].self, from: Data(("[" + list.joined(separator: ",") + "]").utf8))
        }
        let finished = Finished()
        var progress = SeriesProgress()
        // On the Watchlist since before the eighth, not begun (2026-12-20: only a series on it has
        // new episodes). Read with seven out (the seventh a week before the eighth), then the eighth.
        let since = at(-37 * 24)
        progress.learned(
            "tt9", episodes: try episodes([-45, -44, -43, -42, -41, -40, -38]), finished: finished, now: since,
            listed: true, since: since)
        progress.learned(
            "tt9", episodes: try episodes([-45, -44, -43, -42, -41, -40, -38, -31]), finished: finished, now: at(0),
            listed: true, since: since)
        XCTAssertEqual(progress.newEpisodes("tt9", finished: finished), ["tt9:1:8"])
        var removals = RowRemovals()
        removals.remove("tt9", from: .newEpisodes, now: at(10))
        XCTAssertTrue(removals.hidesNewEpisodes(of: "tt9", newestOut: progress.newSince("tt9")))
        // Read again a week later with a ninth: back, with both.
        progress.learned(
            "tt9", episodes: try episodes([-45, -44, -43, -42, -41, -40, -38, -31, 6]), finished: finished,
            now: at(7 * 24), listed: true, since: since)
        XCTAssertEqual(progress.newEpisodes("tt9", finished: finished), ["tt9:1:8", "tt9:1:9"])
        XCTAssertFalse(removals.hidesNewEpisodes(of: "tt9", newestOut: progress.newSince("tt9")))
    }

    // MARK: the sync

    func testRemovalsTravelWithTheWatchingAndOnlyEverAdd() throws {
        var mine = RowRemovals()
        mine.remove("tt1", from: .continueWatching, now: at(5))
        mine.remove("tt2", from: .newEpisodes, now: at(1))
        let given = WatchSync.state(
            watchlist: Watchlist(), finished: Finished(), history: WatchHistory(), removals: mine)
        XCTAssertEqual(
            given.hidden,
            [WatchSync.Hidden(id: "tt1", list: "continueWatching", at: "2026-12-12T05:00:00Z"),
             WatchSync.Hidden(id: "tt2", list: "newEpisodes", at: "2026-12-12T01:00:00Z")])
        // As JSON, a fifth list, `hidden`, of id, list and at.
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(given)) as? [String: Any])
        let lines = try XCTUnwrap(object["hidden"] as? [[String: String]])
        XCTAssertEqual(lines.first, ["id": "tt1", "list": "continueWatching", "at": "2026-12-12T05:00:00Z"])

        // What a device sent: an earlier one for tt1 changes nothing, a later one for tt2 is
        // kept, a new one is added, and a row or a time this app can't read is left alone.
        let sent = WatchSync.State(hidden: [
            .init(id: "tt1", list: "continueWatching", at: "2026-12-12T04:00:00Z"),
            .init(id: "tt2", list: "newEpisodes", at: "2026-12-12T03:00:00Z"),
            .init(id: "tt3", list: "continueWatching", at: "2026-12-12T02:00:00Z"),
            .init(id: "tt4", list: "aRowToCome", at: "2026-12-12T02:00:00Z"),
            .init(id: "tt5", list: "newEpisodes", at: "yesterday"),
            // Recently Watched is a row of its own since 2026-12-23.
            .init(id: "tt6", list: "recentlyWatched", at: "2026-12-12T02:00:00Z"),
        ])
        var merged = mine
        XCTAssertTrue(WatchSync.mergeHidden(sent, into: &merged))
        XCTAssertEqual(merged.removed("tt1", from: .continueWatching), at(5))
        XCTAssertEqual(merged.removed("tt2", from: .newEpisodes), at(3))
        XCTAssertEqual(merged.removed("tt3", from: .continueWatching), at(2))
        XCTAssertEqual(merged.removed("tt6", from: .recentlyWatched), at(2))
        XCTAssertEqual(merged.count, 4)
        // The same again: nothing changes. One sent with none never takes one away.
        XCTAssertFalse(WatchSync.mergeHidden(sent, into: &merged))
        XCTAssertFalse(WatchSync.mergeHidden(WatchSync.State(hidden: []), into: &merged))
        XCTAssertEqual(merged.count, 4)

        // A device or an engine from before sends no `hidden`: read, it's nil, and adds nothing.
        let old = try JSONDecoder().decode(
            WatchSync.State.self, from: Data(#"{"watchlist":[],"watched":[],"progress":[]}"#.utf8))
        XCTAssertNil(old.hidden)
        XCTAssertFalse(WatchSync.mergeHidden(old, into: &merged))
        // And a removal touches nothing else of the watching.
        var (list, done, places) = (Watchlist(), Finished(), WatchHistory())
        XCTAssertFalse(WatchSync.merge(sent, into: &list, finished: &done, history: &places))
    }

    func testATitleTakenOutOfRecentlyWatchedIsBackOncePlayedAgainAndTravels() throws {
        let removedAt = Date(timeIntervalSince1970: 1_800_000_000)
        var removals = RowRemovals()
        removals.remove("tt1", from: .recentlyWatched, now: removedAt)
        let before = WatchHistory.Entry(id: "tt1", kind: .movie, name: "A Film", at: removedAt.addingTimeInterval(-60))
        let after = WatchHistory.Entry(id: "tt1", kind: .movie, name: "A Film", at: removedAt.addingTimeInterval(60))
        XCTAssertTrue(removals.hides(before, from: .recentlyWatched))
        XCTAssertFalse(removals.hides(after, from: .recentlyWatched))
        XCTAssertFalse(removals.hides(before))  // Continue Watching is its own row
        // It travels as the sync's third list, and comes back in.
        let state = WatchSync.state(watchlist: Watchlist(), finished: Finished(), history: WatchHistory(), removals: removals)
        XCTAssertEqual(state.hidden?.map(\.list), ["recentlyWatched"])
        var there = RowRemovals()
        XCTAssertTrue(WatchSync.mergeHidden(state, into: &there))
        XCTAssertEqual(there.removed("tt1", from: .recentlyWatched)?.timeIntervalSince1970, removedAt.timeIntervalSince1970)
    }
}
