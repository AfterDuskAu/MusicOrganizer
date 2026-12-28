import XCTest

@testable import MusicOrganizerKit

/// Import Playlists' new ways in (2026-12-23): Apple Music, the Music app, SoundCloud,
/// the owner's own playlists on the music service, a folder of song files copied in, and
/// songs already on their way joining the playlist.
final class ImportWaysTests: XCTestCase {
    func testASongFoundIsOnItsLineAtOnce() throws {
        // 2026-12-25: Stop at the 17th of 40 left all forty waiting.
        var rows = (0..<4).map { ImportRow(id: $0, track: ImportTrack(title: "Song \($0)")) }
        let told = try XCTUnwrap(ImportFound.told(in: [
            "token": "page", "done": 2, "of": 3, "found": ["state": "owned", "track_id": "t1"],
        ]))
        XCTAssertEqual(told, ImportFound(state: .owned, trackId: "t1"))
        Imports.put(told, done: 2, of: [1, 2, 3], in: &rows)
        XCTAssertEqual(rows.map(\.found?.trackId), [nil, nil, "t1", nil])
        XCTAssertEqual(Imports.counts(rows).waiting, 3)
        // A note with no answer (a playlist being read), or for a line that isn't there, changes nothing.
        XCTAssertNil(ImportFound.told(in: ["token": "page", "done": 1, "of": 3]))
        let before = rows
        Imports.put(nil, done: 1, of: [0, 1, 2, 3], in: &rows)
        Imports.put(told, done: 9, of: [0, 1, 2, 3], in: &rows)
        Imports.put(told, done: 0, of: [0, 1, 2, 3], in: &rows)
        Imports.put(told, done: 1, of: [7], in: &rows)
        XCTAssertEqual(rows, before)
        // Lines apart from one another, as Carry On looks for those that couldn't be before.
        Imports.put(told, done: 2, of: [0, 3], in: &rows)
        XCTAssertEqual(rows.map(\.found?.trackId), [nil, nil, "t1", "t1"])
    }

    /// 2026-12-28: one song whose search couldn't be read ended the import, at the same song each time.
    func testASongThatCouldntBeLookedForIsLookedForAgain() {
        let song = ImportTrack(title: "Song")
        let unread = ImportFound(state: .notFound, why: "Its answer couldn't be read just now.", unread: true)
        let rows = [
            ImportRow(id: 0, track: song, found: ImportFound(state: .notFound)),
            ImportRow(id: 1, track: song, found: unread),
        ]
        XCTAssertTrue(Imports.canCarryOn(rows, ready: true, downloading: false))
        XCTAssertFalse(Imports.canCarryOn([rows[0]], ready: true, downloading: false))
        // In a child's profile: looked for, and there's no clean one. Nothing to look for again.
        let onlyExplicit = ImportFound(state: .notFound, why: "No clean version of this song was found.")
        XCTAssertFalse(onlyExplicit.isUnread)
        XCTAssertEqual(ImportFound.told(in: ["found": ["state": "not_found", "unread": true]])?.isUnread, true)
        // Those that couldn't be are looked for after the ones never looked for.
        let list = (0..<5).map { ImportRow(id: $0, track: song, found: $0 == 2 ? rows[0].found : nil) }
        XCTAssertEqual(Imports.stillToFind(list, later: [0, 3]), [1, 4, 0, 3])
        let counts = Imports.counts(rows)
        XCTAssertEqual([counts.notFound, counts.unread, counts.waiting], [1, 1, 0])
        XCTAssertEqual(
            Imports.summary(counts), "2 songs: 1 not found, 1 couldn't be looked for just now")
    }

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

