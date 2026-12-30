import Foundation

/// One row the Home page can show (the owner's drawing, 2026-10-08): a kind of thing
/// (songs, channels, movies, series) and which of them.
public struct HomeSection: Identifiable, Hashable, Sendable {
    public enum Group: String, CaseIterable, Sendable {
        /// `moviesAndSeries`: a row of both (Recommended From Your Favourites, 2026-11-17).
        case songs, channels, movies, series, moviesAndSeries, anime

        public var title: String {
            switch self {
            case .songs: "Songs"
            case .channels: "Channels"
            case .movies: "Movies"
            case .series: "Series"
            case .moviesAndSeries: "Movies and Series"
            case .anime: "Anime"
            }
        }

        /// What add-ons call the kind of their lists: "movie", "series" or "anime". Nil
        /// for songs and channels. (What's in a list of anime is a series or a movie.)
        public var mediaType: String? {
            switch self {
            case .movies: "movie"
            case .series: "series"
            case .anime: "anime"
            default: nil
            }
        }
    }

    public let id: String
    public let group: Group
    public let title: String
    /// A row of one genre ("movies.genre.Action"): the genre.
    public let genre: String?
    /// A row the owner made from a search by two genres: the second genre.
    public let also: String?

    public init(id: String, group: Group, title: String, genre: String? = nil, also: String? = nil) {
        (self.id, self.group, self.title, self.genre, self.also) = (id, group, title, genre, also)
    }

    /// A row made in Movie Finder or Series Finder from a search by two genres (the
    /// owner, 2026-10-08): "Custom Search Documentary + Crime".
    public static func custom(_ group: Group, _ genre: String, _ also: String) -> HomeSection {
        HomeSection(
            id: "\(group.rawValue).custom.\(genre)\(Self.joint)\(also)", group: group,
            title: "Custom Search \(genre) + \(also)", genre: genre, also: also)
    }

    /// A custom row read back from its id (they aren't in the list of rows on offer:
    /// the owner makes them). Nil for any other id.
    public init?(customID id: String) {
        let parts = id.split(separator: ".", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[1] == "custom", let group = Group(rawValue: parts[0]),
            group == .movies || group == .series
        else { return nil }
        let genres = parts[2].components(separatedBy: Self.joint)
        guard genres.count == 2, !genres[0].isEmpty, !genres[1].isEmpty else { return nil }
        self = .custom(group, genres[0], genres[1])
    }

    /// Between a custom row's two genres in its id. (Not "+" or "&": genres have those.)
    static let joint = "|and|"

    /// What kind of row it is, without its group or genre: "favourites", "continue",
    /// "genre" …
    public var kind: String {
        let parts = id.split(separator: ".", maxSplits: 2).map(String.init)
        return parts.count > 1 ? parts[1] : id
    }

    /// Every row on offer. A genre row is offered for each genre the film add-on's
    /// lists have, so the choice grows with the add-on.
    public static func all(movieGenres: [String], seriesGenres: [String]) -> [HomeSection] {
        var found: [HomeSection] = [
            .init(id: "songs.favourites", group: .songs, title: "Your Favourite Songs"),
            .init(id: "songs.recommended", group: .songs, title: "Recommended Songs"),
            .init(id: "songs.mostPlayed", group: .songs, title: "Your Most Played Songs"),
            .init(id: "songs.recentlyAdded", group: .songs, title: "Recently Added Songs"),
            .init(id: "songs.downloads", group: .songs, title: "Your Latest Downloads"),
            .init(id: "channels.continue", group: .channels, title: "Continue Watching Your Channels"),
            .init(id: "channels.recent", group: .channels, title: "Recently Watched Videos"),
            .init(id: "channels.favourites", group: .channels, title: "Your Favourite Channels"),
            .init(id: "channels.new", group: .channels, title: "New From Your Channels"),
            .init(id: "channels.unwatched", group: .channels, title: "Videos You Haven't Watched"),
            .init(id: "channels.recommended", group: .channels, title: "Recommended Channels"),
            .init(id: "channels.downloaded", group: .channels, title: "Your Downloaded Videos"),
        ]
        for (group, genres) in [(Group.movies, movieGenres), (.series, seriesGenres)] {
            let (key, things) = (group.rawValue, group.title)
            if group == .series {
                // Series with episodes out that haven't been watched, "+1, +2" (the owner,
                // 2026-10-18): out of Continue Watching, into a row of their own.
                found.append(.init(id: newEpisodes, group: group, title: "New Episodes"))
            }
            found += [
                .init(id: "\(key).continue", group: group, title: "Continue Watching \(things)"),
                .init(id: "\(key).recent", group: group, title: "Recently Watched \(things)"),
                .init(id: "\(key).favourites", group: group, title: "Your Favourite \(things)"),
                .init(id: "\(key).unwatched", group: group, title: "\(things) You Haven't Watched"),
                .init(id: "\(key).recommended", group: group, title: "Recommended \(things)"),
                .init(id: "\(key).popular", group: group, title: "Popular \(things) Now"),
                .init(id: "\(key).new", group: group, title: "New \(things)"),
                .init(id: "\(key).best", group: group, title: "Best Rated \(things)"),
                // What's in the Movies folder (2026-12-23), as the iPad's Home offers.
                .init(id: "\(key).downloaded", group: group, title: "Your Downloaded \(things)"),
            ]
            found += genres.map {
                .init(id: "\(key).genre.\($0)", group: group, title: "\($0) \(things)", genre: $0)
            }
        }
        // Films and series like the ones hearted (the owner, 2026-11-17: "If hearted, on home add
        // a list of recommendations based on those likes"): `Recommending.liked`.
        found.append(.init(id: liked, group: .moviesAndSeries, title: "Recommended From Your Favourites"))
        // Anime (2026-10-15, with the owner's Recommended row for it): from the lists of
        // anime the plugins give.
        found += [
            .init(id: "anime.recommended", group: .anime, title: "Recommended Anime"),
            .init(id: "anime.popular", group: .anime, title: "Popular Anime Now"),
            .init(id: "anime.downloaded", group: .anime, title: "Your Downloaded Anime"),
        ]
        return found
    }

    /// The Recommended rows put on a Home page that was made before they were asked for
    /// (the owner, 2026-10-15: "Give a recommended section in home. for tv shows and
    /// series, anime"): each after the last row of its kind, or at the end.
    public static let recommendedAdded = "homeRecommendedAdded"
    public static let recommended = ["series.recommended", "anime.recommended"]

    /// New Episodes (2026-10-18), and its row put once on a Home page made before it.
    public static let newEpisodes = "series.newEpisodes"
    public static let newEpisodesAdded = "homeNewEpisodesAdded"

    /// Recommended From Your Favourites (2026-11-17), and its row put once on a Home page made
    /// before it.
    public static let liked = "moviesAndSeries.liked"
    public static let likedAdded = "homeLikedAdded"

    /// The page as it starts, before the owner has changed it: their drawing's rows, and
    /// New Episodes before the films' Continue Watching.
    public static let standard = [
        "songs.favourites", "songs.recommended", "channels.continue", "channels.favourites",
        "channels.recommended", newEpisodes, "movies.continue", "movies.popular", "series.continue",
        "series.popular",
    ]
}

/// Which rows the owner's Home page shows, in their order (the page's Overview edits it).
public struct HomeLayout: Equatable, Sendable {
    public private(set) var shown: [String]

