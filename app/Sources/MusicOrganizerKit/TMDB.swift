import Foundation

/// TMDB (The Movie Database), with the owner's own key (2026-11-05): what the plugins don't
/// say. The engine asks (`tmdb.*`, its module `tmdb`); the app shows what came back. The key
/// is the computer's, kept by the engine and never given back to the app.
public enum TMDB {
    /// What TMDB asks every app that uses it to say, where the key is entered.
    public static let attribution = "This product uses the TMDB API but is not endorsed or certified by TMDB."

    /// The Finders' TMDB lists (the engine's **TMDB list**), with the names the owner asked for;
    /// Trending since 2026-11-11.
    public static let lists: [(id: String, name: String)] = [
        ("popular", "TMDB – Popular"), ("top_rated", "TMDB – Top Rated"), ("upcoming", "TMDB – Upcoming"),
        ("trending", "TMDB – Trending"),
    ]

    /// Whether one of TMDB's lists can be asked by genre: TMDB's trending can't.
    public static func byGenre(_ list: String) -> Bool { list != "trending" }

    /// The id the app's own stand-in for TMDB goes by among the plugins' lists.
    public static let addonId = "tmdb"

    /// The standard plugin TMDB (the owner, 2026-11-11: "lets add standard plugin, TMDB. It wont
    /// work if not Connected to API, it will be number 1 on list. Anything it cant get will come
    /// from other plugins"): made up here, and its lists are offered as a plugin's are, first in
    /// the Finders' list menus. Films and series, each list taking `skip` for its next page and,
    /// but for Trending, a genre: TMDB's own, as the engine gives them (`tmdb.genres`, A to Z, by
    /// "movie" and "series"), two at once asked in one question. Asked through `tmdb.catalog`,
    /// never as a plugin, and only with a key.
    public static func addon(genres: [String: [String]] = [:]) -> Addon {
        Addon(
            id: addonId, name: "TMDB", address: "https://www.themoviedb.org", types: ["movie", "series"],
            catalogs: ["movie", "series"].flatMap { type in
                lists.map { list in
                    var extra = [Addon.Extra(name: "skip", required: false, options: [])]
                    if byGenre(list.id), let names = genres[type], !names.isEmpty {
                        extra.insert(Addon.Extra(name: "genre", required: false, options: names), at: 0)
                    }
                    return Addon.Catalog(type: type, id: list.id, name: list.name, extra: extra)
                }
            },
            version: nil, description: nil, adult: false)
    }

    public static func isTMDB(_ addon: Addon) -> Bool { addon.id == addonId }
}

/// `tmdb.genres`' answer (2026-11-11): TMDB's genres by "movie" and "series", A to Z.
public struct TMDBGenres: Decodable, Sendable {
    public let genres: [String: [String]]
}

/// `tmdb.search`'s answer (2026-11-11): what TMDB found, by IMDb id, those with a poster.
/// `popularity` (2026-11-14) says how talked about each find is, by the same ids: Paste a List
/// takes a name with no year that several titles share as settled when one is far ahead of the
/// rest ("Friends" the series, not a film of that name). Nil from an engine from before it.
public struct TMDBFound: Decodable, Sendable {
    public let items: [MediaItem]
    public let popularity: [String: Double]?
}

/// `tmdb.episodes`' answer (2026-11-11): a series' episodes as TMDB has them, for a series no
/// plugin has episodes of, each by its IMDb id, season and number as the plugins give theirs.
public struct TMDBEpisodes: Decodable, Sendable {
    public let videos: [MediaDetails.Video]
}

/// Settings' "Original language" (the owner, 2026-11-05): Movie Finder's and Series Finder's
/// lists and searches by the language a title was first made in, as TMDB has it. All filters
/// nothing; a language keeps only what was first made in it, and leaves out what TMDB doesn't
/// know (an unknown is never taken to be safe).
public enum OriginalLanguage {
    public static let key = "originalLanguage"
    public static let all = ""

