import XCTest

@testable import MusicOrganizerKit

/// A list goes back to its own order, and a playlist with a song whose file has gone can
/// still be changed (2026-12-23).
final class PlaylistOrderTests: XCTestCase {
    private func song(_ name: String) -> Track {
        Track(path: "Music/A/B/\(name).m4a", title: name, trackId: "t_\(name)")
    }

    func testTheThirdClickOnAHeadingGoesBackToTheListsOwnOrder() {
        let up = ColumnSort(column: "artist", ascending: true)
        let down = ColumnSort(column: "artist", ascending: false)
        XCTAssertEqual(ColumnSort.clicked(from: nil, to: up), up)
        XCTAssertEqual(ColumnSort.clicked(from: up, to: down), down)
        XCTAssertNil(ColumnSort.clicked(from: down, to: up))
        // Another heading is a first click of its own.
        let title = ColumnSort(column: "title", ascending: true)
        XCTAssertEqual(ColumnSort.clicked(from: down, to: title), title)
    }

    func testAPlaylistsLinesKeepTheirPlacesPastASongThatIsGone() {
        let library = Library(tracks: ["a", "b", "d"].map(song))
        let ids = ["t_a", "t_gone", "t_b", "t_a", "t_gone2", "t_d"]
        let lines = library.lines(withIDs: ids)
        XCTAssertEqual(lines.map(\.place), [0, 2, 3, 5])
        XCTAssertEqual(lines.map(\.track.title), ["a", "b", "a", "d"])
        XCTAssertTrue(Library.empty.lines(withIDs: ids).isEmpty)
    }

    func testMovingWithAGapKeepsTheMissingSongInThePlaylist() {
        // On screen: a, b, d. The one that's gone is between a and b.
        let playlist = Playlist(id: "p", name: "P", trackIds: ["t_a", "t_gone", "t_b", "t_d"])
        // b above a: the line at place 2, dropped above the line at place 0.
        XCTAssertEqual(playlist.moving([2], to: 0).ids, ["t_b", "t_a", "t_gone", "t_d"])
        // a below b: dropped above d.
        let down = playlist.moving([0], to: 3)
        XCTAssertEqual(down.ids, ["t_gone", "t_b", "t_a", "t_d"])
        XCTAssertEqual(down.at, 2)
        // a to the end.
        XCTAssertEqual(playlist.moving([0], to: 4).ids, ["t_gone", "t_b", "t_d", "t_a"])
    }

    func testWhatIsSaidOfMissingFiles() {
        XCTAssertNil(Playlist.missingNote(0))
        XCTAssertEqual(Playlist.missingNote(1), "1 song's file is missing.")
        XCTAssertEqual(Playlist.missingNote(4), "4 songs' files are missing.")
    }
}
