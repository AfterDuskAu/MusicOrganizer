import Foundation

/// A daily copy of a profile's records (the owner's yes, 2026-12-23, to "A daily copy of the
/// Watchlist and what's watched"): kept by the engine, the newest seven (`records.copy`), and read
/// back in Settings → Profile's What Was Watched, on Another Day (`records.copies`, `records.read`),
/// where what a day held is **added** to the profile's own by the sync's rules (`SettingsCarrier.join`),
/// never set in its place.
///
/// The records are the ones an export carries (`SettingsCarrier.records`), cleaned as an export
/// cleans them (`SettingsCarrier.cleaned`): no address a film was played from, so no plugin's
/// address and no key in one; no sign-in is a record. Each is a text by its name: a record kept as
/// JSON is its own text; one kept as something else is listed under "_values" (JSON of it in an
/// array), and one that isn't text under "_base64".
public enum RecordsCopy {
    /// The day the profile's records were last given (a profile's own setting, put away with it).
    public static let dayKey = "recordsCopiedOn"
    /// The most one copy may come to here. The engine's limit is 40 million bytes of it written as
    /// JSON, where every quote in a record's own JSON takes two: a fifth more or so (2026-12-24, a
    /// reader: 40 MB of plain text passed here and would have been refused there every day).
    public static let most = 30_000_000
    static let valuesName = "_values"
    static let base64Name = "_base64"

    /// The profile's records as texts by name; empty when it has none (a copy of nothing is
    /// never given: it would push a good one out).
    public static func texts(from defaults: UserDefaults = .standard) -> [String: String] {
        var texts: [String: String] = [:]
        var (values, base64): ([String], [String]) = ([], [])
        for key in SettingsCarrier.records.sorted() {
            guard let value = defaults.object(forKey: key) else { continue }
            if let data = value as? Data {
                let clean = SettingsCarrier.cleaned(key, data)
                if let text = String(data: clean, encoding: .utf8) {
                    texts[key] = text
                } else {
                    texts[key] = clean.base64EncodedString()
                    base64.append(key)
                }
            } else if JSONSerialization.isValidJSONObject([value]),
                let data = try? JSONSerialization.data(withJSONObject: [value]),
                let text = String(data: data, encoding: .utf8)
            {
                texts[key] = text
                values.append(key)
            }
        }
        guard !texts.isEmpty else { return [:] }
        if !values.isEmpty { texts[valuesName] = list(values) }
        if !base64.isEmpty { texts[base64Name] = list(base64) }
        return texts
    }

    /// How big the copy is, as the engine counts it (its texts' bytes, near enough).
    public static func size(_ texts: [String: String]) -> Int {
        texts.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count }
    }

    /// What a copy held, put into `defaults` (a scratch suite): only the records an export carries,
    /// whatever the copy says. Returns how many.
    @discardableResult
    static func put(_ texts: [String: String], into defaults: UserDefaults) -> Int {
        let values = Set(names(texts[valuesName]))
        let base64 = Set(names(texts[base64Name]))
        var put = 0
        for key in SettingsCarrier.records {
            guard let text = texts[key] else { continue }
            if values.contains(key) {
                guard let read = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any],
                    let value = read.first
                else { continue }
                defaults.set(value, forKey: key)
            } else if base64.contains(key) {
                guard let data = Data(base64Encoded: text) else { continue }
                defaults.set(data, forKey: key)
            } else {
                defaults.set(Data(text.utf8), forKey: key)
            }
            put += 1
        }
        return put
    }

    /// What a day held, for the yes: how many titles were on the Watchlist, and how many films and
    /// series had something watched.
    public struct Summary: Equatable, Sendable {
        public let watchlist: Int
        public let watched: Int
    }

    public static func summary(of texts: [String: String]) -> Summary {
        inScratch(texts) { copy in
            // A film's id, or an episode's ("tt1:2:3"), counted as its title's. (Anime Kitsu's have a colon
            // of their own, "kitsu:7442:2": until 2026-12-29 every anime was one title.)
            let days = Finished.saved(in: copy)?.days ?? [:]
            let titles = Set(days.keys.map {
                UnnamedWatched.title(of: $0)?.id ?? $0.split(separator: ":").first.map(String.init) ?? $0
            })
            return Summary(watchlist: Watchlist.saved(in: copy).items.count, watched: titles.count)
        }
    }

    /// What a day held added to the profile's own records, by the sync's rules (`SettingsCarrier.join`).
    public static func add(_ texts: [String: String], into defaults: UserDefaults = .standard, now: Date = Date()) {
        inScratch(texts) { copy in SettingsCarrier.join(copy, into: defaults, now: now) }
    }

    private static func inScratch<T>(_ texts: [String: String], _ work: (UserDefaults) -> T) -> T {
        let name = "org.musicorganizer.records-copy-\(UUID().uuidString)"
        let copy = UserDefaults(suiteName: name) ?? UserDefaults()
        defer { copy.removePersistentDomain(forName: name) }
        put(texts, into: copy)
        return work(copy)
    }

    private static func list(_ names: [String]) -> String {
        (try? JSONSerialization.data(withJSONObject: names)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    private static func names(_ text: String?) -> [String] {
        guard let text, let read = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String] else { return [] }
        return read
    }

    /// The days the engine has a copy for (`records.copies`).
    public struct Copies: Decodable, Sendable {
        public struct Day: Decodable, Equatable, Sendable, Identifiable {
            public let day: String
            public let size: Int
            public var id: String { day }
        }
        public let copies: [Day]
    }

    /// One day's copy (`records.read`).
    public struct Read: Decodable, Sendable {
        public let records: [String: String]
    }
}
