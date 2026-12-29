import XCTest

@testable import MusicOrganizerKit

/// Download Season on a series' page (2026-11-06): which qualities are offered, which
/// episodes are still wanted, which way each is taken by, what's said, and the queue of
/// episodes waiting for another of the same torrent. Every name and address is made up.
final class SeasonDownloadTests: XCTestCase {
    private let silo = MediaItem(
        id: "tt0000001", type: "series", name: "Made-up Show", poster: nil, posterShape: "poster", year: "2023",
        rating: nil, genres: [])
    private let movies = URL(fileURLWithPath: "/Scratch/Movies", isDirectory: true)

    private func episode(_ number: Int, day: String? = "2026-01-01", season: Int = 1) -> MediaDetails.Video {
        MediaDetails.Video(
            id: "tt0000001:\(season):\(number)", title: "Part \(number)", season: season, episode: number,
            released: day.map { "\($0)T01:00:00.000Z" })
    }

    private func stream(_ quality: String?, kind: String = "torrent", hash: String? = "ab", file: Int? = nil) -> String {
        let quality = quality.map { "\"\($0)\"" } ?? "null"
        let hash = hash.map { "\"\($0)\"" } ?? "null"
        let file = file.map(String.init) ?? "null"
        let url = kind == "url" ? "\"https://films.invalid/\(UUID().uuidString).mp4\"" : "null"
        return #"{"kind":"\#(kind)","name":"x","quality":\#(quality),"url":\#(url),"info_hash":\#(hash),"file_index":\#(file),"trackers":[]}"#
    }