    /// The languages after All and English, by name: the film player's, and a few more that
    /// many films are made in. TMDB's code for Cantonese is "cn".
    static let others: [String] =
        (FilmLanguage.languages.map(\.code) + ["bn", "cn", "fa", "ml", "ta", "te", "tl"]).filter { $0 != "en" }

    /// Every choice, in Settings' order: All, English, then the rest by name.
    public static var offered: [String] {
        [all, "en"] + others.sorted { name($0) < name($1) }
    }

    public static func name(_ code: String) -> String {
        if code == all { return "All" }
        if code == "cn" { return "Cantonese" }
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }
}

/// Australian classifications, which a child's profile can be kept to (the owner chose
/// Australia, 2026-11-05): a film's certification, a series' rating, as TMDB has them; a
/// series' P and C are counted as G, and its AV15+ as MA15+ (the engine does that).
public enum AustralianRating {
    public static let offered = ["G", "PG", "M", "MA15+", "R18+"]

    public static func about(_ rating: String) -> String {
        switch rating {
        case "G": "General"
        case "PG": "Parental guidance recommended"
        case "M": "Mature: recommended for 15 and over"
        case "MA15+": "Not for under 15s without an adult"
        case "R18+": "Restricted to adults"
        default: rating
        }
    }

    /// The ratings allowed as a profile's menu says them: "G, PG", in their own order.
    public static func shown(_ allowed: Set<String>) -> String {
        offered.filter(allowed.contains).joined(separator: ", ")
    }
}

/// What TMDB said of a title: its original language and its Australian rating, nil where it
/// doesn't say (or wasn't asked).
public struct TitleFacts: Decodable, Equatable, Sendable {
    public let id: String
    public let language: String?
    public let rating: String?

    public init(id: String, language: String?, rating: String?) {
        (self.id, self.language, self.rating) = (id, language, rating)
    }
}

public struct FactsAnswer: Decodable, Sendable {
    public let facts: [TitleFacts]
    /// The titles left out because TMDB wasn't reached at all (2026-12-24): that says nothing of
    /// them. Nil from an engine before then, and when there are none.
    public let unreached: [String]?

    public static let away = "TMDB couldn't be reached. Check the internet connection."
    /// Reached, and it said nothing of a title, asked again and again.
    public static let silent = "TMDB didn't answer about some of these."

    /// What the answer is to a question about one title: what's known, or (nil) whether not knowing
    /// counts as a try (`FactsQueue.failed`), being offline never counting.
    public func said(of id: String) -> (facts: TitleFacts?, counts: Bool) {
        (facts.first { $0.id == id }, unreached?.contains(id) != true)
    }
}

/// A film's first days in Australia (2026-12-23, the owner's yes to "Watchlist films on the
/// calendar"): in its cinemas and at home (digital or on disc), each "2026-12-26", either missing
/// when TMDB has none for Australia. `tmdb.facts` with `want` ["days"]; an engine from before gives
/// none, and nothing is shown.
public struct ReleaseDays: Decodable, Equatable, Sendable {
    public let cinema: String?
    public let home: String?

    public init(cinema: String?, home: String?) { (self.cinema, self.home) = (cinema, home) }

    /// The answer to `tmdb.facts` asked for `days`.
    public struct Answer: Decodable, Sendable {
        public struct One: Decodable, Sendable {
            public let id: String
            public let days: ReleaseDays?
        }
        public let facts: [One]
    }

    /// The Watchlist's films worth asking about: of last year, this one or next, or with no year (those that
    /// aren't out yet, or have only just come out), each once. (Last year's since 2026-12-30: on 1 January every
    /// film of the year before left the calendar, its day at home still to come.)
    public static func wanted(_ items: [MediaItem], now: Date = Date(), in timeZone: TimeZone = .current) -> [MediaItem] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let year = calendar.component(.year, from: now)
        var seen = Set<String>()
        return items.filter { item in
            guard item.type == "movie", seen.insert(item.id).inserted else { return false }
            guard let said = item.year.flatMap({ Int($0.prefix(4)) }) else { return true }
            return (year - 1...year + 1).contains(said)
        }
    }
}

