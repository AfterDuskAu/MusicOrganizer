import Foundation

/// A Finder's two genre menus (Movie, Series, Anime Finder): a genre, and a second one
/// ("and Action") that keeps only what's tagged with both (`addon.catalog`'s `also`).
public struct GenreChoice: Equatable, Sendable {
    public var genre: String
    /// The second genre, or "" for none ("One Genre").
    public var also: String

    public init(genre: String = "", also: String = "") {
        (self.genre, self.also) = (genre, also)
    }

    /// A genre chosen in the first menu. The second is empty again whenever the first
    /// changes (the owner, 2026-10-17: "when selecting a genre, you pick one. the second
    /// one should always be empty, it keeps giving a *And Action* or whatever was
    /// previously selected there"): the "and …" picked for one genre isn't carried over
    /// to the next, where it may even be the genre itself.
    public mutating func choose(genre new: String) {
        guard new != genre else { return }
        (genre, also) = (new, "")
    }

    /// A list chosen in the list menu while `shown` is the one showing. Another list's
    /// genres are its own, so both menus start empty (until 2026-10-17 only the first was
    /// emptied, and the old "and …" came back as soon as a genre was chosen on the new
    /// list). The same list chosen again, which is a way back from a search, keeps both.
    public mutating func choose(list: String, over shown: String) {
        guard list != shown else { return }
        (genre, also) = ("", "")
    }

    /// Where a genre clicked on a title's page opens (2026-12-25): which of its Finder's lists, by
    /// their genres, and the list's own name for it (TMDB's "Science Fiction" is the plugins'
    /// "Sci-Fi"). The list chosen in the Finder (`first`) if it has the genre, else the first that
    /// does; nil when none has, and then it isn't a button.
    public static func opening(_ genre: String, among lists: [[String]], first: Int?) -> (list: Int, genre: String)? {
        let places = (first.map { [$0] } ?? []) + lists.indices.filter { $0 != first }
        for place in places where lists.indices.contains(place) {
            if let name = named(genre, in: lists[place]) { return (place, name) }
        }
        return nil
    }

    /// A row of Home's genres, by the names the list it's asked of has for them (2026-12-29: a row put
    /// there from one of TMDB's lists kept TMDB's names, a plugin's list was asked by one it hasn't,
    /// and the row showed the whole Popular list under "Science Fiction"). Nil when the list hasn't
    /// one of them. Two that are one genre there are asked as one.
    public static func asked(_ genre: String, also: String, of offered: [String]) -> GenreChoice? {
        guard let first = named(genre, in: offered) else { return nil }
        guard !also.isEmpty else { return GenreChoice(genre: first) }
        guard let second = named(also, in: offered) else { return nil }
        return GenreChoice(genre: first, also: second == first ? "" : second)
    }

    /// A list's own name for a genre: the same name, else the same words, else one that has it
    /// among its words ("Action & Adventure" for Action).
    private static func named(_ genre: String, in offered: [String]) -> String? {
        let words = Recommending.genreWords(genre)
        return offered.first { $0.caseInsensitiveCompare(genre) == .orderedSame }
            ?? offered.first { Recommending.genreWords($0) == words }
            ?? offered.first { !Recommending.genreWords($0).isDisjoint(with: words) }
    }
}

/// What a list by two genres says when an answer brings nothing with both (2026-11-11). The
/// engine reads up to 8 pages of each genre's list for one answer (`addon.catalog`'s
/// `reading`) and answers as soon as it has anything; when it has nothing, the list stops
/// there and says so, and its button looks further down (Look Further), instead of reading
/// on and on by itself as it did, or giving up with "Try another pair".
public enum TwoGenresNote {
    /// "series", "movies" or "anime", for what's said about a list of that type.
    public static func plural(_ type: String) -> String {
        ["series": "series", "movie": "movies", "anime": "anime"][type] ?? "titles"
    }

    /// What's said after an answer with nothing with both in it, and whether the button
    /// under it looks further (else it tries again); nil when there's nothing to say: the
    /// list has things on it and has come to its end. `skip` is where the answer was asked
    /// from, `nextSkip` where the next would be.
    public static func after(
        type: String, genre: String, also: String, more: Bool, listEmpty: Bool, skip: Int, nextSkip: Int
    ) -> (problem: String, further: Bool)? {
        let kind = plural(type)
        if !more {
            return listEmpty ? ("None of these \(kind) is both \(genre) and \(also).", false) : nil
        }
        if listEmpty {
            return ("None of the first \(nextSkip) \(kind) is both \(genre) and \(also).", true)
        }
        return ("No more \(kind) that are both \(genre) and \(also) in the next \(nextSkip - skip).", true)
    }
}

/// A row of Home's made from a plugin's list, while it has no cards to show (2026-12-24, found by a
/// review: with no plugin to give the list it said "Loading…" for good, and in a child's profile it
/// said nothing was rated for it after the first page alone).
public enum EmptyRow {
    /// How many titles of a list are looked through for one a child's profile may see.
    public static let mostLookedThrough = 200

