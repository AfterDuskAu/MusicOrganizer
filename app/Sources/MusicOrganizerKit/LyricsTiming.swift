import Foundation

extension Track {
    /// Whether to ask for this one's lyrics as it plays. Of a song in the library, always: with no
    /// words in its file it may have had some found and timed by what's heard in it, kept apart
    /// from the file (2026-12-23). A saved video keeps none: they're looked up by its id.
    public var mayHaveLyrics: Bool {
        !isVideo || lyrics != .none || sourceId != nil || videoId != nil
    }
}

/// Lyrics that time themselves (2026-12-21, the owner: "is there anyway to include the
/// changes that youd make on your own, so the song ... would be able to sync if
/// downloaded, or when played?"). On 2 October they chose that a video's lyrics are lined
/// up only by the Karaoke button, since "timing every video that's played would spend
/// requests on videos nobody is reading the lyrics of": so it's done by itself only once
/// the lyrics have been wanted on the screen for `waitS`, and once for each song.
public struct LyricsTiming: Sendable {
    public static let key = "timesLyricsByItself"
    /// Long enough that songs skipped through ask nothing.
    public static let waitS = 10.0
    /// When a song or video that couldn't be timed may be tried again while the app stays open.
    static let againAfterS = 6 * 3600.0
    /// When one that couldn't even be asked about may be (2026-12-24): the internet was away, or
    /// the engine was starting. That says nothing of the song, so it doesn't wait the six hours.
    static let againAfterFailureS = 600.0

    private var tried: [String: Date] = [:]
    private var failed: [String: Date] = [:]

    public init() {}

    /// What's playing with no lyrics in time with it, or nil when there's nothing to do.
    /// `video` is the id of the video showing; `videoFits` that it's the song second for
    /// second, so the song's own timed lyrics do.
    public static func untimed(
        path: String, synced: Bool, video: String?, videoFits: Bool, timedToVideo: Bool
    ) -> String? {
        if let video {
            return timedToVideo || (synced && videoFits) ? nil : "\(path)|\(video)"
        }
        return synced ? nil : path
    }

    public func isDue(_ what: String, now: Date = Date()) -> Bool {
        if let last = failed[what] { return now.timeIntervalSince(last) >= Self.againAfterFailureS }
        guard let last = tried[what] else { return true }
        return now.timeIntervalSince(last) >= Self.againAfterS
    }

    public mutating func noteTried(_ what: String, now: Date = Date()) {
        (tried[what], failed[what]) = (now, nil)
    }

    /// It was tried, and nothing could be asked.
    public mutating func noteFailed(_ what: String, now: Date = Date()) {
        (tried[what], failed[what]) = (nil, now)
    }

    /// The internet is back: what couldn't be asked about is due again at once.
    public mutating func internetIsBack() { failed = [:] }
}
