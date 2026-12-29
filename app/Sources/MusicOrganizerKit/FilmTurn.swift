import Foundation

/// What the film player is playing, and what it has been asked to play and hasn't opened yet (2026-12-24).
///
/// The two aren't the same for a moment: a torrent is joined first, which takes a second or more, and an
/// episode's ways to play are looked for before that. **What was asked for is taken up by the film that
/// opens for it, and by no other.** Until then the film still in the player goes on being noted as itself;
/// and what's let go of leaves nothing behind. (It was kept in three notes, set as Play was pressed and
/// cleared only as the player shut: a film let go of while it was being joined, with the window closed or
/// another profile chosen, was the next file to be opened, whose place was written as that series', in the
/// other profile's records too, and at nine tenths of it that episode was marked watched. And it went in the
/// history as Play was pressed, over the episode of that series that was left part way.)
public struct FilmTurn<Film> {
    /// What the film in the player is. Nil with nothing open, and for a file opened by itself (Open
    /// File…, a downloaded video): nothing here says which film or series that is.
    public var playing: Film?
    /// What's asked for and hasn't opened yet.
    public private(set) var asked: Film?
    /// The torrent being joined for it.
    public private(set) var torrent: String?
    /// The ways tried in this go at what's playing: another way to play it is never one of these. Those of
    /// what's asked for are taken up with it (2026-12-24: they took the place of these as it was asked
    /// for, so a film that wouldn't start, with a next episode that couldn't be had either, was tried again
    /// by the way that hadn't started).
    public private(set) var tried = TriedWays()
    /// Where what's playing was opened, or had got to: another way to play it opens by it.
    public private(set) var opening = FilmOpening()
    private var askedTried = TriedWays()
    private var askedOpening = FilmOpening()
    /// Goes up with each thing asked for, and when what was asked for opens or isn't wanted any more: an
    /// answer that comes after that is to an earlier asking (`wants`).
    public private(set) var number = 0

    public init() {}

    /// Something is to be played: whatever was asked for before it isn't wanted now. Its number, for
    /// what's done meanwhile to say which asking it's for.
    /// - `way`: how, as `MediaStream.key` has it, and `what`: the film or episode by its id (`TriedWays`).
    /// - `instead`: another way to play what's in the player, which couldn't be played. It's been tried
    ///   whatever comes of it: one whose torrent can't be joined never opens, and isn't offered again. It
    ///   opens where that one had got to, or was to (`opening`).
    /// - `afresh`: from its beginning.
    public mutating func ask(
        _ film: Film, torrent: String? = nil, way: String? = nil, of what: String = "", instead: Bool = false,
        afresh: Bool = false
    ) -> Int {
        number += 1
        (asked, self.torrent, askedOpening) = (film, torrent, FilmOpening(afresh: afresh))
        askedTried = tried
        if let way { askedTried.play(way, of: what, instead: instead) } else { askedTried.forget() }
        if instead, askedTried.what == tried.what { (tried, askedOpening) = (askedTried, opening) }
        return number
    }

    /// Nothing else has been asked for, opened or let go of since this number.
    public func wants(_ asking: Int) -> Bool { asking == number }

    /// What was asked for by this number, if it's still wanted. Nil with no number (a file opened by itself).
    public func film(_ asking: Int?) -> Film? { asking == number ? asked : nil }

    /// Where what was asked for by this number opens, as it does. `left`: where the history has it left.
    public mutating func opening(_ asking: Int?, left: FilmPositions.Place?, now: Date = Date()) -> FilmOpening {
        guard film(asking) != nil else { return FilmOpening() }
        askedOpening = askedOpening.anotherWay(left: left, now: now)
        return askedOpening
    }

    /// A film opens: what was asked for by this number or, with none, a file opened by itself. Anything
    /// else that was asked for isn't wanted now.
    public mutating func opens(_ asking: Int? = nil) {
        playing = film(asking)
        (tried, opening) = playing == nil ? (TriedWays(), FilmOpening()) : (askedTried, askedOpening)
        letGo()
    }

