import XCTest

@testable import MusicOrganizerKit

/// A plugin gone quiet is named in Settings → Plugins (2026-12-25).
final class PluginAnswersTests: XCTestCase {
    func testEachPluginIsReadAgainOnceAWeek() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        XCTAssertTrue(PluginsAgain.isDue(last: nil, tried: nil, now: now))
        XCTAssertFalse(PluginsAgain.isDue(last: ago(24 * 6), tried: nil, now: now))
        XCTAssertTrue(PluginsAgain.isDue(last: ago(24 * 7), tried: ago(24 * 7), now: now))
        // None answered: not at every click, but again in an hour.
        XCTAssertFalse(PluginsAgain.isDue(last: nil, tried: ago(0.5), now: now))
        XCTAssertTrue(PluginsAgain.isDue(last: nil, tried: ago(1), now: now))
        // Read while the clock was a year ahead: not waited for.
        XCTAssertTrue(PluginsAgain.isDue(last: ago(-24 * 365), tried: nil, now: now))
    }

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private func day(_ day: Int, _ hour: Int = 20, month: Int = 12, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }
    private func asked(_ said: [String: Bool]) -> [PluginAsked] {
        said.sorted { $0.key < $1.key }.map { PluginAsked(addonId: $0.key, answered: $0.value) }
    }

    func testOneThatHasntAnsweredForAWeekIsNamed() {
        var answers = PluginAnswers()
        answers.heard(asked(["films": true, "gone": true]), at: day(3))
        for one in [4, 6, 9] { answers.heard(asked(["films": true, "gone": false]), at: day(one)) }
        XCTAssertNil(answers.quietSince("gone"))  // five days
        answers.heard(asked(["films": true, "gone": false]), at: day(11))
        XCTAssertEqual(answers.quietSince("gone"), day(3))
        XCTAssertNil(answers.quietSince("films"))
        // It answers again, and there's nothing to say.
        answers.heard(asked(["gone": true]), at: day(12))
        XCTAssertNil(answers.quietSince("gone"))
        answers.heard(asked(["films": true, "gone": false]), at: day(13))
        XCTAssertNil(answers.quietSince("gone"))
    }

    func testWithNoInternetNoneIsNamed() {
        var answers = PluginAnswers()
        answers.heard(asked(["films": true, "lists": true]), at: day(1))
        for one in 3...20 { answers.heard(asked(["films": false, "lists": false]), at: day(one)) }
        XCTAssertNil(answers.quietSince("films"))
        XCTAssertNil(answers.quietSince("lists"))
    }

    func testOneAskedByItselfCountsWhileAnotherAnsweredNotLongBefore() {
        var answers = PluginAnswers()
        for one in [1, 5, 9] {
            answers.heard(asked(["films": true]), at: day(one, 20))
            answers.heard(asked(["gone": false]), at: day(one, 20).addingTimeInterval(60))
        }
        // It hasn't answered since this was kept: the first day it didn't.
        XCTAssertEqual(answers.quietSince("gone"), day(1, 20).addingTimeInterval(60))
        // Hours after anything answered, nobody can say whose fault it is.
        var alone = PluginAnswers()
        for one in [1, 5, 9] {
            alone.heard(asked(["films": true]), at: day(one, 10))
            alone.heard(asked(["gone": false]), at: day(one, 20))
        }
        XCTAssertNil(alone.quietSince("gone"))
        // Its own answer just before says nothing of the internet now: that miss isn't counted, and
        // the week starts at the first that is.
        var itself = PluginAnswers()
        itself.heard(asked(["gone": true]), at: day(1, 20))
        itself.heard(asked(["gone": false]), at: day(1, 20).addingTimeInterval(60))
        itself.heard(asked(["films": true, "gone": false]), at: day(9))
        XCTAssertNil(itself.quietSince("gone"))
    }

    func testTheWords() {
        XCTAssertEqual(
            PluginAnswers.line(since: day(3), now: day(25), calendar: calendar), "Hasn't answered since 3 December")
        XCTAssertEqual(
            PluginAnswers.line(since: day(28, year: 2025), now: day(5, month: 1), calendar: calendar),
            "Hasn't answered since 28 December 2025")
    }

    func testOneTakenOutIsForgottenAndTheRestAreKept() throws {
        var answers = PluginAnswers()
        for one in [1, 5, 9] { answers.heard(asked(["films": true, "gone": false, "old": false]), at: day(one)) }
        answers.keep(only: ["films", "gone"])
        XCTAssertNil(answers.quietSince("old"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PluginAnswersTests"))
        defer { defaults.removePersistentDomain(forName: "PluginAnswersTests") }
        XCTAssertEqual(PluginAnswers.saved(in: defaults), PluginAnswers())
        answers.save(in: defaults)
        XCTAssertEqual(PluginAnswers.saved(in: defaults), answers)
        XCTAssertEqual(answers.quietSince("gone"), day(1))
        XCTAssertEqual(answers.quiet, ["gone"])
        // The plugins are the computer's, whichever profile is open.
        XCTAssertFalse(ProfileSettings.belongsToProfile(PluginAnswers.key))
    }

    func testTheEnginesAnswerSaysWhoWasAsked() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let said = #"{"sources":[],"problems":[],"asked":[{"addon_id":"a","answered":true},{"addon_id":"b","answered":false}]}"#
        let answer = try decoder.decode(StreamsAnswer.self, from: Data(said.utf8))
        XCTAssertEqual(answer.asked, asked(["a": true, "b": false]))
        // An engine from before this says nothing of it.
        let before = try decoder.decode(StreamsAnswer.self, from: Data(#"{"sources":[],"problems":[]}"#.utf8))
        XCTAssertNil(before.asked)
    }
}
