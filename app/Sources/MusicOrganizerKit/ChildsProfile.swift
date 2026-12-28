import Foundation

/// What a child's profile kept to some Australian ratings shows of the films and series that are
/// here already (the owner's yes, 2026-12-24, to "a child's age ratings also hide films in your
/// Movies folder, on Home and in Video Finder"): by the same rules as the Finders (`TitleRules`).
/// A title nobody knows, or with no rating known, isn't shown; nor is one still being asked about,
/// so nothing is there for a moment and then gone. Nothing is moved or deleted by it.
public struct Sifted<One> {
    public let shown: [One]
    /// How many aren't shown. Those still being asked about aren't counted.
    public let left: Int
    /// Some are still being asked about.
    public let waiting: Bool
    /// The titles that aren't shown, those still being asked about too.
    public private(set) var unshown: [MediaItem] = []

    /// A profile that isn't kept to any: everything.
    public init(shown: [One], left: Int = 0, waiting: Bool = false) {
        (self.shown, self.left, self.waiting) = (shown, left, waiting)
    }

    /// `title`: the film or series each one is, nil (or one with no id) when no plugin knows it.
    public init(_ all: [One], title: (One) -> MediaItem?, decide: (MediaItem) -> TitleRules.Decision) {
        var (shown, left, waiting, unshown) = ([One](), 0, false, [MediaItem]())
        for one in all {
            guard let item = title(one), !item.id.isEmpty else {
                left += 1
                continue
            }
            switch decide(item) {
            case .show:
                shown.append(one)
                continue
            case .hide: left += 1
            case .waiting: waiting = true
            }
            unshown.append(item)
        }
        self.init(shown: shown, left: left, waiting: waiting)
        self.unshown = unshown
    }

    /// Said where nothing of it is shown, though there is some; nil when there's none at all, which
    /// the page says in its own words. `needsKey`: `TitleRules.needsKey`. `trouble`: why TMDB couldn't
    /// say what they're rated, which isn't that they aren't (2026-12-28).
    public func emptyNote(needsKey: String?, trouble: String? = nil) -> String? {
        guard shown.isEmpty, waiting || left > 0 else { return nil }
        if let needsKey { return needsKey }
        if waiting { return trouble ?? "Looking…" }
        return trouble.map(TitleRules.unknown) ?? ChildsProfile.nothingRated
    }
}

public enum ChildsProfile {
    /// The ratings ticked for a new child's profile.
    public static let standardRatings = ["G", "PG"]

    public static let nothingRated = "Nothing here is rated for this profile."

    /// Said under the ratings where they're chosen.
    public static let aboutRatings =
        "Only films and series with a rating ticked here are shown: in the Finders, on Home and in "
        + "Movies/Series. Australia's rating counts; where it has none, the UK's, then the US's. One with "
        + "none of the three isn't shown. With nothing ticked, any rating is."

    /// Under a shelf that isn't all shown: how many aren't, never which.
    public static func leftOut(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return count == 1 ? "1 more isn't shown in this profile." : "\(count) more aren't shown in this profile."
    }
}

extension KeptShelf {
    /// The shelf as a child's profile kept to some ratings shows it; `left`: how many of its cards
    /// aren't shown.
    public func sifted(_ decide: (MediaItem) -> TitleRules.Decision) -> (shelf: KeptShelf, left: Int, waiting: Bool) {
        let parts = [movies, series, anime].map { Sifted($0, title: \.item, decide: decide) }
        return (
            KeptShelf(movies: parts[0].shown, series: parts[1].shown, anime: parts[2].shown),
            parts.reduce(0) { $0 + $1.left }, parts.contains(where: \.waiting)
        )
    }
}

extension DeviceFilms {
    /// The films on paired devices, the same way. One whose title its device didn't say isn't shown.
    public static func sifted(
        _ groups: [(kind: String, films: [Waiting])], _ decide: (MediaItem) -> TitleRules.Decision
    ) -> (groups: [(kind: String, films: [Waiting])], left: Int, waiting: Bool) {
        let parts = groups.map { (kind: $0.kind, films: Sifted($0.films, title: \.film.card, decide: decide)) }
        return (
            parts.filter { !$0.films.shown.isEmpty }.map { (kind: $0.kind, films: $0.films.shown) },
            parts.reduce(0) { $0 + $1.films.left }, parts.contains { $0.films.waiting }
        )
    }
}
