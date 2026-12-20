import Foundation

/// Taking things off travels with the sync (2026-12-20, the owner: "yes, taking things off
/// watchlist affect other devices, that rule so that nothing important was lost in music"; asked
/// whether Mark as Not Watched and taking a thumbs down off should too: "Yes, all three"). Until
/// then a sync only added, and what was taken off stayed off only on the device it was done on
/// (`Watchlist.takenOff`, `Finished.unmarked`, `ThumbsDown.takenOff`, still kept for what was
/// taken off before, and never sent). Music's sharing is as it was.
///
/// Each list keeps when each title was put on it and when each was taken off, and **the newer
/// word wins, both ways**: another side's title is taken only if it wasn't taken off here later
/// than it was put on there, and another side's take-off takes it off here only if it's later
/// than it was put on here. One with no time counts as older than any take-off. A tie goes to
/// the title. The take-offs travel as `takenOff` lines (`WatchSync.TakenOff`). The paired video
/// apps keep the same rule, by the same names.
public enum TakenOff {
    /// The lists a take-off is from, by the sync's names for them.
    public enum List: String, Codable, Sendable, CaseIterable {
        case watchlist
        case watched
        case thumbsDown
    }

    /// At most this many are kept and sent, the newest: what the engine passes on
    /// (`sharing.MOST_TAKEN_OFF`).
    public static let most = 20_000

    /// A time to the second, as the sync sends it: times are weighed only to the second, so one
    /// kept here with a fraction and the same moment come back from another side are a tie, as
    /// they are on that side (2026-12-21, found by a review: a take-off at 12:00:00.3 here
    /// against "12:00:00" sent for 12:00:00.9 kept the title off here and on there, for good).
    static func second(_ time: Date) -> TimeInterval { time.timeIntervalSince1970.rounded(.down) }

    /// Another side's titles and take-offs (`takenOff`, by id) put with a list's, by the newer
    /// word (above): `items` and `ids` are the list, `added` when each was put on, `off` when
    /// each was taken off, `before` what was taken off before take-offs travelled (it still
    /// keeps a title from being taken), and `refused` a title that isn't taken for a reason of
    /// this side's own (one hearted here, for a thumbs down). A take-off taken is kept here, so it
    /// carries on to the other devices. Returns whether anything changed.
    static func take(
        _ titles: [(item: MediaItem, at: Date?)], takenOff: [String: Date], items: inout [MediaItem],
        ids: inout Set<String>, added: inout [String: Date], off: inout [String: Date], before: Set<String>,
        refused: (String) -> Bool = { _ in false }
    ) -> Bool {
        var changed = false
        var gone = Set<String>()
        for (id, at) in takenOff where !id.isEmpty {
            if ids.contains(id) {
                // Put on here at the same time or later: it stays.
                if let here = added[id], second(here) >= second(at) { continue }
                ids.remove(id)
                gone.insert(id)
                added[id] = nil
            } else if let here = off[id], second(here) >= second(at) {
                continue
            }
            off[id] = at
            changed = true
        }
        if !gone.isEmpty { items.removeAll { gone.contains($0.id) } }
        for (item, at) in titles where !item.id.isEmpty {
            let id = item.id
            if ids.contains(id) {
                // On both sides: the later time is kept.
                if let at, added[id].map({ second(at) > second($0) }) ?? true {
                    added[id] = at
                    changed = true
                }
                continue
            }
            guard !before.contains(id), !refused(id) else { continue }
            if let taken = off[id] {
                guard let at, second(at) >= second(taken) else { continue }
                off[id] = nil
            }
            items.append(item)
            ids.insert(id)
            if let at { added[id] = at }
            changed = true
        }
        trim(&off)
        return changed
    }

    /// Only the newest `most` are kept.
    static func trim(_ off: inout [String: Date]) {
        guard off.count > most else { return }
        for one in off.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }).prefix(off.count - most) {
            off[one.key] = nil
        }
    }

    static func decoded(_ defaults: UserDefaults, _ key: String) -> [String: Date] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
    }

    static func encode(_ times: [String: Date], in defaults: UserDefaults, _ key: String) {
        if let data = try? JSONEncoder().encode(times) { defaults.set(data, forKey: key) }
    }
}
