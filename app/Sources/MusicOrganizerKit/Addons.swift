import Foundation

/// An add-on: a web service that lists movies or channels (the engine's Addon). The
/// engine asks it; the app only shows what came back.
public struct Addon: Decodable, Identifiable, Hashable, Sendable {
    public struct Extra: Decodable, Hashable, Sendable {
        public let name: String
        public let required: Bool
        public let options: [String]
    }

    public struct Catalog: Decodable, Hashable, Sendable {
        public let type: String
        public let id: String
        public let name: String?
        public let extra: [Extra]

        public func takes(_ name: String) -> Bool { extra.contains { $0.name == name } }
        /// A list that can be opened as it is: it needs nothing but, at most, a genre.
        /// (An add-on's lists of "the episodes after these ones" need ids, and aren't.)
        public var canBeBrowsed: Bool {
            extra.allSatisfy { !$0.required || $0.name == "genre" }
                && !extra.contains { $0.name.hasSuffix("VideosIds") }
        }
        public var genres: [String] { extra.first { $0.name == "genre" }?.options ?? [] }
        /// A list that has to be asked with one of its genres (a list by year, whose
        /// "genres" are the years): there's no "every" to show.
        public var needsGenre: Bool { extra.contains { $0.name == "genre" && $0.required } }

        /// The genre a list is asked with: the one chosen if the list has it; or else
        /// none, unless the list needs one, when it's the first (the latest year).
        public func genre(chosen: String) -> String? {
            if genres.contains(chosen) { return chosen }
            return needsGenre || id == "year" ? genres.first : nil
        }

        /// Whether "every genre" is on offer: not for a list that needs one, nor a list
        /// by year (the owner: "remove every genre, and start it at the latest year").
        public var offersEveryGenre: Bool { !(needsGenre || id == "year") }
    }

    public let id: String
    public let name: String
    public let address: String
    public let types: [String]
    public let catalogs: [Catalog]
    public let version: String?
    public let description: String?
    /// For adults only, by its own word or the owner's mark. Its lists are shown in one
    /// Finder of their own and nowhere else; a child's profile is never given one.
    public let adult: Bool?
    public var isAdult: Bool { adult == true }

    /// The add-on's name as Settings shows it. The channels add-on calls itself by the
    /// service's name, which the app doesn't show (the owner's rule).
    public var shownName: String {
        name.localizedCaseInsensitiveContains("youtube") ? "Video Channels" : name
    }

    /// What it has, in words: "Movies, Series".
    public var offers: String {
        let words = ["movie": "Movies", "series": "Series", "channel": "Channels", "tv": "TV"]
        return types.map { words[$0] ?? $0.capitalized }.joined(separator: ", ")
    }

    /// The list with the add-on at `index` moved one place up (-1) or down (1), as the
    /// ids to ask the engine for; nil when it's already at that end.
    public static func order(_ addons: [Addon], moving index: Int, by step: Int) -> [String]? {
        let target = index + step
        guard addons.indices.contains(index), addons.indices.contains(target), step != 0
        else { return nil }
        var ids = addons.map(\.id)
        ids.swapAt(index, target)
        return ids
    }
}

public struct AddonsAnswer: Decodable, Sendable {
    public let addons: [Addon]
    /// What the app's own plugins that couldn't be read yet have lists of ("anime"): they aren't among
    /// these (2026-12-28). Nil from an engine before then.
    public let unread: [String]?
    /// How many of them answered, when each was read again (`PluginsAgain`).
    public let answered: Int?
}

/// A film or a channel as a list shows it (the engine's Item).
public struct MediaItem: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let type: String
    public let name: String
    public let poster: String?
    public let posterShape: String
    public let year: String?
    public let rating: Double?
    public let genres: [String]
    /// Found in a list of anime (Anime Finder). The engine doesn't say this: what's in
    /// such a list is a series or a movie like any other, so the app marks it when it's
    /// opened there, and a favourite or what's been watched carries the mark with it.
    public private(set) var anime: Bool?

    /// A title made here rather than read from a plugin's answer (an import).
    public init(
        id: String, type: String, name: String, poster: String?, posterShape: String, year: String?,
        rating: Double?, genres: [String]
    ) {
        (self.id, self.type, self.name, self.poster, self.posterShape) = (id, type, name, poster, posterShape)
        (self.year, self.rating, self.genres, self.anime) = (year, rating, genres, nil)
    }

    /// The same film or series, marked as found in a list of anime.
    public var asAnime: MediaItem {
        var marked = self
        marked.anime = true
        return marked
    }

    /// What it's kept as (the engine's Kept kind), which decides its folder in the
    /// Movies folder: "anime" from a list of anime, or else "series" or "movie".
    public var keptKind: String {
        anime == true ? "anime" : type == "series" ? "series" : "movie"
    }
}

/// What every plugin found for some words (the engine's `addon.search`, 2026-10-13):
/// each title once, and the plugins that couldn't be asked.
public struct MediaSearchAnswer: Decodable, Sendable, SaysWhoAnswered {
    public let items: [MediaItem]
    public let problems: [StreamsAnswer.Problem]
    public let asked: [PluginAsked]?
}

public struct CatalogAnswer: Decodable, Sendable {
    public let items: [MediaItem]
    public let more: Bool
    /// Where the page after this one begins. (With two genres asked for, the engine
    /// reads past films it leaves out, so it isn't how many items came back.)
    public let nextSkip: Int?
    /// With two genres (2026-11-11): which genre's list is being read, to be given back with
    /// `nextSkip` for the page after this one. Nil for a list by one genre (and from an
    /// engine before this).
    public let reading: GenreReading?
}

