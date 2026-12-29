import Foundation

/// Bear Media in the menu bar (the owner, 2026-11-30: "an icon in the top right corner of the
/// mac, that even with the bear media mac closed, it will still sync last watched, watched time
/// from other devices without having the bear media app open"). Closed with the bear there, the
/// app keeps running without its window or its Dock icon, so the engine keeps sharing and the
/// app keeps adding up what paired devices send, and handing it to the others, as it does with
/// its window open. What the bear's menu says, and when closing leaves it there.
public enum MenuBarSync {
    /// Settings → Sync's switch: on as standard.
    public static let key = "keepSyncingInMenuBar"

    /// Whether closing Bear Media (its red button, ⌘W, ⌘Q) leaves the bear in the menu bar,
    /// rather than quitting as before: only with the switch on and the library being shared,
    /// since there's nothing else for it to do there.
    public static func staysWhenClosed(switchOn: Bool, sharing: Bool) -> Bool {
        switchOn && sharing
    }

    // MARK: starting with the Mac (2026-11-30)

    /// Settings → Sync's second switch (the owner, the same day: "bear media the whole app
    /// shouldnt start on startup, but the menu bar, should so that it syncs no matter what"):
    /// when the Mac starts, Bear Media starts in the menu bar alone, its window closed. On as
    /// standard.
    public static let atLoginKey = "startInMenuBarAtLogin"
    /// The word the app is started with at login, so it knows the start is macOS's and not the
    /// owner's.
    public static let loginArgument = "--menu-bar-at-login"
    /// For the uninstaller: the app takes itself out of what macOS starts at login, and stops.
    public static let forgetArgument = "--forget-login-start"

    /// Whether macOS is to start Bear Media in the menu bar at login: both switches on and the
    /// library shared. Otherwise there's nothing for it to do there.
    public static func startsAtLogin(switchOn: Bool, atLoginOn: Bool, sharing: Bool) -> Bool {
        staysWhenClosed(switchOn: switchOn, sharing: sharing) && atLoginOn
    }

    // MARK: the login file (2026-12-07)

    /// What macOS runs at login: a plain launchd file the app keeps in the owner's own
    /// `~/Library/LaunchAgents`, naming this copy's program by its full path and starting it
    /// with `loginArgument`. macOS holds such a file to nothing but that path, so a rebuilt app
    /// starts at login as the one before it did. (From 2026-11-30 it was an agent inside the
    /// app, added through macOS's `SMAppService`; with no team behind the owner's certificate,
    /// macOS held that agent to the fingerprint of the build that first added it, and killed
    /// every later build's copy at login, "Launch Constraint Violation". Taking it out and adding
    /// it again, 2026-12-04, freed it only from the next login, and macOS killed the copy it
    /// starts as an agent is added, leaving a crash report, at every rebuild: tried on the
    /// owner's Mac on 7 and 8 December.)
    public static let loginLabel = "org.musicorganizer.app.menubar-at-login"
    public static var loginFile: String { "\(loginLabel).plist" }

    /// The login file's contents, for the program at `program` of the app `appId`.
    public static func loginAgent(program: String, appId: String) -> [String: Any] {
        [
            "Label": loginLabel,
            "ProgramArguments": [program, loginArgument],
            // So macOS's Login Items list it as Bear Media, with its icon.
            "AssociatedBundleIdentifiers": [appId],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
        ]
    }

    public static func loginAgentData(program: String, appId: String) -> Data? {
        try? PropertyListSerialization.data(
            fromPropertyList: loginAgent(program: program, appId: appId), format: .xml, options: 0)
    }

    /// The program a login file can name: this copy's own, unless macOS is running it from a
    /// place of its own making that's gone once it quits (an app opened from where it was
    /// unzipped, before it's moved: "App Translocation").
    public static func lastingProgram(_ path: String?) -> String? {
        guard let path, !path.isEmpty, !path.contains("/AppTranslocation/") else { return nil }
        return path
    }

    /// What to do with the login file, as the app starts and whenever the switches change.
    public enum LoginFileStep: Equatable, Sendable {
        case leave, write, remove
    }

    /// `existing`: the file as it is (nil: there's none); `program`: what it's to name
    /// (`lastingProgram`; nil: nothing lasting, so whatever's there is left). Never by the copy
    /// macOS started at login (`atLogin`): it changes nothing of what started it.
    public static func loginFileStep(
        wanted: Bool, atLogin: Bool, existing: Data?, program: String?, appId: String
    ) -> LoginFileStep {
        guard !atLogin else { return .leave }
        guard wanted else { return existing == nil ? .leave : .remove }
        guard let program else { return .leave }
        let wantedAgent = NSDictionary(dictionary: loginAgent(program: program, appId: appId))
        guard let existing,
            let found = try? PropertyListSerialization.propertyList(from: existing, format: nil)
                as? [String: Any]
        else { return .write }
        return NSDictionary(dictionary: found).isEqual(wantedAgent) ? .leave : .write
    }

