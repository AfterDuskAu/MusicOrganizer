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

    func testAskedAgainNothingShownMovesAndWhatsNewComesAfter() throws {
        // On the page: b before a (a came late), two of a's four 1080p left out as b's one has the first place.
        let a = source("a", [("a1", "1080p"), ("a2", "1080p"), ("a3", "1080p"), ("a4", "1080p")])
        let (b, c) = (source("b", [("b1", "1080p")]), source("c", [("c1", "720p"), ("c2", "1080p")]))
        let was = WaysComing.Told(shown: try answer([b, a]), whole: try answer([a, b]))
        let shown = was.shown.shortlist().map(\.id)
        XCTAssertEqual(was.shown.ways.filter { shown.contains($0.id) }.compactMap(\.stream.infoHash), ["b1", "a1", "a2"])
        // c, highest in the owner's list, answers now.
        let now = WaysComing.again(try answer([c, a, b]), was: was, shown: shown, order: ["c", "a", "b"])
        XCTAssertEqual(now.told.shown.sources.map(\.addonId), ["b", "a", "c"])
        XCTAssertEqual(now.told.whole?.sources.map(\.addonId), ["c", "a", "b"])
        XCTAssertEqual(
            now.told.shown.ways.filter { now.shown.contains($0.id) }.compactMap(\.stream.infoHash),
            ["b1", "a1", "a2", "c1"], "its 1080p isn't put in among three that are shown")
        // One of them not given any more: the next of its quality takes its place in the three.
        let fewer = source("a", [("a2", "1080p"), ("a3", "1080p")])
        let less = WaysComing.again(try answer([fewer, b]), was: was, shown: shown, order: ["a", "b"])
        XCTAssertEqual(
            less.told.shown.ways.filter { less.shown.contains($0.id) }.compactMap(\.stream.infoHash), ["b1", "a2", "a3"])
        // The same file under two qualities, one of them on the page (three others have the 1080p): given
        // the other way round, it's still the one that was.
        let three = source("b", [("b1", "1080p"), ("b2", "1080p"), ("b3", "1080p")])
        let twice = try answer([three, source("a", [("a1", "720p"), ("a1", "1080p")])])
        let turned = try answer([three, source("a", [("a1", "1080p"), ("a1", "720p")])])
        let same = WaysComing.again(
            turned, was: .init(shown: twice, whole: twice), shown: [0, 1, 2, 3], order: ["b", "a"])
        XCTAssertEqual(
            same.told.shown.ways.filter { same.shown.contains($0.id) }.map { $0.stream.quality },
            ["1080p", "1080p", "1080p", "720p"])
    }

    func testAPageComeBackToLeavesEveryLineInItsPlace() throws {
        func web(_ addon: String, _ streams: [(String, String, String)]) -> [String: Any] {
            [
                "addon_id": addon, "addon": addon,
                "streams": streams.map { name, quality, url in
                    ["kind": "url", "name": name, "quality": quality, "url": url, "trackers": [String]()] as [String: Any]
                },
            ]
        }
        func names(_ made: (told: WaysComing.Told, shown: [Int]), all: Bool = false) -> [String] {
            made.told.shown.ways.filter { all || made.shown.contains($0.id) }.map { $0.stream.name ?? $0.stream.infoHash ?? "" }
        }
        // Another order, new ones in among them, and a new address for each: each stays where it was.
        let was = try answer([
            web("a", [("one", "1080p", "1/x"), ("two", "720p", "2/x")]), source("b", [("b1", "4k"), ("b2", "480p")]),
        ])
        let told = WaysComing.Told(shown: was, whole: was)
        let now = try answer([
            web("a", [("new", "1080p", "3/y"), ("two", "720p", "2/y"), ("one", "1080p", "1/y")]),
            source("b", [("b3", "4k"), ("b2", "480p"), ("b1", "4k")]),
        ])
        let made = WaysComing.again(now, was: told, shown: [0, 1, 2, 3], order: ["a", "b"])
        XCTAssertEqual(names(made), ["one", "two", "b1", "b2", "new", "b3"])
        XCTAssertEqual(made.told.shown.ways.first?.stream.url, "1/y", "played by its address now")
        XCTAssertEqual(made.told.whole?.ways.compactMap(\.stream.name), ["new", "two", "one"], "chosen from as they're given")
        // And once more, with the plugins' ways in parts by then.
        let more = WaysComing.again(now, was: made.told, shown: made.shown, order: ["a", "b"])
        XCTAssertEqual(names(more), ["one", "two", "b1", "b2", "new", "b3"])
        // The one being downloaded keeps its line and its own address, given another way or not at all.
        for given in [now, try answer([source("b", [("b1", "4k"), ("b2", "480p")])])] {
            let kept = WaysComing.again(given, was: told, shown: [0, 1, 2, 3], order: ["a", "b"]) { $0.url == "1/x" }
            XCTAssertEqual(kept.told.shown.ways.filter { $0.stream.name == "one" }.map(\.stream.url), ["1/x"])
            XCTAssertEqual(kept.told.shown.ways.first?.stream.name, "one")
        }
        // Three of a quality shown, and one gone: the one that takes its place comes after those showing, unless
        // all of them were.
        let four = try answer([source("a", [("a1", "1080p"), ("a2", "1080p"), ("a3", "1080p"), ("a4", "1080p"), ("a5", "720p")])])
        let less = try answer([source("a", [("a4", "1080p"), ("a5", "720p"), ("a3", "1080p"), ("a1", "1080p")])])
        let (first, every) = (WaysComing.Told(shown: four, whole: four), [0, 1, 2, 4])
        XCTAssertEqual(names(WaysComing.again(less, was: first, shown: every, order: ["a"])), ["a1", "a3", "a5", "a4"])
        XCTAssertEqual(
            names(WaysComing.again(less, was: first, shown: every, all: true, order: ["a"]), all: true), ["a1", "a3", "a4", "a5"])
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
