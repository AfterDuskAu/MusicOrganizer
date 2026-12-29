import XCTest

@testable import MusicOrganizerKit

final class ProfileTransferTests: XCTestCase {
    /// 2026-12-29: eleven choices were left behind, with the page saying they came.
    func testEveryChoiceInSettingsGoesAlong() throws {
        let (a, b) = ("org.musicorganizer.test-\(UUID().uuidString)", "org.musicorganizer.test-\(UUID().uuidString)")
        let (here, there) = (try XCTUnwrap(UserDefaults(suiteName: a)), try XCTUnwrap(UserDefaults(suiteName: b)))
        defer { here.removePersistentDomain(forName: a); there.removePersistentDomain(forName: b) }
        let words = [FilmLanguage.key, SubtitleLook.sizeKey, OriginalLanguage.key, "sidebarLibrary", "sidebarSeen"]
        let switches = [
            SubtitleLook.boxKey, ClearerVoices.key, LyricsTiming.key, "keepDownloadsSeparate", WatchedShown.key,
        ]
        for key in words { here.set("chosen", forKey: key) }
        for key in switches { here.set(false, forKey: key) }
        here.set(Data("[1]".utf8), forKey: "songColumns")
        SettingsCarrier.unpack(SettingsCarrier.pack(from: here), into: there)
        for key in words { XCTAssertEqual(there.string(forKey: key), "chosen", key) }
        for key in switches { XCTAssertEqual(there.object(forKey: key) as? Bool, false, key) }
        XCTAssertEqual(there.data(forKey: "songColumns"), Data("[1]".utf8))
    }

