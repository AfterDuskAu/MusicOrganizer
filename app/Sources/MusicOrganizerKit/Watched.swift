import Foundation

/// What's been watched to its end (the owner, 2026-10-15: "movie from start to 90%. this
/// 10% accounts for credits"): a movie played to nine tenths of it, and each episode of a
/// series the same way. Kept by the app on this Mac by the film's or the episode's id,
/// with when it was finished; nothing of it is in the library, and it goes to the paired video
/// apps with the profile's watching (`WatchSync`). Watching it again doesn't take it off: the
/// owner does that from an episode's or a card's menu, and since 2026-12-20 that travels too
/// (`unmarkedAt`).
public struct Finished: Equatable, Sendable {
    /// How much of a film or an episode is all of it: the rest is its credits.
    public static let mark = 0.9
    /// Ids kept at most. **As many as the sync carries** (the engine's `sharing.MOST_WATCHED`,
    /// 2026-11-13):
    /// it was 5,000, and marking whole series as watched is every episode of them (Law & Order:
    /// SVU alone is 524), so a few series filled it and each new mark quietly forgot the one
    /// marked longest ago — the owner found their checks gone on the iPad. Never let this be
    /// smaller than what a sync carries, or what's kept here can't reach the other apps either.
    /// 50,000 at first; 75,000 at the owner's word the next day, after Account C's marks were
    /// recovered from Stremio and they asked for the room.
    public static let most = 75_000

    public private(set) var days: [String: Date]
    /// Films and episodes the owner marked Not Watched here **before take-offs travelled**, by
    /// id, with no time: a sync never marks one watched again (2026-10-16), until it's watched or
    /// marked watched here. Never sent: stamped with a time now, one could take a film off another
    /// device where it was watched again since (2026-12-20).
    public private(set) var unmarked: Set<String>
    /// Films and episodes marked Not Watched since 2026-12-20 (the owner: "Yes, all three"), by
    /// id, with when: sent with the watching as `takenOff` lines ("watched"), so they're
    /// unmarked on every device. **The newer word wins** (`take(watched:at:)`,
    /// `take(unmarked:at:)`). The newest `TakenOff.most` are kept.
    public private(set) var unmarkedAt: [String: Date]

    public init(_ days: [String: Date] = [:], unmarked: Set<String> = [], unmarkedAt: [String: Date] = [:]) {
        self.days = days
        self.unmarked = unmarked
        self.unmarkedAt = unmarkedAt
    }

    public func contains(_ id: String) -> Bool { days[id] != nil }
    public func day(of id: String) -> Date? { days[id] }

    /// Where a film or an episode has got to, `seconds` of `length`. Returns whether this
    /// is what finished it.
    @discardableResult
    public mutating func played(_ id: String, to seconds: Double, of length: Double, now: Date = Date()) -> Bool {
        guard length > 0, seconds >= length * Self.mark, days[id] == nil else { return false }
        mark(id, watched: true, now: now)
        return true
    }

    /// Watched to its end again, in a showing that began at `opened`: the day it was watched is this one now
    /// (2026-12-29: it kept the first, so a Not Watched given on another device between the two, and met here
    /// after the second, took the mark off everywhere: **the newer word wins**). Once a showing. Returns
    /// whether it changed.
    public mutating func playedAgain(
        _ id: String, to seconds: Double, of length: Double, opened: Date, now: Date = Date()
    ) -> Bool {
        guard length > 0, seconds >= length * Self.mark, let day = days[id], day < opened else { return false }
        days[id] = now
        return true
    }

    /// The owner's own word, from a menu: watched, or not. `trimming` false leaves the oldest
    /// to be forgotten afterwards, for a whole series marked at once (`trim`, `trimUnmarked`).
    /// Marked Not Watched, it's remembered with its time (`unmarkedAt`), which goes to the other
    /// devices; marked or played watched again, that's forgotten, and the newer time wins there.
    public mutating func mark(_ id: String, watched: Bool, now: Date = Date(), trimming: Bool = true) {
        guard watched else {
            days[id] = nil
            unmarked.remove(id)
            unmarkedAt[id] = now
            if trimming { trimUnmarked() }
            return
        }
        unmarked.remove(id)
        unmarkedAt[id] = nil
        if days[id] == nil { days[id] = now }
        if trimming { trim() }
    }

    /// Watched on another device at `at` (a sync): marked here at that time, unless it was marked
    /// Not Watched here before take-offs travelled (no time), or later than `at` (2026-12-20: the
    /// newer word wins; a tie goes to the watching). **Watched here already, the later of the two
    /// times is kept** (the spec's "of two times for one title, the later"): so a take-off sent
    /// between a film's two watchings, met here after the second, doesn't unmark it. Returns
    /// whether anything changed.
    @discardableResult
    public mutating func take(watched id: String, at: Date) -> Bool {
        if let day = days[id] {
            guard TakenOff.second(at) > TakenOff.second(day) else { return false }
            days[id] = at
            return true
        }
        guard !unmarked.contains(id) else { return false }
        if let off = unmarkedAt[id], TakenOff.second(off) > TakenOff.second(at) { return false }
        unmarkedAt[id] = nil
        days[id] = at
        return true
    }

    /// Films and episodes an import brings, with when each was watched: as a sync's are, so what was
    /// marked Not Watched here since then stays so (2026-12-29: an import marked it watched again).
    public mutating func take(imported: [String: Date]) {
        for (id, when) in imported { take(watched: id, at: when) }
        trim()
    }

    /// Marked Not Watched on another device at `at` (a sync): unmarked here if it was watched
    /// here before that, and remembered with that time either way (the later of two), so it
    /// carries on to the other devices. Watched here since (or at the same moment): it stays
    /// watched. Returns whether anything changed.
    @discardableResult
    public mutating func take(unmarked id: String, at: Date) -> Bool {
        if let day = days[id] {
            guard TakenOff.second(at) > TakenOff.second(day) else { return false }
            days[id] = nil
        } else if let here = unmarkedAt[id], TakenOff.second(here) >= TakenOff.second(at) {
            return false
        }
        unmarkedAt[id] = max(at, unmarkedAt[id] ?? at)
        return true
    }

    /// Whether anything of a title is watched: the film itself, or any episode of the series
    /// ("tt0944947:1:2" is of "tt0944947"). It may look through every id, so it's for one title at
    /// a click, never for a page of cards.
    public func hasAny(of title: String) -> Bool {
        contains(title) || !titles(among: [title]).isEmpty
    }

    /// Which of these titles have anything of them watched, looked for in one go through every id.
    public func titles(among wanted: Set<String>) -> Set<String> { Self.titles(of: days.keys, among: wanted) }

    /// Which of these titles these films or episodes are, or are of.
    static func titles(of ids: some Sequence<String>, among wanted: Set<String>) -> Set<String> {
        var found = Set<String>()
        guard !wanted.isEmpty else { return found }
        for id in ids {
            // The id itself, then each part of it before a colon ("kitsu:12:3", "kitsu:12", "kitsu").
            var part = id[...]
            while true {
                let title = String(part)
                if wanted.contains(title) { found.insert(title) }
                guard let colon = part.lastIndex(of: ":") else { break }
                part = part[..<colon]
            }
            if found.count == wanted.count { break }
        }
        return found
    }

