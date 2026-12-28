import XCTest

@testable import MusicOrganizerKit

/// A child's ratings on the films and series that are here already (2026-12-24).
final class ChildsProfileTests: XCTestCase {
    private let movies = URL(fileURLWithPath: "/Films")

    private func title(_ id: String, _ type: String = "movie") -> MediaItem {
        MediaItem(id: id, type: type, name: id, poster: nil, posterShape: "poster", year: nil, rating: nil, genres: [])
    }

    private let rules = TitleRules(ratings: ["G", "PG"])
    private let facts = [
        "tt1": TitleFacts(id: "tt1", language: "en", rating: "G"),
        "tt2": TitleFacts(id: "tt2", language: "en", rating: "R18+"),
        "tt3": TitleFacts(id: "tt3", language: "en", rating: nil),
    ]

    private func decide(_ item: MediaItem) -> TitleRules.Decision {
        rules.decide(facts[item.id], languageToo: false)
    }

    func testOnlyWhatItsRatingsAllowIsShownAndTheRestIsCounted() {
        // One allowed, one rated otherwise, one with no rating known, one no plugin knows, one still asked.
        let all: [MediaItem?] = [title("tt1"), title("tt2"), title("tt3"), nil, title(""), title("tt4")]
        let sifted = Sifted(all, title: { $0 }, decide: decide)
        XCTAssertEqual(sifted.shown.map { $0?.id }, ["tt1"])
        XCTAssertEqual(sifted.left, 4)
        XCTAssertTrue(sifted.waiting, "tt4 isn't shown while it's asked about, nor counted")
        XCTAssertNil(sifted.emptyNote(needsKey: nil), "something is shown")
        XCTAssertEqual(sifted.unshown.map(\.id), ["tt2", "tt3", "tt4"], "those a reason is looked for")
        XCTAssertEqual(Sifted(shown: all).shown.count, 6, "anyone else's profile")
    }

    func testAnEmptyRowSaysWhy() {
        func note(_ ids: [String], key: String? = nil, trouble: String? = nil) -> String? {
            Sifted(ids.map { title($0) }, title: { $0 }, decide: decide).emptyNote(needsKey: key, trouble: trouble)
        }
        // TMDB couldn't say what they're rated (2026-12-28): said, while it's asked and after.
        XCTAssertEqual(note(["tt4"], trouble: "TMDB is away."), "TMDB is away.")
        XCTAssertEqual(note(["tt2"], trouble: "TMDB is away."), TitleRules.unknown("TMDB is away."))
        XCTAssertEqual(note(["tt2"], key: "Needs a key.", trouble: "TMDB is away."), "Needs a key.")
        XCTAssertNil(note([]), "the row's own words")
        XCTAssertEqual(note(["tt2"]), "Nothing here is rated for this profile.")
        XCTAssertEqual(note(["tt2", "tt4"]), "Looking…")
        XCTAssertEqual(note(["tt2"], key: "Needs a key."), "Needs a key.")
        XCTAssertNil(note([], key: "Needs a key."))
    }

    func testTheShelfIsSiftedAndSaysHowManyNeverWhich() {
        var titles = KeptTitles()
        titles.note(title("tt1"), for: "film:a good film", sure: true)
        titles.note(title("tt2"), for: "film:a bad film", sure: true)
        func file(_ path: String) -> VideoFiles.File {
            VideoFiles.File(url: movies.appendingPathComponent(path), bytes: 1, added: Date(timeIntervalSince1970: 0))
        }
        let shelf = KeptShelf(
            ["A Good Film.mp4", "A Bad Film.mp4", "Unknown.mp4", "Series/Show/Season 1/Show S01E01.mp4"]
                .map { KeptFile(file($0), in: movies) }, titles: titles)
        let (shown, left, waiting) = shelf.sifted(decide)
        XCTAssertEqual(shown.all.map(\.item?.id), ["tt1"])
        XCTAssertEqual(left, 3)
        XCTAssertFalse(waiting)
        XCTAssertEqual(shelf.all.count, 4, "nothing is taken from the shelf itself")
        XCTAssertEqual(ChildsProfile.leftOut(left), "3 more aren't shown in this profile.")
        XCTAssertEqual(ChildsProfile.leftOut(1), "1 more isn't shown in this profile.")
        XCTAssertNil(ChildsProfile.leftOut(0))
    }

    func testFilmsOnOtherDevicesAreByTheSameRule() {
        func waiting(_ kind: String, _ item: String?) -> DeviceFilms.Waiting {
            DeviceFilms.Waiting(
                kind: kind, film: DeviceFilms.Film(id: item ?? "none", title: "A", size: 1, item: item), from: [])
        }
        let groups = [
            (kind: "tablet", films: [waiting("tablet", "tt1"), waiting("tablet", "tt2"), waiting("tablet", nil)]),
            (kind: "TV", films: [waiting("TV", "tt2")]),
        ]
        let sifted = DeviceFilms.sifted(groups, decide)
        XCTAssertEqual(sifted.groups.map(\.kind), ["tablet"], "a device with nothing to show isn't named")
        XCTAssertEqual(sifted.groups.first?.films.map(\.film.id), ["tt1"])
        XCTAssertEqual(sifted.left, 3)
        XCTAssertFalse(sifted.waiting)
    }

    func testWithNoKeyNothingIsShown() {
        let none = TitleRules.of(language: "", ratings: ["G"], key: false)
        let sifted = Sifted([title("tt1")], title: { $0 }, decide: { _ in none.decide(nil, languageToo: false) })
        XCTAssertTrue(sifted.shown.isEmpty)
        XCTAssertEqual(sifted.emptyNote(needsKey: none.needsKey), none.needsKey)
    }
}
