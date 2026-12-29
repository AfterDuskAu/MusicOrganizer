import XCTest

@testable import MusicOrganizerKit

/// What's been watched to its end, where a series stands, Home's recommendations and the
/// calendar's month (the owner, 2026-10-15).
final class WatchedTests: XCTestCase {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private func item(_ id: String, _ type: String = "series", _ genres: [String] = []) throws -> MediaItem {
        let list = genres.map { "\"\($0)\"" }.joined(separator: ",")
        return try decoder.decode(
            MediaItem.self,
            from: Data(#"{"id":"\#(id)","type":"\#(type)","name":"N \#(id)","poster_shape":"poster","genres":[\#(list)]}"#.utf8))
    }

    /// Episodes "s:<season>:<episode>", each out on its day ("" for none).
    private func episodes(_ numbers: [(Int, Int, String)]) throws -> [MediaDetails.Video] {
        let list = numbers.map { season, episode, day in
            let released = day.isEmpty ? "" : #","released":"\#(day)T01:00:00.000Z""#
            return #"{"id":"s:\#(season):\#(episode)","title":"E\#(episode)","season":\#(season),"episode":\#(episode)\#(released)}"#
        }
        return try decoder.decode([MediaDetails.Video].self, from: Data(("[" + list.joined(separator: ",") + "]").utf8))
    }

    private func day(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text + "T12:00:00Z")!
    }

    // MARK: watched to its end

    func testAFilmIsWatchedAtNineTenthsAndStaysWatched() {
        var done = Finished()
        XCTAssertFalse(done.played("tt1", to: 5300, of: 6000))  // 88%: not yet
        XCTAssertFalse(done.contains("tt1"))
        XCTAssertTrue(done.played("tt1", to: 5400, of: 6000))  // 90%: the rest is credits
        XCTAssertTrue(done.contains("tt1"))
        XCTAssertFalse(done.played("tt1", to: 5900, of: 6000))  // finished once, not again
        // Watched again from the start, it stays watched; the owner takes it off.
        XCTAssertFalse(done.played("tt1", to: 30, of: 6000))
        XCTAssertTrue(done.contains("tt1"))
        done.mark("tt1", watched: false)
        XCTAssertFalse(done.contains("tt1"))
        XCTAssertFalse(done.played("x", to: 100, of: 0))  // no known length
        // An episode by hand, and back.
        done.mark("tt2:1:1", watched: true)
        XCTAssertTrue(done.contains("tt2:1:1"))
    }

    /// 2026-12-29: watched on day 1 and again on day 3, with a Not Watched given on another device on day 2 that
    /// comes here on day 4: the newest word was "watched", and it was unmarked everywhere.
    func testWatchedAgainIsTheNewerWord() {
        var done = Finished()
        XCTAssertTrue(done.played("tt1", to: 5900, of: 6000, now: day("2026-10-01")))
        let opened = day("2026-10-03")
        // Part way through the second showing it's as it was; past nine tenths it was watched then, once.
        XCTAssertFalse(done.playedAgain("tt1", to: 3000, of: 6000, opened: opened, now: opened + 3000))
        XCTAssertTrue(done.playedAgain("tt1", to: 5500, of: 6000, opened: opened, now: opened + 5500))
        XCTAssertFalse(done.playedAgain("tt1", to: 5600, of: 6000, opened: opened, now: opened + 5600))
        XCTAssertEqual(done.day(of: "tt1"), opened + 5500)
        XCTAssertFalse(done.take(unmarked: "tt1", at: day("2026-10-02")))
        XCTAssertTrue(done.contains("tt1"))
        // One given after it still takes it off.
        XCTAssertTrue(done.take(unmarked: "tt1", at: day("2026-10-04")))
        // Never watched, or first watched in this very showing: nothing to put later.
        XCTAssertFalse(done.playedAgain("tt2", to: 5900, of: 6000, opened: opened))
        XCTAssertTrue(done.played("tt3", to: 5500, of: 6000, now: opened + 5500))
        XCTAssertFalse(done.playedAgain("tt3", to: 5900, of: 6000, opened: opened, now: opened + 5900))
    }

    func testWhatWasWatchedBeforeIsTakenIn() {
        var history = WatchHistory()
        history.watched(.init(id: "m1", kind: .movie, name: "Done", seconds: 5500, length: 6000))
        history.watched(.init(id: "m2", kind: .movie, name: "Begun", seconds: 600, length: 6000))
        var show = WatchHistory.Entry(id: "s1", kind: .series, name: "Show", seconds: 2500, length: 2600)
        show.episodeId = "s1:1:4"
        history.watched(show)
        history.watched(.init(id: "v1", kind: .video, name: "Video", seconds: 99, length: 100))
        let done = Finished.seeded(from: history)
        XCTAssertEqual(done.days.keys.sorted(), ["m1", "s1:1:4"])
    }

    func testFinishedIsKeptOnThisMac() throws {
        let name = "finished-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertNil(Finished.saved(in: defaults))  // never kept: seeded from the history
        var done = Finished()
        done.mark("tt1", watched: true, now: Date(timeIntervalSince1970: 1_000_000))
        done.save(in: defaults)
        XCTAssertEqual(Finished.saved(in: defaults), done)
        XCTAssertTrue(SettingsCarrier.records.contains(Finished.key))
        XCTAssertTrue(SettingsCarrier.records.contains(SeriesProgress.key))
    }

    // MARK: where a series stands

    func testASeriesLatestEpisodeIsTheLastOneOut() throws {
        let all = try episodes([
            (1, 1, "2026-01-01"), (1, 2, "2026-01-08"), (2, 1, "2026-10-10"), (2, 2, "2026-10-17"),
            (0, 1, "2026-10-12"),  // a special: never the latest
        ])
        XCTAssertEqual(SeriesProgress.latest(in: all, now: day("2026-10-15"))?.id, "s:2:1")
        XCTAssertEqual(SeriesProgress.latest(in: all, now: day("2026-10-18"))?.id, "s:2:2")
        XCTAssertEqual(SeriesProgress.latest(in: all, now: day("2025-12-01"))?.id, nil)  // none out
        // With no times at all, every episode counts as out; with some, only those.
        let undated = try episodes([(1, 1, ""), (1, 2, "")])
        XCTAssertEqual(SeriesProgress.latest(in: undated, now: day("2026-10-15"))?.id, "s:1:2")
        let mixed = try episodes([(1, 1, "2026-01-01"), (1, 2, "")])
        XCTAssertEqual(SeriesProgress.latest(in: mixed, now: day("2026-10-15"))?.id, "s:1:1")
    }