/// A list by two genres is read through one genre's own list, keeping what has the other
/// too (`addon.catalog`'s `reading`, 2026-11-11): this is which genre's list (nil while none
/// has had anything with both, and each genre's list is still read side by side), and how
/// many titles its plugin gives a page (Cinemeta: 50), so the pages after it can be asked
/// for all at once.
public struct GenreReading: Decodable, Sendable, Equatable {
    public let genre: String?
    public let step: Int

    public init(genre: String?, step: Int) {
        (self.genre, self.step) = (genre, step)
    }

    /// As it's sent back to the engine.
    public var asked: [String: Any] {
        var asked: [String: Any] = ["step": step]
        if let genre { asked["genre"] = genre }
        return asked
    }
}

/// A film's or a channel's details (the engine's Details).
public struct MediaDetails: Decodable, Sendable {
    public struct Video: Codable, Identifiable, Hashable, Sendable {
        public let id: String
        public let title: String
        public let thumbnail: String?
        public let released: String?
        /// The id it's played by. Nil for something that isn't a video of a channel's.
        public let videoId: String?
        /// A series' episode: which season (0 for specials) and which episode of it.
        public let season: Int?
        public let episode: Int?
        /// What happens in the episode, when the add-on says.
        public let overview: String?

        /// The day it came out, as the add-on's timestamp starts ("2023-10-25").
        public var day: String { String((released ?? "").prefix(10)) }

        /// "S1 E2", for an episode.
        public var number: String? {
            guard let season, let episode else { return nil }
            return "S\(season) E\(episode)"
        }

        /// What an episode is called when it's played or kept: "East of Eden S01E02".
        public func name(in series: String) -> String {
            guard let season, let episode else { return series }
            return String(format: "%@ S%02dE%02d", series, season, episode)
        }
    }

    /// A series' seasons, in order, with the specials (season 0) last.
    public var seasons: [Int] {
        let found = Set(videos.compactMap(\.season))
        return found.filter { $0 > 0 }.sorted() + (found.contains(0) ? [0] : [])
    }

    /// One season's episodes, in order.
    public func episodes(in season: Int) -> [Video] {
        videos.filter { $0.season == season }.sorted { ($0.episode ?? 0) < ($1.episode ?? 0) }
    }

    /// The episodes of a season that Mark Season 2 as Watched marks: those that are out. None for
    /// the specials, nor when there's only one, which Mark as Watched does.
    public func markable(season: Int, by now: String = Video.now()) -> [Video] {
        guard season > 0 else { return [] }
        let out = episodes(in: season).filter { $0.isOut(by: now) }
        return out.count > 1 ? out : []
    }

    /// What an episode's menu offers for its whole season: marking it watched, or, once every episode
    /// of it that's out has been, marking it not watched, as a card's menu does (2026-12-25: it went
    /// on offering Mark Season 2 as Watched, which did nothing).
    public struct SeasonMarking: Equatable, Sendable {
        public let ids: [String]
        /// What they'd be marked.
        public let watched: Bool
        public let words: String
    }

    public func marking(season: Int, finished: Finished, by now: String = Video.now()) -> SeasonMarking? {
        let out = markable(season: season, by: now)
        guard !out.isEmpty else { return nil }
        let name = Self.seasonName(season)
        guard out.allSatisfy({ finished.contains($0.id) }) else {
            return SeasonMarking(ids: out.map(\.id), watched: true, words: "Mark \(name) as Watched")
        }
        // Every one that has been, one marked before its day too: nothing of the season stays watched.
        let seen = episodes(in: season).map(\.id).filter(finished.contains)
        return SeasonMarking(ids: seen, watched: false, words: "Mark \(name) as Not Watched")
    }

    public static func seasonName(_ season: Int) -> String {
        season == 0 ? "Specials" : "Season \(season)"
    }

    public let id: String
    public let type: String
    public let name: String
    public let poster: String?
    public let year: String?
    public let rating: Double?
    public let genres: [String]
    public let description: String?
    public let background: String?
    public let logo: String?
    public let runtimeMin: Int?
    public let cast: [String]
    public let directors: [String]
    public let trailerVideoId: String?
    public let videos: [Video]
    /// A series with no episode listed: whether a plugin that may have them couldn't be asked.
    public var episodesUnasked: Bool?
}

/// One way to play a film (the engine's Stream).
public struct MediaStream: Codable, Hashable, Sendable {
    public let kind: String
    public let name: String?
    public let title: String?
    public let quality: String?
    /// How big its file is, in bytes, when the add-on says (2026-10-11).
    public let size: Int?
    public let url: String?
    public let videoId: String?
    public let infoHash: String?
    public let fileIndex: Int?
    public let trackers: [String]

    /// Its size as the Finder would write it ("901 MB"), or nil when nothing says.
    public var sizeLabel: String? {
        guard let size, size > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    /// Whether the app can play it: a plain web address, a video by its id, or a torrent.
    public var canPlay: Bool { ["url", "youtube", "torrent"].contains(kind) }

    /// Whether it can be downloaded to keep: a torrent, or (2026-10-17, the owner: "add a
    /// way to download from the porn finder. it only offers play") a plain web address.
    public var canDownload: Bool {
        (kind == "torrent" && infoHash != nil) || (kind == "url" && url != nil)
    }

    /// What its download goes by (`PendingKeeps.Keep.id`): the address, or the torrent's id.
    public var keepId: String? { kind == "url" ? url : infoHash?.lowercased() }

    /// The picture's size as a label: "Cam" for one filmed off a screen.
    public var qualityLabel: String {
        switch quality {
        case "cam": "Cam"
        case "4k": "4K"
        case let size?: size
        case nil: "Unknown"
        }
    }

    /// How it would be played, in plain words.
    public var kindLabel: String {
        switch kind {
        case "torrent": "Torrent"
        case "youtube": "Video"
        default: "Direct"
        }
    }
}

public struct StreamsAnswer: Decodable, Sendable, SaysWhoAnswered {
    public struct Source: Decodable, Identifiable, Sendable {
        public let addonId: String
        public let addon: String
        public let streams: [MediaStream]
        public var id: String { addonId }
    }

