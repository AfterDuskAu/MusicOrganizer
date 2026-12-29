import XCTest

@testable import MusicOrganizerKit

/// The terms and the privacy policy the app shows are the ones kept in `docs/`.
final class LegalTests: XCTestCase {
    private var docs: URL {
        URL(fileURLWithPath: #filePath)  // app/Tests/MusicOrganizerKitTests/LegalTests.swift
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("docs")
    }

    func testTheWordsInDocsAreTheWordsTheAppShows() throws {
        for (file, title, parts) in [
            ("TERMS.md", "Terms of Use", Legal.terms), ("PRIVACY.md", "Privacy Policy", Legal.privacy),
        ] {
            let page = docs.appendingPathComponent(file)
            if ProcessInfo.processInfo.environment["MUSICORG_WRITE_LEGAL"] != nil {
                try Legal.page(title, parts).write(to: page, atomically: true, encoding: .utf8)
            }
            let kept = try String(contentsOf: page, encoding: .utf8)
            XCTAssertEqual(
                kept, Legal.page(title, parts),
                "\(file) isn't what the app shows. Run this test with MUSICORG_WRITE_LEGAL=1 to write it afresh.")
        }
    }

    func testTheTermsSayWhoAnswersForWhatTheAppIsUsedFor() {
        let all = Legal.terms.map(\.text).joined(separator: " ")
        XCTAssertTrue(all.contains("solely the responsibility of the person using it"))
        XCTAssertTrue(all.contains("no warranty"))
        // The privacy policy doesn't name a service the app's words never name.
        XCTAssertFalse((Legal.terms + Legal.privacy).contains { $0.text.contains("YouTube") })
    }

    /// A film's plugins are told which it is when it has no subtitles (2026-12-24).
    func testThePrivacyPolicySaysWhatPluginsAreToldForSubtitles() throws {
        let leaves = try XCTUnwrap(Legal.privacy.first { $0.heading == "What leaves this computer" }).text
        XCTAssertTrue(leaves.contains("offer subtitles are told which film or episode it is"))
        XCTAssertTrue(leaves.contains("never the file's name, size"))
    }

    /// What the app asks without a click, and whom (2026-12-29: none of it was said).
    func testThePrivacyPolicySaysWhatIsAskedByItself() throws {
        let leaves = try XCTUnwrap(Legal.privacy.first { $0.heading == "What leaves this computer" }).text
        XCTAssertTrue(leaves.contains("your plugins are asked every few hours about the series you follow"))
        XCTAssertTrue(leaves.contains("The names of the video files in your Movies folder are asked of your plugins"))
        XCTAssertTrue(leaves.contains("TMDB is asked for its own lists"))
        XCTAssertTrue(leaves.contains("the table torrent programs share among themselves"))
        let sync = try XCTUnwrap(Legal.privacy.first { $0.heading == "Sync with your devices" }).text
        XCTAssertTrue(sync.contains("tells your home network its name"))
        let stays = try XCTUnwrap(Legal.privacy.first { $0.heading == "What stays on this computer" }).text
        for place in ["Application Support", "Preferences", "Caches", "Logs"] { XCTAssertTrue(stays.contains(place)) }
    }

    /// Update the Downloader (2026-12-24) asks the internet for something the app never did.
    func testThePrivacyPolicySaysADownloaderIsFetchedOnlyWhenAskedFor() throws {
        let leaves = try XCTUnwrap(Legal.privacy.first { $0.heading == "What leaves this computer" }).text
        XCTAssertTrue(leaves.contains("If you click Update the Downloader"))
        XCTAssertTrue(leaves.contains("never looked for by itself"))
    }

    /// What leaves the computer is said (2026-12-23): hearts travel with the watching, and so do
    /// their take-offs; a paired device is told its own profile's child mark and ratings, and which
    /// title each film it can copy is.
    func testThePrivacyPolicySaysHeartsAndAChildsRatingsGoToPairedDevices() throws {
        let sync = try XCTUnwrap(Legal.privacy.first { $0.heading == "Sync with your devices" }).text
        XCTAssertTrue(sync.contains("given a heart or a thumbs down"))
        XCTAssertTrue(sync.contains("take a heart or a thumbs down off"))
        XCTAssertTrue(sync.contains("whether its own profile here is a child's"))
        XCTAssertTrue(sync.contains("Recently Watched"))
        // One code for every device (2026-12-24): what each is told by it.
        XCTAssertTrue(sync.contains("pairs a phone player, or one account of a video app, with the profile that's open"))
        XCTAssertTrue(sync.contains("set up by it with every profile is told each profile's name"))
        // Which title each film in the Movies folder is (`sharing.film_titles`).
        XCTAssertTrue(sync.contains("which film or series each one is"))
    }
}
