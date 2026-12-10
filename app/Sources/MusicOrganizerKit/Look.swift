import Foundation

/// How the app is dressed: Settings → App Layout (owner, 2026-10-03). The pages and what's
/// on them are the same in every look; only the colours and the headings' type change.
public enum AppLook: String, CaseIterable, Sendable {
    /// macOS's own colours and type, light or dark as the Mac is set: the app as it was.
    case native
    /// Warm near-black with cream text, an amber highlight and serif headings. Always dark.
    case warm
    /// The owner's black look (2026-12-11, from their photo app: "black, solid square
    /// bars, it also has a white version in settings"; and the same day "it should be blck
    /// nd white, nd white nd blck, goldish color for selected items"): near-black, every
    /// button a black card with almost square corners and a white edge, serif headings,
    /// and gold only for what's chosen (a row, a segment, a ticked box). Always dark.
    case blackWhite
    /// The same look with black and white swapped. Always light.
    case whiteBlack

    /// Where the choice is saved. It's the computer's, not a profile's: a look is put on
    /// when the app opens, and switching profiles doesn't reopen it.
    public static let key = "appLook"

    /// What's saved, read back: anything unknown (or nothing) is the native look.
    public init(saved: String?) {
        self = saved.flatMap(AppLook.init(rawValue:)) ?? .native
    }

    /// The owner's names for them.
    public var title: String {
        switch self {
        case .native: "Apple Native Build"
        case .warm: "Warm Look"
        case .blackWhite: "Black and White"
        case .whiteBlack: "White and Black"
        }
    }

    /// The black-and-white look, in either of its versions.
    public var isMono: Bool { self == .blackWhite || self == .whiteBlack }

    /// The black-and-white look's colours for this version; nil for a look that isn't it.
    public var mono: MonoPalette? {
        switch self {
        case .blackWhite: .black
        case .whiteBlack: .white
        case .native, .warm: nil
        }
    }

    /// Whether the window's title bar is see-through, the page's colour running to the
    /// top of the window: every look but the native one.
    public var seeThroughTitleBar: Bool { self != .native }

    public var about: String {
        switch self {
        case .native:
            "The Mac's own colours and type, light or dark as your Mac is set."
        case .warm:
            "Warm near-black with cream text, an amber highlight and serif headings; the top "
                + "of the window takes its colour from the song that's playing. Always dark."
        case .blackWhite:
            "Near-black, with every button a black card edged in white, serif headings, and "
                + "gold only for what's chosen: a row, a segment, a ticked box."
        case .whiteBlack:
            "Black and White's white version: black and white swapped."
        }
    }
}