    public struct Problem: Decodable, Hashable, Sendable {
        public let addon: String
        public let message: String
    }

    public let sources: [Source]
    public let problems: [Problem]
    public let asked: [PluginAsked]?

    public init(sources: [Source], problems: [Problem], asked: [PluginAsked]? = nil) {
        self.sources = sources
        self.problems = problems
        self.asked = asked
    }

    /// No way to play it, and some of the plugins couldn't be asked: it isn't that nobody has it
    /// (2026-12-23), so the page says so, with Try Again.
    public var couldNotAll: Bool { !sources.contains { !$0.streams.isEmpty } && someUnasked }

    /// Some plugin couldn't be asked just now, so asking again may bring more. (One that answered that it
    /// has none isn't among the problems.)
    public var someUnasked: Bool { !problems.isEmpty }

    /// The answer to asking again, with what a plugin gave `before` kept while it can't be asked now
    /// (2026-12-28: its ways mustn't go at Try Again), in the owner's `order` of plugins (their ids).
    public func keeping(_ before: StreamsAnswer, order: [String]) -> StreamsAnswer {
        let (failed, here) = (Set(problems.map(\.addon)), Set(sources.map(\.addonId)))
        let kept = before.sources.filter { failed.contains($0.addon) && !here.contains($0.addonId) }
        return StreamsAnswer(sources: sources + kept, problems: problems, asked: asked).ordered(by: order)
    }

    /// The same, its plugins in this order; any it doesn't name after them, as they were.
    func ordered(by order: [String]) -> StreamsAnswer {
        let places = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { was, _ in was })
        let sorted = sources.enumerated().sorted {
            (places[$0.element.addonId] ?? Int.max, $0.offset) < (places[$1.element.addonId] ?? Int.max, $1.offset)
        }
        return StreamsAnswer(sources: sorted.map(\.element), problems: problems, asked: asked)
    }

    /// One way to play, with the add-on it's from: a line of the film's page.
    public struct Way: Identifiable, Sendable {
        /// Its place among all the ways to play, in the order the engine gave them.
        public let id: Int
        public let addonId: String
        public let addon: String
        public let stream: MediaStream
    }

    /// How many ways to play of one quality a film's page shows before Show All.
    public static let mostOfAQuality = 3

    /// Every way to play: add-on by add-on in the owner's order (Settings → Add-ons),
    /// each add-on's in the order it gave them.
    public var ways: [Way] {
        var found: [Way] = []
        for source in sources {
            for stream in source.streams {
                found.append(Way(id: found.count, addonId: source.addonId, addon: source.addon, stream: stream))
            }
        }
        return found
    }

    /// The ways to play a film's page shows first (the owner, 2026-10-11): **at most
    /// three of each quality**, so that twenty-five add-ons with the same film in 1080p
    /// don't make twenty-five lines. Which three goes by the owner's order of add-ons:
    /// the first one each add-on gives, from the add-on highest in the list down; and
    /// only if that leaves fewer than three, their second ones, and so on. The lines
    /// stay in the order they'd have had with nothing left out.
    public func shortlist(most: Int = StreamsAnswer.mostOfAQuality) -> [Way] {
        var kept = Set<Int>()
        let all = ways
        for quality in Set(all.map { $0.stream.quality ?? "" }) {
            let these = all.filter { ($0.stream.quality ?? "") == quality }
            // Each add-on's ways of this quality, the add-ons in the owner's order.
            var perAddon: [[Way]] = []
            var place: [String: Int] = [:]
            for way in these {
                if let at = place[way.addonId] {
                    perAddon[at].append(way)
                } else {
                    place[way.addonId] = perAddon.count
                    perAddon.append([way])
                }
            }
            var taken = 0
            var round = 0
            while taken < most, perAddon.contains(where: { $0.count > round }) {
                for theirs in perAddon where theirs.count > round && taken < most {
                    kept.insert(theirs[round].id)
                    taken += 1
                }
                round += 1
            }
        }
        return all.filter { kept.contains($0.id) }
    }
}

/// What the Explore page under Video Finder offers (the owner's drawing, 2026-10-07):
/// Channels, Gaming, News, Sports, Learning and Podcasts. Each is one of the channel
/// add-on's genres, under the owner's name for it; one the add-on has no genre for is
/// filled by a search for channels of that kind instead.
public enum VideoExplore {
    public struct Section: Identifiable, Hashable, Sendable {
        public let name: String
        /// The add-on's genre; nil for every channel, and for a section that's searched.
        public let genre: String?
        /// The words channels are searched by, for a section the add-on has no list for.
        public let search: String?
        public var id: String { name }

        public init(name: String, genre: String? = nil, search: String? = nil) {
            self.name = name
            self.genre = genre
            self.search = search
        }
    }

    /// The owner's names, the genre each is under in a channel add-on, and the words
    /// channels are searched by for it.
    static let wanted: [(name: String, genres: [String], search: String)] = [
        ("Gaming", ["Gaming"], "gaming"),
        ("News", ["News", "News & Politics"], "news"),
        ("Sports", ["Sports"], "sports"),
        ("Learning", ["Learning", "Education", "Science & Education"], "educational"),
        ("Podcasts", ["Podcasts"], "podcast"),
    ]

