import XCTest

@testable import MusicOrganizerKit

/// Move Watched Episodes to Trash… (2026-12-23): only files whose every episode is watched go.
final class KeptTrashTests: XCTestCase {
    private let movies = URL(fileURLWithPath: "/Scratch/Movies", isDirectory: true)

    private func file(_ path: String, bytes: Int64 = 1_000) -> KeptFile {
        KeptFile(VideoFiles.File(url: movies.appendingPathComponent(path), bytes: bytes, added: nil), in: movies)
    }

    private func silo(_ files: [KeptFile]) -> KeptShelf.Card {
        var titles = KeptTitles()
        titles.note(
            MediaItem(id: "tt1", type: "series", name: "Silo", poster: nil, posterShape: "poster", year: nil, rating: nil, genres: []),
            for: "show:silo", sure: true)
        return KeptShelf(files, titles: titles).series[0]
    }

    func testAFileHoldsTheEpisodesItsNameSays() {
        XCTAssertEqual(file("Series/Silo/Season 1/Silo S01E02 - Machines.mkv").episodesHeld, [2])
        XCTAssertEqual(file("Series/Silo/Season 1/Silo S01E01E02.mkv").episodesHeld, [1, 2])
        XCTAssertEqual(file("Series/Silo/Season 1/Silo S01E01-E02.mkv").episodesHeld, [1, 2])
        XCTAssertEqual(file("Series/Silo/Season 1/Silo S01E01-03.mkv").episodesHeld, [1, 2, 3])
        XCTAssertEqual(file("Series/Silo/Season 1/Silo S01E01 - 2 Fast.mkv").episodesHeld, [1])
        XCTAssertEqual(file("Series/Silo/Season 1/Silo E04.mkv").episodesHeld, [4])
        XCTAssertEqual(file("Parasite (2019).mp4").episodesHeld, [])
    }

    func testOnlyFilesWhoseEveryEpisodeIsWatchedGo() {
        let card = silo([
            file("Series/Silo/Season 1/Silo S01E01.mkv", bytes: 100), file("Series/Silo/Season 1/Silo S01E02E03.mkv"),
            file("Series/Silo/Season 1/Silo S01E04.mkv"), file("Series/Silo/Season 1/Silo S01E05E06.mkv"),
            file("Series/Silo/Specials/Silo - Extras.mkv"),
        ])
        let watched: Set = ["tt1:1:1", "tt1:1:2", "tt1:1:5", "tt1:1:6"]  // 3 and 4 not
        let going = card.watchedFiles(episodes: nil, isWatched: watched.contains)
        XCTAssertEqual(going.map(\.file.url.lastPathComponent), ["Silo S01E01.mkv", "Silo S01E05E06.mkv"])
        XCTAssertEqual(card.bytes, 4_100)
    }

    func testThePluginsOwnEpisodeIdsCountWhenItsEpisodesHaveBeenRead() throws {
        let card = silo([file("Series/Silo/Season 1/Silo S01E01.mkv")])
        let episodes = try JSONDecoder().decode(
            [MediaDetails.Video].self,
            from: Data(#"[{"id":"other:1","title":"Freedom Day","season":1,"episode":1}]"#.utf8))
        XCTAssertEqual(card.watchedFiles(episodes: episodes, isWatched: { $0 == "other:1" }).count, 1)
        XCTAssertEqual(card.watchedFiles(episodes: episodes, isWatched: { $0 == "tt1:1:1" }).count, 0)
    }

    func testNothingGoesOfASeriesWhoseTitleIsntKnownOrOfAFilm() {
        let unknown = KeptShelf([file("Series/Silo/Season 1/Silo S01E01.mkv")], titles: KeptTitles()).series[0]
        XCTAssertTrue(unknown.watchedFiles(episodes: nil, isWatched: { _ in true }).isEmpty)
        let film = KeptShelf([file("Parasite (2019).mp4")], titles: KeptTitles()).movies[0]
        XCTAssertTrue(film.watchedFiles(episodes: nil, isWatched: { _ in true }).isEmpty)
    }
}
