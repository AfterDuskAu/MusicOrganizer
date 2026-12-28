import Foundation

/// The titles waiting for TMDB's word (`tmdb.facts`), asked steadily: a few out at once, each
/// one taken up as soon as another is answered (2026-11-09, as the tablet app has it since
/// 2026-11-07). Until then the app asked in tens, each ten waiting for its slowest, and a
/// question that failed was taken as "TMDB doesn't know it": the title was hidden from a child
/// until the app was opened again. A profile being changed restarts the engine, and every title
/// of a list asked in that moment was hidden (the owner, 2026-11-09: "it may record them, but
/// they dont show up").
///
/// Now a question that isn't answered puts its title back in line. Only a question the engine
/// answered without it (TMDB couldn't be asked just now) counts as a try, and a title is given
/// up after `mostTries`; the engine stopping or starting (a profile being changed) never counts,
/// nor does being offline (2026-12-24, which the engine's answer tells: `unreached`). One given up
/// may be asked about again after `againAfter`, when a page shows it: it was given up until the app
/// was next opened, so a minute without the internet hid a child's titles for the day.
public struct FactsQueue: Sendable {
    public struct Ask: Equatable, Sendable {
        public let id: String
        public let type: String
        /// What's asked of it: "language", "rating".
        public var fields: Set<String>
    }

    /// Fewer than this many of a list's titles waiting, and the list asks its plugin for its next page.
    public static let lookingAhead = 40

    /// Whether a list asks for its next page while TMDB sorts what's come. `silent`: TMDB is failing, and
    /// has been given up on for some of these (2026-12-28: the list read on to its end, page after page,
    /// for titles that couldn't be shown).
    public static func asksForMore(waiting: Int, silent: Bool) -> Bool { waiting < lookingAhead && !silent }

    public static let mostTries = 5
    /// How long a title given up is left alone.
    public static let againAfter: TimeInterval = 600

    /// In line, in the order they were put there.
    private var waiting: [Ask] = []
    /// Asked, not answered yet: what was asked of each.
    private var out: [String: Set<String>] = [:]
    private var tries: [String: Int] = [:]
    /// Given up, and when.
    private var givenUp: [String: Date] = [:]

    public init() {}

    public var hasWaiting: Bool { !waiting.isEmpty }
    public var count: Int { waiting.count + out.count }

    /// Put in line with these fields, unless it's in line or out with them already.
    public mutating func add(_ id: String, type: String, fields: Set<String>) {
        guard !fields.isEmpty else { return }
        givenUp[id] = nil
        if let asked = out[id], asked.isSuperset(of: fields) { return }
        if let place = waiting.firstIndex(where: { $0.id == id }) {
            waiting[place].fields.formUnion(fields)
        } else {
            waiting.append(Ask(id: id, type: type, fields: fields))
        }
    }

    /// The next to ask, now out.
    public mutating func next() -> Ask? {
        guard !waiting.isEmpty else { return nil }
        let ask = waiting.removeFirst()
        out[ask.id, default: []].formUnion(ask.fields)
        return ask
    }

    /// Answered.
    public mutating func answered(_ ask: Ask) {
        out[ask.id] = nil
        tries[ask.id] = nil
    }

    /// Whether a title was given up long enough ago to be asked about again.
    public func mayAskAgain(_ id: String, now: Date = Date()) -> Bool {
        givenUp[id].map { now.timeIntervalSince($0) >= Self.againAfter } ?? false
    }

    /// Not answered: back in line, at the front when nothing was its fault (the engine wasn't
    /// there), else at the end. False when it has been tried `mostTries` times: given up.
    public mutating func failed(_ ask: Ask, counts: Bool, now: Date = Date()) -> Bool {
        out[ask.id] = nil
        if counts {
            let tried = (tries[ask.id] ?? 0) + 1
            guard tried < Self.mostTries else {
                tries[ask.id] = nil
                givenUp[ask.id] = now
                return false
            }
            tries[ask.id] = tried
            add(ask.id, type: ask.type, fields: ask.fields)
        } else if let place = waiting.firstIndex(where: { $0.id == ask.id }) {
            waiting[place].fields.formUnion(ask.fields)
        } else {
            waiting.insert(ask, at: 0)
        }
        return true
    }

    /// What's known of a title once an answer for these fields has come: the fields asked taken
    /// from the answer, the rest kept from what was known (an answer about its rating alone
    /// says nothing of its language).
    public static func merged(_ known: TitleFacts?, _ said: TitleFacts, fields: Set<String>) -> TitleFacts {
        TitleFacts(
            id: said.id,
            language: fields.contains("language") ? said.language : known?.language,
            rating: fields.contains("rating") ? said.rating : known?.rating)
    }
}

/// The titles given up on for now, each with why, and which of its facts that is about (2026-12-28):
/// what isn't known isn't "not rated", and a title whose rating is known isn't blamed on TMDB because
/// its language never came.
public struct FactsUnknown: Equatable, Sendable {
    private struct Title: Equatable, Sendable {
        var why: String
        var fields: Set<String>
    }
    private var titles: [String: Title] = [:]

    public init() {}

    /// Given up on, asked for `fields`, those in `known` having been said before.
    public mutating func gaveUp(_ id: String, fields: Set<String>, known: Set<String>, why: String) {
        let missing = fields.subtracting(known).union(titles[id]?.fields ?? [])
        guard !missing.isEmpty else { return }
        titles[id] = Title(why: why, fields: missing)
    }

    /// Everything asked of it has been said.
    public mutating func answered(_ id: String) { titles[id] = nil }

    /// Why one of these isn't known, of what's `wanted`; nil when TMDB has answered for them all.
    public func why(_ ids: some Sequence<String>, wanted: Set<String>) -> String? {
        guard !titles.isEmpty else { return nil }
        for id in ids {
            if let title = titles[id], !title.fields.isDisjoint(with: wanted) { return title.why }
        }
        return nil
    }
}
