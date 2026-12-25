import XCTest

@testable import MusicOrganizerKit

/// The Settings page's groups, and the one row Paste a List takes at the bottom of it.
final class SettingsGroupsTests: XCTestCase {
    /// Settings made anew goes back to where it was (2026-12-25): the part is put so that the same
    /// point of it is at the same point of the window, however far down that was.
    func testWhereSettingsWasIsFoundAgain() throws {
        func top(of spot: SettingsSpot, height: CGFloat, room: CGFloat) -> CGFloat {
            spot.share * room - spot.share * height  // where scrolling to that point puts the part
        }
        // Part way down Downloads.
        let middle = try XCTUnwrap(SettingsSpot(spans: ["downloads": -900...1400, "plugins": -1700 ... -1600], room: 650))
        XCTAssertEqual(middle.part, "downloads")
        XCTAssertEqual(top(of: middle, height: 2300, room: 650), -900, accuracy: 0.01)
        // Past its end, with the next group in sight under it.
        let end = try XCTUnwrap(SettingsSpot(spans: ["downloads": -1800...500, "sharing": 560...1400], room: 650))
        XCTAssertEqual(end.part, "downloads")
        XCTAssertEqual(top(of: end, height: 2300, room: 650), -1800, accuracy: 0.01)
        // A short part, part way down.
        let short = try XCTUnwrap(SettingsSpot(spans: ["tmdb": 120...420, "downloads": 480...2780], room: 650))
        XCTAssertEqual(short.part, "tmdb")
        XCTAssertEqual(top(of: short, height: 300, room: 650), 120, accuracy: 0.01)
        // There again, give or take a line; not at the top of the part.
        func at(_ top: CGFloat) -> SettingsSpot? { SettingsSpot(spans: ["downloads": top...(top + 2300)], room: 650) }
        XCTAssertTrue(try XCTUnwrap(at(-1795)).isNear(end))
        XCTAssertTrue(try XCTUnwrap(at(-905)).isNear(middle))
        XCTAssertFalse(try XCTUnwrap(at(-1650)).isNear(middle))
        XCTAssertFalse(try XCTUnwrap(at(38)).isNear(end))
        XCTAssertFalse(short.isNear(end))
        // One as tall as the window can't say where it is; its neighbour does.
        XCTAssertEqual(SettingsSpot(spans: ["tmdb": -100...550, "downloads": 610...2910], room: 650)?.part, "downloads")
        XCTAssertNil(SettingsSpot(spans: [:], room: 650))
        XCTAssertNil(SettingsSpot(spans: ["tmdb": 0...300], room: 0))
    }

    /// The owner, 2026-12-24: the big boxes "should be at the bottom, and not taking up so much
    /// space right at the top".
    func testPasteAListIsTheLastThingInSettings() throws {
        XCTAssertEqual(SettingsGroup.all.map(\.title), ["Profile", "Player", "Plugins", "Sync", "General"])
        let last = try XCTUnwrap(SettingsGroup.all.last?.parts.last)
        XCTAssertEqual(last.id, "paste")
        XCTAssertNil(last.title, "it's one row, with no heading over it")
        XCTAssertEqual(SettingsGroup.all.flatMap(\.parts).filter { $0.id == "paste" }.count, 1)
        XCTAssertEqual(SettingsGroup.of("paste"), "general")
    }

    func testEveryNameAskedForLeadsSomewhere() {
        let ids = SettingsGroup.all.flatMap { [$0.id] + $0.parts.map(\.id) }
        XCTAssertEqual(Set(ids).count, ids.count, "each is one place on the page")
        for id in ids { XCTAssertEqual(SettingsGroup.anchor(for: id), id) }
        XCTAssertEqual(SettingsGroup.anchor(for: "privacy"), "legal")
        XCTAssertEqual(SettingsGroup.anchor(for: "terms"), "legal")
        XCTAssertEqual(SettingsGroup.anchor(for: "nothing of the kind"), "profile")
        XCTAssertNil(SettingsGroup.of("nothing of the kind"))
    }

    /// The closed row says what's under way in the cards under it.
    func testTheClosedRowSaysWhatIsUnderWay() {
        let nothing = PasteProgress()
        let looking = PasteProgress(looking: true, done: 8, of: 50)
        let adding = PasteProgress(adding: true, done: 12, of: 40)
        XCTAssertNil(PasteProgress.said([nothing, nothing]))
        XCTAssertEqual(PasteProgress.said([adding, nothing]), "Adding… 12 of 40")
        XCTAssertEqual(PasteProgress.said([nothing, looking]), "Looking… 8 of 50")
        XCTAssertEqual(PasteProgress.said([looking, adding]), "Adding… 12 of 40", "what's being added comes first")
        XCTAssertNil(PasteProgress(done: 40, of: 40).said, "done: nothing is under way")
    }
}
