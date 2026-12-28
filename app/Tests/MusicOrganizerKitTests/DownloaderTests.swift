import XCTest

@testable import MusicOrganizerKit

/// Update the Downloader (2026-12-24): when it's offered, its words, and the engine's answer.
final class DownloaderTests: XCTestCase {
    /// The words the engine puts in a sentence and the ones looked for here are the same.
    func testTheWordsLookedForAreTheEngines() throws {
        let engine = URL(fileURLWithPath: #filePath)  // app/Tests/MusicOrganizerKitTests/…
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("engine/musicorg/youtube.py")
        let source = try String(contentsOf: engine, encoding: .utf8)
        XCTAssertTrue(source.contains("MAY_NEED_UPDATING = \"\(Downloader.mayBeWhy)\""))
        // Nor are they changed on their way to the screen.
        XCTAssertEqual(Wording.plain(Downloader.mayBeWhy), Downloader.mayBeWhy)
    }

    func testItIsOfferedOnlyBesideASentenceThatSaysItMayBeWhy() {
        XCTAssertTrue(Downloader.isPerhapsWhy(
            "3 songs in a row couldn't be downloaded, each the same way… The downloader may need updating. "
                + "Then one song tries again. Downloads carry on by themselves from 9:41 pm."))
        XCTAssertFalse(Downloader.isPerhapsWhy(nil))
        XCTAssertFalse(Downloader.isPerhapsWhy("It's age-restricted."))
        XCTAssertFalse(Downloader.isPerhapsWhy(
            "The service is slowing this Mac down, so downloads are resting for a few hours."))
    }

    func testNotForAnEnginePackedInsideTheApp() {
        let app = URL(fileURLWithPath: "/Applications/Bear Media.app")
        XCTAssertFalse(Downloader.canUpdate(engine: app.appendingPathComponent(EngineProcess.packedEngine)))
        XCTAssertFalse(Downloader.canUpdate(engine: nil))
        XCTAssertTrue(Downloader.canUpdate(engine: URL(fileURLWithPath: "/project/.venv/bin/musicorg")))
    }

    func testAVersionIsTheDayItCameOut() {
        XCTAssertEqual(Downloader.dated("2026.12.12"), "12 December 2026")
        XCTAssertEqual(Downloader.dated("2026.1.2.1"), "2 January 2026")
        XCTAssertEqual(Downloader.dated("7.1"), "7.1")
        XCTAssertEqual(Downloader.dated("2026.13.1"), "2026.13.1")
        XCTAssertEqual(Downloader.named("2026.12.12"), "2026.12.12, from 12 December 2026")
        XCTAssertEqual(Downloader.named("7.1"), "7.1")
    }

    func testTheEnginesAnswerIsReadAndSaid() throws {
        let updated = try Downloader.read(Data(
            #"{"before": {"yt-dlp": "2026.12.12", "yt-dlp-ejs": null}, "after": {"yt-dlp": "2099.1.2", "yt-dlp-ejs": "0.9.0"}}"#
                .utf8))
        XCTAssertEqual([updated.from, updated.to], ["2026.12.12", "2099.1.2"])
        let said = Downloader.ended(.update, updated)
        XCTAssertEqual(said.title, "The Downloader Is Updated")
        XCTAssertTrue(said.text.contains("12 December 2026") && said.text.contains("2 January 2099"))
        XCTAssertTrue(Downloader.wentBack(updated).text.contains("the one you had: 2026.12.12"))

        let same = try Downloader.read(Data(
            #"{"before": {"yt-dlp": "2026.12.12"}, "after": {"yt-dlp": "2026.12.12"}}"#.utf8))
        XCTAssertFalse(same.isNew)
        XCTAssertEqual(Downloader.ended(.update, same).title, "There's No Newer Downloader")
    }

    func testWhyItCouldNotIsTheEnginesOwnSentence() {
        let failed = Data(#"{"ok": false, "error": {"exit_code": 1, "message": "No internet."}}"#.utf8)
        for (answer, words) in [(failed, "No internet."), (Data(), "nothing was changed")] {
            XCTAssertThrowsError(try Downloader.read(answer)) {
                XCTAssertTrue($0.localizedDescription.contains(words))
            }
        }
    }

    /// An engine started for another profile, on the same new downloader, isn't one that didn't answer.
    func testOnlyAnEngineThatDidNotAnswerIsGoneBackFrom() {
        XCTAssertEqual(Downloader.start(heard: "2099.1.2", starting: false), .answered)
        XCTAssertEqual(Downloader.start(heard: nil, starting: true), .starting)
        XCTAssertEqual(Downloader.start(heard: nil, starting: false), .didNotAnswer)
        // Started again for another reason while this waited: it isn't started a second time.
        XCTAssertTrue(Downloader.isInUse("2099.1.2", heard: "2099.1.2"))
        XCTAssertFalse(Downloader.isInUse("2099.1.2", heard: "2026.12.12"))
        XCTAssertFalse(Downloader.isInUse(nil, heard: nil))
    }

    func testWhatItWaitsForIsSaid() {
        let said = EngineWork.allCases.map(\.waiting)
        XCTAssertEqual(Set(said).count, EngineWork.allCases.count)
        // Another profile's (2026-12-28): what carries on when it's switched back to isn't asked about.
        let carriesOn = EngineWork.allCases.filter { $0.stoppedBySwitching(to: "Kids") == nil }
        XCTAssertEqual(Set(carriesOn), [.film, .lyrics, .covers])
        XCTAssertEqual(
            EngineWork.import.stoppedBySwitching(to: "Kids"),
            "This profile's import isn't finished. Switching to Kids stops it part way.")
        for words in said {
            XCTAssertTrue(words.hasPrefix("Waiting for "), words)
            XCTAssertEqual(Wording.plain(words), words)
        }
    }

    /// The command itself, with a stand-in for the engine that prints what it was asked.
    func testTheEnginesOwnProgramIsRun() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = folder.appendingPathComponent("musicorg")
        try #"""
        #!/bin/sh
        echo "Updating…" >&2
        echo "{\"before\": {\"yt-dlp\": \"$FROM\"}, \"after\": {\"yt-dlp\": \"$1 $2 $3\"}}"
        """#.write(to: engine, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.path)
        let changed = try await Downloader.run(.update, engine: engine, environment: ["FROM": "2026.12.12"])
        XCTAssertEqual(changed.from, "2026.12.12")
        XCTAssertEqual(changed.to, "doctor --update-ytdlp --json")
        let back = try await Downloader.run(.goBack, engine: engine)
        XCTAssertEqual(back.to, "doctor --rollback-ytdlp --json")
    }
}
