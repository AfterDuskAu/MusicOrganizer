import XCTest

@testable import MusicOrganizerKit

/// Carrying on where something was left, on whichever device, and by the file when it's here;
/// taking back a mark; and what's said when plugins or the internet can't be reached (2026-12-23).
final class CarryOnHereTests: XCTestCase {
    private let movies = URL(fileURLWithPath: "/Scratch/Movies", isDirectory: true)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func file(_ path: String) -> KeptFile {
        let url = movies.appendingPathComponent(path)
        return KeptFile(VideoFiles.File(url: url, bytes: 1, added: now), in: movies)
    }

    private func item(_ id: String, _ type: String, _ name: String) -> MediaItem {
        MediaItem(
            id: id, type: type, name: name, poster: nil, posterShape: "poster", year: nil, rating: nil, genres: [])
    }

    private func way(_ quality: String?) -> MediaStream {
        MediaStream(
            kind: "url", name: quality, title: nil, quality: quality, size: nil, url: "https://films.example/a.mp4",
            videoId: nil, infoHash: nil, fileIndex: nil, trackers: [])
    }

    private var silo: MediaItem { item("tt1", "series", "Silo") }

    private func episode(_ season: Int, _ number: Int) -> MediaDetails.Video {
        MediaDetails.Video(id: "tt1:\(season):\(number)", title: "E\(number)", season: season, episode: number)
    }

    /// An episode as the history has it.
    private func watched(_ id: String, at: Date, seconds: Double = 600, stream: MediaStream? = nil) -> WatchHistory.Entry {
        var entry = WatchHistory.Entry(
            id: "tt1", kind: .series, name: "Silo", item: silo, seconds: seconds, length: 3000, at: at)
        entry.episodeId = id
        if let stream { (entry.stream, entry.source) = (stream, "plugin") }
        return entry
    }

    // MARK: the file on this Mac

    private func shelf() -> (KeptShelf, KeptTitles) {
        var titles = KeptTitles()
        titles.note(silo, for: "show:silo", sure: true)
        titles.note(item("tt2", "movie", "Parasite"), for: "film:parasite (2019)", sure: true)
        return (
            KeptShelf([file("Series/Silo/Season 1/Silo S01E02.mkv"), file("Parasite (2019).mp4")], titles: titles),
            titles
        )
    }

    func testAnEpisodeLeftOnAnotherDeviceIsPlayedFromItsFileHere() {
        let (shelf, titles) = shelf()
        let here = shelf.here(
            watched("tt1:1:2", at: now), episodes: [episode(1, 1), episode(1, 2)], titles: titles)
        XCTAssertEqual(here?.file.episode, 2)
        XCTAssertEqual(here?.episode?.id, "tt1:1:2")
        // One that isn't here, one whose season and number aren't known, and one with no episode.
        XCTAssertNil(shelf.here(watched("tt1:1:1", at: now), episodes: [episode(1, 1)], titles: titles))
        XCTAssertNil(shelf.here(watched("tt1:9:9", at: now), episodes: [episode(1, 2)], titles: titles))
        var bare = watched("tt1:1:2", at: now)
        bare.episodeId = nil
        XCTAssertNil(shelf.here(bare, episodes: [episode(1, 2)], titles: titles))
    }

    func testAFilmIsPlayedFromItsFileHereAndAVideoNever() {
        let (shelf, titles) = shelf()
        let film = WatchHistory.Entry(id: "tt2", kind: .movie, name: "Parasite", item: item("tt2", "movie", "Parasite"))
        XCTAssertEqual(shelf.here(film, episodes: nil, titles: titles)?.file.title, "Parasite")
        XCTAssertNil(shelf.here(film, episodes: nil, titles: titles)?.episode)
        let other = WatchHistory.Entry(id: "tt3", kind: .movie, name: "Other", item: item("tt3", "movie", "Other"))
        XCTAssertNil(shelf.here(other, episodes: nil, titles: titles))
        let video = WatchHistory.Entry(id: "tt2", kind: .video, name: "A Video", item: item("tt2", "movie", "Parasite"))
        XCTAssertNil(shelf.here(video, episodes: nil, titles: titles))
    }

    // MARK: how a series was last played here

    func testAFileSaysNothingOfHowTheNextOneIsPlayed() {
        let entry = watched("tt1:1:1", at: now, stream: .file(movies.appendingPathComponent("a.mkv")))
        XCTAssertNil(entry.played)
        XCTAssertEqual(watched("tt1:1:1", at: now, stream: way("1080p")).played?.quality, "1080p")
    }

