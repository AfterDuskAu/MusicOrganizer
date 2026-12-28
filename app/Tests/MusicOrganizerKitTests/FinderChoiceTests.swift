import XCTest

@testable import MusicOrganizerKit

/// A Finder's genre menus and its askings (the owner's three reports of 2026-10-17).
final class FinderChoiceTests: XCTestCase {
    func testChoosingAGenreEmptiesTheSecond() {
        var choice = GenreChoice(genre: "Drama", also: "Action")
        choice.choose(genre: "Comedy")
        XCTAssertEqual(choice, GenreChoice(genre: "Comedy", also: ""))
        // The old second genre as the new first: still empty, never "Action and Action".
        choice = GenreChoice(genre: "Drama", also: "Action")
        choice.choose(genre: "Action")
        XCTAssertEqual(choice, GenreChoice(genre: "Action", also: ""))
        // Every Genre again: nothing for a second to narrow.
        choice = GenreChoice(genre: "Drama", also: "Action")
        choice.choose(genre: "")
        XCTAssertEqual(choice, GenreChoice())
    }

    func testTheSameGenreAgainKeepsTheSecond() {
        var choice = GenreChoice(genre: "Drama", also: "Action")
        choice.choose(genre: "Drama")
        XCTAssertEqual(choice, GenreChoice(genre: "Drama", also: "Action"))
    }

    func testAnotherListEmptiesBothTheSameListKeepsThem() {
        var choice = GenreChoice(genre: "Drama", also: "Action")
        choice.choose(list: "cinemeta|top", over: "cinemeta|top")  // a way back from a search
        XCTAssertEqual(choice, GenreChoice(genre: "Drama", also: "Action"))
        choice.choose(list: "cinemeta|year", over: "cinemeta|top")
        XCTAssertEqual(choice, GenreChoice())
        // And a genre chosen on the new list doesn't bring the old "and Action" back.
        choice.choose(genre: "2026")
        XCTAssertEqual(choice, GenreChoice(genre: "2026", also: ""))
    }

    /// A genre clicked on a title's page (2026-12-25): the list it opens in, by that list's name.
    func testAGenreOpensInTheListThatHasIt() throws {
        let tmdb = ["Action", "Science Fiction", "Drama"]
        let plugins = ["Action", "Sci-Fi", "Western"]
        let years = ["2026", "2025"]
        let first = try XCTUnwrap(GenreChoice.opening("Sci-Fi", among: [tmdb, years, plugins], first: nil))
        XCTAssertEqual(first.list, 0)
        XCTAssertEqual(first.genre, "Science Fiction")
        // The list chosen in the Finder, when it has it.
        let chosen = try XCTUnwrap(GenreChoice.opening("Science Fiction", among: [tmdb, years, plugins], first: 2))
        XCTAssertEqual(chosen.list, 2)
        XCTAssertEqual(chosen.genre, "Sci-Fi")
        // It hasn't: the first that has.
        XCTAssertEqual(GenreChoice.opening("Drama", among: [tmdb, years, plugins], first: 1)?.list, 0)
        XCTAssertEqual(GenreChoice.opening("Western", among: [tmdb, years, plugins], first: 0)?.list, 2)
        // None has: no button.
        XCTAssertNil(GenreChoice.opening("Film-Noir", among: [tmdb, years, plugins], first: 0))
        XCTAssertNil(GenreChoice.opening("Drama", among: [], first: nil))
        XCTAssertNil(GenreChoice.opening("Drama", among: [years], first: 7))  // a list gone since
    }

    /// A row put on Home from one of TMDB's lists, asked of a plugin's (2026-12-29: it was asked with no
    /// genre at all, and showed the whole Popular list).
    func testAHomeRowIsAskedByItsListsOwnGenres() {
        let plugins = ["Action", "Sci-Fi", "Western", "War"]
        XCTAssertEqual(
            GenreChoice.asked("Science Fiction", also: "Action", of: plugins), GenreChoice(genre: "Sci-Fi", also: "Action"))
        XCTAssertEqual(GenreChoice.asked("Western", also: "", of: plugins), GenreChoice(genre: "Western"))
        XCTAssertNil(GenreChoice.asked("Music", also: "", of: plugins))
        XCTAssertNil(GenreChoice.asked("Action", also: "Music", of: plugins))
        // Two names for one of the list's: asked once.
        XCTAssertEqual(
            GenreChoice.asked("Science Fiction", also: "Sci-Fi", of: plugins), GenreChoice(genre: "Sci-Fi"))
        XCTAssertTrue(
            EmptyRow.noSuchGenre("Action", also: "Music", of: plugins).contains("no genre called Music, so"))
        XCTAssertTrue(
            EmptyRow.noSuchGenre("News", also: "Music", of: plugins).contains("called News or Music, so"))
    }

