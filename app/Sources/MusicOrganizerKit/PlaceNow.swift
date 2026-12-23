import Foundation

/// Where the film or video playing has got to, noted every ten seconds in a small file of its own
/// (2026-12-23, the second audit). Until then each of those notes changed what's been watched, and
/// the app's settings are one file that macOS writes whole: a megabyte and more each time, 720
/// times in a two-hour film, on the disk the film may be arriving on, and everything worked out
/// for Home and the Watchlist was worked out again behind the film. Now what's been watched takes
/// the place at a pause, at the end, when the film is shut, when the app quits or the profile is
/// left, and once a minute; and if the app is stopped hard in between, the next time it opens it
/// takes this note first, when it's newer, so ten seconds at most are lost, as before. The iPad and
/// the Android apps keep one small note the same way.
public struct PlaceNow: Codable, Equatable, Sendable {
    /// The profile it was watched in: only that profile's history takes it.
    public let profile: String
    /// The film, series or video, by the id the history knows it by.
    public let id: String
    /// A series' episode, when it's one.
    public let episodeId: String?
    public let seconds: Double
    public let length: Double
    public let at: Date

    public init(profile: String, id: String, episodeId: String?, seconds: Double, length: Double, at: Date = Date()) {
        (self.profile, self.id, self.episodeId) = (profile, id, episodeId)
        (self.seconds, self.length, self.at) = (seconds, length, at)
    }

    /// What's noted of a series as watched part way (the orange tick): its episode, else itself.
    public var part: String { episodeId ?? id }

    /// The note, written whole (a few hundred bytes): never half of one.
    public func write(to file: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// The note in this file, or nil when there's none or it can't be read.
    public static func read(from file: URL) -> PlaceNow? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(PlaceNow.self, from: data)
    }
}

extension WatchHistory {
    /// A place noted in passing put in: only for something already in the history, the same
    /// episode of it, and when it's newer than what the history has. Returns whether it was.
    @discardableResult
    public mutating func take(_ note: PlaceNow) -> Bool {
        guard note.length > 0, let entry = entries.first(where: { $0.id == note.id }),
            entry.episodeId == note.episodeId, entry.at < note.at
        else { return false }
        place(note.id, seconds: note.seconds, length: note.length, now: note.at)
        return true
    }
}
