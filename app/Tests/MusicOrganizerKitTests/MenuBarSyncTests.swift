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
        XCTAssertEqual(MenuBarSync.heading(nil, failed: true), "Syncing couldn't start: see Sync Settings")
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
    func testTheLoginFileNamesThisCopysProgram() throws {
        let program = "/Users/someone/Apps/Bear Media.app/Contents/MacOS/MusicOrganizer"
        let data = try XCTUnwrap(MenuBarSync.loginAgentData(program: program, appId: "org.example.app"))
        let agent = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(agent["Label"] as? String, MenuBarSync.loginLabel)
        XCTAssertEqual(agent["ProgramArguments"] as? [String], [program, MenuBarSync.loginArgument])
        XCTAssertEqual(agent["AssociatedBundleIdentifiers"] as? [String], ["org.example.app"])
        XCTAssertEqual(agent["RunAtLoad"] as? Bool, true)
        XCTAssertNil(agent["KeepAlive"])  // started once at login, never again by macOS
        XCTAssertNil(agent["BundleProgram"])  // a full path: nothing ties it to one build
        XCTAssertEqual(MenuBarSync.loginFile, "\(MenuBarSync.loginLabel).plist")
        XCTAssertNotEqual(MenuBarSync.loginLabel + ".plist", MenuBarSync.agentPlist)  // never the old agent's
    }

    func testTheLoginFileIsKeptInStepWithTheSwitches() {
        let id = "org.example.app"
        let here = "/Applications/Bear Media.app/Contents/MacOS/MusicOrganizer"
        let same = MenuBarSync.loginAgentData(program: here, appId: id)
        let moved = MenuBarSync.loginAgentData(program: "/Users/x/Bear Media.app/Contents/MacOS/MusicOrganizer", appId: id)
        func step(_ wanted: Bool, atLogin: Bool = false, _ existing: Data?, _ program: String? = here)
            -> MenuBarSync.LoginFileStep
        {
            MenuBarSync.loginFileStep(wanted: wanted, atLogin: atLogin, existing: existing, program: program, appId: id)
        }
        XCTAssertEqual(step(true, nil), .write)
        XCTAssertEqual(step(true, same), .leave)  // as it should be: not written again
        XCTAssertEqual(step(true, moved), .write)  // the app was moved: it names this copy now
        XCTAssertEqual(step(true, Data("not a plist".utf8)), .write)
        XCTAssertEqual(step(true, nil, nil), .leave)  // nowhere lasting to name
        XCTAssertEqual(step(true, moved, nil), .leave)
        XCTAssertEqual(step(false, same), .remove)
        XCTAssertEqual(step(false, nil), .leave)
        // The copy macOS started at login changes nothing.
        XCTAssertEqual(step(true, atLogin: true, nil), .leave)
        XCTAssertEqual(step(false, atLogin: true, same), .leave)
    }

    func testOnlyALastingProgramIsNamed() {
        let path = "/Applications/Bear Media.app/Contents/MacOS/MusicOrganizer"
        XCTAssertEqual(MenuBarSync.lastingProgram(path), path)
        XCTAssertNil(MenuBarSync.lastingProgram(
            "/private/var/folders/ab/T/AppTranslocation/1234/d/Bear Media.app/Contents/MacOS/MusicOrganizer"))
        XCTAssertNil(MenuBarSync.lastingProgram(nil))
        XCTAssertNil(MenuBarSync.lastingProgram(""))
    }

    func testTheMainWindowIsMadeOnlyWhenItsMissing() {
        func missing(
            unseen: Bool = false, showing: Bool = false, inMenuBar: Bool = false, hidden: Bool = false
        ) -> Bool {
            MenuBarSync.mainWindowMissing(
                unseen: unseen, windowShowing: showing, inMenuBar: inMenuBar, hidden: hidden)
        }
        // 8 Dec: only the bear, no window. And one asked for at a start at login that didn't come.
        XCTAssertTrue(missing())
        XCTAssertFalse(missing(showing: true))
        XCTAssertFalse(missing(unseen: true))
        // The owner closed it to the menu bar, or macOS started it there at login.
        XCTAssertFalse(missing(inMenuBar: true))
        XCTAssertFalse(missing(hidden: true))  // or hid the app
        XCTAssertGreaterThan(MenuBarSync.mainWindowCheckDelay, 1)
    }

    /// At login the window SwiftUI makes is put away; one the owner asked for first is shown, and one
    /// made anew later is.
    func testAtLoginOnlyAWindowNobodyAskedForIsPutAway() {
        XCTAssertTrue(MenuBarSync.putsNewWindowAway(doneAlready: false, inMenuBar: true))
        XCTAssertFalse(MenuBarSync.putsNewWindowAway(doneAlready: false, inMenuBar: false))
        XCTAssertFalse(MenuBarSync.putsNewWindowAway(doneAlready: true, inMenuBar: true))
    }

    /// Closed while macOS was still taking the window into full screen: asked out of it once more, then
    /// the closing is given up; never asked again once macOS has begun, nor for one that's out.
    func testAWindowStuckInFullScreenIsAskedOutOnceMoreThenLeft() {
        func step(full: Bool = true, leaving: Bool = false, again: Bool = false) -> MenuBarSync.LeavingStep {
            MenuBarSync.leavingStep(stillFull: full, leaving: leaving, askedAgain: again)
        }
        XCTAssertEqual(step(), .askAgain)
        XCTAssertEqual(step(again: true), .giveUp)
        XCTAssertEqual(step(leaving: true), .wait)
        XCTAssertEqual(step(leaving: true, again: true), .wait)
        XCTAssertEqual(step(full: false), .wait)
        XCTAssertEqual(step(full: false, again: true), .wait)
    }

    func testTheBearTakenOutByHandIsTheSwitchAndQuitsWithTheWindowAway() {
        XCTAssertEqual(MenuBarSync.bearTakenOut(stays: true, unseen: false, inMenuBar: false), .switchedOff)
        // With no bear and no window there'd be nothing left to see of it.
        XCTAssertEqual(MenuBarSync.bearTakenOut(stays: true, unseen: false, inMenuBar: true), .switchedOffAndQuits)
        // It went because the switch was turned off, or nothing is shared: nothing more to do.
        XCTAssertEqual(MenuBarSync.bearTakenOut(stays: false, unseen: false, inMenuBar: true), .nothing)
        XCTAssertEqual(MenuBarSync.bearTakenOut(stays: true, unseen: true, inMenuBar: true), .nothing)
    }

    /// macOS counts how often it's told not to open the app again at login, so it's told once each way,
    /// and only by the built app.
    func testMacOSIsToldNotToOpenItAgainAtLoginOnceEachWay() {
        func told(_ wanted: Bool, built: Bool = true, already: Bool) -> Bool? {
            MenuBarSync.tellsNotToReopen(wanted: wanted, builtApp: built, isTold: already)
        }
        XCTAssertEqual(told(true, already: false), true)
        XCTAssertNil(told(true, already: true))
        XCTAssertEqual(told(false, already: true), false)
        XCTAssertNil(told(false, already: false))
        XCTAssertNil(told(true, built: false, already: false))  // the unseen copy, or `swift run`
    }

    func testTheOldAgentIsTakenOutByTheOwnersStartOnly() {
        XCTAssertTrue(MenuBarSync.oldAgentGoes(status: .enabled, atLogin: false))
        XCTAssertTrue(MenuBarSync.oldAgentGoes(status: .requiresApproval, atLogin: false))
        XCTAssertFalse(MenuBarSync.oldAgentGoes(status: .notRegistered, atLogin: false))
        XCTAssertFalse(MenuBarSync.oldAgentGoes(status: .notFound, atLogin: false))
        XCTAssertFalse(MenuBarSync.oldAgentGoes(status: .enabled, atLogin: true))
        // Which build added it was the computer's: a profile switched to doesn't bring back its own.
        XCTAssertFalse(ProfileSettings.belongsToProfile(MenuBarSync.addedByKey))
    }

    func testItSaysWhenThisProfileHasSyncingOffAndOthersHaveItOn() {
        XCTAssertNil(MenuBarSync.offHere(othersOn: []))
        XCTAssertEqual(
            MenuBarSync.offHere(othersOn: ["D"]),
            "Syncing is off in this profile, so no device syncs while it's open. D has it on.")
        XCTAssertEqual(
            MenuBarSync.offHere(othersOn: ["D", "C", "Kids"]),
            "Syncing is off in this profile, so no device syncs while it's open. D, C and Kids have it on.")
    }

    func testProfilesStillToBeForgottenAreTheComputers() {
        XCTAssertFalse(ProfileSettings.belongsToProfile(ProfileSettings.profilesToForgetKey))
    }
}
