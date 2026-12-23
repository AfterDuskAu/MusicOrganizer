import XCTest

@testable import MusicOrganizerKit

/// What can't be read isn't empty, and is never saved over (2026-12-23, the second audit; the iPad's
/// rule of the same day, by the same names where they're the same).
final class KeptRecordsTests: XCTestCase {
    private func scratch() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "kept-\(UUID().uuidString)"))
    }

    private let film = #"{"id":"tt1","type":"movie","name":"One","posterShape":"poster","genres":[]}"#
    private let newer = #"{"id":"tt2","kind":"something a newer build writes"}"#

    func testAListIsReadEntryByEntry() throws {
        let defaults = try scratch()
        defaults.set(Data("[\(film),\(newer)]".utf8), forKey: Watchlist.key)
        XCTAssertEqual(Watchlist.saved(in: defaults).items.map(\.id), ["tt1"])
        defaults.set(Data("[\(film),\(newer)]".utf8), forKey: MediaFavourites.key)
        XCTAssertEqual(MediaFavourites.saved(in: defaults).items.map(\.id), ["tt1"])
        let entry = #"{"id":"v1","kind":"movie","name":"One","seconds":1,"length":2,"at":0}"#
        defaults.set(Data(#"[\#(entry),{"id":"v2","kind":"hologram"}]"#.utf8), forKey: WatchHistory.key)
        XCTAssertEqual(WatchHistory.saved(in: defaults).entries.map(\.id), ["v1"])
    }

    func testATableIsReadEntryByEntry() throws {
        let defaults = try scratch()
        defaults.set(Data(#"{"tt1:1:1":100,"tt1:1:2":"not a time"}"#.utf8), forKey: Finished.key)
        XCTAssertEqual(try XCTUnwrap(Finished.saved(in: defaults)).days.keys.sorted(), ["tt1:1:1"])
    }

    func testOneThatIsntAListAtAllIsPutAsideNeverSavedOver() throws {
        let defaults = try scratch()
        let spoiled = Data("{not json".utf8)
        defaults.set(spoiled, forKey: WatchHistory.key)
        XCTAssertTrue(WatchHistory.saved(in: defaults).entries.isEmpty)
        XCTAssertEqual(defaults.data(forKey: WatchHistory.key + ".unreadable"), spoiled)
        XCTAssertNil(defaults.object(forKey: WatchHistory.key))
        // Saved now, the one put aside is still there; read again, it isn't put aside twice.
        WatchHistory([WatchHistory.Entry(id: "v1", kind: .movie, name: "One")]).save(in: defaults)
        XCTAssertEqual(defaults.data(forKey: WatchHistory.key + ".unreadable"), spoiled)
        defaults.set(spoiled, forKey: WatchHistory.key)
        _ = WatchHistory.saved(in: defaults)
        XCTAssertNil(defaults.object(forKey: WatchHistory.key + ".unreadable2"))
        // Another one that can't be read goes beside it, not over it.
        defaults.set(Data("[[[".utf8), forKey: WatchHistory.key)
        _ = WatchHistory.saved(in: defaults)
        XCTAssertEqual(defaults.data(forKey: WatchHistory.key + ".unreadable"), spoiled)
        XCTAssertEqual(defaults.data(forKey: WatchHistory.key + ".unreadable2"), Data("[[[".utf8))
    }

    func testWhatsWatchedThatCantBeReadIsPutAsideBeforeItsMadeAgain() throws {
        let defaults = try scratch()
        defaults.set(Data("[1,2,3]".utf8), forKey: Finished.key)  // a list, not a table
        XCTAssertNil(Finished.saved(in: defaults))
        XCTAssertEqual(defaults.data(forKey: Finished.key + ".unreadable"), Data("[1,2,3]".utf8))
    }

    func testTheProfilesAreReadProfileByProfile() throws {
        var list = ProfileList(firstNamed: "D", libraryRoot: "/Music/D")
        _ = try list.add(name: "C", libraryRoot: "/Music/C")
        var json = try XCTUnwrap(String(data: try JSONEncoder().encode(list), encoding: .utf8))
        json = json.replacingOccurrences(of: #""profiles":["#, with: #""profiles":[{"id":"x","shape":"new"},"#)
        let read = try XCTUnwrap(ProfileList.read(Data(json.utf8)))
        XCTAssertEqual(read.profiles.map(\.name), ["D", "C"])
        XCTAssertEqual(read.currentId, list.currentId)
        XCTAssertNil(ProfileList.read(Data(#"{"profiles":[],"currentId":"x"}"#.utf8)))
        XCTAssertNil(ProfileList.read(Data("nonsense".utf8)))
        // The profile that was open can't be read: its records are the ones in use, so the list isn't
        // taken (it's put aside whole) rather than their being taken for another profile's.
        let openOne = json.replacingOccurrences(of: #""currentId":"\#(list.currentId)""#, with: #""currentId":"x""#)
        XCTAssertNil(ProfileList.read(Data(openOne.utf8)))
        // And a list put aside stays the computer's, never carried off with a profile.
        XCTAssertFalse(ProfileSettings.belongsToProfile("profiles.unreadable"))
        XCTAssertFalse(ProfileSettings.belongsToProfile("profiles.unreadable2"))
    }

    func testARecordPutAsideInAProfilePutAwayGoesBesideOneBefore() {
        let stash: [String: Any] = ["watchHistory": Data("a".utf8), "watchHistory.unreadable": Data("b".utf8)]
        let after = KeptRecords.puttingAside("watchHistory", in: stash)
        XCTAssertNil(after["watchHistory"])
        XCTAssertEqual(after["watchHistory.unreadable"] as? Data, Data("b".utf8))
        XCTAssertEqual(after["watchHistory.unreadable2"] as? Data, Data("a".utf8))
        // The same again isn't kept twice.
        let again = KeptRecords.puttingAside("watchHistory", in: ["watchHistory": Data("b".utf8), "watchHistory.unreadable": Data("b".utf8)])
        XCTAssertEqual(again.count, 1)
    }

    func testTitlesNamedByTheAppNeverPushOutPastedOnes() {
        func titled(_ id: String) -> MediaItem {
            MediaItem(id: id, type: "series", name: id, poster: nil, posterShape: "poster", year: nil, rating: nil, genres: [])
        }
        var marked = MarkedTitles((0..<MarkedTitles.most - 1).map { titled("p\($0)") })
        let kept = marked.noteSpare([titled("p3"), titled("new1"), titled("new2")])
        XCTAssertEqual(kept, ["p3", "new1"])  // one known already; room for one more
        XCTAssertEqual(marked.items.count, MarkedTitles.most)
        XCTAssertEqual(marked.items.first?.id, "p0")
        XCTAssertEqual(marked.items.last?.id, "new1")
    }
}