    // MARK: the agent of 2026-11-30 to 12-07, taken out

    /// The agent inside the app (`Contents/Library/LaunchAgents`) that was added to macOS's
    /// login items until 2026-12-07. It stays in the app only so the app can take it out of
    /// them (`oldAgentGoes`); it's never added again.
    public static let agentPlist = "org.musicorganizer.app.menubar.plist"
    /// Which build last added that agent (2026-12-04 to 07): deleted as it's taken out. The
    /// computer's, not a profile's (`ProfileSettings`).
    public static let addedByKey = "loginItemAddedBy"

    /// Where macOS's login items stand with an item (`SMAppService.Status`, as the Kit has it).
    public enum LoginItemStatus: Equatable, Sendable {
        case enabled, requiresApproval, notRegistered, notFound
    }

    /// The old agent is taken out of macOS's login items wherever it's still there, by the
    /// owner's own start (never by a copy macOS started at login).
    public static func oldAgentGoes(status: LoginItemStatus, atLogin: Bool) -> Bool {
        !atLogin && (status == .enabled || status == .requiresApproval)
    }

    // MARK: the main window, made if SwiftUI didn't make it (2026-12-08)

    /// How long after the app has started it looks for its main window.
    public static let mainWindowCheckDelay: TimeInterval = 3

    /// Whether the main window has to be made by hand, `mainWindowCheckDelay` after the app
    /// started. On 8 December, opened after a rebuild, Bear Media showed only the bear: SwiftUI
    /// hadn't made its window, so nothing started (no engine, no library) until it was opened a
    /// second time. Why isn't known: a test app like it made its window after every kind of quit
    /// tried (its window put away, closed, its Dock icon gone, killed), and macOS had no saved
    /// window state on the Mac. So it's made when it's missing: never in the unseen copy, not
    /// while the app is in the menu bar (closed to it, or started there at login and not opened
    /// since) or hidden (the owner's doing), and not when it's showing.
    public static func mainWindowMissing(
        unseen: Bool, windowShowing: Bool, inMenuBar: Bool, hidden: Bool
    ) -> Bool {
        !unseen && !windowShowing && !inMenuBar && !hidden
    }

    /// Whether the window SwiftUI has just made at a start at login is to be put away unseen. The app is
    /// in the menu bar from the first moment of such a start, window or none (2026-12-24), so this is
    /// true until the owner asks for the window: one asked for before it was made (the bear's Open Bear
    /// Media, the Dock) is shown, where until then it was put away under the click. Once only
    /// (`doneAlready`): a window made anew later is the owner's.
    public static func putsNewWindowAway(doneAlready: Bool, inMenuBar: Bool) -> Bool {
        inMenuBar && !doneAlready
    }

    // MARK: out of full screen on the way to the menu bar (2026-12-24)

    /// What to do about a window that was asked out of full screen to be put away, some seconds on.
    public enum LeavingStep: Equatable, Sendable {
        case wait, askAgain, giveUp
    }

    /// How long after it was asked it's looked at, and again after that.
    public static let leavingCheckDelay: TimeInterval = 2

    /// macOS may pass over being asked while it's still taking the window into full screen. Closing
    /// then waited for good for the window to come out, and every close after it did nothing. So it's
    /// asked once more, and then the closing is given up, with the window left as it is. `stillFull`: it
    /// is still in full screen, waiting to be put away. `leaving`: macOS has begun taking it out, however
    /// long that takes on a busy Mac: asked again then, it might go back in.
    public static func leavingStep(stillFull: Bool, leaving: Bool, askedAgain: Bool) -> LeavingStep {
        guard stillFull, !leaving else { return .wait }
        return askedAgain ? .giveUp : .askAgain
    }

    // MARK: the bear taken out of the menu bar by hand (2026-12-24)

    /// What the bear being dragged out of the menu bar (⌘-drag) does.
    public enum BearTakenOut: Equatable, Sendable {
        /// It went for another reason (the switch, or nothing shared any more), or it's the unseen copy.
        case nothing
        /// Settings → Sync's switch is turned off.
        case switchedOff
        /// The same, and the window is away: with no bear there'd be nothing left to see of an app that
        /// still ran and shared, so it quits, as closing it does with the switch off.
        case switchedOffAndQuits
    }

