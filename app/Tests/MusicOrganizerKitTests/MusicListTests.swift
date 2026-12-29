import XCTest

@testable import MusicOrganizerKit

/// The Mac app's music side, put right on 2026-12-24.
final class MusicListTests: XCTestCase {
    private func song(_ id: String?, _ path: String) -> Track {
        Track(path: path, title: path, trackId: id)
    }

    func testWhatsPickedIsStillWhatWasPickedInTheListAsItIsNow() {
        let a = song("a", "A.m4a"), b = song("b", "B.m4a"), c = song("c", "C.m4a")
        // The song that's playing ends, and Most Played has it higher up.
        XCTAssertEqual(PickedSongs.following([0, 1], from: [a, b, c], to: [c, a, b]), [1, 2])
        // One arrives above them in Downloads; another goes.
        XCTAssertEqual(PickedSongs.following([1], from: [a, b, c], to: [song("n", "N.m4a"), a, b, c]), [2])
        XCTAssertEqual(PickedSongs.following([0, 1], from: [a, b, c], to: [b, c]), [0])
        // Given other names, it has another file; and one with no id goes by its file.
        XCTAssertEqual(PickedSongs.following([0], from: [a, b], to: [b, song("a", "New.m4a")]), [1])
        XCTAssertEqual(
            PickedSongs.following([0], from: [song(nil, "Z.mp3"), b], to: [b, song(nil, "Z.mp3")]), [1])
        // Another song that has taken its file's name isn't it.
        XCTAssertEqual(PickedSongs.following([0], from: [a, b], to: [song("x", "A.m4a"), b]), [])
        // The same list, a longer one, and nothing picked.
        XCTAssertEqual(PickedSongs.following([0, 2], from: [a, b, c], to: [a, b, c]), [0, 2])
        XCTAssertEqual(PickedSongs.following([], from: [a], to: [b]), [])
        XCTAssertEqual(PickedSongs.following([5], from: [a], to: [a, b]), [])
    }

    func testAPlaylistsPickedRowsFollowItsSongs() {
        // The two picked were deleted from the library: the ones that moved up aren't picked.
        XCTAssertEqual(PickedSongs.following([0, 1], from: ["a", "b", "c", "d"], to: ["c", "d"]), [])
        XCTAssertEqual(PickedSongs.following([1, 3], from: ["a", "b", "c", "d"], to: ["b", "c", "d"]), [0, 2])
        // A song that's in it twice: the line that was picked, and none once it's in it once.
        XCTAssertEqual(PickedSongs.following([2], from: ["a", "b", "a"], to: ["n", "a", "b", "a"]), [3])
        XCTAssertEqual(PickedSongs.following([2], from: ["a", "b", "a"], to: ["a", "b"]), [])
        // The same list, a new order, and a place that isn't in it.
        XCTAssertEqual(PickedSongs.following([0, 2], from: ["a", "b", "c"], to: ["a", "b", "c"]), [0, 2])
        XCTAssertEqual(PickedSongs.following([0], from: ["a", "b", "c"], to: ["b", "c", "a"]), [2])
        XCTAssertEqual(PickedSongs.following([7], from: ["a"], to: ["a", "b"]), [])
    }

    func testAFoundSongIsHandedBackAsItWasFound() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let found = try decoder.decode(
            SearchResult.self,
            from: Data(
                #"""
                {"video_id": "abcdefghijk", "title": "Tune", "artists": ["The Band"], "album": "Record",
                 "album_browse_id": "MPREb_x", "duration_s": 201, "is_explicit": true,
                 "video_type": "MUSIC_VIDEO_TYPE_ATV", "year": "2004", "plays": "497M"}
                """#.utf8))
        let given = try XCTUnwrap(found.candidate)
        XCTAssertEqual(given["video_id"] as? String, "abcdefghijk")
        XCTAssertEqual(given["album_browse_id"] as? String, "MPREb_x")
        XCTAssertEqual(given["video_type"] as? String, "MUSIC_VIDEO_TYPE_ATV")
        XCTAssertEqual(given["duration_s"] as? Int, 201)
        XCTAssertEqual(given["year"] as? String, "2004")
        // A SoundCloud track says no kind; one the engine never gave as a song is looked up.
        XCTAssertNotNil(SearchResult(videoId: "sc:12", title: "Mix", artists: ["Someone"]).candidate)
        XCTAssertNil(SearchResult(videoId: "abcdefghijk", title: "Clip", artists: []).candidate)
        // Kept in the queue by a version before this one, it's still read.
        XCTAssertNil(
            try JSONDecoder().decode(
                SearchResult.self, from: Data(#"{"videoId": "a", "title": "T", "artists": []}"#.utf8)
            ).candidate)
    }

    func testHowOftenABrokenConnectionIsTakenUpAgain() {
        // Before anything has come: soon given up, so another address is asked for.
        XCTAssertEqual((1...4).map { FetchTries.wait(after: $0, begun: false) }, [0.5, 0.5, 0.5, nil])
        // Part way, with minutes of the song here: half a minute without a connection is lived through.
        let waits = (1...7).map { FetchTries.wait(after: $0, begun: true) }
        XCTAssertEqual(waits.last, .some(nil))
        XCTAssertGreaterThanOrEqual(waits.compactMap { $0 }.reduce(0, +), 30)
    }
}
