import XCTest

@testable import MusicOrganizerKit

/// Settings → Downloads → Song Quality (2026-12-07): the engine's answers read, and what
/// the section says. None of it names the service.
final class SongQualityTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: Data(json.utf8))
    }

    private let browsers = """
        "browsers": [{"id": "safari", "name": "Safari"}, {"id": "chrome", "name": "Chrome"}]
        """

    func testTheSignInIsRead() throws {
        let status = try decode(
            AccountStatus.self,
            """
            {"spotify": {"signed_in": false, "redirect_uri": ""},
             "youtube": {"signed_in": true, "browser": "chrome", "premium": true,
                         "checked_at": "2026-12-07T10:00:00Z", \(browsers)}}
            """)
        let signIn = try XCTUnwrap(status.youtube)
        XCTAssertEqual(signIn.browserName, "Chrome")
        XCTAssertEqual(SongQuality.state(signIn), "Premium, from Chrome")
        XCTAssertEqual(SongQuality.checked(signIn, day: { _ in "7 Dec 2026" }), "Premium found 7 Dec 2026")

        let older = try decode(AccountStatus.self, #"{"spotify": {"signed_in": false, "redirect_uri": ""}}"#)
        XCTAssertNil(older.youtube)
        XCTAssertEqual(SongQuality.state(older.youtube), "")
        let none = AccountStatus.MusicService(browsers: [.init(id: "safari", name: "Safari")])
        XCTAssertEqual(SongQuality.state(none), "Not signed in")
        XCTAssertNil(SongQuality.checked(none, day: { _ in "x" }))
    }

    func testTheChoiceAndWhatItSays() throws {
        let settings = try decode(
            EngineSettings.self,
            """
            {"daily_cap": 250, "daily_cap_default": 250, "daily_cap_max": 1000,
             "song_quality": "256", "song_qualities": ["128", "256"]}
            """)
        XCTAssertEqual(SongQuality.chosen(settings), "256")
        XCTAssertEqual(SongQuality.chosen(nil), "128")
        XCTAssertEqual(SongQuality.choices.map(\.value), settings.songQualities)

        let signedIn = AccountStatus.MusicService(signedIn: true, browser: "safari", premium: true)
        XCTAssertTrue(SongQuality.note(quality: "128", signIn: signedIn).hasPrefix("New songs come at 128"))
        XCTAssertTrue(SongQuality.note(quality: "256", signIn: nil).hasPrefix("Until Premium is signed in"))
        XCTAssertTrue(SongQuality.note(quality: "256", signIn: signedIn).hasPrefix("New songs come at 256"))
    }

    func testWhatTheSwapWillDoIsSaidFirst() throws {
        let plan = try decode(
            PlanAnswer.self,
            """
            {"plan_id": "p_1", "summary": {"operations": 150, "downloads": 150, "est_minutes": 225,
             "days": 1, "disk_mb": 1200, "to_check": 40, "already": 3, "unconfirmed": 2,
             "no_track": 0}}
            """)
        let words = SongQuality.swapWords(plan.summary)
        XCTAssertTrue(words.hasPrefix("150 songs will be downloaded again at 256 kbps"))
        XCTAssertTrue(words.contains("40 of them are files of your own"))
        XCTAssertTrue(words.contains("_Replaced folder, about 1.2 GB, and the swap can be undone"))
        XCTAssertTrue(words.contains("about 1 day."))
        XCTAssertTrue(words.hasSuffix("Left out: 3 at 256 kbps already and 2 whose match you haven't confirmed."))
        XCTAssertFalse(words.contains("YouTube"))

        let done = try decode(
            PlanAnswer.self,
            #"{"plan_id": "p_2", "summary": {"operations": 0, "already": 9, "unconfirmed": 0, "no_track": 0}}"#)
        XCTAssertEqual(SongQuality.nothingToSwap(done.summary), "Every song is at 256 kbps already.")
        let stuck = try decode(
            PlanAnswer.self,
            #"{"plan_id": "p_3", "summary": {"operations": 0, "already": 1, "no_track": 4}}"#)
        XCTAssertEqual(
            SongQuality.nothingToSwap(stuck.summary),
            "There are no songs to swap: 1 at 256 kbps already and 4 with no track on the music service.")
    }

    func testHowFarTheSwapHasGot() throws {
        XCTAssertNil(SongQuality.progress(nil))
        let none = try decode(QueueTally.self, #"{"batch_id": null, "total": 0, "states": {}}"#)
        XCTAssertNil(SongQuality.progress(none))
        let going = QueueTally(
            batchId: "b_1", total: 150, states: ["done": 40, "needs_review": 1, "queued": 108, "running": 1])
        XCTAssertEqual(
            SongQuality.progress(going),
            "Swapping: 40 of 150 songs done, 1 left as it was. The queue carries on by itself.")
        let over = QueueTally(batchId: "b_1", total: 150, states: ["done": 147, "needs_review": 2, "failed": 1])
        XCTAssertEqual(SongQuality.progress(over), "The last swap is over: 147 of 150 songs done, 3 left as they were.")
    }
}
