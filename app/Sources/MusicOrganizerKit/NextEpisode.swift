import Foundation

/// Playing a series' next episode by itself when one ends (the owner, 2026-10-12: "make
/// it a settings switch. for autoplay."). Off until it's switched on in Settings →
/// Player. Which episode is next, and which of its ways to play is taken, is reckoned
/// here so it can be tested without a film; the app asks for the ways and plays one.
///
/// **For a torrent, the switch is the owner's standing word:** the next episode's torrent
/// is joined with no click on it, which nothing else in the app does (CLAUDE.md, the
/// promises for torrents). With the switch off, nothing is ever joined without a click.
public enum NextEpisode {
    /// The switch's saved name. Off as standard.
    public static let key = "playsNextEpisode"

    /// How far through an episode Next Episode is offered (the owner, 2026-11-09, for every
    /// app: "At 95% of runtime, it offers the play next episode"; until then it was there the
    /// whole episode). The next one still starts by itself at the very end with the switch on, or
    /// Play All; never before the end ("It doesnt move automatically to the next episode before
    /// the film ends": the closing-credits skip went the same day).
    public static let offeredAt = 0.95

    /// Next Episode is offered: this far through an episode whose length is known.
    public static func isOffered(time: Double, duration: Double) -> Bool {
        duration > 0 && time >= duration * offeredAt
    }

    /// How the episode that ended was played: by which add-on's way, at what quality.
    public struct Played: Codable, Hashable, Sendable {
        public let addonId: String
        public let quality: String?

        public init(addonId: String, quality: String?) {
            self.addonId = addonId
            self.quality = quality
        }
    }

    /// The list the episodes either side of `id` are found in when its series' can't be read now (2026-12-28, as
    /// the video apps have it): the series' own as last read (`kept`), so one that isn't on this Mac is never passed
    /// over unsaid; else those that are here. Nil when neither has it.
    public static func list(
        for id: String, kept: [MediaDetails.Video]?, here: [MediaDetails.Video]?
    ) -> [MediaDetails.Video]? {
        [kept, here].compactMap { $0 }.first { $0.contains { $0.id == id } }
    }

    /// The episode before `id` (the owner, 2026-11-09, for every app: "A previous episode and
    /// after button"): the one before it in its season, or the last of the season before;
    /// never a special (season 0). Nil for the first episode, and for a special.
    public static func before(_ id: String, in videos: [MediaDetails.Video]) -> MediaDetails.Video? {
        guard let (season, episode) = numbers(of: id, in: videos).min(by: <) else { return nil }
        let earlier = videos.compactMap { video -> (MediaDetails.Video, Int, Int)? in
            guard let itsSeason = video.season, itsSeason > 0, let itsEpisode = video.episode,
                itsSeason < season || (itsSeason == season && itsEpisode < episode)
            else { return nil }
            return (video, itsSeason, itsEpisode)
        }
        return earlier.max { ($0.1, $0.2) < ($1.1, $1.2) }?.0
    }

    /// Where an episode is in its series, never a special. More than one place when a plugin gives a double
    /// episode twice by one id: what comes after it comes after the last of them, and what's before it before
    /// the first (2026-12-30: it was the next one after itself, for ever, and Play All stopped the app).
    private static func numbers(of id: String, in videos: [MediaDetails.Video]) -> [(Int, Int)] {
        videos.compactMap { video in
            guard video.id == id, let season = video.season, season > 0, let episode = video.episode else { return nil }
            return (season, episode)
        }
    }

    /// The episode after this one: the next in its season, or the first of the next
    /// season there is. Nil after the last one, for a special (season 0, which leads
    /// nowhere), and for one that isn't out yet (`today` is the day, "2026-10-12", as
    /// the add-on writes an episode's own day).
    public static func after(
        _ id: String, in videos: [MediaDetails.Video], today: String? = nil
    ) -> MediaDetails.Video? {
        guard let (season, episode) = numbers(of: id, in: videos).max(by: <) else { return nil }
        func number(_ video: MediaDetails.Video) -> (Int, Int)? {
            guard let season = video.season, season > 0, let episode = video.episode else { return nil }
            return (season, episode)
        }
        let later = videos.filter { video in
            guard let (itsSeason, itsEpisode) = number(video) else { return false }
            return itsSeason > season || (itsSeason == season && itsEpisode > episode)
        }
        let next = later.min { first, second in
            guard let a = number(first), let b = number(second) else { return false }
            return a < b
        }
        if let next, let today, !next.isOut(by: today) { return nil }
        return next
    }

