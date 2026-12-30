import Foundation

/// What a video file in the Movies folder is, read from where it is and its name, by the
/// engine's own rules (`naming.kept_details`), which are also how the engine names what
/// it keeps:
///
///     a film                    <Title> (<Year>)
///     an episode of a series    Series/<Show>/Season 1/<Show> S01E02 - <Title>
///     an episode of an anime    Anime/<Show>/Season 1/<Show> S01E02 - <Title>
///     an anime that's a film    Anime/<Title> (<Year>)
///
/// Nothing is guessed from a film's name beyond its year: a file loose in the Movies
/// folder (or anywhere in it but Series and Anime) is a film.
public struct KeptFile: Identifiable, Hashable, Sendable {
    public let file: VideoFiles.File
    /// Its folder: "movie", "series" or "anime".
    public let kind: String
    /// For an episode: its show's folder's name. Nil for a film.
    public let show: String?
    public let season: Int?
    public let episode: Int?
    /// A film's name without its year, or an episode's own title ("" when it has none).
    public let title: String
    /// A film's year, from its name.
    public let year: String?

    public var id: URL { file.url }

    public init(_ file: VideoFiles.File, in movies: URL) {
        self.file = file
        let top = movies.standardizedFileURL.pathComponents
        let all = file.url.standardizedFileURL.pathComponents
        let parts = all.starts(with: top) && all.count > top.count ? Array(all[top.count...]) : [all.last ?? ""]
        var kind = "movie"
        if parts.count > 1 {
            switch parts[0].lowercased() {
            case "series": kind = "series"
            case "anime": kind = "anime"
            default: break
            }
        }
        self.kind = kind
        let stem = (parts[parts.count - 1] as NSString).deletingPathExtension
        guard kind != "movie", parts.count >= 3 else {
            // A film: "<Title> (<Year>)".
            (show, season, episode) = (nil, nil, nil)
            if let dated = Self.firstMatch(Self.dated, in: stem) {
                (title, year) = (dated[1], dated[2])
            } else {
                (title, year) = (stem, nil)
            }
            return
        }
        show = parts[1]
        year = nil
        var season: Int?
        var episode: Int?
        var rest = ""
        if let numbered = Self.firstMatch(Self.seasonEpisode, in: stem) {
            (season, episode) = (Int(numbered[1]), Int(numbered[2]))
            rest = numbered.after
        } else {
            for folder in parts[2..<(parts.count - 1)] {
                let name = folder.trimmingCharacters(in: .whitespaces)
                if name.lowercased() == "specials" {
                    season = 0
                } else if let found = Self.firstMatch(Self.seasonFolder, in: name), found.whole == name {
                    season = Int(found[1])
                }
            }
            if let numbered = Self.firstMatch(Self.episodeOnly, in: stem) {
                episode = Int(numbered[1])
                rest = numbered.after
            } else if stem.lowercased().hasPrefix(parts[1].lowercased() + " - ") {
                rest = String(stem.dropFirst(parts[1].count))
            }
        }
        (self.season, self.episode) = (season, episode)
        title = rest.hasPrefix(" - ") ? String(rest.dropFirst(3)).trimmingCharacters(in: .whitespaces) : ""
    }

    /// Which card it's on (`KeptShelf.Card.key`): its show, or a film by its name, so a
    /// film's converted copy beside it is on the same card.
    public var key: String {
        if let show { return "show:" + show.lowercased() }
        return "film:" + (file.url.deletingPathExtension().lastPathComponent).lowercased()
    }

    /// Its season for finding it among a series' episodes: one whose season isn't known
    /// ("<Show> E02") is taken to be in the first.
    public var seasonOrFirst: Int? { episode == nil ? nil : season ?? 1 }

