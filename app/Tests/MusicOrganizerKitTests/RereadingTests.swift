import XCTest

@testable import MusicOrganizerKit

/// A reading of the library that fails is tried again before anything is said (2026-12-23).
final class RereadingTests: XCTestCase {
    func testItIsTriedTwiceMoreEachLaterThanTheLast() {
        XCTAssertEqual(Rereading.waits.count, 2)
        XCTAssertEqual(Rereading.waits, Rereading.waits.sorted())
    }

    func testWhatIsSaidKeepsTheEnginesReason() {
        let words = Rereading.words("The disk is full.")
        XCTAssertTrue(words.contains("as it was before"))
        XCTAssertTrue(words.contains("File → Reload Library"))
        XCTAssertTrue(words.hasSuffix("The disk is full."))
    }
}