    /// The episode to carry on with, from Home (Continue Watching or New Episodes, 2026-10-18):
    /// the one after the episode last played (`last`) when it isn't watched yet, else the
    /// first of the new ones (`fresh`, in order) not watched yet, else the first not watched after
    /// `last` (2026-12-26: the next one marked watched by hand, in a series off the Watchlist,
    /// which has no new ones, left nothing to carry on with). Nil when there's none of these.
    public static func toWatch(
        after last: String?, in videos: [MediaDetails.Video], fresh: [String], finished: Finished,
        today: String? = nil
    ) -> MediaDetails.Video? {
        if let last, let next = after(last, in: videos, today: today), !finished.contains(next.id) {
            return next
        }
        if let new = fresh.first(where: { !finished.contains($0) }), let it = videos.first(where: { $0.id == new }) {
            return it
        }
        guard let last else { return nil }
        // Out by the rule "+N" goes by: one listed with no date, among others that have one, isn't.
        let left = SeriesProgress.out(in: videos, now: today.flatMap { Released.date($0) } ?? Date())
            .filter { $0.id != last && !finished.contains($0.id) }
        return after(last, in: videos.filter { $0.id == last } + left, today: today)
    }

    /// The episode a click on a series in Home carries on with (2026-10-18): the one last
    /// played when it isn't watched (one started and left before it was begun, the next
    /// one started by itself, say); else `toWatch`'s. One left part way is played on from
    /// where it was, before this is asked.
    public static func toCarryOn(
        from last: String?, in videos: [MediaDetails.Video], fresh: [String], finished: Finished,
        today: String? = nil
    ) -> MediaDetails.Video? {
        if let last, !finished.contains(last), let it = videos.first(where: { $0.id == last }) { return it }
        return toWatch(after: last, in: videos, fresh: fresh, finished: finished, today: today)
    }

    /// The episode a series' card in Continue Watching carries on with: `toCarryOn`; or for a
    /// series being watched again (`SeriesProgress.isRewatching`, 2026-11-11), the episode it's
    /// at when that wasn't played to its end, else the one after it, watched before or not
    /// (every episode had been marked watched, and the one after the one being watched was
    /// skipped for that).
    public static func toCarryOn(
        _ entry: WatchHistory.Entry, in videos: [MediaDetails.Video], progress: SeriesProgress, finished: Finished,
        today: String? = nil
    ) -> MediaDetails.Video? {
        if progress.isRewatching(entry, finished: finished), let last = entry.episodeId {
            if entry.progress < Finished.mark, let it = videos.first(where: { $0.id == last }) {
                return it
            }
            return after(last, in: videos, today: today)
        }
        return toCarryOn(
            from: entry.episodeId, in: videos, fresh: progress.newEpisodes(entry.id, finished: finished),
            finished: finished, today: today)
    }

    /// The season a series' page opens at, from where its history is (`toCarryOn` above, so a
    /// series being watched again opens at the season it's being watched at); nil for a series
    /// never played.
    public static func seasonReached(
        _ entry: WatchHistory.Entry?, in videos: [MediaDetails.Video], progress: SeriesProgress, finished: Finished,
        today: String? = nil
    ) -> Int? {
        guard let entry, let last = entry.episodeId else { return nil }
        let next = toCarryOn(entry, in: videos, progress: progress, finished: finished, today: today)
        return (next ?? videos.first { $0.id == last })?.season
    }

    /// The season a series' page opens at (2026-11-11: the page showed the first season, not
    /// how far the owner had got): the one with the episode to carry on with (`toCarryOn`),
    /// else the one with the episode last played. Nil for a series never played (the page
    /// opens at its first season, as before).
    public static func seasonReached(
        from last: String?, in videos: [MediaDetails.Video], fresh: [String], finished: Finished,
        today: String? = nil
    ) -> Int? {
        guard let last else { return nil }
        let next = toCarryOn(from: last, in: videos, fresh: fresh, finished: finished, today: today)
        return (next ?? videos.first { $0.id == last })?.season
    }

    /// Whether the episode a series' card goes on with starts where it was left, or at its beginning
    /// (2026-12-29, one rule with the video apps): from its place, but one watched before, which a series being
    /// watched again has come to. One begun some other day and left, with the one before it watched since,
    /// started again at 0:00 from its card though its page said how far it had got, and its place went.
    public static func startsWhereLeft(_ next: String, finished: Finished) -> Bool { !finished.contains(next) }

