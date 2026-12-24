import Foundation

/// The records of a profile that a paired device's watching is added to, and **the one way it's added**
/// (2026-12-24), whether the profile is open or put away. Until then the app had the steps twice, and the
/// two had come to differ: what one was taught, the other didn't know.
///
/// Worked out away from the window (a value, handed to another thread and back); the app puts what
/// changed in place.
public struct SyncedRecords: Equatable, Sendable {
    public var watchlist: Watchlist
    public var finished: Finished
    public var history: WatchHistory
    public var progress: SeriesProgress
    public var thumbsDown: ThumbsDown
    public var favourites: MediaFavourites
    public var removals: RowRemovals
    /// The names kept for marks alone.
    public var marked: MarkedTitles

    public init(
        watchlist: Watchlist = Watchlist(), finished: Finished = Finished(), history: WatchHistory = WatchHistory(),
        progress: SeriesProgress = SeriesProgress(), thumbsDown: ThumbsDown = ThumbsDown(),
        favourites: MediaFavourites = MediaFavourites(), removals: RowRemovals = RowRemovals(),
        marked: MarkedTitles = MarkedTitles()
    ) {
        (self.watchlist, self.finished, self.history, self.progress) = (watchlist, finished, history, progress)
        (self.thumbsDown, self.favourites, self.removals, self.marked) = (thumbsDown, favourites, removals, marked)
    }

    public enum Part: Sendable, CaseIterable {
        case watchlist, finished, history, progress, thumbsDown, favourites, removals, marked
    }

    /// What taking a device's watching in changed.
    public struct Change: Equatable, Sendable {
        /// The records that aren't as they were: only these are put in place, saved and drawn.
        public var parts: Set<Part> = []
        /// The titles that went on the Watchlist, or came off it.
        public var moved: Set<String> = []
        /// The series on the Watchlist with an episode marked watched by it, or marked not watched: which
        /// episodes are new goes by the last one watched.
        public var goneOn: Set<String> = []
        public init() {}
    }

    /// Add what a device sent (`WatchSync`), and what follows from it:
    /// - a title put on the Watchlist with no time is first seen now (`Watchlist.since`);
    /// - a series whose latest episode is watched is caught up, and only one on the Watchlist has new
    ///   episodes. One put on it has its episodes read again at the next reading: which are new goes by
    ///   its being there, and for a profile put away it waited up to six hours after the profile was
    ///   opened, or a week for a series that has ended (2026-12-24). The same day, one on it that was
    ///   begun or gone on with there: its "+N" waited as long. Not one in `episodesKept`: those whose
    ///   episodes the app has in memory are worked through again, with nothing asked for;
    /// - the names kept for marks follow (`followNames`).
    @discardableResult
    public mutating func take(
        _ sent: WatchSync.State, episodesKept: Set<String> = [], now: Date = Date()
    ) -> Change {
        let before = self
        let watching = WatchSync.merge(sent, into: &watchlist, finished: &finished, history: &history, now: now)
        let likes = WatchSync.mergeLikes(sent, hearts: &favourites, thumbsDown: &thumbsDown, now: now)
        let hidden = WatchSync.mergeHidden(sent, into: &removals)
        var change = Change()
        guard watching || likes || hidden else { return change }
        if watching {
            watchlist.seeFirst(now: now)
            let (was, listed) = (Set(before.watchlist.items.map(\.id)), Set(watchlist.items.map(\.id)))
            change.moved = was.symmetricDifference(listed)
            progress.notice(finished)
            progress.onlyFollowing(watchlist)
            if finished != before.finished {
                let marks = Set(finished.days.keys).symmetricDifference(before.finished.days.keys)
                change.goneOn = Finished.titles(of: marks, among: Set(watchlist.of(type: "series").map(\.id)))
            }
            progress.readAgain(listed.subtracting(was).union(change.goneOn.subtracting(episodesKept)))
        }
        followNames(from: before, came: (sent.watchlist + (sent.hearts ?? [])).map(\.item))
        func note<T: Equatable>(_ part: Part, _ path: KeyPath<SyncedRecords, T>) {
            if self[keyPath: path] != before[keyPath: path] { change.parts.insert(part) }
        }
        note(.watchlist, \.watchlist)
        note(.finished, \.finished)
        note(.history, \.history)
        note(.progress, \.progress)
        note(.thumbsDown, \.thumbsDown)
        note(.favourites, \.favourites)
        note(.removals, \.removals)
        note(.marked, \.marked)
        return change
    }

