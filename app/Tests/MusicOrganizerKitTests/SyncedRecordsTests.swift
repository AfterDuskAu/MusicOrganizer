import XCTest

@testable import MusicOrganizerKit

/// What a paired device sent, added to a profile's records: one way, for the open profile and for one
/// that's put away (2026-12-24).
final class SyncedRecordsTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ minutes: Double) -> Date { day.addingTimeInterval(minutes * 60) }

    private func title(_ id: String, _ type: String = "movie") -> MediaItem {
        MediaItem(
            id: id, type: type, name: "Title \(id)", poster: nil, posterShape: "poster", year: nil, rating: nil,
            genres: [])
    }

    private func off(_ list: String, _ ids: String...) -> [WatchSync.TakenOff] {
        ids.map { WatchSync.TakenOff(id: $0, list: list, at: WatchSync.stamp(at(10))) }
    }

    /// On the Watchlist: a watched film, a series with an episode watched, a film that isn't, and one
    /// watched that's hearted too. Hearted: a watched film.
    private var records: SyncedRecords {
        var list = Watchlist()
        for item in [title("tt1"), title("tt2", "series"), title("tt3"), title("tt4")] { list.toggle(item, now: at(0)) }
        return SyncedRecords(
            watchlist: list,
            finished: Finished(["tt1": at(1), "tt2:1:1": at(1), "tt4": at(1), "tt5": at(1)]),
            favourites: MediaFavourites(
                [title("tt4"), title("tt5")], added: ["tt4": at(0), "tt5": at(0)], takenOffAt: [:]))
    }

    func testAWatchedTitleTakenOffByASyncKeepsItsName() {
        var mine = records
        let sent = WatchSync.State(
            takenOff: off("watchlist", "tt1", "tt2", "tt3", "tt4") + off("hearts", "tt5"), hearts: [])
        let change = mine.take(sent, now: at(20))
        XCTAssertEqual(mine.watchlist.items, [])
        XCTAssertEqual(mine.favourites.items.map(\.id), ["tt4"])
        // The film and the series watched, and the film whose heart went. Not the one that isn't
        // watched, nor the one its heart still knows.
        XCTAssertEqual(Set(mine.marked.items.map(\.id)), ["tt1", "tt2", "tt5"])
        XCTAssertEqual(mine.marked.items.first { $0.id == "tt2" }?.name, "Title tt2")
        XCTAssertEqual(change.parts, [.watchlist, .favourites, .marked])
        XCTAssertEqual(change.moved, ["tt1", "tt2", "tt3", "tt4"])
        // The heart taken off as well, later: nothing else knows it now.
        XCTAssertEqual(mine.take(WatchSync.State(takenOff: off("hearts", "tt4"), hearts: []), now: at(21)).parts, [.favourites, .marked])
        XCTAssertEqual(Set(mine.marked.items.map(\.id)), ["tt1", "tt2", "tt4", "tt5"])
    }

    func testOneTakenOffAndMarkedNotWatchedKeepsNoName() {
        var mine = records
        mine.take(WatchSync.State(takenOff: off("watchlist", "tt1", "tt2") + off("watched", "tt1")), now: at(20))
        XCTAssertEqual(mine.marked.items.map(\.id), ["tt2"])
        // Its episode marked Not Watched too: the name kept for it goes.
        mine.take(WatchSync.State(takenOff: off("watched", "tt2:1:1")), now: at(21))
        XCTAssertEqual(mine.marked.items, [])
    }

    func testOneWatchedElsewhereAndTakenOffHereKeepsTheNameItCameWith() {
        var mine = SyncedRecords()
        mine.watchlist.toggle(title("tt9"), now: at(0))
        mine.watchlist.toggle(title("tt9"), now: at(10))
        // Still on the device's Watchlist, put there before it was taken off here, and watched there.
        let sent = WatchSync.State(
            watchlist: [WatchSync.Title(title("tt9"), at: at(5)), WatchSync.Title(title("tt3"), at: at(5))],
            watched: [.init(id: "tt9", at: WatchSync.stamp(at(12)))])
        mine.take(sent, now: at(20))
        XCTAssertEqual(mine.watchlist.items.map(\.id), ["tt3"])
        XCTAssertEqual(mine.marked.items.map(\.id), ["tt9"])
        XCTAssertEqual(mine.take(sent, now: at(21)), SyncedRecords.Change())
    }

    private func scratch() throws -> UserDefaults {
        let name = "SyncedRecordsTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    func testAnImportsNameComesOnlyWithItsMark() throws {
        let (here, export) = (try scratch(), try scratch())
        // Marked Not Watched here since the export was made: a film, and one of a series' two episodes.
        var done = Finished()
        for id in ["tt1", "tt2:1:1"] {
            done.mark(id, watched: true, now: at(1))
            done.mark(id, watched: false, now: at(10))
        }
        done.save(in: here)
        MarkedTitles([title("tt8")]).save(in: here)
        // The export has both marked, a film nothing here has heard of, and a pasted series with no mark.
        Finished(["tt1": at(2), "tt2:1:1": at(2), "tt2:1:2": at(2), "tt3": at(2)]).save(in: export)
        MarkedTitles([title("tt1"), title("tt2", "series"), title("tt3"), title("tt4", "series"), title("tt8")])
            .save(in: export)
        SettingsCarrier.join(export, into: here, now: at(20))
        XCTAssertEqual(Finished.saved(in: here).map { Set($0.days.keys) }, ["tt2:1:2", "tt3"])
        XCTAssertEqual(MarkedTitles.saved(in: here).items.map(\.id), ["tt8", "tt2", "tt3", "tt4"])
    }

    func testASeriesAnImportPutsOnTheWatchlistIsReadAgain() throws {
        let (here, export) = (try scratch(), try scratch())
        var list = Watchlist()
        list.toggle(title("tt1", "series"), now: at(0))
        list.save(in: here)
        func known(_ id: String) -> SeriesProgress.Known {
            .init(latest: "\(id):1:9", caughtUp: nil, read: at(15), seen: "\(id):1:1")
        }
        SeriesProgress(["tt1": known("tt1"), "tt2": known("tt2"), "tt3": known("tt3")]).save(in: here)
        list.toggle(title("tt2", "series"), now: at(5))
        list.save(in: export)
        Finished(["tt3:1:9": at(5)]).save(in: export)
        SettingsCarrier.join(export, into: here, now: at(20))
        let progress = SeriesProgress.saved(in: here)
        XCTAssertTrue(progress.isDue("tt2", every: 21_600, now: at(20)))
        XCTAssertFalse(progress.isDue("tt1", every: 21_600, now: at(20)))  // on it already
        XCTAssertFalse(progress.isDue("tt3", every: 21_600, now: at(20)))  // not on it
        XCTAssertEqual(progress.series["tt3"]?.caughtUp, "tt3:1:9")  // its latest episode, watched there
        // The same again changes nothing: nothing is newly on it.
        var read = progress
        read.readAgain(["tt1"])
        read.save(in: here)
        SettingsCarrier.join(export, into: here, now: at(21))
        XCTAssertEqual(SeriesProgress.saved(in: here), read)
    }

    func testTheNamesFollowAnImportToo() throws {
        let (here, export) = (try scratch(), try scratch())
        records.watchlist.save(in: here)
        records.finished.save(in: here)
        records.favourites.save(in: here)
        MarkedTitles([title("tt8")]).save(in: here)
        var done = records.finished
        done.mark("tt8", watched: true, now: at(1))
        done.save(in: here)
        // Taken off the Watchlist, a heart and a mark taken off, all later than here.
        var list = Watchlist()
        list.toggle(title("tt1"), now: at(4))
        list.toggle(title("tt1"), now: at(5))
        list.save(in: export)
        var theirs = Finished()
        theirs.mark("tt8", watched: true, now: at(4))
        theirs.mark("tt8", watched: false, now: at(5))
        theirs.save(in: export)
        MediaFavourites([], added: [:], takenOffAt: ["tt5": at(5)]).save(in: export)
        SettingsCarrier.join(export, into: here, now: at(20))
        XCTAssertFalse(Watchlist.saved(in: here).contains(id: "tt1"))
        XCTAssertEqual(MediaFavourites.saved(in: here).items.map(\.id), ["tt4"])
        XCTAssertEqual(MarkedTitles.saved(in: here).items.map(\.id), ["tt1", "tt5"])
    }

    func testAPutAwayProfileComesOutAsAnOpenOne() throws {
        var open = records
        open.progress = SeriesProgress(["tt6": .init(latest: "tt6:1:9", caughtUp: nil, read: at(0), seen: "tt6:1:1")])
        open.history = WatchHistory([.watching(title("tt7"), episode: nil)])
        open.removals.remove("tt7", from: .continueWatching, now: at(0))
        open.thumbsDown.toggle(title("tt8"), now: at(0))
        var settings = PutAwayProfile(["accent": "blue"])
        settings.put(open)
        XCTAssertEqual(settings.settings["accent"] as? String, "blue")
        var read = settings
        XCTAssertEqual(read.records().records, open)

        let sent = WatchSync.State(
            watchlist: [WatchSync.Title(title("tt6", "series"), at: at(5))],
            watched: [.init(id: "tt6:1:9", at: WatchSync.stamp(at(5)))],
            thumbsDown: [WatchSync.Title(title("tt9"), at: at(5))],
            hidden: [.init(id: "tt6", list: "newEpisodes", at: WatchSync.stamp(at(5)))],
            takenOff: off("watchlist", "tt1") + off("hearts", "tt5") + off("watched", "tt4"), hearts: [])
        let change = open.take(sent, now: at(20))
        XCTAssertEqual(change.parts, [.watchlist, .finished, .progress, .thumbsDown, .favourites, .removals, .marked])
        XCTAssertEqual(open.progress.series["tt6"]?.caughtUp, "tt6:1:9")  // its latest episode, watched there
        var kept = try XCTUnwrap(settings.taking(sent, now: at(20)))
        XCTAssertEqual(kept.records().records, open)
        XCTAssertEqual(kept.settings["accent"] as? String, "blue")
        // The same again brings nothing: nothing to save, nothing to draw.
        XCTAssertNil(kept.taking(sent, now: at(21)))
        XCTAssertEqual(open.take(sent, now: at(21)), SyncedRecords.Change())
    }

    func testASeriesPutOnTheWatchlistByASyncIsReadAgain() {
        // Read a minute ago, and long over: not due for a week.
        var known = SeriesProgress.Known(latest: "tt6:1:9", caughtUp: nil, read: at(19), seen: "tt6:1:9")
        known.newest = at(-600_000)
        var mine = SyncedRecords(progress: SeriesProgress(["tt6": known, "tt7": known]))
        XCTAssertFalse(mine.progress.isDue("tt6", every: 6 * 3600, now: at(20)))
        let change = mine.take(
            WatchSync.State(watchlist: [WatchSync.Title(title("tt6", "series"), at: at(5))]), now: at(20))
        XCTAssertEqual(change.moved, ["tt6"])
        XCTAssertTrue(mine.progress.isDue("tt6", every: 6 * 3600, now: at(20)))
        XCTAssertFalse(mine.progress.isDue("tt7", every: 6 * 3600, now: at(20)))
    }

    /// A series on the Watchlist begun, or gone on with, on a device: its "+N" goes by the last episode
    /// watched, so it's read again, unless its episodes are in memory (the app works them through).
    func testASeriesGoneOnWithOnADeviceIsReadAgain() throws {
        var known = SeriesProgress.Known(latest: "x", caughtUp: nil, read: at(19), seen: "x")
        known.newest = at(-600_000)  // long over: not due for a week
        var mine = records  // tt2 is on its Watchlist, with its first episode watched
        mine.watchlist.toggle(title("tt6", "series"), now: at(0))
        mine.watchlist.toggle(title("tt7", "series"), now: at(0))
        mine.progress = SeriesProgress(["tt2": known, "tt6": known, "tt7": known, "tt8": known])
        var away = PutAwayProfile([:])
        away.put(mine)
        func due(_ records: SyncedRecords) -> Set<String> {
            Set(["tt2", "tt6", "tt7", "tt8"].filter { records.progress.isDue($0, every: 6 * 3600, now: at(20)) })
        }
        XCTAssertEqual(due(mine), [])

        // One marked Not Watched there, one begun there, and one that isn't on the Watchlist.
        let sent = WatchSync.State(
            watched: [.init(id: "tt6:1:1", at: WatchSync.stamp(at(5))), .init(id: "tt8:1:1", at: WatchSync.stamp(at(5)))],
            takenOff: off("watched", "tt2:1:1"))
        var open = mine
        XCTAssertEqual(open.take(sent, now: at(20)).goneOn, ["tt2", "tt6"])
        XCTAssertEqual(due(open), ["tt2", "tt6"])
        XCTAssertEqual(open.take(sent, now: at(21)).goneOn, [])  // the same again: nothing

        var kept = mine
        XCTAssertEqual(kept.take(sent, episodesKept: ["tt6"], now: at(20)).goneOn, ["tt2", "tt6"])
        XCTAssertEqual(due(kept), ["tt2"])

        // A profile that's put away: read when it's next opened.
        var opened = try XCTUnwrap(away.taking(sent, now: at(20)))
        XCTAssertEqual(due(opened.records().records), ["tt2", "tt6"])
    }

    func testARecordThatCantBeReadIsPutAsideAndNeverSavedOver() throws {
        var settings = PutAwayProfile([:])
        settings.put(records)
        var broken = settings.settings
        broken[WatchHistory.key] = Data("not a list".utf8)
        // Nothing to add: it's put aside all the same, and the rest stays as it was.
        let made = try XCTUnwrap(PutAwayProfile(broken).taking(WatchSync.State(), now: at(20)))
        XCTAssertNil(made.settings[WatchHistory.key])
        XCTAssertEqual(made.settings[WatchHistory.key + ".unreadable"] as? Data, Data("not a list".utf8))
        XCTAssertEqual(made.settings[Watchlist.key] as? Data, broken[Watchlist.key] as? Data)
        XCTAssertFalse(made.isSame(as: PutAwayProfile(broken)))
        XCTAssertTrue(PutAwayProfile(broken).isSame(as: PutAwayProfile(broken)))
    }
}