    /// Which of `ids` marking them `watched` would change: what an undo of it puts back
    /// (2026-12-23), and nothing else.
    public func changed(by ids: [String], watched: Bool) -> [String] {
        var seen = Set<String>()
        return ids.filter { contains($0) != watched && seen.insert($0).inserted }
    }

    /// Only `most` are kept: the ones finished longest ago are forgotten, in one go (2026-11-13).
    /// One at a time, each new mark looked through every id for the oldest, so marking a series
    /// of five hundred episodes did that five hundred times.
    public mutating func trim() {
        guard days.count > Self.most else { return }
        let oldest = days.sorted { $0.value < $1.value }.prefix(days.count - Self.most)
        for one in oldest { days[one.key] = nil }
    }

    /// Only the newest `TakenOff.most` marked Not Watched are kept, as the engine passes on.
    public mutating func trimUnmarked() {
        TakenOff.trim(&unmarkedAt)
    }

    /// From what was remembered before this was kept (2026-10-15): a movie, or the
    /// episode a series had got to, that had been played to the mark.
    public static func seeded(from history: WatchHistory) -> Finished {
        var found = Finished()
        for entry in history.entries where entry.progress >= mark {
            switch entry.kind {
            case .movie: found.days[entry.id] = entry.at
            case .series: if let episode = entry.episodeId { found.days[episode] = entry.at }
            case .video: break
            }
        }
        return found
    }

    public static let key = "finishedFilms"
    public static let unmarkedKey = "finishedUnmarked"
    public static let unmarkedAtKey = "finishedUnmarkedAt"

    /// What's kept, or nil when nothing ever was (then it's seeded from the history).
    /// What's watched, read entry by entry (`KeptRecords`): nil when there's none, or when what's
    /// there isn't a table at all (then it's put aside, never saved over).
    public static func saved(in defaults: UserDefaults = .standard) -> Finished? {
        guard let days = KeptRecords.table(Date.self, key: key, in: defaults) else { return nil }
        return Finished(
            days, unmarked: Set(defaults.stringArray(forKey: unmarkedKey) ?? []),
            unmarkedAt: TakenOff.decoded(defaults, unmarkedAtKey))
    }

    public func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(days) { defaults.set(data, forKey: Self.key) }
        defaults.set(unmarked.sorted(), forKey: Self.unmarkedKey)
        TakenOff.encode(unmarkedAt, in: defaults, Self.unmarkedAtKey)
    }
}

/// Where each series the owner watches stands (the owner, 2026-10-15): it's watched when
/// its latest episode out has been ("only mark it ... as watched if the latest episode
/// has been watched"), and it goes back to be watched when a new one comes out ("only add
/// it back to the 'to watch' if there is a new episode that hasn't been watched"). Its
/// latest episode is learned whenever its episodes are read (its page, the Watchlist, the
/// calendar) and remembered here, with when it was read. Kept by the app on this Mac.
public struct SeriesProgress: Equatable, Sendable {
    public struct Known: Codable, Equatable, Sendable {
        /// Its latest episode out, by id, when it has one.
        public var latest: String?
        /// The latest episode out at the time the owner had watched it: so a new one
        /// after it is told from one they haven't got to.
        public var caughtUp: String?
        public var read: Date
        /// The latest episode out when the owner last had no new one to watch: what's out
        /// after it is new, Home's New Episodes and a card's "+1, +2" (2026-10-18, as a
        /// video app on a tablet has it since 2026-10-17). "" when nothing was out then;
        /// nil before this was kept (then it's taken from `caughtUp`).
        public var seen: String?
        /// The episodes out after `seen`, in order, as last read.
        public var fresh: [String]?
        /// When the latest of them came out: the newest first.
        public var freshAt: Date?
        /// When its newest episode listed comes out, coming ones included (2026-12-23): a series
        /// whose newest is over a year old has ended, and is read once a week (`isDue`).
        public var newest: Date?
        /// When the next of its episodes comes out, as last read (2026-12-24: `hasOneOutSince`).
        public var next: Date?

        public init(
            latest: String?, caughtUp: String?, read: Date, seen: String? = nil, fresh: [String]? = nil,
            freshAt: Date? = nil
        ) {
            (self.latest, self.caughtUp, self.read) = (latest, caughtUp, read)
            (self.seen, self.fresh, self.freshAt) = (seen, fresh, freshAt)
        }
    }

    public private(set) var series: [String: Known]

    public init(_ series: [String: Known] = [:]) { self.series = series }

    /// A series' latest episode out: the last by season and number among the ones whose
    /// time has come. Specials (season 0) aren't counted. An episode with no time of its
    /// own counts as out only when none of them has one.
    public static func latest(in videos: [MediaDetails.Video], now: Date = Date()) -> MediaDetails.Video? {
        out(in: videos, now: now).last
    }

    /// A series' episodes out, by season and number, by the same rule.
    public static func out(in videos: [MediaDetails.Video], now: Date = Date()) -> [MediaDetails.Video] {
        let numbered = videos.filter { ($0.season ?? 0) > 0 && $0.episode != nil }
        let dated = numbered.filter { $0.releasedAt != nil }
        let out = dated.isEmpty ? numbered : dated.filter { $0.releasedAt! <= now }
        return out.sorted { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }
    }

    public func latest(of id: String) -> String? { series[id]?.latest }

