import XCTest

@testable import MusicOrganizerKit

/// Taking things off travels with the sync (2026-12-20, the owner: "yes, taking things off
/// watchlist affect other devices"; and "Yes, all three": the Watchlist, Mark as Not Watched and
/// a thumbs down taken off). The newer word wins, both ways. The paired video apps have the same
/// tests, by the same names.
final class TakenOffTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    private func title(_ id: String, _ type: String = "series") -> MediaItem {
        MediaItem(
            id: id, type: type, name: "Title \(id)", poster: nil, posterShape: "poster", year: nil, rating: nil,
            genres: [])
    }

    private func line(_ id: String, _ list: String, _ minutes: Double) -> WatchSync.TakenOff {
        WatchSync.TakenOff(id: id, list: list, at: WatchSync.stamp(at(minutes)))
    }

    private func merge(_ sent: WatchSync.State, _ list: inout Watchlist, _ done: inout Finished) -> Bool {
        var history = WatchHistory()
        return WatchSync.merge(sent, into: &list, finished: &done, history: &history, now: at(1000))
    }

    // MARK: the Watchlist

    private func titled(_ items: [(String, Double?)]) -> [(item: MediaItem, at: Date?)] {
        items.map { (title($0.0), $0.1.map(at)) }
    }

    /// 2026-12-23 (the second audit): one put on another device went after everything else here.
    /// The rule, the same on every device: before the first title that's older or has no time,
    /// after any of the same time; one with no time after the timed ones.
    func testAnArrivingTitleGoesInByWhenItWasPutOn() {
        var list = Watchlist()
        list.toggle(title("tt-old"), now: at(10))
        list.toggle(title("tt-mid"), now: at(20))
        list.toggle(title("tt-new"), now: at(30))
        _ = list.take(titled([("tt-untimed-before", nil)]), takenOff: [:])  // an older device's, no time
        XCTAssertEqual(list.items.map(\.id), ["tt-new", "tt-mid", "tt-old", "tt-untimed-before"])
        var done = Finished()
        let sent = WatchSync.State(watchlist: [
            WatchSync.Title(title("tt-there"), at: at(25)),  // between new and mid
            WatchSync.Title(title("tt-tie"), at: at(20)),  // the same time as mid: after it
            WatchSync.Title(title("tt-newest"), at: at(40)),  // before everything
            WatchSync.Title(title("tt-oldest"), at: at(1)),  // after old, before the untimed
            WatchSync.Title(title("tt-untimed"), at: nil),  // after the timed: at the end
        ])
        XCTAssertTrue(merge(sent, &list, &done))
        XCTAssertEqual(
            list.items.map(\.id),
            ["tt-newest", "tt-new", "tt-there", "tt-mid", "tt-tie", "tt-old", "tt-oldest", "tt-untimed-before",
             "tt-untimed"])  // fmt: skip
        // A pasted list there, put on at one moment, keeps its order here.
        _ = list.take(titled([("tt-p1", 50), ("tt-p2", 50), ("tt-p3", 50)]), takenOff: [:])
        XCTAssertEqual(Array(list.items.map(\.id).prefix(4)), ["tt-p1", "tt-p2", "tt-p3", "tt-newest"])
        // Weighed to the second, as the sync sends times: 30.4 s after "new" is the same second.
        _ = list.take([(title("tt-same-second"), at(30).addingTimeInterval(0.4))], takenOff: [:])
        let ids = list.items.map(\.id)
        XCTAssertEqual(ids.firstIndex(of: "tt-same-second"), ids.firstIndex(of: "tt-new").map { $0 + 1 })
    }

    func testTwoListsComeOutInTheSameOrderOnBothSides() {
        var here = Watchlist()
        here.toggle(title("tt-a"), now: at(10))
        here.toggle(title("tt-here"), now: at(30))
        var there = Watchlist()
        there.toggle(title("tt-a"), now: at(10))
        there.toggle(title("tt-there"), now: at(20))
        var (doneHere, doneThere) = (Finished(), Finished())
        let fromHere = WatchSync.state(watchlist: here, finished: doneHere, history: WatchHistory())
        let fromThere = WatchSync.state(watchlist: there, finished: doneThere, history: WatchHistory())
        _ = merge(fromThere, &here, &doneHere)
        _ = merge(fromHere, &there, &doneThere)
        XCTAssertEqual(here.items.map(\.id), ["tt-here", "tt-there", "tt-a"])
        XCTAssertEqual(there.items.map(\.id), here.items.map(\.id))
        // And again after a second sync: nothing moves.
        _ = merge(WatchSync.state(watchlist: there, finished: doneThere, history: WatchHistory()), &here, &doneHere)
        XCTAssertEqual(there.items.map(\.id), here.items.map(\.id))
    }

    func testAListThatLandedAtTheBottomIsPutInThatOrderOnce() {
        // As kept before the rule: two from before 20 December (no time) first, and a title from
        // another device at the bottom.
        var list = Watchlist(
            [title("tt-u1"), title("tt-u2"), title("tt-mine"), title("tt-came")],
            added: ["tt-mine": at(10), "tt-came": at(20)])
        XCTAssertTrue(list.putInOrder())
        XCTAssertEqual(list.items.map(\.id), ["tt-came", "tt-mine", "tt-u1", "tt-u2"])
        XCTAssertFalse(list.putInOrder())  // once: the order is kept from then on
    }

    func testATakeOffThereLaterThanItWasPutOnHereTakesItOff() {
        var list = Watchlist()
        list.toggle(title("tt1"), now: at(10))
        var done = Finished()
        // Taken off there before it was put on here: it stays.
        XCTAssertFalse(merge(WatchSync.State(takenOff: [line("tt1", "watchlist", 5)]), &list, &done))
        XCTAssertTrue(list.contains(id: "tt1"))
        // At the same moment: the title wins.
        XCTAssertFalse(merge(WatchSync.State(takenOff: [line("tt1", "watchlist", 10)]), &list, &done))
        XCTAssertTrue(list.contains(id: "tt1"))
        // Taken off there after: it goes here too, and the take-off is kept, to carry on.
        XCTAssertTrue(merge(WatchSync.State(takenOff: [line("tt1", "watchlist", 20)]), &list, &done))
        XCTAssertFalse(list.contains(id: "tt1"))
        XCTAssertEqual(list.takenOffAt["tt1"], at(20))
        let sent = WatchSync.state(watchlist: list, finished: done, history: WatchHistory())
        XCTAssertEqual(sent.takenOff, [line("tt1", "watchlist", 20)])
        XCTAssertTrue(sent.watchlist.isEmpty)
        // One for a title that isn't here is kept too, so it reaches the devices that have it.
        XCTAssertTrue(merge(WatchSync.State(takenOff: [line("tt2", "watchlist", 21)]), &list, &done))
        XCTAssertEqual(list.takenOffAt["tt2"], at(21))
        XCTAssertFalse(merge(WatchSync.State(takenOff: [line("tt2", "watchlist", 21)]), &list, &done))
    }

    func testATitleThereIsntTakenIfItWasTakenOffHereLater() {
        var list = Watchlist([title("tt1")])
        list.toggle(title("tt1"), now: at(20))  // taken off here
        var done = Finished()
        let older = WatchSync.State(watchlist: [WatchSync.Title(title("tt1"), at: at(10))])
        XCTAssertFalse(merge(older, &list, &done))
        XCTAssertFalse(list.contains(id: "tt1"))
        // With no time: older than any take-off.
        XCTAssertFalse(merge(WatchSync.State(watchlist: [WatchSync.Title(title("tt1"))]), &list, &done))
        XCTAssertFalse(list.contains(id: "tt1"))
        // Put on there after it was taken off here: taken, and the take-off here forgotten.
        let newer = WatchSync.State(watchlist: [WatchSync.Title(title("tt1"), at: at(30))])
        XCTAssertTrue(merge(newer, &list, &done))
        XCTAssertTrue(list.contains(id: "tt1"))
        XCTAssertEqual(list.added["tt1"], at(30))
        XCTAssertNil(list.takenOffAt["tt1"])
    }

    func testOneOnTheListWithNoTimeIsOlderThanAnyTakeOff() {
        // On the list from before 2026-12-20: no time it was put on, and its first-seen time here
        // never counts against a take-off (the iPad's amendment, the same day).
        var list = Watchlist([title("tt1")])
        list.seeFirst(now: at(100))
        var done = Finished()
        XCTAssertTrue(merge(WatchSync.State(takenOff: [line("tt1", "watchlist", 1)]), &list, &done))
        XCTAssertFalse(list.contains(id: "tt1"))
        XCTAssertNil(list.since("tt1"))
    }

    func testOnBothSidesTheLaterTimeIsKept() {
        var list = Watchlist()
        list.toggle(title("tt1"), now: at(10))
        var done = Finished()
        XCTAssertTrue(merge(WatchSync.State(watchlist: [WatchSync.Title(title("tt1"), at: at(15))]), &list, &done))
        XCTAssertEqual(list.added["tt1"], at(15))
        XCTAssertFalse(merge(WatchSync.State(watchlist: [WatchSync.Title(title("tt1"), at: at(12))]), &list, &done))
        XCTAssertEqual(list.added["tt1"], at(15))
        XCTAssertEqual(list.items.count, 1)
        // A real time that arrives for one with only a first-seen time here is taken in its place.
        var old = Watchlist([title("tt2")])
        old.seeFirst(now: at(500))
        XCTAssertTrue(merge(WatchSync.State(watchlist: [WatchSync.Title(title("tt2"), at: at(40))]), &old, &done))
        XCTAssertEqual(old.added["tt2"], at(40))
        XCTAssertNil(old.firstSeen["tt2"])
        XCTAssertEqual(old.since("tt2"), at(40))
    }

    func testPuttingItBackGivesItANewerTimeAndClearsTheTakeOff() {
        var list = Watchlist()
        list.toggle(title("tt1"), now: at(10))
        list.toggle(title("tt1"), now: at(20))
        XCTAssertEqual(list.takenOffAt["tt1"], at(20))
        list.toggle(title("tt1"), now: at(30))
        XCTAssertNil(list.takenOffAt["tt1"])
        let sent = WatchSync.state(watchlist: list, finished: Finished(), history: WatchHistory())
        XCTAssertEqual(sent.watchlist.map(\.at), [WatchSync.stamp(at(30))])
        XCTAssertEqual(sent.takenOff, [])
        // Put back from a pasted list too.
        list.toggle(title("tt1"), now: at(40))
        list.put([title("tt1")], now: at(50))
        XCTAssertEqual(list.added["tt1"], at(50))
        XCTAssertNil(list.takenOffAt["tt1"])
    }

    func testATakeOffKeptFromBeforeStaysHereAndIsNeverSent() {
        // Taken off before take-offs travelled: no time.
        let list = Watchlist([], takenOff: ["tt1"])
        let done = Finished([:], unmarked: ["tt1:1:1"])
        let down = ThumbsDown([], takenOff: ["tt2"])
        let sent = WatchSync.state(watchlist: list, finished: done, history: WatchHistory(), thumbsDown: down)
        XCTAssertEqual(sent.takenOff, [])
        // It still keeps the title from coming back, as before.
        var here = list
        var doneHere = done
        let back = WatchSync.State(
            watchlist: [WatchSync.Title(title("tt1"), at: at(30))],
            watched: [WatchSync.Watched(id: "tt1:1:1", at: WatchSync.stamp(at(30)))])
        XCTAssertFalse(merge(back, &here, &doneHere))
        XCTAssertFalse(here.contains(id: "tt1"))
        XCTAssertFalse(doneHere.contains("tt1:1:1"))
    }

    // MARK: Mark as Not Watched

    func testNotWatchedTravelsAndTheNewerWordWins() {
        var done = Finished()
        done.mark("tt9", watched: true, now: at(10))
        done.mark("tt9", watched: false, now: at(20))
        let sent = WatchSync.state(watchlist: Watchlist(), finished: done, history: WatchHistory())
        XCTAssertEqual(sent.takenOff, [line("tt9", "watched", 20)])
        XCTAssertTrue(sent.watched.isEmpty)
        // Watched there before that: not marked here.
        var list = Watchlist()
        let older = WatchSync.State(watched: [WatchSync.Watched(id: "tt9", at: WatchSync.stamp(at(15)))])
        XCTAssertFalse(merge(older, &list, &done))
        XCTAssertFalse(done.contains("tt9"))
        // Watched there after: watched here, and the take-off forgotten.
        let newer = WatchSync.State(watched: [WatchSync.Watched(id: "tt9", at: WatchSync.stamp(at(25)))])
        XCTAssertTrue(merge(newer, &list, &done))
        XCTAssertEqual(done.day(of: "tt9"), at(25))
        XCTAssertNil(done.unmarkedAt["tt9"])
    }

    func testNotWatchedThereUnmarksItHere() {
        var done = Finished()
        done.mark("tt9", watched: true, now: at(10))
        var list = Watchlist()
        // Marked Not Watched there before it was watched here: it stays watched.
        XCTAssertFalse(merge(WatchSync.State(takenOff: [line("tt9", "watched", 5)]), &list, &done))
        XCTAssertTrue(done.contains("tt9"))
        // After: unmarked here, and kept, to carry on.
        XCTAssertTrue(merge(WatchSync.State(takenOff: [line("tt9", "watched", 20)]), &list, &done))
        XCTAssertFalse(done.contains("tt9"))
        XCTAssertEqual(done.unmarkedAt["tt9"], at(20))
        // One not watched here is kept too, so it reaches the devices that have it.
        XCTAssertTrue(merge(WatchSync.State(takenOff: [line("tt8", "watched", 21)]), &list, &done))
        XCTAssertEqual(done.unmarkedAt["tt8"], at(21))
        // The same again: nothing changes.
        XCTAssertFalse(merge(WatchSync.State(takenOff: [line("tt8", "watched", 21)]), &list, &done))
    }

    func testWatchedOnBothSidesTheLaterTimeIsKept() {
        // Watched here at 10; another device unmarked it at 20 and watched it again at 30. Its
        // watching (30) comes here first, then a third device passes on the take-off (20) it had
        // kept: the film stays watched, because the later time was kept.
        var done = Finished()
        done.mark("tt9", watched: true, now: at(10))
        var list = Watchlist()
        let again = WatchSync.State(watched: [WatchSync.Watched(id: "tt9", at: WatchSync.stamp(at(30)))])
        XCTAssertTrue(merge(again, &list, &done))
        XCTAssertEqual(done.day(of: "tt9"), at(30))
        XCTAssertFalse(merge(WatchSync.State(takenOff: [line("tt9", "watched", 20)]), &list, &done))
        XCTAssertTrue(done.contains("tt9"))
        // An earlier time changes nothing.
        let earlier = WatchSync.State(watched: [WatchSync.Watched(id: "tt9", at: WatchSync.stamp(at(12)))])
        XCTAssertFalse(merge(earlier, &list, &done))
        XCTAssertEqual(done.day(of: "tt9"), at(30))
    }

    func testTimesAreWeighedToTheSecondAsTheSyncSendsThem() {
        // Taken off here at a fraction past a second; put on there in the same second, sent
        // without the fraction: a tie, so the title wins here as it does there.
        var list = Watchlist([title("tt1")])
        list.toggle(title("tt1"), now: at(10).addingTimeInterval(0.3))
        var done = Finished()
        let same = WatchSync.State(watchlist: [WatchSync.Title(title("tt1"), at: at(10).addingTimeInterval(0.9))])
        XCTAssertTrue(merge(same, &list, &done))
        XCTAssertTrue(list.contains(id: "tt1"))
        // Put on here at a fraction past a second, taken off there in the same second: it stays.
        var other = Watchlist()
        other.toggle(title("tt2"), now: at(20).addingTimeInterval(0.3))
        XCTAssertFalse(merge(WatchSync.State(takenOff: [line("tt2", "watchlist", 20)]), &other, &done))
        XCTAssertTrue(other.contains(id: "tt2"))
        // Watched here a fraction past a second, Not Watched there in that second: still watched.
        done.mark("tt3", watched: true, now: at(30).addingTimeInterval(0.6))
        XCTAssertFalse(merge(WatchSync.State(takenOff: [line("tt3", "watched", 30)]), &other, &done))
        XCTAssertTrue(done.contains("tt3"))
    }

    func testAnImportNeverPutsBackATitleTakenOffHere() {
        // An import's titles say no time: older than any take-off, so one taken off here stays
        // off (else it would be on the list and sent as taken off at once).
        var list = Watchlist([title("tt1")])
        list.toggle(title("tt1"), now: at(10))
        XCTAssertEqual(list.add([title("tt1"), title("tt2")]), 1)
        XCTAssertFalse(list.contains(id: "tt1"))
        XCTAssertTrue(list.contains(id: "tt2"))
        XCTAssertEqual(list.takenOffAt["tt1"], at(10))
    }

    func testASeriesCardsNotWatchedIsALineAnEpisode() {
        var done = Finished()
        var progress = SeriesProgress()
        let episodes = ["tt5:1:1", "tt5:1:2", "tt5:1:3"]
        progress.marked(episodes, watched: true, of: "tt5", in: &done, now: at(10))
        progress.marked(episodes, watched: false, of: "tt5", in: &done, now: at(20))
        let sent = WatchSync.state(watchlist: Watchlist(), finished: done, history: WatchHistory())
        XCTAssertEqual(Set(sent.takenOff ?? []), Set(episodes.map { line($0, "watched", 20) }))
        XCTAssertTrue(sent.watched.isEmpty)
        // On another device that has them watched, they're unmarked.
        var other = Finished()
        progress.marked(episodes, watched: true, of: "tt5", in: &other, now: at(15))
        var list = Watchlist()
        XCTAssertTrue(merge(sent, &list, &other))
        XCTAssertTrue(episodes.allSatisfy { !other.contains($0) })
    }

    // MARK: a thumbs down

    func testAThumbsDownTakenOffTravels() {
        var down = ThumbsDown()
        down.toggle(title("tt3"), now: at(10))
        // Taken off there after it was given here: taken off here.
        let sent = WatchSync.State(takenOff: [line("tt3", "thumbsDown", 20)])
        XCTAssertTrue(WatchSync.mergeThumbsDown(sent, into: &down, hearted: MediaFavourites(), now: at(1000)))
        XCTAssertFalse(down.contains("tt3"))
        XCTAssertEqual(down.takenOffAt["tt3"], at(20))
        // Given there before that: not taken.
        let older = WatchSync.State(thumbsDown: [WatchSync.Title(title("tt3"), at: at(15))])
        XCTAssertFalse(WatchSync.mergeThumbsDown(older, into: &down, hearted: MediaFavourites(), now: at(1000)))
        XCTAssertFalse(down.contains("tt3"))
        // A heart given here takes it off, and that travels too.
        var mine = ThumbsDown()
        mine.toggle(title("tt4"), now: at(10))
        mine.remove("tt4", now: at(30))
        let out = WatchSync.state(
            watchlist: Watchlist(), finished: Finished(), history: WatchHistory(), thumbsDown: mine)
        XCTAssertEqual(out.takenOff, [line("tt4", "thumbsDown", 30)])
        XCTAssertEqual(out.thumbsDown, [])
    }

    func testAThumbsDownForATitleHeartedHereStillIsntTaken() {
        var down = ThumbsDown()
        let hearts = MediaFavourites([title("tt3")])
        let sent = WatchSync.State(thumbsDown: [WatchSync.Title(title("tt3"), at: at(50))])
        XCTAssertFalse(WatchSync.mergeThumbsDown(sent, into: &down, hearted: hearts, now: at(1000)))
        XCTAssertFalse(down.contains("tt3"))
        XCTAssertNil(down.takenOffAt["tt3"])
    }

    // MARK: the shape, the records

    func testTheShape() throws {
        var list = Watchlist()
        list.toggle(title("tt1"), now: at(10))
        list.toggle(title("tt2"), now: at(11))
        list.toggle(title("tt2"), now: at(12))
        let sent = WatchSync.state(watchlist: list, finished: Finished(), history: WatchHistory())
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(sent)) as? [String: Any])
        let titles = try XCTUnwrap(json["watchlist"] as? [[String: Any]])
        XCTAssertEqual(titles.first?["at"] as? String, WatchSync.stamp(at(10)))
        let off = try XCTUnwrap(json["takenOff"] as? [[String: Any]])
        XCTAssertEqual(off.count, 1)
        XCTAssertEqual(Set(off[0].keys), ["id", "list", "at"])
        XCTAssertEqual(off[0]["list"] as? String, "watchlist")
        // A list this app doesn't know, or a time that can't be read, is left out.
        let read = try JSONDecoder().decode(
            WatchSync.State.self,
            from: Data(
                """
                {"watchlist": [], "watched": [], "progress": [],
                 "takenOff": [{"id": "tt1", "list": "music", "at": "2027-01-15T08:00:00Z"},
                              {"id": "tt1", "list": "watchlist", "at": "soon"}]}
                """.utf8))
        var here = list
        var done = Finished()
        XCTAssertFalse(merge(read, &here, &done))
        XCTAssertTrue(here.contains(id: "tt1"))
        // The newest first, at most `TakenOff.most`.
        var many = Finished()
        for number in 0..<(TakenOff.most + 5) { many.mark("e\(number)", watched: false, now: at(Double(number))) }
        let lines = WatchSync.state(watchlist: Watchlist(), finished: many, history: WatchHistory()).takenOff ?? []
        XCTAssertEqual(lines.count, TakenOff.most)
        XCTAssertEqual(lines.first?.id, "e\(TakenOff.most + 4)")
    }

    /// 2026-12-24 (a reader): the newest of any kind were sent, so a few long series marked Not
    /// Watched pushed out a heart taken off before them, and every other device kept that heart.
    func testManyEpisodesMarkedNotWatchedNeverPushOutAHeartTakenOff() throws {
        var hearts = MediaFavourites()
        let film = title("tt-h", "movie")
        hearts.toggle(film, now: at(1))
        hearts.toggle(film, now: at(2))
        var many = Finished()
        for number in 0..<TakenOff.most { many.mark("e\(number)", watched: false, now: at(Double(number + 10))) }
        let lines = try XCTUnwrap(
            WatchSync.state(watchlist: Watchlist(), finished: many, history: WatchHistory(), hearts: hearts).takenOff)
        XCTAssertEqual(lines.count, TakenOff.most)
        XCTAssertEqual(lines.last?.id, "tt-h")
        XCTAssertFalse(lines.contains { $0.id == "e0" })  // the oldest episode went instead
        XCTAssertTrue(lines.contains { $0.id == "e1" })
        // With nothing marked Not Watched to let go of, the oldest of the rest.
        XCTAssertEqual(TakenOff.cut([5, 4, 3, 2], most: 3) { _ in false }, [5, 4, 3])
    }

    func testAnAppFromBeforeReadsItAll() throws {
        // What an app from before reads (its State had no `takenOff`, its Title no `at`): Codable
        // passes over keys it doesn't know.
        struct OldTitle: Decodable {
            var id: String
            var type: String
            var name: String
        }
        struct OldState: Decodable {
            var watchlist: [OldTitle]
            var watched: [WatchSync.Watched]
        }
        var list = Watchlist()
        list.toggle(title("tt1"), now: at(10))
        list.toggle(title("tt2"), now: at(11))
        list.toggle(title("tt2"), now: at(12))
        let data = try JSONEncoder().encode(
            WatchSync.state(watchlist: list, finished: Finished(), history: WatchHistory()))
        let old = try JSONDecoder().decode(OldState.self, from: data)
        XCTAssertEqual(old.watchlist.map(\.id), ["tt1"])
        // And what one sends, with neither, takes nothing off here.
        let fromOld = try JSONDecoder().decode(
            WatchSync.State.self, from: Data(#"{"watchlist":[],"watched":[],"progress":[]}"#.utf8))
        XCTAssertNil(fromOld.takenOff)
        var done = Finished()
        XCTAssertFalse(merge(fromOld, &list, &done))
        XCTAssertTrue(list.contains(id: "tt1"))
    }

    func testTheTimesAreKeptAndGoWithAProfile() throws {
        let name = "taken-off-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var list = Watchlist([title("tt0")])
        list.seeFirst(now: at(1))
        list.toggle(title("tt1"), now: at(10))
        list.toggle(title("tt2"), now: at(11))
        list.toggle(title("tt2"), now: at(12))
        list.save(in: defaults)
        XCTAssertEqual(Watchlist.saved(in: defaults), list)
        var done = Finished()
        done.mark("tt9", watched: false, now: at(20))
        done.save(in: defaults)
        XCTAssertEqual(Finished.saved(in: defaults), done)
        var down = ThumbsDown()
        down.toggle(title("tt3"), now: at(30))
        down.toggle(title("tt4"), now: at(31))
        down.remove("tt4", now: at(32))
        down.save(in: defaults)
        XCTAssertEqual(ThumbsDown.saved(in: defaults), down)
        let keys = [
            Watchlist.addedKey, Watchlist.takenOffAtKey, Watchlist.firstSeenKey, Finished.unmarkedAtKey,
            ThumbsDown.addedKey, ThumbsDown.takenOffAtKey,
        ]
        for key in keys {
            XCTAssertTrue(SettingsCarrier.records.contains(key), key)
            XCTAssertTrue(ProfileSettings.belongsToProfile(key), key)
        }
        // The same names as the paired video apps keep them by.
        XCTAssertEqual(
            keys,
            [
                "watchlistAdded", "watchlistTakenOffAt", "watchlistFirstSeen", "finishedUnmarkedAt",
                "mediaThumbsDownAdded", "mediaThumbsDownTakenOffAt",
            ])
    }
}

/// New episodes follow the Watchlist, watched or not (2026-12-20, the owner: "new epiodes if
/// followed in general, watched or unwatched"; following is being on the Watchlist, and a series
/// not begun has as new what came out since it was put on).
final class NewEpisodesFollowTheWatchlistTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15, 08:00 UTC

    private func series() -> MediaItem {
        MediaItem(
            id: "tt7", type: "series", name: "A Series", poster: nil, posterShape: "poster", year: nil, rating: nil,
            genres: [])
    }

    /// Four episodes, out on the 1st, the 10th, the 12th and the 14th of January 2027.
    private func episodes() throws -> [MediaDetails.Video] {
        let lines = ["2027-01-01", "2027-01-10", "2027-01-12", "2027-01-14"].enumerated().map { index, day in
            #"{"id":"tt7:1:\#(index + 1)","title":"E\#(index + 1)","season":1,"episode":\#(index + 1),"released":"\#(day)T01:00:00.000Z"}"#
        }
        return try JSONDecoder().decode(
            [MediaDetails.Video].self, from: Data(("[" + lines.joined(separator: ",") + "]").utf8))
    }

    private func day(_ text: String, hour: Int = 12) -> Date {
        Released.date("\(text)T\(String(format: "%02d", hour)):00:00Z")!
    }

    func testOffTheWatchlistNever() throws {
        // Watched last week, off the Watchlist: until now it was in New Episodes for 60 days.
        var done = Finished()
        done.mark("tt7:1:1", watched: true, now: day("2027-01-08"))
        var progress = SeriesProgress()
        progress.learned("tt7", episodes: try episodes(), finished: done, now: now, listed: false)
        let list = Watchlist()
        XCTAssertEqual(progress.newEpisodes("tt7", finished: done, on: list), [])
        XCTAssertEqual(progress.withFreshEpisodes(finished: done, on: list), [])
    }

    func testOnTheWatchlistAndBegunEveryEpisodeAfterTheLastWatched() throws {
        var done = Finished()
        done.mark("tt7:1:1", watched: true, now: day("2027-01-02"))
        var list = Watchlist()
        list.toggle(series(), now: day("2027-01-13"))
        var progress = SeriesProgress()
        progress.learned(
            "tt7", episodes: try episodes(), finished: done, now: now, listed: true, since: list.since("tt7"))
        // Whenever they came out, before it was put on the Watchlist too.
        XCTAssertEqual(progress.newEpisodes("tt7", finished: done, on: list), ["tt7:1:2", "tt7:1:3", "tt7:1:4"])
        XCTAssertEqual(progress.withFreshEpisodes(finished: done, on: list), ["tt7"])
        // Taken off the list: none, though it hasn't been read again.
        list.toggle(series(), now: day("2027-01-15"))
        XCTAssertEqual(progress.newEpisodes("tt7", finished: done, on: list), [])
        XCTAssertEqual(progress.withFreshEpisodes(finished: done, on: list), [])
        XCTAssertTrue(progress.onlyFollowing(list))
        XCTAssertEqual(progress.newEpisodes("tt7", finished: done), [])
        XCTAssertFalse(progress.onlyFollowing(list))
    }

    func testOnTheWatchlistNotBegunWhatCameOutSinceItWasPutOn() throws {
        let done = Finished()
        var list = Watchlist()
        list.toggle(series(), now: day("2027-01-12"))
        var progress = SeriesProgress()
        progress.learned(
            "tt7", episodes: try episodes(), finished: done, now: now, listed: true, since: list.since("tt7"))
        // Out on a later day than it was put on: the 14th. The 12th's, the same day, was out already.
        XCTAssertEqual(progress.newEpisodes("tt7", finished: done, on: list), ["tt7:1:4"])
    }

    func testOnTheWatchlistWithNoTimeItsFirstSeen() throws {
        // On the list from before 2026-12-20: what this Mac sees first now counts from now.
        var list = Watchlist([series()])
        XCTAssertNil(list.since("tt7"))
        XCTAssertTrue(list.seeFirst(now: day("2027-01-11")))
        XCTAssertFalse(list.seeFirst(now: day("2027-01-13")))
        XCTAssertEqual(list.since("tt7"), day("2027-01-11"))
        var progress = SeriesProgress()
        progress.learned(
            "tt7", episodes: try episodes(), finished: Finished(), now: now, listed: true, since: list.since("tt7"))
        XCTAssertEqual(progress.newEpisodes("tt7", finished: Finished(), on: list), ["tt7:1:3", "tt7:1:4"])
        // The first-seen time stays here: an entry with no time is sent with none, so it's older
        // than any take-off on another device.
        let sent = WatchSync.state(watchlist: list, finished: Finished(), history: WatchHistory())
        XCTAssertNil(sent.watchlist.first?.at)
        // With no time at all, nothing is new until one is known.
        var bare = SeriesProgress()
        bare.learned("tt7", episodes: try episodes(), finished: Finished(), now: now, listed: true, since: nil)
        XCTAssertEqual(bare.newEpisodes("tt7", finished: Finished(), on: list), [])
        // An import's titles, with no time, are first seen as they come.
        var imported = Watchlist()
        imported.add([series()])
        XCTAssertTrue(imported.seeFirst(now: day("2027-01-11")))
    }

    func testAThumbsDownStillMeansNone() throws {
        var list = Watchlist()
        list.toggle(series(), now: day("2027-01-09"))
        var progress = SeriesProgress()
        progress.learned(
            "tt7", episodes: try episodes(), finished: Finished(), now: now, listed: true, since: list.since("tt7"))
        XCTAssertEqual(progress.newEpisodes("tt7", finished: Finished(), quiet: true, on: list), [])
        XCTAssertEqual(progress.withFreshEpisodes(finished: Finished(), quiet: ["tt7"], on: list), [])
    }

    func testTheWatchlistPagesNewEpisodeKeepsItsOwnRule() throws {
        // The Watchlist page's NEW EPISODE (2026-10-18: "Watchlist stays how it is") goes by having
        // caught up, on the list or not: it isn't this rule, and it doesn't change.
        var done = Finished()
        let all = try episodes()
        for episode in all.prefix(3) { done.mark(episode.id, watched: true, now: day("2027-01-12")) }
        var progress = SeriesProgress()
        let three = Array(all.prefix(3))
        progress.learned("tt7", episodes: three, finished: done, now: day("2027-01-13"))
        progress.learned("tt7", episodes: all, finished: done, now: now)
        XCTAssertTrue(progress.hasNewEpisode("tt7", finished: done))
        XCTAssertEqual(progress.newEpisodes("tt7", finished: done), [])
    }

    /// Series worked out away from the screen are put with what's here now (2026-12-21, found by a
    /// review): until then the whole of it was put back as it had been when the reading began. The
    /// paired video apps have the same test, by the same name.
    func testSeriesReadMeanwhileArePutWithWhatsHereNow() throws {
        let later = day("2027-04-01")  // E1, watched on the 2nd of January, is long past
        func of(_ id: String) throws -> [MediaDetails.Video] {
            let lines = ["2027-01-01", "2027-01-10", "2027-01-12", "2027-01-14"].enumerated().map { index, day in
                #"{"id":"\#(id):1:\#(index + 1)","title":"E\#(index + 1)","season":1,"episode":\#(index + 1),"released":"\#(day)T01:00:00.000Z"}"#
            }
            return try JSONDecoder().decode(
                [MediaDetails.Video].self, from: Data(("[" + lines.joined(separator: ",") + "]").utf8))
        }
        var done = Finished()
        done.mark("tt7:1:1", watched: true, now: day("2027-01-02"))
        done.mark("tt9:1:1", watched: true, now: day("2027-01-02"))
        var list = Watchlist()
        list.toggle(series(), now: day("2027-01-02"))
        let before = SeriesProgress()
        let read = [(id: "tt7", episodes: try of("tt7"), listed: true), (id: "tt9", episodes: try of("tt9"), listed: false)]
        let since = ["tt7": try XCTUnwrap(list.since("tt7"))]
        let learned = before.learning(read, finished: done, now: later, since: since)
        XCTAssertEqual(learned.newEpisodes("tt7", finished: done), ["tt7:1:2", "tt7:1:3", "tt7:1:4"])

        // Meanwhile: tt7 is taken off the Watchlist, another series is read here, and tt9's
        // second episode is marked watched.
        list.toggle(series(), now: day("2027-03-31"))
        var live = before
        live.learned("tt8", episodes: try of("tt8"), finished: done, now: later)
        var marked = done
        marked.mark("tt9:1:2", watched: true, now: day("2027-03-31"))
        live.take(
            learned, read: read, from: before, finished: done, since: since, finished: marked, watchlist: list, now: later)

        // Off the list: no new episodes (taken whole, it still had three).
        XCTAssertEqual(live.newEpisodes("tt7", finished: marked), [])
        // The one read here meanwhile stays.
        XCTAssertNotNil(live.series["tt8"])
        // The one marked meanwhile is as if it had been read now.
        var expected = before
        expected.learned("tt9", episodes: try of("tt9"), finished: marked, now: later)
        XCTAssertEqual(live.series["tt9"], expected.series["tt9"])

        // Nothing changed meanwhile: what was worked out is taken as it is.
        var on = Watchlist()
        on.toggle(series(), now: day("2027-01-02"))
        var steady = before
        steady.take(learned, read: read, from: before, finished: done, since: since, finished: done, watchlist: on, now: later)
        XCTAssertEqual(steady, learned)
    }
}