    /// The sections, in the owner's order: Channels, then the five by name, then the
    /// rest of the catalog's genres under their own names. The five are always searched
    /// afresh (the owner, 2026-10-07: "make sure that all the channels are up to date"):
    /// the channels add-on's own lists are as they stood in 2023. Its genre for one of
    /// the five is so not shown a second time under its own name.
    public static func sections(for genres: [String]) -> [Section] {
        var found = [Section(name: "Channels")]
        var used = Set<String>()
        for (name, names, search) in wanted {
            found.append(Section(name: name, search: search))
            used.formUnion(names)
        }
        found += genres.filter { !used.contains($0) }.map { Section(name: $0, genre: $0) }
        return found
    }
}

/// How a film playing from a torrent is getting on (the engine's `torrent.status`).
/// How a film being downloaded from a plugin's web address is going (`stream.status`,
/// 2026-10-17). Shown exactly as a torrent's keep is (`asKeep`): the same bar and line.
public struct FetchStatus: Decodable, Equatable, Sendable {
    public let id: String
    /// "finding", "fetching" or "complete" (the engine's Fetch state).
    public let state: String
    public let bytes: Int
    public let size: Int?
    public let bytesPerSecond: Int
    public let progress: Double
    public let keeping: Bool
    public let keptPath: String?
    public let keepError: String?
    public let keepNote: String?
    public let converting: Double?
    /// All of it is here, and it couldn't be put in its folder; and its address can't be reached just
    /// now (2026-12-29; an older engine says neither).
    public let keepWaits: Bool?
    public let unreached: Bool?

    public var asKeep: TorrentStatus {
        TorrentStatus(
            state: state, peers: 0, bytesPerSecond: bytesPerSecond, progress: progress,
            keeping: keeping, keptPath: keptPath, keepError: keepError, keepNote: keepNote,
            converting: converting, keepWaits: keepWaits, unreached: unreached)
    }
}

/// `stream.stop` and `torrent.stop_keeping`: `finishing` when all of it had come, and it was being put in
/// its folder already. That's finished (2026-12-28; an older engine doesn't say).
public struct KeepStopped: Decodable, Equatable, Sendable {
    public let finishing: Bool?

    public static let said =
        "It had all arrived, and was already being put in its folder, so it's kept. If you don't want it, "
        + "move it to the Trash from its page."
}

public struct TorrentStatus: Decodable, Equatable, Sendable {
    public let state: String
    /// Everyone the engine is connected to for this film, counted by the engine itself.
    public let peers: Int
    /// How many of them have the whole film (2026-10-11; an older engine doesn't say).
    public let seeds: Int?
    /// Who has the torrent, as libtorrent knows it: a tracker's own figures where one has
    /// answered, else those met so far. Seeds, and everyone (the seeds among them). While
    /// the film plays, its page shows the larger of these seeds and its trackers' own
    /// (`Sharers.seeds`).
    public let swarmSeeds: Int?
    public let swarmPeers: Int?
    /// Of those connected, the ones that have the film or some of it: who really answered
    /// (2026-11-12, `Sharers`; an older engine doesn't say). Some answer for any torrent at
    /// all, with nothing of it to send.
    public let answered: Int?
    public let bytesPerSecond: Int
    public let progress: Double
    /// The film is being kept and hasn't all arrived yet.
    public let keeping: Bool?
    /// Where a kept film was saved.
    public let keptPath: String?
    /// Why a film couldn't be kept.
    public let keepError: String?
    /// All of it has arrived, and it couldn't be put in its folder (a disk that's full or isn't
    /// connected): what arrived stays, and it's tried again (2026-12-29; an older engine doesn't say).
    public let keepWaits: Bool?
    /// A film from a web address that can't be reached just now, the internet away most likely: it's
    /// waited for (2026-12-29).
    public let unreached: Bool?
    /// Something to know about how it was kept ("It was kept as it arrived: …").
    public let keepNote: String?
    /// While a kept film is being made into one phones and tablets play: how far, 0 to 1.
    public let converting: Double?
    /// Why the engine refused the torrent, its film not being one (2026-11-18: "That isn't a
    /// film: it's a program (.exe), so it wasn't downloaded."); state `refused`. Nil otherwise,
    /// and from an older engine.
    public let refused: String?
    /// How many of its trackers have ever answered (2026-12-21; an older engine doesn't say).
    public let trackersAnswered: Int?

    /// Whether a download that has ended stays remembered, to be asked for again (`PendingKeeps`), with
    /// what arrived of it kept: it couldn't be put in its folder yet (2026-12-29: it was forgotten, and
    /// the gigabytes that had arrived were deleted a day later), or it's from a web address, given up on
    /// with the internet away.
    public func staysPending(isAddress: Bool, online: Bool) -> Bool {
        keepError != nil && (keepWaits == true || (isAddress && !online))
    }

    /// Settings → Downloads: a kept film is converted for phones and tablets (on as standard).
    public static let convertKey = "convertKeptFilms"

    public init(
        state: String, peers: Int, bytesPerSecond: Int, progress: Double, keeping: Bool? = nil,
        keptPath: String? = nil, keepError: String? = nil, keepNote: String? = nil,
        converting: Double? = nil, seeds: Int? = nil, swarmSeeds: Int? = nil,
        swarmPeers: Int? = nil, answered: Int? = nil, refused: String? = nil,
        trackersAnswered: Int? = nil, keepWaits: Bool? = nil, unreached: Bool? = nil
    ) {
        self.keepWaits = keepWaits
        self.unreached = unreached
        self.refused = refused
        self.trackersAnswered = trackersAnswered
        self.answered = answered
        self.seeds = seeds
        self.swarmSeeds = swarmSeeds
        self.swarmPeers = swarmPeers
        self.keepNote = keepNote
        self.converting = converting
        self.state = state
        self.peers = peers
        self.bytesPerSecond = bytesPerSecond
        self.progress = progress
        self.keeping = keeping
        self.keptPath = keptPath
        self.keepError = keepError
    }

