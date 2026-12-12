import Foundation

/// What a profile and a paired video app on a phone or tablet tell each other of what's
/// watched (the owner, 2026-10-16: "This sync only brings in watchlist, watched, progress
/// of the shows ... It adds information, doesn't remove it"): the Watchlist, every film and
/// episode watched, and where each title was got to. The shape is the home sync's
/// (docs/ENGINE_API.md, section 3: Title, Watched, Progress). Each side adds what the
/// other sent to its own: nothing is ever taken away. Since 2026-11-17 (the owner, asked
/// "Should thumbs downs travel with the sync to paired devices, the way the Watchlist and
/// what's watched do?": "yes") the titles given a thumbs down travel too (`thumbsDown`); and
/// since 2026-12-12 (the owner, asked whether a title taken out of Home's Continue Watching or
/// New Episodes should be taken out on their other devices too: "Yes, sync it") the removals
/// from those rows (`hidden`, `RowRemovals`).
public enum WatchSync {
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

        public init(_ item: MediaItem) {
            (id, type, name, poster, posterShape) = (item.id, item.type, item.name, item.poster, item.posterShape)
            (year, genres, anime) = (item.year, item.genres.isEmpty ? nil : item.genres, item.anime == true ? true : nil)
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

        public init(
            watchlist: [Title] = [], watched: [Watched] = [], progress: [Progress] = [], thumbsDown: [Title]? = nil,
            hidden: [Hidden]? = nil
        ) {
            (self.watchlist, self.watched, self.progress, self.thumbsDown) = (watchlist, watched, progress, thumbsDown)
            self.hidden = hidden
        }
    }

    /// A profile's (or an account's) watching, to send.
    public static func state(
        watchlist: Watchlist, finished: Finished, history: WatchHistory, thumbsDown: ThumbsDown = ThumbsDown(),
        removals: RowRemovals = RowRemovals()
    ) -> State {
        let watched = finished.days.sorted { $0.key < $1.key }.map { Watched(id: $0.key, at: stamp($0.value)) }
        let progress = history.entries.compactMap { entry -> Progress? in
            guard entry.kind != .video, let item = entry.item else { return nil }
            return Progress(
                id: entry.id, type: entry.kind == .series ? "series" : "movie", name: entry.name,
                poster: entry.picture, episode: entry.episodeId, detail: entry.detail,
                seconds: entry.seconds, length: entry.length, at: stamp(entry.at), title: Title(item))
        }
        return State(
            watchlist: watchlist.items.map(Title.init), watched: watched, progress: progress,
            thumbsDown: thumbsDown.items.map(Title.init),
            hidden: removals.all.map { Hidden(id: $0.id, list: $0.list.rawValue, at: stamp($0.at)) })
    }

    /// What the other side sent, added to these records: a title not on the Watchlist goes
    /// on it (after the ones there), an id not watched is watched, and of two places for a
    /// title the later one wins. Nothing is taken off, unwatched or moved back. What the
    /// owner took off this Watchlist, or marked Not Watched here, isn't put back: the other
    /// side keeps its own (`Watchlist.takenOff`, `Finished.unmarked`). Returns whether
    /// anything changed.
    @discardableResult
    public static func merge(
        _ sent: State, into watchlist: inout Watchlist, finished: inout Finished, history: inout WatchHistory
    ) -> Bool {
        let before = (watchlist.items.count, finished.days.count, history.entries)
        watchlist.add(sent.watchlist.map(\.item).filter { !watchlist.takenOff.contains($0.id) })
        for one in sent.watched where !finished.contains(one.id) && !finished.unmarked.contains(one.id) {
            finished.mark(one.id, watched: true, now: Released.date(one.at) ?? Date())
        }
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
        return before != (watchlist.items.count, finished.days.count, history.entries)
    }

    /// The thumbs downs the other side sent, added to these (2026-11-17), by the same rule as
    /// the Watchlist: one not here goes after the ones that are; one the owner took off here
    /// isn't put back (`ThumbsDown.takenOff`); and nothing is taken off. **One for a title
    /// hearted here isn't taken** (`hearted`): a heart and a thumbs down take each other off,
    /// and a sync never takes anything away, so the heart, this side's own word, stays. Returns
    /// whether anything changed.
    @discardableResult
    public static func mergeThumbsDown(
        _ sent: State, into thumbsDown: inout ThumbsDown, hearted: MediaFavourites
    ) -> Bool {
        guard let titles = sent.thumbsDown, !titles.isEmpty else { return false }
        let loved = Set(hearted.items.map(\.id))
        return thumbsDown.add(titles.map(\.item), hearted: loved.contains) > 0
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
