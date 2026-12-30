import XCTest

@testable import MusicOrganizerKit

/// TMDB in the app (the owner, 2026-11-05): the original-language choice, a child's
/// ratings, the Finders' TMDB lists, a film's money, and the calendar's General.
final class TMDBTests: XCTestCase {
    func testTheLanguageChoicesStartWithAllThenEnglish() {
        let offered = OriginalLanguage.offered
        XCTAssertTrue(offered.prefix(2) == ["", "en"])
        XCTAssertTrue(OriginalLanguage.name("") == "All")
        XCTAssertTrue(OriginalLanguage.name("en") == "English")
        XCTAssertTrue(OriginalLanguage.name("ko") == "Korean")
        XCTAssertTrue(OriginalLanguage.name("cn") == "Cantonese")
        XCTAssertTrue(offered.contains("zh") && offered.contains("ta"))
        XCTAssertTrue(offered.filter { $0 == "en" }.count == 1)
        // After English, by name.
        let rest = offered.dropFirst(2).map(OriginalLanguage.name)
        XCTAssertTrue(rest == rest.sorted())
    }

    func testAllFiltersNothingAndALanguageKeepsOnlyWhatsKnownToBeIt() {
        let open = TitleRules()
        XCTAssertTrue(open.decide(nil, languageToo: true) == .show)
        XCTAssertTrue(open.wanted(languageToo: true).isEmpty)
        let english = TitleRules(language: "en")
        XCTAssertTrue(english.wanted(languageToo: true) == ["language"])
        XCTAssertTrue(english.decide(nil, languageToo: true) == .waiting)
        XCTAssertTrue(english.decide(TitleFacts(id: "tt1", language: "en", rating: nil), languageToo: true) == .show)
        XCTAssertTrue(english.decide(TitleFacts(id: "tt2", language: "zh", rating: nil), languageToo: true) == .hide)
        // Unknown is left out.
        XCTAssertTrue(english.decide(TitleFacts(id: "tt3", language: nil, rating: nil), languageToo: true) == .hide)
        // Where the language doesn't count (Home, the calendar), nothing is waited for.
        XCTAssertTrue(english.decide(nil, languageToo: false) == .show)
    }

    func testAChildsRatingsKeepOutWhatsRatedOtherwiseOrNotRated() {
        let child = TitleRules(ratings: ["G", "PG"])
        XCTAssertTrue(child.wanted(languageToo: false) == ["rating"])
        XCTAssertTrue(child.decide(nil, languageToo: false) == .waiting)
        XCTAssertTrue(child.decide(TitleFacts(id: "a", language: "en", rating: "PG"), languageToo: false) == .show)
        XCTAssertTrue(child.decide(TitleFacts(id: "b", language: "en", rating: "M"), languageToo: false) == .hide)
        XCTAssertTrue(child.decide(TitleFacts(id: "c", language: "en", rating: nil), languageToo: false) == .hide)
        let both = TitleRules(language: "en", ratings: ["M"])
        XCTAssertTrue(both.wanted(languageToo: true) == ["language", "rating"])
        XCTAssertTrue(both.decide(TitleFacts(id: "d", language: "fr", rating: "M"), languageToo: true) == .hide)
        XCTAssertTrue(both.decide(TitleFacts(id: "e", language: "en", rating: "M"), languageToo: true) == .show)
        XCTAssertTrue(AustralianRating.shown(["MA15+", "G"]) == "G, MA15+")
    }

