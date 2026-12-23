import XCTest

@testable import MusicOrganizerKit

/// The film player's moon (the owner's yes, 2026-12-23).
final class SleepTimerTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    func testMinutesGoByTheClockWhetherTheFilmPlaysOrNot() {
        let timer = SleepTimer(.minutes(30), since: start)
        // The film's own place doesn't count: a paused film's clock goes on.
        XCTAssertEqual(timer.left(now: start.addingTimeInterval(60), time: 5, length: 3000), 29 * 60)
        XCTAssertEqual(timer.left(now: start.addingTimeInterval(60), time: 2000, length: 3000), 29 * 60)
        XCTAssertFalse(timer.isDue(left: timer.left(now: start.addingTimeInterval(1799), time: 0, length: 0)))
        XCTAssertTrue(timer.isDue(left: timer.left(now: start.addingTimeInterval(1800), time: 0, length: 0)))
        XCTAssertEqual(timer.label(left: 29 * 60 + 40.2), "29:41")
    }

    func testAfterThisEpisodeGoesByTheEpisodesEndAndNeverByTheClock() {
        let timer = SleepTimer(.afterThisEpisode, since: start)
        XCTAssertEqual(timer.left(now: start, time: 2580, length: 2600), 20)
        XCTAssertNil(timer.left(now: start, time: 0, length: 0), "its length isn't known yet")
        // It goes off at the episode's end, where the next one would start: not by a time.
        XCTAssertFalse(timer.isDue(left: 0))
        XCTAssertEqual(timer.label(left: 20), "This Episode")
    }

    func testTheSoundFadesOverTheLastFiveSeconds() {
        XCTAssertEqual(SleepTimer.loudness(left: nil), 1)
        XCTAssertEqual(SleepTimer.loudness(left: 60), 1)
        XCTAssertEqual(SleepTimer.loudness(left: 5), 1)
        XCTAssertEqual(SleepTimer.loudness(left: 2.5), 0.5, accuracy: 0.001)
        XCTAssertEqual(SleepTimer.loudness(left: 0), 0)
        XCTAssertEqual(SleepTimer.loudness(left: -3), 0)
    }
}