    func testAGenresOwnNameComesBeforeOneThatOnlyHasIt() {
        let series = ["Action & Adventure", "Sci-Fi & Fantasy", "Fantasy", "Adventure"]
        XCTAssertEqual(GenreChoice.opening("fantasy", among: [series], first: nil)?.genre, "Fantasy")
        XCTAssertEqual(GenreChoice.opening("Science Fiction", among: [series], first: nil)?.genre, "Sci-Fi & Fantasy")
        XCTAssertEqual(GenreChoice.opening("Adventure & Action", among: [series], first: nil)?.genre, "Action & Adventure")
    }

    // MARK: a row of Home's with no cards (2026-12-24)

    func testAnEmptyRowSaysWhy() {
        func said(
            loaded: Bool = true, trouble: String? = nil, hasList: Bool = true, problem: String? = nil,
            turnedAway: Bool = false, goesOn: Bool = false, unrated: String? = nil
        ) -> String {
            EmptyRow.said(
                loaded: loaded, trouble: trouble, hasList: hasList, problem: problem, turnedAway: turnedAway,
                goesOn: goesOn, unrated: unrated)
        }
        XCTAssertEqual(said(), "Loading…")
        XCTAssertEqual(said(loaded: false, hasList: false), "Loading…")
        XCTAssertEqual(said(loaded: false, trouble: "No internet."), "No internet.")
        // No plugin gives it: said, where it was "Loading…" for good.
        XCTAssertEqual(said(hasList: false), "None of your plugins gives this list.")
        // One of the app's own with such lists hasn't been read yet (2026-12-28).
        XCTAssertEqual(
            EmptyRow.said(
                loaded: true, trouble: nil, hasList: false, problem: nil, turnedAway: false, goesOn: false,
                unread: true), PluginLists.unread)
        XCTAssertEqual(said(problem: "Nothing was found."), "Nothing was found.")
        XCTAssertEqual(said(turnedAway: true, goesOn: true), "Loading…")
        XCTAssertEqual(said(turnedAway: true), "Nothing here is rated for this profile.")
        // TMDB couldn't say what they're rated: that isn't that they aren't (2026-12-28).
        XCTAssertEqual(said(turnedAway: true, goesOn: true, unrated: "TMDB is away."), "TMDB is away.")
        XCTAssertEqual(said(turnedAway: true, unrated: "TMDB is away."), TitleRules.unknown("TMDB is away."))
        XCTAssertEqual(said(problem: "Nothing was found.", turnedAway: true, unrated: "TMDB is away."), "Nothing was found.")
    }

    func testARowInAChildsProfileReadsOnAFewPages() {
        func readsOn(_ found: Int, waiting: Bool = false, more: Bool = true, problem: String? = nil) -> Bool {
            EmptyRow.readsOn(found: found, waiting: waiting, more: more, problem: problem)
        }
        XCTAssertTrue(readsOn(50))
        XCTAssertFalse(readsOn(0))  // nothing has come yet: it's still being asked for
        XCTAssertFalse(readsOn(50, waiting: true))
        XCTAssertFalse(readsOn(50, more: false))
        XCTAssertFalse(readsOn(50, problem: "No internet."))
        XCTAssertFalse(readsOn(200))
    }

    func testARowsNoteIsAnAnswerUntilItsOld() {
        func answers(
            same: Bool = true, problem: Bool = false, failed: Bool = false, fresh: Bool = false, home: Bool = true,
            old: Bool = false
        ) -> Bool {
            ListOnShow.answers(same: same, problem: problem, failed: failed, wantsFresh: fresh, homeRow: home, old: old)
        }
        XCTAssertTrue(answers())
        XCTAssertTrue(answers(problem: true))  // "No more movies that are both …"
        XCTAssertFalse(answers(problem: true, failed: true))
        XCTAssertFalse(answers(problem: true, old: true))
        XCTAssertFalse(answers(fresh: true))
        XCTAssertFalse(answers(same: false))
        // A Finder asks again whenever there's a problem, and never by a list's age.
        XCTAssertFalse(answers(problem: true, home: false))
        XCTAssertTrue(answers(home: false, old: true))
    }

