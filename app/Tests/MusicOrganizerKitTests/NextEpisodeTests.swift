import XCTest

@testable import MusicOrganizerKit

final class NextEpisodeTests: XCTestCase {
    private func decode<T: Decodable>(_ json: String, as type: T.Type) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: Data(json.utf8))
    }

    private func videos(_ numbers: [(Int, Int, String)]) throws -> [MediaDetails.Video] {
        let list = numbers.map { season, episode, day in
            #"{"id":"s:\#(season):\#(episode)","title":"E\#(episode)","season":\#(season),"#
                + #""episode":\#(episode),"released":"\#(day)T00:00:00.000Z"}"#
        }
        return try decode("[" + list.joined(separator: ",") + "]", as: [MediaDetails.Video].self)
    }

    private func answer(_ sources: [(String, [(String, String?)])]) throws -> StreamsAnswer {
        let said = sources.map { addon, streams in
            let list = streams.map { kind, quality in
                #"{"kind":"\#(kind)","url":"http://127.0.0.1/x","trackers":[],"#
                    + #""quality":\#(quality.map { "\"\($0)\"" } ?? "null")}"#
            }
            return #"{"addon_id":"\#(addon)","addon":"\#(addon)","streams":[\#(list.joined(separator: ","))]}"#
        }
        return try decode(
            #"{"sources":[\#(said.joined(separator: ","))],"problems":[]}"#, as: StreamsAnswer.self)
    }

    func testTheNextEpisodeIsTheNextInItsSeason() throws {
        // Out of order, as an add-on may give them.
        let all = try videos([(1, 3, "2026-01-03"), (1, 1, "2026-01-01"), (1, 2, "2026-01-02")])
        XCTAssertEqual(NextEpisode.after("s:1:1", in: all)?.id, "s:1:2")
        XCTAssertEqual(NextEpisode.after("s:1:2", in: all)?.id, "s:1:3")
    }

    func testWithNoAnswerItsTheSeriesAsLastReadElseWhatsHere() throws {
        let all = try videos([(1, 1, "2026-01-01"), (1, 2, "2026-01-02"), (1, 3, "2026-01-03")])
        let here = try videos([(1, 1, "2026-01-01"), (1, 3, "2026-01-03")])
        func next(_ kept: [MediaDetails.Video]?, _ here: [MediaDetails.Video]?) -> String? {
            NextEpisode.list(for: "s:1:1", kept: kept, here: here).flatMap { NextEpisode.after("s:1:1", in: $0)?.id }
        }
        XCTAssertEqual(next(all, here), "s:1:2", "one that isn't here is never passed over unsaid")
        XCTAssertEqual(next(nil, here), "s:1:3")
        XCTAssertEqual(next([], here), "s:1:3", "read with none listed")
        XCTAssertNil(next(nil, nil))
        XCTAssertNil(NextEpisode.list(for: "s:9:9", kept: all, here: here), "in neither")
    }

    func testAfterASeasonsLastComesTheNextSeasonsFirst() throws {
        let all = try videos([(1, 1, "2026-01-01"), (1, 2, "2026-01-02"), (3, 2, "2026-03-02"), (3, 1, "2026-03-01")])
        XCTAssertEqual(NextEpisode.after("s:1:2", in: all)?.id, "s:3:1")
    }

    func testNothingComesAfterTheLastOrASpecialOrOneNotKnown() throws {
        let all = try videos([(0, 1, "2025-12-25"), (1, 1, "2026-01-01"), (1, 2, "2026-01-02")])
        XCTAssertNil(NextEpisode.after("s:1:2", in: all))
        XCTAssertNil(NextEpisode.after("s:0:1", in: all))  // a special leads nowhere
        XCTAssertNil(NextEpisode.after("s:9:9", in: all))
    }

    func testAnEpisodeThatIsntOutYetIsntPlayed() throws {
        let all = try videos([(1, 1, "2026-10-05"), (1, 2, "2026-10-19")])
        XCTAssertNil(NextEpisode.after("s:1:1", in: all, today: "2026-10-12"))
        XCTAssertEqual(NextEpisode.after("s:1:1", in: all, today: "2026-10-19")?.id, "s:1:2")
        XCTAssertEqual(NextEpisode.after("s:1:1", in: all)?.id, "s:1:2")
    }

    func testTheSameQualityFromTheSameSourceComesFirst() throws {
        let found = try answer([
            ("a", [("url", "720p"), ("url", "1080p")]), ("b", [("url", "1080p")]),
        ])
        let way = NextEpisode.way(in: found, like: NextEpisode.Played(addonId: "b", quality: "1080p"))
        XCTAssertEqual(way?.addonId, "b")
        XCTAssertEqual(way?.stream.quality, "1080p")
    }

    func testThenTheNextSourceThatHasThatQuality() throws {
        // The source it was played from has it only in 720p now.
        let found = try answer([
            ("a", [("url", "720p")]), ("b", [("url", "720p"), ("torrent", "1080p")]), ("c", [("url", "1080p")]),
        ])
        let way = NextEpisode.way(in: found, like: NextEpisode.Played(addonId: "a", quality: "1080p"))
        XCTAssertEqual(way?.addonId, "b")
        XCTAssertEqual(way?.stream.kind, "torrent")
    }

    func testOtherwiseNothingIsChosenAndThePageAsks() throws {
        let found = try answer([("a", [("url", "720p")]), ("b", [("youtube", "1080p"), ("other", "1080p")])])
        // 1080p is only to be had as something the film player doesn't play.
        XCTAssertNil(NextEpisode.way(in: found, like: NextEpisode.Played(addonId: "a", quality: "1080p")))
        XCTAssertNil(
            NextEpisode.way(
                in: StreamsAnswer(sources: [], problems: []),
                like: NextEpisode.Played(addonId: "a", quality: "1080p")))
    }

    func testAQualityNobodyNamedIsAQualityToo() throws {
        let found = try answer([("a", [("url", "720p"), ("url", nil)])])
        let way = NextEpisode.way(in: found, like: NextEpisode.Played(addonId: "a", quality: nil))
        XCTAssertNil(way?.stream.quality)
        XCTAssertNotNil(way)
    }

    func testTheEpisodeBefore() throws {
        let all = try videos([(0, 1, "2020-01-01"), (1, 1, "2020-01-02"), (1, 2, "2020-01-09"), (2, 1, "2021-01-01")])
        XCTAssertEqual(NextEpisode.before("s:1:2", in: all)?.id, "s:1:1")
        XCTAssertEqual(NextEpisode.before("s:2:1", in: all)?.id, "s:1:2")  // the last of the season before
        XCTAssertNil(NextEpisode.before("s:1:1", in: all))  // the first: never the special
        XCTAssertNil(NextEpisode.before("s:0:1", in: all))  // a special leads nowhere
        XCTAssertNil(NextEpisode.before("unknown", in: all))
    }

    /// A double episode given twice by one id was the next one after itself, for ever.
    func testAfterADoubleEpisodeGivenTwiceByOneIdComesTheOneAfterIt() throws {
        let list = [("x", 1), ("x", 2), ("y", 3)].map { id, number in
            #"{"id":"\#(id)","title":"E\#(number)","season":1,"episode":\#(number),"released":"2020-01-01T00:00:00.000Z"}"#
        }
        for order in [list, list.reversed()] {
            let all = try decode("[" + order.joined(separator: ",") + "]", as: [MediaDetails.Video].self)
            XCTAssertEqual(NextEpisode.after("x", in: all)?.id, "y")
            XCTAssertNil(NextEpisode.after("y", in: all))
            XCTAssertEqual(NextEpisode.before("y", in: all)?.id, "x")
            XCTAssertNil(NextEpisode.before("x", in: all))
        }
    }

    func testOfferedAtNinetyFivePercent() {
        XCTAssertFalse(NextEpisode.isOffered(time: 1300, duration: 1440))  // 90%
        XCTAssertTrue(NextEpisode.isOffered(time: 1368, duration: 1440))  // 95%
        XCTAssertTrue(NextEpisode.isOffered(time: 1440, duration: 1440))
        XCTAssertFalse(NextEpisode.isOffered(time: 30, duration: 0))  // its length not known yet
    }

    func testStillWatchingIsAskedAfterThree() {
        XCTAssertFalse(StillWatching.asks(0))
        XCTAssertFalse(StillWatching.asks(2))
        XCTAssertTrue(StillWatching.asks(3))
    }

    func testAnEpisodeThatStartedByItselfCountsOnceItHasStarted() {
        var row = StillWatching.Row()
        row.plays(.byHand)
        row.started()
        XCTAssertEqual(row.count, 0)
        // A torrent opens a while after it's asked for: it counts when its film starts, and once,
        // however often it's said.
        for episode in 1...3 {
            XCTAssertFalse(row.asks)
            row.plays(.nextEpisode)
            XCTAssertEqual(row.count, episode - 1)
            row.started()
            row.started()
            XCTAssertEqual(row.count, episode)
        }
        XCTAssertTrue(row.asks)
    }

    func testOtherWaysToPlayAnEpisodeDontCountAgain() {
        var row = StillWatching.Row()
        row.plays(.nextEpisode)
        row.plays(.anotherWay)  // the first couldn't play
        row.plays(.anotherWay)
        XCTAssertEqual(row.count, 0)
        row.started()
        XCTAssertEqual(row.count, 1)
        // One started by hand, its first way dead: another way in its place is still by hand.
        row.plays(.byHand)
        row.plays(.anotherWay)
        row.started()
        XCTAssertEqual(row.count, 0)
    }

    func testAPressStartsTheCountAgain() {
        var row = StillWatching.Row()
        row.plays(.nextEpisode)
        row.started()
        row.plays(.nextEpisode)
        row.ownerIsHere()  // while the next one is being found
        row.started()
        XCTAssertEqual(row.count, 0)
        row.plays(.nextEpisode)
        row.started()
        XCTAssertEqual(row.count, 1)
        row.plays(.byHand)
        XCTAssertEqual(row, StillWatching.Row())
    }
}

