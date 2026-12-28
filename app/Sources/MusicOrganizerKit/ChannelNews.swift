import Foundation

/// The newest videos of the channels followed, for the calendar and Home's New Videos (2026-12-23,
/// the second audit). Until then the calendar read the first eight channels followed and Home the
/// first six, of a list in the order of their names: follow fifteen and nothing past the middle of
/// the alphabet ever showed in either, and each asked for the same channels on its own clock, and
/// forgot it all when the app closed. Now one reader takes every channel in turn: each hour the
/// eight read longest ago (one never read first), and what was found of each is kept with when, on
/// this Mac, so the pages open with it. Thirty channels are all read in four hours, with fewer
/// questions than before.
public struct ChannelNews: Codable, Equatable, Sendable {
    /// What a channel had when it was last read.
    public struct Read: Codable, Equatable, Sendable {
        public var at: Date
        public var videos: [VideoHit]
    }

    public private(set) var read: [String: Read] = [:]
    /// When the last round began.
    public private(set) var roundAt: Date?

    /// Channels read in one round.
    public static let each = 8
    /// The newest videos kept of each.
    public static let videosEach = 8
    /// How often a round is due.
    public static let every: TimeInterval = 3600

    public init() {}

    public func isDue(now: Date = Date()) -> Bool {
        roundAt.map { now.timeIntervalSince($0) >= Self.every || $0 > now } ?? true
    }

    /// Whose turn it is: the channels never read, in the order followed, then those read longest ago.
    public func turn(of followed: [String], each: Int = each) -> [String] {
        let channels = Self.once(followed)
        let never = channels.filter { read[$0] == nil }
        let known = channels.enumerated().filter { read[$0.element] != nil }
            .sorted { (read[$0.element]!.at, $0.offset) < (read[$1.element]!.at, $1.offset) }
            .map(\.element)
        return Array((never + known).prefix(max(each, 0)))
    }

    /// Channels followed that have never been read (one just followed): read at once, between
    /// rounds, so its videos don't wait up to an hour.
    public func unread(of followed: [String], each: Int = each) -> [String] {
        Array(Self.once(followed).filter { read[$0] == nil }.prefix(max(each, 0)))
    }

    /// A round has been read (`found`: each channel's videos, nil for one that couldn't be had). One
    /// that couldn't be had counts as its turn, keeping what it had, so a channel that's gone isn't
    /// asked for first for ever; but a round where none could be had (the internet away) changes
    /// nothing, and is due again. True when it was taken. `round` false: channels just followed,
    /// read between rounds, which leave the next round when it was.
    @discardableResult
    public mutating func took(_ found: [(channel: String, videos: [VideoHit]?)], at now: Date, round: Bool = true)
        -> Bool
    {
        guard found.contains(where: { $0.videos != nil }) else { return false }
        for (channel, videos) in found {
            let kept = videos.map { Array($0.prefix(Self.videosEach)) } ?? read[channel]?.videos ?? []
            read[channel] = Read(at: now, videos: kept)
        }
        if round { roundAt = now }
        return true
    }

    /// What's kept of channels no longer followed is let go. True when something went.
    @discardableResult
    public mutating func keepOnly(_ followed: [String]) -> Bool {
        let wanted = Set(followed)
        let before = read.count
        read = read.filter { wanted.contains($0.key) }
        return read.count != before
    }

    /// The videos of the channels followed, each channel's newest `each` at most, the newest first.
    public func videos(of followed: [String], each: Int = videosEach) -> [VideoHit] {
        VideoSort.newest.arranged(Self.once(followed).flatMap { read[$0]?.videos.prefix(each) ?? [] })
    }

    /// What Home's rows of new videos say with none to show. `unasked`: not one channel could be
    /// asked. `allWatched`: there are new ones, every one of them watched or begun, on the row that
    /// leaves those out.
    public static func noneSaid(reading: Bool, unasked: Bool, allWatched: Bool) -> String {
        if reading { return "Looking at your channels…" }
        if allWatched { return "You've watched or started all the newest ones." }
        return unasked
            ? "Your channels couldn't be looked at just now. ⌘R looks again." : "Nothing new was found."
    }

    static func once(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    // MARK: kept on this Mac

    /// Each profile's, in the app's cache folder (never in the library, nor the settings, which
    /// macOS writes whole at every change).
    public static func file(for profile: String, in caches: URL) -> URL {
        let safe = profile.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return caches.appendingPathComponent("channel-news-\(safe).json")
    }

    public static func load(from file: URL) -> ChannelNews {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ChannelNews.self, from: $0) } ?? ChannelNews()
    }

    public func save(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }
}