    // "S01E02", wherever it is in a name: "Show S01E02 - Title", "show.s1e2.1080p".
    static let seasonEpisode = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])S(\d{1,4})\s?E(\d{1,4})(?!\d)"#, options: .caseInsensitive)
    // "E02": an episode whose season isn't known.
    static let episodeOnly = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])E(\d{1,4})(?![A-Za-z0-9])"#, options: .caseInsensitive)
    static let seasonFolder = try! NSRegularExpression(pattern: #"season\s*(\d{1,4})"#, options: .caseInsensitive)
    static let dated = try! NSRegularExpression(pattern: #"^(.+?) \((\d{4})\)$"#)

    struct Found {
        let groups: [String]
        let whole: String
        let after: String
        subscript(_ index: Int) -> String { groups[index] }
    }

    static func firstMatch(_ pattern: NSRegularExpression, in text: String) -> Found? {
        let all = NSRange(text.startIndex..., in: text)
        guard let match = pattern.firstMatch(in: text, range: all) else { return nil }
        let groups = (0..<match.numberOfRanges).map { index -> String in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
        let end = Range(match.range, in: text)?.upperBound ?? text.endIndex
        return Found(groups: groups, whole: groups[0], after: String(text[end...]))
    }
}

/// Videos → Movies/Series (the owner, 2026-11-05, as Bear Media II's Downloaded page of
/// 2026-11-04: "Movies first, then Series"): what's in the Movies folder, a card a film or
/// a series. A film's card plays it; a series' card opens its page, which marks the
/// episodes that are here. Anime comes after them, a film of it played and a series of it
/// opened, the same way. The 18+ folder and the videos folder have pages of their own.
public struct KeptShelf: Equatable, Sendable {
    /// One card: a film with its file (and any copy of it), or a series with every
    /// episode of it that's here.
    public struct Card: Identifiable, Hashable, Sendable {
        /// Its show's folder, or a film's name (`KeptFile.key`).
        public let key: String
        /// Its folder: "movie", "series" or "anime".
        public let kind: String
        /// A film's file, or a series' episodes by season and number (specials last).
        public let files: [KeptFile]
        /// The film or series it is, as a plugin knows it, when that's known: noted when
        /// it was downloaded, or found by its name (`KeptTitles`).
        public let item: MediaItem?

        public var id: String { key }
        /// Opened on its page (or, not known, as a list of its files) rather than played.
        public var isShow: Bool { files.first?.show != nil }

        /// What it's called: the plugin's name for it, or its folder's or file's ("_" is
        /// how a name's ":" is written on the disk).
        public var name: String {
            if let item { return item.name }
            let written = files.first.map { $0.show ?? $0.title } ?? key
            return written.replacingOccurrences(of: "_ ", with: ": ")
        }

        /// A film's year, from its file's name.
        public var year: String? { isShow ? nil : files.first?.year }

        /// The words a plugin is asked for it by: its name with what the disk couldn't
        /// hold taken out.
        public var searchWords: String {
            let written = files.first.map { $0.show ?? $0.title } ?? ""
            return written.replacingOccurrences(of: "_", with: " ")
                .split(separator: " ").joined(separator: " ")
        }

        /// A loose file with a camera's, a phone's or a screen recorder's own name: the owner's, no film. No
        /// plugin is asked about it (2026-12-29: the Mac's Movies folder is where such things go, and each
        /// one's name was sent to every plugin with a search).
        public var isHomeMade: Bool {
            guard !isShow, let file = files.first, file.year == nil else { return false }
            return file.title.range(of: Self.homeMade, options: [.regularExpression, .caseInsensitive]) != nil
        }

        private static let homeMade =
            #"^((img|mvi|mov|vid|dsc|dscn|dscf|gopr|g[hx]\d\d|pxl|clip)[ _-]?\d{4,}|p[ _-]?\d{5,}|\d{8}[ _-]\d{4,}"#
            // (A clip edited on an iPhone, and an iPad's own screen recording: 2026-12-30.)
            + #"|img_e\d{4}|rpreplay_final"#
            + #"|screen ?(recording|shot|cast)|(new|audio|video) recording|movie on \d|whatsapp video"#
            + #"|untitled([ _-]?\d{1,3})?$)"#

        /// What it's looked up as: a series, or a movie.
        public var type: String { isShow ? "series" : "movie" }

        /// "3 episodes", or a film's size.
        public var line: String {
            if isShow { return files.count == 1 ? "1 episode" : "\(files.count) episodes" }
            return files.first.map { ByteCountFormatter.string(fromByteCount: $0.file.bytes, countStyle: .file) } ?? ""
        }

        /// When its newest file came.
        public var added: Date? { files.compactMap(\.file.added).max() }

        /// The episode here of this season and number, if it is.
        public func file(season: Int?, episode: Int?) -> KeptFile? {
            guard let episode else { return nil }
            let season = season ?? 1
            return files.first { $0.episode == episode && $0.seasonOrFirst == season }
        }

        /// How many episodes of each season are here.
        public var perSeason: [Int: Int] {
            var counts: [Int: Int] = [:]
            for file in files { if let season = file.seasonOrFirst { counts[season, default: 0] += 1 } }
            return counts
        }

        /// The first season with an episode here (specials last): where its page opens.
        public var firstSeason: Int? {
            let here = Set(perSeason.keys)
            return here.filter { $0 > 0 }.min() ?? (here.contains(0) ? 0 : nil)
        }

        /// A series' page when its plugins can't be reached: what's kept of it on this Mac
        /// (`kept`), with only the episodes that are here. Nil for a film, or a series
        /// whose plugin title isn't known.
        public func offline(_ kept: KeptTitles.Title?) -> MediaDetails? {
            guard isShow, let item else { return nil }
            let known = kept?.episodes ?? []
            let videos = files.compactMap { file -> MediaDetails.Video? in
                guard let number = file.episode else { return nil }
                let season = file.seasonOrFirst ?? 1
                if let video = known.first(where: { $0.episode == number && ($0.season ?? 1) == season }) {
                    return video
                }
                // As the plugins name an episode: Kitsu's have no season ("kitsu:7442:2").
                let within = item.id.hasPrefix("kitsu:") ? "\(number)" : "\(season):\(number)"
                return MediaDetails.Video(
                    id: "\(item.id):\(within)", title: file.title, season: season, episode: number)
            }
            return MediaDetails(
                id: item.id, type: item.type, name: item.name, poster: item.poster, year: item.year,
                rating: item.rating, genres: kept?.genres ?? item.genres, description: kept?.summary,
                cast: kept?.cast ?? [], videos: videos)
        }

        public init(key: String, kind: String, files: [KeptFile], item: MediaItem?) {
            (self.key, self.kind, self.files, self.item) = (key, kind, files, item)
        }
    }

    public let movies: [Card]
    public let series: [Card]
    public let anime: [Card]

    public var isEmpty: Bool { movies.isEmpty && series.isEmpty && anime.isEmpty }
    /// Every card, movies then series then anime.
    public var all: [Card] { movies + series + anime }

    public init() { (movies, series, anime) = ([], [], []) }

    init(movies: [Card], series: [Card], anime: [Card]) {
        (self.movies, self.series, self.anime) = (movies, series, anime)
    }

    /// The files, a card each film or show, the newest first; with each one's plugin
    /// title where `titles` knows it.
    public init(_ files: [KeptFile], titles: KeptTitles) {
        var order: [String] = []
        var byKey: [String: [KeptFile]] = [:]
        for file in files {
            if byKey[file.key] == nil { order.append(file.key) }
            byKey[file.key, default: []].append(file)
        }
        let cards = order.compactMap { key -> Card? in
            guard let here = byKey[key], let first = here.first else { return nil }
            // A film and its copy: the one with the plainest name first. A show: by season
            // and number, the specials last.
            let sorted = here.sorted(by: Self.inOrder)
            // Kind by the first of its files: a show is in one folder.
            return Card(key: key, kind: first.kind, files: sorted, item: titles.item(key))
        }
        .sorted { ($0.added ?? .distantPast, $1.name) > ($1.added ?? .distantPast, $0.name) }
        // An anime that's a film is in Anime's folder, so it's with the anime. A file
        // left loose in Series (no show folder) is with the series, played as a film.
        movies = cards.filter { $0.kind == "movie" }
        series = cards.filter { $0.kind == "series" }
        anime = cards.filter { $0.kind == "anime" }
    }

    /// What's here of a film or a series, by its plugin id.
    public func card(for item: MediaItem) -> Card? {
        all.first { $0.item?.id == item.id }
    }

    /// One file here that plays a card of Home's.
    public struct Here: Equatable, Sendable {
        public let card: Card
        public let file: KeptFile
        /// Nil for a film.
        public let episode: MediaDetails.Video?
    }

    /// The file here of what the history was at (2026-12-23): the film, or the episode of the
    /// series. An episode is known by its id, so its season and number come from its series'
    /// episodes when they've been read (`episodes`), else from what's kept of the title
    /// (`titles`). Nil when it isn't here, or can't be told.
    public func here(
        _ entry: WatchHistory.Entry, episodes: [MediaDetails.Video]?, titles: KeptTitles
    ) -> Here? {
        guard entry.kind != .video, let item = entry.item, let card = card(for: item) else { return nil }
        guard card.isShow else {
            return entry.kind == .movie ? card.files.first.map { Here(card: card, file: $0, episode: nil) } : nil
        }
        guard entry.kind == .series, let id = entry.episodeId else { return nil }
        let known = episodes?.first { $0.id == id } ?? card.offline(titles.title(card.key))?.videos.first { $0.id == id }
        guard let known, let file = card.file(season: known.season, episode: known.episode) else { return nil }
        return Here(card: card, file: file, episode: known)
    }

    /// Episodes by season and number (specials last); a film's files by name, the
    /// shortest (the original, not "(2)") first.
    static func inOrder(_ first: KeptFile, _ second: KeptFile) -> Bool {
        func key(_ file: KeptFile) -> (Int, Int, Int, String) {
            let season = file.seasonOrFirst ?? 0
            return (
                season == 0 ? Int.max : season, file.episode ?? 0, file.file.name.count,
                file.file.url.lastPathComponent
            )
        }
        return key(first) < key(second)
    }
}

extension KeptShelf {
    /// Whether a Movies folder is on a disk that isn't connected (2026-12-23, the second audit): it's
    /// on another disk ("/Volumes/<disk>/…") and that disk isn't there. The page said there was
    /// nothing in it yet.
    public static func onDiskAway(_ folder: URL, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) })
        -> Bool
    {
        let parts = folder.standardizedFileURL.pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return false }
        return !exists("/Volumes/" + parts[2])
    }

    /// Said in place of "nothing here yet" then.
    public static func away(_ folder: URL?, named name: String) -> String {
        "Your \(name) folder is on a disk that isn't connected (\(folder?.path ?? "")). "
            + "Connect it, and what's in it shows up here."
    }

    /// Which title each film here is, for paired video apps (`sharing.film_titles`, 2026-12-23):
    /// every file of a card whose title is sure (`KeptTitles.sure`), with the title's own id (a
    /// series' for an episode). The shelf never has the 18+ folder or the videos folder in it.
    public func filmTitles(_ titles: KeptTitles) -> [[String: String]] {
        all.flatMap { card -> [[String: String]] in
            guard let item = card.item, titles.isSure(card.key), titles.item(card.key)?.id == item.id else { return [] }
            return card.files.map { ["path": $0.file.url.path, "item": item.id] }
        }
    }
}