    private func scratch() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "transfer-test-\(UUID().uuidString)"))
    }

    /// The engine stopped part way through an export: said, and not "Exporting…" until the app is quit.
    func testAnExportCutOffIsToldFromOneUnderWayOrEnded() throws {
        func read(_ said: String) throws -> TransferStatus {
            try JSONDecoder().decode(TransferStatus.self, from: Data(said.utf8))
        }
        let working = #"{"kind":"export","done":120,"total":1013,"name":"A Song.m4a"}"#
        XCTAssertFalse(TransferStatus.wasCutOff(try read(#"{"working":\#(working),"last":null}"#)))
        XCTAssertFalse(TransferStatus.wasCutOff(try read(#"{"working":null,"last":{"kind":"export","ok":true}}"#)))
        XCTAssertFalse(TransferStatus.wasCutOff(try read(#"{"working":null,"last":{"kind":"export","ok":false}}"#)))
        // No answer; or one from an engine started since, which knows of none.
        XCTAssertTrue(TransferStatus.wasCutOff(nil))
        XCTAssertTrue(TransferStatus.wasCutOff(try read(#"{"working":null,"last":null}"#)))
        XCTAssertTrue(TransferStatus.cutOff("export").contains("isn't a whole export"))
        XCTAssertTrue(TransferStatus.cutOff("import").contains("Import it again"))
    }

    func testOnlyTheNamedSettingsTravelAndComeBack() throws {
        let here = try scratch()
        here.set("warm", forKey: "appLook")
        here.set(true, forKey: NextEpisode.key)
        here.set(["a", "b"], forKey: "sidebarHidden")
        here.set(true, forKey: "shareWithDevices")  // sharing never starts by itself elsewhere
        here.set("/Users/someone/Music", forKey: "libraryRoot")
        let packed = SettingsCarrier.pack(from: here)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(packed))
        let values = try XCTUnwrap(packed["values"] as? [String: Any])
        XCTAssertEqual(Set(values.keys), ["appLook", NextEpisode.key, "sidebarHidden"])

        let there = try scratch()
        // Whatever an export says, only the named settings are taken from it.
        var tampered = packed
        var more = values
        more["shareWithDevices"] = ["value": true]
        tampered["values"] = more
        XCTAssertEqual(SettingsCarrier.unpack(tampered, into: there), 3)
        XCTAssertEqual(there.string(forKey: "appLook"), "warm")
        XCTAssertTrue(there.bool(forKey: NextEpisode.key))
        XCTAssertEqual(there.stringArray(forKey: "sidebarHidden"), ["a", "b"])
        XCTAssertNil(there.object(forKey: "shareWithDevices"))
        XCTAssertNil(there.object(forKey: "libraryRoot"))
    }

    func testAWayAFilmWasPlayedNeverTravels() throws {
        let here = try scratch()
        let made = "tok" + String(repeating: "9", count: 20)  // as a plugin's set-up might hold
        let said = #"{"kind":"url","url":"https://films.invalid/\#(made)/film.mp4","trackers":[]}"#
        var entry = WatchHistory.Entry(id: "tt1", kind: .movie, name: "A Film", seconds: 30, length: 100)
        entry.stream = try JSONDecoder().decode(MediaStream.self, from: Data(said.utf8))
        entry.playName = "A Film"
        here.set(try JSONEncoder().encode([entry]), forKey: WatchHistory.key)
        let places = ["https://films.invalid/\(made)/film.mp4": ["seconds": 30.0, "at": 0.0],
                      "/Movies/A Film.mp4": ["seconds": 12.0, "at": 0.0]]
        here.set(try JSONSerialization.data(withJSONObject: places), forKey: FilmPositions.key)

        let packed = SettingsCarrier.pack(from: here)
        let written = String(decoding: try JSONSerialization.data(withJSONObject: packed), as: UTF8.self)
        let values = try XCTUnwrap(packed["values"] as? [String: [String: String]])
        let history = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(values[WatchHistory.key]?["data"])))
        XCTAssertFalse(String(decoding: history, as: UTF8.self).contains(made))
        XCTAssertFalse(written.contains(made))
        // What was watched, and how far, still goes.
        let back = try JSONDecoder().decode([WatchHistory.Entry].self, from: history)
        XCTAssertEqual(back.map(\.name), ["A Film"])
        XCTAssertEqual(back.first?.seconds, 30)
        XCTAssertNil(back.first?.stream)
        let positions = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(values[FilmPositions.key]?["data"])))
        let kept = try XCTUnwrap(JSONSerialization.jsonObject(with: positions) as? [String: Any])
        XCTAssertEqual(Array(kept.keys), ["/Movies/A Film.mp4"])
    }

    /// 2026-12-29: a plugin may give its posters from an address with the owner's own key in it.
    func testAPicturesAddressThatMayHoldAKeyNeverTravels() throws {
        let here = try scratch()
        let made = "a1" + String(repeating: "b2", count: 9)  // as a plugin's set-up might hold
        func item(_ id: String, _ poster: String) -> MediaItem {
            MediaItem(
                id: id, type: "movie", name: "Film \(id)", poster: poster, posterShape: "poster", year: nil,
                rating: nil, genres: [])
        }
        let usual = "https://pictures.invalid/poster/small/tt0111161/img"
        var list = Watchlist()
        list.toggle(item("tt1", "https://posters.invalid/\(made)/poster/tt1.jpg"))
        list.toggle(item("tt2", usual))
        list.save(in: here)
        var history = WatchHistory()
        history.watched(.watching(item("tt3", "https://posters.invalid/p/tt3.jpg?apikey=short")))
        history.save(in: here)
        let written = String(decoding: try JSONSerialization.data(withJSONObject: SettingsCarrier.pack(from: here)), as: UTF8.self)
        XCTAssertFalse(written.isEmpty)
        for key in [Watchlist.key, WatchHistory.key] {
            let kept = SettingsCarrier.cleaned(key, try XCTUnwrap(here.data(forKey: key)))
            let said = String(decoding: kept, as: UTF8.self)
            XCTAssertFalse(said.contains(made))
            XCTAssertFalse(said.contains("apikey"))
        }
        let there = try scratch()
        there.set(SettingsCarrier.cleaned(Watchlist.key, try XCTUnwrap(here.data(forKey: Watchlist.key))), forKey: Watchlist.key)
        let back = Watchlist.saved(in: there).items
        XCTAssertEqual(Set(back.map(\.id)), ["tt1", "tt2"])
        XCTAssertNil(back.first { $0.id == "tt1" }?.poster)
        XCTAssertEqual(back.first { $0.id == "tt2" }?.poster, usual)
        // The usual ones, whose own names are codes, stay; a record with none to leave out is as it was.
        for address in [
            usual, "https://pictures.invalid/t/p/w500/aB3dE5fG7hJ9kL1m.jpg", "https://pictures.invalid/a/poster_images/7442/small.jpg?1",
        ] { XCTAssertFalse(SettingsCarrier.mayHoldAKey(address), address) }
        XCTAssertTrue(SettingsCarrier.mayHoldAKey("https://" + ["name", "word"].joined(separator: ":") + "@pictures.invalid/a.jpg"))
        let plain = Data(#"[{"id":"tt2","poster":"https://pictures.invalid/a.jpg"}]"#.utf8)
        XCTAssertEqual(SettingsCarrier.withoutKeyedPictures(plain), plain)
    }

    // MARK: an import adds to the watching here (2026-12-23, the second audit)

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
    private func title(_ id: String, _ type: String = "movie") -> MediaItem {
        MediaItem(
            id: id, type: type, name: "Title \(id)", poster: nil, posterShape: "poster", year: nil, rating: nil,
            genres: [])
    }

    /// Packs `from`'s records as an export does, and unpacks them into `into`.
    private func carry(_ from: UserDefaults, into: UserDefaults) {
        SettingsCarrier.unpack(SettingsCarrier.pack(from: from), into: into, now: at(10_000))
    }

    func testAnImportAddsToTheWatchingHereAndNeverReplacesIt() throws {
        // Here: what's been watched since the export was made.
        let here = try scratch()
        var list = Watchlist()
        list.toggle(title("tt-old-c"), now: at(40))  // put on before the export took it off
        list.toggle(title("tt-here"), now: at(300))
        list.toggle(title("tt-gone"), now: at(50))
        list.toggle(title("tt-gone"), now: at(400))  // taken off here after the export put it on
        list.save(in: here)
        var done = Finished()
        done.mark("tt-here:1:1", watched: true, now: at(300))
        done.mark("tt-unmarked", watched: true, now: at(10))
        done.mark("tt-unmarked", watched: false, now: at(500))  // marked Not Watched since
        done.save(in: here)
        WatchHistory([WatchHistory.Entry(id: "tt-both", kind: .movie, name: "Both", seconds: 900, length: 6000,
                                         at: at(600))]).save(in: here)  // fmt: skip
        MediaFavourites([title("tt-heart-here")]).save(in: here)
        var down = ThumbsDown()
        down.toggle(title("tt-down-here"), now: at(100))
        down.save(in: here)
        FilmPositions(["/Movies/A.mp4": .init(seconds: 500, at: at(700))]).save(in: here)

        // The export, made in October.
        let export = try scratch()
        var theirs = Watchlist()
        theirs.toggle(title("tt-export"), now: at(20))
        theirs.toggle(title("tt-gone"), now: at(60))
        theirs.toggle(title("tt-old-c"), now: at(30))
        theirs.toggle(title("tt-old-c"), now: at(80))  // taken off there, later than put on here
        theirs.save(in: export)
        var theirDone = Finished()
        theirDone.mark("tt-export:1:1", watched: true, now: at(20))
        theirDone.mark("tt-unmarked", watched: true, now: at(30))
        theirDone.save(in: export)
        WatchHistory([
            WatchHistory.Entry(id: "tt-both", kind: .movie, name: "Both", seconds: 100, length: 6000, at: at(20)),
            WatchHistory.Entry(id: "tt-only-there", kind: .movie, name: "There", seconds: 60, length: 6000,
                               at: at(25)),
        ]).save(in: export)  // fmt: skip
        MediaFavourites([title("tt-heart-there"), title("tt-down-here"), title("tt-heart-here")]).save(in: export)
        var theirDown = ThumbsDown()
        // Hearted here with no time: a thumbs down with one is the later word (`Likes`, 2026-12-23).
        theirDown.toggle(title("tt-heart-here"), now: at(20))
        theirDown.toggle(title("tt-down-there"), now: at(20))
        theirDown.save(in: export)
        FilmPositions([
            "/Movies/A.mp4": .init(seconds: 100, at: at(20)), "/Movies/B.mp4": .init(seconds: 200, at: at(20)),
        ]).save(in: export)

        carry(export, into: here)

        let after = Watchlist.saved(in: here)
        XCTAssertEqual(Set(after.items.map(\.id)), ["tt-here", "tt-export"])
        XCTAssertEqual(after.added["tt-export"], at(20))
        XCTAssertNotNil(after.takenOffAt["tt-old-c"])  // the export's take-off was newer: it's off
        XCTAssertEqual(after.takenOffAt["tt-gone"], at(400))  // taken off here later: it stays off
        let watched = try XCTUnwrap(Finished.saved(in: here))
        XCTAssertTrue(watched.contains("tt-here:1:1"))
        XCTAssertTrue(watched.contains("tt-export:1:1"))
        XCTAssertFalse(watched.contains("tt-unmarked"))  // Not Watched here, later than watched there
        let history = WatchHistory.saved(in: here)
        XCTAssertEqual(history.entries.map(\.id), ["tt-both", "tt-only-there"])
        XCTAssertEqual(history.entries.first?.seconds, 900)  // the later of the two
        // The export's heart for a title with a thumbs down here (at 100) loses to it, as the sync
        // settles them: the one with a time wins, and the heart's take-off is at its time.
        let hearts = MediaFavourites.saved(in: here)
        XCTAssertEqual(hearts.items.map(\.id), ["tt-heart-there"])
        XCTAssertEqual(hearts.takenOffAt["tt-down-here"], at(100))
        XCTAssertEqual(hearts.takenOffAt["tt-heart-here"], at(20))
        XCTAssertEqual(
            Set(ThumbsDown.saved(in: here).items.map(\.id)), ["tt-down-here", "tt-heart-here", "tt-down-there"])
        let places = FilmPositions.saved(in: here)
        XCTAssertEqual(places.place(of: "/Movies/A.mp4"), 500)  // the newer place
        XCTAssertEqual(places.place(of: "/Movies/B.mp4"), 200)
    }

    func testAnImportIntoAProfileWithNothingOfItsOwnTakesItAsItCame() throws {
        let export = try scratch()
        var theirs = Watchlist()
        theirs.toggle(title("tt2"), now: at(10))
        theirs.toggle(title("tt1"), now: at(20))
        theirs.toggle(title("tt-off"), now: at(5))
        theirs.toggle(title("tt-off"), now: at(30))
        theirs.save(in: export)
        var theirDone = Finished()
        theirDone.mark("tt1", watched: true, now: at(20))
        theirDone.save(in: export)
        let progress = Data(#"{"tt1":{"latest":"tt1:1:2"}}"#.utf8)
        export.set(progress, forKey: SeriesProgress.key)

        let fresh = try scratch()
        carry(export, into: fresh)
        XCTAssertEqual(Watchlist.saved(in: fresh), Watchlist.saved(in: export))
        XCTAssertEqual(Finished.saved(in: fresh), Finished.saved(in: export))
        XCTAssertEqual(fresh.data(forKey: SeriesProgress.key), progress)

        // Into one that has its own: which episode each series is at is read again here.
        let own = try scratch()
        let mine = Data(#"{"tt9":{"latest":"tt9:3:1"}}"#.utf8)
        own.set(mine, forKey: SeriesProgress.key)
        carry(export, into: own)
        XCTAssertEqual(own.data(forKey: SeriesProgress.key), mine)
    }

    /// Songs not to be suggested (2026-12-24: carried by an export, and dropped by the import, which
    /// joins each record by name and had no line for this one).
    func testSongsNotToBeSuggestedAreAddedByAnImport() throws {
        let (export, here) = (try scratch(), try scratch())
        var theirs = NotSuggested()
        theirs.add(["one", "both"])
        theirs.save(in: export)
        var mine = NotSuggested()
        mine.add(["both", "mine"])
        mine.save(in: here)
        carry(export, into: here)
        XCTAssertEqual(NotSuggested.saved(in: here).ids, ["one", "both", "mine"])

        // A day's copy of the records brings them back the same way.
        let fresh = try scratch()
        RecordsCopy.add(RecordsCopy.texts(from: here), into: fresh)
        XCTAssertEqual(NotSuggested.saved(in: fresh).ids, ["one", "both", "mine"])
    }

    func testTheEpisodeASeriesIsAtAndHowItWasPlayedTravelWithoutTheAddress() throws {
        let here = try scratch()
        let said = #"{"kind":"url","url":"https://films.invalid/key/e2.mp4","quality":"1080p","trackers":[]}"#
        var entry = WatchHistory.Entry(id: "tt5", kind: .series, name: "A Series", seconds: 30, length: 100)
        entry.stream = try JSONDecoder().decode(MediaStream.self, from: Data(said.utf8))
        (entry.episodeId, entry.source) = ("tt5:1:2", "org.plugin.one")
        here.set(try JSONEncoder().encode([entry]), forKey: WatchHistory.key)

        let there = try scratch()
        carry(here, into: there)
        let back = try XCTUnwrap(WatchHistory.saved(in: there).entries.first)
        XCTAssertNil(back.stream)
        XCTAssertEqual(back.episodeId, "tt5:1:2")
        XCTAssertEqual(back.played, NextEpisode.Played(addonId: "org.plugin.one", quality: "1080p"))
    }

    func testTheSettingsPartSaysHowMuchWatchingItCarries() throws {
        let said = #"{"parts":{"settings":{"addons":6}}}"#
        let contents = try JSONDecoder().decode(ProfileContents.self, from: Data(said.utf8))
        XCTAssertEqual(
            contents.about("settings", watchlist: 300, watched: 5200),
            "your choices in Settings, 6 plugins, 300 on the Watchlist, 5,200 watched")
        XCTAssertEqual(contents.about("settings", watchlist: 0, watched: 0), "your choices in Settings, and 6 plugins")
    }

    func testWhatAnImportBringsIsSaidInPlainWords() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let said = #"{"profile":"D","songs":{"brought":2,"already":1,"beside":1},"#
            + #""films":{"brought":0,"already":0},"records":"kept_own","addons":1}"#
        let summary = try decoder.decode(TransferSummary.self, from: Data(said.utf8))
        let lines = summary.lines(done: false)
        XCTAssertEqual(lines.first, "2 songs and videos would come in; 1 are in this library already.")
        XCTAssertTrue(lines.contains { $0.contains("nothing of yours is written over") })
        XCTAssertEqual(lines.last, "1 plugin would be added.")
        XCTAssertEqual(lines.count, 3)  // no line about films: there are none
        // Files of the export's that couldn't be read are named (2026-12-29: one of them ended the import).
        func left(_ names: [String]) throws -> String? {
            let list = names.map { "\"\($0)\"" }.joined(separator: ",")
            return try decoder.decode(TransferSummary.self, from: Data(#"{"unread":[\#(list)]}"#.utf8))
                .lines(done: true).last
        }
        XCTAssertNil(try left([]))
        XCTAssertEqual(
            try left(["One.m4a"]), "1 of the export's files couldn't be read, so it was left out: One.m4a.")
        XCTAssertEqual(
            try left((1...7).map(String.init)),
            "7 of the export's files couldn't be read, so they were left out: 1, 2, 3, 4, 5 and 2 more.")
    }

    func testAPartSaysWhatItAmountsTo() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let said = #"{"parts":{"music":{"files":3,"bytes":3000000},"movies":{"files":0,"bytes":0},"#
            + #""records":{"favourites":1,"playlists":2},"settings":{"addons":4,"addons_left_out":["Set Up"]}}}"#
        let contents = try decoder.decode(ProfileContents.self, from: Data(said.utf8))
        XCTAssertTrue(contents.about("music").hasPrefix("3 files · "))
        XCTAssertEqual(contents.about("movies"), "nothing yet")
        XCTAssertEqual(contents.about("records"), "2 playlists, 1 favourite, and what's been played")
        XCTAssertEqual(contents.about("settings"), "your choices in Settings, and 4 plugins")
        XCTAssertEqual(contents.parts["settings"]?.addonsLeftOut, ["Set Up"])
    }
}
