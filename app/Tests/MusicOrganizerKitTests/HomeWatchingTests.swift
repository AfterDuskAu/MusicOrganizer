import XCTest

@testable import MusicOrganizerKit

final class HomeWatchingTests: XCTestCase {
    private func film(_ id: String, seconds: Double = 0, length: Double = 0) -> WatchHistory.Entry {
        WatchHistory.Entry(id: id, kind: .movie, name: "A Film", seconds: seconds, length: length)
    }

    private var way: MediaStream {
        MediaStream(
            kind: "torrent", name: "1080p", title: nil, quality: "1080p", size: 900_000_000, url: nil,
            videoId: nil, infoHash: String(repeating: "ab", count: 20), fileIndex: 2,
            trackers: ["udp://tracker.example:6969"])
    }

    func testTheWayAFilmWasPlayedIsKeptWithIt() throws {
        var entry = film("tt1", seconds: 600, length: 6000)
        (entry.stream, entry.playName) = (way, "A Film (1921)")
        let name = "home-watching-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var history = WatchHistory()
        history.watched(entry)
        history.save(in: defaults)
        let back = try XCTUnwrap(WatchHistory.saved(in: defaults).entries.first)
        XCTAssertEqual(back.stream, way)
        XCTAssertEqual(back.playName, "A Film (1921)")
        XCTAssertEqual(back.stream?.fileIndex, 2)
    }

    func testAnEntryKeptBeforeTheWayWasRememberedStillReads() throws {
        let old = #"[{"id":"tt1","kind":"movie","name":"A Film","seconds":600,"length":6000,"at":700000000}]"#
        let entries = try JSONDecoder().decode([WatchHistory.Entry].self, from: Data(old.utf8))
        XCTAssertEqual(entries.first?.id, "tt1")
        XCTAssertNil(entries.first?.stream)
        XCTAssertNil(entries.first?.playName)
    }

    func testAVideoStartedAgainKeepsItsPlaceUnlessItWasWatched() {
        func video(_ seconds: Double) -> WatchHistory.Entry {
            WatchHistory.Entry(id: "v1", kind: .video, name: "A Podcast", seconds: seconds, length: 7200)
        }
        var history = WatchHistory()
        history.watched(video(0))
        history.place("v1", seconds: 3600, length: 7200)
        // Clicked again on its channel's page: it comes with its length, and no place.
        history.watched(video(0))
        XCTAssertEqual(history.entries.first?.seconds, 3600)
        // Watched past nine tenths, it starts afresh.
        history.place("v1", seconds: 7000, length: 7200)
        history.watched(video(0))
        XCTAssertEqual(history.entries.first?.seconds, 0)
    }

    /// Clicked, by Next, or after the one before (2026-12-29): its place is looked up whenever its turn comes.
    func testAVideoWhoseTurnComesGoesOnFromWhereItWasLeft() {
        var history = WatchHistory()
        history.watched(WatchHistory.Entry(id: "v1", kind: .video, name: "A Podcast", length: 7200))
        XCTAssertEqual(history.placeToGoOn("v1"), 0)
        history.place("v1", seconds: 3600, length: 7200)
        XCTAssertEqual(history.placeToGoOn("v1"), 3600)
        XCTAssertEqual(history.placeToGoOn("v2"), 0)
        history.place("v1", seconds: 7000, length: 7200)  // watched: from its beginning
        XCTAssertEqual(history.placeToGoOn("v1"), 0)
        // A film's place is the film player's own to give.
        history.watched(film("tt1", seconds: 1500, length: 6000))
        XCTAssertEqual(history.placeToGoOn("tt1"), 0)
    }

    func testBegunIsPastAQuarter() {
        var history = WatchHistory()
        history.watched(film("quarter", seconds: 1500, length: 6000))
        history.watched(film("more", seconds: 1501, length: 6000))
        history.watched(film("hardly", seconds: 120, length: 6000))
        history.watched(film("unknown-length", seconds: 500, length: 0))
        XCTAssertFalse(history.isBegun("quarter"))  // a quarter exactly isn't past it
        XCTAssertTrue(history.isBegun("more"))
        XCTAssertFalse(history.isBegun("hardly"))
        XCTAssertFalse(history.isBegun("unknown-length"))
        XCTAssertFalse(history.isBegun("never-played"))
    }