    /// A series' episodes have been read. `listed`: it's on the Watchlist, followed since `since`
    /// (`Watchlist.since`: when it was put on, else when this Mac first saw it there). `reading` false:
    /// they're the episodes kept from before, worked through again for what's out and watched by now, so
    /// when it was last read stays as it was (2026-12-24, as the paired video apps have it).
    public mutating func learned(
        _ id: String, episodes: [MediaDetails.Video], finished: Finished, now: Date = Date(), listed: Bool = false,
        since: Date? = nil, reading: Bool = true
    ) {
        let out = Self.out(in: episodes, now: now)
        let latest = out.last?.id
        let isNew = series[id] == nil
        var known = series[id] ?? Known(latest: nil, caughtUp: nil, read: .distantPast)
        // The latest episode out when the owner last watched any of it, in the last
        // `followingFor` (one left long ago isn't being followed): what came out since is new.
        let lastWatched = episodes.compactMap { finished.day(of: $0.id) }.max()
            .flatMap { now.timeIntervalSince($0) <= Self.followingFor ? $0 : nil }
        let watchedSeen = lastWatched.flatMap { watched in
            out.last { video in video.releasedAt.map { $0 <= watched } ?? true }?.id
        }
        // Kept from before there was `seen`: new is what came after the owner caught up. Read for
        // the first time: what was out when it was last watched, else everything out now.
        if known.seen == nil { known.seen = isNew ? watchedSeen ?? latest ?? "" : known.caughtUp ?? known.latest ?? "" }
        // Never later than that, however long ago it was first read (2026-11-10: a profile's
        // series read before its watching came took every episode out as seen).
        if let watchedSeen, let watchedAt = out.firstIndex(where: { $0.id == watchedSeen }),
            let seenAt = out.firstIndex(where: { $0.id == known.seen }), seenAt > watchedAt
        {
            known.seen = watchedSeen
        }
        known.latest = latest
        if reading { known.read = now }
        known.newest = episodes.compactMap(\.releasedAt).max()
        known.next = episodes.compactMap(\.releasedAt).filter { $0 > now }.min()
        if let latest, finished.contains(latest) { known.caughtUp = latest }
        // What's out after the last one seen; with none of it left to watch, everything
        // out now has been seen. (One seen that's gone from the list is the same.)
        let seen = known.seen ?? ""
        let after = seen.isEmpty ? out[...] : out.firstIndex { $0.id == seen }.map { out[($0 + 1)...] } ?? []
        if after.allSatisfy({ finished.contains($0.id) }) { known.seen = latest ?? seen }
        // **Only on the Watchlist** (2026-12-20, the owner: "new epiodes if followed in general,
        // watched or unwatched"; following is being on the Watchlist). Until then a series watched
        // in the last 60 days had them off it too, which is how one the owner had sampled came into
        // New Episodes. Begun (2026-11-10, for every app: "Any unwatched episodes show up at +N",
        // "it shouldnt matter based on dates"): every episode out after the last one watched,
        // whenever it came out. Not begun: the episodes that came out on a later day than it was
        // followed from (`since`; UTC days, as the plugins' release times are); none without
        // one. Off the Watchlist: none (the Watchlist page's NEW EPISODE has its own rule,
        // `hasNewEpisode`).
        let begun = out.lastIndex { finished.contains($0.id) }
        let shown: ArraySlice<MediaDetails.Video> =
            !listed ? []
            : begun.map { out[($0 + 1)...] }
                ?? since.map { since in
                    let day = RowRemovals.dayAfter(since)
                    return out.filter { video in video.releasedAt.map { $0 >= day } ?? false }[...]
                } ?? []
        if shown.allSatisfy({ finished.contains($0.id) }) {
            (known.fresh, known.freshAt) = (nil, nil)
        } else {
            known.fresh = shown.map(\.id)
            known.freshAt = shown.compactMap(\.releasedAt).max() ?? known.freshAt ?? now
        }
        series[id] = known
    }

    /// Whether these two stand the same as far as a page shows: everything but when each
    /// series was last read (2026-11-14, as the iPad has it since 2026-11-13). Reading a
    /// series again almost always finds what was there before, and only its reading time
    /// changes; told apart this way, the pages aren't drawn again for it while the owner is
    /// scrolling.
    public func sameToShow(as other: SeriesProgress) -> Bool {
        guard series.count == other.series.count else { return false }
        for (id, mine) in series {
            guard let theirs = other.series[id], mine.latest == theirs.latest,
                mine.caughtUp == theirs.caughtUp, mine.seen == theirs.seen, mine.fresh == theirs.fresh,
                mine.freshAt == theirs.freshAt
            else { return false }
        }
        return true
    }

    /// Several series read together, worked out away from the screen (2026-11-14): the same as
    /// `learned` for each, on a copy, so it can be done on another thread and put back in one
    /// go. Reading the owner's hundred and fifty series is seconds of work, and on the main
    /// thread it was what made the Watchlist and Home stutter while they read them.
    public func learning(
        _ read: [(id: String, episodes: [MediaDetails.Video], listed: Bool)], finished: Finished,
        now: Date = Date(), since: [String: Date] = [:], reading: Bool = true
    ) -> SeriesProgress {
        var made = self
        for one in read {
            made.learned(
                one.id, episodes: one.episodes, finished: finished, now: now, listed: one.listed,
                since: since[one.id], reading: reading)
        }
        return made
    }

    /// What `learning` worked out away from the screen, from `before` with `then` and `thenSince`,
    /// put with what's here now (2026-12-21, found by a review; the paired video apps do the same):
    /// only the series it read are changed, so another series changed meanwhile (its page opened,
    /// an episode of it marked) keeps its change; and one it read whose footing changed meanwhile
    /// (its own entry, being on the Watchlist or since when, or any of its episodes marked or
    /// unmarked) is worked out again here, from the records as they are now. Until then the whole
    /// of it was put back as it was when the reading began.
    public mutating func take(
        _ learned: SeriesProgress, read: [(id: String, episodes: [MediaDetails.Video], listed: Bool)],
        from before: SeriesProgress, finished then: Finished, since thenSince: [String: Date],
        finished: Finished, watchlist: Watchlist, now: Date = Date(), reading: Bool = true
    ) {
        // Kept episodes worked through again are let go of where the series was read meanwhile: what
        // was read is newer than they are.
        for one in read where reading || series[one.id]?.read == before.series[one.id]?.read {
            let listed = watchlist.contains(id: one.id)
            let since = watchlist.since(one.id)
            let steady =
                series[one.id] == before.series[one.id] && listed == one.listed && since == thenSince[one.id]
                && one.episodes.allSatisfy { finished.day(of: $0.id) == then.day(of: $0.id) }
            if steady {
                series[one.id] = learned.series[one.id]
            } else {
                self.learned(
                    one.id, episodes: one.episodes, finished: finished, now: now, listed: listed, since: since,
                    reading: reading)
            }
        }
    }

    /// New episodes only for a series on the Watchlist (2026-12-20): those off it have theirs
    /// forgotten at once, rather than when they're next read (a list kept before, or a series
    /// taken off by a sync whose episodes haven't been read since). Returns whether any was.
    @discardableResult
    public mutating func onlyFollowing(_ watchlist: Watchlist) -> Bool {
        var changed = false
        for (id, known) in series where known.fresh != nil && !watchlist.contains(id: id) {
            series[id]?.fresh = nil
            series[id]?.freshAt = nil
            changed = true
        }
        return changed
    }

    /// These series are due to be read again, whenever they last were (`isDue`): put on the Watchlist
    /// by a sync, what's new of them goes by that, and only their episodes say it.
    public mutating func readAgain(_ ids: Set<String>) {
        for id in ids where series[id] != nil { series[id]?.read = .distantPast }
    }

    /// Films or episodes marked watched, or not, by the owner, from a menu: one, every episode
    /// before one, or every episode of a series that's out (a series' card, 2026-11-11: "Add a
    /// new option as mark as watched, this would include every episode in it"). Episodes say
    /// their series, which may be caught up by them. Marked not watched, each is kept as the
    /// owner's word with its time (`Finished.unmarkedAt`), one `takenOff` line an episode, which
    /// unmarks it on the paired devices too (2026-12-20), and so a sync doesn't mark it again.
    public mutating func marked(
        _ ids: [String], watched: Bool, of series: String?, in done: inout Finished, now: Date = Date()
    ) {
        for id in ids {
            done.mark(id, watched: watched, now: now, trimming: false)
            if watched, let series { finished(id, of: series) }
        }
        done.trim()
        done.trimUnmarked()
    }

    /// Every episode of a series that's out, by season and number, specials left out: what a
    /// series' card's Mark as Watched marks.
    public static func everyOut(in videos: [MediaDetails.Video], now: Date = Date()) -> [String] {
        out(in: videos, now: now).map(\.id)
    }

    /// What a series' card's Mark as Watched, or Not Watched, says it did, for this many episodes. With
    /// none out yet it marks nothing, and said it had marked every one (2026-12-27).
    public static func markSaid(_ name: String, episodes: Int, watched: Bool) -> (title: String, text: String) {
        guard episodes > 0 else {
            return ("Nothing Was Marked", "No episode of \(name) is out yet, specials aside.")
        }
        return (
            watched ? "Marked as Watched" : "Marked as Not Watched",
            "Every episode of \(name) that's out. Edit → Undo puts it back as it was."
        )
    }

