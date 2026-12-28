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
    /// Songs the library's last reading didn't have (`refresh`).
    private var missedOnce = Set<Int>()
    public private(set) var position: Int?
    public private(set) var shuffle = false
    public var repeatMode: Repeat = .off
    /// The last song was played to its end, and there was nothing after it: `current` is still that
    /// song, though it has had its turn. Until another plays, or Play is pressed again (`playsAgain`).
    public private(set) var ranOut = false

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
        ranOut = false
        askedNext = []
        missedOnce = []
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

    /// Whether a press of Next has a song to go to (`advance` isn't nil).
    public var canAdvance: Bool {
        position.map { $0 + 1 < order.count || repeatMode != .off } ?? false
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
            if finished { ranOut = true }
            return nil
        } else {
            self.position = 0
        }
        moved()
        return current
    }

    /// Play was pressed on the last song after the queue had run out: it's playing again.
    public mutating func playsAgain() { ranOut = false }

    /// Move past the songs that aren't `wanted` to the next that is, and return it. Nil, with
    /// nothing moved, when there's none: round again to the start only if the queue repeats.
    public mutating func advance(toNext wanted: (Track) -> Bool) -> Track? {
        guard let position else { return nil }
        let places = Array(order.indices[(position + 1)...]) + (repeatMode == .off ? [] : Array(0..<position))
        guard let place = places.first(where: { wanted(tracks[order[$0]]) }) else { return nil }
        self.position = place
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
        ranOut = false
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
        missedOnce.subtract(gone)
    }

    /// The library was read again: each of its songs here as it is now (its names, and where
    /// its file is), and the ones that aren't in it any more taken out. The one playing stays
    /// whatever happened to it, since it's open already. True if anything here changed.
    ///
    /// Until 2026-12-23 the queue kept its songs as they were when it was made: one edited
    /// (its file renamed), swapped or deleted since was looked for where it used to be, and the
    /// music stopped there.
    ///
    /// A song leaves when two readings running don't have it: a file being changed for its new
    /// copy (an edit, a 256 swap) isn't there for a moment, and a reading in that moment is
    /// without it. Until the second it's passed over if its turn comes, as any that can't be
    /// played is. `isWithoutSome` says a second reading is wanted.
    public mutating func refresh(with library: Library) -> Bool {
        // A library with nothing in it at all says nothing about which songs were deleted.
        guard let position, !library.tracks.isEmpty else { return false }
        var changed = false
        var (gone, missed) = (Set<Int>(), Set<Int>())
        for place in order {
            guard tracks[place].trackId != nil else { continue }  // played from the service
            if let now = library.now(tracks[place]) {
                if now != tracks[place] { (tracks[place], changed) = (now, true) }
            } else if place != order[position] {
                if missedOnce.contains(place) { gone.insert(place) } else { missed.insert(place) }
            }
        }
        takeOut(gone)
        missedOnce = missed
        return changed || !gone.isEmpty
    }

    /// The last reading of the library was without some of the songs here.
    public var isWithoutSome: Bool { !missedOnce.isEmpty }

    /// Jump to a song in "up next" (0 is the very next one).
    public mutating func jump(toUpNext offset: Int) -> Track? {
        guard let position, offset >= 0, position + 1 + offset < order.count else { return nil }
        self.position = position + 1 + offset
        moved()
        return current
    }
}

// MARK: Up Next, changed by hand

extension PlayQueue {
    /// One line of Up Next. Its id is its own: the queue may hold a song twice.
    public struct Coming: Identifiable, Hashable, Sendable {
        public let id: Int
        public let track: Track
    }

    /// The songs to come, the first `most` of them, as Up Next shows them.
    public func coming(_ most: Int) -> [Coming] {
        guard let position else { return [] }
        return order[(position + 1)...].prefix(most).map { Coming(id: $0, track: tracks[$0]) }
    }

    /// Take these lines out of Up Next, for good.
    public mutating func remove(coming ids: Set<Int>) {
        guard let position else { return }
        takeOut(ids.intersection(order[(position + 1)...]))
    }

    /// Lines of Up Next (0 is the very next song) dragged to above another, or to the end.
    /// Dragged to the front, or in among what was asked for next, a song counts as asked for
    /// next itself; and one dragged away from there no longer does.
    public mutating func move(coming offsets: IndexSet, to destination: Int) {
        guard let position else { return }
        let before = Array(order[(position + 1)...])
        guard !offsets.isEmpty, offsets.allSatisfy(before.indices.contains),
            (0...before.count).contains(destination)
        else { return }
        let dragged = offsets.map { before[$0] }
        let stays = { (one: Int) in !dragged.contains(one) }
        let after: [Int] = before[..<destination].filter(stays) + dragged + before[destination...].filter(stays)
        guard after != before else { return }
        order.replaceSubrange((position + 1)..., with: after)
        if !shuffle { list = order }
        askedNext = Set(after.prefix { askedNext.contains($0) || dragged.contains($0) })
    }
}