    public init(_ shown: [String] = HomeSection.standard) {
        var seen = Set<String>()
        self.shown = shown.filter { seen.insert($0).inserted }
    }

    public func shows(_ id: String) -> Bool { shown.contains(id) }

    /// Put a row on the page (at the end), or take it off.
    public mutating func set(_ id: String, shown on: Bool) {
        if on, !shown.contains(id) { shown.append(id) }
        if !on { shown.removeAll { $0 == id } }
    }

    /// The Recommended rows (`HomeSection.recommended`) put on the page once: each after
    /// the last row of its kind (anime's after the series'), or at the end.
    public mutating func addRecommended() {
        for id in HomeSection.recommended where !shown.contains(id) {
            let kind = String(id.prefix { $0 != "." })
            let after = kind == "anime" ? ["anime.", "series."] : [kind + "."]
            let rows = shown
            if let last = after.compactMap({ prefix in rows.lastIndex { $0.hasPrefix(prefix) } }).first {
                shown.insert(id, at: last + 1)
            } else {
                shown.append(id)
            }
        }
    }

    /// New Episodes put on the page once (the owner, 2026-10-18): before the first of the
    /// films' Continue Watching rows, or at the end.
    public mutating func addNewEpisodes() {
        guard !shown.contains(HomeSection.newEpisodes) else { return }
        let continuing = ["movies.continue", "series.continue", "anime.continue"]
        let at = shown.firstIndex(where: continuing.contains) ?? shown.endIndex
        shown.insert(HomeSection.newEpisodes, at: at)
    }

    /// Recommended From Your Favourites put on the page once (2026-11-17): after the films' and
    /// series' Recommended rows, else after the last row of films or series, or at the end.
    public mutating func addLiked() {
        guard !shown.contains(HomeSection.liked) else { return }
        let rows = shown
        let after = rows.lastIndex { $0 == "movies.recommended" || $0 == "series.recommended" }
            ?? rows.lastIndex { $0.hasPrefix("movies.") || $0.hasPrefix("series.") }
        shown.insert(HomeSection.liked, at: after.map { $0 + 1 } ?? shown.endIndex)
    }

    /// Move a row one place up (-1) or down (1).
    public mutating func move(_ id: String, by step: Int) {
        guard let from = shown.firstIndex(of: id), shown.indices.contains(from + step) else { return }
        shown.swapAt(from, from + step)
    }

    /// Put the rows in this order (the page's list, after one was dragged). A row that's
    /// chosen but not in `ids` (it isn't on offer just now) stays where it is on the page
    /// (2026-12-28: with the plugins out of reach, their rows all went to the end).
    public mutating func arrange(_ ids: [String]) {
        var seen = Set<String>()
        var wanted = ids.filter { shown.contains($0) && seen.insert($0).inserted }.makeIterator()
        shown = shown.map { seen.contains($0) ? wanted.next() ?? $0 : $0 }
    }

    /// The rows on the page that the owner made in a Finder. Customise Home lists the ones that were
    /// there as it opened for as long as it's open, on the page or off it (2026-12-30: one taken off
    /// was in no list any more, so a slip couldn't be put right, and nothing said it had gone).
    public var made: [HomeSection] { shown.compactMap(HomeSection.init(customID:)) }

