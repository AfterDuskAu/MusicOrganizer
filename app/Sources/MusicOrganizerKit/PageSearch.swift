/// What ⌘F and the magnifying glass search, by the page that's showing. Until 2026-12-28 the library's
/// search bar opened over every page but three, and over Home, Settings, the Calendar or a Finder what was
/// typed in it searched nothing.
public enum PageSearch: Equatable, Sendable {
    /// The page lists the library's songs or albums: its bar narrows them.
    case library
    /// The page has a search box of its own.
    case own
    /// Neither: Songs is gone to.
    case none

    /// By the page's name (`SidebarItem.key`).
    public init(page: String) {
        switch page {
        case "artists", "youtube", "videoFinder", "movieFinder", "seriesFinder", "animeFinder", "adultFinder", "watchlist":
            self = .own
        case "downloads":
            self = .library
        default:
            self = SidebarChoice.all.contains(page) || page.hasPrefix("playlist:") ? .library : .none
        }
    }

    /// The magnifying glass's tooltip. `searching`: the library's bar is open over this page.
    public func help(searching: Bool) -> String {
        switch self {
        case .own: "Search on this page (⌘F)"
        case .library where searching: "Close search"
        case .library, .none: "Search your library (⌘F)"
        }
    }
}
