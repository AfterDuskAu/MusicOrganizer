import Foundation

/// The records kept in the app's settings, as they're read (2026-12-23, the second audit; the iPad's
/// rule of the same day): **what can't be read isn't empty, and is never saved over.** Until then
/// each was read all or nothing: one entry this build couldn't read (a shape a newer build wrote: an
/// app brought back from a copy, say) emptied the whole history, the Watchlist, what's watched, the
/// hearts, the thumbs downs or the removals from Home's rows, and the next save wrote the empty
/// answer over what was there. A paired device gives most of the watching back; hearts and profiles
/// it doesn't.
///
/// Now a list is read entry by entry (one that can't be read is left out, the rest kept), and so is a
/// table (by its keys). A record there and not a list or a table at all is put aside under
/// "<key>.unreadable" (never over one put aside before) and taken as none, so what's saved next
/// doesn't take its place for good.
public enum KeptRecords {
    /// A list kept under `key`, read entry by entry. Nil when there's none; one there and not a list
    /// at all is put aside, and taken as none.
    public static func list<T: Decodable>(_ type: T.Type, key: String, in defaults: UserDefaults) -> [T]? {
        guard let data = defaults.data(forKey: key) else {
            if defaults.object(forKey: key) != nil { putAside(key, in: defaults) }
            return nil
        }
        if let read = list(T.self, from: data) { return read }
        putAside(key, in: defaults)
        return nil
    }

    /// A table kept under `key` (by id), read entry by entry. As `list`.
    public static func table<T: Decodable>(_ type: T.Type, key: String, in defaults: UserDefaults) -> [String: T]? {
        guard let data = defaults.data(forKey: key) else {
            if defaults.object(forKey: key) != nil { putAside(key, in: defaults) }
            return nil
        }
        if let read = table(T.self, from: data) { return read }
        putAside(key, in: defaults)
        return nil
    }

    /// A list read entry by entry: one this build can't read is left out. Nil when it isn't a list.
    public static func list<T: Decodable>(_ type: T.Type, from data: Data) -> [T]? {
        try? JSONDecoder().decode(Lenient<T>.self, from: data).items
    }

    /// A table read entry by entry: an entry this build can't read is left out. Nil when it isn't
    /// a table.
    public static func table<T: Decodable>(_ type: T.Type, from data: Data) -> [String: T]? {
        (try? JSONDecoder().decode([String: Maybe<T>].self, from: data))?.compactMapValues(\.value)
    }

    /// The same, in a profile's settings that are put away (a table of them): the table as it is
    /// with that record put aside.
    public static func puttingAside(_ key: String, in stash: [String: Any]) -> [String: Any] {
        guard let kept = stash[key] else { return stash }
        var stash = stash
        stash[key] = nil
        var aside = key + ".unreadable"
        var number = 2
        while let there = stash[aside] {
            if (there as AnyObject).isEqual(kept) { return stash }
            aside = key + ".unreadable\(number)"
            number += 1
        }
        stash[aside] = kept
        return stash
    }

    /// A record that couldn't be read put aside under "<key>.unreadable" (never over one put aside
    /// before), before anything is saved in its place. It's moved, so it isn't put aside again at
    /// every start; one the same as a copy put aside already isn't kept twice.
    public static func putAside(_ key: String, in defaults: UserDefaults) {
        guard let kept = defaults.object(forKey: key) else { return }
        var aside = key + ".unreadable"
        var number = 2
        while let there = defaults.object(forKey: aside) {
            if (there as AnyObject).isEqual(kept) {
                defaults.removeObject(forKey: key)
                return
            }
            aside = key + ".unreadable\(number)"
            number += 1
        }
        defaults.set(kept, forKey: aside)
        defaults.removeObject(forKey: key)
    }
}

/// A list decoded entry by entry: what can't be read is passed over.
struct Lenient<T: Decodable>: Decodable {
    var items: [T] = []

    private struct Skip: Decodable {
        init(from decoder: Decoder) throws {}
    }

    init(from decoder: Decoder) throws {
        var list = try decoder.unkeyedContainer()
        while !list.isAtEnd {
            if (try? list.decodeNil()) == true { continue }
            if let one = try? list.decode(T.self) {
                items.append(one)
            } else if (try? list.decode(Skip.self)) == nil {
                break
            }
        }
    }
}

/// One entry of a table, or nothing when it can't be read.
struct Maybe<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(T.self)
    }
}
