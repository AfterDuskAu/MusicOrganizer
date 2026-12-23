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
        guard let songs = (params["summary"] as? [String: Any])?["library_tracks"] as? Int else {
            return (true, "Rebuilt.")
        }
        return (true, songs == 1 ? "Rebuilt: 1 song." : "Rebuilt: \(songs.formatted()) songs.")
    }
}
