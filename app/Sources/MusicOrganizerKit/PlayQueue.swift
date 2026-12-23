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
    /// one has left both.
    private var list: [Int] = []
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
        queuedNext = []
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

    /// Turn shuffle on or off without changing the song that's playing.
    public mutating func setShuffle(
        _ on: Bool, using generator: inout some RandomNumberGenerator
    ) {
        shuffle = on
        guard let position else { return }
        let playing = order[position]
        if on {
            order = [playing] + list.filter { $0 != playing }.shuffled(using: &generator)
            self.position = 0
        } else {
            order = list
            self.position = list.firstIndex(of: playing) ?? 0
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
        return current
    }

    /// Up Next (the YouTube Music page's button): play `track` after the song that's
    /// playing, and after any others put there the same way, in the order they were put.
    /// False when nothing is playing: there's nothing to put it after.
    public mutating func queueNext(_ track: Track) -> Bool {
        guard let position else { return false }
        tracks.append(track)
        var at = position + 1
        while at < order.count, queuedNext.contains(order[at]) { at += 1 }
        let playing = order[position]
        order.insert(tracks.count - 1, at: at)
        let place = (list.firstIndex(of: playing) ?? position) + at - position
        list.insert(tracks.count - 1, at: min(place, list.count))
        queuedNext.insert(tracks.count - 1)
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
        queuedNext.subtract(gone)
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

    /// Songs put there by `queueNext` (positions into `tracks`).
    private var queuedNext = Set<Int>()

    /// Jump to a song in "up next" (0 is the very next one).
    public mutating func jump(toUpNext offset: Int) -> Track? {
        guard let position, offset >= 0, position + 1 + offset < order.count else { return nil }
        self.position = position + 1 + offset
        return current
    }
}
