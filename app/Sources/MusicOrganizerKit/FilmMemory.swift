import Foundation

/// How much of a film the player holds in memory (2026-12-23, the second audit). A film on this
/// Mac, or from a torrent (which the engine has on this disk already, served at an address on this
/// computer), is held 64 MB ahead and 16 MB behind, not mpv's own 150 and 50: a torrent's film was
/// held twice, about 120 MB more while it played. One from the web keeps mpv's own: there it
/// covers a bad connection.
public enum FilmMemory {
    public static func options(for address: URL) -> [(String, String)] {
        guard isOnThisMac(address) else { return [] }
        return [("demuxer-max-bytes", "64MiB"), ("demuxer-max-back-bytes", "16MiB")]
    }

    public static func isOnThisMac(_ address: URL) -> Bool {
        if address.isFileURL { return true }
        guard let host = address.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }
}

/// The small copies of covers the app keeps in its own cache folder (`Covers`): a changed cover
/// gets a new copy and the old one stayed for good (2026-12-23, the second audit). A copy read is
/// marked so at most once a month (its date moved on), and once a month, as the app opens, those
/// not read in 90 days are cleared.
public enum CoverCopies {
    public static let unreadFor: TimeInterval = 90 * 86_400
    public static let every: TimeInterval = 30 * 86_400

    /// Whether a copy just read should have its date moved on (it's more than a month old).
    public static func isToMark(modified: Date, now: Date = Date()) -> Bool { now.timeIntervalSince(modified) > every }

    /// Whether the month has come round since the copies were last cleared.
    public static func isDue(lastCleared: Date?, now: Date = Date()) -> Bool {
        guard let lastCleared else { return true }
        return now.timeIntervalSince(lastCleared) >= every
    }

    /// The copies not read in 90 days.
    public static func toClear(_ copies: [(file: URL, modified: Date)], now: Date = Date()) -> [URL] {
        copies.filter { now.timeIntervalSince($0.modified) > unreadFor }.map(\.file)
    }
}