    /// An episode has been finished: if it's the series' latest, the owner is caught up.
    public mutating func finished(_ episodeId: String, of id: String) {
        guard series[id]?.latest == episodeId else { return }
        series[id]?.caughtUp = episodeId
    }

    /// The latest episode the owner had caught up with, put back as it was by an undo
    /// (2026-12-23): marking a series watched moves it on, and marking it not watched leaves it.
    public mutating func putBack(caughtUp: String?, of id: String) {
        guard series[id] != nil else { return }
        series[id]?.caughtUp = caughtUp
    }

    /// Episodes were marked watched from elsewhere (a sync): a series whose latest episode
    /// is among them is caught up.
    public mutating func notice(_ finished: Finished) {
        for (id, known) in series {
            if let latest = known.latest, finished.contains(latest) { series[id]?.caughtUp = latest }
        }
    }

    /// Watched: its latest episode out has been. One whose episodes have never been read
    /// isn't, yet.
    ///
    /// `quietly`: the series has a thumbs down (`ThumbsDown`, 2026-11-17: "if marked as watched,
    /// But thumbed down ... wont say when theres new episodes"). It's watched too when the owner
    /// had caught up with it and that episode is still marked watched: a new episode out doesn't
    /// take its green check away or bring it back to the Watchlist's To Watch, which would say
    /// there's a new one. Marked Not Watched, it isn't.
    public func isWatched(_ id: String, finished: Finished, quietly: Bool = false) -> Bool {
        guard let known = series[id] else { return false }
        if let latest = known.latest, finished.contains(latest) { return true }
        guard quietly, let caughtUp = known.caughtUp else { return false }
        return finished.contains(caughtUp)
    }

    /// Being watched again (2026-11-11: every episode of a series marked watched, then played
    /// again from its seventh season, and it wasn't in Continue Watching): its latest episode
    /// out has been watched, and the series has been played since, at an episode before it. One
    /// last played before it was finished, or before Mark as Watched, isn't; nor one played at
    /// its latest episode, which is watched to its end again.
    public func isRewatching(_ entry: WatchHistory.Entry, finished: Finished) -> Bool {
        guard entry.kind == .series, let latest = series[entry.id]?.latest, let episode = entry.episodeId,
            episode != latest, let done = finished.day(of: latest)
        else { return false }
        return entry.at > done
    }

    /// The episodes out since the owner last had none new to watch, that they haven't
    /// watched, in order: a card's "+1, +2" and Home's New Episodes (2026-10-18). None for a
    /// series with a thumbs down (`quiet`, 2026-11-17): it never says it has new episodes.
    public func newEpisodes(_ id: String, finished: Finished, quiet: Bool = false) -> [String] {
        guard !quiet else { return [] }
        return (series[id]?.fresh ?? []).filter { !finished.contains($0) }
    }

    /// The series with new episodes (`newEpisodes`), the one whose latest came out last
    /// first (a tie: by id): Home's New Episodes. Never one in `quiet` (a thumbs down).
    public func withFreshEpisodes(finished: Finished, quiet: Set<String> = []) -> [String] {
        series.keys.filter { !quiet.contains($0) && !newEpisodes($0, finished: finished).isEmpty }
            .sorted { (series[$0]?.freshAt ?? .distantPast, $1) > (series[$1]?.freshAt ?? .distantPast, $0) }
    }

    /// The "+N" on a series' card (2026-12-20, the owner: "new epiodes if followed in general,
    /// watched or unwatched"; following is being on the Watchlist): **only a series on the
    /// Watchlist**, begun or not. `learned` gives none to a series off it; this holds for one
    /// taken off since it was last read too.
    public func newEpisodes(_ id: String, finished: Finished, quiet: Bool = false, on watchlist: Watchlist) -> [String] {
        watchlist.contains(id: id) ? newEpisodes(id, finished: finished, quiet: quiet) : []
    }

    /// Home's New Episodes, the newest first: only series on the Watchlist (above).
    public func withFreshEpisodes(finished: Finished, quiet: Set<String> = [], on watchlist: Watchlist) -> [String] {
        withFreshEpisodes(finished: finished, quiet: quiet).filter { watchlist.contains(id: $0) }
    }

    /// The owner had caught up, and an episode has come out since that they haven't
    /// watched: the Watchlist's NEW EPISODE (its own rule, kept as it was: 2026-10-18). Never
    /// for a series with a thumbs down (`quiet`, 2026-11-17).
    public func hasNewEpisode(_ id: String, finished: Finished, quiet: Bool = false) -> Bool {
        guard !quiet, let known = series[id], let latest = known.latest, let caughtUp = known.caughtUp else {
            return false
        }
        return caughtUp != latest && !finished.contains(latest)
    }

    /// When the latest new episode of a series came out.
    public func newSince(_ id: String) -> Date? { series[id]?.freshAt }

    /// The series the owner had caught up with that have a new episode now: the Watchlist's
    /// NEW EPISODE, and what comes back to its To Watch. Never one in `quiet` (a thumbs down).
    public func withNewEpisodes(finished: Finished, quiet: Set<String> = []) -> [String] {
        // The newest first, as Home's New Episodes has them (2026-12-23: they were by their ids).
        series.keys.filter { !quiet.contains($0) && hasNewEpisode($0, finished: finished) }
            .sorted { (newSince($0) ?? .distantPast, $1) > (newSince($1) ?? .distantPast, $0) }
    }

    /// Whether a series' episodes are due to be read again: never read, not for a while,
    /// or not since new episodes were counted (`seen`, 2026-10-18: read once more then, so
    /// Home's New Episodes has them at once).
    /// Whether a series is to be read again: `interval` since it was last read, or for one that has
    /// ended (its newest episode listed, coming ones included, over a year old: `endedAfter`) about
    /// a week (2026-12-23, the second audit: 150 series four times a day, half of them long over).
    /// The week is spread by the series' id, so those read together aren't all due on one day. One
    /// with no dates at all is taken as going on. Its page, ⌘R and a Mark as Watched still read it
    /// at once.
    public func isDue(_ id: String, every interval: TimeInterval, now: Date = Date()) -> Bool {
        guard let known = series[id], known.seen != nil else { return true }
        var wait = interval
        if let newest = known.newest, now.timeIntervalSince(newest) > Self.endedAfter {
            wait = max(interval, Self.endedEvery - Self.spread(id))
        }
        // Read at a time still to come: this Mac's clock was ahead and has been put right (2026-12-29).
        return known.read > now || now.timeIntervalSince(known.read) > wait
    }

    /// Whether an episode that was still to come when the series was last read is out by now: read at
    /// five with one out at seven, its "+1" waited until eleven (2026-12-24). For a series whose episodes
    /// aren't in memory; one whose are has them worked through again (`learned`'s `reading`).
    public func hasOneOutSince(_ id: String, now: Date = Date()) -> Bool {
        series[id]?.next.map { $0 <= now } ?? false
    }