    /// The rows to draw: the chosen ones that are still on offer, in order.
    public func sections(from all: [HomeSection]) -> [HomeSection] {
        let known = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return shown.compactMap { known[$0] ?? HomeSection(customID: $0) }
    }

    public static let key = "homeLayout"

    public static func saved(in defaults: UserDefaults = .standard) -> HomeLayout {
        (defaults.array(forKey: key) as? [String]).map(HomeLayout.init) ?? HomeLayout()
    }

    public func save(in defaults: UserDefaults = .standard) {
        defaults.set(shown, forKey: Self.key)
    }
}

/// What has been watched, for Home's "Continue Watching" and "Recently Watched": channel
/// videos, movies and series' episodes. Kept by the app on this Mac, newest first;
/// nothing of it is in the library or sent anywhere.
public struct WatchHistory: Equatable, Sendable {
    public struct Entry: Codable, Identifiable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case video, movie, series }

        /// What it is: a video's id, or a film's or series' id from its add-on.
        public let id: String
        public let kind: Kind
        public let name: String
        /// A video's channel, or an episode ("S1 E2 · Pilot").
        public let detail: String?
        public let picture: String?
        /// A channel video's channel, so its page can be opened.
        public let channelId: String?
        /// A film or series as its list gave it, so its page can be opened again.
        public let item: MediaItem?
        public var seconds: Double
        public var length: Double
        public var at: Date
        /// The way a film or an episode was played, and the name it was played under, so
        /// a click on it in Continue Watching plays it again from where it was left
        /// (the owner, 2026-10-12) without its page being gone through. Nil for a video,
        /// which is played by its id, and for one watched before this was remembered.
        public var stream: MediaStream?
        public var playName: String?
        /// A series' episode that was played, and the add-on whose way to play it was:
        /// what's needed to play the one after it by itself (`NextEpisode`). Nil for
        /// anything else, and for one watched before this was remembered.
        public var episodeId: String?
        public var source: String?
        /// How the series was last played on this Mac, kept when another device has gone on to
        /// another episode of it (2026-12-23), so one begun there plays here at a click, by the
        /// next-episode rule. This Mac's alone: a sync neither sends nor brings it.
        public var lastPlayed: NextEpisode.Played?

        public init(
            id: String, kind: Kind, name: String, detail: String? = nil, picture: String? = nil,
            channelId: String? = nil, item: MediaItem? = nil, seconds: Double = 0,
            length: Double = 0, at: Date = Date()
        ) {
            (self.id, self.kind, self.name, self.detail, self.picture) = (id, kind, name, detail, picture)
            (self.channelId, self.item, self.seconds, self.length, self.at) =
                (channelId, item, seconds, length, at)
        }

        /// What's remembered when a film, or an episode of a series, is played from its
        /// page: the film, or the series with the episode it has got to ("S1 E3 · Its Title"). A
        /// number or a title that's missing or empty is left out, so an untitled episode is
        /// "S1 E3", not "S1 E3 · ".
        public static func watching(_ item: MediaItem, episode: MediaDetails.Video? = nil) -> Entry {
            let about = episode.map {
                [$0.number, $0.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            }
            return Entry(
                id: item.id, kind: item.type == "series" ? .series : .movie, name: item.name, detail: about,
                picture: item.poster, item: item)
        }

        /// Part way through: begun, and not past the mark that's all of it (the owner,
        /// 2026-10-15: nine tenths; the rest is the credits, `Finished.mark`).
        public var isUnfinished: Bool {
            length > 0 && seconds >= FilmPositions.startS && progress < Finished.mark
        }

        /// How far through it is, 0 to 1.
        public var progress: Double { length > 0 ? min(max(seconds / length, 0), 1) : 0 }

        /// Where it was left, and when, for opening it there (`FilmPositions.start`): part way
        /// through, or its beginning (0) when it was watched to its end, here or on a paired device
        /// (2026-12-24: with no place then, this Mac's own old one won, and a film finished
        /// elsewhere opened part way through). One only started, with no place and no length yet,
        /// or hardly begun, is never a place.
        public var place: FilmPositions.Place? {
            guard length > 0, seconds >= FilmPositions.startS else { return nil }
            let over = FilmPositions.isOver(seconds, of: length)
            return FilmPositions.Place(seconds: over ? 0 : seconds, at: at)
        }

        /// Left part way, for Continue Watching: part way through (`isUnfinished`), and not
        /// marked watched since it was last played (2026-11-11: a film, or a whole series from
        /// its card, marked watched by the owner, here or on a paired device, isn't carried on
        /// with). One watched again part way after it was marked still is.
        public func isPartWay(finished: Finished) -> Bool {
            guard isUnfinished else { return false }
            guard let own = kind == .series ? episodeId : id, let marked = finished.day(of: own) else { return true }
            return marked <= at
        }

        /// A series between episodes: the episode it's at was played to its end (here,
        /// or as `finished` has it from elsewhere) and isn't being watched again part way.
        /// Continue Watching plays the episode after it (2026-10-18).
        public func isBetweenEpisodes(finished: Finished) -> Bool {
            guard kind == .series, !isPartWay(finished: finished), let episodeId else { return false }
            return progress >= Finished.mark || finished.contains(episodeId)
        }

        /// How its episode was played (the add-on and the quality), for playing the next
        /// one the same way (`NextEpisode`). Nil when that isn't known: one watched before
        /// it was remembered, or one from a sync or an import.
        /// Nor from a file on this Mac (2026-12-23): it has no plugin and no quality to match,
        /// and the next one was looked for in "a quality nobody knows".
        public var played: NextEpisode.Played? {
            guard kind == .series else { return nil }
            guard let source, let stream, !stream.isFile else { return lastPlayed }
            return NextEpisode.Played(addonId: source, quality: stream.quality)
        }
    }

