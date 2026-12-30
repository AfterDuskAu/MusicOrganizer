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

    /// The song that was started can't be played: whether to go on to the next. Never with the library's
    /// disk away (`diskAway`): none after it can be played either, so the music waits at this one
    /// (2026-12-30: three were passed over, and never heard once the disk was back).
    public mutating func goesOn(diskAway: Bool = false) -> Bool {
        guard byItself, !diskAway, inARow < Self.mostInARow else { return false }
        inARow += 1
        return true
    }

    /// Why a song of the library's can't be played: its file isn't there (`missing`), or can't be read.
    public static func why(_ title: String, missing: Bool, diskAway: Bool) -> String {
        if diskAway { return "The disk your music is on isn't connected. Connect it, then press Play." }
        return missing
            ? "“\(title)” isn't where the library says it is. Try File → Refresh." : "“\(title)” couldn't be played."
    }
}

extension PlayQueue {
    /// The song the music goes on to when the one playing can't be. While the service turns us
    /// away that's the next one that isn't its own: any other would be asked of the service too, and
    /// refused like this one (2026-12-23: up to three more requests in a row). Nil when there's
    /// none to go on to.
    public mutating func goOn(turnedAway: Bool) -> Track? {
        turnedAway ? advance(toNext: { !$0.isTheServices }) : advance()
    }
}

extension Track {
    /// Played straight from the music service. A library song isn't, nor is one from SoundCloud,
    /// which goes on giving out songs while the service refuses.
    public var isTheServices: Bool { videoId.map { !$0.hasPrefix("sc:") } ?? false }
}

/// The service turning us away for a while (2026-12-23, the owner: four songs clicked, every one
/// refused). The engine asks it nothing meanwhile and answers a click by itself, saying why. Until
/// it's over the player looks for nothing ahead of time.
public struct ServiceHold: Sendable, Equatable {
    /// How long it's taken to last when the engine doesn't say.
    public static let standard: TimeInterval = 10 * 60

    private var until: Date?

    public init() {}

    public func isOn(at now: Date = Date()) -> Bool { until.map { now < $0 } ?? false }

    /// Whether this is the service turning us away, and not a song that can't be had.
    public static func isRefusal(_ error: Error) -> Bool { (error as? RPCError)?.code == RPCError.paused }

    /// Something was asked of the service, and this is what came of it.
    public mutating func failed(_ error: Error, at now: Date = Date()) {
        guard let error = error as? RPCError, Self.isRefusal(error) else { return }
        until = error.resumeAt ?? now.addingTimeInterval(Self.standard)
    }

    /// The service answered: it isn't turning us away any more.
    public mutating func answered() { until = nil }

    /// Why a song can't be played, in one sentence.
    public static func why(_ title: String, _ error: Error) -> String {
        "“\(title)” can't be played \(isRefusal(error) ? "just now" : "from the service"): "
            + error.localizedDescription
    }
}
