import XCTest

@testable import MusicOrganizerKit

/// The Recommended row on a film's and a series' page (the owner, 2026-11-26: "a row of
/// recommended movies, that go by the genre and also the movie that was watched, not just the
/// genre but also closest related to the movie or series being watched"): TMDB's own first, by
/// the genres shared, filled from the popular lists of the title's genres, twenty at most.
final class PageRecommendedTests: XCTestCase {
    private func item(_ id: String, _ genres: [String]) -> MediaItem {
        MediaItem(
            id: id, type: "movie", name: "N \(id)", poster: nil, posterShape: "poster", year: nil, rating: nil,
            genres: genres)
    }

    private let nothing: (MediaItem) -> Bool = { _ in false }

    func testTheMostGenresSharedFirstAndATieKeepsTMDBsOrder() {
        // TMDB's order: its recommendations, then its similar.
        let fromTMDB = [
            item("r1", ["Thriller"]),  // one shared
            item("r2", ["Crime", "Thriller", "Drama"]),  // three shared
            item("r3", ["Comedy"]),  // none: never shown
            item("r4", ["Drama", "Crime"]),  // two shared
            item("s1", ["Crime"]),  // one shared, after r1 in TMDB's order
            item("s2", ["Drama", "Thriller"]),  // two shared, after r4
        ]
        let row = Recommending.forTitle(
            id: "tt1", type: "movie", genres: ["Crime", "Drama", "Thriller"], fromTMDB: fromTMDB, popular: [], leavingOut: nothing)
        XCTAssertEqual(row.map(\.id), ["r2", "r4", "s2", "r1", "s1"])
    }

    func testTheTwoListsNamesForAGenreMeet() {
        XCTAssertEqual(Recommending.genreWords("Science Fiction"), ["sci-fi"])
        XCTAssertEqual(Recommending.genreWords("Sci-Fi & Fantasy"), ["sci-fi", "fantasy"])
        XCTAssertEqual(Recommending.genreWords(" Action & Adventure "), ["action", "adventure"])
        // TMDB's "Science Fiction" film shares its genre with a plugin's "Sci-Fi" one.
        XCTAssertEqual(Recommending.shared(["Science Fiction", "Drama"], with: item("x", ["Sci-Fi"])), 1)
        XCTAssertEqual(
            Recommending.shared(["Action & Adventure", "Crime"], with: item("x", ["Adventure", "Crime"])), 2)
        // A list's own genre counts, for a card the list gave without its genres.
        XCTAssertEqual(Recommending.shared(["Horror"], with: item("x", []), alsoIn: "Horror"), 1)
        // The genres the popular lists are asked by: the title's, in its order, as the list names them.
        XCTAssertEqual(
            Recommending.asks(
                for: ["Science Fiction", "Comedy", "Action & Adventure", "Drama"],
                offered: ["Action", "Adventure", "Comedy", "Drama", "Sci-Fi"]),
            ["Sci-Fi", "Comedy", "Action"])
        XCTAssertEqual(Recommending.asks(for: ["Kids"], offered: ["Action"]), [])
    }

    func testFewerThanTwelveFromTMDBAreFilledFromThePopularListsAfterThem() {
        let fromTMDB = (1...5).map { item("t\($0)", ["Crime"]) }
        let popular = [
            Recommending.ByGenre(genre: "Crime", items: [item("p1", ["Crime"]), item("t1", ["Crime"]), item("p2", [])]),
            Recommending.ByGenre(genre: "Drama", items: [item("q1", ["Drama", "Crime"]), item("q2", ["Drama"])]),
        ]
        let row = Recommending.forTitle(
            id: "tt1", type: "movie", genres: ["Crime", "Drama"], fromTMDB: fromTMDB, popular: popular, leavingOut: nothing)
        // TMDB's first; then the lists', a place at a time from each (p1, q1, t1 again, q2, p2),
        // the most shared first: q1 has both genres; p2 came with none, and counts its list's.
        XCTAssertEqual(row.map(\.id), ["t1", "t2", "t3", "t4", "t5", "q1", "p1", "q2", "p2"])
        // No TMDB (no key, or anime): the lists alone.
        XCTAssertEqual(
            Recommending.forTitle(
                id: "tt1", type: "movie", genres: ["Crime", "Drama"], fromTMDB: [], popular: popular, leavingOut: nothing
            ).map(\.id),
            ["q1", "p1", "t1", "q2", "p2"])
        XCTAssertTrue(Recommending.wantsFill(fromTMDB, id: "tt1", type: "movie", genres: ["Crime"], leavingOut: nothing))
    }