    /// Entries kept at most (1,000 since 2026-10-16: a Stremio import brings a few hundred).
    public static let most = 1000
    /// The videos watched last stay, however many films and series there are.
    static let leastVideos = 200
    public private(set) var entries: [Entry]

    /// The entries, put in order of when each was last watched, the latest first (a tie
    /// keeps the order given): what Continue Watching and Recently Watched go by.
    public init(_ entries: [Entry] = []) {
        self.entries = entries.enumerated()
            .sorted { ($0.element.at, $1.offset) > ($1.element.at, $0.offset) }
            .map(\.element)
    }

    /// Something was started, or has moved on: it goes to the front. An entry for the
    /// same thing keeps its place in the film if the new one doesn't know it yet; a
    /// series' only if it's the same episode (the next one starts at its beginning).
    /// A video starting again (it comes with its length and no place) keeps the place it was left
    /// at, unless it was watched past nine tenths (2026-12-23, the second audit: clicked on its
    /// channel's page, in Video Finder or on the calendar, an hour into a podcast was wiped).
    /// `over`: it's been watched since it was left there, so that place is done with, and it's at its end
    /// (2026-12-29: a film marked watched by hand, then played by a way that never started, had its old place
    /// back, dated now: the next way opened there, and it was in Continue Watching again, on every device).
    public mutating func watched(_ entry: Entry, over: Bool = false) {
        var fresh = entry
        if let old = entries.first(where: { $0.id == entry.id }),
            entry.length == 0 || (entry.seconds < FilmPositions.startS && old.isUnfinished),
            old.episodeId == entry.episodeId || entry.episodeId == nil
        {
            (fresh.seconds, fresh.length) = (over && old.isUnfinished ? old.length : old.seconds, old.length)
        }
        // Played from its file now, it's still known how it was played before that.
        if fresh.lastPlayed == nil { fresh.lastPlayed = entries.first { $0.id == entry.id }?.played }
        entries.removeAll { $0.id == entry.id }
        entries.insert(fresh, at: 0)
        entries = Self.fitting(entries)
    }

    /// The entries there's room for, the latest first as given. **Videos make way before films and series**
    /// (2026-12-29: with a few videos a day, a film left part way was gone from Continue Watching some months
    /// on, and its place with it, with nothing said), but for the last `leastVideos` of them.
    static func fitting(_ entries: [Entry]) -> [Entry] {
        guard entries.count > most else { return entries }
        let videos = entries.lazy.filter { $0.kind == .video }.count
        var tooMany = min(entries.count - most, max(videos - leastVideos, 0))
        var kept: [Entry] = []
        for entry in entries.reversed() {
            if tooMany > 0, entry.kind == .video { tooMany -= 1 } else { kept.append(entry) }
        }
        return Array(kept.reversed().prefix(most))
    }

    /// Where something has got to. It's being watched now, so it's the one watched last:
    /// it goes before everything watched earlier (2026-10-18; it used to keep its place,
    /// and a sync or an import, which go by when each was watched, moved it).
    public mutating func place(_ id: String, seconds: Double, length: Double, now: Date = Date()) {
        guard length > 0, let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var entry = entries.remove(at: index)
        (entry.seconds, entry.length, entry.at) = (seconds, length, now)
        entries.insert(entry, at: entries.firstIndex { $0.at <= now } ?? entries.endIndex)
    }

