import Foundation

/// How subtitles are drawn over a film (2026-12-23, as the iPad and Android apps have it since
/// November): their size, and white words with a dark edge or in a black box. Settings → Player,
/// for every film.
public enum SubtitleLook {
    public static let sizeKey = "subtitleSize"
    public static let boxKey = "subtitleBox"
    public static let standard = "standard"

    /// One size offered: its name, and how much larger than the player's own it is.
    public struct Size: Equatable, Sendable {
        public let id: String
        public let name: String
        public let scale: Double
    }

    /// Smallest first.
    public static let sizes = [
        Size(id: "small", name: "Small", scale: 0.8),
        Size(id: standard, name: "Standard", scale: 1.0),
        Size(id: "large", name: "Large", scale: 1.25),
        Size(id: "larger", name: "Extra Large", scale: 1.5),
    ]

    /// The size chosen, or the standard one for one not known (or none chosen yet).
    public static func size(_ id: String?) -> Size {
        sizes.first { $0.id == id } ?? sizes.first { $0.id == standard }!
    }

    /// What the film player (mpv) is told. With nothing chosen, nothing: mpv's own look, as it
    /// was. A film's own styled subtitles keep their look, and only their size changes.
    public static func playerOptions(size id: String?, box: Bool) -> [(String, String)] {
        let size = size(id)
        let scale = size.scale == 1 ? [] : [("sub-scale", String(size.scale))]
        guard box else { return scale }
        return scale + [
            // Each line in a box of the edge's colour; black, so it's a black box.
            ("sub-border-style", "opaque-box"),
            ("sub-outline-color", "#000000"), ("sub-back-color", "#000000"),
        ]
    }
}

/// Subtitles moved by hand against the film they don't quite fit (2026-12-23): half a second a
/// click, for the film that's playing.
public enum SubtitleTiming {
    public static let step = 0.5
    /// As far either way as a click goes: further off than this, they're another film's.
    public static let most = 60.0

    /// Where they are after a click, later (1) or earlier (-1).
    public static func moved(_ later: Double, by clicks: Int) -> Double {
        min(max(later + Double(clicks) * step, -most), most)
    }

    /// "Half a second later", "1.5 seconds earlier"; nil when they're as they came.
    public static func words(_ later: Double) -> String? {
        guard later != 0 else { return nil }
        let much = abs(later)
        let way = later > 0 ? "later" : "earlier"
        if much == 0.5 { return "Half a second \(way)" }
        if much == 1 { return "1 second \(way)" }
        return "\(much == much.rounded() ? String(Int(much)) : String(much)) seconds \(way)"
    }
}

/// How fast a film plays (2026-12-23): its own speed again with the next title, but kept from one
/// episode of a series to the next.
public enum FilmSpeed {
    public static let all = [0.75, 1, 1.25, 1.5, 1.75, 2]

    /// "Normal", "1.25×".
    public static func name(_ speed: Double) -> String {
        guard speed != 1 else { return "Normal" }
        return (speed == speed.rounded() ? String(Int(speed)) : String(speed)) + "×"
    }
}
