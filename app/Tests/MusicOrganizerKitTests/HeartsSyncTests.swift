import XCTest

@testable import MusicOrganizerKit

/// Hearts on films and series travel with the watching (the owner's yes, 2026-12-23), by the newer
/// word as the Watchlist does, and a heart and a thumbs down for one title are settled the same way
/// on every side (`Likes`).
final class HeartsSyncTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
    private var now: Date { at(10_000) }

    private func title(_ id: String, _ type: String = "movie") -> MediaItem {
        MediaItem(
            id: id, type: type, name: "Title \(id)", poster: nil, posterShape: "poster", year: nil, rating: nil,
            genres: [])
    }

    private func sent(
        hearts: [(String, Double?)]? = [], downs: [(String, Double?)] = [], off: [(String, String, Double)] = []
    ) -> WatchSync.State {
        func titles(_ list: [(String, Double?)]) -> [WatchSync.Title] {
            list.map { WatchSync.Title(title($0.0), at: $0.1.map(at)) }
        }
        return WatchSync.State(
            thumbsDown: titles(downs),
            takenOff: off.map { WatchSync.TakenOff(id: $0.0, list: $0.1, at: WatchSync.stamp(at($0.2))) },
            hearts: hearts.map(titles))
    }

    func testHeartsAreGivenWithTheirTimesAndTakeOffsAndAnEmptyListWhenThereAreNone() {
        let none = WatchSync.state(watchlist: Watchlist(), finished: Finished(), history: WatchHistory())
        XCTAssertEqual(none.hearts?.count, 0, "always given: [] is none")
        var hearts = MediaFavourites()
        hearts.toggle(title("tt1"), now: at(10))
        hearts.toggle(title("tt2", "series"), now: at(20))
        hearts.toggle(title("tt3"), now: at(30))
        hearts.toggle(title("tt3"), now: at(40))  // taken off again
        let given = WatchSync.state(
            watchlist: Watchlist(), finished: Finished(), history: WatchHistory(), hearts: hearts)
        XCTAssertEqual(given.hearts?.map(\.id), ["tt2", "tt1"])
        XCTAssertEqual(given.hearts?.first?.at, WatchSync.stamp(at(20)))
        XCTAssertEqual(given.takenOff?.map(\.list), ["hearts"])
        XCTAssertEqual(given.takenOff?.first?.at, WatchSync.stamp(at(40)))
    }

    func testAHeartThatArrivesGoesInByItsTimeAndANewerTakeOffTakesOneOff() {
        var hearts = MediaFavourites([title("old")])  // from before hearts had times
        hearts.toggle(title("here"), now: at(50))
        var down = ThumbsDown()
        XCTAssertTrue(
            WatchSync.mergeLikes(
                sent(hearts: [("there", 60), ("untimed", nil)]), hearts: &hearts, thumbsDown: &down, now: now))
        XCTAssertEqual(hearts.items.map(\.id), ["there", "here", "old", "untimed"])
        // Taken off there later than it was given here: off here too, and the take-off kept.
        XCTAssertTrue(
            WatchSync.mergeLikes(sent(off: [("here", "hearts", 70)]), hearts: &hearts, thumbsDown: &down, now: now))
        XCTAssertFalse(hearts.contains("here"))
        XCTAssertEqual(hearts.takenOffAt["here"], at(70))
        // Given again there before that take-off: not taken.
        XCTAssertFalse(
            WatchSync.mergeLikes(sent(hearts: [("here", 65)]), hearts: &hearts, thumbsDown: &down, now: now))
        // A list that comes without a heart never takes it away.
        XCTAssertFalse(WatchSync.mergeLikes(sent(hearts: []), hearts: &hearts, thumbsDown: &down, now: now))
        XCTAssertTrue(hearts.contains("there"))
    }

    func testTheLaterOfAHeartAndAThumbsDownWinsAndTheOtherIsTakenOffAtItsTime() {
        var hearts = MediaFavourites()
        hearts.toggle(title("a"), now: at(10))
        hearts.toggle(title("b"), now: at(50))
        var down = ThumbsDown()
        WatchSync.mergeLikes(sent(downs: [("a", 20), ("b", 30)]), hearts: &hearts, thumbsDown: &down, now: now)
        // a: the thumbs down is later.
        XCTAssertFalse(hearts.contains("a"))
        XCTAssertTrue(down.contains("a"))
        XCTAssertEqual(hearts.takenOffAt["a"], at(20))
        // b: the heart is later.
        XCTAssertTrue(hearts.contains("b"))
        XCTAssertFalse(down.contains("b"))
        XCTAssertEqual(down.takenOffAt["b"], at(50))
    }

    func testOnlyOneWithATimeWinsAndWithNeitherOrTheSameMomentTheHeartStays() {
        var hearts = MediaFavourites([title("untimed-heart"), title("neither")])
        hearts.toggle(title("timed-heart"), now: at(10))
        hearts.toggle(title("same"), now: at(40))
        var down = ThumbsDown()
        let given = sent(downs: [("untimed-heart", 30), ("timed-heart", nil), ("neither", nil), ("same", 40)])
        WatchSync.mergeLikes(given, hearts: &hearts, thumbsDown: &down, now: now)
        XCTAssertFalse(hearts.contains("untimed-heart"))
        XCTAssertEqual(hearts.takenOffAt["untimed-heart"], at(30))
        XCTAssertTrue(hearts.contains("timed-heart"))
        XCTAssertEqual(down.takenOffAt["timed-heart"], at(10))
        XCTAssertTrue(hearts.contains("neither"))
        XCTAssertFalse(down.contains("neither"))
        XCTAssertNil(down.takenOffAt["neither"], "no time to date a take-off by")
        XCTAssertTrue(hearts.contains("same"))
        XCTAssertFalse(down.contains("same"))
        // The same again changes nothing: the untimed thumbs down comes and goes in one merge.
        XCTAssertFalse(WatchSync.mergeLikes(given, hearts: &hearts, thumbsDown: &down, now: now))
    }

    func testFromADeviceFromBeforeHeartsTravelledHeartsStayAndNoThumbsDownIsTakenForOne() {
        var hearts = MediaFavourites([title("loved")])
        var down = ThumbsDown()
        let old = sent(hearts: nil, downs: [("loved", 30), ("other", 30)])
        XCTAssertTrue(WatchSync.mergeLikes(old, hearts: &hearts, thumbsDown: &down, now: now))
        XCTAssertTrue(hearts.contains("loved"))
        XCTAssertFalse(down.contains("loved"))
        XCTAssertTrue(down.contains("other"))
    }

    func testTheHeartsTakeOffsListIsKnownAndAHeartsTimesAreKept() throws {
        XCTAssertNotNil(TakenOff.List(rawValue: "hearts"))
        var hearts = MediaFavourites()
        hearts.toggle(title("a"), now: at(10))
        hearts.toggle(title("b"), now: at(20))
        hearts.remove("b", now: at(30))
        let name = "hearts-sync-test"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        hearts.save(in: defaults)
        XCTAssertEqual(MediaFavourites.saved(in: defaults), hearts)
        XCTAssertTrue(SettingsCarrier.records.contains(MediaFavourites.addedKey))
        XCTAssertTrue(SettingsCarrier.records.contains(MediaFavourites.takenOffAtKey))
    }
}