    /// It's being watched again, though watched before, and a mark has just been put back on it
    /// (Edit → Undo, 2026-12-23): its place is newer than the mark, by a second, since devices weigh
    /// them to the second. So it stays in Continue Watching.
    public mutating func stillBeingWatched(_ id: String, now: Date = Date()) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var entry = entries.remove(at: index)
        entry.at = now.addingTimeInterval(1)
        entries.insert(entry, at: 0)
    }

    public mutating func forget(_ id: String) { entries.removeAll { $0.id == id } }

    /// Where a video left part way goes on from whenever its turn comes: clicked, by Next, or by itself
    /// after the one before (2026-12-29: only the one clicked did, and an hour into a podcast was
    /// written over ten seconds after its turn came). 0 with no place, or past nine tenths.
    public func placeToGoOn(_ id: String) -> Double {
        entries.first { $0.id == id && $0.kind == .video && $0.isUnfinished }?.seconds ?? 0
    }

    /// Past this much of something, it has been begun in earnest: the owner's mark
    /// (2026-10-12) for what still counts as not watched.
    public static let begun = 0.25

    /// Whether this has been watched past the mark. Something never played hasn't.
    public func isBegun(_ id: String) -> Bool {
        entries.first { $0.id == id }.map { $0.progress > Self.begun } ?? false
    }

    public func recent(_ kind: Entry.Kind) -> [Entry] { entries.filter { $0.kind == kind } }

    /// The films, or the series, that have been watched, the latest first, as their
    /// lists gave them: the Watched list of Movie Finder and Series Finder.
    public func watched(_ kind: Entry.Kind) -> [MediaItem] { recent(kind).compactMap(\.item) }
    public func unfinished(_ kind: Entry.Kind) -> [Entry] { recent(kind).filter(\.isUnfinished) }

    /// Home's Continue Watching Series: the series to carry on with, the one watched last
    /// first (the owner, 2026-10-18: "It should always be the one that was last watched").
    /// One part way through an episode, as a film is; and one between episodes, that has
    /// an episode played to its end and isn't caught up with its latest episode out
    /// (`SeriesProgress`): the episode it's at was finished, or is the next one, not begun
    /// yet. Before this a series between episodes left the row, so the one being watched
    /// an episode after another, the next starting by itself, was hardly ever in it.
    /// A series with new episodes ("+1, +2": `SeriesProgress.newEpisodes`) is in Home's
    /// New Episodes instead (the owner, 2026-10-18), not here; unless it has been watched
    /// since the newest of them came out: then it's being watched through, and it's here too
    /// (2026-11-11: a series on the Watchlist has every episode after the last one watched as
    /// new, so the one being watched left this row, and the owner found "continue watching
    /// didnt show that show first").
    ///
    /// A series with a thumbs down (`quiet`, 2026-11-17) is watched by the quiet rule
    /// (`SeriesProgress.isWatched`'s `quietly`): one the owner had caught up with isn't carried
    /// on with for an episode out since, which would say there's a new one.
    public func continuing(finished: Finished, progress: SeriesProgress, quiet: Set<String> = []) -> [Entry] {
        // The series with an episode played to its end. An episode's id is its series'
        // and then its season and number ("tt0944947:1:2"; Kitsu's "kitsu:7442:2"), so
        // its series' id is the start of it, up to one of its colons.
        var begun = Set<String>()
        for episode in finished.days.keys {
            var start = episode[...]
            while let colon = start.lastIndex(of: ":") {
                start = start[..<colon]
                begun.insert(String(start))
            }
        }
        return recent(.series).filter { entry in
            if !progress.newEpisodes(entry.id, finished: finished).isEmpty,
                entry.at <= progress.newSince(entry.id) ?? .distantFuture
            {
                return false
            }
            // Watched to its latest episode, and played again since: being rewatched (2026-11-11).
            return entry.isPartWay(finished: finished)
                || (begun.contains(entry.id)
                    && (!progress.isWatched(entry.id, finished: finished, quietly: quiet.contains(entry.id))
                        || progress.isRewatching(entry, finished: finished)))
        }
    }

    public static let key = "watchHistory"

    public static func saved(in defaults: UserDefaults = .standard) -> WatchHistory {
        WatchHistory(KeptRecords.list(Entry.self, key: key, in: defaults) ?? [])  // entry by entry
    }

    public func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.key) }
    }
}

/// The movies and series the owner has marked as favourites (the heart on a film's page).
/// Kept by the app on this Mac, newest first. **Since 2026-12-23 they travel with the sync** (the
/// owner's yes to "Hearts on films and series sync, as the Watchlist does"): each heart given from
/// then on has its time (`added`), each taken off is remembered with its time (`takenOffAt`), and the
/// newer word wins, both ways, as for the Watchlist (`TakenOff`). A heart and a thumbs down for one
/// title are never both kept (`Likes`). Channels and videos aren't kept here, and never travel.
public struct MediaFavourites: Equatable, Sendable {
    public private(set) var items: [MediaItem]
    /// The same, by id.
    public private(set) var ids: Set<String>
    /// When each was given its heart, when known (from this version on, or from a device that knew):
    /// sent as its title's `at`. Newest first by it; those with none after, in the order they had.
    public private(set) var added: [String: Date]
    /// When each heart was taken off (by its button, or by a thumbs down given), from this version
    /// on: sent as `takenOff` lines ("hearts"), so it's taken off on every device.
    public private(set) var takenOffAt: [String: Date]

    public init(_ items: [MediaItem] = [], added: [String: Date] = [:], takenOffAt: [String: Date] = [:]) {
        var seen = Set<String>()
        self.items = items.filter { seen.insert($0.id).inserted }
        ids = seen
        self.added = added.filter { seen.contains($0.key) }
        self.takenOffAt = takenOffAt
    }

    public func contains(_ item: MediaItem) -> Bool { ids.contains(item.id) }
    public func contains(_ id: String) -> Bool { ids.contains(id) }

    /// Give it a heart, at the front, now; or, if it has one, take it off.
    public mutating func toggle(_ item: MediaItem, now: Date = Date()) {
        if contains(item) {
            remove(item.id, now: now)
        } else {
            items.insert(item, at: 0)
            ids.insert(item.id)
            added[item.id] = now
            takenOffAt[item.id] = nil
        }
    }

    /// Take its heart off, if it has one (a thumbs down given: they take each other off). It's
    /// remembered as taken off now, which goes to the other devices.
    public mutating func remove(_ id: String, now: Date = Date()) {
        lose(id, at: now)
    }

    /// Its heart taken off, with a take-off at `at`, or with none when there's no time to date it
    /// by (`Likes.settle`: a heart and a thumbs down with no time on either).
    mutating func lose(_ id: String, at: Date?) {
        guard ids.remove(id) != nil else { return }
        items.removeAll { $0.id == id }
        added[id] = nil
        if let at {
            takenOffAt[id] = at
            TakenOff.trim(&takenOffAt)
        }
    }