    func testASeriesIsWatchedOnlyWhenItsLatestEpisodeIs() throws {
        let all = try episodes([(1, 1, "2026-10-01"), (1, 2, "2026-10-08"), (1, 3, "2026-10-22")])
        var done = Finished()
        var progress = SeriesProgress()
        XCTAssertFalse(progress.isWatched("s", finished: done))  // never read
        progress.learned("s", episodes: all, finished: done, now: day("2026-10-15"))
        XCTAssertEqual(progress.latest(of: "s"), "s:1:2")
        done.mark("s:1:1", watched: true)
        XCTAssertFalse(progress.isWatched("s", finished: done))  // not the latest yet
        done.mark("s:1:2", watched: true)
        progress.finished("s:1:2", of: "s")
        XCTAssertTrue(progress.isWatched("s", finished: done))
        XCTAssertFalse(progress.hasNewEpisode("s", finished: done))
        // A week on, episode 3 is out: back to be watched, as a new episode.
        progress.learned("s", episodes: all, finished: done, now: day("2026-10-23"))
        XCTAssertFalse(progress.isWatched("s", finished: done))
        XCTAssertTrue(progress.hasNewEpisode("s", finished: done))
        XCTAssertEqual(progress.withNewEpisodes(finished: done), ["s"])
        done.mark("s:1:3", watched: true)
        progress.finished("s:1:3", of: "s")
        XCTAssertTrue(progress.isWatched("s", finished: done))
        XCTAssertFalse(progress.hasNewEpisode("s", finished: done))
    }

    func testANewEpisodeIsOnlyNewToSomeoneWhoHadCaughtUp() throws {
        let all = try episodes([(1, 1, "2026-10-01"), (1, 2, "2026-10-08")])
        var done = Finished()
        done.mark("s:1:1", watched: true)
        var progress = SeriesProgress()
        progress.learned("s", episodes: all, finished: done, now: day("2026-10-15"))
        // Part way through a series isn't a new episode.
        XCTAssertFalse(progress.hasNewEpisode("s", finished: done))
        // Read when the latest was already watched: caught up from then.
        done.mark("s:1:2", watched: true)
        progress.learned("s", episodes: all, finished: done, now: day("2026-10-16"))
        XCTAssertTrue(progress.isWatched("s", finished: done))
        // Read again in a day: due only after the time given.
        XCTAssertFalse(progress.isDue("s", every: 86_400 * 2, now: day("2026-10-17")))
        XCTAssertTrue(progress.isDue("s", every: 3600, now: day("2026-10-17")))
        // This Mac's clock was ahead when it was read, and has been put right.
        XCTAssertTrue(progress.isDue("s", every: 86_400 * 2, now: day("2026-10-01")))
        XCTAssertTrue(progress.isDue("other", every: 3600))
    }

    // MARK: recommended

    func testRecommendationsFollowTheOwnersGenres() throws {
        let taste = [
            try item("a", "series", ["Crime", "Drama"]), try item("b", "series", ["Crime", "Thriller"]),
            try item("c", "series", ["Comedy"]),
        ]
        XCTAssertEqual(Recommending.genres(of: taste), ["Crime", "Comedy", "Drama"])
        XCTAssertEqual(Recommending.genres(of: taste, most: 1), ["Crime"])
        XCTAssertEqual(Recommending.genres(of: []), [])
        let crime = [try item("x1", "series", ["Crime"]), try item("a", "series", ["Crime"]),
                     try item("x2", "series", ["Crime", "Drama"])]
        let comedy = [try item("y1", "series", ["Comedy"]), try item("x1", "series", ["Crime"])]
        let ranked = Recommending.rank([crime, comedy], taste: taste, seen: ["a"])
        // "a" has been seen; x1 comes once; x2 has two of the taste's genres, so leads;
        // x1 (Crime, met twice) before y1 (Comedy, once).
        XCTAssertEqual(ranked.map(\.id), ["x2", "x1", "y1"])
    }

    // MARK: the calendar

    func testTheMonthThatWasTodaysGoesWithTheDay() {
        let sydney = TimeZone(identifier: "Australia/Sydney")!
        func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
        let newYearsEve = at("2026-12-31T12:00:00Z")  // 11 pm in Sydney
        let newYear = at("2026-12-31T14:00:00Z")  // 1 am on 1 January there
        let december = MonthGrid(year: 2026, month: 12)
        XCTAssertEqual(december.carriedOn(from: newYearsEve, to: newYear, in: sydney), MonthGrid(year: 2027, month: 1))
        // A month the owner went to stays where it is.
        XCTAssertEqual(MonthGrid(year: 2026, month: 10).carriedOn(from: newYearsEve, to: newYear, in: sydney), MonthGrid(year: 2026, month: 10))
        // Within a month, nothing moves.
        XCTAssertEqual(december.carriedOn(from: at("2026-12-10T00:00:00Z"), to: at("2026-12-11T00:00:00Z"), in: sydney), december)
    }