// MARK: kept between openings of the app

/// The queue as the app keeps it for the next time it's opened (2026-12-23): its songs, their
/// order, the one playing and how far into it, shuffle and repeat. A profile's own.
public struct KeptQueue: Codable, Equatable, Sendable {
    public static let key = "playQueue"

    /// One song: the library's own by its id, one played from the service as it was found.
    struct Song: Codable, Equatable, Sendable {
        var id: String?
        var found: SearchResult?

        init?(_ track: Track) {
            if let videoId = track.videoId {
                found = SearchResult(
                    videoId: videoId, title: track.title, artists: track.artist.map { [$0] } ?? [],
                    album: track.album, durationS: track.durationS, isExplicit: track.explicit,
                    thumbnail: track.artUrl)
            } else if let trackId = track.trackId {
                id = trackId
            } else {
                return nil
            }
        }

        /// The song as it is now. Nil when it's no longer in the library.
        func track(in library: Library) -> Track? {
            found?.track ?? id.flatMap { library.tracks(withIDs: [$0]).first }
        }
    }

    /// In the list's own order.
    var songs: [Song]
    /// The order they're played in: places in `songs`.
    var order: [Int]
    /// Which of that order was playing.
    var place: Int
    /// Those asked for next that hadn't had their turn: places in `songs`.
    var next: [Int]
    var shuffle: Bool
    var repeats: String
    /// How far into the song it was.
    var seconds: Double
    /// It had played to its end (`PlayQueue.ranOut`). Not in one kept before 28 December 2026.
    var ranOut: Bool?

    /// Some of the songs are the library's, and can only be put back from it.
    public var needsLibrary: Bool { songs.contains { $0.id != nil } }

    public static func saved(in defaults: UserDefaults = .standard) -> KeptQueue? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(KeptQueue.self, from: $0) }
    }

    public func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

extension PlayQueue {
    /// The queue as it's kept, with the song playing `seconds` in. `keeping` says which songs
    /// are: a video watched as itself isn't a song to come back to.
    public func kept(at seconds: Double, keeping: (Track) -> Bool = { _ in true }) -> KeptQueue {
        var places: [Int: Int] = [:]
        var songs: [KeptQueue.Song] = []
        for one in list where keeping(tracks[one]) {
            guard let song = KeptQueue.Song(tracks[one]) else { continue }
            places[one] = songs.count
            songs.append(song)
        }
        var kept = KeptQueue(
            songs: songs, order: order.compactMap { places[$0] }, place: 0,
            next: askedNext.compactMap { places[$0] }.sorted(), shuffle: shuffle,
            repeats: repeatMode.rawValue, seconds: 0)
        // The one playing, or the next one that's kept.
        guard let position, let from = order[position...].first(where: { places[$0] != nil }) else {
            (kept.songs, kept.order, kept.next) = ([], [], [])
            return kept
        }
        kept.place = kept.order.firstIndex { $0 == places[from] } ?? 0
        if from == order[position], seconds.isFinite { kept.seconds = max(0, seconds) }
        if ranOut, from == order[position] { kept.ranOut = true }
        return kept
    }

    /// The queue put back from what was kept, with the songs as the library has them now and
    /// without the ones it hasn't any more; and how far into its song it was (from the start,
    /// if that song has gone and it's the next one).
    public static func putBack(_ kept: KeptQueue, from library: Library) -> (queue: PlayQueue, seconds: Double) {
        var queue = PlayQueue()
        queue.shuffle = kept.shuffle
        queue.repeatMode = Repeat(rawValue: kept.repeats) ?? .off
        var places: [Int: Int] = [:]
        for (place, song) in kept.songs.enumerated() {
            guard let track = song.track(in: library) else { continue }
            places[place] = queue.tracks.count
            queue.tracks.append(track)
        }
        // Every song once: anything else isn't an order this app wrote.
        let whole = kept.order.sorted() == Array(kept.songs.indices)
        let order = whole ? kept.order : Array(kept.songs.indices)
        guard !queue.tracks.isEmpty, order.indices.contains(kept.place) else { return (queue, 0) }
        let there = { (place: Int) in places[place] != nil }
        guard let from = order[kept.place...].first(where: there) ?? order[..<kept.place].last(where: there)
        else { return (queue, 0) }
        queue.list = Array(queue.tracks.indices)
        queue.order = order.compactMap { places[$0] }
        let position = queue.order.firstIndex { $0 == places[from] } ?? 0
        queue.position = position
        queue.askedNext = Set(kept.next.compactMap { places[$0] })
            .intersection(queue.order[(position + 1)...])
        queue.ranOut = kept.ranOut == true && position + 1 == queue.order.count
        return (queue, from == order[kept.place] ? max(0, kept.seconds) : 0)
    }
}
