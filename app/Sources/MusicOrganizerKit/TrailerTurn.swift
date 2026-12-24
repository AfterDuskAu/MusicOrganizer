import Foundation

/// A film's or a series' trailer, played over the songs lined up (2026-12-25: until then it took
/// their place, and they were gone). The queue is left as it is while it plays, and the song that
/// gave way to it comes back after it: from where it was, and playing only if it was playing.
public struct TrailerTurn: Sendable, Equatable {
    public let trailer: Track
    /// How far into its song the queue was, and whether that was playing.
    public let place: Double
    public let wasPlaying: Bool

    /// `over`: a trailer that's playing already, which this one follows. It's still the song that
    /// gave way to the first that comes back.
    public init(_ trailer: Track, place: Double, wasPlaying: Bool, over before: TrailerTurn? = nil) {
        self.trailer = trailer
        self.place = before?.place ?? place
        self.wasPlaying = before?.wasPlaying ?? wasPlaying
    }

    public enum After: Equatable, Sendable {
        case plays(Track, from: Double)
        /// Back as it was left, paused: nothing of it is opened until Play is pressed.
        case waits(from: Double)
        /// Nothing was lined up.
        case nothing
    }

    /// What comes after the trailer.
    public func after(_ queue: PlayQueue) -> After {
        guard let song = queue.current else { return .nothing }
        return wasPlaying ? .plays(song, from: place) : .waits(from: place)
    }
}