    func testHomeOffersTheNotWatchedRows() {
        let ids = HomeSection.all(movieGenres: [], seriesGenres: []).map(\.id)
        XCTAssertTrue(ids.contains("movies.unwatched"))
        XCTAssertTrue(ids.contains("series.unwatched"))
        XCTAssertTrue(ids.contains("channels.unwatched"))
        // Offered, not put on the page for anyone: Customise Home switches them on.
        XCTAssertFalse(HomeSection.standard.contains { $0.hasSuffix(".unwatched") })
    }

    // MARK: watched at all (the green check, and the Watched list)

    func testAFilmPlayedHoweverFarHasBeenWatched() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let film = try decoder.decode(
            MediaItem.self, from: Data(#"{"id":"tt1","type":"movie","name":"A Film","poster_shape":"poster","genres":[]}"#.utf8))
        let show = try decoder.decode(
            MediaItem.self, from: Data(#"{"id":"tt2","type":"series","name":"A Show","poster_shape":"poster","genres":[]}"#.utf8))
        var history = WatchHistory()
        history.watched(.watching(film))
        history.watched(.watching(show))
        history.watched(WatchHistory.Entry(id: "vid12345678", kind: .video, name: "A Video"))
        // The Watched lists: films in one, series in the other, the latest first.
        XCTAssertEqual(history.watched(.movie).map(\.id), ["tt1"])
        XCTAssertEqual(history.watched(.series).map(\.id), ["tt2"])
        history.forget("tt1")
        XCTAssertEqual(history.watched(.movie).map(\.id), [])
    }

    // MARK: the Watchlist

    func testAFilmIsPutOnTheWatchlistAndTakenOff() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func item(_ id: String, _ type: String) throws -> MediaItem {
            try decoder.decode(
                MediaItem.self,
                from: Data(#"{"id":"\#(id)","type":"\#(type)","name":"\#(id)","poster_shape":"poster","genres":[]}"#.utf8))
        }
        let (film, show, other) = (try item("tt1", "movie"), try item("tt2", "series"), try item("tt3", "movie"))
        var list = Watchlist()
        XCTAssertFalse(list.contains(film))
        list.toggle(film)
        list.toggle(show)
        list.toggle(other)
        XCTAssertTrue(list.contains(film) && list.contains(show))
        // The newest first, films and series apart.
        XCTAssertEqual(list.of(type: "movie").map(\.id), ["tt3", "tt1"])
        XCTAssertEqual(list.of(type: "series").map(\.id), ["tt2"])
        list.toggle(film)  // on it already: taken off
        XCTAssertEqual(list.items.map(\.id), ["tt3", "tt2"])
        // It's kept on this Mac, and travels with an export's records.
        let kept = try XCTUnwrap(UserDefaults(suiteName: "watchlist-test-\(UUID().uuidString)"))
        list.save(in: kept)
        XCTAssertEqual(Watchlist.saved(in: kept), list)
        XCTAssertTrue(SettingsCarrier.records.contains(Watchlist.key))
        // Under Home since 2026-11-11 (the owner's order), where the owner can move it from.
        XCTAssertTrue(SidebarRows.all.contains { $0.key == "watchlist" && $0.group == "Media Discovery" })
    }

    // MARK: Continue Watching Series (the owner, 2026-10-18: "It should always be the one that was last watched")

    private func show(_ id: String) -> MediaItem {
        MediaItem(id: id, type: "series", name: "Show \(id)", poster: nil, posterShape: "poster", year: nil, rating: nil, genres: [])
    }

    private func at(_ minutes: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + minutes * 60) }

    // MARK: what's remembered of an episode

    func testAnUntitledEpisodeIsRememberedByItsNumberAlone() throws {
        func video(_ json: String) throws -> MediaDetails.Video {
            try JSONDecoder().decode(MediaDetails.Video.self, from: Data(json.utf8))
        }
        let named = try video(#"{"id":"tt2:1:3","title":"The Third","season":1,"episode":3}"#)
        let untitled = try video(#"{"id":"tt2:1:3","title":"","season":1,"episode":3}"#)
        let unnumbered = try video(#"{"id":"tt2:extra","title":"A Special"}"#)
        XCTAssertEqual(WatchHistory.Entry.watching(show("tt2"), episode: named).detail, "S1 E3 · The Third")
        // Not "S1 E3 · ": an empty title is left out, as a missing number is.
        XCTAssertEqual(WatchHistory.Entry.watching(show("tt2"), episode: untitled).detail, "S1 E3")
        XCTAssertEqual(WatchHistory.Entry.watching(show("tt2"), episode: unnumbered).detail, "A Special")
        // With no episode (a film's way), there's nothing to say.
        XCTAssertNil(WatchHistory.Entry.watching(show("tt2")).detail)
    }

    /// A series at one of its episodes ("tt2:1:3"), `seconds` of `length` into it, watched at minute `minute`.
    private func episode(
        _ series: String, _ season: Int, _ number: Int, seconds: Double = 0, length: Double = 0, minute: Double
    ) -> WatchHistory.Entry {
        var entry = WatchHistory.Entry(
            id: series, kind: .series, name: "Show \(series)", detail: "S\(season) E\(number)", item: show(series),
            seconds: seconds, length: length, at: at(minute))
        entry.episodeId = "\(series):\(season):\(number)"
        return entry
    }

    /// A series' episodes, season 1, each out long ago.
    private func episodes(_ series: String, _ count: Int) throws -> [MediaDetails.Video] {
        let list = (1...count).map {
            #"{"id":"\#(series):1:\#($0)","title":"E\#($0)","season":1,"episode":\#($0),"released":"2020-01-0\#($0)T01:00:00.000Z"}"#
        }
        return try JSONDecoder().decode([MediaDetails.Video].self, from: Data(("[" + list.joined(separator: ",") + "]").utf8))
    }

    func testTheSeriesWatchedLastIsFirstInContinueWatching() throws {
        var history = WatchHistory()
        var finished = Finished()
        var progress = SeriesProgress()
        // An older series left part way through an episode, a day ago.
        history.watched(episode("tt1", 1, 2, seconds: 600, length: 3000, minute: -1440))
        // One the owner caught up with (its latest, episode 3, played to its end): nothing to carry on with.
        finished.mark("tt3:1:3", watched: true, now: at(-600))
        history.watched(episode("tt3", 1, 3, seconds: 2950, length: 3000, minute: -600))
        progress.learned("tt3", episodes: try episodes("tt3", 3), finished: finished)
        // One opened for a moment and left, nothing of it watched: not something being watched.
        history.watched(episode("tt4", 1, 1, seconds: 2, length: 3000, minute: -300))
        // The series being watched now: episodes 1 and 2 played to their end, one after the
        // other, the place noted as each played.
        for number in 1...2 {
            let minute = Double(number * 30)
            history.watched(episode("tt2", 1, number, minute: minute))
            history.place("tt2", seconds: 2950, length: 3000, now: at(minute + 29))
            XCTAssertTrue(finished.played("tt2:1:\(number)", to: 2950, of: 3000, now: at(minute + 29)))
        }
        progress.learned("tt2", episodes: try episodes("tt2", 8), finished: finished)
        // Between episodes, the one it's at played to its end: still the first. (Before
        // 2026-10-18 it wasn't in the row at all: only part way counted.)
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt2", "tt1"])
        XCTAssertEqual(history.unfinished(.series).map(\.id), ["tt1"])
        // Episode 3 started by itself, nothing known of it yet (no length): still the first.
        history.watched(episode("tt2", 1, 3, minute: 90))
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt2", "tt1"])

        // Reopened: the same order.
        let name = "continue-watching-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        history.save(in: defaults)
        history = WatchHistory.saved(in: defaults)
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt2", "tt1"])

        // The older one played again from the row (the app stamps it as watched now): first.
        var again = try XCTUnwrap(history.entries.first { $0.id == "tt1" })
        again.at = at(120)
        history.watched(again)
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt1", "tt2"])

        // A sync from a paired video app that had the other series where it was earlier
        // changes nothing; then one that watched it there later puts it first.
        var pad = WatchHistory()
        pad.watched(episode("tt2", 1, 2, seconds: 1500, length: 3000, minute: 60))
        var list = Watchlist()
        XCTAssertFalse(
            WatchSync.merge(
                WatchSync.state(watchlist: Watchlist(), finished: Finished(), history: pad), into: &list,
                finished: &finished, history: &history))
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt1", "tt2"])
        pad.watched(episode("tt2", 1, 3, seconds: 400, length: 3000, minute: 150))
        WatchSync.merge(
            WatchSync.state(watchlist: Watchlist(), finished: Finished(), history: pad), into: &list,
            finished: &finished, history: &history)
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt2", "tt1"])
        XCTAssertEqual(history.entries.first?.episodeId, "tt2:1:3")

        // Where one has got to makes it the one watched last, though it was further back.
        history.place("tt1", seconds: 700, length: 3000, now: at(160))
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt1", "tt2"])
        // And once its latest episode out is watched, a series has nothing to carry on with.
        history.watched(episode("tt2", 1, 8, minute: 170))
        history.place("tt2", seconds: 2990, length: 3000, now: at(199))
        XCTAssertTrue(finished.played("tt2:1:8", to: 2990, of: 3000, now: at(199)))
        progress.finished("tt2:1:8", of: "tt2")
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt1"])
    }

    func testAHistoryKeptOutOfOrderIsReadLatestFirst() {
        // Kept before 2026-10-18, a series played again from Continue Watching could be at
        // the front with the time it was watched before: read back, it's put in its place.
        let entries = [
            episode("tt1", 1, 1, minute: 10), episode("tt2", 1, 1, minute: 30), episode("tt3", 1, 1, minute: 30),
        ]
        XCTAssertEqual(WatchHistory(entries).entries.map(\.id), ["tt2", "tt3", "tt1"])  // a tie keeps its order
    }

    func testAKitsuSeriesIsBetweenEpisodesToo() {
        // Kitsu's ids have a colon of their own ("kitsu:7442", its episodes "kitsu:7442:2").
        var history = WatchHistory()
        var entry = WatchHistory.Entry(
            id: "kitsu:7442", kind: .series, name: "An Anime", item: show("kitsu:7442"), seconds: 1400,
            length: 1440, at: at(0))
        entry.episodeId = "kitsu:7442:2"
        history.watched(entry)
        var finished = Finished()
        XCTAssertTrue(history.continuing(finished: finished, progress: SeriesProgress()).isEmpty)
        finished.mark("kitsu:7442:2", watched: true, now: at(0))
        XCTAssertEqual(history.continuing(finished: finished, progress: SeriesProgress()).map(\.id), ["kitsu:7442"])
    }

    func testACardBetweenEpisodesPlaysTheNextTheWayTheLastWasPlayed() {
        var finished = Finished()
        // Played to its end here: between episodes.
        var ended = episode("tt2", 1, 2, seconds: 2950, length: 3000, minute: 0)
        XCTAssertTrue(ended.isBetweenEpisodes(finished: finished))
        // Part way: carried on with where it was left, not the next.
        XCTAssertFalse(episode("tt2", 1, 2, seconds: 600, length: 3000, minute: 0).isBetweenEpisodes(finished: finished))
        // The next started by itself, not begun yet: it's played, not the one after it.
        XCTAssertFalse(episode("tt2", 1, 3, minute: 0).isBetweenEpisodes(finished: finished))
        // Watched to its end elsewhere (a sync), and only begun here: between episodes.
        let synced = episode("tt2", 1, 4, seconds: 5, length: 3000, minute: 0)
        XCTAssertFalse(synced.isBetweenEpisodes(finished: finished))
        finished.mark("tt2:1:4", watched: true)
        XCTAssertTrue(synced.isBetweenEpisodes(finished: finished))
        // A film is never between episodes.
        XCTAssertFalse(film("tt1", seconds: 5900, length: 6000).isBetweenEpisodes(finished: finished))

        // The way the last was played, for the next to be played the same way (`NextEpisode`).
        XCTAssertNil(ended.played)  // not remembered: its page is opened instead
        (ended.stream, ended.source) = (way, "torrentio.example")
        XCTAssertEqual(ended.played, NextEpisode.Played(addonId: "torrentio.example", quality: "1080p"))
        var movie = film("tt1")
        (movie.stream, movie.source) = (way, "torrentio.example")
        XCTAssertNil(movie.played)
    }

    func testASeriesWithNewEpisodesIsInNewEpisodesNotContinueWatching() throws {
        var history = WatchHistory()
        var finished = Finished()
        var progress = SeriesProgress()
        let outBy = { (count: Int) -> [MediaDetails.Video] in
            let list = (1...count).map {
                #"{"id":"tt5:1:\#($0)","title":"E\#($0)","season":1,"episode":\#($0),"released":"2026-10-0\#($0)T01:00:00.000Z"}"#
            }
            return (try? JSONDecoder().decode([MediaDetails.Video].self, from: Data(("[" + list.joined(separator: ",") + "]").utf8))) ?? []
        }
        // Part way through episode 2 of a series with two out: Continue Watching.
        finished.mark("tt5:1:1", watched: true, now: at(0))
        history.watched(episode("tt5", 1, 2, seconds: 600, length: 3000, minute: 10))
        progress.learned("tt5", episodes: outBy(2), finished: finished, now: at(20))
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt5"])
        // A third comes out, after the owner last watched (minute 10). Off the Watchlist nothing
        // is new (2026-12-20), so it stays in Continue Watching.
        let three = outBy(2) + [try video("tt5", 1, 3, released: at(25))]
        progress.learned("tt5", episodes: three, finished: finished, now: at(30))
        XCTAssertEqual(progress.newEpisodes("tt5", finished: finished), [])
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt5"])
        // On the Watchlist: every episode after the last one watched is new, and it's in New
        // Episodes instead.
        progress.learned("tt5", episodes: three, finished: finished, now: at(30), listed: true, since: at(5))
        XCTAssertEqual(progress.newEpisodes("tt5", finished: finished), ["tt5:1:2", "tt5:1:3"])
        XCTAssertTrue(history.continuing(finished: finished, progress: progress).isEmpty)
        XCTAssertEqual(progress.withFreshEpisodes(finished: finished), ["tt5"])
        // The newest watched: back where it was, part way through episode 2.
        finished.mark("tt5:1:3", watched: true, now: at(40))
        progress.learned("tt5", episodes: three, finished: finished, now: at(40), listed: true, since: at(5))
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt5"])
    }

    /// One episode, out at `released`.
    private func video(_ series: String, _ season: Int, _ number: Int, released: Date) throws -> MediaDetails.Video {
        let day = ISO8601DateFormatter().string(from: released)
        let json = #"{"id":"\#(series):\#(season):\#(number)","title":"E\#(number)","season":\#(season),"episode":\#(number),"released":"\#(day)"}"#
        return try JSONDecoder().decode(MediaDetails.Video.self, from: Data(json.utf8))
    }

    /// 2026-11-11 (the owner, on a video app; the Mac has the same rule): "Watched a show ...
    /// continue watching didnt show that show first". The show was on the Watchlist, so every
    /// episode after the last one watched counted as new (2026-11-10), and a series with new
    /// episodes was left out of Continue Watching: the one being watched through left the row.
    func testASeriesOnTheWatchlistBeingWatchedThroughIsFirstInContinueWatching() throws {
        var history = WatchHistory()
        var finished = Finished()
        var progress = SeriesProgress()
        // Another series, left part way an hour before.
        history.watched(episode("tt1", 1, 2, seconds: 600, length: 3000, minute: -60))
        progress.learned("tt1", episodes: try episodes("tt1", 8), finished: finished, now: at(-60))
        // The one on the Watchlist: three episodes out long ago, the first watched, the second
        // part way, watched just now.
        finished.mark("tt9:1:1", watched: true, now: at(0))
        history.watched(episode("tt9", 1, 2, seconds: 700, length: 2335, minute: 10))
        progress.learned("tt9", episodes: try episodes("tt9", 3), finished: finished, now: at(5), listed: true)
        XCTAssertEqual(progress.newEpisodes("tt9", finished: finished), ["tt9:1:2", "tt9:1:3"])
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt9", "tt1"])
        // Between episodes, the second played to its end: still first.
        finished.mark("tt9:1:2", watched: true, now: at(40))
        history.place("tt9", seconds: 2300, length: 2335, now: at(40))
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt9", "tt1"])
    }

    /// 2026-11-11, the owner, for every app: "when i hold down on a series, it has add to
    /// watchlist, add to favourites, Add a new option as mark as watched, this would include every
    /// episode in it". On the Mac, a series' card's right-click menu.
    func testMarkingAWholeSeriesWatched() throws {
        var history = WatchHistory()
        var finished = Finished()
        var progress = SeriesProgress()
        // On the Watchlist, three episodes and a special out, one coming; the first watched, the
        // second left part way.
        let episodes = try self.episodes("tt9", 3) + [
            try video("tt9", 0, 1, released: at(-500)), try video("tt9", 1, 4, released: at(10_000)),
        ]
        finished.mark("tt9:1:1", watched: true, now: at(0))
        history.watched(episode("tt9", 1, 2, seconds: 700, length: 2335, minute: 10))
        progress.learned("tt9", episodes: episodes, finished: finished, now: at(20), listed: true)
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt9"])
        XCTAssertFalse(progress.isWatched("tt9", finished: finished))
        // Mark as Watched: every episode out, not the special, not the one still to come.
        let every = SeriesProgress.everyOut(in: episodes, now: at(30))
        XCTAssertEqual(every, ["tt9:1:1", "tt9:1:2", "tt9:1:3"])
        XCTAssertEqual(SeriesProgress.markSaid("Show", episodes: 3, watched: true).title, "Marked as Watched")
        // None out yet: nothing is marked, and it doesn't say every one was.
        XCTAssertEqual(SeriesProgress.markSaid("Show", episodes: 0, watched: true).title, "Nothing Was Marked")
        progress.marked(every, watched: true, of: "tt9", in: &finished, now: at(30))
        progress.learned("tt9", episodes: episodes, finished: finished, now: at(30), listed: true)
        // Watched, nothing new, nothing to carry on with (episode 2 was left part way before it
        // was marked).
        XCTAssertTrue(progress.isWatched("tt9", finished: finished))
        XCTAssertTrue(progress.newEpisodes("tt9", finished: finished).isEmpty)
        XCTAssertTrue(history.continuing(finished: finished, progress: progress).isEmpty)
        // A paired device is given it with the rest of what's watched.
        let given = WatchSync.state(watchlist: Watchlist(), finished: finished, history: history)
        XCTAssertEqual(Set(given.watched.map(\.id)), Set(every))
        // Played again part way afterwards: carried on with again.
        history.place("tt9", seconds: 900, length: 2335, now: at(40))
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt9"])
        // Mark as Not Watched: every one of them, and a device that still has them watched
        // doesn't mark them again.
        progress.marked(every, watched: false, of: "tt9", in: &finished, now: at(50))
        XCTAssertTrue(every.allSatisfy { !finished.contains($0) && finished.unmarkedAt[$0] == at(50) })
        var list = Watchlist()
        WatchSync.merge(given, into: &list, finished: &finished, history: &history)
        XCTAssertTrue(every.allSatisfy { !finished.contains($0) })
        XCTAssertFalse(progress.isWatched("tt9", finished: finished))
    }

    /// 2026-11-11 (the owner, on a video app: a series rewatched "not showing up as 1st option on
    /// continue watching"; the Mac has the same rule): every episode of it marked watched, the
    /// finale too, then played again from season 7. A series watched to its latest episode was
    /// left out of Continue Watching between episodes, so a rewatch never showed there.
    func testASeriesBeingRewatchedIsFirstInContinueWatching() throws {
        var history = WatchHistory()
        var finished = Finished()
        var progress = SeriesProgress()
        // Two seasons of three; every episode marked watched at minute 0.
        let videos = try episodes("tt8", 3) + (1...3).map { try video("tt8", 2, $0, released: at(-1000)) }
        for one in videos { finished.mark(one.id, watched: true, now: at(0)) }
        progress.learned("tt8", episodes: videos, finished: finished, now: at(1))
        // Another series watched an hour later, left part way.
        history.watched(episode("tt1", 1, 2, seconds: 600, length: 3000, minute: 60))
        progress.learned("tt1", episodes: try episodes("tt1", 8), finished: finished, now: at(60))
        // Played again: season 1 episode 2 to its end, at minute 100 (as a paired device sends it).
        history.watched(episode("tt8", 1, 2, seconds: 1258, length: 1318, minute: 100))
        let entry = try XCTUnwrap(history.entries.first { $0.id == "tt8" })
        XCTAssertTrue(progress.isRewatching(entry, finished: finished))
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt8", "tt1"])
        XCTAssertEqual(
            NextEpisode.toCarryOn(entry, in: videos, progress: progress, finished: finished)?.id, "tt8:1:3")
        // Its season's last: the next season's first.
        history.watched(episode("tt8", 1, 3, seconds: 1300, length: 1318, minute: 120))
        let third = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(NextEpisode.toCarryOn(third, in: videos, progress: progress, finished: finished)?.id, "tt8:2:1")
        XCTAssertEqual(NextEpisode.seasonReached(third, in: videos, progress: progress, finished: finished), 2)
        // Nothing new, still watched; rewatched to the finale: out of the row.
        XCTAssertTrue(progress.newEpisodes("tt8", finished: finished).isEmpty)
        XCTAssertTrue(progress.isWatched("tt8", finished: finished))
        history.watched(episode("tt8", 2, 3, seconds: 1300, length: 1318, minute: 160))
        XCTAssertEqual(history.continuing(finished: finished, progress: progress).map(\.id), ["tt1"])
        // One last played before Mark as Watched stays out.
        var marked = Finished()
        var other = SeriesProgress()
        var before = WatchHistory()
        before.watched(episode("tt8", 1, 2, seconds: 1300, length: 1318, minute: 10))
        other.marked(videos.map(\.id), watched: true, of: "tt8", in: &marked, now: at(20))
        other.learned("tt8", episodes: videos, finished: marked, now: at(20))
        XCTAssertTrue(before.continuing(finished: marked, progress: other).isEmpty)
    }

    /// A film marked watched after it was left part way isn't carried on with (2026-11-11).
    func testAFilmMarkedWatchedLeavesContinueWatching() {
        var history = WatchHistory()
        var finished = Finished()
        var film = self.film("tt7", seconds: 1800, length: 6000)
        film.at = at(0)
        history.watched(film)
        XCTAssertTrue(history.entries[0].isPartWay(finished: finished))
        finished.mark("tt7", watched: true, now: at(10))
        XCTAssertFalse(history.entries[0].isPartWay(finished: finished))
        // Watched again part way: carried on with.
        history.place("tt7", seconds: 600, length: 6000, now: at(20))
        XCTAssertTrue(history.entries[0].isPartWay(finished: finished))
    }

    /// The page opens at the season with the episode to carry on with (2026-11-11).
    func testASeriesPageOpensAtTheSeasonReached() throws {
        let videos = try episodes("tt9", 3) + [try video("tt9", 2, 1, released: at(-100))]
        var finished = Finished()
        // Never played: its first season, as before.
        XCTAssertNil(NextEpisode.seasonReached(from: nil, in: videos, fresh: [], finished: finished))
        // Part way through episode 2: season 1.
        finished.mark("tt9:1:1", watched: true)
        XCTAssertEqual(NextEpisode.seasonReached(from: "tt9:1:2", in: videos, fresh: [], finished: finished), 1)
        // The season's last one watched: the next season.
        finished.mark("tt9:1:2", watched: true)
        finished.mark("tt9:1:3", watched: true)
        XCTAssertEqual(NextEpisode.seasonReached(from: "tt9:1:3", in: videos, fresh: [], finished: finished), 2)
        // Caught up: the season it was at.
        finished.mark("tt9:2:1", watched: true)
        XCTAssertEqual(NextEpisode.seasonReached(from: "tt9:2:1", in: videos, fresh: [], finished: finished), 2)
    }

    func testNewEpisodesIsPutOnHomeOnceBeforeTheFilmsContinueWatching() {
        XCTAssertTrue(HomeSection.all(movieGenres: [], seriesGenres: []).contains { $0.id == HomeSection.newEpisodes })
        XCTAssertEqual(HomeSection(id: HomeSection.newEpisodes, group: .series, title: "New Episodes").kind, "newEpisodes")
        var layout = HomeLayout(["songs.favourites", "channels.continue", "series.continue", "movies.continue"])
        layout.addNewEpisodes()
        XCTAssertEqual(layout.shown, ["songs.favourites", "channels.continue", HomeSection.newEpisodes, "series.continue", "movies.continue"])
        layout.addNewEpisodes()  // once
        XCTAssertEqual(layout.shown.filter { $0 == HomeSection.newEpisodes }.count, 1)
        var none = HomeLayout(["songs.favourites"])
        none.addNewEpisodes()
        XCTAssertEqual(none.shown, ["songs.favourites", HomeSection.newEpisodes])
        let standard = HomeSection.standard
        XCTAssertLessThan(standard.firstIndex(of: HomeSection.newEpisodes)!, standard.firstIndex(of: "movies.continue")!)
    }
}
