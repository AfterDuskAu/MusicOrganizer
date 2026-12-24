import Foundation

/// How often a connection that breaks off while a song's sound is being fetched is taken up again
/// (`FetchedMedia` in the app), and after how long.
public enum FetchTries {
    /// The wait before trying again after this many failures in a row, in seconds; nil to give up.
    ///
    /// Before anything has come it's given up soon, so that another address is asked for and the
    /// song starts. Once some has, what's here plays meanwhile: a connection lost for half a minute
    /// (the Wi-Fi changing over) was the end of a song with minutes of it here (2026-12-24).
    public static func wait(after failures: Int, begun: Bool) -> Double? {
        guard failures <= (begun ? 6 : 3) else { return nil }
        return begun ? 0.5 * pow(2, Double(max(failures, 1) - 1)) : 0.5
    }
}
