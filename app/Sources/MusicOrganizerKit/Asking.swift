import Foundation

/// Which of several questions asked one after another is the one still wanted (2026-12-23): a
/// search typed again before the first has answered, or put away while it's out. Each asking is
/// given a number, and an answer to any but the newest is dropped.
public struct NewestAsked: Equatable, Sendable {
    private var count = 0

    public init() {}

    var latest: Int { count }

    /// A new question: its number.
    public mutating func next() -> Int {
        count += 1
        return count
    }

    /// Nothing asked so far is wanted any more.
    public mutating func putAway() { count += 1 }

    public func isNewest(_ asked: Int) -> Bool { asked == count }
}

/// Answers that come one at a time, waited for as long as they keep coming (2026-12-24: a pasted
/// list's titles in a child's profile were given six seconds for their ratings, and with hundreds
/// asked about at once the last of them were left out as not known).
public struct StillComing: Equatable, Sendable {
    /// How many looks in a row may find no new answer before it's given up.
    private let most: Int
    private var last: Int?
    private var quiet = 0

    public init(most: Int) { self.most = most }

    /// Whether to look again. `answers`: how many have come in all, to anybody.
    public mutating func goesOn(_ answers: Int) -> Bool {
        if answers != last { (last, quiet) = (answers, 0) } else { quiet += 1 }
        return quiet < most
    }
}

/// A day as the pages of picks count them: this Mac's own. (Until 2026-12-23 it was Greenwich's,
/// so in Australia a new day's songs came at ten or eleven in the morning.)
public enum LocalDay {
    /// "2026-12-23"
    public static func of(_ date: Date = Date(), in zone: TimeZone = .current) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day())
    }
}

/// What a page of picks was last asked for and got (2026-12-23): how many, and on which day. The
/// app runs for days with its window closed, and Home asks for fewer than What's New shows, so a
/// page come to again looks here before it calls itself new.
public struct PicksAsked: Equatable, Sendable {
    public let day: String
    /// How many were asked for, and not how many were found: a page that found 37 of 50 has all
    /// there were, and isn't asked again for the rest of the day.
    public let count: Int
    /// Show More has added to them. They're what somebody is going through, so for the rest of the
    /// day they aren't changed for others, however few were asked for at first.
    public var addedTo = false

    public init(day: String, count: Int) {
        (self.day, self.count) = (day, count)
    }

    public func isOld(on today: String, wanting count: Int) -> Bool {
        today > day || (self.count < count && !addedTo)
    }
}

/// When Music Finder's Playlists are looked for again (2026-12-23). They follow what's been
/// played, but only change when the tab is come to afresh: until then they were taken away and
/// replaced at the end of every song, while they were being looked at.
public enum PlaylistsTurn {
    /// `found`: what had been played when those on the page were found (nil before any have
    /// been); `played`: what has been by now. `covered`: a playlist is open over them, or a
    /// search's results are, and closing it is to show them as they were. `back`: the page was
    /// come to by another's Back button. `failed`: all that's here is why the last asking failed.
    public static func asksAgain(
        found: String?, played: String, failed: Bool, covered: Bool, back: Bool
    ) -> Bool {
        guard !covered, !back else { return false }
        if failed { return true }
        guard let found else { return false }  // the first asking is the tab's own
        return found != played
    }
}