    /// Hearts from a paired video app or an export, with when each was given, and its take-offs, by
    /// the newer word (`TakenOff`): one not here goes in by its time, as on the Watchlist. Returns
    /// whether anything changed.
    @discardableResult
    public mutating func take(_ others: [(item: MediaItem, at: Date?)], takenOff lines: [String: Date]) -> Bool {
        TakenOff.take(
            others, takenOff: lines, items: &items, ids: &ids, added: &added, off: &takenOffAt, before: [],
            byTime: true)
    }

    public func of(type: String) -> [MediaItem] { items.filter { $0.type == type } }

    public static let key = "mediaFavourites"
    public static let addedKey = "mediaFavouritesAdded"
    public static let takenOffAtKey = "mediaFavouritesTakenOffAt"

    public static func saved(in defaults: UserDefaults = .standard) -> MediaFavourites {
        MediaFavourites(
            KeptRecords.list(MediaItem.self, key: key, in: defaults) ?? [],  // entry by entry
            added: TakenOff.decoded(defaults, addedKey), takenOffAt: TakenOff.decoded(defaults, takenOffAtKey))
    }

    public func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Self.key) }
        TakenOff.encode(added, in: defaults, Self.addedKey)
        TakenOff.encode(takenOffAt, in: defaults, Self.takenOffAtKey)
    }
}

/// A heart and a thumbs down for one title are never both kept (2026-12-23, the same on every
/// device and the engine's docs): **the later wins**, whichever side each came from, and the one that
/// loses is taken off with a take-off at the winner's time, which travels. If only one has a time,
/// that one wins; if neither has, or both the same moment, the heart stays (and with neither, the
/// thumbs down goes with no take-off: there's no time to date one by).
public enum Likes {
    /// Returns whether anything changed.
    @discardableResult
    public static func settle(hearts: inout MediaFavourites, thumbsDown: inout ThumbsDown) -> Bool {
        let both = hearts.ids.intersection(thumbsDown.ids)
        for id in both.sorted() {
            switch (hearts.added[id], thumbsDown.added[id]) {
            case let (heart?, down?) where TakenOff.second(down) > TakenOff.second(heart):
                hearts.lose(id, at: down)
            case let (heart?, _):
                thumbsDown.lose(id, at: heart)
            case let (nil, down?):
                hearts.lose(id, at: down)
            case (nil, nil):
                thumbsDown.lose(id, at: nil)
            }
        }
        return !both.isEmpty
    }
}

/// The movies and series the owner has given a thumbs down (the owner, 2026-11-17: "add a
/// thumbs down on series page, and movie page, if thumbed down, dont recommend them ... if
/// marked as watched, But thumbed down, it wont show as recommended and wont say when theres
/// new episodes"). Beside the heart on a film's or a series' page, and in a card's right-click
/// menu. Kept by the app on this Mac, a profile's own, the newest first; nothing of it is in the
/// library. **Given to a paired video app with the profile's watching, and taken from one**
/// (2026-11-17, the owner's yes: `WatchSync`); **since 2026-12-20 taking one off travels too**
/// (the owner, of the Watchlist, Mark as Not Watched and a thumbs down taken off: "Yes, all
/// three"), the newer word winning both ways (`TakenOff`).
///
/// What it does: the title is never recommended, and doesn't count towards the taste the
/// Recommended rows are made from (`Recommending`); a series never says it has new episodes
/// (`SeriesProgress`'s `quiet`), and one the owner had watched to its end stays watched when a
/// new episode comes out. Everything else stays as it was: on the Watchlist, watched, found
/// by a search. **A thumbs down and a heart take each other off** (`AppModel`): a title is liked
/// or it isn't.
public struct ThumbsDown: Equatable, Sendable {
    public private(set) var items: [MediaItem]
    /// The same, by id: asked for every series and every title a Recommended row shows.
    public private(set) var ids: Set<String>
    /// Titles whose thumbs down the owner took off here **before take-offs travelled** (by its
    /// button, or by giving a heart), by id, with no time: a sync never puts one back, until the
    /// owner gives it a thumbs down here again (2026-11-17). Never sent (`TakenOff`).
    public private(set) var takenOff: Set<String>
    /// When each was given its thumbs down, when known (since 2026-12-20, or from a device that
    /// knew): sent as its title's `at`, and the only time a take-off is weighed against.
    public private(set) var added: [String: Date]
    /// When each thumbs down was taken off, since 2026-12-20: sent as `takenOff` lines
    /// ("thumbsDown"), so it's taken off on every device. The newer word wins (`TakenOff`).
    public private(set) var takenOffAt: [String: Date]

    public init(
        _ items: [MediaItem] = [], takenOff: Set<String> = [], added: [String: Date] = [:],
        takenOffAt: [String: Date] = [:]
    ) {
        var seen = Set<String>()
        self.items = items.filter { seen.insert($0.id).inserted }
        ids = seen
        self.takenOff = takenOff
        self.added = added.filter { seen.contains($0.key) }
        self.takenOffAt = takenOffAt
    }

    public func contains(_ id: String) -> Bool { ids.contains(id) }
    public func contains(_ item: MediaItem) -> Bool { ids.contains(item.id) }