final class SoundCloudTests: XCTestCase {
    func testASoundCloudTrackIsToldByItsId() {
        XCTAssertTrue(SearchResult(videoId: "sc:1407352849", title: "A Loop", artists: ["Someone"]).isSoundCloud)
        XCTAssertFalse(SearchResult(videoId: "dQw4w9WgXcQ", title: "A Song", artists: ["Someone"]).isSoundCloud)
    }

    func testTheSearchLooksAtTheMusicServiceUnlessSoundCloudIsChosen() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "soundcloud-test-\(UUID().uuidString)"))
        XCTAssertEqual(MusicSearchSource.saved(in: defaults), .service)
        defaults.set("soundcloud", forKey: MusicSearchSource.key)
        XCTAssertEqual(MusicSearchSource.saved(in: defaults), .soundCloud)
        defaults.set("somewhere else", forKey: MusicSearchSource.key)
        XCTAssertEqual(MusicSearchSource.saved(in: defaults), .service)
        // The music service is never named on screen; SoundCloud is its own name.
        XCTAssertEqual(MusicSearchSource.allCases.map(\.title), ["Music Service", "SoundCloud"])
    }


    func testAnEpisodeIsOutByItsOwnMomentNotItsDay() throws {
        let tonight = try JSONDecoder().decode(
            MediaDetails.Video.self,
            from: Data(#"{"id":"s:1:2","title":"","season":1,"episode":2,"released":"2026-12-23T20:00:00.000Z"}"#.utf8))
        // The morning of its day, in Australia, is still the day before's evening in London.
        XCTAssertFalse(tonight.isOut(by: "2026-12-23T09:00:00Z"))
        XCTAssertTrue(tonight.isOut(by: "2026-12-23T20:00:00Z"))
        let dayOnly = try JSONDecoder().decode(
            MediaDetails.Video.self, from: Data(#"{"id":"s:1:3","title":"","season":1,"episode":3,"released":"2026-12-24"}"#.utf8))
        XCTAssertFalse(dayOnly.isOut(by: "2026-12-23T23:00:00Z"))
        XCTAssertTrue(dayOnly.isOut(by: "2026-12-24T00:00:00Z"))
        let undated = try JSONDecoder().decode(
            MediaDetails.Video.self, from: Data(#"{"id":"s:1:4","title":"","season":1,"episode":4}"#.utf8))
        XCTAssertTrue(undated.isOut(by: "2026-12-23T00:00:00Z"))
        let first = try JSONDecoder().decode(
            MediaDetails.Video.self,
            from: Data(#"{"id":"s:1:1","title":"","season":1,"episode":1,"released":"2026-12-16T20:00:00.000Z"}"#.utf8))
        XCTAssertNil(NextEpisode.after("s:1:1", in: [first, tonight], today: "2026-12-23T09:00:00Z"))
        XCTAssertEqual(NextEpisode.after("s:1:1", in: [first, tonight], today: "2026-12-23T21:00:00Z")?.id, "s:1:2")
    }
}