    func testTwelveFromTMDBNeedNoFillAndTheRowIsTwentyAtMost() {
        let twelve = (1...12).map { item("t\($0)", ["Crime"]) }
        let popular = [Recommending.ByGenre(genre: "Crime", items: [item("p1", ["Crime"])])]
        XCTAssertFalse(Recommending.wantsFill(twelve, id: "tt1", type: "movie", genres: ["Crime"], leavingOut: nothing))
        XCTAssertEqual(
            Recommending.forTitle(id: "tt1", type: "movie", genres: ["Crime"], fromTMDB: twelve, popular: popular, leavingOut: nothing)
                .map(\.id),
            twelve.map(\.id))
        // Twelve, but two left out: ten shown, so the lists fill in after them.
        let leftOut: (MediaItem) -> Bool = { ["t3", "t7"].contains($0.id) }
        XCTAssertTrue(Recommending.wantsFill(twelve, id: "tt1", type: "movie", genres: ["Crime"], leavingOut: leftOut))
        XCTAssertEqual(
            Recommending.forTitle(id: "tt1", type: "movie", genres: ["Crime"], fromTMDB: twelve, popular: popular, leavingOut: leftOut)
                .last?.id,
            "p1")
        let many = (1...30).map { item("t\($0)", ["Crime"]) }
        let row = Recommending.forTitle(
            id: "tt1", type: "movie", genres: ["Crime"], fromTMDB: [],
            popular: [Recommending.ByGenre(genre: "Crime", items: many)], leavingOut: nothing)
        XCTAssertEqual(row.count, 20)
        XCTAssertEqual(row.first?.id, "t1")
    }

    func testAFilmsRowIsFilmsAndASeriesRowIsSeriesWhateverTheListHolds() {
        // A list of anime has films and series both, each saying which (as Kitsu's do).
        func anime(_ id: String, _ type: String) -> MediaItem {
            MediaItem(
                id: id, type: type, name: "N \(id)", poster: nil, posterShape: "poster", year: nil, rating: nil,
                genres: ["Action"]
            ).asAnime
        }
        let popular = [
            Recommending.ByGenre(
                genre: "Action",
                items: [anime("f1", "movie"), anime("s1", "series"), anime("f2", "movie"), anime("s2", "series")])
        ]
        // An anime film's page: anime films only.
        XCTAssertEqual(
            Recommending.forTitle(
                id: "kitsu:1", type: "movie", genres: ["Action"], fromTMDB: [], popular: popular, leavingOut: nothing
            ).map(\.id),
            ["f1", "f2"])
        // An anime series' page: anime series only.
        XCTAssertEqual(
            Recommending.forTitle(
                id: "kitsu:2", type: "series", genres: ["Action"], fromTMDB: [], popular: popular,
                leavingOut: nothing
            ).map(\.id),
            ["s1", "s2"])
        // And from TMDB too, should one of the other kind ever come.
        XCTAssertEqual(
            Recommending.forTitle(
                id: "tt1", type: "movie", genres: ["Crime"],
                fromTMDB: [
                    item("m", ["Crime"]),
                    MediaItem(
                        id: "s", type: "series", name: "N s", poster: nil, posterShape: "poster", year: nil,
                        rating: nil, genres: ["Crime"]),
                ],
                popular: [],
                leavingOut: nothing
            ).map(\.id),
            ["m"])
    }

    func testWhatsLeftOutTheTitleItselfAndEachTitleOnce() {
        let fromTMDB = [
            item("tt1", ["Crime"]),  // the page's own title
            item("seen", ["Crime"]),  // watched, listed, hearted, in the history or thumbed down
            item("a", ["Crime"]),
            item("a", ["Crime"]),
            item("b", ["Crime"]),
        ]
        let popular = [Recommending.ByGenre(genre: "Crime", items: [item("b", ["Crime"]), item("tt1", ["Crime"])])]
        let row = Recommending.forTitle(
            id: "tt1", type: "movie", genres: ["Crime"], fromTMDB: fromTMDB, popular: popular,
            leavingOut: { $0.id == "seen" })
        XCTAssertEqual(row.map(\.id), ["a", "b"])
        // A title with no genres has nothing that shares one: no row.
        XCTAssertEqual(
            Recommending.forTitle(id: "tt1", type: "movie", genres: [], fromTMDB: fromTMDB, popular: popular, leavingOut: nothing),
            [])
        // Everything left out: no row.
        XCTAssertEqual(
            Recommending.forTitle(
                id: "tt1", type: "movie", genres: ["Crime"], fromTMDB: fromTMDB, popular: popular, leavingOut: { _ in true }),
            [])
    }
}
