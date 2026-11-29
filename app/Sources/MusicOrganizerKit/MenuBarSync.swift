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

    /// The menu's first line: whether devices can sync now.
    public static func heading(_ status: SharingStatus?) -> String {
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