    /// One line about a film being downloaded, or nil when it isn't: "Downloading: 34%
    /// here · 5.2 MB/s", "Downloaded to your Movies folder", or why it couldn't be. (The
    /// app's word for it was "Keep" until 2026-10-12, when the owner chose "Download";
    /// the code and the engine still say keep.)
    public var keepLine: String? {
        if let keepError {
            return keepWaits == true
                ? "It's all here, but couldn't be put in its folder: \(keepError)" : "Couldn't download it: \(keepError)"
        }
        if let keptPath {
            let path = keptPath as NSString
            let kept = "Downloaded to \(Self.place(of: keptPath)) as “\(path.lastPathComponent)”"
            return keepNote.map { "\(kept). \($0)" } ?? kept
        }
        guard keeping == true else { return nil }
        if let converting {
            return "Converting it for phones and tablets: \(Int(converting * 100))%. "
                + "It carries on while the app is open, and picks up again when it's reopened."
        }
        if unreached == true {
            return "Downloading: \(Int(progress * 100))% here. It can't be reached just now, and carries on by itself once it can."
        }
        if state == "finding" { return "Downloading: finding the film…" }
        if state == "checking" { return "Downloading: checking what's here…" }
        if let stopped { return "Downloading: \(Int(progress * 100))% here. \(stopped)" }
        let megabytes = String(format: "%.1f", Double(bytesPerSecond) / 1_000_000)
        return "Downloading: \(Int(progress * 100))% here · \(megabytes) MB/s. It carries on while the app is open, and picks up again when it's reopened."
    }

    /// Where a kept file went, in words: one from the Finder for adults is in the Movies
    /// folder's own 18+ folder; a video from the URL page may be in the videos folder
    /// (2026-10-17), or in Series or Anime.
    static func place(of keptPath: String) -> String {
        let folders = (keptPath as NSString).deletingLastPathComponent.split(separator: "/").map(String.init)
        switch folders.last {
        case VideoFiles.adultFolderName: return "the 18+ folder in your Movies folder"
        case "Videos": return "your Videos folder"
        case "Series", "Anime": return "the \(folders.last ?? "") folder in your Movies folder"
        default: return "your Movies folder"
        }
    }

    /// Still on its way: worth asking about again.
    public var isKeeping: Bool { keeping == true && keptPath == nil && keepError == nil }

    /// Why it stands still, when it has stopped over its files (2026-12-21, as the iPad and
    /// Android apps say it): the disk is full, or the film's file couldn't be read or written.
    /// Until then the owner was told nobody was sharing it. It carries on by itself.
    public var stopped: String? {
        switch state {
        case "full": "This Mac's disk is full: it carries on once there's room."
        case "failed": "This Mac couldn't read or write its file: it's being tried again."
        default: nil
        }
    }

    /// How far along a keep is, 0 to 1, for a bar: the converting if that's begun (the
    /// last stretch), else how much has arrived. Nil while the film is still being found,
    /// or what's already here is being checked (then the engine's figure is how far the
    /// checking has got, not how much is here: 2026-10-17).
    public var keepProgress: Double? {
        if let converting { return min(max(converting, 0), 1) }
        return state == "finding" || state == "checking" ? nil : min(max(progress, 0), 1)
    }

    /// Who the film is coming from, as the engine counts them: "2 seeds · 4 peers" (seeds
    /// have the whole film; peers are the others still fetching it). "6 sources" from an
    /// engine that doesn't tell the two apart.
    public var sources: String {
        guard let seeds else { return peers == 1 ? "1 source" : "\(peers) sources" }
        let others = max(peers - seeds, 0)
        return (seeds == 1 ? "1 seed" : "\(seeds) seeds") + " · "
            + (others == 1 ? "1 peer" : "\(others) peers")
    }

    /// Seeders and leechers as the film's page writes them, "25/5": those with the whole
    /// film, then the others. The same measure a count gives (`swarmSeeds`), or, from an
    /// engine that doesn't say that, those it's connected to. Nil from one that doesn't
    /// tell seeds apart at all.
    public var swarm: String? {
        if let swarmSeeds, let swarmPeers { return "\(swarmSeeds)/\(max(swarmPeers - swarmSeeds, 0))" }
        return seeds.map { "\($0)/\(max(peers - $0, 0))" }
    }

    /// Who really answered (`answered`), or, from an engine that doesn't say, everyone connected.
    public var heard: Int { answered ?? peers }

    /// One line for the player: "Finding the film…", "2 seeds · 4 peers · 4.6 MB/s · 9% here".
    /// While the engine looks through what's already here of a film played before, it
    /// says so, not "5% here" climbing to 100% (the owner saw that, 2026-10-17), and how
    /// far it has looked, so a long look is seen to move (2026-10-18: the owner saw it
    /// "stuck" there).
    public var line: String {
        switch state {
        case "finding": return "Finding the film…"
        case "checking": return "Checking what's here… \(Int(min(max(progress, 0), 1) * 100))% looked through"
        case "complete": return "All of the film is here"
        case "full", "failed": return stopped ?? ""
        default:
            let megabytes = String(format: "%.1f", Double(bytesPerSecond) / 1_000_000)
            return "\(sources) · \(megabytes) MB/s · \(Int(progress * 100))% here"
        }
    }
}

public struct TorrentPlaying: Decodable, Sendable {
    public let infoHash: String
    public let url: String
}

/// Who has a torrent, as its trackers say (`torrent.scrape`; the owner, 2026-11-12: "Replace
/// a manual count, to an automatic person detector"): `seeds` have all of it, and `peers` is
/// everyone, the seeds among them. It's who told a tracker lately that they have the film, not
/// who answers: `TorrentStatus.answered` says that, once the film is open.
public struct TrackerCount: Decodable, Equatable, Sendable {
    public let infoHash: String
    public let seeds: Int
    public let peers: Int

