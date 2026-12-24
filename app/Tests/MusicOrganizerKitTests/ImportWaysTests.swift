import XCTest

@testable import MusicOrganizerKit

/// Import Playlists' new ways in (2026-12-23): Apple Music, the Music app, SoundCloud,
/// the owner's own playlists on the music service, a folder of song files copied in, and
/// songs already on their way joining the playlist.
final class ImportWaysTests: XCTestCase {
    func testWhatEachNewWayAsksTheEngine() {
        XCTAssertEqual(
            ImportRequest.youtubeAccount(playlistId: "LM").params,
            ["source": "youtube", "playlist_id": "LM"])
        XCTAssertEqual(
            ImportRequest.appleMusic(link: "music.apple.com/au/album/1").params,
            ["source": "apple_music", "link": "music.apple.com/au/album/1"])
        XCTAssertEqual(
            ImportRequest.musicApp(playlistId: "0A1B2C3D4E5F6A7B").params,
            ["source": "music_app", "playlist_id": "0A1B2C3D4E5F6A7B"])
        XCTAssertEqual(
            ImportRequest.soundcloud(link: "soundcloud.com/a/sets/b").params,
            ["source": "soundcloud", "link": "soundcloud.com/a/sets/b",
             "token": ImportRequest.readingToken])
        // Each reading has a token of its own, where the engine says how far it's got.
        XCTAssertEqual(
            ImportRequest.soundcloud(link: "soundcloud.com/a/sets/b").params(token: "second"),
            ["source": "soundcloud", "link": "soundcloud.com/a/sets/b", "token": "second"])
        XCTAssertEqual(
            ImportRequest.youtubeAccount(playlistId: "LM").params(token: "second"),
            ["source": "youtube", "playlist_id": "LM"])
        XCTAssertEqual(PlaylistLister.musicApp.rawValue, "music_app")
        XCTAssertEqual(PlaylistLister.youtube.rawValue, "youtube")
    }

    func testAFolderReadToCopyIn() throws {
        let summary: [String: Any] = [
            "source_id": "s_1", "songs": 120, "unreadable": 1, "looked_for": 120,
            "plan_id": "p_1",
            "summary": [
                "operations": 117, "adopts": 2, "unconfirmed": 18, "with_details": 96,
                "duplicates": 1, "unsupported_format": 2, "disk_mb": 812.4,
                "skipped": ["already_in_library": 3, "format_needs_a_download": 1],
            ] as [String: Any],
        ]
        let found = try XCTUnwrap(FolderCopy(summary: summary))
        XCTAssertEqual(
            found,
            FolderCopy(
                songs: 120, unreadable: 1, planId: "p_1", found: 96, ownNames: 20, already: 4,
                cantCome: 3, megabytes: 812.4))
        XCTAssertEqual(found.copies, 116)
        XCTAssertEqual(
            found.words,
            "120 songs in the folder: 96 found, which come in with their official details and "
                + "keep your files' own sound; 20 under their own names, to play now and check in "
                + "Review; 4 you have already; 3 of a kind the library doesn't take (such as WAV or "
                + "AIFF), left out; 1 that couldn't be read.")
        // A whole number of megabytes reads as well, and nothing to say is still a sentence.
        let small = try XCTUnwrap(
            FolderCopy(summary: ["plan_id": "p_2", "songs": 1, "summary": ["disk_mb": 3]]))
        XCTAssertEqual(small.megabytes, 3)
        XCTAssertEqual(small.words, "1 song in the folder.")
        XCTAssertNil(FolderCopy(summary: ["songs": 3]))
    }

    func testSongsAlreadyOnTheirWayJoinThePlaylist() {
        func song(_ id: String) -> ImportCandidate { ImportCandidate(videoId: id, title: id) }
        let rows = [
            ImportRow(id: 0, track: ImportTrack(title: "A"), found: ImportFound(state: .queued, candidate: song("a"))),
            ImportRow(id: 1, track: ImportTrack(title: "B"), found: ImportFound(state: .found, candidate: song("b"))),
            ImportRow(id: 2, track: ImportTrack(title: "A again"), found: ImportFound(state: .queued, candidate: song("a"))),
            ImportRow(id: 3, track: ImportTrack(title: "No id"), found: ImportFound(state: .queued)),
        ]
        XCTAssertEqual(Imports.onTheirWay(rows), ["a"])
        XCTAssertEqual(
            Imports.nothingToDownloadNote(playlist: "Gym", owned: 0, onTheirWay: 0),
            "There was nothing to download.")
        XCTAssertEqual(
            Imports.nothingToDownloadNote(playlist: "Gym", owned: 2, onTheirWay: 1),
            "Your playlist \"Gym\" has the 2 songs you already had. 1 song that was already on "
                + "the way joins it as it arrives. Nothing needed downloading.")
        XCTAssertEqual(
            Imports.nothingToDownloadNote(playlist: "Gym", owned: 0, onTheirWay: 3),
            "Your playlist \"Gym\" is made. 3 songs that were already on the way join it as they "
                + "arrive. Nothing needed downloading.")
        let note = Imports.startedNote(
            4, playlist: "Gym", owned: 0, minutes: 10, allowance: 100, limit: 250, onTheirWay: 2)
        XCTAssertTrue(note.contains(". 2 that were already on the way join it too. It takes"))
    }
}
