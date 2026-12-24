import XCTest

@testable import MusicOrganizerKit

/// A title's ways to play, shown as each plugin answers (2026-12-24, `WaysComing`).
final class WaysComingTests: XCTestCase {
    private func source(_ addon: String, _ streams: [(String, String?)]) -> [String: Any] {
        [
            "addon_id": addon, "addon": addon,
            "streams": streams.map { hash, quality -> [String: Any] in
                ["kind": "torrent", "info_hash": hash, "trackers": [String](), "quality": quality ?? NSNull()]
            },
        ]
    }

    /// The engine's notice: its place among three plugins, and what it has.
    private func part(_ place: Int, _ source: [String: Any]?, problem: String? = nil) throws -> AddonAnswered {
        try XCTUnwrap(
            AddonAnswered([
                "token": "t", "place": place, "of": 3, "source": source ?? NSNull(),
                "problem": problem.map { ["addon": "x", "message": $0] } ?? NSNull(),
            ]))
    }

    private func answer(_ sources: [[String: Any]]) throws -> StreamsAnswer {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let said: [String: Any] = ["sources": sources, "problems": [Any]()]
        return try decoder.decode(StreamsAnswer.self, from: JSONSerialization.data(withJSONObject: said))
    }

    func testTheQuickOnesAreShownInTheOwnersOrderAndALateOneAfterThem() throws {
        let (a, b, c) = (source("a", [("a1", "1080p")]), source("b", [("b1", "1080p")]), source("c", [("c1", "720p")]))
        var coming = WaysComing()
        XCTAssertNil(coming.heard(try part(2, c)), "nothing is shown in the first second")
        XCTAssertNil(coming.heard(try part(1, b)))
        let early = try XCTUnwrap(coming.show())
        XCTAssertEqual(early.shown.sources.map(\.addonId), ["b", "c"])
        XCTAssertNil(early.whole, "one is still being asked")
        XCTAssertNil(coming.show(), "once")
        let late = try XCTUnwrap(coming.heard(try part(0, a)))
        XCTAssertEqual(late.shown.sources.map(\.addonId), ["b", "c", "a"], "nothing shown moves")
        XCTAssertNil(coming.heard(try part(0, a)), "said twice")
        // The whole answer changes nothing on the page, and keeps the owner's order for choosing by.
        let ended = coming.ended(try answer([a, b, c]))
        XCTAssertEqual(ended.shown.sources.map(\.addonId), ["b", "c", "a"])
        XCTAssertEqual(ended.whole?.sources.map(\.addonId), ["a", "b", "c"])
    }

    func testAllAnsweringSoonerAreShownAtOnce() throws {
        var coming = WaysComing()
        XCTAssertNil(coming.heard(try part(1, source("b", [("b1", nil)]))))
        XCTAssertNil(coming.heard(try part(2, nil)))
        let all = try XCTUnwrap(coming.heard(try part(0, nil, problem: "It took too long.")))
        XCTAssertEqual(all.shown.sources.map(\.addonId), ["b"])
        XCTAssertEqual(all.shown.problems.map(\.message), ["It took too long."])
    }

    func testAPluginWithNothingChangesNothingAndAnAnswerWithNoPartsIsShownWhole() throws {
        var coming = WaysComing()
        XCTAssertNotNil(coming.show())
        XCTAssertNil(coming.heard(try part(0, nil)))
        let whole = try answer([source("b", [("b1", nil)]), source("a", [("a1", nil)])])
        XCTAssertEqual(WaysComing().ended(whole).shown.sources.map(\.addonId), ["b", "a"])
        XCTAssertEqual(coming.ended(whole).shown.sources.map(\.addonId), ["b", "a"], "what wasn't told comes after")
        XCTAssertNil(AddonAnswered(["token": "t"]))
    }

    func testTheShortlistOnlyGrows() throws {
        let four = [("1", "1080p"), ("2", "1080p"), ("3", "1080p"), ("4", "1080p")] as [(String, String?)]
        let early = try answer([source("b", four), source("c", [("5", "720p")])])
        let first = early.shortlist(after: []).map(\.id)
        XCTAssertEqual(first, [0, 1, 2, 4])
        let late = try answer([
            source("b", four), source("c", [("5", "720p")]), source("a", [("6", "1080p"), ("7", "720p"), ("8", "4k")]),
        ])
        XCTAssertEqual(
            late.shortlist(after: first).map { $0.stream.infoHash }, ["1", "2", "3", "5", "7", "8"],
            "1080p has its three; the others are added at the end")
    }

    /// The page's one Play while some are still being asked: only the usual plugin's own, since one
    /// higher in the list may still answer.
    func testTheUsualWayWaitsForTheRestUnlessItsPluginHasIt() throws {
        let usual = NextEpisode.Played(addonId: "b", quality: "1080p")
        func chosen(_ answer: StreamsAnswer, all: Bool) -> String {
            switch UsualWay.choose(in: answer, like: usual, allAnswered: all, who: { _ in .somebody }) {
            case .play(let way): way.addonId
            case .waiting: "waiting"
            case .none: "none"
            }
        }
        let other = try answer([source("c", [("c1", "1080p")])])
        XCTAssertEqual(chosen(other, all: false), "waiting")
        XCTAssertEqual(chosen(other, all: true), "c")
        XCTAssertEqual(chosen(try answer([source("c", [("c1", "1080p")]), source("b", [("b1", "1080p")])]), all: false), "b")
        XCTAssertEqual(chosen(try answer([source("c", [("c1", "4k")])]), all: false), "waiting")
        XCTAssertEqual(chosen(try answer([source("c", [("c1", "4k")])]), all: true), "none")
    }
}