    func testWithoutAKeyAChildsRatingsStayAndNothingIsShown() {
        // 2026-12-24: with no key the rules were none, and a child's profile was shown everything.
        let child = TitleRules.of(language: "en", ratings: ["G"], key: false)
        XCTAssertEqual(child.language, "")
        XCTAssertTrue(child.leavesOut(languageToo: true))
        XCTAssertEqual(child.wanted(languageToo: true), [])  // nobody to ask
        XCTAssertEqual(child.decide(nil, languageToo: true), .hide)
        XCTAssertNotNil(child.needsKey)
        XCTAssertEqual(child.noneKept(trouble: "TMDB is away."), child.needsKey)
        // What was found while there was a key still counts.
        XCTAssertEqual(child.decide(TitleFacts(id: "a", language: nil, rating: "G"), languageToo: true), .show)
        // Not known yet whether there is one: nothing is shown, and nothing is said of a key.
        let early = TitleRules.of(language: "en", ratings: ["G"], key: nil)
        XCTAssertEqual(early.decide(nil, languageToo: true), .waiting)
        XCTAssertEqual(early.wanted(languageToo: true), [])
        XCTAssertNil(early.needsKey)
        // Everyone else, without a key: everything, whatever language was chosen.
        for key in [false, nil] as [Bool?] {
            let open = TitleRules.of(language: "en", ratings: nil, key: key)
            XCTAssertFalse(open.leavesOut(languageToo: true))
            XCTAssertEqual(open.decide(nil, languageToo: true), .show)
            XCTAssertNil(open.needsKey)
        }
        XCTAssertEqual(TitleRules.of(language: "en", ratings: nil, key: true).wanted(languageToo: true), ["language"])
    }

    func testAMonthOfTheCalendarWithNothingShownSaysWhy() {
        // 2026-12-30: on a child's profile it was an empty month, as if nothing came out in it.
        let child = TitleRules(ratings: ["G", "PG"])
        XCTAssertEqual(
            child.noRelease(any: true, waiting: true, trouble: nil),
            "Looking up what this month's films and series are rated…")
        XCTAssertEqual(child.noRelease(any: true, waiting: true, trouble: "TMDB is away."), "TMDB is away.")
        XCTAssertEqual(
            child.noRelease(any: true, waiting: false, trouble: "TMDB is away."), TitleRules.unknown("TMDB is away."))
        XCTAssertEqual(
            child.noRelease(any: true, waiting: false, trouble: nil),
            "None of this month's films and series is rated for this profile.")
        XCTAssertEqual(child.noRelease(any: false, waiting: false, trouble: nil), "TMDB lists nothing for this month.")
        // No key to find a rating by: that's why, whatever else there is.
        let without = TitleRules.of(language: "", ratings: ["G"], key: false)
        XCTAssertEqual(without.noRelease(any: true, waiting: false, trouble: nil), without.needsKey)
    }

    func testAFinderWithNothingKeptSaysWhy() {
        XCTAssertEqual(TitleRules(ratings: ["G"]).noneKept(trouble: nil), "Nothing here is rated for this profile.")
        XCTAssertEqual(
            TitleRules(ratings: ["G"]).noneKept(trouble: "TMDB is away."),
            "TMDB is away. What isn't known yet is left out; it's asked again in ten minutes.")
        XCTAssertTrue(TitleRules(language: "en").noneKept(trouble: nil).hasPrefix("Nothing here was first made in English"))
        // With the Watched switch off, that they're all watched only when they are (2026-12-28), and never
        // for a child's profile with no key, where the switch would show nothing.
        XCTAssertEqual(TitleRules(language: "en").noneKept(allWatched: true, trouble: nil), WatchedShown.allWatched)
        XCTAssertEqual(TitleRules().noneKept(allWatched: true, trouble: nil), WatchedShown.allWatched)
        let child = TitleRules.of(language: "en", ratings: ["G"], key: false)
        XCTAssertEqual(child.noneKept(allWatched: true, trouble: nil), child.needsKey)
        // Some watched and hidden: it goes by the rest, and says so (2026-12-28).
        XCTAssertTrue(
            TitleRules(language: "en").noneKept(someWatched: true, trouble: nil)
                .hasPrefix("Nothing here you haven't watched was first made in English"))
        XCTAssertEqual(
            TitleRules(ratings: ["G"]).noneKept(someWatched: true, trouble: nil),
            "Nothing here you haven't watched is rated for this profile.")
        // Kept to both, neither alone is said; and a list of anime isn't kept to the language.
        let both = TitleRules(language: "en", ratings: ["G"])
        XCTAssertEqual(
            both.noneKept(trouble: nil),
            "Nothing here is rated for this profile and was first made in English, as TMDB has it.")
        XCTAssertEqual(both.noneKept(languageToo: false, trouble: nil), ChildsProfile.nothingRated)
    }

