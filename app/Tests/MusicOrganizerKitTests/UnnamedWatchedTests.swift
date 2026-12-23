import XCTest

@testable import MusicOrganizerKit

/// A series marked watched on another device arrives as its episodes' ids, with no name: it's
/// looked for among the plugins here (2026-12-23, the second audit).
final class UnnamedWatchedTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAWatchedIdIsOfASeriesOrAFilm() {
        XCTAssertEqual(UnnamedWatched.title(of: "tt0944947:1:2")?.id, "tt0944947")
        XCTAssertEqual(UnnamedWatched.title(of: "tt0944947:1:2")?.type, "series")
        XCTAssertEqual(UnnamedWatched.title(of: "tt0111161")?.type, "movie")
        XCTAssertEqual(UnnamedWatched.title(of: "kitsu:7442:2")?.id, "kitsu:7442")
        XCTAssertEqual(UnnamedWatched.title(of: "kitsu:7442:2")?.type, "series")
        XCTAssertEqual(UnnamedWatched.title(of: "kitsu:7442")?.type, "movie")
        // Another plugin's ids (one for adults among them) are never looked for, nor odd shapes.
        for odd in ["xx:123:1:2", "madeup:9", "tt", "tt1:1", "tt1:a:b", "kitsu", "kitsu:abc", "kitsu:1:2:3", ""] {
            XCTAssertNil(UnnamedWatched.title(of: odd), odd)
        }
    }

    func testOnlyWhatNothingNamesIsLookedForEachOnceAndNotAgainForAWeek() {
        let watched = ["tt1:1:1", "tt1:1:2", "tt2:3:4", "tt3", "tt4:1:1", "kitsu:5:1", "tt6"]
        let known: Set = ["tt4"]
        let looked = ["tt3": now.addingTimeInterval(-86_400), "tt6": now.addingTimeInterval(-8 * 86_400)]
        let wanted = UnnamedWatched.toName(watched, known: known.contains, lookedFor: looked, now: now)
        XCTAssertEqual(wanted.map(\.id), ["tt1", "tt2", "kitsu:5", "tt6"])
        XCTAssertEqual(wanted.map(\.type), ["series", "series", "series", "movie"])
        XCTAssertEqual(UnnamedWatched.toName(watched, known: { _ in false }, lookedFor: [:], now: now, most: 2).count, 2)
    }

    func testWhenEachWasLookedForIsKept() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "unnamed-\(UUID().uuidString)"))
        XCTAssertEqual(UnnamedWatched.saved(in: defaults), [:])
        UnnamedWatched.save(["tt1": now], in: defaults)
        XCTAssertEqual(UnnamedWatched.saved(in: defaults), ["tt1": now])
    }
}
