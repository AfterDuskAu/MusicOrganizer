import Foundation

/// The film player's moon (the owner's yes, 2026-12-23: "The player gets Stop After This Episode and
/// a 30 or 60 minute sleep timer"): Off, After This Episode (an episode only), In 30 Minutes or In 60
/// Minutes. When it's time, the sound fades over five seconds and the film pauses, its place kept,
/// and the screen may sleep as after "Are you still watching?" (the Mac itself never is put to
/// sleep). It goes on over Play All and the next episode starting by itself, is off again when the
/// player is shut or it has gone off, and is never remembered. Its clock goes on while the film is
/// paused.
public struct SleepTimer: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// At the end of the episode that's playing, instead of going on to the next.
        case afterThisEpisode
        /// So many minutes after it was chosen, by the clock.
        case minutes(Int)
    }

    public let kind: Kind
    /// When it was chosen.
    public let since: Date

    /// How long the sound takes to fade before the film pauses.
    public static let fade: TimeInterval = 5
    /// The menu's times, in minutes.
    public static let choices = [30, 60]

    public init(_ kind: Kind, since: Date = Date()) {
        (self.kind, self.since) = (kind, since)
    }

    /// Seconds left: by the clock for so many minutes (paused or not), by the episode's own place for
    /// After This Episode. Nil while an episode's length isn't known yet.
    public func left(now: Date = Date(), time: Double, length: Double) -> Double? {
        switch kind {
        case .minutes(let minutes): return since.addingTimeInterval(Double(minutes) * 60).timeIntervalSince(now)
        case .afterThisEpisode: return length > 0 ? max(length - time, 0) : nil
        }
    }

    /// How loud the film plays, of its own sound: all of it until the last five seconds, then less
    /// and less to nothing.
    public static func loudness(left: Double?) -> Double {
        guard let left, left < fade else { return 1 }
        return max(0, left / fade)
    }

    /// Time for the film to pause: so many minutes are up. (After This Episode goes off at the
    /// episode's own end, when the next one would have started.)
    public func isDue(left: Double?) -> Bool {
        guard case .minutes = kind, let left else { return false }
        return left <= 0
    }

    /// What's shown beside the moon while it's on: "29:41", or "This Episode".
    public func label(left: Double?) -> String {
        switch kind {
        case .afterThisEpisode: return "This Episode"
        case .minutes: return clockTime(max(left ?? 0, 0).rounded(.up))
        }
    }
}