    /// Give it a thumbs down, at the front, now; or, if it has one, take it off.
    public mutating func toggle(_ item: MediaItem, now: Date = Date()) {
        if contains(item) {
            remove(item.id, now: now)
        } else {
            items.insert(item, at: 0)
            ids.insert(item.id)
            added[item.id] = now
            takenOff.remove(item.id)
            takenOffAt[item.id] = nil
        }
    }

    /// Take its thumbs down off, if it has one (a heart given: they take each other off). It's
    /// remembered as taken off now, which goes to the other devices (2026-12-20).
    public mutating func remove(_ id: String, now: Date = Date()) {
        lose(id, at: now)
    }

    /// Its thumbs down taken off, with a take-off at `at`, or with none when there's no time to
    /// date it by (`Likes.settle`).
    mutating func lose(_ id: String, at: Date?) {
        guard ids.remove(id) != nil else { return }
        items.removeAll { $0.id == id }
        added[id] = nil
        if let at {
            takenOffAt[id] = at
            TakenOff.trim(&takenOffAt)
        }
    }

    /// Thumbs downs from elsewhere with no times: the same as `take` with none. Returns how many
    /// were added.
    @discardableResult
    public mutating func add(_ others: [MediaItem], hearted: (String) -> Bool = { _ in false }) -> Int {
        let before = items.count
        _ = take(others.map { ($0, nil) }, takenOff: [:], hearted: hearted)
        return items.count - before
    }

    /// Thumbs downs from a paired video app, with when each was given, and its take-offs
    /// (`WatchSync.mergeThumbsDown`), by the newer word (`TakenOff`): one not here goes after the
    /// ones that are, in the order given. **One for a title `hearted` here isn't taken** (the heart
    /// is this side's own word; it isn't remembered as taken off, so the thumbs down comes with
    /// the next sync once the heart is gone). Returns whether anything changed.
    @discardableResult
    public mutating func take(
        _ others: [(item: MediaItem, at: Date?)], takenOff lines: [String: Date],
        hearted: (String) -> Bool = { _ in false }
    ) -> Bool {
        TakenOff.take(
            others, takenOff: lines, items: &items, ids: &ids, added: &added, off: &takenOffAt, before: takenOff,
            refused: hearted)
    }

    /// These titles without the ones with a thumbs down, in their order: what the Watchlist page
    /// shows (the owner, 2026-11-17: "Anything that is thumbed down, but Watchlisted doesnt
    /// appear on the watchlist"). They're still on the list itself.
    public func without(_ titles: [MediaItem]) -> [MediaItem] {
        ids.isEmpty ? titles : titles.filter { !ids.contains($0.id) }
    }

    public static let key = "mediaThumbsDown"
    public static let takenOffKey = "mediaThumbsDownTakenOff"
    public static let addedKey = "mediaThumbsDownAdded"
    public static let takenOffAtKey = "mediaThumbsDownTakenOffAt"

    public static func saved(in defaults: UserDefaults = .standard) -> ThumbsDown {
        let items = KeptRecords.list(MediaItem.self, key: key, in: defaults)  // entry by entry
        let off = defaults.stringArray(forKey: takenOffKey) ?? []
        return ThumbsDown(
            items ?? [], takenOff: Set(off), added: TakenOff.decoded(defaults, addedKey),
            takenOffAt: TakenOff.decoded(defaults, takenOffAtKey))
    }

    public func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Self.key) }
        defaults.set(takenOff.sorted(), forKey: Self.takenOffKey)
        TakenOff.encode(added, in: defaults, Self.addedKey)
        TakenOff.encode(takenOffAt, in: defaults, Self.takenOffAtKey)
    }
}

/// The Watchlist: the movies and series the owner means to watch, put on it from a film's
/// or a series' own page (the owner, 2026-10-14: "say you click on a tv show, you can add
/// it to watchlist"). Kept by the app on this Mac, the newest first; nothing of it is in
/// the library. What's been watched is `WatchHistory`'s, and shows as a green check on
/// the same cards. **Taking a title off travels with the sync** (2026-12-20, the owner: "yes,
/// taking things off watchlist affect other devices, that rule so that nothing important was
/// lost in music"), the newer word winning both ways (`TakenOff`).
public struct Watchlist: Equatable, Sendable {
    public private(set) var items: [MediaItem]
    /// What's on it, by id.
    private var ids: Set<String>
    /// Titles the owner took off this list **before take-offs travelled**, by id, with no time:
    /// a sync never puts one back, until the owner puts it on again here (2026-10-16). Never
    /// sent (`TakenOff`).
    public private(set) var takenOff: Set<String>
    /// When each title was put on the list, when known (since 2026-12-20, or from a device that
    /// knew): sent as its title's `at`, and the only time a take-off is weighed against.
    public private(set) var added: [String: Date]
    /// When each title was taken off, since 2026-12-20: sent as `takenOff` lines ("watchlist"),
    /// so it's taken off on every device. The newer word wins (`TakenOff`).
    public private(set) var takenOffAt: [String: Date]
    /// When this Mac first saw a title on the list that has no `added` (2026-12-20): what its
    /// new episodes count from while none of it is watched (`since`). Kept here only: never
    /// sent, never weighed against a take-off.
    public private(set) var firstSeen: [String: Date]

    public init(
        _ items: [MediaItem] = [], takenOff: Set<String> = [], added: [String: Date] = [:],
        takenOffAt: [String: Date] = [:], firstSeen: [String: Date] = [:]
    ) {
        self.items = items
        self.takenOff = takenOff
        let ids = Set(items.map(\.id))
        self.ids = ids
        self.added = added.filter { ids.contains($0.key) }
        self.takenOffAt = takenOffAt
        self.firstSeen = firstSeen.filter { ids.contains($0.key) }
    }

