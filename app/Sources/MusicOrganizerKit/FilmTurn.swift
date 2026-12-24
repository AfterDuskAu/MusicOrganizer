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
    /// Goes up with each thing asked for, and when what was asked for opens or isn't wanted any more: an
    /// answer that comes after that is to an earlier asking (`wants`).
    public private(set) var number = 0

    public init() {}

    /// Something is to be played: whatever was asked for before it isn't wanted now. Its number, for
    /// what's done meanwhile to say which asking it's for.
    public mutating func ask(_ film: Film, torrent: String? = nil) -> Int {
        number += 1
        (asked, self.torrent) = (film, torrent)
        return number
    }

    /// Nothing else has been asked for, opened or let go of since this number.
    public func wants(_ asking: Int) -> Bool { asking == number }

    /// What was asked for by this number, if it's still wanted. Nil with no number (a file opened by itself).
    public func film(_ asking: Int?) -> Film? { asking == number ? asked : nil }

    /// A film opens: what was asked for by this number or, with none, a file opened by itself. Anything
    /// else that was asked for isn't wanted now.
    public mutating func opens(_ asking: Int? = nil) {
        playing = film(asking)
        letGo()
    }

    /// What was asked for isn't wanted any more. The film in the player, if there's one, plays on as it is.
    public mutating func letGo() {
        number += 1
        (asked, torrent) = (nil, nil)
    }

    /// The player is shut: nothing is playing, and nothing that was asked for is wanted.
    public mutating func shut() {
        playing = nil
        letGo()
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
}