    private func answer(_ sources: [(String, [String])]) throws -> StreamsAnswer {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let made = try sources.map { id, streams in
            try decoder.decode(
                StreamsAnswer.Source.self,
                from: Data(#"{"addon_id":"\#(id)","addon":"\#(id)","streams":[\#(streams.joined(separator: ","))]}"#.utf8))
        }
        return StreamsAnswer(sources: made, problems: [])
    }

    // MARK: the qualities offered

    func testEachQualityOnceBestFirstByTheOwnersOrderOfPlugins() throws {
        let ways = try answer([
            ("A", [stream("720p"), stream("1080p"), stream(nil, kind: "youtube", hash: nil)]),
            ("B", [stream("1080p"), stream("4k"), stream("cam")]),
        ])
        let choices = SeasonDownload.choices(in: ways)
        XCTAssertEqual(choices.map(\.stream.quality), ["4k", "1080p", "720p", "cam"])
        XCTAssertEqual(choices.map(\.addonId), ["B", "A", "A", "B"])  // 1080p: A's, higher in the list
    }

    func testOnlyWhatCanBeDownloadedIsOffered() throws {
        let ways = try answer([("A", [stream("1080p", hash: nil), stream("720p", kind: "url", hash: nil)])])
        XCTAssertEqual(SeasonDownload.choices(in: ways).map(\.stream.quality), ["720p"])
    }

    /// Play All (2026-11-09): what can be played is offered, not only what can be downloaded.
    func testPlayAllOffersWhatCanBePlayed() throws {
        let ways = try answer([("A", [stream("1080p", hash: nil), stream("720p", kind: "url", hash: nil)])])
        XCTAssertEqual(SeasonDownload.choices(in: ways, playing: true).map(\.stream.quality), ["1080p", "720p"])
    }

    /// 2026-12-29: with every episode on this Mac, Play All asked the plugins for a quality all the same, and
    /// fetched the first one again.
    func testPlayAllNeedsNoQualityWhenAllOfItIsHere() {
        let episodes = [episode(1), episode(2), episode(1, season: 2), episode(2, day: "2999-01-01", season: 2)]
        func files(_ names: [String]) -> KeptShelf.Card? {
            KeptShelf(
                names.map {
                    KeptFile(
                        VideoFiles.File(
                            url: movies.appendingPathComponent("Series/Made-up Show/\($0).mkv"), bytes: 1, added: Date()),
                        in: movies)
                }, titles: KeptTitles()
            ).series.first
        }
        let all = files(["Season 1/Made-up Show S01E01", "Season 1/Made-up Show S01E02", "Season 2/Made-up Show S02E01"])
        XCTAssertNotNil(all)
        let today = "2026-12-29"
        // The one not out yet isn't missed.
        XCTAssertTrue(SeasonDownload.allHere(from: episodes[0], in: episodes, here: all, today: today))
        // It goes on into the next season, which isn't here: that one needs a way to play.
        let first = files(["Season 1/Made-up Show S01E01", "Season 1/Made-up Show S01E02"])
        XCTAssertFalse(SeasonDownload.allHere(from: episodes[0], in: episodes, here: first, today: today))
        // From the second season on, what's missing before it doesn't matter.
        let second = files(["Season 2/Made-up Show S02E01"])
        XCTAssertTrue(SeasonDownload.allHere(from: episodes[2], in: episodes, here: second, today: today))
        XCTAssertFalse(SeasonDownload.allHere(from: episodes[0], in: episodes, here: second, today: today))
        XCTAssertFalse(SeasonDownload.allHere(from: episodes[0], in: episodes, here: nil, today: today))
    }

    /// 2026-12-29: Next Episode, with a plugin that couldn't be asked, shut the one being watched for a page
    /// with nothing on it to choose.
    func testAnEpisodeBeingWatchedGoesOnWhenNobodyCanSayHowTheNextIsPlayed() throws {
        func found(_ ways: [String], unasked: Bool) throws -> StreamsAnswer {
            let sources = ways.isEmpty ? [] : try answer([("A", ways)]).sources
            return StreamsAnswer(sources: sources, problems: unasked ? [.init(addon: "B", message: "Down.")] : [])
        }
        XCTAssertTrue(NextEpisode.staysPlaying(nil, playing: true))
        XCTAssertTrue(NextEpisode.staysPlaying(try found([], unasked: true), playing: true))
        // They all answered: none has it. Or there's something on its page to choose from.
        XCTAssertFalse(NextEpisode.staysPlaying(try found([], unasked: false), playing: true))
        XCTAssertFalse(NextEpisode.staysPlaying(try found([stream("720p")], unasked: true), playing: true))
        // At its end, or with nothing in the player: there's nothing to go on with.
        XCTAssertFalse(NextEpisode.staysPlaying(nil, playing: false))
        // What's said over it.
        XCTAssertEqual(
            SeasonDownload.noWay(for: "Made-up Show S1 E2", playing: true, in: try found([], unasked: true)),
            "No way to play Made-up Show S1 E2 was found, and some of your plugins couldn't be asked just now. "
                + "Try again in a moment.")
        XCTAssertEqual(
            SeasonDownload.noWay(for: "Made-up Show S1 E2", playing: false, in: try found([], unasked: false)),
            "None of your plugins has a way to download Made-up Show S1 E2.")
        XCTAssertTrue(SeasonDownload.noWay(for: "x", playing: true, in: nil).contains("couldn't be asked"))
    }

    // MARK: each episode's way

    func testTheSameQualityFromTheSamePluginElseTheNextPluginElseNone() throws {
        let chosen = NextEpisode.Played(addonId: "B", quality: "1080p")
        let both = try answer([("A", [stream("1080p")]), ("B", [stream("720p"), stream("1080p", hash: "bb")])])
        XCTAssertEqual(SeasonDownload.way(in: both, like: chosen)?.addonId, "B")
        XCTAssertEqual(SeasonDownload.way(in: both, like: chosen)?.stream.infoHash, "bb")
        let elsewhere = try answer([("A", [stream("720p")]), ("C", [stream("1080p")])])
        XCTAssertEqual(SeasonDownload.way(in: elsewhere, like: chosen)?.addonId, "C")
        let none = try answer([("B", [stream("720p")])])
        XCTAssertNil(SeasonDownload.way(in: none, like: chosen))
        // A way that can't be downloaded isn't taken, whatever its quality.
        let unkeepable = try answer([("B", [stream("1080p", hash: nil)])])
        XCTAssertNil(SeasonDownload.way(in: unkeepable, like: chosen))
    }

    // MARK: the episodes wanted

    func testOutNotHereAndNotOnItsWay() {
        let episodes = [episode(3), episode(1), episode(2), episode(4, day: "2026-12-01"), episode(5, day: nil)]
        let here = KeptShelf(
            [KeptFile(
                VideoFiles.File(
                    url: movies.appendingPathComponent("Series/Made-up Show/Season 1/Made-up Show S01E02.mkv"),
                    bytes: 1, added: Date()), in: movies)],
            titles: KeptTitles()
        ).series.first
        XCTAssertNotNil(here)
        let coming = PendingKeeps.Keep(infoHash: "ab", trackers: [], of: silo, part: episode(3))
        let wanted = SeasonDownload.wanted(episodes, of: silo, here: here, coming: [coming], today: "2026-11-06")
        // 2 is here, 3 is on its way, 4 isn't out yet; 5 has no day, so it's taken as out.
        XCTAssertEqual(wanted.map(\.episode), [1, 5])
    }

    func testAKeepIsKnownAsItsEpisode() {
        let made = PendingKeeps.Keep(infoHash: "ab", trackers: [], of: silo, part: episode(2))
        XCTAssertTrue(made.isEpisode(episode(2), of: silo))
        XCTAssertFalse(made.isEpisode(episode(3), of: silo))
        XCTAssertFalse(made.isEpisode(episode(2, season: 2), of: silo))
        let other = MediaItem(
            id: "tt0000002", type: "series", name: "Made-up Show", poster: nil, posterShape: "poster", year: nil,
            rating: nil, genres: [])
        XCTAssertFalse(made.isEpisode(episode(2), of: other))  // the same name, another title
        // One from before the title was noted is known by its show's name, in any capitals.
        let older = PendingKeeps.Keep(
            infoHash: "ab", trackers: [], title: "Part 2", kind: "series", show: "made-up SHOW", season: 1, episode: 2)
        XCTAssertTrue(older.isEpisode(episode(2), of: silo))
        // A film isn't an episode of anything.
        XCTAssertFalse(PendingKeeps.Keep(infoHash: "ab", trackers: [], title: "Film").isEpisode(episode(2), of: silo))
    }

    // MARK: what's said

    func testWhatsSaid() {
        XCTAssertEqual(
            SeasonDownload.said(started: 7, missing: [episode(5)], season: 2, quality: "1080p"),
            "Downloading 7 episodes of Season 2. Not found in 1080p: E05.")
        XCTAssertEqual(
            SeasonDownload.said(started: 1, missing: [], season: 1, quality: "4k"), "Downloading 1 episode of Season 1.")
        XCTAssertEqual(
            SeasonDownload.said(started: 0, missing: [episode(1)], season: 0, quality: nil),
            "None of the specials could be downloaded in that quality.")
        // No way found, but a plugin couldn't be asked: it isn't said that none has it.
        XCTAssertEqual(
            SeasonDownload.said(
                started: 2, missing: [episode(3)], unasked: [episode(4), episode(5)], season: 2, quality: "1080p"),
            "Downloading 2 episodes of Season 2. Not found in 1080p: E03. Some of your plugins couldn't be asked "
                + "about E04, E05: try Download Season again in a moment.")
        XCTAssertEqual(
            SeasonDownload.said(started: 0, missing: [episode(1)], unasked: [episode(2)], season: 2, quality: "1080p"),
            "Some of your plugins couldn't be asked just now. Try Download Season again in a moment.")
        XCTAssertTrue(
            SeasonDownload.said(started: 3, waiting: 2, missing: [], season: 1, quality: "720p")
                .contains("one after another"))
    }

    // MARK: the queue of episodes waiting for their torrent

    func testEpisodesOfOneTorrentWaitInTurn() {
        let defaults = UserDefaults(suiteName: "SeasonQueueTests-\(UUID().uuidString)")!
        var queue = SeasonQueue()
        let two = PendingKeeps.Keep(infoHash: "AB", trackers: [], fileIndex: 2, of: silo, part: episode(2))
        let three = PendingKeeps.Keep(infoHash: "ab", trackers: [], fileIndex: 3, of: silo, part: episode(3))
        let elsewhere = PendingKeeps.Keep(infoHash: "cd", trackers: [], of: silo, part: episode(4))
        queue.add(two)
        queue.add(three)
        queue.add(two)  // not twice
        queue.add(elsewhere)
        XCTAssertEqual(queue.waiting.count, 3)
        XCTAssertNotEqual(SeasonQueue.slot(two), SeasonQueue.slot(three))  // one torrent, told apart
        XCTAssertEqual(queue.torrents, ["ab", "cd"])
        queue.save(to: defaults)
        var again = SeasonQueue.load(from: defaults)
        XCTAssertEqual(again, queue)
        // In turn, by the torrent (in any case): two, then three, then nothing.
        XCTAssertEqual(again.next(of: "ab")?.episode, 2)
        XCTAssertEqual(again.next(of: "AB")?.episode, 3)
        XCTAssertNil(again.next(of: "ab"))
        again.remove(slot: SeasonQueue.slot(elsewhere))
        XCTAssertEqual(again.waiting, [])
        XCTAssertEqual(SeasonQueue.load(from: UserDefaults(suiteName: "SeasonQueueTests-empty-\(UUID().uuidString)")!), SeasonQueue())
    }
    // MARK: what the engine spares in its films' cache (2026-12-01)

    func testTheDownloadsUnderWayOfEveryProfileAreNamedForTheEngine() throws {
        func saved(_ keeps: [PendingKeeps.Keep], waiting: [PendingKeeps.Keep] = []) throws -> [String: Any] {
            var pending = PendingKeeps()
            for keep in keeps { pending.add(keep) }
            var queue = SeasonQueue()
            for keep in waiting { queue.add(keep) }
            return [
                PendingKeeps.key: try JSONEncoder().encode(pending), SeasonQueue.key: try JSONEncoder().encode(queue),
            ]
        }
        let film = PendingKeeps.Keep(infoHash: "AA" + String(repeating: "1", count: 38), trackers: [], title: "Film")
        let web = PendingKeeps.Keep(infoHash: "", trackers: [], title: "Web", url: "https://films.invalid/a.mp4")
        let next = PendingKeeps.Keep(infoHash: "bb" + String(repeating: "2", count: 38), trackers: [], of: silo, part: episode(3))
        let theirs = PendingKeeps.Keep(infoHash: "cc" + String(repeating: "3", count: 38), trackers: [], title: "Theirs")
        let gone = PendingKeeps.Keep(infoHash: "dd" + String(repeating: "4", count: 38), trackers: [], title: "Kept since")
        var all = try saved([film, web], waiting: [next])
        all["profileSettings.child"] = try saved([theirs, film])  // put away with another profile
        all["profileSettings.me"] = try saved([gone])  // the open profile's, as it was last left
        all["somethingElse"] = 3
        XCTAssertEqual(
            DownloadsUnderWay.torrents(in: all, open: "me"),
            [film.infoHash.lowercased(), next.infoHash, theirs.infoHash])
        XCTAssertEqual(DownloadsUnderWay.torrents(in: [:], open: nil), [])
    }
}
