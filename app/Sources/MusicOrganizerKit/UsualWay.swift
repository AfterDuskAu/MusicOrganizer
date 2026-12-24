import Foundation

/// The quality and the plugin the owner last chose by hand, by a click on Play or Download beside a
/// way to play: how a title with no way of its own starts at once (the owner's yes, 2026-12-24, to "a
/// film you've never played starts straight away in your usual quality. It may join a torrent you
/// didn't pick yourself"). A click on a card that means "play" (Home's Continue Watching and New
/// Episodes, the player's Next Episode) plays it so, and a title's page has one Play that does.
///
/// **That click is the click to play that title**, a torrent's too (CLAUDE.md, the promises for
/// torrents): nothing is joined before it. Kept on this Mac, a profile's own (`ProfileSettings`); not
/// synced, and never learnt from or used in the Finder kept apart.
public enum UsualWay {
    public static let key = "usualWay"

    /// None until one has been chosen.
    public static func saved(in defaults: UserDefaults = .standard) -> NextEpisode.Played? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(NextEpisode.Played.self, from: $0) }
    }

    public static func save(_ usual: NextEpisode.Played?, in defaults: UserDefaults = .standard) {
        guard let usual, let data = try? JSONEncoder().encode(usual) else {
            return defaults.removeObject(forKey: key)
        }
        defaults.set(data, forKey: key)
    }

    /// What a click on this way makes the usual; nil, and the usual stays as it was, for one whose
    /// quality isn't known, or that the film player doesn't play.
    public static func chosen(_ way: StreamsAnswer.Way) -> NextEpisode.Played? {
        guard way.stream.quality != nil, FilmStart.playsInFilmPlayer(way.stream) else { return nil }
        return NextEpisode.Played(addonId: way.addonId, quality: way.stream.quality)
    }

    /// Who has a way to play, as its trackers say.
    public enum Who: Sendable {
        /// Being asked.
        case asking
        /// They said nobody has all of it.
        case nobody
        /// Somebody has; or no tracker answered, or it isn't a torrent.
        case somebody
    }

    public enum Choice: Sendable {
        case play(StreamsAnswer.Way)
        /// The first that fits is still being asked about.
        case waiting
        /// Nothing fits: the page opens, for the owner to choose.
        case none
    }

    /// The way to play a title in the usual quality: by the next episode's rule (`NextEpisode.way`: the
    /// same quality from the same plugin, else that quality from the next plugin in the list, never
    /// another quality), a way its trackers say nobody has passed over. While some plugins are still
    /// being asked (`allAnswered` false), only the usual plugin's own is taken: one higher in the list
    /// than another's may answer yet.
    public static func choose(
        in answer: StreamsAnswer, like usual: NextEpisode.Played, allAnswered: Bool = true,
        who: (MediaStream) -> Who
    ) -> Choice {
        var left = answer
        while let way = NextEpisode.way(in: left, like: usual) {
            guard allAnswered || way.addonId == usual.addonId else { return .waiting }
            switch who(way.stream) {
            case .somebody: return .play(way)
            case .asking: return .waiting
            case .nobody: left = left.without(way.stream)
            }
        }
        return allAnswered ? .none : .waiting
    }

    /// The torrents worth asking about: those of the usual quality.
    public static func alike(in answer: StreamsAnswer, _ usual: NextEpisode.Played) -> [MediaStream] {
        answer.ways.map(\.stream).filter { $0.kind == "torrent" && $0.quality == usual.quality }
    }

    /// What the page's Play says it plays: "Play · 1080p".
    public static func label(_ way: StreamsAnswer.Way) -> String { "Play · \(way.stream.qualityLabel)" }
}

extension StreamsAnswer {
    /// The same answer without one way to play, wherever it's listed.
    func without(_ stream: MediaStream) -> StreamsAnswer {
        StreamsAnswer(
            sources: sources.map { source in
                Source(addonId: source.addonId, addon: source.addon, streams: source.streams.filter { $0.key != stream.key })
            }, problems: problems)
    }
}
