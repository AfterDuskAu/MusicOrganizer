import XCTest

@testable import MusicOrganizerKit

/// The Watchlist's search box and genre menu (the owner's yes, 2026-12-23).
final class WatchlistFilterTests: XCTestCase {
    private func item(_ id: String, _ name: String, _ genres: [String]) -> MediaItem {
        MediaItem(
            id: id, type: "series", name: name, poster: nil, posterShape: "poster", year: nil, rating: nil,
            genres: genres)
    }

    private lazy var items = [
        item("tt1", "Law & Order: Special Victims Unit", ["Crime", "Drama"]),
        item("tt2", "Amélie", ["Comedy", "Romance"]),
        item("tt3", "The Expanse", ["Science Fiction", "Drama"]),
        item("tt4", "Firefly", ["Sci-Fi", "Action & Adventure"]),
    ]

    func testTheGenresAreTheTitlesOwnEachOnce() {
        let genres = WatchlistFilter.genres(of: items)
        XCTAssertEqual(
            genres.map(\.name), ["Action", "Adventure", "Comedy", "Crime", "Drama", "Romance", "Sci-Fi"])
        XCTAssertEqual(genres.first { $0.name == "Sci-Fi" }?.word, "sci-fi")
        XCTAssertEqual(WatchlistFilter.genres(of: []), [])
    }

    func testTheBoxNarrowsByEveryWordOfTheNameInAnyCaseOrAccent() {
        let genres = WatchlistFilter.genres(of: items)
        XCTAssertEqual(WatchlistFilter(words: "law order").kept(items, offered: genres).map(\.id), ["tt1"])
        XCTAssertEqual(WatchlistFilter(words: "AMELIE").kept(items, offered: genres).map(\.id), ["tt2"])
        XCTAssertEqual(WatchlistFilter(words: "  ").kept(items, offered: genres).map(\.id), ["tt1", "tt2", "tt3", "tt4"])
        XCTAssertEqual(WatchlistFilter(words: "zzz").kept(items, offered: genres), [])
    }

    func testAGenreKeepsTheTitlesWithItUnderEitherName() {
        let genres = WatchlistFilter.genres(of: items)
        XCTAssertEqual(WatchlistFilter(genre: "sci-fi").kept(items, offered: genres).map(\.id), ["tt3", "tt4"])
        XCTAssertEqual(WatchlistFilter(genre: "adventure").kept(items, offered: genres).map(\.id), ["tt4"])
        XCTAssertEqual(
            WatchlistFilter(words: "the", genre: "drama").kept(items, offered: genres).map(\.id), ["tt3"])
    }

    func testAGenreTheseTitlesHaventGotKeepsEveryOne() {
        let comedyOnly = [items[1]]
        let offered = WatchlistFilter.genres(of: comedyOnly)
        let filter = WatchlistFilter(genre: "crime")
        XCTAssertEqual(filter.genreChosen(among: offered), "")
        XCTAssertEqual(filter.kept(comedyOnly, offered: offered).map(\.id), ["tt2"])
    }
}
