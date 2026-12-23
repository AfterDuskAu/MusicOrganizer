import XCTest

@testable import MusicOrganizerKit

/// One reader for the calendar's and Home's new videos, every channel followed in turn (2026-12-23).
final class ChannelNewsTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func video(_ id: String, _ day: String) -> VideoHit {
        try! JSONDecoder().decode(
            VideoHit.self,
            from: Data(#"{"videoId":"\#(id)","title":"\#(id)","published":"\#(day)"}"#.utf8))
    }

    func testEveryChannelIsReadInTurnNotOnlyTheFirstByName() {
        let followed = (1...20).map { String(format: "c%02d", $0) }
        var news = ChannelNews()
        var asked: [String] = []
        for hour in 0..<3 {
            let now = start.addingTimeInterval(Double(hour) * 3600)
            XCTAssertTrue(news.isDue(now: now))
            let turn = news.turn(of: followed)
            XCTAssertEqual(turn.count, 8)
            asked += turn
            news.took(turn.map { ($0, [self.video("\($0)v", "2026-12-0\(hour + 1)")]) }, at: now)
            XCTAssertFalse(news.isDue(now: now.addingTimeInterval(60)))
        }
        // Twenty channels, all read by the third hour; then the one read longest ago comes round first.
        XCTAssertEqual(Set(asked), Set(followed))
        XCTAssertEqual(news.turn(of: followed).first, "c05")
        // One newly followed is read first.
        XCTAssertEqual(news.turn(of: followed + ["new"]).first, "new")
    }

    func testAChannelThatCantBeHadCountsAsItsTurnButARoundOfNothingDoesnt() {
        var news = ChannelNews()
        news.took([("a", [video("a1", "2026-12-01")]), ("b", [video("b1", "2026-12-02")])], at: start)
        let later = start.addingTimeInterval(3600)
        news.took([("a", nil), ("b", [video("b2", "2026-12-03")])], at: later)
        XCTAssertEqual(news.read["a"]?.at, later)
        XCTAssertEqual(news.read["a"]?.videos.map(\.videoId), ["a1"])  // what it had stays
        // The internet away: nothing could be had, nothing changes, and a round is due again.
        let away = later.addingTimeInterval(3600)
        XCTAssertFalse(news.took([("a", nil), ("b", nil)], at: away))
        XCTAssertEqual(news.read["b"]?.at, later)
        XCTAssertTrue(news.isDue(now: away))
    }

    func testTheVideosAreTheChannelsFollowedNewestFirst() {
        var news = ChannelNews()
        news.took(
            [
                ("a", [video("a1", "2026-12-05"), video("a2", "2026-12-01")]),
                ("b", [video("b1", "2026-12-03")]), ("gone", [video("g1", "2026-12-09")]),
            ], at: start)
        XCTAssertEqual(news.videos(of: ["a", "b"]).map(\.videoId), ["a1", "b1", "a2"])
        XCTAssertEqual(news.videos(of: ["a", "b"], each: 1).map(\.videoId), ["a1", "b1"])
        XCTAssertTrue(news.keepOnly(["a", "b"]))
        XCTAssertNil(news.read["gone"])
    }

    func testItsKeptForEachProfile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("news-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var news = ChannelNews()
        news.took([("a", [video("a1", "2026-12-05")])], at: start)
        let file = ChannelNews.file(for: "default", in: folder)
        try news.save(to: file)
        XCTAssertEqual(ChannelNews.load(from: file), news)
        XCTAssertEqual(ChannelNews.file(for: "../x", in: folder).deletingLastPathComponent().path, folder.path)
        XCTAssertEqual(ChannelNews.load(from: folder.appendingPathComponent("none.json")), ChannelNews())
    }

    func testAChannelJustFollowedIsReadBetweenRoundsWithoutMovingTheRound() {
        var news = ChannelNews()
        let start = Date(timeIntervalSince1970: 1_000_000)
        news.took([("a", []), ("b", [])], at: start)
        XCTAssertFalse(news.isDue(now: start + 60))
        XCTAssertEqual(news.unread(of: ["a", "b", "c"]), ["c"])
        news.took([("c", [])], at: start + 60, round: false)
        XCTAssertTrue(news.unread(of: ["a", "b", "c"]).isEmpty)
        // The round is due when it was.
        XCTAssertTrue(news.isDue(now: start + ChannelNews.every))
    }
}