    /// A series whose newest episode is this old has ended.
    public static let endedAfter: TimeInterval = 365 * 86_400
    /// How often one that has ended is read, at most.
    public static let endedEvery: TimeInterval = 7 * 86_400

    /// Up to three and a half days, the same for a series every time (not Swift's own hash, which
    /// changes at each start).
    static func spread(_ id: String) -> TimeInterval {
        let sum = id.unicodeScalars.reduce(UInt64(0)) { ($0 &* 31) &+ UInt64($1.value) }
        return TimeInterval(sum % 84) * 3600
    }

    public static let key = "seriesProgress"

    /// A series watched in this long is being followed: read for the first time, what came out
    /// since is new (the owner's choice, 2026-11-10, as the video apps have it).
    public static let followingFor: TimeInterval = 60 * 86_400

    /// The rule the progress was kept by: 4 since only a series on the Watchlist has new
    /// episodes, one not begun those out after it was followed from (2026-12-20); 3 had one off
    /// it what came out after its last watch in 60 days (2026-11-10). One kept before has every
    /// series read again at once, instead of in up to six hours. Kept per profile, as every
    /// setting is.
    public static let ruleKey = "seriesProgressRule"
    public static let ruleNow = 4

    public static func saved(in defaults: UserDefaults = .standard) -> SeriesProgress {
        guard let series = KeptRecords.table(Known.self, key: key, in: defaults) else { return SeriesProgress() }
        if defaults.integer(forKey: ruleKey) == ruleNow { return SeriesProgress(series) }
        return SeriesProgress(series.mapValues { known in
            var known = known
            known.read = .distantPast
            return known
        })
    }

    public func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(series) { defaults.set(data, forKey: Self.key) }
        defaults.set(Self.ruleNow, forKey: Self.ruleKey)
    }
}

extension MediaDetails.Video {
    /// When it came out, from the add-on's own timestamp ("2023-10-25T01:00:00.000Z").
    public var releasedAt: Date? { released.flatMap(Released.date) }

    /// Whether it's out by `now` (a moment as the plugins write one, "2026-12-23T04:00:00Z", or a
    /// day): by its own moment where the plugin gives one, the start of its day (UTC) where it gives
    /// only a day; one with no date counts as out. The one rule for Next Episode, Play All and
    /// Download Season, as for "+N" and the calendar (2026-12-23, the second audit, as the iPad has
    /// it): they went by the day in London, so on its day an episode out that evening was offered
    /// from the morning in Australia, and Next Episode ended on a page with nothing to play.
    public func isOut(by now: String) -> Bool {
        guard let at = releasedAt, let moment = Released.date(now) else { return true }
        return at <= moment
    }

    /// Now, as `isOut(by:)` takes it.
    public static func now(_ date: Date = Date()) -> String { ISO8601DateFormatter().string(from: date) }
}

/// The add-ons' timestamps, read with or without their fractions of a second. The readers
/// are made once: a calendar reads every episode of every series it shows.
enum Released {
    private static let withFraction: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format
    }()
    private static let whole = ISO8601DateFormatter()
    private static let dayOnly: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd"
        return format
    }()

    static func date(_ text: String) -> Date? {
        guard !text.isEmpty else { return nil }
        if let quick = quick(text) { return quick }
        // Only a day: its start, in UTC.
        return withFraction.date(from: text) ?? whole.date(from: text) ?? dayOnly.date(from: String(text.prefix(10)))
    }

    /// The two forms the plugins really send — "2023-10-25" and "2023-10-25T01:00:00.000Z" — read
    /// by hand (2026-11-13). A formatter takes about ten microseconds a time, and every episode of
    /// every series is read through this whenever a series' episodes are looked at: with the
    /// owner's 150 series it was most of the work that made Home stutter as it opened. Anything
    /// else (a zone other than Z, a form of its own) is nil, and the formatters have it as before.
    static func quick(_ text: String) -> Date? {
        let letters = Array(text.utf8)
        func number(_ from: Int, _ count: Int) -> Int? {
            var made = 0
            for at in from..<(from + count) {
                let digit = Int(letters[at]) - 48
                guard (0...9).contains(digit) else { return nil }
                made = made * 10 + digit
            }
            return made
        }
        let dash = UInt8(ascii: "-")
        guard letters.count >= 10, letters[4] == dash, letters[7] == dash,
            let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
            (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        var seconds = days(year, month, day) * 86_400
        if letters.count == 10 { return Date(timeIntervalSince1970: TimeInterval(seconds)) }
        let colon = UInt8(ascii: ":")
        guard letters.count >= 20, letters[10] == UInt8(ascii: "T"), letters[13] == colon, letters[16] == colon,
            letters.last == UInt8(ascii: "Z"), let hour = number(11, 2), let minute = number(14, 2),
            let second = number(17, 2), hour < 24, minute < 60, second < 61
        else { return nil }
        seconds += hour * 3600 + minute * 60 + second
        // Between the seconds and the Z, a fraction of a second, kept as the formatter keeps it.
        var fraction = 0.0
        if letters.count > 20 {
            let digits = letters[20...].dropLast()
            guard letters[19] == UInt8(ascii: "."), !digits.isEmpty, digits.allSatisfy({ (48...57).contains($0) })
            else { return nil }
            var made = 0.0
            var place = 1.0
            for digit in digits {
                place /= 10
                made += Double(Int(digit) - 48) * place
            }
            fraction = made
        }
        return Date(timeIntervalSince1970: TimeInterval(seconds) + fraction)
    }

    /// Days from 1970-01-01 to this day (Howard Hinnant's reckoning), for dates in any year.
    private static func days(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}

/// Home's Recommended rows (the owner, 2026-10-15: one "which takes your watchlisted
/// watched and recommends shows based on that"). The owner's taste is what's on their
/// Watchlist, what they've watched and what they've hearted; the lists asked are the
/// popular lists of its leading genres; and what comes back is put in order of how close
/// it is to the taste, without anything already seen or listed.
public enum Recommending {
    /// The taste of a kind (`kind`: "movie" or "series"; or anime, which is apart from both:
    /// its genres are its own plugin's), from the owner's records in the order given (the
    /// Watchlist, what's been watched, what's hearted), each title once. **Never a title with a
    /// thumbs down** (2026-11-17): what the owner didn't like isn't what they'd like more of.
    public static func taste(
        of records: [MediaItem], kind: String, anime: Bool, without thumbsDown: ThumbsDown = ThumbsDown()
    ) -> [MediaItem] {
        var seen = Set<String>()
        return records.filter { item in
            (anime ? item.anime == true : item.anime != true && item.type == kind)
                && !thumbsDown.contains(item.id) && seen.insert(item.id).inserted
        }
    }

    /// The genres the taste is made of, the most met first (a tie: the first in the
    /// alphabet first). Nil-free; empty when there's nothing to go on.
    public static func genres(of taste: [MediaItem], most: Int = 3) -> [String] {
        var counts: [String: Int] = [:]
        for genre in taste.flatMap(\.genres) { counts[genre, default: 0] += 1 }
        return counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(most).map(\.key)
    }

    /// One list a Recommended row asks: a kind's popular list ("movie" or "series") by a genre.
    public struct Ask: Equatable, Sendable {
        public let type: String
        public let genre: String

        public init(type: String, genre: String) { (self.type, self.genre) = (type, genre) }
    }

    /// What Recommended From Your Favourites asks (the owner, 2026-11-17: "If hearted, on home add
    /// a list of recommendations based on those likes"): for the films hearted, the popular list
    /// of each of their three leading genres that the films' list can be asked by (`offered`);
    /// the same for the series hearted; the films' first. Anime, whose genres are its own
    /// plugin's, has its own Recommended row and isn't asked here. Nothing with a thumbs down
    /// counts (a heart and a thumbs down take each other off, but this holds whatever the records
    /// say). Empty when nothing films or series is hearted.
    public static func liked(
        _ hearted: [MediaItem], without thumbsDown: ThumbsDown = ThumbsDown(),
        offered: (String) -> [String], most: Int = 3
    ) -> [Ask] {
        ["movie", "series"].flatMap { type in
            let taste = taste(of: hearted, kind: type, anime: false, without: thumbsDown)
            let can = Set(offered(type))
            return genres(of: taste, most: .max).filter(can.contains).prefix(most).map { Ask(type: type, genre: $0) }
        }
    }

    /// The lists found (one for each genre asked) made into one: taken a place at a time
    /// from each in turn, each title once, without what's in `seen`; then the ones whose
    /// genres are worth most to the taste first (a genre is worth how often it was met in
    /// it), a tie keeping that order, so the most popular of the lists lead.
    public static func rank(_ lists: [[MediaItem]], taste: [MediaItem], seen: Set<String>) -> [MediaItem] {
        rank(lists, taste: taste, leavingOut: seen.contains)
    }

    /// The same, leaving out whatever `leavingOut` says (2026-11-17): what's been seen, listed or
    /// hearted, and anything with a thumbs down, asked of the records as they stand rather than
    /// put together into one big set (what's watched is thousands of ids).
    public static func rank(
        _ lists: [[MediaItem]], taste: [MediaItem], leavingOut: (String) -> Bool
    ) -> [MediaItem] {
        var worth: [String: Int] = [:]
        for genre in taste.flatMap(\.genres) { worth[genre, default: 0] += 1 }
        var met = Set<String>()
        var merged: [MediaItem] = []
        for place in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where list.indices.contains(place) {
                let item = list[place]
                if !leavingOut(item.id), met.insert(item.id).inserted { merged.append(item) }
            }
        }
        let scored = merged.enumerated().map { place, item in
            (item, place, Set(item.genres).reduce(0) { $0 + worth[$1, default: 0] })
        }
        return scored.sorted { ($0.2, $1.1) > ($1.2, $0.1) }.map(\.0)
    }
}

