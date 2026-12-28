import Foundation

extension KeptFile {
    /// The episodes this file holds: one ("S01E02"), or more in one file ("S01E01E02", "S01E01-E02",
    /// "S01E01-02", which hold 1 and 2; "S01E01-E03" holds 1 to 3). Empty for a film, or an episode
    /// whose number isn't known.
    public var episodesHeld: [Int] {
        guard let first = episode else { return [] }
        let stem = file.url.deletingPathExtension().lastPathComponent
        guard let numbered = Self.firstMatch(Self.seasonEpisode, in: stem), Int(numbered[2]) == first else {
            return [first]
        }
        var last = first
        var rest = numbered.after
        while let more = Self.firstMatch(Self.moreEpisodes, in: rest), let next = Int(more[1]), next > last,
            next - first < 100
        {
            last = next
            rest = more.after
        }
        return Array(first...last)
    }

    // Right after "S01E01": "E02", "-E02" or "-02" (no spaces: " - " is before a title).
    static let moreEpisodes = try! NSRegularExpression(pattern: #"^(?:-?E|-)(\d{1,4})(?!\d)"#, options: .caseInsensitive)
}

extension KeptShelf.Card {
    /// The files of a series here that have been watched, for Move Watched Episodes to Trash…
    /// (2026-12-23, the second audit): each file whose every episode is watched (`isWatched`, by the
    /// episode's id: its plugin's for that season and number where its episodes have been read, else
    /// "<series>:<season>:<episode>"). A file whose episode isn't known, or one that holds two
    /// episodes with one not watched, stays; so does every file of a series whose title isn't known.
    public func watchedFiles(episodes: [MediaDetails.Video]?, isWatched: (String) -> Bool) -> [KeptFile] {
        guard isShow, let series = item?.id else { return [] }
        return files.filter { file in
            let held = file.episodesHeld
            guard let season = file.seasonOrFirst, !held.isEmpty else { return false }
            return held.allSatisfy { number in
                let id = episodes?.first { $0.season == season && $0.episode == number }?.id
                    ?? "\(series):\(season):\(number)"
                return isWatched(id)
            }
        }
    }

    /// How much room its files take, in bytes.
    public var bytes: Int64 { files.reduce(0) { $0 + $1.file.bytes } }
}

/// Several files moved to the Trash together (a series' card): one that won't go, being converted
/// just then say, doesn't keep the rest, and what stayed is said once at the end (2026-12-24).
public enum KeptTrash {
    public struct Stayed: Equatable, Sendable {
        public let path: String
        public let why: String

        public init(path: String, why: String) { (self.path, self.why) = (path, why) }
    }

    /// What's said when some of `count` files stayed; nil when they all went. `went`: where to.
    public static func said(_ stayed: [Stayed], of count: Int, went place: String = "to the Trash") -> String? {
        guard let first = stayed.first else { return nil }
        guard count > 1 else { return first.why }
        let went = count - stayed.count
        let start = went == 0
            ? "None of the \(count) files went \(place)."
            : "\(went) of the \(count) files went \(place). \(stayed.count == 1 ? "This one" : "These") stayed:"
        var lines = [start] + stayed.prefix(5).map { "“\(($0.path as NSString).lastPathComponent)”: \($0.why)" }
        if stayed.count > 5 { lines.append("And \(stayed.count - 5) more.") }
        return lines.joined(separator: "\n")
    }
}

extension KeptShelf {
    /// How much room everything on the shelf takes, in bytes.
    public var bytes: Int64 { all.reduce(0) { $0 + $1.bytes } }
}