    /// What it says. `loaded`: the plugins' own lists have been read (`trouble`: why they couldn't
    /// be); `hasList`: a plugin gives the row's; `problem`: why that list has nothing; `turnedAway`:
    /// it has titles, and this profile's ratings leave out every one so far; `goesOn`: more of them
    /// are being asked for, or about. `unrated`: why TMDB couldn't say what they're rated (2026-12-28:
    /// that was "Nothing here is rated for this profile.", or "Loading…" for as long as it was away).
    /// `unread`: one of the app's own plugins with such lists hasn't been read yet.
    public static func said(
        loaded: Bool, trouble: String?, hasList: Bool, problem: String?, turnedAway: Bool, goesOn: Bool,
        unrated: String? = nil, unread: Bool = false
    ) -> String {
        guard loaded else { return trouble ?? "Loading…" }
        guard hasList else { return unread ? PluginLists.unread : "None of your plugins gives this list." }
        if turnedAway, problem == nil {
            if let unrated { return goesOn ? unrated : TitleRules.unknown(unrated) }
            if !goesOn { return ChildsProfile.nothingRated }
        }
        return problem ?? "Loading…"
    }

    /// A row by a genre (or two) that the plugins' list (`offered`) has no name for: only what's missing
    /// is named.
    public static func noSuchGenre(_ genre: String?, also: String?, of offered: [String]) -> String {
        let missing = [genre, also].compactMap { $0 }
            .filter { !$0.isEmpty && GenreChoice.asked($0, also: "", of: offered) == nil }
        return "Your plugins' lists have no genre called \(missing.joined(separator: " or ")), so there's "
            + "nothing to show here."
    }

    /// Whether more of the list is asked for, as a Finder asks by itself: everything of it so far
    /// (`found` titles) has been turned away, nothing of it is still being asked about.
    public static func readsOn(found: Int, waiting: Bool, more: Bool, problem: String?) -> Bool {
        found > 0 && found < mostLookedThrough && !waiting && more && problem == nil
    }
}

/// Whether what a list shows still answers what's asked for, so it isn't asked again.
public enum ListOnShow {
    /// `problem`: something is said under it, or in its place; `failed`: because it couldn't be had.
    /// A Finder asks again whenever there's a problem. A row of Home's (`homeRow`) is asked each
    /// time it's scrolled to, so there only a list that couldn't be had is: a list by two genres
    /// that has come to its end was read again each time, eight pages of each (2026-12-24).
    public static func answers(
        same: Bool, problem: Bool, failed: Bool, wantsFresh: Bool, homeRow: Bool, old: Bool
    ) -> Bool {
        guard same, !wantsFresh else { return false }
        if homeRow { return !failed && !old }
        return !problem
    }
}

/// The newest of a page's askings for its list. A search typed and then cleared before
/// its answer came, or a genre changed while the list before it was still arriving: the
/// later asking is the one wanted, and the earlier one's answer, whenever it comes, is
/// left unshown. (Until 2026-10-17 a list being asked for turned every other asking
/// away, so a search cleared too soon left its answer on the page under an empty box,
/// with the genres still chosen above it but not shown: "searching removes any of the
/// genre choosings".)
public struct Askings: Equatable, Sendable {
    private var count = 0
    /// What the newest asking is for, while its answer hasn't come.
    public private(set) var asking: String?

    public init() {}

    /// A new asking, for `wanted`: its ticket. Any asking before it is no longer wanted.
    public mutating func begin(_ wanted: String) -> Int {
        count += 1
        asking = wanted
        return count
    }

    /// Whether the asking with this ticket is still the newest: its answer is wanted.
    public func isNewest(_ ticket: Int) -> Bool { ticket == count }

    /// The asking with this ticket has had its answer.
    public mutating func end(_ ticket: Int) {
        if ticket == count { asking = nil }
    }

    public var isAsking: Bool { asking != nil }
}

/// What a page says in place of a list it hasn't got: why the plugins' lists couldn't be read, that
/// they're being read, or, once they are, that none of them has what the page is for. `unread`: how
/// many of the app's own plugins couldn't be read yet, one of which may (2026-12-28).
public enum PluginLists {
    public static let unread =
        "One of the plugins Bear Media starts with couldn't be read yet, and these lists may be its."
    /// The same on a film's page with nothing to play it.
    public static let unreadWays =
        "No way to play it was found just now: one of the plugins Bear Media starts with couldn't be read yet."

    /// Settings → Plugins with every one taken out.
    public static let none =
        "You have no plugins. Add one below by its address, or put back the ones Bear Media starts with."

    public static func said(loaded: Bool, trouble: String?, unread: Bool = false, of what: String?) -> String {
        if let trouble { return trouble }
        guard loaded, let what else { return "Loading…" }
        if unread { return Self.unread }
        return "None of your plugins lists \(what). Add one that does in Settings → Plugins."
    }
}
