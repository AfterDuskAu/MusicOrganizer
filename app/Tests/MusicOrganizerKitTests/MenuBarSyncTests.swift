import XCTest

@testable import MusicOrganizerKit

/// The bear in the menu bar (the owner, 2026-11-30: "even with the bear media mac closed, it
/// will still sync last watched, watched time from other devices"): when closing leaves it
/// there, and what its menu says.
final class MenuBarSyncTests: XCTestCase {
    func testClosingLeavesTheBearOnlyWithTheSwitchOnAndTheLibraryShared() {
        XCTAssertTrue(MenuBarSync.staysWhenClosed(switchOn: true, sharing: true))
        // Nothing to sync: closing quits, as before.
        XCTAssertFalse(MenuBarSync.staysWhenClosed(switchOn: true, sharing: false))
        XCTAssertFalse(MenuBarSync.staysWhenClosed(switchOn: false, sharing: true))
        XCTAssertFalse(MenuBarSync.staysWhenClosed(switchOn: false, sharing: false))
    }

    func testMacOSStartsItAtLoginOnlyWithBothSwitchesOnAndTheLibraryShared() {
        XCTAssertTrue(MenuBarSync.startsAtLogin(switchOn: true, atLoginOn: true, sharing: true))
        XCTAssertFalse(MenuBarSync.startsAtLogin(switchOn: true, atLoginOn: false, sharing: true))
        // No bear to start: the second switch does nothing without the first, or with nothing shared.
        XCTAssertFalse(MenuBarSync.startsAtLogin(switchOn: false, atLoginOn: true, sharing: true))
        XCTAssertFalse(MenuBarSync.startsAtLogin(switchOn: true, atLoginOn: true, sharing: false))
    }

    func testWhatAStartDoes() {
        // The owner's start is the window, whatever the switches say.
        XCTAssertEqual(MenuBarSync.launch(atLogin: false, startsAtLogin: true, anotherRunning: false), .window)
        XCTAssertEqual(MenuBarSync.launch(atLogin: false, startsAtLogin: false, anotherRunning: true), .window)
        // macOS's, at login: the bear alone.
        XCTAssertEqual(MenuBarSync.launch(atLogin: true, startsAtLogin: true, anotherRunning: false), .menuBar)
        // Bear Media is open already (macOS starts the agent as it's added, too): this copy goes.
        XCTAssertEqual(MenuBarSync.launch(atLogin: true, startsAtLogin: true, anotherRunning: true), .quit)
        // Switched off since: it goes, and the window never shows.
        XCTAssertEqual(MenuBarSync.launch(atLogin: true, startsAtLogin: false, anotherRunning: false), .quit)
    }

    func testTheMenusFirstLine() {
        XCTAssertEqual(MenuBarSync.heading(nil), "Bear Media is starting…")
        // The engine stopped, or the library didn't open: said, not "starting…" for good.
        XCTAssertEqual(MenuBarSync.heading(nil, stopped: true), "Syncing has stopped")
        XCTAssertEqual(MenuBarSync.heading(SharingStatus(on: true), stopped: true), "Syncing has stopped")
        XCTAssertEqual(MenuBarSync.heading(SharingStatus(on: false)), "Syncing is off")
        XCTAssertEqual(MenuBarSync.heading(SharingStatus(on: true)), "Syncing: no device paired yet")
        let tablet = SharingStatus.Device(id: "d_1", device: "iPad")
        let tv = SharingStatus.Device(id: "d_2", device: "Android TV")
        XCTAssertEqual(MenuBarSync.heading(SharingStatus(on: true, devices: [tablet])), "Syncing with your iPad")
        XCTAssertEqual(MenuBarSync.heading(SharingStatus(on: true, devices: [tablet, tv])), "Syncing with 2 devices")
    }

    func testEachDeviceSyncedLastFirstWithWhenItLastSynced() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_GB")
        let now = ISO8601DateFormatter().date(from: "2026-11-30T12:00:00Z")!
        let status = SharingStatus(
            on: true,
            devices: [
                .init(id: "d_1", device: "iPhone"),
                .init(id: "d_2", device: "iPad", lastSynced: "2026-11-29T21:15:00Z"),
                .init(id: "d_3", device: "Android TV", lastSynced: "2026-11-30T10:42:00Z"),
                .init(id: "d_4", device: "Android", lastSynced: "2026-11-04T18:05:00Z"),
            ])
        XCTAssertEqual(
            MenuBarSync.devices(status, now: now, calendar: calendar, locale: locale),
            [
                "Android TV · synced 10:42",
                "iPad · synced yesterday at 21:15",
                "Android · synced 4 Nov at 18:05",
                "iPhone · not synced yet",
            ])
        // Sharing off, or not known yet: no lines.
        XCTAssertEqual(MenuBarSync.devices(SharingStatus(on: false, devices: status.devices), now: now), [])
        XCTAssertEqual(MenuBarSync.devices(nil, now: now), [])
    }

    func testWithTheWindowAwayItTriesAgainLessAndLessOften() {
        XCTAssertEqual((0..<6).map { MenuBarSync.retryWait(after: $0) }, [30, 120, 600, 1800, 1800, 1800])
    }

    /// A rebuilt app adds its login item again (2026-12-04: macOS holds the agent to the build
    /// that added it, and killed the rebuilt one at login).
    func testTheLoginItemIsKeptToTheBuildThatsHere() {
        func step(
            _ wanted: Bool, _ status: MenuBarSync.LoginItemStatus, atLogin: Bool = false,
            addedBy: String? = "a1", thisBuild: String? = "a1"
        ) -> MenuBarSync.LoginItemStep {
            MenuBarSync.loginItemStep(
                wanted: wanted, status: status, atLogin: atLogin, addedBy: addedBy, thisBuild: thisBuild)
        }
        XCTAssertEqual(step(true, .enabled), .leave)  // added by this build
        XCTAssertEqual(step(true, .enabled, thisBuild: "b2"), .addAgain)  // by another
        XCTAssertEqual(step(true, .enabled, addedBy: nil), .addAgain)  // before this was noted
        XCTAssertEqual(step(true, .enabled, thisBuild: nil), .leave)  // this build can't be read
        XCTAssertEqual(step(true, .enabled, atLogin: true, thisBuild: "b2"), .leave)  // the agent's own copy
        XCTAssertEqual(step(true, .requiresApproval, thisBuild: "b2"), .leave)  // the owner's in System Settings
        XCTAssertEqual(step(true, .notRegistered), .add)
        XCTAssertEqual(step(true, .notFound), .add)
        XCTAssertEqual(step(false, .enabled), .takeOut)
        XCTAssertEqual(step(false, .requiresApproval), .takeOut)
        XCTAssertEqual(step(false, .enabled, atLogin: true), .leave)
        XCTAssertEqual(step(false, .notRegistered), .leave)
        // Which build added it is the computer's: a profile switched to doesn't bring back its own.
        XCTAssertFalse(ProfileSettings.belongsToProfile(MenuBarSync.addedByKey))
    }
}
