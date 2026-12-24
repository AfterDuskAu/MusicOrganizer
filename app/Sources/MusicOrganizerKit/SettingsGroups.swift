/// The Settings page's groups, in the owner's order (2026-10-12): Profile, Player, Plugins,
/// Sync and General. The page is one long page made of their parts; the groups are named down
/// its left.
public struct SettingsGroup: Identifiable, Equatable, Sendable {
    /// A part of a group: one of the forms the page is made of, with its own heading when it
    /// isn't the group's first.
    public struct Part: Identifiable, Equatable, Sendable {
        public let id: String
        public var title: String?
    }

    public let id: String
    public let title: String
    public let parts: [Part]

    /// The groups and their parts. A part's id is what a page asks for by name (the names the
    /// seven sections had are still good: "downloads", "lyrics", "deleted"…).
    ///
    /// **Paste a List is the last thing on the page** (the owner, 2026-12-24: "the big boxes of
    /// shows already watched, and watchlisted and those that are in settings should be at the
    /// bottom, and not taking up so much space right at the top"), with no heading of its own:
    /// it's one row, which opens.
    public static let all: [SettingsGroup] = [
        SettingsGroup(id: "profile", title: "Profile", parts: [
            Part(id: "profiles"), Part(id: "deleted", title: "Deleted Items"),
            Part(id: "moving", title: "Export and Import"),
            Part(id: "anotherDay", title: "What Was Watched, on Another Day"),
        ]),
        SettingsGroup(id: "player", title: "Player", parts: [Part(id: "play")]),
        SettingsGroup(id: "plugins", title: "Plugins", parts: [
            Part(id: "addons"), Part(id: "tmdb", title: "TMDB"), Part(id: "downloads", title: "Downloads"),
        ]),
        SettingsGroup(id: "sync", title: "Sync", parts: [
            Part(id: "sharing"), Part(id: "lyrics", title: "Lyrics"),
        ]),
        SettingsGroup(id: "general", title: "General", parts: [
            Part(id: "look"), Part(id: "legal", title: "Terms and Privacy"), Part(id: "paste"),
        ]),
    ]

    /// Where a name leads: a group's own, a part's, or one from before the regrouping.
    public static func anchor(for asked: String) -> String {
        if asked == "terms" || asked == "privacy" { return "legal" }
        return of(asked) == nil ? "profile" : asked
    }

    /// The group a heading or a part belongs to.
    public static func of(_ id: String) -> String? {
        all.first { $0.id == id || $0.parts.contains { $0.id == id } }?.id
    }
}

/// What a card of Paste a List is doing, as the card says it and, since 2026-12-24, the closed row
/// at the bottom of Settings that the two cards are under.
public struct PasteProgress: Equatable, Sendable {
    public let looking: Bool
    public let adding: Bool
    public let done: Int
    public let of: Int

    public init(looking: Bool = false, adding: Bool = false, done: Int = 0, of: Int = 0) {
        self.looking = looking
        self.adding = adding
        self.done = done
        self.of = of
    }

    /// "Adding… 12 of 40", "Looking… 8 of 50". Nil when nothing is under way.
    public var said: String? {
        if adding { return "Adding… \(done) of \(of)" }
        return looking ? "Looking… \(done) of \(of)" : nil
    }

    /// The one line for both cards: what's being added before what's only being looked for.
    public static func said(_ cards: [PasteProgress]) -> String? {
        (cards.first(where: \.adding) ?? cards.first(where: \.looking))?.said
    }
}
