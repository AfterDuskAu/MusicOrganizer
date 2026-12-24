import XCTest

@testable import MusicOrganizerKit

/// A film opened with the app from the Finder, or dropped on its icon (2026-12-25).
final class OpenWithTests: XCTestCase {
    private func file(_ name: String) -> URL { URL(fileURLWithPath: "/Films/\(name)", isDirectory: false) }

    func testItWaitsForTheLibraryAndTheWindowAndIsPlayedOnce() {
        var asked = OpenWith()
        XCTAssertNil(asked.take(ready: true, seen: true))
        asked.given([file("A Film.mkv")])  // what started the app: nothing is ready yet
        XCTAssertNil(asked.take(ready: false, seen: false))
        XCTAssertNil(asked.take(ready: true, seen: false))  // in the menu bar, or under the loading screen
        XCTAssertNil(asked.take(ready: false, seen: true))
        XCTAssertEqual(asked.take(ready: true, seen: true), file("A Film.mkv"))
        XCTAssertNil(asked.take(ready: true, seen: true))
    }

    /// The Finder is no way round what a child's profile is kept to (2026-12-25).
    func testAChildsProfileIsKeptToWhatItMaySee() {
        var kid = Profile(id: "k", name: "Kid", libraryRoot: nil, isChild: true)
        XCTAssertNil(OpenWith.whyNot(in: kid, adult: false))
        XCTAssertNotNil(OpenWith.whyNot(in: kid, adult: true))
        kid.allowedRatings = ["G", "PG"]
        XCTAssertNotNil(OpenWith.whyNot(in: kid, adult: false))
        XCTAssertNotNil(OpenWith.whyNot(in: kid, adult: true))
        let owner = Profile(id: "o", name: "Owner", libraryRoot: nil)
        XCTAssertNil(OpenWith.whyNot(in: owner, adult: false))
        XCTAssertNil(OpenWith.whyNot(in: owner, adult: true))
    }

    func testTheNewestIsPlayedAndOneLetGoOfIsnt() {
        var asked = OpenWith()
        asked.given([file("A Film.mkv")])
        asked.given([file("B Film.mp4")])
        asked.given([])  // nothing: the one waiting stays
        XCTAssertEqual(asked.waiting, file("B Film.mp4"))
        asked.letGo()
        XCTAssertNil(asked.take(ready: true, seen: true))
    }

    func testOfSeveralTheFirstVideoIsPlayed() {
        func first(_ urls: [URL]) -> URL? {
            var asked = OpenWith()
            asked.given(urls)
            return asked.waiting
        }
        XCTAssertEqual(first([file("A Film.srt"), file("A Film.MKV"), file("B Film.mp4")]), file("A Film.MKV"))
        XCTAssertEqual(first([file("odd.bin")]), file("odd.bin"))  // the player says what's wrong with it
        XCTAssertNil(first([URL(fileURLWithPath: "/Films", isDirectory: true), URL(string: "https://films.invalid/a.mp4")!]))
    }

    /// Both apps' lists of what they open are the player's own endings, never as the standard app for them.
    func testTheAppsAreMadeToOpenTheKindsThePagesList() throws {
        let scripts = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts")
        for name in ["build_app.sh", "package_app.sh"] {
            let script = try String(contentsOf: scripts.appendingPathComponent(name), encoding: .utf8)
            let start = try XCTUnwrap(script.range(of: "<?xml"), name)
            let end = try XCTUnwrap(script.range(of: "</plist>"), name)
            let text = Data(script[start.lowerBound..<end.upperBound].utf8)
            let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: text, format: nil) as? [String: Any])
            let kinds = try XCTUnwrap(plist["CFBundleDocumentTypes"] as? [[String: Any]], name)
            XCTAssertEqual(Set(kinds.flatMap { $0["CFBundleTypeExtensions"] as? [String] ?? [] }), VideoFiles.endings, name)
            XCTAssertEqual(kinds.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }, ["public.movie"], name)
            XCTAssertTrue(kinds.allSatisfy { $0["LSHandlerRank"] as? String == "Alternate" }, name)
            XCTAssertTrue(kinds.allSatisfy { $0["CFBundleTypeRole"] as? String == "Viewer" }, name)
        }
    }
}