    /// 2026-12-28: with TMDB failing, a list read on to its end for titles that couldn't be shown.
    func testAListStopsThereWhileTMDBIsFailing() {
        XCTAssertTrue(FactsQueue.asksForMore(waiting: 0, silent: false))
        XCTAssertTrue(FactsQueue.asksForMore(waiting: FactsQueue.lookingAhead - 1, silent: false))
        XCTAssertFalse(FactsQueue.asksForMore(waiting: FactsQueue.lookingAhead, silent: false))
        XCTAssertFalse(FactsQueue.asksForMore(waiting: 0, silent: true))
    }

    func testAChildsProfileIsKeptToTheRatingsTickedAndOnlyAChilds() throws {
        var list = ProfileList(firstNamed: "Me", libraryRoot: "/x")
        let kid = try list.add(name: "Kid", libraryRoot: "/y", isChild: true, newId: { "kid" })
        XCTAssertTrue(list.profile(kid.id)?.ratingsKept == nil)
        list.setRating(kid.id, "PG", allowed: true)
        list.setRating(kid.id, "G", allowed: true)
        list.setRating(kid.id, "X18+", allowed: true)  // never one that can be ticked
        XCTAssertTrue(list.profile(kid.id)?.allowedRatings == ["G", "PG"])
        XCTAssertTrue(list.profile(kid.id)?.ratingsKept == ["G", "PG"])
        list.setRating(kid.id, "G", allowed: false)
        list.setRating(kid.id, "PG", allowed: false)
        XCTAssertTrue(list.profile(kid.id)?.allowedRatings == nil)
        list.setRating(kid.id, "M", allowed: true)
        list.setChild(kid.id, false)
        XCTAssertTrue(list.profile(kid.id)?.ratingsKept == nil)  // not a child's: kept to nothing
        // Kept, and read back; a list saved before ratings reads as any.
        let saved = try JSONEncoder().encode(list)
        XCTAssertTrue(try JSONDecoder().decode(ProfileList.self, from: saved) == list)
        let old = #"{"id":"a","name":"A","isNew":false,"isChild":true,"allowsExplicit":false}"#
        XCTAssertTrue(try JSONDecoder().decode(Profile.self, from: Data(old.utf8)).allowedRatings == nil)
    }

    func testTmdbsListsAreOfferedLikeAPluginsInTheFinders() {
        let plain = TMDB.addon()
        let names = plain.catalogs.filter { $0.type == "movie" }.map(\.name)
        XCTAssertTrue(names == ["TMDB – Popular", "TMDB – Top Rated", "TMDB – Upcoming", "TMDB – Trending"])
        XCTAssertTrue(plain.catalogs.filter { $0.type == "series" }.map(\.id) == ["popular", "top_rated", "upcoming", "trending"])
        // Before TMDB's genres have come, its lists have no genre menu.
        XCTAssertTrue(plain.catalogs.allSatisfy { $0.canBeBrowsed && $0.takes("skip") && $0.genres.isEmpty })
        XCTAssertTrue(TMDB.isTMDB(plain) && !plain.isAdult)
    }