    /// The player let go of what's playing (`FilmOpening.lost`).
    public mutating func lost(begun: Bool, at seconds: Double, when: Date = Date()) {
        opening = opening.lost(begun: begun, at: seconds, when: when)
    }

    /// What was asked for isn't wanted any more. The film in the player, if there's one, plays on as it is.
    public mutating func letGo() {
        number += 1
        (asked, torrent) = (nil, nil)
        (askedTried, askedOpening) = (TriedWays(), FilmOpening())
    }

    /// The player is shut: nothing is playing, and nothing that was asked for is wanted.
    public mutating func shut() {
        playing = nil
        (tried, opening) = (TriedWays(), FilmOpening())
        letGo()
    }
}

/// Where the film or episode in the player was opened, for another way to play it when this one fails
/// (2026-12-24, one rule with the video apps). Next Episode and Play All open it at its beginning (`afresh`),
/// wherever it was once left, and so does another way as long as none has started. **Once one has, another goes
/// on from where that one had got to** (`reached`), however near the beginning or the end: no place is kept
/// there (`FilmPositions.watched`, `WatchHistory.Entry.place`), so one lost in its last tenth began again at
/// 0:00, and one lost in its first seconds went to where the other way had been left some other day.
public struct FilmOpening: Equatable, Sendable {
    public let afresh: Bool
    public let reached: FilmPositions.Place?

    public init(afresh: Bool = false, reached: FilmPositions.Place? = nil) {
        (self.afresh, self.reached) = (afresh, reached)
    }

    /// The player let go of it: it had `begun`, and had been at `seconds` since `when`, or it never started.
    public func lost(begun: Bool, at seconds: Double, when: Date = Date()) -> FilmOpening {
        begun ? FilmOpening(reached: FilmPositions.Place(seconds: seconds, at: when)) : self
    }

    /// Another way to play it opens. `left`: where the history has it, which is another device's when it's
    /// later than this one was lost. The place is as of now, so that a way that never starts doesn't make an
    /// older one the later. (One watched to its end has a `left` of 0: lost in its last tenth, it isn't begun
    /// again for that. 2026-12-29, found by the tablet.)
    public func anotherWay(left: FilmPositions.Place?, now: Date = Date()) -> FilmOpening {
        guard let reached else { return self }
        let place = left.map { $0.seconds > 0 && $0.at > reached.at ? $0 : reached } ?? reached
        return FilmOpening(reached: FilmPositions.Place(seconds: place.seconds, at: now))
    }
}

/// What the film player does when a film, or an episode, has played to its end.
public enum FilmEnd: Equatable, Sendable {
    /// The player shuts, and the page the film was opened from is back; for an episode, its series' page.
    case leaves
    /// It stays on its last picture.
    case stays
    /// The moon's After This Episode: it goes off here.
    case sleeps
    /// "Are you still watching?" (`StillWatching`).
    case asks
    /// The next episode is found and played.
    case goesOn

    /// Whether a film that has stopped at an end is at its own: in its last minute or so, and never more
    /// than its last tenth (one whose stream stopped part way is left where it stopped). **One whose length
    /// is never known** (some streams, and files with no index) has nothing to weigh it by: having played,
    /// it's at its end (2026-12-29: it stood on its last picture for good, the screen kept on).
    public static func isReached(time: Double, length: Double) -> Bool {
        guard length > 0 else { return time > 0 }
        return length - time <= min(max(60, length * 0.02), length * 0.1)
    }

    /// - `coming`: another episode is on its way already: Next Episode (or Previous Episode) was pressed in
    ///   the last seconds, and its ways to play are being looked for or its torrent joined. **It's waited
    ///   for, over the last picture** (2026-12-24: the player shut, that episode was let go of with it, and
    ///   the owner got the series' page instead), and never looked for a second time. If it can't be had
    ///   after all, the app leaves the film then.
    /// - `next`: the next episode follows by itself (Settings → Player's switch, or Play All).
    /// - `moon`: After This Episode was chosen. `asleep`: the moon has gone off, and nothing has been
    ///   pressed since.
    /// - `asks`: enough have started by themselves.
    public static func of(coming: Bool, next: Bool, moon: Bool, asleep: Bool, asks: Bool) -> FilmEnd {
        if coming { return .stays }
        guard next else { return .leaves }
        if moon { return .sleeps }
        if asleep { return .stays }
        return asks ? .asks : .goesOn
    }

