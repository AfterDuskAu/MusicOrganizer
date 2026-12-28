import XCTest

@testable import MusicOrganizerKit

/// What a song's menu does, and a pick's (2026-12-23).
final class SongMenuTests: XCTestCase {
    private func song(
        _ path: String, _ title: String, album: String? = "One", source: String? = nil, video: Bool? = nil
    ) -> Track {
        Track(
            path: path, title: title, artist: "A", albumArtist: "A", album: album, trackId: "id-\(title)",
            source: source, video: video)
    }

    // MARK: Go to Album

    func testASongsAlbumIsFoundInTheLibraryAndUnderDownloads() {
        let here = song("Music/A/One/1.m4a", "Here")
        let apart = song("Music/A/Two/1.m4a", "Apart", album: "Two", source: "youtube_music")
        let main = Library(tracks: [here])
        let everything = Library(tracks: [here, apart])
        XCTAssertEqual(Library.album(for: here, main: main, everything: everything)?.id, "Music/A/One")
        XCTAssertEqual(Library.album(for: apart, main: main, everything: everything)?.id, "Music/A/Two")
        // Gone from the library since the list was drawn.
        XCTAssertNil(Library.album(for: apart, main: main, everything: main))
    }

    func testASongWithNoAlbumAVideoAndOneOfTheServicesHaveNoneToGoTo() {
        let bare = song("Music/A/Bare.m4a", "Bare", album: nil)
        let blank = song("Music/A/Blank.m4a", "Blank", album: " ")
        let video = song("Music/Videos/A/Video.mp4", "Video", album: "One", video: true)
        let library = Library(tracks: [bare, blank, video])
        for one in [bare, blank, video] {
            XCTAssertNil(Library.album(for: one, main: library, everything: library), one.title)
        }
        let found = SearchResult(videoId: "abc", title: "Found", artists: ["A"], album: "One").track
        XCTAssertNil(Library.album(for: found, main: library, everything: library))
    }

    func testAnAlbumOpenedFromADownloadShowsThatSong() {
        // One folder, with a song of the library's and one kept only under Downloads.
        let mine = song("Music/A/One/1.m4a", "Mine")
        let download = song("Music/A/One/2.m4a", "Download", source: "youtube_music")
        let main = Library(tracks: [mine])
        let everything = Library(tracks: [mine, download])
        let fromDownload = Library.album(for: download, main: main, everything: everything)!
        XCTAssertEqual(
            Library.now(fromDownload, main: main, everything: everything)?.tracks.map(\.title), ["Download", "Mine"])
        // From the Albums page, the library's own.
        let fromAlbums = main.albums[0]
        XCTAssertEqual(Library.now(fromAlbums, main: main, everything: everything)?.tracks.map(\.title), ["Mine"])
        // Its song deleted since: there's no album any more.
        XCTAssertNil(Library.now(fromAlbums, main: .empty, everything: .empty))
    }

    // MARK: hearts

    func testManyHeartsAreOneQuestion() async throws {
        var asked: [[String: Any]] = []
        let answer = try await HeartsTogether.set(["a", "b", "a"], on: true) { params in
            asked.append(params)
            return FavouritesAnswer(favourites: ["a", "b"])
        }
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked[0]["track_ids"] as? [String], ["a", "b"])
        XCTAssertEqual(asked[0]["on"] as? Bool, true)
        XCTAssertNil(asked[0]["track_id"])
        XCTAssertEqual(answer?.favourites, ["a", "b"])
    }

    func testOneHeartIsAskedAsItAlwaysWas() async throws {
        var asked: [[String: Any]] = []
        _ = try await HeartsTogether.set(["a"], on: false) { params in
            asked.append(params)
            return FavouritesAnswer(favourites: [])
        }
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked[0]["track_id"] as? String, "a")
        XCTAssertNil(asked[0]["track_ids"])
        let none = try await HeartsTogether.set([], on: true) { _ in FavouritesAnswer(favourites: []) }
        XCTAssertNil(none)
    }

    func testAnEngineThatTakesOneAtATimeIsAskedForEachAndOnlyItsLastAnswerCounts() async throws {
        var hearts: [String] = []
        let answer = try await HeartsTogether.set(["a", "b", "c"], on: true) { params in
            guard let id = params["track_id"] as? String else {
                throw RPCError(code: RPCError.invalidParams, message: "The parameter 'track_id' is missing.")
            }
            hearts.append(id)
            return FavouritesAnswer(favourites: hearts)
        }
        XCTAssertEqual(answer?.favourites, ["a", "b", "c"])
    }

    func testAnyOtherTroubleIsSaidAndNotAskedAgain() async {
        var asked = 0
        do {
            _ = try await HeartsTogether.set(["a", "b"], on: true) { _ in
                asked += 1
                throw RPCError(code: -32000, message: "The disk is full.")
            }
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(asked, 1)
        }
    }

    // MARK: Don't Suggest This

    func testASongNotWantedIsRememberedOnceAndTheOldestGoFirst() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "NotSuggestedTests"))
        defer { defaults.removePersistentDomain(forName: "NotSuggestedTests") }
        var kept = NotSuggested.saved(in: defaults)
        XCTAssertEqual(kept.ids, [])
        kept.add(["a", "b", "", "b"])
        kept.add(["a"])
        XCTAssertEqual(kept.ids, ["b", "a"])
        kept.save(in: defaults)
        XCTAssertEqual(NotSuggested.saved(in: defaults), kept)
        kept.add((0..<NotSuggested.most).map { "n\($0)" })
        XCTAssertEqual(kept.ids.count, NotSuggested.most)
        XCTAssertFalse(kept.ids.contains("a"))
        XCTAssertEqual(kept.ids.last, "n\(NotSuggested.most - 1)")
    }

    func testDownloadingItAfterAllTakesItOffTheList() {
        var kept = NotSuggested()
        kept.add(["a", "b"])
        XCTAssertTrue(kept.remove(["b", "c"]))
        XCTAssertFalse(kept.remove(["b"]))
        XCTAssertEqual(kept.ids, ["a"])
    }

    func testTheListIsAProfilesOwnAndGoesWithItsExport() {
        XCTAssertTrue(ProfileSettings.belongsToProfile(NotSuggested.key))
        XCTAssertTrue(SettingsCarrier.carried.contains(NotSuggested.key))
    }

    func testPlayWithSeveralPickedPlaysThose() {
        let songs = ["a", "b", "c", "d", "e"]
        XCTAssertEqual(PickedSongs.toPlay(songs, picked: [4, 1, 9])?.songs, ["b", "e"])
        XCTAssertEqual(PickedSongs.toPlay(songs, picked: [4, 1])?.startAt, 0)
        XCTAssertEqual(PickedSongs.toPlay(songs, picked: [2])?.songs, songs)  // one: the list from there on
        XCTAssertEqual(PickedSongs.toPlay(songs, picked: [2])?.startAt, 2)
        XCTAssertNil(PickedSongs.toPlay(songs, picked: []))
    }
}