    func testTheNewestAskingIsTheOneShown() {
        var askings = Askings()
        XCTAssertFalse(askings.isAsking)
        let list = askings.begin("top|Drama")
        let search = askings.begin("search|series|alien")
        XCTAssertEqual(askings.asking, "search|series|alien")
        // The search cleared before its answer came: the list is asked for again.
        let again = askings.begin("top|Drama")
        XCTAssertFalse(askings.isNewest(list))
        XCTAssertFalse(askings.isNewest(search))  // its answer, when it comes, isn't shown
        askings.end(search)
        XCTAssertTrue(askings.isAsking)  // an older answer doesn't end the newest asking
        XCTAssertTrue(askings.isNewest(again))
        askings.end(again)
        XCTAssertFalse(askings.isAsking)
        XCTAssertNil(askings.asking)
    }

    /// What a list by two genres says when an answer has nothing with both (2026-11-11).
    func testTwoGenresWithNothingSayWhereTheyLooked() throws {
        let none = try XCTUnwrap(
            TwoGenresNote.after(
                type: "series", genre: "Thriller", also: "Documentary", more: false, listEmpty: true, skip: 0,
                nextSkip: 976))
        XCTAssertEqual(none.problem, "None of these series is both Thriller and Documentary.")
        XCTAssertFalse(none.further)  // the lists' end: nothing to look further for
        // At the end with something on the list: it just ends.
        XCTAssertNil(
            TwoGenresNote.after(
                type: "movie", genre: "Crime", also: "War", more: false, listEmpty: false, skip: 50, nextSkip: 100))
        let first = try XCTUnwrap(
            TwoGenresNote.after(
                type: "series", genre: "Thriller", also: "Documentary", more: true, listEmpty: true, skip: 0,
                nextSkip: 400))
        XCTAssertEqual(first.problem, "None of the first 400 series is both Thriller and Documentary.")
        XCTAssertTrue(first.further)
        let next = try XCTUnwrap(
            TwoGenresNote.after(
                type: "movie", genre: "Crime", also: "Documentary", more: true, listEmpty: false, skip: 150,
                nextSkip: 550))
        XCTAssertEqual(next.problem, "No more movies that are both Crime and Documentary in the next 400.")
        XCTAssertTrue(next.further)
        XCTAssertEqual(TwoGenresNote.plural("anime"), "anime")
        XCTAssertEqual(TwoGenresNote.plural("channel"), "titles")
    }

    /// An answer by two genres carries where it's reading; one from a list by one genre, or
    /// from an engine before 2026-11-11, has none.
    func testAnAnswerByTwoGenresSaysWhichListItsReading() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let two = try decoder.decode(
            CatalogAnswer.self,
            from: Data(#"{"items": [], "more": true, "next_skip": 400, "reading": {"genre": null, "step": 50}}"#.utf8))
        XCTAssertEqual(two.reading, GenreReading(genre: nil, step: 50))
        XCTAssertEqual(two.reading?.asked as? [String: Int], ["step": 50])
        let chosen = GenreReading(genre: "Documentary", step: 50).asked
        XCTAssertEqual(chosen["genre"] as? String, "Documentary")
        let old = try decoder.decode(CatalogAnswer.self, from: Data(#"{"items": [], "more": false, "next_skip": 3}"#.utf8))
        XCTAssertNil(old.reading)
        let one = try decoder.decode(
            CatalogAnswer.self, from: Data(#"{"items": [], "more": false, "next_skip": 3, "reading": null}"#.utf8))
        XCTAssertNil(one.reading)
    }

    /// 2026-12-26: with the plugin that lists channels taken out, Video Finder's Explore said
    /// "Loading…" for good, and Home's Recommended Channels "Finding channels…".
    func testAPageWhoseListNoPluginHasSaysSo() {
        XCTAssertEqual(PluginLists.said(loaded: false, trouble: nil, of: "channels"), "Loading…")
        XCTAssertEqual(PluginLists.said(loaded: false, trouble: "No internet.", of: "channels"), "No internet.")
        XCTAssertEqual(
            PluginLists.said(loaded: true, trouble: nil, of: "channels"),
            "None of your plugins lists channels. Add one that does in Settings → Plugins.")
        // A page that can't tell what's missing (a genre's list) goes on as it did.
        XCTAssertEqual(PluginLists.said(loaded: true, trouble: nil, of: nil), "Loading…")
    }
}
