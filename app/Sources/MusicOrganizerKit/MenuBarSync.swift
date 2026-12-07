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
    /// The agent inside the app that macOS runs at login (`Contents/Library/LaunchAgents`), by
    /// its file's name, and the word it starts the app with, so the app knows the start is
    /// macOS's and not the owner's.
    public static let agentPlist = "org.musicorganizer.app.menubar.plist"
    public static let loginArgument = "--menu-bar-at-login"
    /// For the uninstaller: the app takes its agent out of macOS's login items, and stops.
    public static let forgetArgument = "--forget-login-start"

    /// Whether macOS is to start Bear Media in the menu bar at login: both switches on and the
    /// library shared. Otherwise there's nothing for it to do there.
    public static func startsAtLogin(switchOn: Bool, atLoginOn: Bool, sharing: Bool) -> Bool {
        staysWhenClosed(switchOn: switchOn, sharing: sharing) && atLoginOn
    }

    // MARK: the login item, kept to the build that's here (2026-12-04)

    /// The build that last added the agent to macOS's login items: its code's own fingerprint
    /// (the cdhash). The computer's, not a profile's (`ProfileSettings`).
    public static let addedByKey = "loginItemAddedBy"

    /// Where macOS's login items stand with the agent (`SMAppService.Status`, as the Kit has it).
    public enum LoginItemStatus: Equatable, Sendable {
        case enabled, requiresApproval, notRegistered, notFound
    }

    /// What to do with the login item, as the app starts and whenever the switches change.
    public enum LoginItemStep: Equatable, Sendable {
        /// As it should be, or the owner's to change in System Settings.
        case leave
        case add
        /// Taken out and added again, for the build that's here now.
        case addAgain
        case takeOut
    }

    /// macOS lets the agent start only the build that added it (2026-12-04: Bear Media is
    /// signed by the owner's own certificate, with no team behind it, so macOS holds the agent
    /// to that build's fingerprint; after the rebuild of 1 December it was killed at login,
    /// "Launch Constraint Violation", and nothing synced). So a login item added by another
    /// build (`addedBy`, nil for one added before this was noted) is taken out and added again by
    /// this one (`thisBuild`; nil when it can't be read: then left). Never by the copy the agent
    /// started (`atLogin`): taken out, macOS would stop it, and it's the build that may start.
    public static func loginItemStep(
        wanted: Bool, status: LoginItemStatus, atLogin: Bool, addedBy: String?, thisBuild: String?
    ) -> LoginItemStep {
        switch (wanted, status) {
        case (true, .enabled):
            guard !atLogin, let thisBuild, addedBy != thisBuild else { return .leave }
            return .addAgain
        case (true, .requiresApproval), (false, .notRegistered), (false, .notFound):
            return .leave
        case (true, _):
            return .add
        case (false, _):
            return atLogin ? .leave : .takeOut
        }
    }

    /// What a start of the app does.
    public enum Launch: Equatable, Sendable {
        /// The owner's start: the window, as ever.
        case window
        /// macOS's at login: the bear alone, the window made but put away at once.
        case menuBar
        /// macOS's, with nothing for it to do: Bear Media is open already (macOS starts the
        /// agent's copy as it's added too, beside the app that added it), or the switches have
        /// been turned off since it was added.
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

    /// The menu's first line: whether devices can sync now. `stopped`: the engine stopped, or
    /// the library didn't open (2026-12-01: it said "starting…" for good, and nothing synced).
    public static func heading(_ status: SharingStatus?, stopped: Bool = false) -> String {
        if stopped { return "Syncing has stopped" }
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
