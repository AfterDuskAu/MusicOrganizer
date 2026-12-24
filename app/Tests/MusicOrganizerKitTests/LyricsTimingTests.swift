import XCTest

@testable import MusicOrganizerKit

/// Lyrics that time themselves, and the uploads a search offers (2026-12-21).
final class LyricsTimingTests: XCTestCase {
    private func untimed(
        synced: Bool, video: String? = nil, fits: Bool = true, timed: Bool = false
    ) -> String? {
        LyricsTiming.untimed(
            path: "a.mp3", synced: synced, video: video, videoFits: fits, timedToVideo: timed)
    }

    func testWhatHasNoLyricsInTimeWithIt() {
        XCTAssertNil(untimed(synced: true))
        XCTAssertEqual(untimed(synced: false), "a.mp3")
        // A video as long as the song keeps the song's times; another cut has none of its own.
        XCTAssertNil(untimed(synced: true, video: "v"))
        XCTAssertEqual(untimed(synced: true, video: "v", fits: false), "a.mp3|v")
        XCTAssertNil(untimed(synced: true, video: "v", fits: false, timed: true))
        XCTAssertEqual(untimed(synced: false, video: "v"), "a.mp3|v")
    }

    func testEachIsTriedOnceInAWhile() {
        var timing = LyricsTiming()
        let start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(timing.isDue("a.mp3", now: start))
        timing.noteTried("a.mp3", now: start)
        XCTAssertFalse(timing.isDue("a.mp3", now: start + 3600))
        XCTAssertTrue(timing.isDue("a.mp3|v", now: start + 3600))
        XCTAssertTrue(timing.isDue("a.mp3", now: start + 6 * 3600))
    }

    /// 2026-12-24: with the internet away, a song's one try was spent on nothing for six hours.
    func testOneThatCouldntBeAskedAboutIsntSpent() {
        var timing = LyricsTiming()
        let start = Date(timeIntervalSince1970: 1_000_000)
        timing.noteTried("a.mp3", now: start)
        timing.noteFailed("a.mp3", now: start + 5)
        XCTAssertFalse(timing.isDue("a.mp3", now: start + 60))  // not over and over
        XCTAssertTrue(timing.isDue("a.mp3", now: start + 5 + 600))
        timing.internetIsBack()
        XCTAssertTrue(timing.isDue("a.mp3", now: start + 60))
        // Tried again and answered: that one waits as ever, whatever the internet does.
        timing.noteTried("a.mp3", now: start + 60)
        timing.internetIsBack()
        XCTAssertFalse(timing.isDue("a.mp3", now: start + 3600))
    }

    func testNoLyricsIsToldFromNotKnowing() throws {
        func asked(_ answer: String) throws -> Bool {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(TrackLyrics.self, from: Data(answer.utf8)).couldntBeAsked
        }
        XCTAssertTrue(try asked(#"{"synced": null, "plain": null, "complete": false}"#))
        XCTAssertFalse(try asked(#"{"synced": null, "plain": null, "complete": true}"#))
        XCTAssertFalse(try asked(#"{"synced": null, "plain": "Words", "complete": false}"#))
        XCTAssertFalse(try asked(#"{"synced": null, "plain": null}"#))  // `library.lyrics`
    }

    func testWhenUploadsAreLookedFor() {
        let song = SearchResult(videoId: "one", title: "Tune", artists: ["The Band"], album: "Record")
        // Every word typed is in a release: that's what was wanted.
        XCTAssertFalse(UploadSearch.isWanted(for: "band tune", among: [song]))
        XCTAssertFalse(UploadSearch.isWanted(for: "the band’s", among: [
            SearchResult(videoId: "two", title: "x", artists: ["Bands"])
        ]))
        XCTAssertTrue(UploadSearch.isWanted(for: "band pulse of a soldier", among: [song]))
        XCTAssertTrue(UploadSearch.isWanted(for: "band tune mashup", among: [song]))
        XCTAssertTrue(UploadSearch.isWanted(for: "band", among: []))
        XCTAssertFalse(UploadSearch.isWanted(for: "  ", among: [song]))
    }

    func testAnUploadIsKeptUnderTheNamesItWasShownBy() {
        let given = UploadSearch.candidate(
            SearchResult(
                videoId: "abcdefghijk", title: "Tune (Mashup)", artists: ["A", "B"], durationS: 201.6,
                thumbnail: "https://example.invalid/p.jpg"))
        XCTAssertEqual(given["title"] as? String, "Tune (Mashup)")
        XCTAssertEqual(given["artists"] as? [String], ["A", "B"])
        XCTAssertEqual(given["duration_s"] as? Int, 201)
        XCTAssertEqual(given["video_type"] as? String, "MUSIC_VIDEO_TYPE_UGC")
    }
}
