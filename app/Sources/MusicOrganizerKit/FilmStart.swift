import Foundation

/// A film or episode that won't start (the owner, 2026-11-11, on a video app: an episode
/// "keeps loading as "finding film" for minutes on end without moving forward", and then "a
/// film couldn't be opened"). The Mac had the same shape: a torrent nobody was sharing sat on
/// "Finding the film…" while the engine waited two minutes for its details, with nothing to
/// say whether anyone had been found, and ended on "This film couldn't be opened." with
/// nothing to try but the ✕.
///
/// Now, while a film hasn't started, the player says how long it has been looking and whether
/// anyone sharing it has been found; once it's plain that it won't start, it's let go and the
/// owner is told so, with another way to play it (`another`) and a way back. Only before the
/// film has started: once it's playing, a part that hasn't come yet is waited for for as long
/// as the film is open.
///
/// The times: a torrent that's shared comes in seconds (Blender's Sintel's details in 2.6 s
/// over the DHT alone, measured on 2026-11-11); one nobody shares had none after four minutes.
public enum FilmStart {
    /// A torrent whose details haven't come, with nobody sharing it found: let go after this.
    public static let nobodyFor: TimeInterval = 45
    /// Its details still haven't come, though someone sharing it was found.
    public static let detailsFor: TimeInterval = 90
    /// Its details came, but nothing of the film has, and nobody sharing it is there.
    public static let nothingFor: TimeInterval = 90
    /// A web address that hasn't started the film.
    public static let addressFor: TimeInterval = 90

    public enum Verdict: Equatable, Sendable {
        /// Still worth waiting for.
        case waiting
        /// It won't start: what to tell the owner.
        case stuck(String)
    }

    public static let nobody = "Nobody is sharing this one right now, so it can't start."
    public static let noDetails = "This one didn't start: those sharing it didn't send it."
    public static let noAnswer = "This one didn't start: its address didn't answer."
    /// Its file couldn't be opened, read or written, tried again and again (2026-12-21).
    public static let unreadable = "This one couldn't be read or written on this Mac, so it can't start."
    /// The film player's own trouble, which no other way would get past either.
    public static let playerCouldntStart = "The film player couldn't start."
    public static let playerCouldntDraw = "The film player couldn't draw on this Mac."
    /// Nobody found, and none of its trackers answered either (2026-12-21): that's more likely
    /// this Mac's internet than nobody sharing it, and another way wouldn't start either.
    public static let noInternet = "None of the servers that list who's sharing it answered, so it can't "
        + "start. Check this Mac's internet connection, then try again."

    /// Nobody answered: who's listed, if anyone is, so it squares with the page's figures (the
    /// owner, 2026-11-12, on a video app: Count said 12/7, and Play found nobody). `Sharers`.
    public static func nobody(_ status: TorrentStatus) -> String {
        let seeds = status.swarmSeeds ?? 0
        let everyone = status.swarmPeers ?? 0
        guard let listed = Sharers.listed(seeds: seeds, others: everyone - seeds) else {
            return status.trackersAnswered == 0 && status.peers == 0 ? noInternet : nobody
        }
        let are = everyone == 1 ? "is" : "are"
        return "\(listed) \(are) listed for this one, but none of them answered, so it can't start."
    }

    /// A torrent's film that hasn't started, `waited` seconds after it was opened. `status` is
    /// nil until the engine has first said how the torrent is doing.
    public static func verdict(torrent status: TorrentStatus?, waited: TimeInterval) -> Verdict {
        guard let status else { return waited >= detailsFor ? .stuck(noDetails) : .waiting }
        // The engine refused it, its film not being one (2026-11-18: a program with a film's
        // name): let go at once, with the engine's words.
        if let refused = status.refused { return .stuck(refused) }
        switch status.state {
        case "finding":
            // Only those that really answered count (`Sharers`): some answer for any torrent.
            if status.heard == 0, waited >= nobodyFor { return .stuck(nobody(status)) }
            return waited >= detailsFor ? .stuck(status.heard == 0 ? nobody(status) : noDetails) : .waiting
        case "checking", "complete", "full":
            // Looking through what's here of a film played before: it says how far, and opens
            // when it's done. All here: it opens. The disk full: it says so, and carries on by
            // itself once there's room.
            return .waiting
        case "failed":
            return .stuck(unreadable)
        default:
            // Nothing coming now, and nobody to send it or nothing of it come at all.
            let stalled = status.bytesPerSecond == 0 && (status.heard == 0 || status.progress == 0)
            guard stalled, waited >= nothingFor else { return .waiting }
            // (One played before has its details already, so this is where it comes with the
            // internet out: said as such, `nobody(_:)`.)
            return .stuck(status.heard == 0 ? nobody(status) : noDetails)
        }
    }

