import XCTest

@testable import MusicOrganizerKit

/// A daily copy of a profile's records (the owner's yes, 2026-12-23), given to the engine as texts
/// by name, and what a day held added back by the sync's rules.
final class RecordsCopyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    private func scratch() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "records-copy-test-\(UUID().uuidString)"))
    }

    private func title(_ id: String, _ type: String = "movie") -> MediaItem {
        MediaItem(
            id: id, type: type, name: "Title \(id)", poster: nil, posterShape: "poster", year: nil, rating: nil,
            genres: [])
    }

    func testNothingIsGivenForAProfileWithNoRecordsAndOnlyRecordsGo() throws {
        let empty = try scratch()
        empty.set("warm", forKey: "appLook")  // a setting, not a record
        XCTAssertEqual(RecordsCopy.texts(from: empty), [:])
    }

    func testTheRecordsGoAsTextsWithNoAddressAFilmWasPlayedFromAndComeBackTheSame() throws {
        let here = try scratch()
        var list = Watchlist()
        list.toggle(title("tt1"), now: at(10))
        list.toggle(title("tt2", "series"), now: at(20))
        list.save(in: here)
        var done = Finished()
        done.mark("tt1", watched: true, now: at(30))
        done.mark("tt2:1:1", watched: true, now: at(31))
        done.mark("tt2:1:2", watched: true, now: at(32))
        done.save(in: here)
        var hearts = MediaFavourites()
        hearts.toggle(title("tt3"), now: at(40))
        hearts.save(in: here)
        // Where films were left: one known by a web address, which a plugin's set-up may hold a key in.
        FilmPositions([
            "/Movies/A.mp4": .init(seconds: 500, at: at(50)),
            "https://plugin.example/abc/film.mkv": .init(seconds: 60, at: at(50)),
        ]).save(in: here)
        here.set(["tt-off"], forKey: Watchlist.takenOffKey)  // a record kept as a list, not as data

        let texts = RecordsCopy.texts(from: here)
        XCTAssertNotNil(texts[Watchlist.key])
        XCTAssertFalse(texts.values.contains { $0.contains("plugin.example") }, "no address goes")
        XCTAssertLessThan(RecordsCopy.size(texts), RecordsCopy.most)

        let back = try scratch()
        RecordsCopy.put(texts, into: back)
        XCTAssertEqual(Watchlist.saved(in: back).items.map(\.id), Watchlist.saved(in: here).items.map(\.id))
        XCTAssertEqual(Finished.saved(in: back), Finished.saved(in: here))
        XCTAssertEqual(MediaFavourites.saved(in: back), hearts)
        XCTAssertEqual(back.stringArray(forKey: Watchlist.takenOffKey), ["tt-off"])
        XCTAssertEqual(FilmPositions.saved(in: back).place(of: "/Movies/A.mp4"), 500)
        XCTAssertNil(FilmPositions.saved(in: back).place(of: "https://plugin.example/abc/film.mkv"))

        let summary = RecordsCopy.summary(of: texts)
        XCTAssertEqual(summary, RecordsCopy.Summary(watchlist: 2, watched: 2))  // a film and a series
    }

    /// One entry this build can't read (a newer build's) never lets the rest go as they were, with
    /// the addresses they were played from (2026-12-23, a second reader).
    func testAHistoryWithAnEntryThisBuildCantReadStillGoesWithNoAddress() throws {
        let here = try scratch()
        let made = "tok" + String(repeating: "7", count: 20)
        let said = #"{"kind":"url","url":"https://films.invalid/\#(made)/film.mp4","trackers":[]}"#
        var entry = WatchHistory.Entry(id: "tt1", kind: .movie, name: "A Film", seconds: 30, length: 100)
        entry.stream = try JSONDecoder().decode(MediaStream.self, from: Data(said.utf8))
        let good = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(entry)) as? [String: Any])
        let newer: [String: Any] = ["id": "tt2", "kind": "hologram", "url": "https://films.invalid/\(made)/b"]
        here.set(try JSONSerialization.data(withJSONObject: [good, newer]), forKey: WatchHistory.key)
        here.set(Data("not a table".utf8), forKey: FilmPositions.key)

        let texts = RecordsCopy.texts(from: here)
        XCTAssertFalse(texts.values.contains { $0.contains(made) })
        let back = try JSONDecoder().decode([WatchHistory.Entry].self, from: Data(try XCTUnwrap(texts[WatchHistory.key]).utf8))
        XCTAssertEqual(back.map(\.id), ["tt1"])
        XCTAssertNil(back.first?.stream)
        XCTAssertEqual(texts[FilmPositions.key], "{}")
    }

    func testWhatADayHeldIsAddedAndNothingHereIsTakenAway() throws {
        let then = try scratch()
        var old = Watchlist()
        old.toggle(title("tt-then"), now: at(10))
        old.save(in: then)
        var oldDone = Finished()
        oldDone.mark("tt-watched-then", watched: true, now: at(10))
        oldDone.save(in: then)
        let texts = RecordsCopy.texts(from: then)

        let now = try scratch()
        var list = Watchlist()
        list.toggle(title("tt-now"), now: at(100))
        list.save(in: now)
        var done = Finished()
        done.mark("tt-watched-now", watched: true, now: at(100))
        done.save(in: now)

        RecordsCopy.add(texts, into: now, now: at(1_000))
        XCTAssertEqual(Set(Watchlist.saved(in: now).items.map(\.id)), ["tt-now", "tt-then"])
        let watched = try XCTUnwrap(Finished.saved(in: now))
        XCTAssertTrue(watched.contains("tt-watched-now"))
        XCTAssertTrue(watched.contains("tt-watched-then"))
    }

    /// 2026-12-29: every anime of Kitsu's was counted as one title.
    func testEachAnimeOfADayIsCounted() throws {
        let then = try scratch()
        var done = Finished()
        for id in ["kitsu:7442:1", "kitsu:7442:2", "kitsu:12", "tt1", "tt2:1:1", "tt2:1:2", "other:9:1"] {
            done.mark(id, watched: true, now: at(10))
        }
        done.save(in: then)
        XCTAssertEqual(RecordsCopy.summary(of: RecordsCopy.texts(from: then)).watched, 5)
    }

    func testOnlyTheRecordsAnExportCarriesAreEverTakenFromACopy() throws {
        let back = try scratch()
        let put = RecordsCopy.put(["appLook": "warm", "accounts": "{}", Watchlist.key: "[]"], into: back)
        XCTAssertEqual(put, 1)
        XCTAssertNil(back.object(forKey: "appLook"))
        XCTAssertNil(back.object(forKey: "accounts"))
    }

    func testTheEnginesAnswersAreRead() throws {
        let copies = try JSONDecoder().decode(
            RecordsCopy.Copies.self, from: Data(#"{"copies":[{"day":"2026-12-23","size":2048}]}"#.utf8))
        XCTAssertEqual(copies.copies.first?.day, "2026-12-23")
        let read = try JSONDecoder().decode(RecordsCopy.Read.self, from: Data(#"{"records":{"a":"[]"}}"#.utf8))
        XCTAssertEqual(read.records, ["a": "[]"])
    }
}