    /// The owner's rule for how the next episode is played: **the same quality from the
    /// same source**; failing that, **the next source that has that quality** (in the
    /// owner's order of add-ons); and failing that nothing, and the app opens the
    /// episode's page for the owner to choose. Only what the film player plays (an
    /// address, or a torrent) is taken.
    public static func way(in answer: StreamsAnswer, like played: Played) -> StreamsAnswer.Way? {
        let alike = answer.ways.filter {
            ["url", "torrent"].contains($0.stream.kind) && $0.stream.quality == played.quality
        }
        return alike.first { $0.addonId == played.addonId } ?? alike.first
    }

    /// Next or Previous Episode was pressed, and that one has no way like this one's: whether the one in the
    /// player goes on, with why said over it, rather than being shut for the other's page. When nothing was
    /// found and a plugin couldn't be asked: its page would have nothing to choose from either, and an
    /// episode was shut part way for that (2026-12-29, one rule with the video apps). `playing`: one is, and
    /// it isn't at its end. `found` nil: nobody could be asked.
    public static func staysPlaying(_ found: StreamsAnswer?, playing: Bool) -> Bool {
        playing && found?.couldNotAll ?? true
    }
}

/// "Are you still watching?" (the owner, 2026-11-09, for every app: "add are you still watching on
/// all apps, after 3 episodes"): once three episodes in a row have started by themselves (the
/// next-episode switch, or Play All) with nothing pressed, the next one waits for the owner's
/// answer. A press in the player, or anything started by hand, starts the count again.
public enum StillWatching {
    /// Episodes started by themselves in a row before the question.
    public static let after = 3

    /// Whether the next episode waits for the question's answer.
    public static func asks(_ startedByThemselves: Int) -> Bool { startedByThemselves >= after }

    /// Who had something played.
    public enum Start: Sendable {
        /// The owner: a click on Play, Next Episode, Try Another Way.
        case byHand
        /// The next episode, at the end of the one before (the switch, or Play All).
        case nextEpisode
        /// Another way to play the same film or episode, in place of one that couldn't.
        case anotherWay
    }

    /// The episodes in a row that started by themselves, with nothing pressed since. **An episode
    /// counts once, when it has really started**, whatever it's played from and however many ways to
    /// play it were tried first (2026-12-24: it was counted only if it was open the moment it was
    /// asked for, which a file here or a web address is and a torrent, still to be joined, never is;
    /// so a night of episodes from torrents was never asked about).
    public struct Row: Equatable, Sendable {
        public private(set) var count = 0
        /// The next episode was asked for by itself and hasn't started yet.
        private var coming = false

        public init() {}

        /// Whether the next episode waits for the question's answer.
        public var asks: Bool { StillWatching.asks(count) }

        /// Something is to be played.
        public mutating func plays(_ start: Start) {
            switch start {
            case .byHand: self = Row()
            case .nextEpisode: coming = true
            case .anotherWay: break
            }
        }

        /// The film in the player has started.
        public mutating func started() {
            if coming { (count, coming) = (count + 1, false) }
        }

        /// A click or a key in the player, or the player shut: from the beginning again.
        public mutating func ownerIsHere() { self = Row() }
    }
}

/// Play All (the owner, 2026-11-09): a series' episodes follow one another by themselves, whatever Settings →
/// Player's switch says, so at each one's end the next one's torrent is joined with no click. **Only Play All
/// puts it on**, and it goes on only from one episode of the series in the player to another (2026-12-24:
/// with its first one still being joined, another episode of that series played by hand was taken for one of
/// Play All's, and all those after it followed).
public struct PlayAll: Equatable, Sendable {
    /// The series that's being played through. Nil when none is.
    public private(set) var series: String?

    public init() {}

    /// Play All was pressed, and the first of its episodes is to be played.
    public mutating func begins(_ series: String) { self.series = series }

    /// Something else is to be played, an episode of the series `asked` (nil: a film, or a file), with an
    /// episode of `playing` in the player (nil: nothing, or no episode).
    public mutating func plays(_ asked: String?, over playing: String?) {
        goesOn(with: playing)
        goesOn(with: asked)
    }

    /// What was asked for has opened, or was let go of: it goes on only with an episode of its series in
    /// the player.
    public mutating func goesOn(with playing: String?) {
        if playing != series { series = nil }
    }

    /// The player was shut.
    public mutating func ends() { series = nil }
}
