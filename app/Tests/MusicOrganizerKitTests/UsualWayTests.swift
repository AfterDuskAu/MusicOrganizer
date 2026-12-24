import XCTest

@testable import MusicOrganizerKit

/// Which way to play a title with no way of its own starts by (2026-12-24, `UsualWay`).
final class UsualWayTests: XCTestCase {
    /// Each plugin's ways: a torrent by its name, or a web address when it starts with "http".
    private func answer(_ sources: [(String, [(String, String?)])]) throws -> StreamsAnswer {
        let said = sources.map { addon, streams in
            let list = streams.map { what, quality in
                let isWeb = what.hasPrefix("http")
                return #"{"kind":"\#(isWeb ? "url" : "torrent")","\#(isWeb ? "url" : "info_hash")":"\#(what)","#
                    + #""trackers":[],"quality":\#(quality.map { "\"\($0)\"" } ?? "null")}"#
            }
            return #"{"addon_id":"\#(addon)","addon":"\#(addon)","streams":[\#(list.joined(separator: ","))]}"#
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(
            StreamsAnswer.self, from: Data(#"{"sources":[\#(said.joined(separator: ","))],"problems":[]}"#.utf8))
    }

    private let usual = NextEpisode.Played(addonId: "b", quality: "1080p")

    /// What's chosen, said short: its plugin and torrent, "waiting" or "none".
    private func chosen(_ answer: StreamsAnswer, nobody: Set<String> = [], asking: Set<String> = []) -> String {
        let choice = UsualWay.choose(in: answer, like: usual) { stream in
            let what = stream.infoHash ?? ""
            return asking.contains(what) ? .asking : nobody.contains(what) ? .nobody : .somebody
        }
        switch choice {
        case .play(let way): return "\(way.addon) \(way.stream.infoHash ?? way.stream.url ?? "")"
        case .waiting: return "waiting"
        case .none: return "none"
        }
    }

    func testTheSameQualityFromTheSamePluginElseTheNextPluginsNeverAnother() throws {
        let all = try answer([("a", [("a1", "1080p")]), ("b", [("b4", "4k"), ("b1", "1080p")])])
        XCTAssertEqual(chosen(all), "b b1")
        XCTAssertEqual(chosen(try answer([("a", [("a7", "720p"), ("a1", "1080p")]), ("b", [("b4", "4k")])])), "a a1")
        XCTAssertEqual(chosen(try answer([("a", [("a7", "720p")]), ("b", [("b4", "4k"), ("b0", nil)])])), "none")
    }

    func testAWayNobodyHasIsPassedOver() throws {
        let all = try answer([("a", [("a1", "1080p")]), ("b", [("b1", "1080p"), ("b2", "1080p")])])
        XCTAssertEqual(chosen(all, nobody: ["b1"]), "b b2")
        XCTAssertEqual(chosen(all, nobody: ["b1", "b2"]), "a a1")
        XCTAssertEqual(chosen(all, nobody: ["a1", "b1", "b2"]), "none")
    }

    func testItWaitsOnlyForTheOneItWouldPlay() throws {
        let all = try answer([("a", [("a1", "1080p")]), ("b", [("b1", "1080p")])])
        XCTAssertEqual(chosen(all, asking: ["b1"]), "waiting", "the button never changes under a click")
        XCTAssertEqual(chosen(all, asking: ["a1"]), "b b1")
        XCTAssertEqual(chosen(all, nobody: ["b1"], asking: ["a1"]), "waiting")
        let web = try answer([("b", [("http://127.0.0.1/x", "1080p")])])
        XCTAssertEqual(chosen(web), "b http://127.0.0.1/x")
        XCTAssertEqual(UsualWay.alike(in: all, usual).map(\.infoHash), ["a1", "b1"])
        XCTAssertTrue(UsualWay.alike(in: web, usual).isEmpty, "only a torrent is asked about")
    }

    func testAClickMakesItsQualityAndPluginTheUsual() throws {
        let ways = try answer([("a", [("a1", "720p"), ("a0", nil)])]).ways
        XCTAssertEqual(UsualWay.chosen(ways[0]), NextEpisode.Played(addonId: "a", quality: "720p"))
        XCTAssertNil(UsualWay.chosen(ways[1]), "one whose quality isn't known leaves the usual as it was")
        XCTAssertEqual(UsualWay.label(ways[0]), "Play · 720p")
    }

    func testItsKeptAProfilesOwnAndNoneUntilOneIsChosen() throws {
        let name = "usual-way-tests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertNil(UsualWay.saved(in: defaults))
        UsualWay.save(usual, in: defaults)
        XCTAssertEqual(UsualWay.saved(in: defaults), usual)
        XCTAssertTrue(ProfileSettings.belongsToProfile(UsualWay.key))
        XCTAssertFalse(SettingsCarrier.carried.contains(UsualWay.key), "this Mac's own")
        UsualWay.save(nil, in: defaults)
        XCTAssertNil(UsualWay.saved(in: defaults))
    }
}
