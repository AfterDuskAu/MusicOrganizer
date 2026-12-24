import Foundation

/// The library's index being made again (2026-12-23; the engine's `library.rebuild`): it's only a
/// cache of what the song files say, and one that's damaged kept the whole library from opening,
/// with nothing in the app to mend it. How far it has got, as the engine says it.
public struct IndexRebuild: Equatable, Sendable {
    public var message: String
    public var done: Int
    public var total: Int

    public init(message: String = "Starting…", done: Int = 0, total: Int = 0) {
        (self.message, self.done, self.total) = (message, done, total)
    }

    /// As the engine says it the first time it's heard from.
    public init(heard params: [String: Any]) {
        self.init()
        heard(params)
    }

    /// How much of it is done, 0 to 1; nil while that isn't known yet.
    public var share: Double? { total > 1 ? min(1, max(0, Double(done) / Double(total))) : nil }

    /// What the engine says of a rebuild on its way (`job.progress`).
    public mutating func heard(_ params: [String: Any]) {
        if let said = params["message"] as? String, !said.isEmpty { message = said }
        done = params["done"] as? Int ?? done
        total = params["total"] as? Int ?? total
    }

    /// The engine's own words for an index that can't be read name its command; the app has a button.
    private static let command = "`musicorg index rebuild`"

    /// Whether this problem is one that making the index again mends.
    public static func mends(_ problem: String) -> Bool { problem.contains(command) }

    /// The page's words for that problem.
    public static let problem =
        "The library's index can't be read. It's only a list Bear Media makes from your songs, so "
        + "it can be made again from them: your music, playlists and favourites are safe. It takes "
        + "some minutes."

    /// Why a rebuild ended without having made it, or what it made (`job.finished`).
    public static func ended(_ params: [String: Any]) -> (worked: Bool, words: String) {
        guard params["ok"] as? Bool == true else {
            return (false, params["error"] as? String ?? "The index couldn't be made again.")
        }
        let summary = params["summary"] as? [String: Any]
        guard let songs = summary?["library_tracks"] as? Int else { return (true, "Rebuilt.") }
        let read = songs == 1 ? "1 song" : "\(songs.formatted()) songs"
        // Songs that couldn't be read just now were kept as they were (2026-12-24: "Rebuilt: 2
        // songs." while 4 were listed, two of them in a folder that was away).
        let kept = summary?["kept_tracks"] as? Int ?? 0
        guard kept > 0 else { return (true, "Rebuilt: \(read).") }
        let some = kept == 1 ? "1 song" : "\(kept.formatted()) songs"
        let why = kept == 1
            ? "couldn't be read just now (its folder is away, or it can't be opened), so it was kept as it was"
            : "couldn't be read just now (their folder is away, or they can't be opened), so they were kept as they were"
        guard songs > 0 else { return (true, "Rebuilt. \(some) \(why).") }
        return (true, "Rebuilt: \(read) read. \(kept == 1 ? "1 more" : "\(kept.formatted()) more") \(why).")
    }
}