    /// The films and series known by name from a list of their own: the Watchlist's, then the hearts',
    /// then the history's, as the app looks one up (`knownItem`).
    var titles: [MediaItem] { watchlist.items + favourites.items + history.entries.compactMap(\.item) }

    /// The names kept for marks alone, after a sync or an import (`SettingsCarrier.join`) changed these
    /// records from what they were `before`:
    /// - a name kept only for a mark goes with it (`MarkedTitles.unmarked`);
    /// - a watched title that no list here knows any more keeps its name (`MarkedTitles.keep`), and so
    ///   does one that `came` with its name and its mark, but not onto a list, having been taken off here.
    mutating func followNames(from before: SyncedRecords, came: [MediaItem]) {
        marked.letGo(marked.unmarked(from: before.finished, to: finished))
        marked.keep(before.titles + came, known: Set(titles.map(\.id)), finished: finished)
    }

    /// The names an export kept for marks alone, added after the ones here, in the room left. **Not one
    /// whose mark wasn't taken** (2026-12-24): `marks` is what the export has watched, and a title of
    /// those with nothing watched here now was marked Not Watched here since; its name, with no mark, kept
    /// a film out of Recommended and a series on the calendar for good. One with nothing watched in the
    /// export either was never kept for a mark (a pasted series whose episodes couldn't be read): it stays.
    mutating func takeNames(_ names: [MediaItem], marks: Finished) {
        let ids = Set(names.map(\.id)).subtracting(marked.items.map(\.id))
        let refused = marks.titles(among: ids).subtracting(finished.titles(among: ids))
        marked.noteSpare(names.filter { ids.contains($0.id) && !refused.contains($0.id) })
    }

    /// A profile's records as its settings hold them (the open one's, an export's), but for its series'
    /// episodes.
    init(savedIn defaults: UserDefaults) {
        self.init(
            watchlist: .saved(in: defaults), finished: Finished.saved(in: defaults) ?? Finished(),
            history: .saved(in: defaults), thumbsDown: .saved(in: defaults), favourites: .saved(in: defaults),
            removals: .saved(in: defaults), marked: .saved(in: defaults))
    }

    /// This profile's watching, to give a device.
    public var state: WatchSync.State {
        WatchSync.state(
            watchlist: watchlist, finished: finished, history: history, thumbsDown: thumbsDown, removals: removals,
            hearts: favourites)
    }
}

/// A profile's settings where they're put away while another profile is open: a table of the settings'
/// own values, which never change once read, so it can be handed to another thread.
public struct PutAwayProfile: @unchecked Sendable {
    public private(set) var settings: [String: Any]

    public init(_ settings: [String: Any]) { self.settings = settings }

    /// Whether these are the same settings: nothing was changed in them since.
    public func isSame(as other: PutAwayProfile) -> Bool {
        (settings as NSDictionary).isEqual(to: other.settings)
    }

