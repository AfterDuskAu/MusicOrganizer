import Foundation

/// A plugin that was asked something, and whether it answered (the engine's `asked`). Saying it
/// doesn't have what was asked for is an answer.
public struct PluginAsked: Codable, Equatable, Sendable {
    public let addonId: String
    public let answered: Bool

    public init(addonId: String, answered: Bool) { (self.addonId, self.answered) = (addonId, answered) }
}

/// Each plugin is read again from its address once a week, quietly (2026-12-30, the video apps' rule): what a
/// plugin has was read when it was added and never again, so “New” stayed on the year it was added in. The
/// computer's, as the plugins are.
public enum PluginsAgain {
    public static let key = "pluginsReadAgain"
    public static let every: TimeInterval = 7 * 86_400
    /// With none answering (no internet), not again sooner than this.
    public static let afterNone: TimeInterval = 3600

    /// `last`: when they were last read, `tried`: when they were last asked for. A time ahead of the clock
    /// (it was wrong then) counts for nothing.
    public static func isDue(last: Date?, tried: Date?, now: Date = Date()) -> Bool {
        func over(_ since: Date?, _ wait: TimeInterval) -> Bool {
            guard let since, since <= now else { return true }
            return now.timeIntervalSince(since) >= wait
        }
        return over(last, every) && over(tried, afterNone)
    }
}

/// An answer put together from several plugins, which says who was asked.
public protocol SaysWhoAnswered {
    var asked: [PluginAsked]? { get }
}

/// When each plugin last answered, so one that has gone quiet is named under it in Settings →
/// Plugins (2026-12-25): until then each page only went without it, and nothing said it was gone.
/// The computer's, as the plugins are, and never one for adults only: when it last answered would
/// say when it was last used.
public struct PluginAnswers: Codable, Equatable, Sendable {
    public static let key = "pluginAnswers"
    /// Quiet this long, with others answering, before it's named.
    public static let quietAfter: TimeInterval = 7 * 86_400
    /// Another plugin answered this lately: the internet was there, and it's the plugin that wasn't.
    public static let lately: TimeInterval = 3600

    struct One: Codable, Equatable, Sendable {
        var answered: Date?
        /// Since then, the first and the last time it was asked and didn't answer.
        var firstMiss: Date?
        var lastMiss: Date?
    }

    private(set) var plugins: [String: One] = [:]

    public init() {}

    /// These plugins were asked something. Any answer wipes out the times it didn't. One that
    /// didn't answer counts only when another did, in the same question or not long before.
    public mutating func heard(_ asked: [PluginAsked], at now: Date) {
        let before = plugins
        for one in asked {
            if one.answered {
                plugins[one.addonId] = One(answered: now)
            } else if asked.contains(where: \.answered) || before.contains(where: { id, its in
                id != one.addonId && its.answered.map { abs(now.timeIntervalSince($0)) <= Self.lately } ?? false
            }) {
                var its = plugins[one.addonId] ?? One()
                its.firstMiss = its.firstMiss ?? now
                its.lastMiss = now
                plugins[one.addonId] = its
            }
        }
    }

    /// The day a plugin last answered, once it has gone quiet; the first day it didn't, when it
    /// hasn't answered since this was kept. Nil while there's nothing to say.
    public func quietSince(_ id: String) -> Date? {
        guard let one = plugins[id], let first = one.firstMiss, let last = one.lastMiss,
            last.timeIntervalSince(first) >= Self.quietAfter
        else { return nil }
        return one.answered ?? first
    }

    /// Those gone quiet: that one of them doesn't answer says nothing of what it has (`addon.details`'s `gone`).
    public var quiet: [String] { plugins.keys.filter { quietSince($0) != nil }.sorted() }

    /// "Hasn't answered since 3 December"; the year too, when it isn't this one.
    public static func line(since day: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_AU")
        (format.calendar, format.timeZone) = (calendar, calendar.timeZone)
        let thisYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        format.dateFormat = thisYear ? "d MMMM" : "d MMMM yyyy"
        return "Hasn't answered since \(format.string(from: day))"
    }

    /// A plugin taken out of the list is forgotten.
    public mutating func keep(only ids: Set<String>) {
        plugins = plugins.filter { ids.contains($0.key) }
    }

    public static func saved(in defaults: UserDefaults = .standard) -> PluginAnswers {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PluginAnswers.self, from: $0) }
            ?? PluginAnswers()
    }

    public func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}
