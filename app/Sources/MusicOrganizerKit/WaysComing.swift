import Foundation

/// The engine's `addon.answered` (2026-12-24): one plugin's part of an `addon.streams` asked with a
/// `token`, the moment it answers or fails. `place` is which of the plugins asked it is, in the owner's
/// order; with neither a source nor a problem, it answered with nothing to play.
public struct AddonAnswered: Decodable, Sendable {
    public let token: String
    public let place: Int
    public let of: Int
    public let source: StreamsAnswer.Source?
    public let problem: StreamsAnswer.Problem?

    /// From a notice as it arrived; nil when it isn't one.
    public init?(_ params: [String: Any]) {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard JSONSerialization.isValidJSONObject(params),
            let data = try? JSONSerialization.data(withJSONObject: params),
            let read = try? decoder.decode(AddonAnswered.self, from: data)
        else { return nil }
        self = read
    }
}

/// A title's ways to play as its plugins answer (2026-12-24: the page showed none until the slowest had,
/// up to eight seconds), by the video apps' rule: what has come in the first second, or everything if
/// all have answered sooner, in the owner's order; then each plugin that answers after that **at the
/// end**, so nothing shown moves under the pointer. The engine's answer is the last word.
public struct WaysComing: Sendable {
    /// How long the quick ones are waited for before any is shown.
    public static let first: Duration = .seconds(1)

    /// What a page is told.
    public struct Told: Sendable {
        /// What it shows, those that came late after the rest.
        public let shown: StreamsAnswer
        /// The engine's whole answer, in the owner's order of plugins, which is what a way is chosen by
        /// (`NextEpisode.way`); nil while some are still being asked.
        public let whole: StreamsAnswer?

        public init(shown: StreamsAnswer, whole: StreamsAnswer?) { (self.shown, self.whole) = (shown, whole) }
    }

    private var parts: [AddonAnswered] = []
    private var isShowing = false

    public init() {}

    /// One plugin has answered. What to show now; nil in the first second, and for a plugin with
    /// nothing to say.
    public mutating func heard(_ part: AddonAnswered) -> Told? {
        guard !parts.contains(where: { $0.place == part.place }) else { return nil }
        parts.append(part)
        if !isShowing, parts.count >= part.of { return show() }
        return isShowing && (part.source != nil || part.problem != nil) ? told : nil
    }

    /// The first second has passed, or all have answered: what has come, in the owner's order. Nil when
    /// it's showing already.
    public mutating func show() -> Told? {
        guard !isShowing else { return nil }
        isShowing = true
        parts.sort { $0.place < $1.place }
        return told
    }

    /// The engine's answer, whole: what's shown keeps its place, and anything of it that wasn't told
    /// comes after.
    public func ended(_ whole: StreamsAnswer) -> Told {
        guard isShowing else { return Told(shown: whole, whole: whole) }
        return Told(shown: whole.ordered(by: parts.compactMap(\.source).map(\.addonId)), whole: whole)
    }

    /// The plugins asked again (2026-12-28, Try Again beside one that couldn't answer, or a page come back to)
    /// while a page shows `was`, of which `shown` are the lines on it (`shortlist`, by their places), or `all` of
    /// them (Show All): every line that's still given stays where it is, as its plugin has it now, and what's new
    /// comes after, whatever order the plugins give them in, so nothing moves under the mouse. A plugin that
    /// can't be asked now keeps what it gave, and so does a line that `keeps` (the film is downloading or
    /// downloaded by it, which it says). `order` is the owner's, for the whole answer.
    public static func again(
        _ answer: StreamsAnswer, was: Told, shown: [Int], all: Bool = false, order: [String],
        keeps: (MediaStream) -> Bool = { _ in false }
    ) -> (told: Told, shown: [Int]) {
        let whole = answer.keeping(was.whole ?? was.shown, order: order)
        // The ones not on the page after those that are: one of them may be shown now, in place of one gone.
        let before = was.shown.ways
        let here = all ? before : before.filter { shown.contains($0.id) } + before.filter { !shown.contains($0.id) }
        var left = whole.ordered(by: before.map(\.addonId)).ways
        var found: [Int: StreamsAnswer.Way] = [:]
        // By its address first, for all of them; then by what its plugin says of it, as an address may be new
        // each time it's asked for.
        for same in [MediaStream.isSame(as:), MediaStream.saysTheSame(as:)] {
            for way in here where found[way.id] == nil {
                guard let at = left.firstIndex(where: { $0.addonId == way.addonId && same($0.stream)(way.stream) })
                else { continue }
                found[way.id] = left.remove(at: at)
            }
        }
        let stays = here.compactMap { way in (keeps(way.stream) ? way : found[way.id]).map { (was: way.id, now: $0) } }
        let now = StreamsAnswer(stays.map(\.now) + left, problems: whole.problems, asked: whole.asked)
        let still = stays.indices.filter { shown.contains(stays[$0].was) }
        return (Told(shown: now, whole: whole), now.shortlist(after: still).map(\.id))
    }

    private var told: Told {
        Told(shown: StreamsAnswer(sources: parts.compactMap(\.source), problems: parts.compactMap(\.problem)), whole: nil)
    }
}

extension MediaStream {
    /// The same way to play, whatever its plugin says of it by now (its name may count who has it).
    func isSame(as other: MediaStream) -> Bool {
        guard quality == other.quality else { return false }
        if let infoHash { return infoHash == other.infoHash && fileIndex == other.fileIndex }
        if let url { return url == other.url }
        return self == other
    }

    /// A web address its plugin says the same of.
    func saysTheSame(as other: MediaStream) -> Bool {
        kind == "url" && other.kind == "url" && quality == other.quality && name == other.name && title == other.title
            && size == other.size
    }
}

extension StreamsAnswer {
    /// These ways to play, in this order: a plugin's in as many parts as others come between.
    init(_ ways: [Way], problems: [Problem], asked: [PluginAsked]?) {
        var sources: [Source] = []
        for way in ways {
            if let last = sources.last, last.addonId == way.addonId {
                sources[sources.count - 1] = Source(
                    addonId: last.addonId, addon: last.addon, streams: last.streams + [way.stream])
            } else {
                sources.append(Source(addonId: way.addonId, addon: way.addon, streams: [way.stream]))
            }
        }
        self.init(sources: sources, problems: problems, asked: asked)
    }

    /// The shortlist once more ways have come late: every way shown before (`shown`, by their places)
    /// stays, in its place; a late one is added after them where its quality has fewer than `most`
    /// shown, so nothing moves and nothing shown goes. With none shown yet, `shortlist` itself.
    public func shortlist(most: Int = StreamsAnswer.mostOfAQuality, after shown: [Int]) -> [Way] {
        guard !shown.isEmpty else { return shortlist(most: most) }
        let all = ways
        var kept = Set(shown)
        var count: [String: Int] = [:]
        for way in all where kept.contains(way.id) { count[way.stream.quality ?? "", default: 0] += 1 }
        // One that came early and wasn't shown has a quality with `most` shown already, so only late ones
        // are taken; theirs are the highest places, so they come after the rest.
        for way in all where !kept.contains(way.id) && count[way.stream.quality ?? "", default: 0] < most {
            count[way.stream.quality ?? "", default: 0] += 1
            kept.insert(way.id)
        }
        return all.filter { kept.contains($0.id) }
    }
}
