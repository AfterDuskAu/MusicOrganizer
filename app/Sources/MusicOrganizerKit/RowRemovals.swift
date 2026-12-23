import Foundation

/// The titles the owner took out of Home's Continue Watching or New Episodes (2026-12-12, the
/// owner: "maybe we just add an option on holding down, to remove from the list, targeting
/// continue watching, new episodes"; a series sampled once stayed in New Episodes with no way
/// to clear it). A removal is a title, a row and when, and it touches nothing else: not the
/// Watchlist, what's watched, where a film got to, or a thumbs down. **It ends by itself**,
/// worked out here and never by deleting it, so a sync never has to take one away:
/// - **Continue Watching**: the title is back once it's played after the removal (its
///   history's time later than the removal's: `hides`).
/// - **New Episodes**: the series is back once an episode of it comes out on a later day than
///   the removal, by the day in UTC, as the plugins date episodes (`hidesNewEpisodes`).
///
/// A profile's own, kept by the app on this Mac and in an export's records, and **given to a
/// paired video app with the profile's watching, and taken from one** (the owner, asked
/// whether a removal should travel to their other devices: "Yes, sync it"): of two for one
/// title and row the later is kept, and nothing is ever taken away (`WatchSync.mergeHidden`).
public struct RowRemovals: Equatable, Sendable {
    /// The rows a title can be taken out of, by the names the sync uses. Recently Watched since
    /// 2026-12-23 (the second audit: its Remove From This Row forgot the title's history, which the
    /// next sync brought back), by Continue Watching's rule.
    public enum Row: String, Codable, CaseIterable, Sendable {
        case continueWatching, newEpisodes, recentlyWatched
    }

    /// One title taken out of one row, and when.
    public struct Removal: Codable, Equatable, Sendable {
        public var id: String
        public var list: Row
        public var at: Date

        public init(id: String, list: Row, at: Date) {
            (self.id, self.list, self.at) = (id, list, at)
        }
    }

    /// When each title was taken out of each row: the latest time, if more than once.
    private var when: [Row: [String: Date]] = [:]

    /// Kept at most: the engine's own (`sharing.MOST_HIDDEN`, twice a Watchlist's 5,000). Past
    /// it, the oldest go (most of them have long since ended).
    public static let most = 10_000

    public init(_ removals: [Removal] = []) {
        add(removals)
    }

    /// Every removal, the newest first (two at one moment by row, then id).
    public var all: [Removal] {
        when.flatMap { row, titles in titles.map { Removal(id: $0.key, list: row, at: $0.value) } }
            .sorted { ($0.at, $1.list.rawValue, $1.id) > ($1.at, $0.list.rawValue, $0.id) }
    }

    public var count: Int { when.values.reduce(0) { $0 + $1.count } }

    /// When the latest removal was: with `count`, enough to tell the removals have changed.
    public var newest: Date? { when.values.lazy.flatMap(\.values).max() }

    /// When this title was last taken out of this row, if it was.
    public func removed(_ id: String, from row: Row) -> Date? { when[row]?[id] }

    /// Take a title out of a row, now (`now` is never earlier than a removal already kept).
    public mutating func remove(_ id: String, from row: Row, now: Date = Date()) {
        add([Removal(id: id, list: row, at: now)])
    }

    /// Removals from elsewhere (a paired video app's, an import's): one not here is kept, and
    /// of two for one title and row the later. Nothing is taken off. Returns whether anything
    /// changed.
    @discardableResult
    public mutating func add(_ others: [Removal]) -> Bool {
        let before = when
        for one in others where !one.id.isEmpty {
            if let kept = when[one.list]?[one.id], kept >= one.at { continue }
            when[one.list, default: [:]][one.id] = one.at
        }
        if count > Self.most {
            let newest = all.prefix(Self.most)
            when = [:]
            for one in newest { when[one.list, default: [:]][one.id] = one.at }
        }
        // Changed only if what's kept is: one older than all of the most kept is cut at once, and
        // isn't a change (2026-12-12: each sync would have drawn Home again and written it out).
        return when != before
    }

    /// Whether Continue Watching (or Recently Watched) leaves this out: taken out of it, and not
    /// played since.
    public func hides(_ entry: WatchHistory.Entry, from row: Row = .continueWatching) -> Bool {
        guard let removed = removed(entry.id, from: row) else { return false }
        return entry.at <= removed
    }

    /// Whether New Episodes leaves this series out: taken out of it, and no episode of it has
    /// come out on a later day than that. `newestOut` is when the newest of its new episodes
    /// came out (`SeriesProgress.newSince`).
    public func hidesNewEpisodes(of id: String, newestOut: Date?) -> Bool {
        guard let removed = removed(id, from: .newEpisodes) else { return false }
        guard let newestOut else { return true }
        return newestOut < Self.dayAfter(removed)
    }

    /// The start of the day after this moment's, in UTC: a plugin's episode dated that day or
    /// later came out on a later day.
    public static func dayAfter(_ moment: Date) -> Date {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? utc.timeZone
        let day = utc.startOfDay(for: moment)
        return utc.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
    }

    public static let key = "mediaRemovedFromRows"

    public static func saved(in defaults: UserDefaults = .standard) -> RowRemovals {
        RowRemovals(KeptRecords.list(Removal.self, key: key, in: defaults) ?? [])  // entry by entry
    }

    public func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: Self.key) }
    }
}