/// What a page shows of the titles it lists: by the original language chosen in Settings
/// (Movie Finder and Series Finder only), and in a child's profile by the ratings allowed.
public struct TitleRules: Equatable, Sendable {
    /// "" for every language.
    public var language: String
    /// nil for any rating; else only these.
    public var ratings: Set<String>?
    /// Whether the computer has a TMDB key, which finding a title's language and rating takes; nil
    /// until the engine has said.
    public var key: Bool?

    public init(language: String = OriginalLanguage.all, ratings: Set<String>? = nil, key: Bool? = true) {
        (self.language, self.ratings, self.key) = (language, ratings, key)
    }

    /// The rules of a page: without a key the language chosen isn't gone by, and a child's ratings
    /// are all the same (2026-12-24: with no key, or the question about it failing as the app opened,
    /// a profile kept to G and PG was shown everything).
    public static func of(language: String, ratings: Set<String>?, key: Bool?) -> TitleRules {
        TitleRules(language: key == true ? language : OriginalLanguage.all, ratings: ratings, key: key)
    }

    public enum Decision: Equatable, Sendable {
        case show, hide
        /// TMDB hasn't been asked yet.
        case waiting
    }

    /// Whether any title is left out by these.
    public func leavesOut(languageToo: Bool) -> Bool {
        (languageToo && !language.isEmpty) || ratings != nil
    }

    /// What TMDB is to be asked of a title, for the rules a page goes by; nothing until there's
    /// known to be a key.
    public func wanted(languageToo: Bool) -> [String] {
        guard key == true else { return [] }
        return (languageToo && !language.isEmpty ? ["language"] : []) + (ratings != nil ? ["rating"] : [])
    }

    /// Why nothing at all is shown in a child's profile kept to some ratings, with no key to find
    /// them by; nil otherwise.
    public var needsKey: String? {
        guard ratings != nil, key == false else { return nil }
        return "This is a child's profile: it shows only titles with an Australian rating ticked in "
            + "Settings → Profile, and finding ratings needs a TMDB key (Settings → Plugins → TMDB)."
    }

    /// Said by a Finder when its whole list is left out by these; `trouble`: why TMDB's last answers
    /// didn't come. `allWatched`: every title in it is watched, with the Watched switch off; `someWatched`:
    /// some are, and it goes by the rest (2026-12-28: "nothing here was first made in English" was said of
    /// a list with a watched English film in it). `languageToo`: as `decide` has it.
    public func noneKept(
        allWatched: Bool = false, someWatched: Bool = false, languageToo: Bool = true, trouble: String?
    ) -> String {
        if let needsKey { return needsKey }
        if allWatched { return WatchedShown.allWatched }
        if let trouble { return Self.unknown(trouble) }
        let nothing = someWatched ? "Nothing here you haven't watched" : "Nothing here"
        let made = languageToo && !language.isEmpty ? "was first made in \(OriginalLanguage.name(language))" : nil
        if ratings != nil {
            return "\(nothing) is rated for this profile" + (made.map { " and \($0), as TMDB has it." } ?? ".")
        }
        return "\(nothing) \(made ?? "is shown"), as TMDB has it. The choice is in Settings → Plugins → TMDB."
    }

    /// Said over a month of the calendar's General that shows nothing: `any`, there are releases in it, and
    /// a child's ratings leave all of them out, for now (`waiting`) or for good (2026-12-30: the month was
    /// simply empty, as if nothing came out in it).
    public func noRelease(any: Bool, waiting: Bool, trouble: String?) -> String {
        if let needsKey { return needsKey }
        guard any else { return "TMDB lists nothing for this month." }
        if waiting { return trouble ?? "Looking up what this month's films and series are rated…" }
        return trouble.map(Self.unknown) ?? "None of this month's films and series is rated for this profile."
    }

    /// Said where titles are left out because TMDB couldn't say what they are, and why it couldn't.
    public static func unknown(_ trouble: String) -> String {
        "\(trouble) What isn't known yet is left out; it's asked again in ten minutes."
    }

