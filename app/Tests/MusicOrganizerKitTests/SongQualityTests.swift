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

    /// 27 Dec 2026: with nothing in use the menu stood at Safari, the first of the list, and the
    /// owner took it that downloads were going through Safari.
    func testTheBrowserMenuNamesNoneUntilOneIsPicked() {
        let two: [AccountStatus.MusicService.Browser] = [
            .init(id: "safari", name: "Safari"), .init(id: "brave", name: "Brave"),
        ]
        let none = AccountStatus.MusicService(browsers: two)
        XCTAssertEqual(DownloadSignIn.shown(none, picked: ""), "")
        XCTAssertEqual(DownloadSignIn.shown(none, picked: "brave"), "brave")
        XCTAssertEqual(DownloadSignIn.shown(none, picked: "netscape"), "")
        let brave = AccountStatus.MusicService(signedIn: true, browser: "brave", browsers: two)
        XCTAssertEqual(DownloadSignIn.shown(brave, picked: "safari"), "brave")
        XCTAssertFalse(two.contains { $0.id.isEmpty })  // "" is the menu's own, for none
    }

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
        XCTAssertEqual(DownloadSignIn.state(signIn), "Signed in with Premium, from Chrome")
        XCTAssertEqual(
            DownloadSignIn.checked(signIn, day: { _ in "7 Dec 2026" }),
            "Checked 7 Dec 2026: songs at 128 and 256 kbps")
        XCTAssertNil(signIn.works)  // from a check before 26 December

        let older = try decode(AccountStatus.self, #"{"spotify": {"signed_in": false, "redirect_uri": ""}}"#)
        XCTAssertNil(older.youtube)
        XCTAssertEqual(DownloadSignIn.state(older.youtube), "")
        let none = AccountStatus.MusicService(browsers: [.init(id: "safari", name: "Safari")])
        XCTAssertEqual(DownloadSignIn.state(none), "Not signed in")
        XCTAssertNil(DownloadSignIn.checked(none, day: { _ in "x" }))

        // An ordinary account (2026-12-26): signed in, and new songs come at 128.
        let ordinary = try decode(
            AccountStatus.self,
            """
            {"spotify": {"signed_in": false, "redirect_uri": ""},
             "youtube": {"signed_in": true, "browser": "chrome", "premium": false, "works": true,
                         "checked_at": "2026-12-07T10:00:00Z", \(browsers)}}
            """
        ).youtube
        XCTAssertEqual(DownloadSignIn.state(ordinary), "Signed in, from Chrome")
        XCTAssertEqual(
            DownloadSignIn.checked(ordinary, day: { _ in "7 Dec 2026" }),
            "Checked 7 Dec 2026: songs at 128 kbps (no Premium)")
        XCTAssertTrue(SongQuality.note(quality: "256", signIn: ordinary).hasPrefix("Premium wasn't found"))

        // Checked again, the browser is signed out: said, and what to do.
        let lost = AccountStatus.MusicService(
            signedIn: true, browser: "chrome", premium: false, works: false,
            checkedAt: "2026-12-07T10:00:00Z", browsers: [.init(id: "chrome", name: "Chrome")])
        XCTAssertEqual(DownloadSignIn.state(lost), "Not working, from Chrome")
        XCTAssertTrue(
            DownloadSignIn.checked(lost, day: { _ in "7 Dec 2026" })?
                .contains("downloads couldn't use it. See that Chrome is signed in") == true)
        XCTAssertTrue(SongQuality.note(quality: "256", signIn: lost).hasPrefix("Until the sign-in above works"))
        let before = AccountStatus.MusicService(
            signedIn: true, browser: "chrome", premium: false, checkedAt: "2026-12-07T10:00:00Z")
        XCTAssertEqual(
            DownloadSignIn.checked(before, day: { _ in "7 Dec 2026" }), "Checked 7 Dec 2026: Premium not found")
        for words in [DownloadSignIn.note, DownloadSignIn.howItsRead] {
            XCTAssertFalse(words.contains("YouTube"))
        }
        XCTAssertTrue(DownloadSignIn.note.contains("can limit or close an account"))
    }

    /// 2026-12-26: downloads resting because the service wants a sign-in say so, and what helps;
    /// any other rest says what it did.
    func testDownloadsWaitingForASignInSaySo() throws {
        let said = try decode(
            QueueStatus.self,
            """
            {"state": "paused_by_youtube", "reason": "The service asked us to slow down",
             "sign_in_note": "With a sign-in set up in Settings → Plugins → Downloads, they'd go on without waiting.",
             "resume_at": "2026-12-26T15:25:00Z", "queued": 5, "running": 0, "daily_count": 0,
             "daily_cap": 250, "daily_resume_at": null}
            """)
        XCTAssertEqual(
            said.holdUp { _ in "1:25 am" },
            "The service wants to check this Mac isn't a bot, so downloads are resting until 1:25 am, "
                + "then one tries again. With a sign-in set up in Settings → Plugins → Downloads, they'd go on "
                + "without waiting.")
        XCTAssertFalse(said.canResume)
        let plain = Wording.plain(answer: ["sign_in_note": "Safari isn't signed in to YouTube."])
        XCTAssertEqual(
            (plain as? [String: String])?["sign_in_note"],
            "Safari isn't signed in to the music service.")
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
        XCTAssertTrue(SongQuality.note(quality: "256", signIn: nil).hasPrefix("Until an account with Premium"))
        XCTAssertTrue(SongQuality.note(quality: "256", signIn: signedIn).hasPrefix("New songs come at 256"))
    }

    /// 2026-12-21: every download of a song failed from the build of 7 December on. The size
    /// was read as a whole number, which only the swap's is, so the app couldn't read the
    /// plan and never started it. This is the engine's own answer for one of them.
    func testAPlanOfOneSongIsReadAsTheEngineSendsIt() throws {
        let plan = try decode(
            PlanAnswer.self,
            """
            {"plan_id": "p_20261221-122342-a6234b", "summary": {"operations": 1, "downloads": 1,
             "videos": 0, "kept": 0, "est_minutes": 2, "days": 1, "disk_mb": 3.1,
             "low_confidence_adopts": 0, "skipped": {}}}
            """)
        XCTAssertEqual(plan.summary.operations, 1)
        XCTAssertEqual(plan.summary.diskMb, 3.1)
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
        XCTAssertTrue(words.contains("or a 256 kbps AAC file whose sound reaches 19 kHz"))
        XCTAssertTrue(
            words.contains("_Replaced folder, and once the swap is over Undo, here, puts them back. It needs about 1.2 GB more on the disk."))
        XCTAssertTrue(words.contains("about 1 day."))
        XCTAssertTrue(words.hasSuffix("Left out: 3 at 256 kbps already and 2 whose match you haven't confirmed."))
        XCTAssertFalse(words.contains("YouTube"))

        let one = try decode(
            PlanAnswer.self,
            #"{"plan_id": "p_4", "summary": {"operations": 1, "to_check": 1, "days": 1, "disk_mb": 8}}"#)
        XCTAssertTrue(SongQuality.swapWords(one.summary).contains("\n\nIt is a file of your own"))
        XCTAssertTrue(SongQuality.swapWords(one.summary).contains("Undo, here, puts them back.\n"))
        let big = try decode(
            PlanAnswer.self,
            """
            {"plan_id": "p_5", "summary": {"operations": 1308, "to_check": 1308, "days": 6,
             "disk_mb": 10464, "already": 1200, "in_queue": 4}}
            """)
        let bigWords = SongQuality.swapWords(big.summary)
        XCTAssertTrue(bigWords.hasPrefix("1,308 songs will be downloaded"))
        XCTAssertTrue(bigWords.contains("All of them are files of your own"))
        XCTAssertTrue(bigWords.hasSuffix("Left out: 1,200 at 256 kbps already and 4 the swap still going will do."))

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
        XCTAssertTrue(over.canUndo && !over.canStop)
        XCTAssertTrue(SongQuality.isSwapping(going))
        XCTAssertFalse(SongQuality.isSwapping(over) || SongQuality.isSwapping(nil))

        // Waiting for the sign-in, or for the owner's Resume (why is said under it): not that it carries
        // on by itself, nor that it's the sign-in when it isn't (2026-12-28).
        let held = try decode(
            QueueTally.self,
            #"{"batch_id": "b_1", "total": 150, "states": {"done": 40, "queued": 110}, "held": "Brave isn't signed in to YouTube."}"#)
        XCTAssertEqual(SongQuality.progress(held), "Swapping: 40 of 150 songs done. The rest are waiting.")
        XCTAssertNil(try decode(QueueTally.self, #"{"batch_id": null, "total": 0, "states": {}}"#).held)
    }

    func testTheEnginesSignInSentencesDontNameTheService() {
        let said = Wording.plain(
            "Brave isn't signed in to YouTube. Open music.youtube.com in Brave and sign in (for songs "
                + "at 256 kbps, with the account that has YouTube Music Premium), then check again in "
                + "Settings → Plugins → Downloads.")
        XCTAssertEqual(
            said,
            "Brave isn't signed in to the music service. Open the music service's website in Brave "
                + "and sign in (for songs at 256 kbps, with the account that has Premium), then check "
                + "again in Settings → Plugins → Downloads.")
        XCTAssertEqual(
            Wording.plain("Bear Media couldn't read your YouTube sign-in from Safari (denied)."),
            "Bear Media couldn't read your sign-in from Safari (denied).")
        XCTAssertEqual(
            Wording.plain("Sign in to YouTube Music Premium first: Settings → Plugins → Downloads → Song Quality."),
            "Sign in to Premium first: Settings → Plugins → Downloads → Song Quality.")
        XCTAssertFalse(
            Wording.plain(
                "Google Chrome is signed in to YouTube, but none of the 3 songs looked at was offered "
                    + "at 256 kbps, so YouTube Music Premium wasn't found on that account."
            ).contains("YouTube"))
    }
}

/// The 256 swap stopped, and undone (2026-12-28: it said it could be undone, and nothing in the app did it).
final class SwapStoppedTests: XCTestCase {
    private func tally(_ states: [String: Int], undone: Bool = false) -> QueueTally {
        QueueTally(batchId: "b", total: states.values.reduce(0, +), states: states, undone: undone)
    }

    func testStoppedWhileASongIsBeingSwapped() {
        let going = tally(["done": 5, "running": 1, "queued": 194])
        XCTAssertTrue(going.canStop && !going.isStopping && !going.canUndo)
        let stopping = tally(["done": 5, "running": 1, "cancelled": 194])
        XCTAssertTrue(stopping.isStopping && !stopping.canStop && !stopping.canUndo)
        XCTAssertEqual(
            SongQuality.progress(stopping),
            "Stopping, once the song being swapped now is finished: 5 of 200 songs done.")
        let stopped = tally(["done": 6, "cancelled": 194])
        XCTAssertTrue(stopped.canUndo && !stopped.isStopping)
        XCTAssertEqual(SongQuality.progress(stopped), "The last swap was stopped: 6 of 200 songs done.")
    }

    func testUndone() throws {
        let undone = tally(["done": 6], undone: true)
        XCTAssertFalse(undone.canUndo)
        XCTAssertEqual(SongQuality.progress(undone), "The last swap was undone.")
        XCTAssertFalse(tally(["needs_review": 3]).canUndo)  // nothing was swapped
        XCTAssertFalse(QueueTally(batchId: nil, total: 0, states: [:]).canUndo)
        XCTAssertTrue(SongQuality.undone(.butFor(1)).contains("but for 1 song changed or deleted since, left as it is"))
        XCTAssertTrue(SongQuality.undone(.failed("No.")).hasSuffix("couldn't be undone: No."))

        // As the engine says it, and as one from before said it.
        func read(_ words: String) throws -> QueueTally {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(QueueTally.self, from: Data(words.utf8))
        }
        XCTAssertTrue(try read(#"{"batch_id":"b","total":1,"states":{"done":1},"held":null,"undone":true}"#).undone)
        XCTAssertFalse(try read(#"{"batch_id":null,"total":0,"states":{},"held":null}"#).undone)

        // The one before it, which can be undone still (2026-12-29).
        let before = try read(
            #"{"batch_id":"a","total":9,"states":{"done":4,"cancelled":5},"undone":false,"earlier":"undone"}"#)
        XCTAssertTrue(before.canUndo)
        XCTAssertEqual(
            SongQuality.progress(before),
            "The last swap was undone. The one before it was stopped: 4 of 9 songs done.")
        let none = QueueTally(batchId: "a", total: 9, states: ["done": 4], earlier: "nothing")
        XCTAssertTrue(SongQuality.progress(none)!.hasPrefix("The last swap changed no songs. The one before it is over"))
        XCTAssertNil(try read(#"{"batch_id":"b","total":1,"states":{"done":1},"undone":true,"earlier":null}"#).earlier)
    }
}
