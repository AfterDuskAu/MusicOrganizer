import Foundation

/// Sync by Tapping's times: when each line was tapped, and what moving the song does to them.
///
/// At its end a song goes back to its start and stops (2026-12-28: "−5 s" then was from 0:00, which cleared
/// every line tapped, and a tap was a line at 0:00): that's told by the place it's at being before the last
/// line tapped.
public struct TapTimes: Equatable, Sendable {
    public private(set) var times: [Double] = []
    /// A tap comes a moment after the ear hears the line; a little is taken off.
    static let late = 0.15

    public init() {}

    public var count: Int { times.count }

    /// The song has ended, or been started again from outside, with lines tapped already. By more than a
    /// second: a move back can come down a little before where it was asked to.
    public func isPastEnd(at position: Double) -> Bool { times.last.map { position < $0 - 1 } ?? false }

    /// A line starts now. Not one before the line it follows.
    public mutating func tap(at position: Double) {
        guard !isPastEnd(at: position) else { return }
        times.append(max(times.last ?? 0, position - Self.late))
    }

    public mutating func backOne() { if !times.isEmpty { times.removeLast() } }

    /// Where the song goes for "−5 s" and "+5 s", from where it is; back from its end, once it has ended.
    /// Going back clears the lines tapped after there, to be tapped again.
    public mutating func move(by seconds: Double, from position: Double, length: Double) -> Double {
        let from = seconds < 0 && isPastEnd(at: position) && length > 0 ? length : position
        let place = max(0, from + seconds)
        if seconds < 0 { times.removeAll { $0 > place } }
        return place
    }
}