/// The Recommended row on a film's and a series' page (the owner, 2026-11-26: "a row of
/// recommended movies, that go by the genre and also the movie that was watched, not just the
/// genre but also closest related to the movie or series being watched"). The same rule in every
/// app: TMDB's own recommendations for the title, then its similar titles; only those sharing a
/// genre with it, the most of its genres shared first; filled from the popular lists of its own
/// genres when TMDB gives fewer than twelve, or nothing (no key, or anime); twenty at most.
extension Recommending {
    /// The most cards the row has.
    public static let mostOnAPage = 20
    /// Fewer than this from TMDB, once what's left out is gone, and the popular lists fill in.
    public static let enoughFromTMDB = 12
    /// How many of the title's genres the popular lists are asked by, as Home's rows ask.
    public static let genresAsked = 3

    /// A genre's words, so two lists' names for it meet: TMDB's "Science Fiction" is the
    /// plugins' "Sci-Fi", and its series' "Action & Adventure" is both Action and Adventure.
    /// Any case.
    public static func genreWords(_ name: String) -> Set<String> {
        let same = ["science fiction": "sci-fi", "reality-tv": "reality", "talk-show": "talk"]
        let parts = name.lowercased().split(whereSeparator: { $0 == "&" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return Set(parts.map { same[$0] ?? $0 })
    }

    /// The genres a popular list is asked by for a title: its own genres, in its order, as the
    /// list names them (`offered`), `genresAsked` at most, each once. Empty when the list offers
    /// none of them.
    public static func asks(for genres: [String], offered: [String], most: Int = genresAsked) -> [String] {
        var asked: [String] = []
        for genre in genres {
            let words = genreWords(genre)
            for name in offered where !asked.contains(name) && !genreWords(name).isDisjoint(with: words) {
                asked.append(name)
            }
        }
        return Array(asked.prefix(most))
    }

    /// One popular list asked for the row: the genre it was asked by, and what it gave.
    public struct ByGenre: Equatable, Sendable {
        public let genre: String
        public let items: [MediaItem]

        public init(genre: String, items: [MediaItem]) { (self.genre, self.items) = (genre, items) }
    }

    /// How many of a title's genres (`genres`) a candidate shares, by their words
    /// (`genreWords`), counting `alsoIn` (the genre a popular list was asked by) as one of its own.
    public static func shared(_ genres: [String], with item: MediaItem, alsoIn: String? = nil) -> Int {
        var theirs = Set<String>()
        for genre in item.genres + (alsoIn.map { [$0] } ?? []) { theirs.formUnion(genreWords(genre)) }
        return genres.filter { !genreWords($0).isDisjoint(with: theirs) }.count
    }

    /// Whether the popular lists are wanted too: TMDB gave fewer than `enoughFromTMDB` that are
    /// shown (none, without a key, or for anime).
    public static func wantsFill(
        _ fromTMDB: [MediaItem], id: String, type: String, genres: [String], leavingOut: (MediaItem) -> Bool
    ) -> Bool {
        forTitle(id: id, type: type, genres: genres, fromTMDB: fromTMDB, popular: [], leavingOut: leavingOut).count
            < enoughFromTMDB
    }

    /// The row for the title `id`, of `type` and `genres`: TMDB's (`fromTMDB`: its recommendations
    /// then its similar, in its order) sharing at least one genre with it, the most shared first (a
    /// tie keeps TMDB's order); then, while there are fewer than `enoughFromTMDB` of those, the
    /// popular lists' (a place at a time from each in turn), in order of the genres shared the
    /// same way. **Only titles of its own kind** (`type`): a film's row is films and a series' is
    /// series, whatever a list holds (2026-11-26: a list of anime has both, each saying which).
    /// Each title once, never the title itself, never what `leavingOut` says (what's watched,
    /// listed, hearted, in the history or given a thumbs down; for a child, what isn't rated for
    /// them). `most` at most.
    public static func forTitle(
        id: String, type: String, genres: [String], fromTMDB: [MediaItem], popular: [ByGenre],
        leavingOut: (MediaItem) -> Bool, most: Int = mostOnAPage
    ) -> [MediaItem] {
        var met: Set<String> = [id]
        func ranked(_ found: [(item: MediaItem, alsoIn: String?)]) -> [MediaItem] {
            var kept: [(item: MediaItem, place: Int, shared: Int)] = []
            for (place, one) in found.enumerated() {
                let count = shared(genres, with: one.item, alsoIn: one.alsoIn)
                guard one.item.type == type, count > 0, !met.contains(one.item.id), !leavingOut(one.item)
                else { continue }
                met.insert(one.item.id)
                kept.append((one.item, place, count))
            }
            return kept.sorted { ($0.shared, $1.place) > ($1.shared, $0.place) }.map(\.item)
        }
        var row = ranked(fromTMDB.map { ($0, nil) })
        if row.count < enoughFromTMDB {
            var turns: [(item: MediaItem, alsoIn: String?)] = []
            for place in 0..<(popular.map(\.items.count).max() ?? 0) {
                for list in popular where list.items.indices.contains(place) {
                    turns.append((list.items[place], list.genre))
                }
            }
            row += ranked(turns)
        }
        return Array(row.prefix(most))
    }
}

/// The calendar's month (the owner's drawing, 2026-10-15): a row for each week, Monday
/// first, with the days of the month before and after left empty.
public struct MonthGrid: Equatable, Sendable {
    public let year: Int
    /// 1 to 12.
    public let month: Int
    /// Each week's seven days, Monday first: the day of the month, or nil for a day
    /// that's another month's.
    public let weeks: [[Int?]]

    public init(year: Int, month: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let first = calendar.date(from: DateComponents(year: year, month: month, day: 1))!
        self.year = calendar.component(.year, from: first)
        self.month = calendar.component(.month, from: first)
        let days = calendar.range(of: .day, in: .month, for: first)!.count
        // Sunday is 1 to Calendar: Monday first, it's the seventh.
        let before = (calendar.component(.weekday, from: first) + 5) % 7
        var slots: [Int?] = Array(repeating: nil, count: before) + (1...days).map { $0 }
        while slots.count % 7 != 0 { slots.append(nil) }
        weeks = stride(from: 0, to: slots.count, by: 7).map { Array(slots[$0..<$0 + 7]) }
    }

    /// The month a day is in.
    public init(containing date: Date, in timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month], from: date)
        self.init(year: parts.year!, month: parts.month!)
    }

