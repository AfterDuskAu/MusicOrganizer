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

    func testTheMenusFirstLine() {
        XCTAssertEqual(MenuBarSync.heading(nil), "Bear Media is starting…")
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
}