    func testASeriesThatEndedIsReadAboutOnceAWeek() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func episodes(_ days: [String]) throws -> [MediaDetails.Video] {
            let list = days.enumerated().map { #"{"id":"s:1:\#($0.offset + 1)","title":"","season":1,"episode":\#($0.offset + 1),"released":"\#($0.element)"}"# }
            return try JSONDecoder().decode([MediaDetails.Video].self, from: Data("[\(list.joined(separator: ","))]".utf8))
        }
        var progress = SeriesProgress()
        progress.learned("ended", episodes: try episodes(["2009-01-01T00:00:00.000Z", "2009-02-01T00:00:00.000Z"]), finished: Finished(), now: now)
        progress.learned("going", episodes: try episodes(["2026-12-01", "2027-02-01"]), finished: Finished(), now: now)
        // Ended long ago, but with one listed ahead: going on.
        progress.learned("back", episodes: try episodes(["2009-01-01", "2030-01-01"]), finished: Finished(), now: now)
        progress.learned("undated", episodes: try episodes(["", ""]), finished: Finished(), now: now)
        let later = now.addingTimeInterval(7 * 3600)
        XCTAssertFalse(progress.isDue("ended", every: 6 * 3600, now: later))
        for id in ["going", "back", "undated"] { XCTAssertTrue(progress.isDue(id, every: 6 * 3600, now: later), id) }
        XCTAssertTrue(progress.isDue("ended", every: 6 * 3600, now: now.addingTimeInterval(7 * 86_400 + 1)))
        // Spread over half a week by the id, and the same each time.
        XCTAssertEqual(SeriesProgress.spread("tt0944947"), SeriesProgress.spread("tt0944947"))
        XCTAssertLessThan(SeriesProgress.spread("tt0944947"), 3.5 * 86_400)
        XCTAssertGreaterThan(Set(["tt1", "tt2", "tt3", "tt4", "tt5"].map(SeriesProgress.spread)).count, 1)
    }

    func testAMonthIsLaidOutMondayFirst() {
        // October 2026 begins on a Thursday and has 31 days: five weeks, as drawn.
        let october = MonthGrid(year: 2026, month: 10)
        XCTAssertEqual(october.weeks.count, 5)
        XCTAssertEqual(october.weeks[0], [nil, nil, nil, 1, 2, 3, 4])
        XCTAssertEqual(october.weeks[4], [26, 27, 28, 29, 30, 31, nil])
        XCTAssertEqual(october.day(5), "2026-10-05")
        XCTAssertEqual(october.name, "October")
        XCTAssertEqual(october.moved(by: -1).shortName, "Sep")
        XCTAssertEqual(october.moved(by: 1).shortName, "Nov")
        XCTAssertEqual(october.moved(by: 3), MonthGrid(year: 2027, month: 1))
        XCTAssertEqual(MonthGrid(year: 2026, month: 1).moved(by: -1), MonthGrid(year: 2025, month: 12))
        XCTAssertEqual(MonthGrid.weekdays.first, "Monday")
        XCTAssertEqual(MonthGrid.weekdays.last, "Sunday")
        // A month that starts on a Monday has nothing before it; February 2027 is four weeks.
        XCTAssertEqual(MonthGrid(year: 2027, month: 2).weeks.count, 4)
        XCTAssertEqual(MonthGrid(year: 2027, month: 2).weeks[0].first, 1)
    }