    /// The records in them, read entry by entry (`KeptRecords`). One there and not to be read at all is
    /// put aside, here, so that nothing saved after takes its place. Returns whether any was.
    public mutating func records() -> (records: SyncedRecords, aside: Bool) {
        var aside = false
        func list<T: Decodable>(_ key: String, as type: T.Type) -> [T]? {
            guard let data = settings[key] as? Data else { return nil }
            if let read = KeptRecords.list(T.self, from: data) { return read }
            (aside, settings) = (true, KeptRecords.puttingAside(key, in: settings))
            return nil
        }
        func table<T: Decodable>(_ key: String, as type: T.Type) -> [String: T]? {
            guard let data = settings[key] as? Data else { return nil }
            if let read = KeptRecords.table(T.self, from: data) { return read }
            (aside, settings) = (true, KeptRecords.puttingAside(key, in: settings))
            return nil
        }
        func ids(_ key: String) -> Set<String> { Set(settings[key] as? [String] ?? []) }
        // The times of the take-offs and of what was put on (2026-12-20).
        func times(_ key: String) -> [String: Date] { table(key, as: Date.self) ?? [:] }
        let history = WatchHistory(list(WatchHistory.key, as: WatchHistory.Entry.self) ?? [])
        let records = SyncedRecords(
            watchlist: Watchlist(
                list(Watchlist.key, as: MediaItem.self) ?? [], takenOff: ids(Watchlist.takenOffKey),
                added: times(Watchlist.addedKey), takenOffAt: times(Watchlist.takenOffAtKey),
                firstSeen: times(Watchlist.firstSeenKey)),
            // Never opened since what's finished was kept: what its history says, as when it opens.
            finished: Finished(
                table(Finished.key, as: Date.self) ?? Finished.seeded(from: history).days,
                unmarked: ids(Finished.unmarkedKey), unmarkedAt: times(Finished.unmarkedAtKey)),
            history: history,
            progress: SeriesProgress(table(SeriesProgress.key, as: SeriesProgress.Known.self) ?? [:]),
            thumbsDown: ThumbsDown(
                list(ThumbsDown.key, as: MediaItem.self) ?? [], takenOff: ids(ThumbsDown.takenOffKey),
                added: times(ThumbsDown.addedKey), takenOffAt: times(ThumbsDown.takenOffAtKey)),
            favourites: MediaFavourites(
                list(MediaFavourites.key, as: MediaItem.self) ?? [], added: times(MediaFavourites.addedKey),
                takenOffAt: times(MediaFavourites.takenOffAtKey)),
            removals: RowRemovals(list(RowRemovals.key, as: RowRemovals.Removal.self) ?? []),
            marked: MarkedTitles(list(MarkedTitles.key, as: MediaItem.self) ?? []))
        return (records, aside)
    }

    /// Put these records in, in place of the ones there.
    public mutating func put(_ records: SyncedRecords) {
        let encoder = JSONEncoder()
        func keep(_ value: some Encodable, _ key: String) { settings[key] = try? encoder.encode(value) }
        keep(records.watchlist.items, Watchlist.key)
        settings[Watchlist.takenOffKey] = records.watchlist.takenOff.sorted()
        keep(records.watchlist.added, Watchlist.addedKey)
        keep(records.watchlist.takenOffAt, Watchlist.takenOffAtKey)
        keep(records.watchlist.firstSeen, Watchlist.firstSeenKey)
        keep(records.finished.days, Finished.key)
        settings[Finished.unmarkedKey] = records.finished.unmarked.sorted()
        keep(records.finished.unmarkedAt, Finished.unmarkedAtKey)
        keep(records.history.entries, WatchHistory.key)
        keep(records.progress.series, SeriesProgress.key)
        keep(records.thumbsDown.items, ThumbsDown.key)
        settings[ThumbsDown.takenOffKey] = records.thumbsDown.takenOff.sorted()
        keep(records.thumbsDown.added, ThumbsDown.addedKey)
        keep(records.thumbsDown.takenOffAt, ThumbsDown.takenOffAtKey)
        keep(records.favourites.items, MediaFavourites.key)
        keep(records.favourites.added, MediaFavourites.addedKey)
        keep(records.favourites.takenOffAt, MediaFavourites.takenOffAtKey)
        keep(records.removals.all, RowRemovals.key)
        keep(records.marked.items, MarkedTitles.key)
    }

    /// What a device sent, added to the records in them. Nil when there's nothing to save.
    public func taking(_ sent: WatchSync.State, now: Date = Date()) -> PutAwayProfile? {
        var made = self
        let read = made.records()
        var records = read.records
        if records.take(sent, now: now).parts.isEmpty { return read.aside ? made : nil }
        made.put(records)
        return made
    }
}