    public init(infoHash: String, seeds: Int, peers: Int) {
        self.infoHash = infoHash
        self.seeds = seeds
        self.peers = peers
    }
}

/// The engine's answer to `torrent.scrape`: only the torrents some tracker answered about.
public struct TrackerCounts: Decodable, Sendable {
    public let counts: [TrackerCount]

    public init(counts: [TrackerCount]) { self.counts = counts }
}

/// Who has each torrent, as its trackers said, by its id (lower case), kept in memory while
/// the app is open, for ten minutes each: asked whenever a film's ways to play are shown
/// (the owner, 2026-11-12: "the new Person(number) should be automatic when opening
/// anything. not manual like the previous count we had"), and not asked again meanwhile.
/// Nothing is joined to ask.
public struct SwarmBook: Sendable {
    /// How long an answer is believed: a page shown after that asks again.
    public static let keptFor: TimeInterval = 600

    private struct Said: Sendable {
        let seeds: Int?  // nil: no tracker answered about it
        let at: Date
    }

    private var said: [String: Said] = [:]
    /// The torrents being asked about just now.
    public private(set) var asking = Set<String>()

    public init() {}

    /// Of these torrents, the ones to ask about now: not asked about in the last ten minutes,
    /// and not being asked about. They're marked as being asked about.
    public mutating func toAsk(_ hashes: [String], now: Date = Date()) -> [String] {
        var wanted: [String] = []
        for hash in hashes.map({ $0.lowercased() }) where !wanted.contains(hash) {
            guard !asking.contains(hash) else { continue }
            if let known = said[hash], now.timeIntervalSince(known.at) < Self.keptFor { continue }
            wanted.append(hash)
        }
        asking.formUnion(wanted)
        return wanted
    }

    /// The engine's answer about `asked`: each answered one's seeds; for the rest, that no
    /// tracker answered.
    public mutating func heard(_ counts: [TrackerCount], asked: [String], now: Date = Date()) {
        let seeds = Dictionary(counts.map { ($0.infoHash.lowercased(), $0.seeds) }, uniquingKeysWith: max)
        for hash in asked.map({ $0.lowercased() }) {
            said[hash] = Said(seeds: seeds[hash], at: now)
            asking.remove(hash)
        }
    }

    /// The engine couldn't be asked: nothing is known of them, and they're asked again the
    /// next time they're shown.
    public mutating func failed(_ asked: [String]) {
        asking.subtract(asked.map { $0.lowercased() })
    }

    public func isAsking(_ hash: String) -> Bool { asking.contains(hash.lowercased()) }

    /// How many have all of it, as its trackers said; nil when none answered, or it hasn't
    /// been asked about lately.
    public func seeds(of hash: String, now: Date = Date()) -> Int? {
        guard let known = said[hash.lowercased()], now.timeIntervalSince(known.at) < Self.keptFor else {
            return nil
        }
        return known.seeds
    }
}

/// Who's listed as sharing a torrent, against who really answered (the owner, 2026-11-12, on
/// a video app: Count said 12/7, and Play found nobody). A tracker lists everyone who told it
/// lately that they have the film or are fetching it, but many of them have gone, or sit
/// behind a router that lets no one in (as this Mac does: no port is opened on the router),
/// and some answer for any torrent at all with nothing of it to send. Measured that day with
/// open-licence films: of the addresses a tracker gives, a third or fewer answer. So a film's
/// page says both while it plays, and the player says which it is when a film won't start.
public enum Sharers {
    /// The seeders a way to play shows beside its person (2026-11-12): the larger of what its
    /// trackers said (`asked`) and, while its film plays or is being downloaded, who the
    /// engine knows of (`live`); nil when neither says.
    public static func seeds(asked: Int?, live: TorrentStatus?) -> Int? {
        let now = live.flatMap { $0.swarmSeeds ?? $0.seeds }
        switch (asked, now) {
        case let (asked?, now?): return max(asked, now)
        case let (asked?, nil): return asked
        case let (nil, now?): return now
        case (nil, nil): return nil
        }
    }

    /// Under the seeders while a film plays: "3 answered", "none answered".
    public static func answered(_ count: Int) -> String {
        count <= 0 ? "none answered" : "\(count) answered"
    }

    /// Who's listed, as a sentence says it: "12 seeders and 7 leechers", "1 seeder", "7 leechers";
    /// nil when nobody is.
    public static func listed(seeds: Int, others: Int) -> String? {
        let seeders = seeds > 0 ? (seeds == 1 ? "1 seeder" : "\(seeds) seeders") : nil
        let leechers = others > 0 ? (others == 1 ? "1 leecher" : "\(others) leechers") : nil
        let both = [seeders, leechers].compactMap { $0 }
        return both.isEmpty ? nil : both.joined(separator: " and ")
    }
}

/// The widths of a way to play's line on a film's page, as the owner drew it
/// (2026-10-11): where it's from, its quality, its size, who has it, then Play and Keep.
public enum WayToPlayColumns {
    public static let source = 170.0
    public static let quality = 64.0
    public static let size = 90.0
    public static let swarm = 130.0
    public static let gap = 16.0
    /// How far in the "Seeders" heading starts, to sit over its column.
    public static var swarmStart: Double { source + quality + size + 3 * gap }
}

/// A video as a list shows it (the engine's Video): a search result, or one of a
/// channel's.
public struct VideoHit: Codable, Identifiable, Hashable, Sendable {
    public let videoId: String
    public let title: String
    public let channel: String?
    public let channelId: String?
    public let durationS: Double?
    public let views: Int?
    /// The day it came out ("2026-10-01"). A search gives none.
    public let published: String?
    public let thumbnail: String?