    /// A web address's film that hasn't started, `waited` seconds after it was opened.
    public static func verdict(address waited: TimeInterval) -> Verdict {
        waited >= addressFor ? .stuck(noAnswer) : .waiting
    }

    /// The player's line under its spinner while a torrent's film hasn't started: "Finding the
    /// film… 0:32 · nobody sharing it found yet", "Finding the film… 0:32 · 12/7 listed, none
    /// answered yet", "Finding the film… 0:05 · 3 sharing it answered"; once its details are
    /// here, the torrent's own line ("2 seeds · 4 peers · …").
    public static func line(_ status: TorrentStatus?, waited: TimeInterval) -> String {
        let clock = Self.clock(waited)
        guard let status else { return "Finding the film… \(clock)" }
        guard status.state == "finding" else { return status.line }
        let found: String
        if status.heard > 0 {
            found = "\(status.heard) sharing it answered"
        } else if (status.swarmPeers ?? 0) > 0, let swarm = status.swarm {
            found = "\(swarm) listed, none answered yet"
        } else {
            found = "nobody sharing it found yet"
        }
        return "Finding the film… \(clock) · \(found)"
    }

    /// "0:32", "1:05".
    public static func clock(_ seconds: TimeInterval) -> String {
        let whole = max(Int(seconds), 0)
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }

    /// Another way to play a film or episode after one that didn't start: by the owner's rule
    /// for the next episode first (the same quality from the same plugin, then that quality from
    /// the next plugin in their list: `NextEpisode.way`), then any other way, in the order its
    /// page lists them. Ways already tried (`tried`, by `MediaStream.key`) are passed over, and
    /// only what the film player plays is taken (a web address or a torrent).
    /// Ways `passOver` says yes to (a torrent its trackers have just said nobody has all of)
    /// come only after every other: by the same rule among themselves, when nothing else is left.
    public static func another(
        in answer: StreamsAnswer, tried: Set<String>, like played: NextEpisode.Played?,
        passOver: (MediaStream) -> Bool = { _ in false }
    ) -> StreamsAnswer.Way? {
        let open = ways(in: answer, tried: tried)
        func pick(_ among: [StreamsAnswer.Way]) -> StreamsAnswer.Way? {
            if let played {
                let alike = among.filter { $0.stream.quality == played.quality }
                if let found = alike.first(where: { $0.addonId == played.addonId }) ?? alike.first { return found }
            }
            return among.first
        }
        return pick(open.filter { !passOver($0.stream) }) ?? pick(open)
    }

    /// The ways still to try: what the film player plays, and not tried yet.
    public static func ways(in answer: StreamsAnswer, tried: Set<String>) -> [StreamsAnswer.Way] {
        answer.ways.filter { playsInFilmPlayer($0.stream) && !tried.contains($0.stream.key) }
    }

    /// Settings → Player's switch for the next way starting by itself (the owner's yes, 2026-12-23,
    /// as on Android since 2026-12-21: "if it happens that the one selected couldnt be played on
    /// the selected torrent, move to the next best option without asking"). On as standard.
    public static let byItselfKey = "triesAnotherWayByItself"

    /// Ways that start by themselves in a row, after one that couldn't play, before the owner is
    /// asked: a torrent nobody answers for takes 45 s to give up on, so five is a few minutes.
    public static let byThemselves = 5

    /// Whether the next way (`another`) starts by itself after one that couldn't play, `already`
    /// having done so in a row. Not when what's wrong is this Mac's own, its internet or its files,
    /// where no other way would play either: that's said, and Try Another Way is the owner's to
    /// press. Nor when the film was `paused` while it was being found (2026-12-29): the next way started
    /// by itself, aloud, with nobody there perhaps. (Nor in the Finder kept apart, nor once the player
    /// or the app was left: the app's.)
    public static func startsAnother(
        _ words: String, already: Int, online: Bool = true, paused: Bool = false
    ) -> Bool {
        online && !paused && already < byThemselves
            && ![unreadable, noInternet, playerCouldntStart, playerCouldntDraw].contains(words)
    }

