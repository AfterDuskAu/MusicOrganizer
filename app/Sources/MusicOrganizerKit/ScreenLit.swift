import Foundation

/// How long a film keeps the Mac's screen on (2026-12-30, as the tablet's app has it).
public enum ScreenLit {
    /// A film that waits for more of itself may have it any moment, so its screen stays on; but one whose
    /// sharers have gone for good was waited for, with the screen lit, all night.
    public static let waits: TimeInterval = 5 * 60

    /// Whether the screen is held on now. `moves`: a film is on, not paused, at its end or unable to play.
    /// `waitingSince`: since when it has been waiting for more of itself; nil while it plays.
    public static func isHeld(moves: Bool, waitingSince: Date?, now: Date = Date()) -> Bool {
        guard moves else { return false }
        guard let waitingSince else { return true }
        return now.timeIntervalSince(waitingSince) < waits
    }
}
