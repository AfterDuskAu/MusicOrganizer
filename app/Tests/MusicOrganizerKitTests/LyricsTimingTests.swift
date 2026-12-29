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

    /// Lyrics looked up, taken away and read, put right on 2026-12-29.
    func testTimesWrittenWithTwoColonsAreTimes() {
        let lines = LRC.parse("[01:23:45]a\n[02:00:5]b")
        XCTAssertEqual(lines.map(\.time), [83.45, 120.5])
        XCTAssertEqual(lines.map(\.text), ["a", "b"])
        XCTAssertEqual(LRC.parse("[01:23:4567]a\n[1:2:x]b\n[1:2:3:4]c"), [])
    }

    func testLyricsASongIsShownWithCanBeTakenAwayInEditDetails() throws {
        func read(_ words: String) throws -> TrackLyrics {
            try JSONDecoder().decode(TrackLyrics.self, from: Data(words.utf8))
        }
        let heard = try read(#"{"synced": "[00:01.00]La", "plain": null, "how": "heard"}"#).toEdit(shown: [])
        XCTAssertTrue(heard.text == "[00:01.00]La" && heard.found)
        // A song with words of its own has those, and one with none an empty box.
        let shown = LRC.parse("[00:02.50]Published")
        let own = try read(#"{"synced": "[00:01.00]La", "plain": "La", "how": "heard"}"#).toEdit(shown: shown)
        XCTAssertTrue(own.text == "La" && !own.found)
        let timed = try read(#"{"synced": "[00:01.00]La", "plain": "La"}"#).toEdit(shown: shown)
        XCTAssertTrue(timed.text == "[00:01.00]La" && !timed.found)
        let none = try read(#"{"synced": null, "plain": null}"#)
        XCTAssertTrue(none.toEdit(shown: []).text.isEmpty && !none.toEdit(shown: []).found)
        // Published ones, found as it played: kept nowhere but in the app.
        let published = none.toEdit(shown: shown)
        XCTAssertTrue(published.text == "[00:02.50]Published" && published.found)
    }

    func testALibrarysSongIsLookedUpAsTheSongItIs() {
        let rip = Track(path: "Music/Band/Tune.mp3", title: "Tune", trackId: "t_1", sourceId: "vid")
        var asked = LyricsLookUp.asked(title: "Tune", artist: "Band", album: "", length: 230, for: rip)
        XCTAssertEqual(asked["path"] as? String, "Music/Band/Tune.mp3")
        XCTAssertNil(asked["video_id"])  // the engine's to say, with its length
        XCTAssertEqual(asked["duration_s"] as? Double, 230)
        XCTAssertNil(asked["album"])
        // One that isn't in the library is its own official track.
        let found = Track(path: "yt:vid", title: "Tune", sourceId: "vid")
        asked = LyricsLookUp.asked(title: "Tune", artist: "", album: "LP", length: nil, for: found)
        XCTAssertEqual(asked["video_id"] as? String, "vid")
        XCTAssertTrue(asked["path"] == nil && asked["duration_s"] == nil && asked["artist"] == nil)

        XCTAssertTrue(LyricsLookUp.nothingTimed(shown: true).contains("nothing timed"))
        XCTAssertTrue(LyricsLookUp.nothingTimed(shown: false).hasPrefix("No lyrics"))
    }
}
