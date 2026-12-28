import XCTest

@testable import MusicOrganizerKit

/// A list that hasn't been read, or couldn't be, is never said to be empty (2026-12-28).
final class ListAskedTests: XCTestCase {
    func testOnlyAnAnswerSaysThereIsNothing() {
        let none = "No device is paired yet."
        XCTAssertEqual(ListAsked.answered.said(none: none), none)
        XCTAssertEqual(ListAsked.asking.said(none: none), "Looking…")
        XCTAssertEqual(ListAsked.failed.said(none: none), "This couldn't be read just now.")
    }

    func testNoNewVideosSaysWhy() {
        func said(_ reading: Bool, _ unasked: Bool, _ allWatched: Bool) -> String {
            ChannelNews.noneSaid(reading: reading, unasked: unasked, allWatched: allWatched)
        }
        XCTAssertEqual(said(true, true, true), "Looking at your channels…")
        XCTAssertEqual(said(false, false, false), "Nothing new was found.")
        XCTAssertEqual(said(false, true, false), "Your channels couldn't be looked at just now. ⌘R looks again.")
        // There are new ones, kept from before: they've all been watched, whether or not anybody answered.
        XCTAssertEqual(said(false, true, true), "You've watched or started all the newest ones.")
    }

    func testAListPutTogetherFromSeveralIsOnlyEmptyOnceAllAnswered() {
        XCTAssertEqual(ListAsked.of(shown: 0, answered: 3, asked: 3), .answered)
        XCTAssertEqual(ListAsked.of(shown: 0, answered: 2, asked: 3), .failed)
        XCTAssertEqual(ListAsked.of(shown: 0, answered: 0, asked: 3), .failed)
        XCTAssertEqual(ListAsked.of(shown: 4, answered: 1, asked: 3), .answered, "there's something to show")
    }

    func testASearchThatFoundNothingSaysWhoCouldntBeAsked() throws {
        let down = try JSONDecoder().decode(
            StreamsAnswer.Problem.self, from: Data(#"{"addon": "Films", "message": "It didn't answer."}"#.utf8))
        func said(_ problems: [StreamsAnswer.Problem] = [], tmdb: Bool = true, unread: Bool = false) -> String {
            let said = NothingFound.said(words: "Made Film", problems: problems, tmdbAnswered: tmdb, unread: unread)
            return "\(said.failed) \(said.problem)"
        }
        XCTAssertEqual(said(), "false Nothing was found for “Made Film”.")
        XCTAssertEqual(said([down], tmdb: false), "true Films: It didn't answer.")
        XCTAssertEqual(said(tmdb: false), "true Nothing was found for “Made Film” just now: TMDB couldn't be asked.")
        XCTAssertEqual(
            said(unread: true), "true Nothing was found for “Made Film” just now: one of your plugins couldn't be read yet.")
    }

    func testNoPluginHasAListOnlyOnceAllOfThemAreRead() {
        XCTAssertEqual(PluginLists.said(loaded: true, trouble: nil, unread: true, of: "anime"), PluginLists.unread)
        XCTAssertEqual(
            PluginLists.said(loaded: true, trouble: nil, of: "anime"),
            "None of your plugins lists anime. Add one that does in Settings → Plugins.")
        XCTAssertEqual(PluginLists.said(loaded: false, trouble: nil, unread: true, of: "anime"), "Loading…")
    }

    func testAFilmsOtherWaysAreOnlyNoneOnceEveryPluginWasAsked() {
        XCTAssertEqual(FilmStart.noOther(unsure: false), "No other way to play it was found.")
        XCTAssertTrue(FilmStart.noOther(unsure: true).contains("couldn't be asked"))
        // Its words say to try again: it can be, whatever other ways there are.
        XCTAssertTrue(FilmStart.triesTheSameAgain(FilmStart.noInternet))
        XCTAssertTrue(FilmStart.triesTheSameAgain(FilmStart.lost))
        XCTAssertFalse(FilmStart.triesTheSameAgain(FilmStart.nobody))
        XCTAssertTrue(FilmStart.fileGone("/Volumes/A disk that isn't here/Film.mp4").contains("isn't connected"))
        XCTAssertFalse(FilmStart.fileGone("/Users/someone/Movies/Film.mp4").contains("disk"))
    }

    /// A series in the Movies folder with no page: why, by what the plugins have said of it.
    func testASeriesFilesSayWhyTheyreAllThereIs() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var titles = KeptTitles()
        XCTAssertTrue(titles.whyFilesOnly("show", looking: true, now: now).hasPrefix("Looking for this series"))
        XCTAssertTrue(titles.whyFilesOnly("show", looking: false, now: now).contains("couldn't be asked"))
        titles.notFound("show", at: now)
        XCTAssertTrue(titles.whyFilesOnly("show", looking: true, now: now).hasPrefix("None of your plugins has"))
        XCTAssertTrue(titles.whyFilesOnly("show", looking: false, now: now).hasPrefix("None of your plugins has"))
    }

    /// What TMDB gave no answer about, by which of a title's facts it was.
    func testATitleIsOnlyUnknownForWhatWasNeverSaid() {
        var unknown = FactsUnknown()
        XCTAssertNil(unknown.why(["a"], wanted: ["rating"]))
        // Its rating was said before; its language is what never came.
        unknown.gaveUp("a", fields: ["rating", "language"], known: ["rating"], why: "Away.")
        XCTAssertNil(unknown.why(["a"], wanted: ["rating"]))
        XCTAssertEqual(unknown.why(["b", "a"], wanted: ["rating", "language"]), "Away.")
        // Asked again in vain: still only its language.
        unknown.gaveUp("a", fields: ["rating", "language"], known: ["rating", "language"], why: "Slow.")
        XCTAssertNil(unknown.why(["a"], wanted: ["rating"]))
        XCTAssertEqual(unknown.why(["a"], wanted: ["language"]), "Slow.")
        unknown.gaveUp("b", fields: ["rating"], known: [], why: "Away.")
        XCTAssertEqual(unknown.why(["a", "b"], wanted: ["rating"]), "Away.")
        unknown.answered("a")
        unknown.answered("b")
        XCTAssertNil(unknown.why(["a", "b"], wanted: ["rating", "language"]))
        XCTAssertEqual(unknown, FactsUnknown())
    }

    func testTheEngineSaysWhichListsAreNotReadYet() throws {
        func read(_ json: String) throws -> AddonsAnswer {
            try JSONDecoder().decode(AddonsAnswer.self, from: Data(json.utf8))
        }
        XCTAssertEqual(try read(#"{"addons": [], "unread": ["anime"]}"#).unread, ["anime"])
        XCTAssertNil(try read(#"{"addons": []}"#).unread)
    }
}