/// Which plugin title each film and series in the Movies folder is, remembered by the app
/// on this Mac (not in the library): noted when it's downloaded from its page, or found
/// once by its name among the plugins (`match`). With it, a little of each title's details
/// (its summary, cast, genres, and what its plugin said of the episodes that are here), so
/// its page shows them when the plugins can't be reached.
public struct KeptTitles: Codable, Equatable, Sendable {
    public struct Title: Codable, Equatable, Sendable {
        public var item: MediaItem
        public var summary: String?
        public var cast: [String]?
        public var genres: [String]?
        /// The episodes on this Mac, as its plugin last told of them.
        public var episodes: [MediaDetails.Video]?

        public init(item: MediaItem) { self.item = item }
    }

    public private(set) var titles: [String: Title] = [:]
    /// Looked for by name and not found: when, so it's asked for again only after a week.
    public private(set) var missed: [String: Date] = [:]
    /// Whether each card's title is sure (2026-12-23, the second audit): noted when it was
    /// downloaded from its page, or found by its name with nothing else it could be (true); found
    /// by its name with another title of that name too (false). Only a sure one is told to paired
    /// video apps (`filmTitles`). A title noted before this isn't in it, and is looked for once
    /// more to say (`needsCheck`).
    public private(set) var sure: [String: Bool]?