    func testHowASeriesWasPlayedHereIsKeptWhenADeviceGoesOnWithIt() {
        var history = WatchHistory([watched("tt1:1:1", at: now, stream: way("1080p"))])
        // The next episode was watched on another device: no way to play came with it.
        history.merge([watched("tt1:1:2", at: now.addingTimeInterval(60))])
        XCTAssertEqual(history.entries[0].episodeId, "tt1:1:2")
        XCTAssertNil(history.entries[0].stream)
        XCTAssertEqual(history.entries[0].played, NextEpisode.Played(addonId: "plugin", quality: "1080p"))
        // And the one after that.
        history.merge([watched("tt1:1:3", at: now.addingTimeInterval(120))])
        XCTAssertEqual(history.entries[0].played?.quality, "1080p")
        // Played here another way since: that one.
        history.watched(watched("tt1:1:4", at: now.addingTimeInterval(180), stream: way("720p")))
        XCTAssertEqual(history.entries[0].played?.quality, "720p")
        // From its file: as it was played before that.
        history.watched(
            watched("tt1:1:5", at: now.addingTimeInterval(240), stream: .file(movies.appendingPathComponent("a.mkv"))))
        XCTAssertEqual(history.entries[0].played?.quality, "720p")
        // Never sent to a device.
        let sent = WatchSync.state(watchlist: Watchlist(), finished: Finished(), history: history)
        let words = String(decoding: (try? JSONEncoder().encode(sent)) ?? Data(), as: UTF8.self)
        XCTAssertTrue(words.contains("tt1:1:5"))
        XCTAssertFalse(words.contains("720p"))
        XCTAssertFalse(words.contains("plugin"))
    }

    // MARK: a film left paused

    func testAPlaceThatHasntMovedIsntNotedAgain() {
        XCTAssertTrue(FilmPositions.hasMoved(600, since: nil))
        XCTAssertFalse(FilmPositions.hasMoved(600.4, since: 600))
        XCTAssertTrue(FilmPositions.hasMoved(601, since: 600))
        XCTAssertTrue(FilmPositions.hasMoved(300, since: 600))
    }

    func testPlayedOnAfterAPauseItGoesWhereAnotherDeviceLeftIt() {
        let paused = now
        let later = watched("tt1:1:1", at: now.addingTimeInterval(3600), seconds: 1500)
        XCTAssertEqual(FilmPositions.elsewhere(later, playedTo: 600, pausedAt: paused), 1500)
        // Gone back to there: that's newer too.
        let back = watched("tt1:1:1", at: now.addingTimeInterval(3600), seconds: 100)
        XCTAssertEqual(FilmPositions.elsewhere(back, playedTo: 600, pausedAt: paused), 100)
        // Older than the pause, the same place, or watched to its end there: on from where it stands.
        XCTAssertNil(
            FilmPositions.elsewhere(
                watched("tt1:1:1", at: now.addingTimeInterval(-1), seconds: 1500), playedTo: 600, pausedAt: paused))
        XCTAssertNil(
            FilmPositions.elsewhere(
                watched("tt1:1:1", at: now.addingTimeInterval(9), seconds: 603), playedTo: 600, pausedAt: paused))
        XCTAssertNil(
            FilmPositions.elsewhere(
                watched("tt1:1:1", at: now.addingTimeInterval(9), seconds: 2950), playedTo: 600, pausedAt: paused))
        XCTAssertEqual(
            FilmPositions.carriedOn(from: 4800), "Carried on from 1:20:00, where another device left it.")
    }

    // MARK: taking back a mark

    func testAnUndoPutsBackOnlyWhatTheMarkChanged() {
        var done = Finished()
        done.mark("a", watched: true)
        XCTAssertEqual(done.changed(by: ["a", "b", "b", "c"], watched: true), ["b", "c"])
        XCTAssertEqual(done.changed(by: ["a", "b"], watched: false), ["a"])
    }

    func testWhereASeriesWasCaughtUpToIsPutBack() {
        var progress = SeriesProgress()
        let read = now
        progress.learned("tt1", episodes: [episode(1, 1), episode(1, 2)], finished: Finished(), now: read)
        let before = progress.series["tt1"]?.caughtUp
        progress.finished("tt1:1:2", of: "tt1")
        XCTAssertEqual(progress.series["tt1"]?.caughtUp, "tt1:1:2")
        progress.putBack(caughtUp: before, of: "tt1")
        XCTAssertEqual(progress.series["tt1"]?.caughtUp, before)
        // Nothing is made for a series never read.
        progress.putBack(caughtUp: "x", of: "tt9")
        XCTAssertNil(progress.series["tt9"])
    }

