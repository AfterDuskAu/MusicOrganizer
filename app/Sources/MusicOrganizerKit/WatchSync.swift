import Foundation

/// What a profile and a paired video app on a phone or tablet tell each other of what's
/// watched (the owner, 2026-10-16: "This sync only brings in watchlist, watched, progress
/// of the shows ... It adds information, doesn't remove it"): the Watchlist, every film and
/// episode watched, and where each title was got to. The shape is the home sync's
/// (docs/ENGINE_API.md, section 3: Title, Watched, Progress). Each side adds what the
/// other sent to its own. Since 2026-11-17 (the owner, asked
/// "Should thumbs downs travel with the sync to paired devices, the way the Watchlist and
/// what's watched do?": "yes") the titles given a thumbs down travel too (`thumbsDown`); and
/// since 2026-12-12 (the owner, asked whether a title taken out of Home's Continue Watching or
/// New Episodes should be taken out on their other devices too: "Yes, sync it") the removals
/// from those rows (`hidden`, `RowRemovals`). **Since 2026-12-20 taking things off travels too**
/// (the owner: "yes, taking things off watchlist affect other devices, that rule so that nothing
/// important was lost in music", and of Mark as Not Watched and a thumbs down taken off: "Yes,
/// all three"): what's taken off the Watchlist, marked Not Watched, or has its thumbs down taken
/// off (`takenOff`), the newer word winning both ways (`TakenOff`). **Since 2026-12-23 hearts on
/// films and series travel too** (the owner's yes: "Hearts on films and series sync, as the
/// Watchlist does"): `hearts`, with their take-offs, and a heart and a thumbs down for one title
/// settled the same way on every side (`Likes`). Music's sharing is as it was.
public enum WatchSync {
    /// The most hearts given (the engine's limit for the list, as for the thumbs downs).
    public static let mostHearts = 5_000

    /// A film or series, as a list has it.
    public struct Title: Codable, Equatable, Sendable {
        public var id: String
        public var type: String
        public var name: String
        public var poster: String?
        public var posterShape: String?
        public var year: String?
        public var genres: [String]?
        public var anime: Bool?
        /// On the Watchlist, or given a thumbs down: when it was (2026-12-20). Nil when not known
        /// (from before, or a device from before): older than any take-off (`TakenOff`).
        public var at: String?

        public init(_ item: MediaItem, at: Date? = nil) {
            (id, type, name, poster, posterShape) = (item.id, item.type, item.name, item.poster, item.posterShape)
            (year, genres, anime) = (item.year, item.genres.isEmpty ? nil : item.genres, item.anime == true ? true : nil)
            self.at = at.map(WatchSync.stamp)
        }

        public var item: MediaItem {
            let made = MediaItem(
                id: id, type: type == "movie" ? "movie" : "series", name: name, poster: poster,
                posterShape: posterShape ?? "poster", year: year, rating: nil, genres: genres ?? [])
            return anime == true ? made.asAnime : made
        }
    }

    /// A film or an episode watched, and when.
    public struct Watched: Codable, Equatable, Sendable {
        public var id: String
        public var at: String
    }

    /// Where a title was got to: for a series, which episode.
    public struct Progress: Codable, Equatable, Sendable {
        public var id: String
        public var type: String
        public var name: String
        public var poster: String?
        public var episode: String?
        public var detail: String?
        public var seconds: Double
        public var length: Double
        public var at: String
        public var title: Title?
    }

    /// A title taken out of one of Home's rows, and when (2026-12-12). `list` is the row's name
    /// as the sync has it ("continueWatching", "newEpisodes"); another is left alone.
    public struct Hidden: Codable, Equatable, Sendable {
        public var id: String
        public var list: String
        public var at: String

        public init(id: String, list: String, at: String) {
            (self.id, self.list, self.at) = (id, list, at)
        }
    }

    /// A title taken off the Watchlist, a film or episode marked Not Watched, or a thumbs down
    /// taken off, and when (2026-12-20, `TakenOff`): `list` is "watchlist", "watched" or
    /// "thumbsDown"; `id` the title's, or the film's or episode's for "watched".
    public struct TakenOff: Codable, Hashable, Sendable {
        public var id: String
        public var list: String
        public var at: String

