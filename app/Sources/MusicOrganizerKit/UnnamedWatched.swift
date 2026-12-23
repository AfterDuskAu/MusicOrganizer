import Foundation

/// Films and series marked watched here that nothing here can name (2026-12-23, the second audit).
/// A mark travels with the sync as its episodes' ids, with no name: paste fifty finished shows on
/// another device and, here, a series not otherwise known had no green check, wasn't in Watched,
/// still showed with the Watched switch off and was still recommended, since a series counts as
/// watched only once its episodes have been read, and only those on the Watchlist, hearted, played
/// or marked here were. Now each is looked for among the plugins, a few at a time, never while a
/// film plays, and kept by name as a pasted list's are (`MarkedTitles`); one that isn't found is
/// looked for again a week later. Nothing new is sent between devices.
public enum UnnamedWatched {
    /// Looked for at most this many in one go.
    public static let most = 40
    /// One not found isn't looked for again until this long after.
    public static let again: TimeInterval = 7 * 86_400

    /// What a watched id is of: a series, by its id, for an episode ("tt0944947:1:2" is of
    /// "tt0944947"; Anime Kitsu's "kitsu:7442:2" of "kitsu:7442"), or a film, itself ("tt0111161";
    /// Kitsu's "kitsu:7442"). Only Cinemeta's and Kitsu's ids, as an import from Stremio takes them:
    /// another plugin's, one for adults among them, is never looked for. Nil for anything else.
    public static func title(of watched: String) -> (id: String, type: String)? {
        let parts = watched.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        func number(_ part: String) -> Bool { !part.isEmpty && part.allSatisfy(\.isNumber) }
        if parts[0].hasPrefix("tt"), parts[0].count > 2 {
            switch parts.count {
            case 1: return (parts[0], "movie")
            case 3 where number(parts[1]) && number(parts[2]): return (parts[0], "series")
            default: return nil
            }
        }
        guard parts[0] == "kitsu", parts.count >= 2, number(parts[1]) else { return nil }
        switch parts.count {
        case 2: return (watched, "movie")
        case 3 where number(parts[2]): return ("kitsu:\(parts[1])", "series")
        default: return nil
        }
    }

    /// The titles to look for: each film or series of what's watched (`watched`, the ids
    /// `Finished` keeps) that `known` can't name, and that hasn't been looked for and not found in
    /// the last week (`lookedFor`), each once, at most `most`.
    public static func toName(
        _ watched: some Sequence<String>, known: (String) -> Bool, lookedFor: [String: Date], now: Date = Date(),
        most: Int = most
    ) -> [(id: String, type: String)] {
        var seen = Set<String>()
        var found: [(id: String, type: String)] = []
        for id in watched {
            guard let title = title(of: id), seen.insert(title.id).inserted, !known(title.id) else { continue }
            if let looked = lookedFor[title.id], now.timeIntervalSince(looked) < again { continue }
            found.append(title)
            if found.count >= most { break }
        }
        return found
    }

    /// The times each was looked for and not found, kept for each profile, at most a few thousand.
    public static let key = "unnamedLookedFor"

    public static func saved(in defaults: UserDefaults = .standard) -> [String: Date] {
        TakenOff.decoded(defaults, key)
    }

    public static func save(_ looked: [String: Date], in defaults: UserDefaults = .standard) {
        var kept = looked
        TakenOff.trim(&kept)
        TakenOff.encode(kept, in: defaults, key)
    }
}
