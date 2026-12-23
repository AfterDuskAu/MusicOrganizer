import XCTest

@testable import MusicOrganizerKit

/// The Artists page's two sides agreeing, the library folder's warnings, and a lyrics run taken
/// back (2026-12-23).
final class LibraryPagesTests: XCTestCase {
    private func song(
        _ title: String, by artist: String, on album: String, of albumArtist: String? = nil, video: Bool? = nil
    ) -> Track {
        Track(
            path: "Music/\(albumArtist ?? artist)/\(album)/\(title).m4a", title: title, artist: artist,
            albumArtist: albumArtist ?? artist, album: album, trackId: "id-\(title)", video: video)
    }

    // MARK: the names in a credit

    func testACreditsNamesAreTakenApart() {
        XCTAssertEqual(ArtistNames.credited("Artist A, Artist B"), ["Artist A", "Artist B"])
        XCTAssertEqual(ArtistNames.credited("A feat. B"), ["A", "B"])
        XCTAssertEqual(ArtistNames.credited("A (feat. B)"), ["A", "B"])
        XCTAssertEqual(ArtistNames.credited("A [ft. B & C]"), ["A", "B", "C"])
        XCTAssertEqual(ArtistNames.credited("A, B & C Featuring D"), ["A", "B", "C", "D"])
        XCTAssertEqual(ArtistNames.credited(" Solo "), ["Solo"])
        XCTAssertEqual(ArtistNames.credited(""), [])
        // Not a cut: a word that only starts so, and a name with "&" and no spaces.
        XCTAssertEqual(ArtistNames.credited("Daft Punk"), ["Daft Punk"])
        XCTAssertEqual(ArtistNames.credited("R&B Kid"), ["R&B Kid"])
        XCTAssertEqual(ArtistNames.credited("Name (Band)"), ["Name (Band)"])
    }

    func testAnArtistAsItStandsIsOneNameWhateverIsInIt() {
        let whole: Set<String> = [ArtistNames.key("Earth, Wind & Fire"), ArtistNames.key("Simon & Garfunkel")]
        let isWhole: (String) -> Bool = { whole.contains($0) }
        XCTAssertEqual(ArtistNames.credited("Earth, Wind & Fire", isWhole: isWhole), ["Earth, Wind & Fire"])
        XCTAssertEqual(
            ArtistNames.credited("Guest, Earth, Wind & Fire feat. Simon & Garfunkel", isWhole: isWhole),
            ["Guest", "Earth, Wind & Fire", "Simon & Garfunkel"])
    }

    // MARK: an artist's songs

    private lazy var library = Library(tracks: [
        song("Own", by: "Ann", on: "First"),
        song("Shared", by: "Ann feat. Bo", on: "First", of: "Ann"),
        song("Together", by: "Cy, Ann", on: "Second", of: "Cy"),
        song("Annex", by: "Annex", on: "Third"),
        song("Film", by: "Cy & Ann", on: "Second", of: "Cy", video: true),
    ])

    func testSongsThatCreditAnArtistComeAfterTheirOwn() {
        let ann = library.songs(of: "ANN")
        XCTAssertEqual(ann.artist?.name, "Ann")
        XCTAssertEqual(ann.alsoOn.map(\.title), ["Together"])  // not Annex's, nor the video, nor her own twice
        XCTAssertEqual(Set(ann.tracks.prefix(2).map(\.title)), ["Own", "Shared"])
        XCTAssertEqual(ann.tracks.last?.title, "Together")
        XCTAssertEqual(ann.words, "You have 3 of their songs")
    }

    func testAnArtistWhoOnlyFeaturesHasThoseSongs() {
        let bo = library.songs(of: "Bo")
        XCTAssertNil(bo.artist)
        XCTAssertEqual(bo.tracks.map(\.title), ["Shared"])
        XCTAssertEqual(bo.words, "You have 1 of their songs")
        let stats = ArtistStats(
            of: bo, plays: ["id-Shared": PlayCount(count: 3)], listened: [:], favourites: ["id-Shared", "id-Own"])
        XCTAssertEqual([stats.songs, stats.albums, stats.plays, stats.favourites], [1, 0, 3, 1])
        XCTAssertEqual(stats.have, "1 song")
    }

    func testTwoWhoMadeAnAlbumTogetherAreEachOnItWhenOneIsAnArtistHere() throws {
        let library = Library(tracks: [
            song("Alone", by: "Ann", on: "First"),
            song("Duet", by: "Ann & Bo", on: "Both"),
            song("Reasons", by: "Earth, Wind & Fire", on: "Spirit"),
        ])
        XCTAssertEqual(library.songs(of: "Ann").tracks.map(\.title), ["Alone", "Duet"])
        XCTAssertEqual(library.songs(of: "Bo").tracks.map(\.title), ["Duet"])
        XCTAssertEqual(library.songs(of: "Ann & Bo").tracks.map(\.title), ["Duet"])
        XCTAssertNil(library.songs(of: "Fire").words)  // a band's name isn't three people
        let band = try XCTUnwrap(library.tracks.first { $0.title == "Reasons" })
        XCTAssertEqual(library.names(on: band), ["Earth, Wind & Fire"])
        let duet = try XCTUnwrap(library.tracks.first { $0.title == "Duet" })
        XCTAssertEqual(library.names(on: duet), ["Ann", "Bo"])
    }

    func testNobodysNameHasNoSongs() {
        XCTAssertNil(library.songs(of: "Dee").words)
        XCTAssertNil(library.songs(of: "").words)
        XCTAssertEqual(library.songs(of: "An").tracks.count, 0)
    }

    func testArtistInfoIsOfferedForEachNameOnASong() throws {
        let together = try XCTUnwrap(library.tracks.first { $0.title == "Together" })
        XCTAssertEqual(library.names(on: together), ["Cy", "Ann"])
    }
}