        public init(id: String, list: String, at: String) { (self.id, self.list, self.at) = (id, list, at) }
    }

    public struct State: Codable, Equatable, Sendable {
        public var format: Int?
        public var revision: String?
        public var watchlist: [Title]
        public var watched: [Watched]
        public var progress: [Progress]
        /// The titles given a thumbs down (2026-11-17). Nil from an engine or a device from
        /// before: then there's nothing to add.
        public var thumbsDown: [Title]?
        /// The titles taken out of Continue Watching or New Episodes (2026-12-12). Nil from an
        /// engine or a device from before: then there's nothing to add.
        public var hidden: [Hidden]?
        /// What was taken off the Watchlist, marked Not Watched, or had its thumbs down taken off
        /// (2026-12-20), or its heart (2026-12-23). Nil from an engine or a device from before: then
        /// nothing is taken off.
        public var takenOff: [TakenOff]?
        /// The films and series given a heart (2026-12-23). Nil from a device or an engine from
        /// before: that says nothing of hearts, and none is taken away for it. Always given (`[]`).
        public var hearts: [Title]?

        public init(
            watchlist: [Title] = [], watched: [Watched] = [], progress: [Progress] = [], thumbsDown: [Title]? = nil,
            hidden: [Hidden]? = nil, takenOff: [TakenOff]? = nil, hearts: [Title]? = nil
        ) {
            (self.watchlist, self.watched, self.progress, self.thumbsDown) = (watchlist, watched, progress, thumbsDown)
            (self.hidden, self.takenOff, self.hearts) = (hidden, takenOff, hearts)
        }
    }

    /// A profile's (or an account's) watching, to send.
    public static func state(
        watchlist: Watchlist, finished: Finished, history: WatchHistory, thumbsDown: ThumbsDown = ThumbsDown(),
        removals: RowRemovals = RowRemovals(), hearts: MediaFavourites = MediaFavourites()
    ) -> State {
        let watched = finished.days.sorted { $0.key < $1.key }.map { Watched(id: $0.key, at: stamp($0.value)) }
        let progress = history.entries.compactMap { entry -> Progress? in
            guard entry.kind != .video, let item = entry.item else { return nil }
            return Progress(
                id: entry.id, type: entry.kind == .series ? "series" : "movie", name: entry.name,
                poster: entry.picture, episode: entry.episodeId, detail: entry.detail,
                seconds: entry.seconds, length: entry.length, at: stamp(entry.at), title: Title(item))
        }
        // Only take-offs with a time (2026-12-20): one kept from before stays on this Mac.
        let off = [
            (MusicOrganizerKit.TakenOff.List.watchlist, watchlist.takenOffAt),
            (.watched, finished.unmarkedAt), (.thumbsDown, thumbsDown.takenOffAt), (.hearts, hearts.takenOffAt),
        ].flatMap { list, times in times.map { (id: $0.key, list: list, at: $0.value) } }
            .sorted { ($0.at, $0.list.rawValue, $0.id) > ($1.at, $1.list.rawValue, $1.id) }
        return State(
            watchlist: watchlist.items.map { Title($0, at: watchlist.added[$0.id]) }, watched: watched,
            progress: progress, thumbsDown: thumbsDown.items.map { Title($0, at: thumbsDown.added[$0.id]) },
            hidden: removals.all.map { Hidden(id: $0.id, list: $0.list.rawValue, at: stamp($0.at)) },
            takenOff: MusicOrganizerKit.TakenOff.cut(off) { $0.list == .watched }
                .map { TakenOff(id: $0.id, list: $0.list.rawValue, at: stamp($0.at)) },
            // Films and series only (the heart on a page is for nothing else), always, `[]` for none.
            hearts: hearts.items.filter { $0.type == "movie" || $0.type == "series" }.prefix(mostHearts)
                .map { Title($0, at: hearts.added[$0.id]) })
    }