    public static let key = "keptTitles"
    /// How long a title that wasn't found waits before it's looked for again.
    public static let missWait: TimeInterval = 7 * 24 * 3600

    public init() {}

    public func item(_ key: String) -> MediaItem? { titles[key]?.item }
    public func title(_ key: String) -> Title? { titles[key] }

    /// This card is `item` (downloaded from its page, or found by its name). What was kept
    /// of it stays when it's the same title. `sure`: downloaded from its page, or the only title
    /// of its name.
    public mutating func note(_ item: MediaItem, for key: String, sure isSure: Bool) {
        if titles[key]?.item.id == item.id {
            titles[key]?.item = item
        } else {
            titles[key] = Title(item: item)
        }
        missed[key] = nil
        sure = (sure ?? [:]).merging([key: isSure]) { _, new in new }
    }

    /// Whether this card's title is sure (`sure`).
    public func isSure(_ key: String) -> Bool { titles[key] != nil && sure?[key] == true }

    /// A title noted before it was said whether it's sure: looked for by name once more.
    public func needsCheck(_ key: String) -> Bool { titles[key] != nil && sure?[key] == nil }

    /// What that look found: sure only if the title noted is the one title of its name.
    public mutating func checked(_ key: String, found: [MediaItem], for card: KeptShelf.Card) {
        guard let noted = titles[key]?.item.id else { return }
        let ids = Set(Self.matches(found, for: card).map(\.id))
        sure = (sure ?? [:]).merging([key: ids == [noted]]) { _, new in new }
    }

