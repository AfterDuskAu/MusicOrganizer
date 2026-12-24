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

    /// The same file, and not another song's that has taken its name.
    private static func isSame(_ one: Track, _ other: Track) -> Bool {
        one.path == other.path
            && (one.trackId == nil || other.trackId == nil || one.trackId == other.trackId)
    }
}