    public static func bearTakenOut(stays: Bool, unseen: Bool, inMenuBar: Bool) -> BearTakenOut {
        guard stays, !unseen else { return .nothing }
        return inMenuBar ? .switchedOffAndQuits : .switchedOff
    }

    // MARK: macOS opening the app again at login (2026-12-24)

    /// macOS opens an app that was running at shutdown again at the next login ("Reopen windows when
    /// logging back in"), beside the login file's own start: the whole app, window and all, where the
    /// owner wants only the bear. So it's told not to while the login file starts it. It counts how often
    /// it's told, so it's told only when that changes: `isTold`, what it was told last. Nil: nothing to
    /// tell it. The built app only, as the login file is (`builtApp`).
    public static func tellsNotToReopen(wanted: Bool, builtApp: Bool, isTold: Bool) -> Bool? {
        guard builtApp, wanted != isTold else { return nil }
        return wanted
    }

    /// What a start of the app does.
    public enum Launch: Equatable, Sendable {
        /// The owner's start: the window, as ever.
        case window
        /// macOS's at login: the bear alone, the window made but put away at once.
        case menuBar
        /// macOS's, with nothing for it to do: Bear Media is open already (the owner opened it
        /// first, or, until 2026-12-07, macOS started the old agent's copy as it was added), or
        /// the switches have been turned off since.
        case quit
    }

    /// How long the app waits, with the window away, before trying again by itself to start an
    /// engine that stopped or open a library that didn't (at a login start, a drive not there
    /// yet): half a minute, then two, ten, and every half hour after (2026-12-01). Nobody is
    /// looking to press Try Again. `tries`: how many it has made since it last worked.
    public static func retryWait(after tries: Int) -> TimeInterval {
        let waits: [TimeInterval] = [30, 120, 600, 1800]
        return waits[min(max(tries, 0), waits.count - 1)]
    }

    public static func launch(atLogin: Bool, startsAtLogin: Bool, anotherRunning: Bool) -> Launch {
        guard atLogin else { return .window }
        return startsAtLogin && !anotherRunning ? .menuBar : .quit
    }

    /// Said when the profile that's open has syncing off while others have it on (2026-12-23, the
    /// second audit): the switch is each profile's own, and a video app's sync isn't the open
    /// profile's affair, so leaving the Mac on a child's or a new profile stopped everybody's devices
    /// with nothing said. Nil when nobody else has it on.
    public static func offHere(othersOn names: [String]) -> String? {
        guard let last = names.last else { return nil }
        let who = names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
        let have = names.count == 1 ? "has" : "have"
        return "Syncing is off in this profile, so no device syncs while it's open. \(who) \(have) it on."
    }

    /// The menu's first line: whether devices can sync now. `stopped`: the engine stopped, or
    /// the library didn't open (2026-12-01: it said "starting…" for good, and nothing synced).
    /// `failed`: Sync was asked for and couldn't start, which Settings → Sync says why (2026-12-29:
    /// that was "starting…" for good too).
    public static func heading(_ status: SharingStatus?, stopped: Bool = false, failed: Bool = false) -> String {
        if stopped { return "Syncing has stopped" }
        if failed { return "Syncing couldn't start: see Sync Settings" }
        guard let status else { return "Bear Media is starting…" }
        guard status.on else { return "Syncing is off" }
        switch status.devices.count {
        case 0: return "Syncing: no device paired yet"
        case 1: return "Syncing with your \(status.devices[0].device)"
        case let count: return "Syncing with \(count) devices"
        }
    }

    /// A line for each device paired with the profile in use, the one synced last first:
    /// "iPad · synced 10:42", "iPad · synced yesterday at 10:42", "iPad · synced 4 Nov at
    /// 10:42", "iPad · not synced yet". None while sharing is off.
    public static func devices(
        _ status: SharingStatus?, now: Date = Date(), calendar: Calendar = .current,
        locale: Locale = .current
    ) -> [String] {
        guard let status, status.on else { return [] }
        let synced = status.devices.map { ($0, SharingStatus.date($0.lastSynced)) }
        let order = synced.enumerated().sorted { one, other in
            switch (one.element.1, other.element.1) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return one.offset < other.offset
            }
        }
        let time = Date.FormatStyle(
            date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let day = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .day().month(.abbreviated)
        return order.map { entry in
            let (device, when) = entry.element
            guard let when else { return "\(device.device) · not synced yet" }
            let at = when.formatted(time)
            if calendar.isDate(when, inSameDayAs: now) { return "\(device.device) · synced \(at)" }
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                calendar.isDate(when, inSameDayAs: yesterday)
            {
                return "\(device.device) · synced yesterday at \(at)"
            }
            return "\(device.device) · synced \(when.formatted(day)) at \(at)"
        }
    }
}
