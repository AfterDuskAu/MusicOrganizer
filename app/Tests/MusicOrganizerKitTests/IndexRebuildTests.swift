import XCTest

@testable import MusicOrganizerKit

/// The library's index made again from the app (2026-12-23).
final class IndexRebuildTests: XCTestCase {
    func testItIsOfferedForAnIndexThatCantBeReadAndNothingElse() {
        XCTAssertTrue(
            IndexRebuild.mends(
                "The library's index (/x/index.sqlite) can't be read (file is not a database). It's only "
                    + "a cache: run `musicorg index rebuild` to make it again."))
        XCTAssertFalse(IndexRebuild.mends("The library's queue (/x/queue.sqlite) can't be read."))
        XCTAssertFalse(IndexRebuild.mends("The engine stopped unexpectedly."))
        XCTAssertFalse(IndexRebuild.problem.contains("musicorg"))
    }

    func testHowFarItHasGot() {
        var rebuild = IndexRebuild()
        XCTAssertNil(rebuild.share)
        rebuild.heard(["done": 0, "total": 1, "message": "Waiting for the download under way to finish…"])
        XCTAssertNil(rebuild.share)
        XCTAssertEqual(rebuild.message, "Waiting for the download under way to finish…")
        rebuild.heard(["done": 50, "total": 200, "message": "Reading the library's songs: Music/A/B/C.m4a"])
        XCTAssertEqual(rebuild.share, 0.25)
        rebuild.heard(["done": 60, "total": 200, "message": ""])
        XCTAssertEqual(rebuild.message, "Reading the library's songs: Music/A/B/C.m4a")
        rebuild.heard(["done": 300, "total": 200])
        XCTAssertEqual(rebuild.share, 1)
    }

    func testHowItEnded() {
        XCTAssertEqual(
            IndexRebuild.ended(["ok": true, "summary": ["library_tracks": 12]]).words, "Rebuilt: 12 songs.")
        XCTAssertEqual(
            IndexRebuild.ended(["ok": true, "summary": ["library_tracks": 1]]).words, "Rebuilt: 1 song.")
        XCTAssertEqual(
            IndexRebuild.ended(["ok": true, "summary": ["library_tracks": 12, "kept_tracks": 0]]).words,
            "Rebuilt: 12 songs.")
        // Some kept without being read (2026-12-24: "Rebuilt: 2 songs." while 4 were listed).
        XCTAssertEqual(
            IndexRebuild.ended(["ok": true, "summary": ["library_tracks": 2, "kept_tracks": 2]]).words,
            "Rebuilt: 2 songs read. 2 more couldn't be read just now (their folder is away, or they can't be "
                + "opened), so they were kept as they were.")
        XCTAssertEqual(
            IndexRebuild.ended(["ok": true, "summary": ["library_tracks": 3, "kept_tracks": 1]]).words,
            "Rebuilt: 3 songs read. 1 more couldn't be read just now (its folder is away, or it can't be "
                + "opened), so it was kept as it was.")
        XCTAssertEqual(
            IndexRebuild.ended(["ok": true, "summary": ["library_tracks": 0, "kept_tracks": 4]]).words,
            "Rebuilt. 4 songs couldn't be read just now (their folder is away, or they can't be opened), so "
                + "they were kept as they were.")
        XCTAssertTrue(IndexRebuild.ended(["ok": true]).worked)
        let failed = IndexRebuild.ended(["ok": false, "error": "The drive is full."])
        XCTAssertFalse(failed.worked)
        XCTAssertEqual(failed.words, "The drive is full.")
        XCTAssertFalse(IndexRebuild.ended([:]).worked)
    }
}
