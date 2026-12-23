import XCTest

@testable import MusicOrganizerKit

/// The queue takes in what a new reading of the library says (2026-12-23).
final class QueueRefreshTests: XCTestCase {
    private func song(_ number: Int, title: String? = nil, folder: String = "Music/A/B") -> Track {
        let title = title ?? "Song \(number)"
        return Track(path: "\(folder)/\(title).m4a", title: title, trackId: "t_\(number)")
    }

    private var songs: [Track] { (1...5).map { song($0) } }

    func testAnEditedSongIsPlayedFromWhereItIsNow() {
        var queue = PlayQueue()
        queue.play(songs, startAt: 1)
        let edited = songs.map { $0.trackId == "t_4" ? song(4, title: "Another Name") : $0 }
        XCTAssertTrue(queue.refresh(with: Library(tracks: edited)))
        XCTAssertEqual(queue.current?.title, "Song 2")
        XCTAssertEqual(queue.upNext.map(\.title), ["Song 3", "Another Name", "Song 5"])
        XCTAssertEqual(queue.upNext[1].path, "Music/A/B/Another Name.m4a")
        // Read again with nothing new: nothing to draw again.
        XCTAssertFalse(queue.refresh(with: Library(tracks: edited)))
    }

    func testADeletedSongLeavesAndThePlaceIsKept() {
        var queue = PlayQueue()
        queue.play(songs, startAt: 2)
        let left = songs.filter { !["t_1", "t_4"].contains($0.trackId) }
        // Not at the first reading without them: a second one is asked for.
        XCTAssertFalse(queue.refresh(with: Library(tracks: left)))
        XCTAssertTrue(queue.isWithoutSome)
        XCTAssertEqual(queue.upNext.map(\.title), ["Song 4", "Song 5"])
        XCTAssertTrue(queue.refresh(with: Library(tracks: left)))
        XCTAssertFalse(queue.isWithoutSome)
        XCTAssertEqual(queue.current?.title, "Song 3")
        XCTAssertEqual(queue.upNext.map(\.title), ["Song 5"])
        XCTAssertEqual(queue.back()?.title, "Song 2")
        XCTAssertEqual(queue.back()?.title, "Song 2")  // the first one now
    }

    func testASongMissedByOneReadingStays() {
        // Its file was being changed for its new copy (an edit, a 256 swap) as the library was read.
        var queue = PlayQueue()
        queue.play(songs, startAt: 0)
        let without = Library(tracks: songs.filter { $0.trackId != "t_3" })
        XCTAssertFalse(queue.refresh(with: without))
        XCTAssertFalse(queue.refresh(with: Library(tracks: songs)))
        XCTAssertFalse(queue.isWithoutSome)
        // Missed another time, much later: that's its first time again.
        XCTAssertFalse(queue.refresh(with: without))
        XCTAssertEqual(queue.upNext.map(\.title), ["Song 2", "Song 3", "Song 4", "Song 5"])
        // Another list played: nothing is left over from this one.
        queue.play(Array(songs[1...3]), startAt: 0)
        XCTAssertFalse(queue.isWithoutSome)
    }

    func testTheOnePlayingStaysAndTakesItsNewNames() {
        var queue = PlayQueue()
        queue.play(songs, startAt: 0)
        XCTAssertTrue(queue.refresh(with: Library(tracks: [song(1, title: "Renamed"), song(2)])))
        XCTAssertEqual(queue.current?.title, "Renamed")
        // Deleted while it plays: it's open already, and what follows isn't lost. (The three the
        // first reading was without leave at this one.)
        XCTAssertTrue(queue.refresh(with: Library(tracks: [song(2)])))
        XCTAssertEqual(queue.current?.title, "Renamed")
        XCTAssertFalse(queue.isWithoutSome)
        XCTAssertEqual(queue.advance()?.title, "Song 2")
        XCTAssertNil(queue.advance())
    }

    func testADeletedSongDoesNotComeBackWithShuffle() {
        var queue = PlayQueue()
        queue.play(songs, startAt: 0)
        queue.setShuffle(true)
        for _ in 1...2 { _ = queue.refresh(with: Library(tracks: songs.filter { $0.trackId != "t_3" })) }
        queue.setShuffle(false)
        XCTAssertEqual(queue.upNext.map(\.title), ["Song 2", "Song 4", "Song 5"])
        queue.setShuffle(true)
        XCTAssertEqual(Set(queue.upNext.map(\.title)), ["Song 2", "Song 4", "Song 5"])
    }

    func testSongsFromTheServiceAndAnEmptyAnswerLeaveTheQueueAlone() {
        var queue = PlayQueue()
        let found = SearchResult(videoId: "DuQGokwsWF8", title: "Found", artists: ["A"]).track
        queue.play([songs[0], found, songs[1]])
        XCTAssertFalse(queue.refresh(with: Library(tracks: Array(songs[0...1]))))
        XCTAssertEqual(queue.upNext.map(\.title), ["Found", "Song 2"])
        // Nothing at all in the library: it says nothing of which songs were deleted.
        XCTAssertFalse(queue.refresh(with: .empty))
        XCTAssertEqual(queue.upNext.count, 2)
        var idle = PlayQueue()
        XCTAssertFalse(idle.refresh(with: Library(tracks: songs)))
    }

    func testAnAlbumIsFollowedToItsNewFolder() {
        let library = Library(tracks: songs)
        let album = library.albums[0]
        // One of its songs edited: the same album, with the song as it is now.
        let edited = songs.map { $0.trackId == "t_2" ? song(2, title: "Edited") : $0 }
        XCTAssertEqual(
            Library(tracks: edited).now(album)?.tracks.map(\.title).contains("Edited"), true)
        // The album given another name: its folder, and so its id, is another.
        let moved = Library(tracks: (1...5).map { song($0, folder: "Music/A/New Name") })
        XCTAssertEqual(moved.now(album)?.id, "Music/A/New Name")
        XCTAssertNil(Library(tracks: [song(9, folder: "Music/C/D")]).now(album))
    }

    func testTheSameSongUnderAnotherName() {
        XCTAssertTrue(song(1).isSameSong(as: song(1, title: "Renamed")))
        XCTAssertFalse(song(1).isSameSong(as: song(2, title: "Song 1")))
        let found = SearchResult(videoId: "DuQGokwsWF8", title: "Found", artists: ["A"]).track
        XCTAssertTrue(found.isSameSong(as: found))
        XCTAssertFalse(found.isSameSong(as: song(1)))
    }
}