    func testTheStandardPluginsListsByTmdbsOwnGenresButTrending() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let found = try decoder.decode(TMDBGenres.self, from: Data(#"""
            {"genres": {"movie": ["Comedy", "Horror"], "series": ["Action & Adventure", "Crime", "Documentary"]}}
            """#.utf8))
        let addon = TMDB.addon(genres: found.genres)
        let popular = try XCTUnwrap(addon.catalogs.first { $0.type == "series" && $0.id == "popular" })
        XCTAssertTrue(popular.genres == ["Action & Adventure", "Crime", "Documentary"])
        XCTAssertTrue(popular.offersEveryGenre && popular.genre(chosen: "Crime") == "Crime")
        XCTAssertTrue(popular.genre(chosen: "Sci-Fi") == nil)  // another plugin's genre: none here
        XCTAssertTrue(addon.catalogs.first { $0.type == "movie" && $0.id == "top_rated" }?.genres == ["Comedy", "Horror"])
        // Trending is the week's, by no genre.
        XCTAssertTrue(addon.catalogs.filter { $0.id == "trending" }.allSatisfy { $0.genres.isEmpty && $0.takes("skip") })
        XCTAssertTrue(addon.catalogs.allSatisfy(\.canBeBrowsed))
    }

    func testATitlesPageFromTMDBWithThePluginsForTheRest() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let answer = try decoder.decode(TMDBDetails.self, from: Data(#"""
            {"tmdb_id": 1, "budget": null, "revenue": null,
             "cast": [{"person_id": 5, "name": "Robert Durst", "character": null, "photo": null}],
             "name": "The Jinx", "poster": "https://image.tmdb.org/t/p/w500/p.jpg",
             "background": "https://image.tmdb.org/t/p/w1280/b.jpg", "year": "2015", "rating": 8.0,
             "genres": ["Documentary", "Crime"], "description": "Robert Durst.", "runtime_min": 45,
             "directors": ["Andrew Jarecki"], "trailer_video_id": "x2"}
            """#.utf8))
        let tmdb = try XCTUnwrap(answer.page(id: "tt4299972", type: "series"))
        XCTAssertTrue(tmdb.name == "The Jinx" && tmdb.runtimeMin == 45 && tmdb.trailerVideoId == "x2")
        XCTAssertTrue(tmdb.cast == ["Robert Durst"] && tmdb.directors == ["Andrew Jarecki"] && tmdb.videos.isEmpty)
        // The plugin's page fills in what TMDB hasn't (its logo), and its episodes are kept:
        // their numbering is the one the ways to play go by.
        let plugin = MediaDetails(
            id: "tt4299972", type: "series", name: "The Jinx: The Life and Deaths of Robert Durst", poster: "plugin.jpg",
            year: "2015", rating: 7.9, genres: ["Crime"], description: nil, background: nil, logo: "logo.png",
            runtimeMin: nil, cast: ["Someone"], directors: [], trailerVideoId: "old",
            videos: [MediaDetails.Video(id: "tt4299972:1:1", title: "Chapter 1", season: 1, episode: 1)])
        let shown = try XCTUnwrap(MediaDetails.tmdbFirst(tmdb, plugin))
        XCTAssertTrue(shown.id == "tt4299972" && shown.name == "The Jinx")
        XCTAssertTrue(shown.poster == tmdb.poster && shown.background == tmdb.background)
        XCTAssertTrue(shown.description == "Robert Durst." && shown.rating == 8.0)
        XCTAssertTrue(shown.genres == ["Documentary", "Crime"] && shown.cast == ["Robert Durst"])
        XCTAssertTrue(shown.logo == "logo.png" && shown.trailerVideoId == "x2")
        XCTAssertTrue(shown.videos.map(\.id) == ["tt4299972:1:1"])
        XCTAssertTrue(MediaDetails.tmdbFirst(nil, plugin)?.name == plugin.name)
        XCTAssertTrue(MediaDetails.tmdbFirst(tmdb, nil)?.name == "The Jinx")
        XCTAssertTrue(MediaDetails.tmdbFirst(nil, nil) == nil)
        // What TMDB hasn't is the plugin's, field by field.
        let bare = try decoder.decode(TMDBDetails.self, from: Data(#"""
            {"tmdb_id": 1, "cast": [], "budget": null, "revenue": null, "name": "The Jinx", "poster": null,
             "background": null, "year": null, "rating": null, "genres": [], "description": null,
             "runtime_min": null, "directors": [], "trailer_video_id": null}
            """#.utf8))
        let filled = try XCTUnwrap(MediaDetails.tmdbFirst(bare.page(id: "tt4299972", type: "series"), plugin))
        XCTAssertTrue(filled.poster == "plugin.jpg" && filled.year == "2015" && filled.rating == 7.9)
        XCTAssertTrue(filled.genres == ["Crime"] && filled.cast == ["Someone"] && filled.trailerVideoId == "old")
        // TMDB not knowing the title, or an engine from before: no page of TMDB's.
        let older = try decoder.decode(TMDBDetails.self, from: Data(#"{"tmdb_id": null, "cast": [], "budget": null, "revenue": null}"#.utf8))
        XCTAssertTrue(older.page(id: "tt1", type: "movie") == nil)
    }

    func testASeriesNoPluginHasEpisodesOfTakesTmdbs() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let found = try decoder.decode(TMDBEpisodes.self, from: Data(#"""
            {"videos": [
              {"id": "tt4299972:1:1", "title": "Chapter 1", "thumbnail": "https://image.tmdb.org/t/p/w300/s.jpg",
               "released": "2015-02-08", "video_id": null, "season": 1, "episode": 1, "overview": "First."},
              {"id": "tt4299972:1:2", "title": "Episode 2", "thumbnail": null, "released": null, "video_id": null,
               "season": 1, "episode": 2, "overview": null}]}
            """#.utf8))
        let tmdbOnly = MediaDetails(
            id: "tt4299972", type: "series", name: "The Jinx", poster: nil, year: nil, rating: nil, genres: [],
            description: nil, cast: [], videos: [])
        let shown = tmdbOnly.withEpisodes(found.videos)
        XCTAssertTrue(shown.seasons == [1] && shown.episodes(in: 1).map(\.number) == ["S1 E1", "S1 E2"])
        XCTAssertTrue(shown.videos.first?.day == "2015-02-08" && shown.videos.first?.videoId == nil)
        // None listed by the plugins that answered, while another couldn't be asked.
        let bare = #"{"id": "tt1", "type": "series", "name": "Made Up", "genres": [], "cast": [], "directors": [], "videos": []"#
        XCTAssertTrue(try decoder.decode(MediaDetails.self, from: Data((bare + #", "episodes_unasked": true}"#).utf8)).episodesUnasked == true)
        XCTAssertNil(try decoder.decode(MediaDetails.self, from: Data((bare + "}").utf8)).episodesUnasked)
        // A page with episodes of its own keeps them.
        XCTAssertTrue(shown.withEpisodes([]).videos.count == 2)
        XCTAssertTrue(shown.replacing([]).videos.isEmpty && shown.replacing([]).name == "The Jinx")
        // Read again (Try Again), the season showing and the episode chosen stay, as they're now listed.
        let listed = [(1, 1), (1, 2), (2, 1), (3, 1)].map { (season: Int, number: Int) in
            MediaDetails.Video(id: "tt4299972:\(season):\(number)", title: "Its own \(season).\(number)", season: season, episode: number)
        }
        let again = tmdbOnly.withEpisodes(listed)
        let stood = again.keeping(season: 1, episode: shown.videos[1], first: 3)
        XCTAssertEqual(stood.season, 1)
        XCTAssertEqual(stood.episode?.title, "Its own 1.2")
        XCTAssertTrue(again.keeping(season: nil, episode: nil, first: 3).season == 3)
        XCTAssertTrue(again.keeping(season: nil, episode: nil, first: nil).season == 1)
        // No season of that number now: the chosen episode's, else where it opens; the episode chosen stays.
        XCTAssertTrue(again.keeping(season: 9, episode: listed[2], first: 3).season == 2)
        let gone = MediaDetails.Video(id: "tt4299972:9:1", title: "Gone", season: 9, episode: 1)
        XCTAssertTrue(again.keeping(season: 9, episode: gone, first: 3) == (3, gone))
        XCTAssertNil(tmdbOnly.keeping(season: nil, episode: nil, first: nil).season)

        // What a page left open shows is asked for again once it's old, and at once when it was never read.
        let now = Date(timeIntervalSince1970: 1_000_000)
        func old(_ ago: TimeInterval, _ wait: TimeInterval) -> Bool {
            MediaDetails.isOld(now.addingTimeInterval(-ago), after: wait, now: now)
        }
        XCTAssertTrue(MediaDetails.isOld(nil, after: MediaDetails.episodesFor, now: now))
        XCTAssertFalse(old(5 * 3600, MediaDetails.episodesFor))
        XCTAssertTrue(old(7 * 3600, MediaDetails.episodesFor))
        XCTAssertFalse(old(9 * 60, MediaDetails.waysFor))
        XCTAssertTrue(old(11 * 60, MediaDetails.waysFor))
        let search = try decoder.decode(TMDBFound.self, from: Data(#"""
            {"items": [{"id": "tt0137523", "type": "movie", "name": "Fight Club", "poster": null,
                        "poster_shape": "poster", "year": "1999", "rating": 8.4, "genres": ["Thriller"]}]}
            """#.utf8))
        XCTAssertTrue(search.items.map(\.id) == ["tt0137523"])
    }

    func testAFilmsMoneyIsInDollars() {
        XCTAssertTrue(Money.dollars(63_000_000) == "$63,000,000")
        XCTAssertTrue(Money.dollars(1) == "$1")
    }

    func testTmdbsAnswersAreRead() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let details = try decoder.decode(TMDBDetails.self, from: Data(#"""
            {"tmdb_id": 550, "budget": 63000000, "revenue": null,
             "cast": [{"person_id": 819, "name": "Edward Norton", "character": "The Narrator", "photo": null}]}
            """#.utf8))
        XCTAssertTrue(details.cast.first?.id == 819 && details.budget == 63_000_000 && details.revenue == nil)
        let facts = try decoder.decode(FactsAnswer.self, from: Data(#"{"facts": [{"id": "tt_1", "language": "en", "rating": "PG"}]}"#.utf8))
        XCTAssertTrue(facts.facts == [TitleFacts(id: "tt_1", language: "en", rating: "PG")])
        let person = try decoder.decode(TMDBPerson.self, from: Data(#"""
            {"id": 819, "name": "Edward Norton", "photo": null, "biography": "An actor.",
             "credits": [{"id": "tmdb:550", "type": "movie", "name": "Fight Club", "poster": null, "year": "1999", "character": "The Narrator"}]}
            """#.utf8))
        XCTAssertTrue(person.credits.first?.item.id == "tmdb:550" && person.credits.first?.item.type == "movie")
    }

    func testTheMonthsReleasesGoOnTheirDays() {
        let found = [
            TMDBRelease(id: "tmdb:1", type: "movie", name: "A Film", poster: nil, day: "2026-11-13"),
            TMDBRelease(id: "tmdb:9", type: "series", name: "A Series", poster: nil, day: "2026-11-30"),
        ]
        let days = CalendarEntry.byDay(CalendarEntry.releases(found))
        XCTAssertTrue(days["2026-11-13"]?.first?.detail == "Film")
        XCTAssertTrue(days["2026-11-30"]?.first?.detail == "New series")
        XCTAssertTrue(days["2026-11-30"]?.first?.release?.item.type == "series")
        XCTAssertTrue(found[0].item.year == "2026")
    }
}