/// A colour as red, green and blue, each from 0 to 1.
public struct RGB: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    /// From the six digits a colour is usually written with: `RGB(0x1F1915)`.
    public init(_ hex: UInt32) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
    }

    /// How bright it looks, from 0 (black) to 1 (white): the measure contrast is worked
    /// out from (WCAG 2).
    public var luminance: Double {
        func linear(_ part: Double) -> Double {
            part <= 0.03928 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// How well one colour reads on the other, from 1 (the same) to 21 (black on white).
    /// Text wants 4.5 or more; 7 or more is comfortable.
    public func contrast(with other: RGB) -> Double {
        let (lighter, darker) = (max(luminance, other.luminance), min(luminance, other.luminance))
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// What this colour, taken from a part of a cover, gives the glow at the top of the
    /// Warm Look's window. The colour keeps its own hue, a little stronger, and is
    /// brought to a brightness that shows on a dark page without glaring (a dark red
    /// cover glows red; a white one doesn't light the window up). A part with next to
    /// no colour of its own (black, white, grey) gives `plain` instead.
    public func glow(plain: RGB) -> RGB {
        let (most, least) = (max(red, green, blue), min(red, green, blue))
        guard most >= 0.1, (most - least) / most >= 0.15 else { return plain }
        let spread = most - least
        var hue: Double  // in sixths of the colour wheel
        if most == red {
            hue = (green - blue) / spread
        } else if most == green {
            hue = 2 + (blue - red) / spread
        } else {
            hue = 4 + (red - green) / spread
        }
        if hue < 0 { hue += 6 }
        let strength = min(1, spread / most * 1.2)
        let brightness = min(max(most, 0.5), 0.72)
        // Back from hue, strength and brightness to red, green and blue.
        let part = Int(hue) % 6
        let along = hue - Double(Int(hue))
        let low = brightness * (1 - strength)
        let falling = brightness * (1 - strength * along)
        let rising = brightness * (1 - strength * (1 - along))
        switch part {
        case 0: return RGB(red: brightness, green: rising, blue: low)
        case 1: return RGB(red: falling, green: brightness, blue: low)
        case 2: return RGB(red: low, green: brightness, blue: rising)
        case 3: return RGB(red: low, green: falling, blue: brightness)
        case 4: return RGB(red: rising, green: low, blue: brightness)
        default: return RGB(red: brightness, green: low, blue: falling)
        }
    }
}

/// The Warm Look's colours, all in one place. A test checks the text can be read on every
/// surface, so a colour changed here can't quietly make a page hard to read.
public enum WarmPalette {
    /// Behind the pages.
    public static let page = RGB(0x1F1915)
    /// Behind the sidebar: a shade darker than the pages.
    public static let sidebar = RGB(0x18130F)
    /// The player bar along the bottom: a shade lighter, so it reads as its own strip.
    public static let bar = RGB(0x2A211B)
    /// A panel beside or on a page (the lyrics beside the library, a list's footer).
    public static let panel = RGB(0x272019)
    /// Words: cream, not white.
    public static let text = RGB(0xF2E8D9)
    /// The glow at the top of the window while nothing plays, and what a cover with no
    /// colour of its own gives it: the amber of a lamp.
    public static let glow = RGB(0x9A6336)

    public static let surfaces = [page, sidebar, bar, panel]

    /// macOS's own highlight colours, by the number macOS saves them under. The Warm
    /// Look uses orange: the nearest of them to amber.
    public static let highlight = 1
}

/// The black-and-white look's colours, in its two versions (the owner, 2026-12-11: their
/// photo app's look, its values copied here, not shared; then "it should be blck nd white,
/// nd white nd blck, goldish color for selected items"). Black and white only, but for gold
/// on what's chosen: a row's bar, a segment, a ticked box, a card that's on. The white
/// version is the black one swapped, with a deeper gold so words in it stay readable on
/// white. A test checks the words can be read on every surface, and on the chosen row's bar.
public struct MonoPalette: Equatable, Sendable {
    /// Behind the pages and the sidebar.
    public let page: RGB
    /// A panel beside or on a page, and the player bar: a shade apart from the page.
    public let panel: RGB
    /// A button's face: black in the black version, white in the white one.
    public let card: RGB
    /// Words, and a button's edge (let through less: `lineStrength`).
    public let text: RGB
    /// What's chosen: the words and edge of a card that's on, a ticked box, a segment.
    public let gold: RGB
    /// The chosen row's solid bar (the sidebar's, a list's), as the owner's picture has it.
    public let bar: RGB
    /// Words on that bar.
    public let textOnBar: RGB
    /// A button that takes something away: its edge and words.
    public let danger: RGB
    /// How strongly a plain button's edge shows (the page's main button has it whole).
    public let lineStrength: Double
    /// How strongly the thin line under a list's rows shows.
    public let ruleStrength: Double

    public static let black = MonoPalette(
        page: RGB(0x07070B), panel: RGB(0x0E0E16), card: RGB(0x000000), text: RGB(0xF4F1EA),
        gold: RGB(0xD8B36A), bar: RGB(0x89783E), textOnBar: RGB(0xF4F1EA),
        danger: RGB(0xC8574E), lineStrength: 0.4, ruleStrength: 0.14)

    public static let white = MonoPalette(
        page: RGB(0xF8F8F4), panel: RGB(0xF1F1E9), card: RGB(0xFFFFFF), text: RGB(0x0B0E15),
        gold: RGB(0x7D5F24), bar: RGB(0x5E4E1E), textOnBar: RGB(0xF8F8F4),
        danger: RGB(0xA33A32), lineStrength: 0.4, ruleStrength: 0.14)

    public var surfaces: [RGB] { [page, panel, card] }

    /// How a button's words are spaced out (they're small capitals).
    public static let buttonTracking = 1.0
    /// A button's corners: almost square.
    public static let buttonCorner = 3.0
    /// The chosen row's bar's corners.
    public static let barCorner = 4.0
    /// The glow round the page's main button and a card that's on, in points.
    public static let glowRadius = 7.0

    /// macOS's own highlight colour for the look (a ring round a text field, a row chosen in
    /// a list macOS draws), by the number macOS saves it under: yellow, the nearest of them
    /// to gold.
    public static let highlight = 2
}