    /// What was coming can't be had: whether the film in the player is left too.
    /// - `open`: there's one. With none, nothing of what was asked for stays either.
    /// - `ended`: it's waiting on its last picture for the next. `cutOff`: its torrent was left for the
    ///   next one's to be joined, so nothing more of it comes: it would stop part way, look for its
    ///   connection for minutes and say that was lost. Where it got to is remembered as it shuts.
    /// - `stuck`: it's one that won't start, and the player is saying so, with another way to play it.
    public static func after(open: Bool, ended: Bool, stuck: Bool, cutOff: Bool) -> FilmEnd {
        !open || (!stuck && (ended || cutOff)) ? .leaves : .stays
    }

    /// The film is gone back into from its last picture, with another on its way: whether that one is let
    /// go of. One that was coming by itself is (2026-12-24: its torrent joined a moment later, it opened
    /// over what the owner had gone back to), and is asked for again at the end; one the owner pressed
    /// Next Episode for still comes, and so does any once the film's own torrent was left for it
    /// (`cutOff`): there's nothing more of the film to go back to.
    public static func letsGo(byItself: Bool, cutOff: Bool) -> Bool { byItself && !cutOff }
}

/// A film's length as the player says it, and whether it's the film's at all (2026-12-29, one rule for every
/// app). For one that doesn't say how long it is (made while it's sent, a file with no index), the player says
/// how much of it has been read so far, more each second. Nine tenths of that can come minutes in, on a slow
/// connection: the film was marked watched, everywhere by the sync, its place was let go of, and Next Episode
/// was offered.
///
/// One that grows is only that. What's weighed by it (watched, its place, Next Episode, the moon) goes by a
/// length with as much again to come, until all of it has been read, or it has played to its end.
///
/// **Nor is one that's hardly longer than where it was opened.** No film is ever gone on with past its nine
/// tenths, so an end just ahead of that place is only what's been read: the same film opened at 50:00 said it
/// was 50:01 long, and was marked watched ten seconds later. (One opened again in its last tenth, its
/// connection lost, is the exception: a length that stays as it is while it plays is its own.)
public struct FilmLength: Equatable, Sendable {
    private var first: Double?
    /// Where it was opened: 0 at its beginning.
    private let opened: Double
    private var grows = false
    private var doubted = false
    /// Where it was at the last word, and how much has played while it's been in doubt.
    private var last = 0.0
    private var played = 0.0
    /// Only what has been read of it so far.
    public var isSoFar: Bool { grows || doubted }
    /// Not known yet to be the film's or not: where it is isn't noted meanwhile (2026-12-29, the tablet's
    /// find: weighed by twice as much, one opened again in its last tenth was noted at half way).
    public var isInDoubt: Bool { doubted && !grows }
    /// How long a doubted length has to stay the same, playing, to be the film's. (What has played is
    /// counted, wherever in the film: a jump back doesn't keep the doubt.)
    public static let steadyS = 20.0

    public init(openedAt opened: Double = 0) { self.opened = opened }

    /// The player's word now, with the film at `time`. A film's own stays as it is, but for a packet or two
    /// past it.
    public mutating func said(_ length: Double, at time: Double = 0) {
        guard length > 0 else { return }
        let step = time - last
        last = time
        guard let first else {
            self.first = length
            doubted = opened > 0 && FilmPositions.isOver(opened, of: length)
            return
        }
        if length > first + max(1, first * 0.02) { grows = true }
        guard doubted, length <= first + 1 else { return }
        if step > 0, step < 2 { played += step }  // (more is a jump: it's looked at four times a second)
        if played >= Self.steadyS { doubted = false }
    }

    /// The length to weigh `time` by. `whole`: all of the film has been read, so what's said is its length.
    public func weighed(_ length: Double, at time: Double, whole: Bool) -> Double {
        isSoFar && !whole ? max(length, time * 2, time + 600) : length
    }
}
