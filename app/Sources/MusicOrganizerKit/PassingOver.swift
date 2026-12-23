import Foundation

/// Whether a song that can't be played is passed over for the next one (2026-12-23). One bad
/// file, or one song the service refuses, used to end the music for the evening. A song that
/// came by itself, after the one before it, is passed over; one the owner clicked isn't: it
/// stops with its message, as ever.
///
/// Three in a row at most, so an unplugged drive or a lost internet connection doesn't run
/// through the whole queue. The count goes back to nothing once a song has played a little.
public struct PassingOver: Sendable, Equatable {
    public static let mostInARow = 3
    /// How far into a song the player has got when the song counts as playing.
    public static let playing = 5.0

    /// The song that was started last came by itself.
    public private(set) var byItself = false
    private var inARow = 0

    public init() {}

    /// A song is being started: by itself, after the one before, or because it was chosen.
    public mutating func starting(byItself: Bool) {
        self.byItself = byItself
        if !byItself { inARow = 0 }
    }

    /// The song has sounded as far as `seconds`.
    public mutating func played(to seconds: Double) {
        if inARow > 0, seconds >= Self.playing { inARow = 0 }
    }

    /// The song that was started can't be played: whether to go on to the next.
    public mutating func goesOn() -> Bool {
        guard byItself, inARow < Self.mostInARow else { return false }
        inARow += 1
        return true
    }
}