    /// Carry On, while Download Automatically was still putting songs in the queue, and then Stop, left
    /// the page busy for good.
    func testCarryOnWaitsForADownloadBeingQueued() {
        let rows = [ImportRow(id: 0, track: ImportTrack(title: "A"))]
        XCTAssertTrue(Imports.canCarryOn(rows, ready: true, downloading: false))
        XCTAssertFalse(Imports.canCarryOn(rows, ready: true, downloading: true))
        XCTAssertFalse(Imports.canCarryOn(rows, ready: false, downloading: false))
        XCTAssertFalse(Imports.canCarryOn([], ready: true, downloading: false))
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
                songs: 120, unreadable: 1, planId: "p_1", found: 96, ownNames: 20, notIdentified: 18, already: 4,
                cantCome: 3, megabytes: 812.4))
        XCTAssertEqual(found.copies, 116)
        XCTAssertEqual(
            found.words,
            "120 songs in the folder: 96 found, which come in with their official details and "
                + "keep your files' own sound; 20 under their own names, to play now (18 of "
                + "them in Not Identified Yet); 4 you have already; 3 of a kind the library doesn't take (such as WAV or "
                + "AIFF), left out; 1 that couldn't be read.")
        // Read again once some are in: those are the owner's already, though the plan hasn't them.
        let again = try XCTUnwrap(
            FolderCopy(summary: [
                "plan_id": "p_4", "songs": 11, "left_out": 1, "already": 8,
                "summary": ["with_details": 2, "skipped": ["already_in_library": 1]] as [String: Any],
            ]))
        XCTAssertEqual([again.songs, again.copies, again.already, again.cantCome], [12, 2, 9, 1])
        // A whole number of megabytes reads as well, and nothing to say is still a sentence.
        let small = try XCTUnwrap(
            FolderCopy(summary: ["plan_id": "p_2", "songs": 1, "summary": ["disk_mb": 3]]))
        XCTAssertEqual(small.megabytes, 3)
        XCTAssertEqual(small.words, "1 song in the folder.")
        XCTAssertNil(FolderCopy(summary: ["songs": 3]))
        // AIFF and the like aren't read, so the engine counts them apart (2026-12-25).
        let odd = try XCTUnwrap(
            FolderCopy(summary: ["plan_id": "p_3", "songs": 0, "left_out": 2, "summary": [:] as [String: Any]]))
        XCTAssertEqual(
            odd.words,
            "2 songs in the folder: 2 of a kind the library doesn't take (such as WAV or AIFF), left out.")
    }

    /// 2026-12-24: a folder bigger than the free space was copied until the drive was full.
    func testAFolderThatWontFitSaysSoFirst() throws {
        let plan: [String: Any] = ["with_details": 2, "disk_mb": 41_250.0]
        func read(_ room: Any?) throws -> FolderCopy {
            var said: [String: Any] = ["plan_id": "p_1", "songs": 2, "summary": plan]
            said["room_mb"] = room
            return try XCTUnwrap(FolderCopy(summary: said))
        }
        let words = try XCTUnwrap(try read(12_000.0).wontFit)
        XCTAssertTrue(words.hasPrefix("They won't all fit: they take about 41.2 GB, and"), words)
        XCTAssertTrue(words.contains("has room for 12 GB. What fits is copied in"), words)
        XCTAssertNil(try read(41_250).wontFit)  // a whole number, and just enough
        XCTAssertNil(try read(nil).wontFit)  // the drive can't say
        XCTAssertNotNil(try read(0).wontFit)
    }

    /// 2026-12-24: once they were "being copied", nothing said how it ended.
    func testHowAFolderCopiedInStands() throws {
        let said = """
            {"batch_id": "b_1", "copied": 12, "waiting": 287, "held": null, "failed": 1,
             "problems": [{"job_id": 7, "name": "Band - Melody.mp3", "message": "It was on YouTube Music."}],
             "folder": "/Volumes/Old/Songs"}
            """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let going = try decoder.decode(CopiedIn.self, from: Data(said.utf8))
        XCTAssertFalse(going.isOver)
        XCTAssertEqual(
            going.words,
            "12 of 300 copied into your library so far, each showing up as it's copied. The folder "
                + "itself isn't changed. 1 song couldn't be.")
        XCTAssertEqual(going.problems.map(\.why), ["It was on the music service."])
        XCTAssertEqual(CopiedIn.Problem(jobId: 1, name: "A").why, "It couldn't be copied in.")
        XCTAssertTrue(
            CopiedIn(batchId: "b_1", copied: 1, waiting: 2, held: "The drive is full.").words
                .hasSuffix("isn't changed. The drive is full."))

        func ended(_ copied: Int, _ failed: Int) -> String {
            CopiedIn(batchId: "b_1", copied: copied, failed: failed).words
        }
        XCTAssertEqual(ended(288, 12), "288 songs copied into your library · 12 couldn't be.")
        XCTAssertEqual(ended(1, 0), "1 song copied into your library.")
        XCTAssertEqual(ended(0, 3), "3 songs couldn't be copied in.")
        XCTAssertEqual(ended(0, 0), "There's nothing left to copy in.")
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