    /// The month to show once the day has changed from `old` to `new` (2026-12-23, the second
    /// audit: the page is kept for weeks, and on 1 January it still showed December): the month that
    /// was today's goes with the day; one the owner went to stays.
    public func carriedOn(from old: Date, to new: Date, in timeZone: TimeZone = .current) -> MonthGrid {
        self == MonthGrid(containing: old, in: timeZone) ? MonthGrid(containing: new, in: timeZone) : self
    }

    /// The month `step` months on (or back, below 0).
    public func moved(by step: Int) -> MonthGrid {
        let index = year * 12 + (month - 1) + step
        return MonthGrid(year: index / 12, month: index % 12 + 1)
    }

    /// A day of this month as the calendar files things under it: "2026-10-15".
    public func day(_ number: Int) -> String {
        String(format: "%04d-%02d-%02d", year, month, number)
    }

    /// The month's name ("October"), and its short one ("Oct").
    public var name: String { (Self.names.monthSymbols as [String])[month - 1] }
    public var shortName: String { (Self.names.shortMonthSymbols as [String])[month - 1] }

    /// The days of the week, Monday first.
    public static var weekdays: [String] {
        let names: [String] = Self.names.weekdaySymbols
        return Array(names[1...]) + [names[0]]
    }

    private static var names: DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_AU")
        return format
    }
}

/// One thing on a day of the calendar: an episode of one of the owner's series coming
/// out, or a video one of their channels put up (the owner, 2026-10-12: "shows when the
/// next episode comes out, or ... your favourite channel uploads without warning").
public struct CalendarEntry: Identifiable, Hashable, Sendable {
    public let id: String
    /// The day it's on, "2026-10-15", on this Mac's clock.
    public let day: String
    /// For the order within a day.
    public let when: Date?
    /// The series' name, or the video's title.
    public let title: String
    /// "S2 E5 · Its Title", or the channel's name.
    public let detail: String
    public let picture: String?
    /// An episode: its series and its id, to open it on the series' page.
    public let series: MediaItem?
    public let episodeId: String?
    /// A channel's video, to play it.
    public let video: VideoHit?
    /// A film or series from TMDB, on the calendar's General (2026-11-05), to open its page.
    public var release: TMDBRelease?
    /// A film of the Watchlist on its first day in Australia's cinemas or at home (2026-12-23), to
    /// open its page.
    public var film: MediaItem?

    /// Said over the calendar when nobody could be asked what comes out (2026-12-28: a month opened with no
    /// internet was empty, as if nothing did).
    public static func unread(series: Bool, videos: Bool) -> String? {
        guard series || videos else { return nil }
        let who = series && videos ? "Your series and channels" : series ? "Your series" : "Your channels"
        return "\(who) couldn't be looked at just now, so days may be missing. ⌘R looks again."
    }

    /// Every episode of a series that has a time, each on its day.
    public static func episodes(
        of series: MediaItem, _ videos: [MediaDetails.Video], in timeZone: TimeZone = .current
    ) -> [CalendarEntry] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return videos.compactMap { video in
            guard let when = video.releasedAt else { return nil }
            let about = [video.number, video.title.isEmpty ? nil : video.title].compactMap { $0 }
            return CalendarEntry(
                id: "\(series.id)|\(video.id)", day: day(of: when, on: calendar), when: when,
                title: series.name, detail: about.joined(separator: " · "),
                picture: series.poster, series: series, episodeId: video.id, video: nil)
        }
    }

    /// Channels' videos, each on the day it was put up (the day the engine gives).
    public static func uploads(_ videos: [VideoHit]) -> [CalendarEntry] {
        videos.compactMap { video in
            guard let published = video.published, published.count >= 10 else { return nil }
            return CalendarEntry(
                id: "video|\(video.videoId)", day: String(published.prefix(10)), when: nil,
                title: video.title, detail: video.channel ?? "", picture: video.thumbnail,
                series: nil, episodeId: nil, video: video)
        }
    }

    /// The month's releases from TMDB (the calendar's General, 2026-11-05), each on its day:
    /// "Film" or "New series" under its name.
    public static func releases(_ found: [TMDBRelease]) -> [CalendarEntry] {
        found.map { one in
            var entry = CalendarEntry(
                id: "tmdb|\(one.type)|\(one.id)", day: one.day, when: nil, title: one.name,
                detail: one.type == "series" ? "New series" : "Film", picture: one.poster, series: nil,
                episodeId: nil, video: nil)
            entry.release = one
            return entry
        }
    }

    /// The Watchlist's films on their first days in Australia (2026-12-23, the calendar's
    /// Watchlisted): "In cinemas" and "At home" under its name. A day that isn't one is left out.
    public static func filmDays(_ films: [MediaItem], days: [String: ReleaseDays]) -> [CalendarEntry] {
        films.flatMap { film -> [CalendarEntry] in
            guard let known = days[film.id] else { return [] }
            return [("cinema", known.cinema, "In cinemas"), ("home", known.home, "At home")].compactMap { kind, day, words in
                guard let day, isDay(day) else { return nil }
                var entry = CalendarEntry(
                    id: "film|\(kind)|\(film.id)", day: day, when: nil, title: film.name, detail: words,
                    picture: film.poster, series: nil, episodeId: nil, video: nil)
                entry.film = film
                return entry
            }
        }
    }

    /// "2026-12-26" and nothing else.
    static func isDay(_ text: String) -> Bool {
        text.count == 10 && text.enumerated().allSatisfy { index, character in
            index == 4 || index == 7 ? character == "-" : character.isASCII && character.isNumber
        }
    }

    /// What's on each day: episodes first, by time, then videos.
    public static func byDay(_ entries: [CalendarEntry]) -> [String: [CalendarEntry]] {
        Dictionary(grouping: entries, by: \.day).mapValues { day in
            day.sorted { first, second in
                switch (first.when, second.when) {
                case let (a?, b?): a == b ? first.title < second.title : a < b
                case (.some, nil): true
                case (nil, .some): false
                case (nil, nil): first.title < second.title
                }
            }
        }
    }

    /// A moment's day on this Mac's clock, "2026-10-15".
    public static func day(of moment: Date, in timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return day(of: moment, on: calendar)
    }

    private static func day(of moment: Date, on calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: moment)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}