    // MARK: what couldn't be reached

    func testATitleBeingWatchedAgainStaysInContinueWatchingAfterAnUndo() {
        // Watched before, and again part way; then marked not watched, and that undone.
        var history = WatchHistory([
            .init(id: "tt2", kind: .movie, name: "B", length: 6000),
            .init(id: "tt1", kind: .movie, name: "A", length: 6000),
        ])
        history.place("tt1", seconds: 3000, length: 6000)
        var finished = Finished()
        finished.mark("tt1", watched: true)
        XCTAssertFalse(history.entries.first { $0.id == "tt1" }!.isPartWay(finished: finished))
        history.stillBeingWatched("tt1")
        XCTAssertTrue(history.entries.first { $0.id == "tt1" }!.isPartWay(finished: finished))
        XCTAssertEqual(history.entries.map(\.id), ["tt1", "tt2"])
        history.stillBeingWatched("tt9")
        XCTAssertEqual(history.entries.count, 2)
    }

    func testNoWayToPlayIsToldFromPluginsThatCouldntBeAsked() {
        let problem = StreamsAnswer.Problem(addon: "One", message: "It didn't answer.")
        let found = StreamsAnswer.Source(addonId: "two", addon: "Two", streams: [way("720p")])
        let empty = StreamsAnswer.Source(addonId: "two", addon: "Two", streams: [])
        XCTAssertTrue(StreamsAnswer(sources: [], problems: [problem]).couldNotAll)
        XCTAssertTrue(StreamsAnswer(sources: [empty], problems: [problem]).couldNotAll)
        XCTAssertFalse(StreamsAnswer(sources: [found], problems: [problem]).couldNotAll)
        XCTAssertFalse(StreamsAnswer(sources: [], problems: []).couldNotAll)
        // With ways from the others, Try Again is still offered for it.
        XCTAssertTrue(StreamsAnswer(sources: [found], problems: [problem]).someUnasked)
        XCTAssertFalse(StreamsAnswer(sources: [found], problems: []).someUnasked)
    }

    func testAskedAgainAPluginThatStillCantBeAskedKeepsItsWaysInItsPlace() {
        func source(_ name: String, _ count: Int) -> StreamsAnswer.Source {
            .init(addonId: name.lowercased(), addon: name, streams: (0..<count).map { _ in way("720p") })
        }
        let down = StreamsAnswer.Problem(addon: "A", message: "It couldn't be reached.")
        let before = StreamsAnswer(sources: [source("A", 2), source("B", 1), source("C", 1)], problems: [])
        // A can't be asked now, C has none any more, D answers for the first time.
        let now = StreamsAnswer(sources: [source("B", 3), source("D", 1)], problems: [down])
            .keeping(before, order: ["a", "b", "c", "d"])
        XCTAssertEqual(now.sources.map(\.addon), ["A", "B", "D"])
        XCTAssertEqual(now.sources.map(\.streams.count), [2, 3, 1])
        XCTAssertEqual(now.problems, [down])
        // One in the middle goes back after the one that was before it.
        let middle = StreamsAnswer(
            sources: [source("A", 1), source("C", 1)], problems: [.init(addon: "B", message: "Down")]
        ).keeping(before, order: ["a", "b", "c", "d"])
        XCTAssertEqual(middle.sources.map(\.addon), ["A", "B", "C"])
        // One that answers now, higher in the owner's list than the one that can't, stays ahead of it.
        let turned = StreamsAnswer(sources: [source("X", 1), source("B", 1)], problems: [down])
            .keeping(before, order: ["x", "a", "b"])
        XCTAssertEqual(turned.sources.map(\.addon), ["X", "A", "B"])
    }

    func testComingBackOnlineIsSaidOnce() {
        var online = BackOnline()
        XCTAssertEqual([true, false, false, true, true, false, true].map { online.now($0) },
                       [false, false, false, true, false, false, true])
    }

    func testADevicesPictureIsItsKind() {
        func symbol(_ device: String) -> String { SharingStatus.Device(id: "1", device: device).symbol }
        XCTAssertEqual(symbol("Android TV"), "tv")
        XCTAssertEqual(symbol("Chromecast HD"), "tv")
        XCTAssertEqual(symbol("iPad"), "ipad")
        XCTAssertEqual(symbol("Android Tablet"), "ipad")
        XCTAssertEqual(symbol("iPhone"), "iphone")
    }
}