    /// What the other side sent, added to these records: a title not on the Watchlist goes
    /// on it (after the ones there), an id not watched is watched, and of two places for a
    /// title the later one wins. **Taking off travels** (2026-12-20, `TakenOff`): a title taken
    /// off the Watchlist there, or a film or episode marked Not Watched there, later than it was
    /// put on or watched here, is taken off or unmarked here (and the take-off is kept, so it goes
    /// on to the other devices); and one taken off here later than it was put on or watched there
    /// isn't taken. What was taken off here before that, with no time, still isn't put back
    /// (`Watchlist.takenOff`, `Finished.unmarked`). A time later than `now` counts as now; a
    /// title's `at` that can't be read is as none. Returns whether anything changed.
    @discardableResult
    public static func merge(
        _ sent: State, into watchlist: inout Watchlist, finished: inout Finished, history: inout WatchHistory,
        now: Date = Date()
    ) -> Bool {
        func moment(_ text: String) -> Date? { Released.date(text).map { min($0, now) } }
        let before = (watchlist, finished, history.entries)
        let off = takenOff(sent, now: now)
        watchlist.take(sent.watchlist.map { ($0.item, $0.at.flatMap(moment)) }, takenOff: off[.watchlist] ?? [:])
        for (id, at) in off[.watched] ?? [:] { finished.take(unmarked: id, at: at) }
        for one in sent.watched {
            finished.take(watched: one.id, at: moment(one.at) ?? now)
        }
        finished.trim()
        finished.trimUnmarked()
        // Each title as it's known here, by its id, looked up at once (not the whole history
        // searched for each line).
        var known: [String: MediaItem] = [:]
        for entry in history.entries where known[entry.id] == nil {
            if let item = entry.item { known[entry.id] = item }
        }
        let entries = sent.progress.compactMap { line -> WatchHistory.Entry? in
            guard let at = Released.date(line.at) else { return nil }
            // The title as sent with it; else as it's known here; else made from the line,
            // so the place is never one without a title (nothing to open, nothing to send).
            let item = line.title?.item ?? known[line.id]
                ?? MediaItem(
                    id: line.id, type: line.type == "movie" ? "movie" : "series", name: line.name,
                    poster: line.poster, posterShape: "poster", year: nil, rating: nil, genres: [])
            var entry = WatchHistory.Entry(
                id: line.id, kind: line.type == "series" ? .series : .movie, name: line.name,
                detail: line.detail, picture: line.poster, item: item, seconds: line.seconds,
                length: line.length, at: at)
            entry.episodeId = line.episode
            return entry
        }
        history.merge(entries)
        return before != (watchlist, finished, history.entries)
    }

    /// The other side's take-offs, by list and id, the later of two for the same (2026-12-20). A
    /// list this app doesn't know, or a time that can't be read, is left out; a time later than
    /// `now` counts as now.
    static func takenOff(_ sent: State, now: Date = Date()) -> [MusicOrganizerKit.TakenOff.List: [String: Date]] {
        var made: [MusicOrganizerKit.TakenOff.List: [String: Date]] = [:]
        for line in sent.takenOff ?? [] where !line.id.isEmpty {
            guard let list = MusicOrganizerKit.TakenOff.List(rawValue: line.list), let read = Released.date(line.at)
            else { continue }
            let at = min(read, now)
            if let kept = made[list]?[line.id], kept >= at { continue }
            made[list, default: [:]][line.id] = at
        }
        return made
    }

    /// The thumbs downs the other side sent, added to these (2026-11-17), by the same rule as
    /// the Watchlist: one not here goes after the ones that are, and since 2026-12-20 its
    /// take-offs too, by the newer word (`TakenOff`): a thumbs down taken off there later than it
    /// was given here is taken off here; one taken off here later than it was given there (or
    /// before take-offs travelled, `ThumbsDown.takenOff`) isn't taken. **One for a title hearted
    /// here isn't taken** (`hearted`): a heart and a thumbs down take each other off, and the
    /// heart is this side's own word. Returns whether anything changed.
    @discardableResult
    public static func mergeThumbsDown(
        _ sent: State, into thumbsDown: inout ThumbsDown, hearted: MediaFavourites, now: Date = Date()
    ) -> Bool {
        func moment(_ text: String) -> Date? { Released.date(text).map { min($0, now) } }
        let off = takenOff(sent, now: now)[.thumbsDown] ?? [:]
        let titles = (sent.thumbsDown ?? []).map { ($0.item, $0.at.flatMap(moment)) }
        guard !titles.isEmpty || !off.isEmpty else { return false }
        let loved = Set(hearted.items.map(\.id))
        return thumbsDown.take(titles, takenOff: off, hearted: loved.contains)
    }