    /// How many can start by themselves at most, counting the one starting now: those started so
    /// far (`row`, this one too) and the ways left after it, five at most.
    public static func most(row: Int, left: Int) -> Int {
        min(byThemselves, row + max(left, 0))
    }

    /// Under the spinner while a way that started by itself is starting: "That one couldn't play.
    /// Trying 720p · <plugin> (2 of 4)…". No count when it can only be one; "another way" for one
    /// that says nothing of itself ("Unknown" isn't something to be trying).
    public static func trying(_ way: StreamsAnswer.Way, row: Int, of most: Int) -> String {
        var said = describe(way)
        if said.hasPrefix("Unknown") { said = String(said.dropFirst("Unknown".count)) }
        if said.hasPrefix(" · ") { said = String(said.dropFirst(3)) }
        let count = most > 1 ? " (\(row) of \(most))" : ""
        return "That one couldn't play. Trying \(said.isEmpty ? "another way" : said)\(count)…"
    }

    /// Said when there's no other way to offer. `unsure`: a plugin couldn't be asked, and may have one
    /// (2026-12-28: with the internet gone, none was "found").
    public static func noOther(unsure: Bool) -> String {
        unsure
            ? "No other way to play it was found just now: some of your plugins couldn't be asked."
            : "No other way to play it was found."
    }

    /// Whether the way that didn't start is offered once more, by Try Again: what's wrong is this Mac's
    /// internet, and the words say to try again (2026-12-28: only other ways could be tried, and with
    /// none there was nothing to press but Back). Or it was playing until the connection went (`lost`,
    /// 2026-12-29): with the internet back, the way that played is the one that plays.
    public static func triesTheSameAgain(_ words: String) -> Bool { [noInternet, lost].contains(words) }

    /// A film that was playing, and couldn't be opened again where it stopped for three minutes.
    public static let lost = "The connection to this film was lost, and it couldn't be opened again."

    /// A file that stopped part way because it isn't there any more, by its path (2026-12-29: the last
    /// picture stayed, with nothing said).
    public static func fileGone(_ path: String) -> String {
        KeptShelf.onDiskAway(URL(fileURLWithPath: path))
            ? "The disk this film is on isn't connected any more. Connect it, then play it again."
            : "This film's file isn't where it was any more."
    }

    /// The way to play as the button that offers it says it: its quality and its plugin's
    /// name, "720p · <plugin>".
    public static func describe(_ way: StreamsAnswer.Way) -> String {
        [way.stream.qualityLabel, way.addon.split(separator: "\n").first.map(String.init)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// A way the film player opens: a web address, or a torrent by its id (a video by its id
    /// plays in the app's own player instead, and a `url_special` needs a player of its own).
    static func playsInFilmPlayer(_ stream: MediaStream) -> Bool {
        (stream.kind == "url" && stream.url.flatMap(URL.init(string:)) != nil)
            || (stream.kind == "torrent" && stream.infoHash != nil)
    }
}

/// The ways tried in one go at a film or an episode (`MediaStream.key`): another way to play it
/// (`FilmStart.another`) is never one of these. **One go:** a way played by the owner's click begins
/// a new one, and only another way in place of one that couldn't play, started by itself or by Try
/// Another Way, goes on with it (2026-12-24, seen on a video app: kept after the player was shut,
/// they left the next Play of that film with "No other way to play it was found." while the way
/// that had just played it was there).
public struct TriedWays: Equatable, Sendable {
    /// The film or episode, by its id.
    public private(set) var what = ""
    public private(set) var keys: Set<String> = []

    public init() {}

    /// A way (`key`) to play `what` is being played, `instead` of one that couldn't.
    public mutating func play(_ key: String, of what: String, instead: Bool) {
        if !instead || self.what != what { (self.what, keys) = (what, []) }
        keys.insert(key)
    }

    /// The player was shut.
    public mutating func forget() { self = TriedWays() }
}

extension MediaStream {
    /// What a way to play is told apart by when another is looked for (`FilmStart.another`): a
    /// torrent's id and the file in it, or its address.
    public var key: String {
        if kind == "torrent", let infoHash { return "torrent:\(infoHash.lowercased()):\(fileIndex.map(String.init) ?? "")" }
        return url ?? videoId ?? ""
    }
}
