import Foundation
import XCTest

@testable import MusicOrganizerKit

final class FilmMemoryTests: XCTestCase {
    func testAFilmOnThisMacOrFromATorrentIsHeldLessThanOneFromTheWeb() {
        let torrent = URL(string: "http://127.0.0.1:52100/film/ab12/0")!
        let file = URL(fileURLWithPath: "/Users/someone/Movies/Film (2020).mkv")
        let web = URL(string: "https://films.example/film.m3u8")!
        XCTAssertEqual(FilmMemory.options(for: torrent).map(\.1), ["64MiB", "16MiB"])
        XCTAssertEqual(FilmMemory.options(for: file).map(\.0), ["demuxer-max-bytes", "demuxer-max-back-bytes"])
        XCTAssertTrue(FilmMemory.options(for: web).isEmpty)
    }

    func testCoverCopiesNotReadInNinetyDaysAreClearedOnceAMonth() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let day: TimeInterval = 86_400
        let old = URL(fileURLWithPath: "/tmp/covers/old.jpg")
        let fresh = URL(fileURLWithPath: "/tmp/covers/fresh.jpg")
        XCTAssertEqual(
            CoverCopies.toClear([(old, now - 91 * day), (fresh, now - 89 * day)], now: now), [old])
        XCTAssertTrue(CoverCopies.isDue(lastCleared: nil, now: now))
        XCTAssertFalse(CoverCopies.isDue(lastCleared: now - 29 * day, now: now))
        XCTAssertTrue(CoverCopies.isDue(lastCleared: now - 30 * day, now: now))
        // A copy read is marked at most once a month.
        XCTAssertFalse(CoverCopies.isToMark(modified: now - 10 * day, now: now))
        XCTAssertTrue(CoverCopies.isToMark(modified: now - 31 * day, now: now))
    }

    func testConvertingNotesFollowWhatTheEngineSays() {
        let a = "/m/A.mkv", b = "/m/B.avi", c = "/m/C.mkv", other = "/m/D.mkv"
        let old = [a: FilmConversion.note(progress: 0.4), b: FilmConversion.waitingNote, c: "Converting… 10%", other: "Plays on phones and tablets already"]
        // A has finished, B is under way, C was stopped (the engine knows nothing of it now).
        let said = FilmConversion(
            converting: .init(path: b, progress: 0.25, remakesPicture: false), waiting: [],
            last: .init(path: a, saved: "/m/A.mp4", error: nil, stopped: nil, leftOutSubtitles: nil))
        let notes = said.notes(over: old)
        XCTAssertEqual(notes[a], FilmConversion.convertedNote)
        XCTAssertEqual(notes[b], "Converting… 25%")
        XCTAssertNil(notes[c])
        XCTAssertEqual(notes[other], "Plays on phones and tablets already")
        XCTAssertTrue(said.isGoing)
        // B stopped by the owner: no note, and nothing going.
        let stopped = FilmConversion(converting: nil, waiting: [], last: .init(path: b, saved: nil, error: nil, stopped: true, leftOutSubtitles: nil))
        // One whose subtitles are pictures says it hasn't got them (2026-12-29).
        let without = FilmConversion(
            converting: nil, waiting: [],
            last: .init(path: b, saved: "/m/B.mp4", error: nil, stopped: nil, leftOutSubtitles: true))
        XCTAssertEqual(without.notes(over: [b: "Converting… 99%"])[b], FilmConversion.withoutSubtitlesNote)
        XCTAssertFalse(FilmConversion.isUnderWay(FilmConversion.withoutSubtitlesNote))
        XCTAssertNil(stopped.notes(over: notes)[b])
        XCTAssertFalse(stopped.isGoing)
        XCTAssertTrue(FilmConversion.isUnderWay(FilmConversion.waitingNote))
        XCTAssertFalse(FilmConversion.isUnderWay(FilmConversion.convertedNote))
        // The engine stopped: only what had ended is still said.
        XCTAssertEqual(
            FilmConversion.cutOff([a: FilmConversion.convertedNote, b: "Converting… 25%", c: FilmConversion.waitingNote]),
            [a: FilmConversion.convertedNote])
    }

    func testTryAgainOnAPluginAddressThatRanOutTakesTheSameQualityAskedAgain() throws {
        let film = MediaItem(id: "tt0000001", type: "movie", name: "Made-up Film", poster: nil, posterShape: "poster", year: "2020", rating: nil, genres: [])
        let old = try JSONDecoder().decode(
            MediaStream.self, from: Data(#"{"kind":"url","url":"https://cdn.example/a?t=1","quality":"1080p","size":900,"trackers":[]}"#.utf8))
        let keep = try XCTUnwrap(PendingKeeps.Keep(old, of: film))
        XCTAssertTrue(keep.canAskAgain)
        XCTAssertTrue(PendingKeeps.Keep.hasRunOut("cdn.example answered with an error (HTTP 403)."))
        XCTAssertFalse(PendingKeeps.Keep.hasRunOut("The connection was cut."))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let answer = try decoder.decode(
            StreamsAnswer.self,
            from: Data(#"""
                {"sources":[{"addon_id":"p","addon":"P","streams":[
                  {"kind":"url","url":"https://cdn.example/b720","quality":"720p","size":500,"trackers":[]},
                  {"kind":"url","url":"https://cdn.example/a?t=2","quality":"1080p","size":900,"trackers":[]}]}],
                 "problems":[]}
                """#.utf8))
        let renewed = try XCTUnwrap(keep.renewed(by: answer))
        XCTAssertEqual(renewed.url, "https://cdn.example/a?t=2")
        XCTAssertEqual(renewed.title, keep.title)
        XCTAssertEqual(renewed.wayQuality, "1080p")
        // The same address again isn't a new one.
        XCTAssertNil(renewed.renewed(by: answer))
        // The same plugin's first, when another has that quality too.
        let both = try decoder.decode(
            StreamsAnswer.self,
            from: Data(#"""
                {"sources":[{"addon_id":"q","addon":"Q","streams":[
                  {"kind":"url","url":"https://other.example/x","quality":"1080p","size":900,"trackers":[]}]},
                 {"addon_id":"p","addon":"P","streams":[
                  {"kind":"url","url":"https://cdn.example/a?t=3","quality":"1080p","size":800,"trackers":[]}]}],
                 "problems":[]}
                """#.utf8))
        XCTAssertEqual(keep.fromAddon("p").renewed(by: both)?.url, "https://cdn.example/a?t=3")
        XCTAssertEqual(keep.renewed(by: both)?.url, "https://other.example/x")  // no plugin known: the size
    }
}