    /// The hearts and the thumbs downs the other side sent, added to these (2026-12-23), each list by
    /// the newer word, take-offs too (`TakenOff`); then a title with both is settled the same way on
    /// every side (`Likes`). From a device or an engine from before hearts travelled (no `hearts`),
    /// the thumbs downs as before, never one for a title hearted here, and the hearts as they are.
    /// Returns whether anything changed.
    @discardableResult
    public static func mergeLikes(
        _ sent: State, hearts: inout MediaFavourites, thumbsDown: inout ThumbsDown, now: Date = Date()
    ) -> Bool {
        guard let given = sent.hearts else { return mergeThumbsDown(sent, into: &thumbsDown, hearted: hearts, now: now) }
        func moment(_ text: String) -> Date? { Released.date(text).map { min($0, now) } }
        let (heartsBefore, downBefore) = (hearts, thumbsDown)
        let off = takenOff(sent, now: now)
        hearts.take(given.map { ($0.item, $0.at.flatMap(moment)) }, takenOff: off[.hearts] ?? [:])
        thumbsDown.take(
            (sent.thumbsDown ?? []).map { ($0.item, $0.at.flatMap(moment)) }, takenOff: off[.thumbsDown] ?? [:])
        Likes.settle(hearts: &hearts, thumbsDown: &thumbsDown)
        return hearts != heartsBefore || thumbsDown != downBefore
    }

    /// Whether a device's sending may be let go of (`watching.done`) once it's been looked at: yes
    /// when it was added up for its profile (the open one, still open once it was added up; one put
    /// away, and still so; or one no longer on this Mac, which nothing will add it up for). No when its
    /// profile was switched away from, or opened, while it was being added up off the main thread: it
    /// waits with the engine, and the next look (every engine's start, a switch's included) adds it
    /// to that profile's records where they are then. Until 2026-12-24 (found by a code read) it was
    /// let go of too, and lost until the device sent its watching again.
    public static func isTaken(for profile: String, openWhenLooked: String, openNow: String) -> Bool {
        (profile == openWhenLooked) == (profile == openNow)
    }

    /// The removals from Home's rows the other side sent, added to these (2026-12-12): one not
    /// here is kept, and of two for one title and row the later; nothing is taken away. A row
    /// this app doesn't know, or a time it can't read, is left alone. Each side works out for
    /// itself when a removal has ended (`RowRemovals`), so none ever needs deleting. Returns
    /// whether anything changed.
    @discardableResult
    public static func mergeHidden(_ sent: State, into removals: inout RowRemovals) -> Bool {
        guard let hidden = sent.hidden, !hidden.isEmpty else { return false }
        return removals.add(
            hidden.compactMap { one in
                guard let row = RowRemovals.Row(rawValue: one.list), let at = Released.date(one.at) else { return nil }
                return RowRemovals.Removal(id: one.id, list: row, at: at)
            })
    }

    /// A moment as the sync writes it: "2026-10-16T05:30:00Z".
    public static func stamp(_ moment: Date) -> String {
        stamper.string(from: moment)
    }

    /// Made once (2026-11-09): one made for every moment written was most of the work of
    /// giving the engine a profile's watching, two thousand of them for a profile with a long
    /// history, seconds on the main thread at each of a paired device's syncs (a profile
    /// switch then waited behind it: the owner's "swapping between C and Zion to D, takes 19
    /// seconds"). The formatter is safe to share between threads.
    private static let stamper: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime]
        return format
    }()
}
