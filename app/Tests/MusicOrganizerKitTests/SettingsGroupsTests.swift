import XCTest

@testable import MusicOrganizerKit

/// The Settings page's groups, and the one row Paste a List takes at the bottom of it.
final class SettingsGroupsTests: XCTestCase {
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
