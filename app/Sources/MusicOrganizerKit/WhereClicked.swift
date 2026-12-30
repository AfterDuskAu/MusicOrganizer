/// Where the owner was when they clicked, for something that starts, or is asked, once an answer has come:
/// the profile, the page and what was open over it, and the films opened by then. Changed since, they've gone
/// on to something else (2026-12-29).
public struct WhereClicked<Page: Equatable>: Equatable {
    public let profile: String
    public let films: Int
    public let page: Page
    /// The page open over it, by its id: a film's, a series'.
    public let over: String?
    /// The window put away in the menu bar.
    public let away: Bool

    public init(profile: String, films: Int, page: Page, over: String?, away: Bool) {
        (self.profile, self.films, self.page, self.over, self.away) = (profile, films, page, over, away)
    }

    /// What becomes of a question that was asked for here and is ready now (Download Season's, Play All's:
    /// the plugins are asked first).
    public enum Question: Equatable { case now, later, never }

    /// It's asked on the page that was clicked, with nothing over it (2026-12-30: it came up over a film started
    /// meanwhile, or on a page in a window that's never shown). Until that page is in sight again it waits; with
    /// the page shut, or another profile's showing, it isn't asked.
    /// - `filmOpen`: whether a film is in the player now, and `open`: the pages open over the one clicked on now.
    public func question(at now: Self, filmOpen: Bool, open: [String]) -> Question {
        if now.profile != profile { return .never }
        if let over, !open.contains(over) { return .never }
        return !filmOpen && !now.away && now.page == page && now.over == over ? .now : .later
    }
}

/// A card clicked in Home's Continue Watching or New Episodes whose film or episode is still being found: its
/// series read, its plugins asked how it can be played. **It starts only while the owner is where they clicked**
/// (2026-12-30): another card, a song or a film played, another page, a title's page or Settings opened, and
/// nothing starts by itself over it.
public struct CardClicked<Place: Equatable> {
    /// What the card is of: it shows a spinner.
    public private(set) var id: String?
    private var place: Place?
    /// Goes up with each click and as one is let go of: the same card clicked again, after another page was
    /// looked at, is another click, and what the first one's answer brings isn't wanted.
    private var number = 0

    public init() {}

    /// A card clicked: its number, for what's asked for it to say which click it's for. Nil for the one that's
    /// being found already.
    public mutating func clicked(_ id: String, at place: Place) -> Int? {
        guard self.id != id else { return nil }
        number += 1
        (self.id, self.place) = (id, place)
        return number
    }

    /// Whether that click is still meant, with the owner where they are now.
    public func isWanted(_ click: Int, at now: Place) -> Bool { click == number && id != nil && place == now }

    /// The owner is somewhere now: anywhere but where they clicked, and it isn't wanted.
    public mutating func moved(to now: Place) {
        if id != nil, place != now { letGo() }
    }

    /// What was asked for by that click has come, or can't: its card says no more.
    public mutating func ends(_ click: Int) {
        if click == number { letGo() }
    }

    /// Nothing is wanted any more.
    public mutating func letGo() {
        number += 1
        (id, place) = (nil, nil)
    }
}