/// How far each film and episode begun has been watched, by its id (the owner, 2026-11-07, as on
/// the tablet: an orange tick with how far, "✓ 56%", on a series' list of episodes and on a
/// movie's page, and nowhere else: not on cards). Kept by the app on this Mac, in the profile's
/// settings; watched is `Finished`.
public struct PartWatched: Equatable, Sendable {
    public struct Part: Codable, Equatable, Sendable {
        public let progress: Double
        public let at: Date
        /// The same in seconds (2026-12-29); nil in what was noted before then.
        public let seconds: Double?

        public init(progress: Double, at: Date, seconds: Double? = nil) {
            (self.progress, self.at, self.seconds) = (progress, at, seconds)
        }
    }

    /// Films and episodes remembered at most: the one watched longest ago is forgotten first.
    public static let most = 500

    public private(set) var parts: [String: Part]

    public init(_ parts: [String: Part] = [:]) { self.parts = parts }

    /// How far it got, 0 to 1, while it's begun and not past nine tenths; nil otherwise.
    public func progress(of id: String) -> Double? { parts[id]?.progress }

    /// Where that is, and when it was left there.
    public func place(of id: String) -> FilmPositions.Place? {
        parts[id].flatMap { part in part.seconds.map { FilmPositions.Place(seconds: $0, at: part.at) } }
    }

    /// It was at `seconds` of `length`. Hardly begun (`FilmPositions.startS`), what was noted
    /// before stays; past nine tenths (`Finished.mark`) it's forgotten, being watched.
    public mutating func noted(_ id: String, at seconds: Double, of length: Double, now: Date = Date()) {
        guard length > 0, seconds >= FilmPositions.startS else { return }
        let progress = min(seconds / length, 1)
        if progress >= Finished.mark {
            parts[id] = nil
            return
        }
        parts[id] = Part(progress: progress, at: now, seconds: seconds)
        while parts.count > Self.most, let oldest = parts.min(by: { $0.value.at < $1.value.at }) {
            parts[oldest.key] = nil
        }
    }

    /// Which of these were left part way since they were last watched: they're being watched again.
    public func leftSince(_ finished: Finished, of ids: [String]) -> [String] {
        ids.filter { id in
            guard let part = parts[id], let marked = finished.day(of: id) else { return false }
            return part.at >= marked
        }
    }

    /// Their marks have just been put back on them (Edit → Undo): still left where they were, a second later
    /// than the marks, as Continue Watching's is (`WatchHistory.stillBeingWatched`).
    public mutating func stillLeft(_ ids: [String], now: Date = Date()) {
        for id in ids {
            guard let part = parts[id] else { continue }
            parts[id] = Part(progress: part.progress, at: now.addingTimeInterval(1), seconds: part.seconds)
        }
    }

    // MARK: kept in the app's settings (a profile's, like the rest of its records)

    public static let key = "partWatched"

    public static func saved(in defaults: UserDefaults = .standard) -> PartWatched {
        guard let data = defaults.data(forKey: key),
            let parts = try? JSONDecoder().decode([String: Part].self, from: data)
        else { return PartWatched() }
        return PartWatched(parts)
    }

    public func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(parts) { defaults.set(data, forKey: Self.key) }
    }
}

/// The Watched switch in a Finder's bar (the owner, 2026-11-13, of the iPad: "Next to Popular,
/// Genre 1, Genre 2, Add to home, There should be 1 more option, always on, unless ticked off
/// simply by tapping on it. This option is a Watched green check label... When ticked off. It
/// would not display fully watched green tick shows or movies. This tick would be remembered
/// across sessions"; asked whether the Mac should have it too, they said yes).
///
/// On as standard, so nothing looks different until it's clicked. Off, a Finder's lists, its
/// genre lists and its searches leave out everything watched — what has the green check, by the
/// owner's own rule (`AppModel.isWatched`). It's a profile's own, as everything the app keeps for
/// one is (`ProfileSettings`), and is remembered until it's clicked again.
public enum WatchedShown {
    public static let key = "showsWatched"
    /// On: everything shows, as it always did.
    public static let standard = true
    /// What the switch says.
    public static let title = "Watched"

    public static func saved(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) == nil ? standard : defaults.bool(forKey: key)
    }

    public static func save(_ shown: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(shown, forKey: key)
    }

    /// Whether a title is shown in a Finder's list: everything while it's on, and only what
    /// isn't watched while it's off. Whether it's watched is asked for only when it's off, so a
    /// list of hundreds costs nothing while it's on.
    public static func shows(while showing: Bool, watched: () -> Bool) -> Bool { showing || !watched() }

    /// What a list says when everything it found is watched and the switch is off.
    public static let allWatched =
        "Everything found here has been watched. Click Watched in the bar to show watched titles again."
}

extension WatchHistory {
    /// Where a film, or an episode of the series `id`, was left, whichever way it was played, and when: for
    /// opening it there (`FilmPositions.start`, beside the place this way to play has of its own).
    ///
    /// The history has it for what was last played of a title. **Any other episode's is what this Mac noted of
    /// it (`begun`)** (2026-12-29, one rule for every app): left part way some other day, with another episode
    /// played since, it was known only for the one way it had been played, and in another quality or from
    /// another plugin it started at 0:00, though its page said how far it had got. **And one watched to its end
    /// since starts at its beginning** (a place of 0), or it opened at an old place another way had.
    public func left(_ id: String, episode: String?, begun: PartWatched, finished: Finished) -> FilmPositions.Place? {
        let own = episode ?? id
        // Once it has played, the history's word is the newest there is: gone back to its start, it starts there.
        let entry = entries.first { $0.id == id && $0.episodeId == episode && $0.length > 0 }
        let place = entry == nil ? begun.place(of: own) : entry?.place
        let watched = finished.day(of: own).map { FilmPositions.Place(seconds: 0, at: $0) }
        return [place, watched].compactMap { $0 }.max { $0.at < $1.at }
    }

    /// How far it got there, 0 to 1, for its orange tick: nil when it isn't part way through, or is watched.
    /// By the same word as `left` goes by (2026-12-29: this Mac's own note came first, so one watched further
    /// on a paired device said 40% and opened at 70%).
    public func howFar(_ id: String, episode: String?, begun: PartWatched, finished: Finished) -> Double? {
        let own = episode ?? id
        guard !finished.contains(own) else { return nil }
        guard let entry = entries.first(where: { $0.id == id && $0.episodeId == episode && $0.length > 0 })
        else { return begun.progress(of: own) }
        return entry.isUnfinished ? entry.progress : nil
    }
}