    public var id: String { videoId }

    /// Which channel each of these videos is from (video id → channel id), where known.
    public static func channels(of videos: [VideoHit]) -> [String: String] {
        Dictionary(
            videos.compactMap { video in video.channelId.map { (video.videoId, $0) } },
            uniquingKeysWith: { first, _ in first })
    }

    /// The video as something the app's player can play.
    public var result: SearchResult {
        SearchResult(
            videoId: videoId, title: title, artists: channel.map { [$0] } ?? [],
            durationS: durationS, thumbnail: thumbnail)
    }

    /// About when it came out, in words: "today", "3 days ago", "2 months ago", "4 years
    /// ago". The service gives a list only "3 days ago", never the day, so that's all
    /// that's honestly known. Empty when there's no date.
    public func age(now: Date = Date()) -> String {
        guard let published, let day = Self.day.date(from: published) else { return "" }
        let days = Int(now.timeIntervalSince(day) / 86_400)
        func said(_ count: Int, _ unit: String) -> String {
            "\(count) \(unit)\(count == 1 ? "" : "s") ago"
        }
        switch days {
        case ..<1: return "today"
        case 1..<7: return said(days, "day")
        case 7..<30: return said(days / 7, "week")
        case 30..<365: return said(days / 30, "month")
        default: return said(days / 365, "year")
        }
    }