/// Subtitles made to fit, and a film's speed (2026-12-23).
final class SubtitleTests: XCTestCase {
    func testTheSizeAndTheBoxAreTheOwnersChoice() {
        // Nothing chosen: the player's own look, untouched.
        XCTAssertTrue(SubtitleLook.playerOptions(size: nil, box: false).isEmpty)
        XCTAssertTrue(SubtitleLook.playerOptions(size: "gone", box: false).isEmpty)
        let large = SubtitleLook.playerOptions(size: "large", box: false)
        XCTAssertEqual(large.map(\.0), ["sub-scale"])
        XCTAssertEqual(large.map(\.1), ["1.25"])
        let boxed = SubtitleLook.playerOptions(size: "standard", box: true)
        XCTAssertEqual(boxed.first?.0, "sub-border-style")
        XCTAssertEqual(boxed.first?.1, "opaque-box")
    }

    func testSubtitlesAreMovedHalfASecondAClick() {
        XCTAssertEqual(SubtitleTiming.moved(0, by: 1), 0.5)
        XCTAssertEqual(SubtitleTiming.moved(0.5, by: -2), -0.5)
        XCTAssertEqual(SubtitleTiming.moved(60, by: 1), 60)
        XCTAssertNil(SubtitleTiming.words(0))
        XCTAssertEqual(SubtitleTiming.words(0.5), "Half a second later")
        XCTAssertEqual(SubtitleTiming.words(-1), "1 second earlier")
        XCTAssertEqual(SubtitleTiming.words(1.5), "1.5 seconds later")
        XCTAssertEqual(SubtitleTiming.words(-2), "2 seconds earlier")
    }

    func testTheirPlaceIsKeptWithTheFilms() throws {
        var places = FilmPositions()
        places.watched("a", to: 600, of: 6000, subtitlesLater: 1.5)
        places.watched("b", to: 600, of: 6000)
        XCTAssertEqual(places.placed("a")?.subtitlesLater, 1.5)
        XCTAssertNil(places.placed("b")?.subtitlesLater)
        // Moved while the film stays where it is: its place keeps its own time, so it isn't newer
        // than one from another device.
        let before = try XCTUnwrap(places.placed("a"))
        places.subtitles(-0.5, for: "a")
        XCTAssertEqual(places.placed("a")?.subtitlesLater, -0.5)
        XCTAssertEqual(places.placed("a")?.at, before.at)
        XCTAssertEqual(places.placed("a")?.seconds, 600)
        places.subtitles(0, for: "a")
        XCTAssertNil(places.placed("a")?.subtitlesLater)
        places.subtitles(1, for: "never opened")
        XCTAssertNil(places.placed("never opened"))
        // One kept before this still reads.
        let old = #"{"a":{"seconds":600,"at":700000000}}"#
        let read = try JSONDecoder().decode([String: FilmPositions.Place].self, from: Data(old.utf8))
        XCTAssertEqual(read["a"]?.seconds, 600)
        XCTAssertNil(read["a"]?.subtitlesLater)
    }

    func testClearerVoicesIsOnlyForSurroundSound() {
        XCTAssertNil(ClearerVoices.filter(on: false, channels: 6))
        XCTAssertNil(ClearerVoices.filter(on: true, channels: 2))
        XCTAssertNil(ClearerVoices.filter(on: true, channels: 0))
        let mix = ClearerVoices.filter(on: true, channels: 6)
        XCTAssertEqual(mix, ClearerVoices.filter(on: true, channels: 8))
        // Each side's parts add up to one: it can't clip.
        for side in (mix ?? "").dropLast().split(separator: "|").dropFirst() {
            let parts = side.dropFirst(3).split(separator: "+").compactMap { Double($0.prefix { $0 != "*" }) }
            XCTAssertEqual(parts.count, 4)
            XCTAssertEqual(parts.reduce(0, +), 1, accuracy: 0.0001)
        }
    }

    func testASpeedIsSaidPlainly() {
        XCTAssertEqual(FilmSpeed.all.map(FilmSpeed.name), ["0.75×", "Normal", "1.25×", "1.5×", "1.75×", "2×"])
    }

    func testHomeOffersWhatsDownloadedWithoutPuttingItOnThePage() {
        let ids = HomeSection.all(movieGenres: [], seriesGenres: []).map(\.id)
        for id in ["movies.downloaded", "series.downloaded", "anime.downloaded"] {
            XCTAssertTrue(ids.contains(id))
            XCTAssertFalse(HomeSection.standard.contains(id))
        }
    }
}
