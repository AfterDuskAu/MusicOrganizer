import XCTest

@testable import MusicOrganizerKit

/// A film's place noted in passing is a small note, not the whole history (2026-12-23, the second
/// audit), and the history takes it only when it's newer and of the same episode.
final class PlaceNowTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    private func history() -> WatchHistory {
        var series = WatchHistory.Entry(id: "tt1", kind: .series, name: "A Series", seconds: 60, length: 3000, at: at(0))
        series.episodeId = "tt1:1:2"
        let film = WatchHistory.Entry(id: "tt2", kind: .movie, name: "A Film", seconds: 100, length: 6000, at: at(5))
        return WatchHistory([series, film])
    }

    func testTheNoteIsWrittenWholeAndReadBack() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("place-now-\(UUID().uuidString)/place-now.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        XCTAssertNil(PlaceNow.read(from: file))
        let note = PlaceNow(profile: "p1", id: "tt1", episodeId: "tt1:1:2", seconds: 900, length: 3000, at: at(10))
        note.write(to: file)
        XCTAssertEqual(PlaceNow.read(from: file), note)
        XCTAssertLessThan(try XCTUnwrap(try Data(contentsOf: file)).count, 400)
        try Data("{not a note".utf8).write(to: file)
        XCTAssertNil(PlaceNow.read(from: file))
    }

    func testTheHistoryTakesANewerNoteOfTheSameEpisode() {
        var watched = history()
        let note = PlaceNow(profile: "p1", id: "tt1", episodeId: "tt1:1:2", seconds: 900, length: 3000, at: at(10))
        XCTAssertTrue(watched.take(note))
        XCTAssertEqual(watched.entries.first?.id, "tt1")  // watched last, so first
        XCTAssertEqual(watched.entries.first?.seconds, 900)
        XCTAssertEqual(watched.entries.first?.at, at(10))
    }

    func testTheHistoryLeavesAnOlderNoteAnotherEpisodeAndOneItDoesntKnow() {
        var watched = history()
        let before = watched
        // Older than what the history has (a full note came after it).
        XCTAssertFalse(watched.take(PlaceNow(profile: "p1", id: "tt2", episodeId: nil, seconds: 50, length: 6000,
                                             at: at(4))))  // fmt: skip
        // Another episode: the next one has its own beginning.
        XCTAssertFalse(watched.take(PlaceNow(profile: "p1", id: "tt1", episodeId: "tt1:1:3", seconds: 50,
                                             length: 3000, at: at(20))))  // fmt: skip
        XCTAssertFalse(watched.take(PlaceNow(profile: "p1", id: "tt9", episodeId: nil, seconds: 50, length: 100,
                                             at: at(20))))  // fmt: skip
        XCTAssertFalse(watched.take(PlaceNow(profile: "p1", id: "tt2", episodeId: nil, seconds: 50, length: 0,
                                             at: at(20))))  // fmt: skip
        XCTAssertEqual(watched, before)
    }
}