    private static let day: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd"
        return format
    }()

    /// How long it is, as a clock: "2:24", "1:02:03". Empty when unknown.
    public var length: String {
        guard let durationS, durationS > 0 else { return "" }
        let whole = Int(durationS)
        let (hours, minutes, seconds) = (whole / 3600, whole % 3600 / 60, whole % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    /// How often it's been watched, in round numbers: "1.6M views". Empty when unknown.
    public var viewsLabel: String {
        guard let views else { return "" }
        return views == 1 ? "1 view" : "\(Self.round(views)) views"
    }

    /// 950 → "950", 12,400 → "12K", 1,643,948 → "1.6M", 2,100,000,000 → "2.1B".
    public static func round(_ number: Int) -> String {
        func short(_ value: Double, _ letter: String) -> String {
            let text = value < 10 ? String(format: "%.1f", value) : String(Int(value))
            return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + letter
        }
        switch number {
        case ..<1000: return String(number)
        case ..<1_000_000: return short(Double(number) / 1000, "K")
        case ..<1_000_000_000: return short(Double(number) / 1_000_000, "M")
        default: return short(Double(number) / 1_000_000_000, "B")
        }
    }
}

public struct VideosAnswer: Decodable, Sendable {
    public let videos: [VideoHit]
}

/// A channel by what's needed to open its page: its id, and its name and picture to
/// show until the page has loaded. Also how a followed channel is kept.
public struct ChannelRef: Decodable, Identifiable, Hashable, Sendable {
    public let channelId: String
    public let name: String
    public let thumbnail: String?

    public var id: String { channelId }

    public init(channelId: String, name: String, thumbnail: String? = nil) {
        self.channelId = channelId
        self.name = name
        self.thumbnail = thumbnail
    }

    /// A channel from a channels add-on, whose ids read "yt_id:<the channel's id>".
    public init?(item: MediaItem) {
        let id = item.id.hasPrefix("yt_id:") ? String(item.id.dropFirst(6)) : item.id
        guard id.hasPrefix("UC"), id.count == 24 else { return nil }
        self.init(channelId: id, name: item.name, thumbnail: item.poster)
    }
}

public struct ChannelsAnswer: Decodable, Sendable {
    public let channels: [ChannelRef]
}

/// A channel's page (the engine's `channel.videos`).
public struct ChannelPage: Decodable, Sendable {
    public let channelId: String
    public let name: String
    public let followers: Int?
    public let description: String?
    public let thumbnail: String?
    public let followed: Bool
    public let videos: [VideoHit]
}

/// Pictures from the web, asked for at the size they're shown.
public enum WebPictures {
    /// The address of a picture `points` wide on a Retina screen. A channel's picture
    /// comes from a server that makes any size on request (the size is in the address,
    /// "=s800"): asking for the 800-pixel one to fill a 150-point card fetched and drew
    /// seven times the pixels shown, for a hundred cards. Other addresses are left alone.
    public static func sized(_ address: String?, points: Int) -> String? {
        guard let address else { return nil }
        guard address.contains("ggpht.com/") || address.contains("googleusercontent.com/") else {
            return address
        }
        let pixels = max(points * 2, 64)
        guard let found = address.range(of: #"=s\d+"#, options: .regularExpression) else {
            return address
        }
        return address.replacingCharacters(in: found, with: "=s\(pixels)")
    }
}

/// How a list of videos is arranged (Video Finder's menu). The list is the one the
/// search gave, put in another order: nothing more is asked of the service.
public enum VideoSort: String, CaseIterable, Sendable {
    case bestMatch, newest, oldest, mostViews, leastViews, longest, shortest

    public var title: String {
        switch self {
        case .bestMatch: "Best Match"
        case .newest: "Newest"
        case .oldest: "Oldest"
        case .mostViews: "Most Views"
        case .leastViews: "Least Views"
        case .longest: "Longest"
        case .shortest: "Shortest"
        }
    }

    /// The videos in this order. One with nothing to go by (no date, no count) goes
    /// last, and videos that tie stay in the order the search gave them.
    public func arranged(_ videos: [VideoHit]) -> [VideoHit] {
        func by<Value: Comparable>(
            _ value: (VideoHit) -> Value?, descending: Bool
        ) -> [VideoHit] {
            videos.enumerated().sorted { one, other in
                switch (value(one.element), value(other.element)) {
                case let (a?, b?) where a != b: descending ? a > b : a < b
                case (_?, nil): true
                case (nil, _?): false
                default: one.offset < other.offset
                }
            }.map(\.element)
        }
        switch self {
        case .bestMatch: return videos
        case .newest: return by(\.published, descending: true)
        case .oldest: return by(\.published, descending: false)
        case .mostViews: return by(\.views, descending: true)
        case .leastViews: return by(\.views, descending: false)
        case .longest: return by(\.durationS, descending: true)
        case .shortest: return by(\.durationS, descending: false)
        }
    }
}

extension MediaDetails.Video {
    /// An episode made here rather than read from a plugin's answer: one on this Mac whose
    /// series' plugins can't be reached (`KeptShelf.Card.offline`).
    public init(
        id: String, title: String, season: Int?, episode: Int?, released: String? = nil,
        thumbnail: String? = nil, overview: String? = nil
    ) {
        self.init(
            id: id, title: title, thumbnail: thumbnail, released: released, videoId: nil,
            season: season, episode: episode, overview: overview)
    }
}

extension MediaDetails {
    /// A title's details made here: what's kept on this Mac of a series whose plugins
    /// can't be reached (`KeptShelf.Card.offline`).
    public init(
        id: String, type: String, name: String, poster: String?, year: String?, rating: Double?,
        genres: [String], description: String?, cast: [String], videos: [Video]
    ) {
        self.init(
            id: id, type: type, name: name, poster: poster, year: year, rating: rating, genres: genres,
            description: description, background: nil, logo: nil, runtimeMin: nil, cast: cast,
            directors: [], trailerVideoId: nil, videos: videos)
    }

    /// A title's page with TMDB first (the standard plugin, the owner, 2026-11-11: "Anything it
    /// cant get will come from other plugins"): each of TMDB's details where it has one, the
    /// plugin's where it hasn't (a logo, always). A series' episodes are the plugin's whenever it
    /// has any, because its ways to play go by the plugin's numbering ("tt0944947:1:2"), and so
    /// do what's watched and the next episode; TMDB's numbering differs for some series. Nil
    /// when neither has the title.
    public static func tmdbFirst(_ tmdb: MediaDetails?, _ plugin: MediaDetails?) -> MediaDetails? {
        guard let tmdb else { return plugin }
        guard let plugin else { return tmdb }
        return MediaDetails(
            id: plugin.id, type: plugin.type, name: tmdb.name.isEmpty ? plugin.name : tmdb.name,
            poster: tmdb.poster ?? plugin.poster, year: tmdb.year ?? plugin.year, rating: tmdb.rating ?? plugin.rating,
            genres: tmdb.genres.isEmpty ? plugin.genres : tmdb.genres, description: tmdb.description ?? plugin.description,
            background: tmdb.background ?? plugin.background, logo: tmdb.logo ?? plugin.logo,
            runtimeMin: tmdb.runtimeMin ?? plugin.runtimeMin, cast: tmdb.cast.isEmpty ? plugin.cast : tmdb.cast,
            directors: tmdb.directors.isEmpty ? plugin.directors : tmdb.directors,
            trailerVideoId: tmdb.trailerVideoId ?? plugin.trailerVideoId,
            videos: plugin.videos.isEmpty ? tmdb.videos : plugin.videos)
    }

    /// The same page with these episodes, where it has none of its own: a series no plugin has
    /// episodes of, given TMDB's (`tmdb.episodes`).
    public func withEpisodes(_ episodes: [Video]) -> MediaDetails {
        videos.isEmpty ? replacing(episodes) : self
    }

    /// How long what a title's page left open shows is good for (2026-12-28, the iPad's rule): a series'
    /// episodes, as long as a series is read by, and the ways to play something, whose addresses may not
    /// last. Older, it's asked for again when the page is come back to.
    public static let episodesFor: TimeInterval = 6 * 3600
    public static let waysFor: TimeInterval = 600

    /// `readAt` nil: never read (what shows was kept from before, or stands in for it), so it's asked at once.
    public static func isOld(_ readAt: Date?, after wait: TimeInterval, now: Date = Date()) -> Bool {
        readAt.map { now.timeIntervalSince($0) > wait } ?? true
    }

    /// Where a series' page stands once its episodes have been read again (Try Again, 2026-12-28): the
    /// season showing, unless there's none of that number now, and the episode chosen as it's now
    /// listed. With no season showing yet, it opens at `first`.
    public func keeping(season: Int?, episode: Video?, first: Int?) -> (season: Int?, episode: Video?) {
        let chosen = episode.map { one in videos.first { $0.id == one.id } ?? one }
        let listed = seasons
        let place = [season, chosen?.season, first].compactMap { $0 }.first { listed.contains($0) }
        return (place ?? listed.first, chosen)
    }

    /// The same details with these for its episodes, whatever it had.
    public func replacing(_ episodes: [Video]) -> MediaDetails {
        MediaDetails(
            id: id, type: type, name: name, poster: poster, year: year, rating: rating, genres: genres,
            description: description, background: background, logo: logo, runtimeMin: runtimeMin, cast: cast,
            directors: directors, trailerVideoId: trailerVideoId, videos: episodes)
    }
}

extension MediaStream {
    /// A film or an episode on this Mac, played as a plain address (`file://`): how a
    /// downloaded one is played from its page, and from Home's Continue Watching after.
    public static func file(_ url: URL) -> MediaStream {
        MediaStream(
            kind: "url", name: nil, title: nil, quality: nil, size: nil, url: url.absoluteString,
            videoId: nil, infoHash: nil, fileIndex: nil, trackers: [])
    }

    /// One on this Mac (`file(_:)`).
    public var isFile: Bool { url?.hasPrefix("file://") == true }
}
