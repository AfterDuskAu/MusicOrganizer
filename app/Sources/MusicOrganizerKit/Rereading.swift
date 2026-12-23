import Foundation

/// Reading the library again while the app is open, when it doesn't work (2026-12-23). One
/// reading that failed used to put "Something's not right" over the whole window. Now the page
/// stays as it is, the reading is tried twice more, and only then is anything said.
public enum Rereading {
    /// How long after a reading that failed the next one is tried, in seconds.
    public static let waits: [Double] = [5, 20]

    /// Said once the last of them has failed too. `why` is the engine's own words.
    public static func words(_ why: String) -> String {
        "Your library couldn't be read again, so what's shown is as it was before. "
            + "File → Reload Library tries again.\n\n\(why)"
    }
}