    public func contains(_ item: MediaItem) -> Bool { ids.contains(item.id) }
    public func contains(id: String) -> Bool { ids.contains(id) }

    /// Put it on the list, at the front, now; or, if it's on it, take it off, remembered with
    /// the time, which goes to the other devices (2026-12-20).
    public mutating func toggle(_ item: MediaItem, now: Date = Date()) {
        if contains(item) {
            items.removeAll { $0.id == item.id }
            ids.remove(item.id)
            (added[item.id], firstSeen[item.id]) = (nil, nil)
            takenOffAt[item.id] = now
            TakenOff.trim(&takenOffAt)
        } else {
            items.insert(item, at: 0)
            ids.insert(item.id)
            added[item.id] = now
            takenOff.remove(item.id)
            takenOffAt[item.id] = nil
        }
    }

    /// What a series' new episodes count from while none of it is watched (2026-12-20, the
    /// owner: "new epiodes if followed in general, watched or unwatched"; following is being on
    /// the Watchlist): when it was put on, or else when this Mac first saw it there. Nil off
    /// the list.
    public func since(_ id: String) -> Date? { added[id] ?? firstSeen[id] }

    /// Titles on the list with no time it was put on: this Mac sees them first now (a list from
    /// before 2026-12-20, an import's, or one from a device that didn't say). Returns whether
    /// any was.
    @discardableResult
    public mutating func seeFirst(now: Date = Date()) -> Bool {
        var saw = false
        for item in items where added[item.id] == nil && firstSeen[item.id] == nil {
            firstSeen[item.id] = now
            saw = true
        }
        return saw
    }

    /// The films ("movie"), or the series ("series"), on the list.
    public func of(type: String) -> [MediaItem] { items.filter { $0.type == type } }

    /// The list put in the order the sync keeps (`TakenOff.place`), for titles that landed at the
    /// bottom before it did (2026-12-23): newest put on first, the ones with no time after them.
    /// Every change keeps that order, so after the first time this changes nothing. Returns whether
    /// it changed the order.
    @discardableResult
    public mutating func putInOrder() -> Bool { TakenOff.ordered(&items, added: added) }

    /// Titles from elsewhere with no times (an import): those not on the list already go after
    /// the ones that are, in the order given, but never one taken off here (with no time it's
    /// older than any take-off, 2026-12-20; else it would be on the list and sent as taken off at
    /// once: 2026-12-21, found by a review). Nothing is taken off. Returns how many were added.
    @discardableResult
    public mutating func add(_ others: [MediaItem]) -> Int {
        let fresh = others.filter {
            takenOffAt[$0.id] == nil && !takenOff.contains($0.id) && ids.insert($0.id).inserted
        }
        items += fresh
        return fresh.count
    }

    /// A paired video app's list, with when each was put on, and its take-offs (`WatchSync.merge`),
    /// by the newer word (`TakenOff`): one not here goes in by when it was put on (before the first
    /// that's older or has no time, after any of the same time; one with no time after the timed
    /// ones: `TakenOff.place`, 2026-12-23); one taken off there later than it was put on here is
    /// taken off here. Returns whether anything changed.
    @discardableResult
    public mutating func take(_ others: [(item: MediaItem, at: Date?)], takenOff lines: [String: Date]) -> Bool {
        let changed = TakenOff.take(
            others, takenOff: lines, items: &items, ids: &ids, added: &added, off: &takenOffAt, before: takenOff,
            byTime: true)
        if changed { firstSeen = firstSeen.filter { ids.contains($0.key) && added[$0.key] == nil } }
        return changed
    }

    public static let key = "watchlist"
    public static let takenOffKey = "watchlistTakenOff"
    public static let addedKey = "watchlistAdded"
    public static let takenOffAtKey = "watchlistTakenOffAt"
    public static let firstSeenKey = "watchlistFirstSeen"

    public static func saved(in defaults: UserDefaults = .standard) -> Watchlist {
        let items = KeptRecords.list(MediaItem.self, key: key, in: defaults)  // entry by entry
        let off = defaults.stringArray(forKey: takenOffKey) ?? []
        return Watchlist(
            items ?? [], takenOff: Set(off), added: TakenOff.decoded(defaults, addedKey),
            takenOffAt: TakenOff.decoded(defaults, takenOffAtKey), firstSeen: TakenOff.decoded(defaults, firstSeenKey))
    }

    public func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Self.key) }
        defaults.set(takenOff.sorted(), forKey: Self.takenOffKey)
        TakenOff.encode(added, in: defaults, Self.addedKey)
        TakenOff.encode(takenOffAt, in: defaults, Self.takenOffAtKey)
        TakenOff.encode(firstSeen, in: defaults, Self.firstSeenKey)
    }
}

/// A Home row shows whole cards only, as many as fit, and pages through the rest.
public enum HomePaging {
    /// How many whole cards `card` wide, `gap` apart, fit across `room`: at least one.
    public static func fitting(_ room: Double, card: Double, gap: Double) -> Int {
        guard card > 0, room.isFinite else { return 1 }
        return max(Int((room + gap) / (card + gap)), 1)
    }
}
