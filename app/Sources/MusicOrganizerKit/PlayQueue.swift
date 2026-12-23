import Foundation

/// What is playing and what comes next. Pure logic, no audio.
public struct PlayQueue: Sendable {
    public enum Repeat: String, Sendable, CaseIterable {
        case off, all, one
    }

    public private(set) var tracks: [Track] = []
    /// The order tracks are played in: positions into `tracks`.
    public private(set) var order: [Int] = []
    /// The list's own order, which turning shuffle off goes back to: the same positions as
    /// `order` always (and in the same places while shuffle is off), so a song that has left
    /// one has left both, and one put next has a place in both.
    private var list: [Int] = []
    /// The songs asked for next (`queueNext`) that haven't had their turn yet: they stay
    /// straight after the one playing whatever shuffle does.
    private var askedNext = Set<Int>()
    public private(set) var position: Int?
    public private(set) var shuffle = false
    public var repeatMode: Repeat = .off

    public init() {}

    public var current: Track? { position.map { tracks[order[$0]] } }

    public var upNext: [Track] {
        guard let position else { return [] }
        return order[(position + 1)...].map { tracks[$0] }
    }

    /// Start playing `tracks` at `start`. With shuffle on, that track plays first and
    /// the rest follow in a random order.
    public mutating func play(
        _ tracks: [Track], startAt start: Int = 0,
        using generator: inout some RandomNumberGenerator
    ) {
        self.tracks = tracks
        askedNext = []
        list = Array(tracks.indices)
        guard !tracks.isEmpty else {
            order = []
            position = nil
            return
        }
        let start = min(max(start, 0), tracks.count - 1)
        if shuffle {
            order = [start] + tracks.indices.filter { $0 != start }.shuffled(using: &generator)
            position = 0
        } else {
            order = Array(tracks.indices)
            position = start
        }
    }

    public mutating func play(_ tracks: [Track], startAt start: Int = 0) {
        var generator = SystemRandomNumberGenerator()
        play(tracks, startAt: start, using: &generator)
    }

    /// Turn shuffle on or off without changing the song that's playing. What was asked for
    /// next still comes next, and a song taken out stays out (until 2026-12-23 the order was
    /// made again from every song there had been: what was put next went anywhere, or to the
    /// very end, and what was taken out came back). Off, a song that was put next and is
    /// playing carries on from the place in the list it was put at.
    public mutating func setShuffle(
        _ on: Bool, using generator: inout some RandomNumberGenerator
    ) {
        shuffle = on
        guard let position else { return }
        let playing = order[position]
        let next: [Int] = order[(position + 1)...].filter(askedNext.contains)
        let others = list.filter { !askedNext.contains($0) }
        if on {
            order = [playing] + next + others.filter { $0 != playing }.shuffled(using: &generator)
            self.position = 0
        } else {
            let place = others.firstIndex(of: playing) ?? 0
            list = others[...place] + next + others[(place + 1)...]
            order = list
            self.position = place
        }
    }

    public mutating func setShuffle(_ on: Bool) {
        var generator = SystemRandomNumberGenerator()
        setShuffle(on, using: &generator)
    }

    /// Move to the next song and return it. `finished` means the current song played to
    /// its end (so "repeat one" plays it again); a press of Next always moves on.
    /// Nil at the end of the queue with repeat off: playback stops there.
    public mutating func advance(finished: Bool = false) -> Track? {
        guard let position else { return nil }
        if finished && repeatMode == .one { return current }
        if position + 1 < order.count {
            self.position = position + 1
        } else if repeatMode == .off {
            return nil
        } else {
            self.position = 0
        }
        moved()
        return current
    }

    /// Move to the song before, staying on the first one.
    public mutating func back() -> Track? {
        guard let position else { return nil }
        if position > 0 {
            self.position = position - 1
        } else if repeatMode == .all {
            self.position = order.count - 1
        }
        moved()
        return current
    }

    /// Another song is playing: what was asked for next and is playing now, or was gone past,
    /// has had its turn.
    private mutating func moved() {
        guard let position, !askedNext.isEmpty else { return }
        askedNext.formIntersection(order[(position + 1)...])
    }

    /// Play Next (and the Queue button beside a song that was found): play these after the song
    /// that's playing, and after any others put there the same way, in the order they were put.
    /// False when nothing is playing: there's nothing to put them after.
    public mutating func queueNext(_ more: [Track]) -> Bool {
        guard let position else { return false }
        let new = tracks.count..<(tracks.count + more.count)
        tracks += more
        order.insert(contentsOf: new, at: Self.afterAsked(from: position, in: order, askedNext))
        // In the list too, shuffled or not: where the one playing is in it.
        let place = list.firstIndex(of: order[position]) ?? 0
        list.insert(contentsOf: new, at: Self.afterAsked(from: place, in: list, askedNext))
        askedNext.formUnion(new)
        return true
    }

    public mutating func queueNext(_ track: Track) -> Bool { queueNext([track]) }

    /// The place after the one at `place` and whatever was asked for next straight after it.
    private static func afterAsked(from place: Int, in order: [Int], _ asked: Set<Int>) -> Int {
        order[(place + 1)...].firstIndex { !asked.contains($0) } ?? order.count
    }

    /// Add to Queue: play these after everything else that's to come. False when nothing is
    /// playing.
    public mutating func queueLast(_ more: [Track]) -> Bool {
        guard position != nil else { return false }
        let new = tracks.count..<(tracks.count + more.count)
        tracks += more
        order += new
        list += new
        return true
    }

    /// Take a song that's still to come back out (the Queue button pressed again). Only
    /// one that hasn't played yet; the song playing stays. False if it isn't to come.
    public mutating func removeUpcoming(_ id: Track.ID) -> Bool {
        guard let position else { return false }
        guard let at = order.indices.first(where: { $0 > position && tracks[order[$0]].id == id })
        else { return false }
        takeOut([order[at]])
        return true
    }

    /// These positions into `tracks` leave the queue, for good. Never the one playing.
    private mutating func takeOut(_ gone: Set<Int>) {
        guard !gone.isEmpty else { return }
        if let position { self.position = position - order[..<position].filter(gone.contains).count }
        order.removeAll(where: gone.contains)
        list.removeAll(where: gone.contains)
        askedNext.subtract(gone)
    }

    /// The library was read again: each of its songs here as it is now (its names, and where
    /// its file is), and the ones that aren't in it any more taken out. The one playing stays
    /// whatever happened to it, since it's open already. True if anything here changed.
    ///
    /// Until 2026-12-23 the queue kept its songs as they were when it was made: one edited
    /// (its file renamed), swapped or deleted since was looked for where it used to be, and the
    /// music stopped there.
    public mutating func refresh(with library: Library) -> Bool {
        // A library with nothing in it at all says nothing about which songs were deleted.
        guard let position, !library.tracks.isEmpty else { return false }
        var changed = false
        var gone = Set<Int>()
        for place in order {
            guard tracks[place].trackId != nil else { continue }  // played from the service
            if let now = library.now(tracks[place]) {
                if now != tracks[place] { (tracks[place], changed) = (now, true) }
            } else if place != order[position] {
                gone.insert(place)
            }
        }
        takeOut(gone)
        return changed || !gone.isEmpty
    }

    /// Jump to a song in "up next" (0 is the very next one).
    public mutating func jump(toUpNext offset: Int) -> Track? {
        guard let position, offset >= 0, position + 1 + offset < order.count else { return nil }
        self.position = position + 1 + offset
        moved()
        return current
    }
}