    /// Whether a title is shown. `languageToo`: the page goes by the language chosen (Movie
    /// Finder, Series Finder); everywhere else only a child's ratings count. A title TMDB
    /// said nothing of is left out, as is one rated otherwise or not rated.
    public func decide(_ facts: TitleFacts?, languageToo: Bool) -> Decision {
        let byLanguage = languageToo && !language.isEmpty
        guard leavesOut(languageToo: languageToo) else { return .show }
        // With no key nobody can say, so it isn't shown.
        guard let facts else { return key == false ? .hide : .waiting }
        if byLanguage, facts.language != language { return .hide }
        if let ratings, !(facts.rating.map(ratings.contains) ?? false) { return .hide }
        return .show
    }
}

/// Someone in a title's cast, with their photo.
public struct TMDBCast: Decodable, Identifiable, Hashable, Sendable {
    public let personId: Int
    public let name: String
    public let character: String?
    public let photo: String?
    public var id: Int { personId }
}

/// A title's page from TMDB: its cast, and a film's budget and revenue (US dollars); and since
/// 2026-11-11 (TMDB the standard plugin) the page itself, as `page(id:type:)` makes it. The
/// page's fields are nil from an engine before then.
public struct TMDBDetails: Decodable, Sendable {
    public let tmdbId: Int?
    public let cast: [TMDBCast]
    public let budget: Int?
    public let revenue: Int?
    public let name: String?
    public let poster: String?
    public let background: String?
    public let year: String?
    public let rating: Double?
    public let genres: [String]?
    public let description: String?
    public let runtimeMin: Int?
    public let directors: [String]?
    public let trailerVideoId: String?

    /// The title's page as TMDB has it, by the app's id for it, or nil when TMDB doesn't know
    /// it. No episodes: a series' are the plugins' (`MediaDetails.tmdbFirst`).
    public func page(id: String, type: String) -> MediaDetails? {
        guard let name, !name.isEmpty else { return nil }
        return MediaDetails(
            id: id, type: type, name: name, poster: poster, year: year, rating: rating, genres: genres ?? [],
            description: description, background: background, logo: nil, runtimeMin: runtimeMin,
            cast: cast.map(\.name), directors: directors ?? [], trailerVideoId: trailerVideoId, videos: [])
    }
}

/// A film or series someone is in, by TMDB's own id ("tmdb:550"): opened by its IMDb id,
/// asked for first (`tmdb.imdb`).
public struct TMDBCredit: Decodable, Identifiable, Hashable, Sendable {
    public let id: String
    public let type: String
    public let name: String
    public let poster: String?
    public let year: String?
    public let character: String?

    public var item: MediaItem {
        MediaItem(id: id, type: type, name: name, poster: poster, posterShape: "poster", year: year, rating: nil, genres: [])
    }
}

public struct TMDBPerson: Decodable, Sendable {
    public let id: Int
    public let name: String
    public let photo: String?
    public let biography: String?
    public let credits: [TMDBCredit]
}

/// A film coming out in Australia, or a new series, on the calendar's General.
public struct TMDBRelease: Decodable, Identifiable, Hashable, Sendable {
    public let id: String
    public let type: String
    public let name: String
    public let poster: String?
    /// "2026-11-13": the day in Australia for a film, the first episode's for a series.
    public let day: String

    public var item: MediaItem {
        MediaItem(id: id, type: type, name: name, poster: poster, posterShape: "poster", year: String(day.prefix(4)), rating: nil, genres: [])
    }
}

public struct TMDBReleases: Decodable, Sendable {
    public let releases: [TMDBRelease]
}

public struct TMDBStatus: Decodable, Sendable {
    public let hasKey: Bool
}

/// `tmdb.imdb`'s answer: the IMDb id a title's page is opened by, or nil.
public struct TMDBOpened: Decodable, Sendable {
    public let id: String?
}

public enum Money {
    /// An amount of US dollars as a film's page says it: "$63,000,000".
    public static func dollars(_ amount: Int) -> String {
        let format = NumberFormatter()
        format.numberStyle = .currency
        format.currencyCode = "USD"
        format.locale = Locale(identifier: "en_US")
        format.maximumFractionDigits = 0
        return format.string(from: NSNumber(value: amount)) ?? "$\(amount)"
    }
}