    /// What its plugin said of it just now (its page was opened), kept for when the
    /// plugins can't be reached: true when that changed what's kept.
    @discardableResult
    public mutating func keep(_ details: MediaDetails, here card: KeptShelf.Card) -> Bool {
        guard var title = titles[card.key], title.item.id == details.id else { return false }
        let before = title
        title.summary = details.description
        title.cast = details.cast.isEmpty ? nil : details.cast
        title.genres = details.genres.isEmpty ? nil : details.genres
        // Details that list no episode (the plugin that has them couldn't be asked) take none away.
        if card.isShow, !details.videos.isEmpty {
            let here = details.videos.filter { card.file(season: $0.season, episode: $0.episode) != nil }
            title.episodes = here.isEmpty ? nil : here
        }
        titles[card.key] = title
        return title != before
    }

    /// Looked for by name, and none of the plugins has it.
    public mutating func notFound(_ key: String, at now: Date = Date()) {
        missed[key] = now
    }

    /// Said over the files of a series whose title isn't known. `looking`: the plugins are being asked
    /// for it now. None has it only once they've said so (2026-12-28: it was said while they were being
    /// asked, and when they couldn't be).
    public func whyFilesOnly(_ key: String, looking: Bool, now: Date = Date()) -> String {
        guard shouldLookUp(key, now: now) else {
            return "None of your plugins has a series of this name, so its page can't be shown."
        }
        return looking
            ? "Looking for this series among your plugins…"
            : "Your plugins couldn't be asked about this series just now, so its page can't be shown yet."
    }

    /// Whether to look for this card's title by its name: not known, and not looked for
    /// in vain in the last week. (One missed while the clock was ahead is looked for again: 2026-12-30.)
    public func shouldLookUp(_ key: String, now: Date = Date()) -> Bool {
        guard titles[key] == nil else { return false }
        guard let when = missed[key], when <= now else { return true }
        return now.timeIntervalSince(when) > Self.missWait
    }

    /// Of what the plugins found for a card's name, the one it is: a series for a show, a
    /// movie for a film, with the same name once case, accents and what the disk can't
    /// hold (":" is "_") are set aside, and for a film the year in its name (or one either
    /// side). Nil when none is.
    public static func match(_ found: [MediaItem], for card: KeptShelf.Card) -> MediaItem? {
        matches(found, for: card).first
    }

    /// Every one of what the plugins found that a card's name could be (`match`), in their order.
    public static func matches(_ found: [MediaItem], for card: KeptShelf.Card) -> [MediaItem] {
        let wanted = plain(card.searchWords)
        guard !wanted.isEmpty else { return [] }
        let year = card.year.flatMap { Int($0) }
        return found.filter { item in
            guard item.type == card.type, plain(item.name) == wanted else { return false }
            guard let year else { return true }
            guard let made = item.year.flatMap({ Int($0.prefix(4)) }) else { return false }
            return abs(made - year) <= 1
        }
    }

    /// A name with only its letters and digits, without case or accents.
    static func plain(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    public static func load(from defaults: UserDefaults = .standard) -> KeptTitles {
        guard let data = defaults.data(forKey: key),
            let kept = try? JSONDecoder().decode(KeptTitles.self, from: data)
        else { return KeptTitles() }
        return kept
    }

    public func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}
