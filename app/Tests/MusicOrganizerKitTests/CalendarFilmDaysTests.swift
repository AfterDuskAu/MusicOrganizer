import XCTest

@testable import MusicOrganizerKit

/// The Watchlist's films on the calendar (the owner's yes, 2026-12-23): on their first days in
/// Australia's cinemas and at home, from TMDB.
final class CalendarFilmDaysTests: XCTestCase {
    private func film(_ id: String, _ year: String?, _ type: String = "movie") -> MediaItem {
        MediaItem(
            id: id, type: type, name: "Film \(id)", poster: "p-\(id)", posterShape: "poster", year: year, rating: nil,
            genres: [])
    }

    func testOnlyFilmsOfTheYearsEitherSideOrWithNoYearAreAskedAbout() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-23T10:00:00Z"))
        let asked = ReleaseDays.wanted(
            [film("a", "2026"), film("b", "2027"), film("c", "2025"), film("d", nil), film("e", "2028"),
             film("f", "2024"), film("s", "2026", "series"), film("a", "2026")],  // fmt: skip
            now: now, in: utc)
        XCTAssertEqual(asked.map(\.id), ["a", "b", "c", "d"])
        // On New Year's Day the films of the year before are still there: many are only just coming out at home.
        let newYear = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-01T00:30:00Z"))
        XCTAssertEqual(ReleaseDays.wanted([film("a", "2026"), film("c", "2025")], now: newYear, in: utc).map(\.id), ["a"])
    }

    func testEachFilmIsOnItsDaysInCinemasAndAtHomeAndABadDayIsLeftOut() {
        let days = [
            "a": ReleaseDays(cinema: "2026-12-26", home: "2027-03-03"),
            "b": ReleaseDays(cinema: nil, home: "2027-01-10"),
            "c": ReleaseDays(cinema: "26/12/2026", home: nil),
        ]
        let entries = CalendarEntry.filmDays([film("a", "2026"), film("b", "2027"), film("c", nil), film("d", nil)], days: days)
        XCTAssertEqual(entries.map(\.day), ["2026-12-26", "2027-03-03", "2027-01-10"])
        XCTAssertEqual(entries.map(\.detail), ["In cinemas", "At home", "At home"])
        XCTAssertEqual(entries.first?.film?.id, "a")
        XCTAssertEqual(entries.first?.picture, "p-a")
        XCTAssertEqual(Set(entries.map(\.id)).count, 3)
    }

    func testTheEnginesAnswerIsRead() throws {
        let text = #"{"facts":[{"id":"tt1","language":null,"rating":null,"days":{"cinema":"2026-12-26"}},{"id":"tt2","language":null,"rating":null}]}"#
        let said = try JSONDecoder().decode(ReleaseDays.Answer.self, from: Data(text.utf8))
        XCTAssertEqual(said.facts.first?.days, ReleaseDays(cinema: "2026-12-26", home: nil))
        XCTAssertNil(said.facts.last?.days)  // an engine from before
    }
}