    func testEpisodesAndUploadsGoOnTheirDays() throws {
        let show = try item("tt9", "series")
        let all = try episodes([(1, 1, "2026-10-01"), (1, 2, ""), (1, 3, "2026-10-15")])
        let utc = TimeZone(identifier: "UTC")!
        let entries = CalendarEntry.episodes(of: show, all, in: utc)
        XCTAssertEqual(entries.map(\.day), ["2026-10-01", "2026-10-15"])  // no time, no day
        XCTAssertEqual(entries.first?.detail, "S1 E1 · E1")
        XCTAssertEqual(entries.first?.episodeId, "s:1:1")
        // Out at one in the morning in UTC is the same morning further east, and the
        // evening before further west: each Mac's own day.
        let sydney = TimeZone(identifier: "Australia/Sydney")!
        let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
        XCTAssertEqual(CalendarEntry.episodes(of: show, all, in: sydney).first?.day, "2026-10-01")
        XCTAssertEqual(CalendarEntry.episodes(of: show, all, in: losAngeles).first?.day, "2026-09-30")
        let video = try decoder.decode(
            VideoHit.self,
            from: Data(#"{"video_id":"v1","title":"A Video","channel":"A Channel","published":"2026-10-15"}"#.utf8))
        let days = CalendarEntry.byDay(entries + CalendarEntry.uploads([video]))
        XCTAssertEqual(days["2026-10-15"]?.map(\.title), ["N tt9", "A Video"])  // episodes first
        XCTAssertEqual(days["2026-10-15"]?.last?.detail, "A Channel")
    }

    // MARK: Home

    func testTheRecommendedRowsArePutOnHomeOnce() {
        var layout = HomeLayout(["songs.favourites", "series.continue", "series.popular", "movies.popular"])
        layout.addRecommended()
        XCTAssertEqual(
            layout.shown,
            ["songs.favourites", "series.continue", "series.popular", "series.recommended", "anime.recommended",
             "movies.popular"])
        layout.addRecommended()  // there already: nothing more
        XCTAssertEqual(layout.shown.count, 6)
        var bare = HomeLayout(["songs.favourites"])
        bare.addRecommended()
        XCTAssertEqual(bare.shown, ["songs.favourites", "series.recommended", "anime.recommended"])
        let all = HomeSection.all(movieGenres: [], seriesGenres: [])
        XCTAssertEqual(all.first { $0.id == "anime.recommended" }?.title, "Recommended Anime")
        XCTAssertEqual(all.first { $0.id == "anime.recommended" }?.group.mediaType, "anime")
        XCTAssertNil(HomeSection(customID: "anime.custom.A|and|B"))  // not made from a Finder
    }

    func testAFilmPastNineTenthsIsntCarriedOnWith() {
        var history = WatchHistory()
        history.watched(.init(id: "m1", kind: .movie, name: "Film"))
        history.place("m1", seconds: 5300, length: 6000)
        XCTAssertEqual(history.unfinished(.movie).map(\.id), ["m1"])
        history.place("m1", seconds: 5450, length: 6000)  // into the credits
        XCTAssertTrue(history.unfinished(.movie).isEmpty)
        var places = FilmPositions()
        places.watched("m1", to: 5450, of: 6000)
        XCTAssertNil(places.place(of: "m1"))  // opened again, it starts again
    }

    // MARK: new episodes, "+1, +2" (2026-10-18, as the video app on a tablet counts them; only on
    // the Watchlist since 2026-12-20)

    func testNewEpisodesAreCountedFromWhenTheOwnerLastHadNoneNew() throws {
        let all = try episodes([
            (1, 1, "2026-10-01"), (1, 2, "2026-10-08"), (1, 3, "2026-10-15"), (1, 4, "2026-10-22"), (0, 1, "2026-10-20"),
        ])
        var done = Finished()
        var progress = SeriesProgress()
        done.mark("s:1:1", watched: true)
        done.mark("s:1:2", watched: true)
        progress.learned("s", episodes: all, finished: done, now: day("2026-10-09"), listed: true)
        XCTAssertEqual(progress.newEpisodes("s", finished: done), [])
        // Two come out (and a special, which isn't counted): +2, the newest's day kept.
        progress.learned("s", episodes: all, finished: done, now: day("2026-10-23"), listed: true)
        XCTAssertEqual(progress.newEpisodes("s", finished: done), ["s:1:3", "s:1:4"])
        XCTAssertEqual(progress.series["s"]?.freshAt, ISO8601DateFormatter().date(from: "2026-10-22T01:00:00Z"))
        done.mark("s:1:3", watched: true)
        XCTAssertEqual(progress.newEpisodes("s", finished: done), ["s:1:4"])
        done.mark("s:1:4", watched: true)
        XCTAssertEqual(progress.newEpisodes("s", finished: done), [])
        XCTAssertTrue(progress.isWatched("s", finished: done))
        // Marked not watched again, an episode that came out new is new again.
        done.mark("s:1:4", watched: false)
        XCTAssertEqual(progress.newEpisodes("s", finished: done), ["s:1:4"])
        done.mark("s:1:4", watched: true)
        // Read with none of them left to watch: from then, all of them have been seen.
        progress.learned("s", episodes: all, finished: done, now: day("2026-10-24"), listed: true)
        done.mark("s:1:4", watched: false)
        XCTAssertEqual(progress.newEpisodes("s", finished: done), [])
    }

    func testPartWayThroughOnTheWatchlistEveryEpisodeAfterTheLastWatchedIsNew() throws {
        let all = try episodes([(1, 1, "2026-10-01"), (1, 2, "2026-10-08"), (1, 3, "2026-10-15")])
        var done = Finished()
        done.mark("s:1:1", watched: true)
        var progress = SeriesProgress()
        // Off the Watchlist: none (2026-12-20; until then what came out since was).
        progress.learned("s", episodes: all, finished: done, now: day("2026-10-16"))
        XCTAssertEqual(progress.newEpisodes("s", finished: done), [])
        // On it: every episode after the last one watched, whenever it came out.
        progress.learned("s", episodes: all, finished: done, now: day("2026-10-16"), listed: true)
        XCTAssertEqual(progress.newEpisodes("s", finished: done), ["s:1:2", "s:1:3"])
        XCTAssertFalse(progress.isWatched("s", finished: done))
        // The Watchlist's NEW EPISODE keeps its own rule (the owner, 2026-10-18: "Watchlist
        // stays how it is"): only for someone who had caught up.
        XCTAssertFalse(progress.hasNewEpisode("s", finished: done))
    }

    func testOffTheWatchlistAWatchedSeriesHasNoNewEpisodes() throws {
        // Episode 1 watched on 2 October, read on the 20th, not on the Watchlist: until 2026-12-20
        // what came out since the 2nd was new (watched in the last 60 days), which is how a series
        // the owner had only sampled came into New Episodes. Now nothing is.
        let all = try episodes([(1, 1, "2026-10-01"), (1, 2, "2026-10-08"), (1, 3, "2026-10-15")])
        var done = Finished()
        done.mark("s:1:1", watched: true, now: day("2026-10-02"))
        var progress = SeriesProgress()
        progress.learned("s", episodes: all, finished: done, now: day("2026-10-20"))
        XCTAssertEqual(progress.newEpisodes("s", finished: done), [])
        XCTAssertEqual(progress.withFreshEpisodes(finished: done), [])
        // On the Watchlist and caught up: nothing new either.
        var late = Finished()
        late.mark("s:1:3", watched: true, now: day("2026-10-16"))
        var caught = SeriesProgress()
        caught.learned("s", episodes: all, finished: late, now: day("2026-10-20"), listed: true)
        XCTAssertEqual(caught.newEpisodes("s", finished: late), [])
    }

    func testReadBeforeItsWatchingCameWhatCameOutSinceIsNew() throws {
        // Read on the 20th with nothing watched here (all of it taken as seen); a sync then brings
        // episode 1, watched on the 2nd: read again, what came out since the 2nd is new.
        let all = try episodes([(1, 1, "2026-10-01"), (1, 2, "2026-10-08"), (1, 3, "2026-10-15")])
        var progress = SeriesProgress()
        progress.learned("s", episodes: all, finished: Finished(), now: day("2026-10-20"), listed: true)
        XCTAssertEqual(progress.newEpisodes("s", finished: Finished()), [])
        var done = Finished()
        done.mark("s:1:1", watched: true, now: day("2026-10-02"))
        progress.learned("s", episodes: all, finished: done, now: day("2026-10-21"), listed: true)
        XCTAssertEqual(progress.newEpisodes("s", finished: done), ["s:1:2", "s:1:3"])
    }

    func testOnTheWatchlistEveryEpisodeAfterTheLastWatchedIsNew() throws {
        // Watched to episode 2 in January, read in November: on the Watchlist, episodes 3 to 5
        // are +3 whenever they came out; off it, nothing (watched more than 60 days before).
        let all = try episodes([(1, 1, "2026-01-01"), (1, 2, "2026-01-08"), (1, 3, "2026-01-15"), (1, 4, "2026-02-01"), (1, 5, "2026-03-01")])
        var done = Finished()
        done.mark("s:1:1", watched: true, now: day("2026-01-02"))
        done.mark("s:1:2", watched: true, now: day("2026-01-09"))
        var listed = SeriesProgress()
        listed.learned("s", episodes: all, finished: done, now: day("2026-11-10"), listed: true)
        XCTAssertEqual(listed.newEpisodes("s", finished: done), ["s:1:3", "s:1:4", "s:1:5"])
        done.mark("s:1:3", watched: true)
        XCTAssertEqual(listed.newEpisodes("s", finished: done), ["s:1:4", "s:1:5"])
        var off = SeriesProgress()
        off.learned("s", episodes: all, finished: done, now: day("2026-11-10"))
        XCTAssertEqual(off.newEpisodes("s", finished: done), [])
        // On the Watchlist and not begun: nothing new.
        var unbegun = SeriesProgress()
        unbegun.learned("s", episodes: all, finished: Finished(), now: day("2026-11-10"), listed: true)
        XCTAssertEqual(unbegun.newEpisodes("s", finished: Finished()), [])
    }

    func testProgressKeptBeforeTheWatchlistRuleIsReadAgain() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SeriesProgressRuleTests"))
        defaults.removePersistentDomain(forName: "SeriesProgressRuleTests")
        defer { defaults.removePersistentDomain(forName: "SeriesProgressRuleTests") }
        let all = try episodes([(1, 1, "2026-10-01")])
        var progress = SeriesProgress()
        progress.learned("s", episodes: all, finished: Finished(), now: day("2026-10-20"))
        // Kept by the rule before (no mark): every series is due at once.
        defaults.set(try JSONEncoder().encode(progress.series), forKey: SeriesProgress.key)
        XCTAssertTrue(SeriesProgress.saved(in: defaults).isDue("s", every: 6 * 3600, now: day("2026-10-20")))
        // Kept by this one: as it was.
        progress.save(in: defaults)
        XCTAssertEqual(defaults.integer(forKey: SeriesProgress.ruleKey), SeriesProgress.ruleNow)
        XCTAssertFalse(SeriesProgress.saved(in: defaults).isDue("s", every: 6 * 3600, now: day("2026-10-20")))
    }

    func testASeriesWithNothingOutYetHasItsFirstEpisodeAsNew() throws {
        let all = try episodes([(1, 1, "2026-10-20"), (1, 2, "2026-10-20")])
        var progress = SeriesProgress()
        // On the Watchlist since the 16th, not begun: what comes out after it was put on is new.
        let since = day("2026-10-16")
        progress.learned("s", episodes: all, finished: Finished(), now: since, listed: true, since: since)
        XCTAssertNil(progress.latest(of: "s"))
        progress.learned("s", episodes: all, finished: Finished(), now: day("2026-10-21"), listed: true, since: since)
        XCTAssertEqual(progress.newEpisodes("s", finished: Finished()).count, 2)
    }

    func testWhatWasKeptBeforeCountsFromWhenTheOwnerCaughtUp() throws {
        let all = try episodes([(1, 1, "2026-10-01"), (1, 2, "2026-10-08"), (1, 3, "2026-10-15")])
        var done = Finished()
        done.mark("s:1:1", watched: true)
        done.mark("s:1:2", watched: true)
        // As it was saved before `seen`: caught up with episode 2.
        let saved = Data(#"{"s":{"latest":"s:1:2","caughtUp":"s:1:2","read":0}}"#.utf8)
        var progress = SeriesProgress(try JSONDecoder().decode([String: SeriesProgress.Known].self, from: saved))
        // Read once more straight away, whenever it was read last, to count them.
        XCTAssertTrue(progress.isDue("s", every: 86_400 * 365 * 100, now: day("2026-10-16")))
        progress.learned("s", episodes: all, finished: done, now: day("2026-10-16"), listed: true)
        XCTAssertFalse(progress.isDue("s", every: 3600, now: day("2026-10-16")))
        XCTAssertEqual(progress.newEpisodes("s", finished: done), ["s:1:3"])
        XCTAssertTrue(progress.hasNewEpisode("s", finished: done))  // the Watchlist's too
    }

    func testTheNewestNewEpisodeComesFirst() throws {
        let early = try episodes([(1, 1, "2026-10-01"), (1, 2, "2026-10-10")])
        let late = try episodes([(1, 1, "2026-10-01"), (1, 2, "2026-10-12")])
        let one = try episodes([(1, 1, "2026-10-01")])
        var progress = SeriesProgress()
        // On the Watchlist since the 2nd, none of them begun.
        let since = day("2026-10-02")
        for id in ["a", "b", "c"] {
            progress.learned(id, episodes: one, finished: Finished(), now: since, listed: true, since: since)
        }
        progress.learned("a", episodes: early, finished: Finished(), now: day("2026-10-13"), listed: true, since: since)
        progress.learned("b", episodes: late, finished: Finished(), now: day("2026-10-13"), listed: true, since: since)
        progress.learned("c", episodes: one, finished: Finished(), now: day("2026-10-13"), listed: true, since: since)
        XCTAssertEqual(progress.withFreshEpisodes(finished: Finished()), ["b", "a"])
    }

    func testTheEpisodeToCarryOnWithIsTheNextNotWatchedElseTheFirstNew() throws {
        let all = try episodes([(1, 1, "2026-10-01"), (1, 2, "2026-10-08"), (1, 3, "2026-10-15"), (1, 4, "2026-10-22")])
        var done = Finished()
        let today = "2026-10-23"
        // After the last one played.
        XCTAssertEqual(
            NextEpisode.toWatch(after: "s:1:1", in: all, fresh: [], finished: done, today: today)?.id, "s:1:2")
        // That one watched already (on another device, say): the first new one.
        done.mark("s:1:2", watched: true)
        XCTAssertEqual(
            NextEpisode.toWatch(after: "s:1:1", in: all, fresh: ["s:1:3", "s:1:4"], finished: done, today: today)?.id,
            "s:1:3")
        // Never played here: the first new one not watched.
        done.mark("s:1:3", watched: true)
        XCTAssertEqual(
            NextEpisode.toWatch(after: nil, in: all, fresh: ["s:1:3", "s:1:4"], finished: done, today: today)?.id,
            "s:1:4")
        // Nothing to carry on with.
        XCTAssertNil(NextEpisode.toWatch(after: "s:1:4", in: all, fresh: [], finished: done, today: today))
        // The next one marked watched by hand, with none new by the records (a series off the
        // Watchlist): the first not watched after them, never one that isn't out (2026-12-26).
        XCTAssertEqual(NextEpisode.toWatch(after: "s:1:1", in: all, fresh: [], finished: done, today: today)?.id, "s:1:4")
        XCTAssertNil(NextEpisode.toWatch(after: "s:1:1", in: all, fresh: [], finished: done, today: "2020-01-01"))
        var every = done
        every.mark("s:1:4", watched: true)
        XCTAssertNil(NextEpisode.toWatch(after: "s:1:1", in: all, fresh: [], finished: every, today: today))
        // Nor one listed ahead with no date.
        let ahead = try JSONDecoder().decode(
            [MediaDetails.Video].self, from: Data(#"[{"id":"s:3:1","title":"TBA","season":3,"episode":1}]"#.utf8))
        XCTAssertNil(NextEpisode.toWatch(after: "s:1:1", in: all + ahead, fresh: [], finished: every, today: today))
        // A click on Home carries on with the one last played when it isn't watched (the
        // next one, started by itself and left before it was begun), else as above.
        var none = Finished()
        none.mark("s:1:1", watched: true)
        XCTAssertEqual(NextEpisode.toCarryOn(from: "s:1:2", in: all, fresh: [], finished: none, today: today)?.id, "s:1:2")
        XCTAssertEqual(NextEpisode.toCarryOn(from: "s:1:1", in: all, fresh: [], finished: none, today: today)?.id, "s:1:2")
        XCTAssertEqual(
            NextEpisode.toCarryOn(from: nil, in: all, fresh: ["s:1:3"], finished: none, today: today)?.id, "s:1:3")
    }

    /// How far each film and episode begun got (2026-11-09, as on the tablet): the orange tick.
    func testHowFarEachFilmAndEpisodeGot() {
        var begun = PartWatched()
        begun.noted("s1:1:3", at: 10, of: 1500)  // hardly begun: nothing noted
        XCTAssertNil(begun.progress(of: "s1:1:3"))
        begun.noted("s1:1:3", at: 300, of: 1500)
        XCTAssertEqual(begun.progress(of: "s1:1:3")!, 0.2, accuracy: 0.0001)
        begun.noted("s1:1:3", at: 5, of: 1500)  // opened again from the start: kept as it was
        XCTAssertEqual(begun.progress(of: "s1:1:3")!, 0.2, accuracy: 0.0001)
        begun.noted("s1:1:4", at: 840, of: 1500)
        XCTAssertEqual(begun.progress(of: "s1:1:4")!, 0.56, accuracy: 0.0001)
        begun.noted("s1:1:3", at: 1360, of: 1500)  // past nine tenths: watched, not part way
        XCTAssertNil(begun.progress(of: "s1:1:3"))
        // The one watched longest ago goes first, past the most kept.
        var many = PartWatched()
        let start = Date(timeIntervalSince1970: 1_000_000)
        for n in 0...PartWatched.most {
            many.noted("m\(n)", at: 100, of: 1000, now: start.addingTimeInterval(Double(n)))
        }
        XCTAssertEqual(many.parts.count, PartWatched.most)
        XCTAssertNil(many.progress(of: "m0"))
        XCTAssertNotNil(many.progress(of: "m\(PartWatched.most)"))
        // Kept in the settings, and read back the same.
        let defaults = UserDefaults(suiteName: "PartWatchedTests-\(UUID().uuidString)")!
        begun.save(in: defaults)
        XCTAssertEqual(PartWatched.saved(in: defaults), begun)
    }
}

/// What's watched is held to as many as a sync carries, and marking whole series keeps every
/// earlier mark (2026-11-13: it was 5,000, and the owner's checks went as they marked their
/// library series by series on the iPad).
final class FinishedKeepsEnoughTests: XCTestCase {
    func testMarkingALibraryOfSeriesForgetsNothing() {
        var done = Finished()
        let start = Date(timeIntervalSince1970: 0)
        let films = (0..<400).map { "film\($0)" }
        for (place, film) in films.enumerated() {
            done.mark(film, watched: true, now: start.addingTimeInterval(Double(place)))
        }
        var progress = SeriesProgress()
        for series in 0..<12 {
            let episodes = (1...500).map { "show\(series):1:\($0)" }
            progress.marked(episodes, watched: true, of: "show\(series)", in: &done, now: Date())
            for id in episodes { XCTAssertTrue(done.contains(id), id) }
        }
        XCTAssertEqual(done.days.count, 400 + 12 * 500)
        for film in films { XCTAssertTrue(done.contains(film), "\(film) was forgotten") }
    }

    func testTheOldestAreStillForgottenAtTheCeiling() {
        var done = Finished()
        let start = Date(timeIntervalSince1970: 0)
        for number in 0..<(Finished.most + 5) {
            done.mark("tt\(number)", watched: true, now: start.addingTimeInterval(Double(number)))
        }
        XCTAssertEqual(done.days.count, Finished.most)
        XCTAssertFalse(done.contains("tt0"))
        XCTAssertTrue(done.contains("tt\(Finished.most + 4)"))
    }
}

/// The Finders' Watched switch (2026-11-13, the owner's iPad request, brought to the Mac).
final class WatchedShownTests: XCTestCase {
    func testOnAsStandardAndEverythingShows() {
        XCTAssertTrue(WatchedShown.standard)
        XCTAssertTrue(WatchedShown.shows(while: true) { true })
        XCTAssertTrue(WatchedShown.shows(while: true) { false })
    }

    func testOffLeavesOutWhatIsWatched() {
        XCTAssertFalse(WatchedShown.shows(while: false) { true })
        XCTAssertTrue(WatchedShown.shows(while: false) { false })
    }

    /// While it's on, nothing is even asked whether it's watched.
    func testWhatIsWatchedIsAskedOnlyWhileItIsOff() {
        var asked = 0
        _ = WatchedShown.shows(while: true) {
            asked += 1
            return true
        }
        XCTAssertEqual(asked, 0)
        _ = WatchedShown.shows(while: false) {
            asked += 1
            return true
        }
        XCTAssertEqual(asked, 1)
    }

    /// It's a profile's own: put away with the rest when the profile is switched.
    func testItIsRememberedAndBelongsToTheProfile() {
        let defaults = UserDefaults(suiteName: "WatchedShownTests-\(UUID().uuidString)")!
        XCTAssertTrue(WatchedShown.saved(in: defaults))
        WatchedShown.save(false, in: defaults)
        XCTAssertFalse(WatchedShown.saved(in: defaults))
        XCTAssertTrue(ProfileSettings.belongsToProfile(WatchedShown.key))
    }
}


/// The plugins' timestamps read by hand (2026-11-13): the same moments the formatters gave, and
/// anything else left to them.
final class ReleasedQuickTests: XCTestCase {
    private func formatters(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let whole = ISO8601DateFormatter()
        let dayOnly = DateFormatter()
        dayOnly.locale = Locale(identifier: "en_US_POSIX")
        dayOnly.timeZone = TimeZone(identifier: "UTC")
        dayOnly.dateFormat = "yyyy-MM-dd"
        return withFraction.date(from: text) ?? whole.date(from: text) ?? dayOnly.date(from: String(text.prefix(10)))
    }

    func testTheSameMomentsAsTheFormatters() {
        let cases = [
            "2023-10-25", "1999-01-01", "2026-02-28", "2024-02-29", "1970-01-01", "2026-12-31",
            "2023-10-25T01:00:00.000Z", "2023-10-25T01:00:00Z", "2001-07-04T23:59:59Z",
            "2026-11-13T12:34:56.789Z", "1969-12-31T23:59:59Z",
        ]
        for text in cases {
            XCTAssertEqual(Released.quick(text), formatters(text), text)
            XCTAssertEqual(Released.date(text), formatters(text), text)
        }
    }

    func testAnythingElseIsLeftToTheFormatters() {
        // A zone of its own, or a form the plugins don't send: read by hand it's nil, and
        // `date` still answers through the formatters where they can.
        XCTAssertNil(Released.quick("2023-10-25T01:00:00+10:00"))
        XCTAssertEqual(Released.date("2023-10-25T01:00:00+10:00"), formatters("2023-10-25T01:00:00+10:00"))
        XCTAssertNil(Released.quick(""))
        XCTAssertNil(Released.quick("not a date"))
        XCTAssertNil(Released.quick("2023-13-01"))
        XCTAssertNil(Released.quick("2023-10-99"))
        XCTAssertNil(Released.date("rubbish"))
    }

    /// Reading a long series' episodes is quick enough to do while a page scrolls.
    func testReadingAThousandIsQuick() {
        let days = (0..<1000).map { "2020-01-01T0\($0 % 9)：00:00.000Z".replacingOccurrences(of: "：", with: ":") }
        // The quickest of five: a busy Mac may hold any one of them up.
        let took = (0..<5).map { _ in
            let began = Date()
            for text in days { _ = Released.date(text) }
            return Date().timeIntervalSince(began)
        }
        XCTAssertLessThan(took.min() ?? 1, 0.05)
    }

    /// 2026-12-29: an episode left part way, with another played since, was known only for the one way it had
    /// been played: in another quality it started at 0:00.
    func testAnEpisodeLeftPartWayIsFoundWhicheverWayItsPlayed() {
        func at(_ hour: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + hour * 3600) }
        let show = MediaItem(
            id: "tt5", type: "series", name: "Made-up Show", poster: nil, posterShape: "poster", year: nil, rating: nil,
            genres: [])
        var (history, begun, finished) = (WatchHistory(), PartWatched(), Finished())
        func entry(_ episode: String, _ seconds: Double, _ when: Date) -> WatchHistory.Entry {
            var made = WatchHistory.Entry.watching(show)
            (made.episodeId, made.seconds, made.length, made.at) = (episode, seconds, 1200, when)
            return made
        }
        func left(_ episode: String) -> Double? {
            history.left("tt5", episode: episode, begun: begun, finished: finished)?.seconds
        }
        // Episode 4 is left at 8:00, and then episode 3 is watched to its end.
        begun.noted("tt5:1:4", at: 480, of: 1200, now: at(1))
        history = WatchHistory([entry("tt5:1:3", 1190, at(3))])
        _ = finished.played("tt5:1:3", to: 1190, of: 1200, now: at(2))
        XCTAssertEqual(left("tt5:1:4"), 480)
        XCTAssertEqual(left("tt5:1:3"), 0)
        XCTAssertNil(left("tt5:1:5"))
        // This way's own place, kept later, is still the one; an older one isn't.
        let known = history.left("tt5", episode: "tt5:1:4", begun: begun, finished: finished)
        XCTAssertEqual(FilmPositions.start(own: .init(seconds: 600, at: at(4)), history: known), 600)
        XCTAssertEqual(FilmPositions.start(own: .init(seconds: 60, at: at(0)), history: known), 480)
        // Watched to its end since, another way: not at the old place this way has.
        _ = finished.played("tt5:1:4", to: 1190, of: 1200, now: at(5))
        begun.noted("tt5:1:4", at: 1190, of: 1200, now: at(5))
        let watched = history.left("tt5", episode: "tt5:1:4", begun: begun, finished: finished)
        XCTAssertNil(FilmPositions.start(own: .init(seconds: 480, at: at(1)), history: watched))
        // Part way through it again after that: there.
        begun.noted("tt5:1:4", at: 300, of: 1200, now: at(6))
        XCTAssertEqual(left("tt5:1:4"), 300)
        // Played last and gone back to its start: it starts there, whatever was noted before.
        history = WatchHistory([entry("tt5:1:4", 5, at(7))])
        XCTAssertNil(FilmPositions.start(own: nil, history: history.left("tt5", episode: "tt5:1:4", begun: begun, finished: finished)))
        // Opened last and never played (its film didn't start): where it was left before that.
        var opened = entry("tt5:1:4", 0, at(8))
        opened.length = 0
        history = WatchHistory([opened])
        XCTAssertEqual(left("tt5:1:4"), 300)
        // What was noted before this (no seconds) is read as it was.
        let old = Data(#"{"tt6":{"progress":0.4,"at":0}}"#.utf8)
        XCTAssertEqual((try? JSONDecoder().decode([String: PartWatched.Part].self, from: old))?["tt6"]?.progress, 0.4)
    }

    /// 2026-12-29: how far a page says an episode got is where it opens: this Mac's own note came first, so
    /// one watched further on a paired device said 40% and opened at 70%.
    func testAPageSaysHowFarAnEpisodeWillOpen() {
        func at(_ hour: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + hour * 3600) }
        var (begun, finished) = (PartWatched(), Finished())
        func history(_ seconds: Double, _ length: Double = 1000) -> WatchHistory {
            var made = WatchHistory.Entry(id: "tt5", kind: .series, name: "S", seconds: seconds, length: length, at: at(3))
            made.episodeId = "tt5:1:4"
            return WatchHistory([made])
        }
        func far(_ known: WatchHistory, _ episode: String = "tt5:1:4") -> Double? {
            known.howFar("tt5", episode: episode, begun: begun, finished: finished)
        }
        begun.noted("tt5:1:4", at: 400, of: 1000, now: at(1))
        begun.noted("tt5:1:2", at: 250, of: 1000, now: at(1))
        XCTAssertEqual(far(history(700)), 0.7)
        XCTAssertEqual(far(history(700), "tt5:1:2"), 0.25)  // another episode of it: what's noted here
        XCTAssertNil(far(history(700), "tt5:1:9"))
        XCTAssertNil(far(history(12)))  // started afresh since, and shut at once: it opens at 0:00
        XCTAssertEqual(far(history(0, 0)), 0.4)  // only opened since, never played
        _ = finished.played("tt5:1:4", to: 990, of: 1000, now: at(4))
        XCTAssertNil(far(history(700)))
    }

    /// 2026-12-29: marked watched by hand, then played by a way that never started: its old place was dated
    /// now, so the next way opened there, and it was in Continue Watching again.
    func testAFilmMarkedWatchedStartsAtItsBeginningByEveryWay() {
        func at(_ hour: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + hour * 3600) }
        func entry(_ seconds: Double, _ length: Double, _ hour: Double) -> WatchHistory.Entry {
            WatchHistory.Entry(id: "tt1", kind: .movie, name: "A Film", seconds: seconds, length: length, at: at(hour))
        }
        var (history, finished) = (WatchHistory([entry(2400, 6000, 1)]), Finished())
        finished.mark("tt1", watched: true, now: at(2))
        func left() -> FilmPositions.Place? {
            history.left("tt1", episode: nil, begun: PartWatched(), finished: finished)
        }
        XCTAssertEqual(left()?.seconds, 0)
        history.watched(entry(0, 0, 3), over: left()?.seconds == 0)
        XCTAssertEqual(left()?.seconds, 0)
        XCTAssertFalse(history.entries[0].isPartWay(finished: finished))
        // One that isn't watched keeps its place, as ever.
        history = WatchHistory([entry(2400, 6000, 1)])
        history.watched(entry(0, 0, 3))
        XCTAssertEqual(history.entries[0].seconds, 2400)
    }

    /// 2026-12-29: an episode being watched again, marked Not Watched and put back (Edit → Undo): the mark is
    /// newer than its place, and it opened at 0:00.
    func testAMarkPutBackKeepsWhereAnEpisodeWasLeft() {
        func at(_ hour: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + hour * 3600) }
        var (begun, finished) = (PartWatched(), Finished())
        for id in ["a", "b", "c"] { finished.mark(id, watched: true, now: at(2)) }
        begun.noted("a", at: 480, of: 1200, now: at(3))  // being watched again
        begun.noted("b", at: 300, of: 1200, now: at(1))  // left there before it was watched
        XCTAssertEqual(begun.leftSince(finished, of: ["a", "b", "c", "d"]), ["a"])
        for id in ["a", "b"] {
            finished.mark(id, watched: false, now: at(4))
            finished.mark(id, watched: true, now: at(5))
        }
        let none = WatchHistory()
        XCTAssertEqual(none.left("s", episode: "a", begun: begun, finished: finished)?.seconds, 0)  // the fault
        begun.stillLeft(["a", "d"], now: at(5))
        XCTAssertEqual(none.left("s", episode: "a", begun: begun, finished: finished)?.seconds, 480)
        XCTAssertEqual(none.left("s", episode: "b", begun: begun, finished: finished)?.seconds, 0)
        XCTAssertNil(begun.parts["d"])
    }

    /// 2026-12-29: with a few videos a day, a film left part way went from Continue Watching some months on.
    func testVideosMakeWayBeforeFilmsAndSeries() {
        func at(_ hour: Int) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + Double(hour) * 3600) }
        func one(_ id: String, _ kind: WatchHistory.Entry.Kind, _ hour: Int) -> WatchHistory.Entry {
            .init(id: id, kind: kind, name: id, seconds: 600, length: 6000, at: at(hour))
        }
        var history = WatchHistory([one("film", .movie, 0)])
        for hour in 1...WatchHistory.most { history.watched(one("v\(hour)", .video, hour)) }
        XCTAssertEqual(history.entries.count, WatchHistory.most)
        XCTAssertEqual(history.unfinished(.movie).map(\.id), ["film"])
        XCTAssertEqual(history.entries.first?.id, "v\(WatchHistory.most)")
        XCTAssertFalse(history.entries.contains { $0.id == "v1" })
        // The same as a sync's or an import's are put with these.
        history.merge([one("another", .movie, -5)])
        XCTAssertEqual(Set(history.unfinished(.movie).map(\.id)), ["film", "another"])
        XCTAssertEqual(history.entries.count, WatchHistory.most)
        // The videos watched last are never pushed out by films.
        history = WatchHistory((0..<WatchHistory.most).map { one("m\($0)", .movie, $0) })
        history.watched(one("new", .video, 5000))
        XCTAssertEqual(history.entries.count, WatchHistory.most)
        XCTAssertEqual(history.entries.first?.id, "new")
        XCTAssertFalse(history.entries.contains { $0.id == "m0" })
    }
}
