import Foundation

/// The songs picked in a list, which are kept by their places in it, once the list has become
/// another. In Most Played the song that ends moves up; in Downloads one arrives above the rest.
/// The highlight stayed at the same places, over other songs, and what was chosen next from the
/// menu (Delete Downloads too) was done to those (2026-12-24).
public enum PickedSongs {
    /// The same songs' places in the list as it is now. One that's gone from it isn't picked any
    /// more. A song given other names has another file, and is known by its id.
    public static func following(_ picked: Set<Int>, from before: [Track], to after: [Track]) -> Set<Int> {
        let stayed = picked.allSatisfy { place in
            before.indices.contains(place) && after.indices.contains(place)
                && isSame(before[place], after[place])
        }
        if stayed { return picked }
        var byPath: [String: Int] = [:]
        var byId: [String: Int] = [:]
        for (place, track) in after.enumerated() {
            byPath[track.path] = byPath[track.path] ?? place
            if let id = track.trackId { byId[id] = byId[id] ?? place }
        }
        return Set(
            picked.compactMap { place in
                guard before.indices.contains(place) else { return nil }
                let song = before[place]
                if let now = byPath[song.path], isSame(song, after[now]) { return now }
                return song.trackId.flatMap { byId[$0] }
            })
    }

    /// The same for a playlist, by its songs' ids, where a song may be more than once: its second line is
    /// still its second line. One that has gone (deleted from the library, taken off on a paired phone)
    /// isn't picked any more (2026-12-29: the highlight stayed at its places, over the songs after them,
    /// and Remove from This Playlist, which asks nothing, was done to those).
    public static func following(_ picked: Set<Int>, from before: [String], to after: [String]) -> Set<Int> {
        guard before != after, !picked.isEmpty else { return picked }
        var lines: [String: [Int]] = [:]
        for (place, id) in after.enumerated() { lines[id, default: []].append(place) }
        var met: [String: Int] = [:]
        var now: Set<Int> = []
        for (place, id) in before.enumerated() {
            let turn = met[id, default: 0]
            met[id] = turn + 1
            if picked.contains(place), let there = lines[id], turn < there.count { now.insert(there[turn]) }
        }
        return now
    }

    /// What Play in a song's right-click menu plays: with several picked, those songs and no others, in
    /// the list's order (2026-12-29: 3, 7 and 12 picked played 3, 4, 5…, while Play Next beside it took
    /// the three); with one, the list from there on, as a double click does.
    public static func toPlay<Song>(_ songs: [Song], picked places: [Int]) -> (songs: [Song], startAt: Int)? {
        let picked = places.filter(songs.indices.contains).sorted()
        guard let first = picked.first else { return nil }
        return picked.count > 1 ? (picked.map { songs[$0] }, 0) : (songs, first)
    }

    /// The same file, and not another song's that has taken its name.
    private static func isSame(_ one: Track, _ other: Track) -> Bool {
        one.path == other.path
            && (one.trackId == nil || other.trackId == nil || one.trackId == other.trackId)
    }
}
