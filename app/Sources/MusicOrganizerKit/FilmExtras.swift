import Foundation

/// One of a film's sound or subtitle tracks, as the film player's menus show it.
public struct FilmTrack: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case sound = "audio", subtitles = "sub" }

    /// The player's own number for it, among tracks of its kind.
    public let id: Int
    public let kind: Kind
    public let label: String
    public let selected: Bool
    /// The language the film tags it with, as it comes ("eng", "en"), if any.
    public let language: String?

    public init(id: Int, kind: Kind, title: String?, language: String?, selected: Bool) {
        self.id = id
        self.kind = kind
        self.label = Self.label(number: id, title: title, language: language)
        self.selected = selected
        self.language = language
    }

    /// What a menu calls a track: its language in words and what the film says of it
    /// ("English · Commentary"), or "Track 2" when the film says nothing.
    public static func label(number: Int, title: String?, language: String?) -> String {
        let said = (title ?? "").trimmingCharacters(in: .whitespaces)
        let code = (language ?? "").trimmingCharacters(in: .whitespaces)
        let known = code.isEmpty || code == "und" ? nil : Locale.current.localizedString(forLanguageCode: code)
        let tongue = known ?? (code.isEmpty || code == "und" ? "" : code)
        let parts = [tongue, said.caseInsensitiveCompare(tongue) == .orderedSame ? "" : said]
            .filter { !$0.isEmpty }
        return parts.isEmpty ? "Track \(number)" : parts.joined(separator: " · ")
    }

    /// Whether a film's tracks of one kind are worth a menu (the owner, 2026-10-12:
    /// "only if there are subtitles or audio tracks to pick from"): two sound tracks or
    /// more, since one can't be switched for anything; any subtitles at all, since they
    /// can be switched on and off.
    public static func offersChoice(_ tracks: [FilmTrack], of kind: Kind) -> Bool {
        let ofKind = tracks.filter { $0.kind == kind }
        return kind == .sound ? ofKind.count > 1 : !ofKind.isEmpty
    }

    /// What the menu's own button says: the track that's chosen, so it's seen without
    /// opening the menu ("Sound: English", "Subtitles: Off").
    public static func chosen(_ tracks: [FilmTrack], of kind: Kind) -> String {
        let now = tracks.first { $0.kind == kind && $0.selected }
        return (kind == .sound ? "Sound: " : "Subtitles: ") + (now?.label ?? "Off")
    }
}

/// The language every film, episode and video plays in when it has it (the owner,
/// 2026-10-18: "Add a standard language in settings that is set to play every episode, for
/// example English will be the standard from any Video, Series, Etc. Not any other language,
/// subtitled too"): its sound track in that language, and subtitles only ever in that
/// language, never another. Chosen in Settings → Player; English unless chosen otherwise.
/// A film without a sound track in it plays its own; one without subtitles in it shows none.
/// The film's menus still switch either, for that film.
public enum FilmLanguage {
    public static let key = "filmLanguage"
    public static let standard = "en"
    /// No language of the owner's: each film plays the sound it marks as its own, with the
    /// first subtitles it has (how every film played until 2026-10-18).
    public static let filmsOwn = ""

    /// The languages offered, by their two-letter code, each with every code a film may
    /// tag its tracks with: ISO 639-1, and ISO 639-2's, both kinds where they differ
    /// (Matroska files often use the older one: "ger", "fre", "chi").
    public static let languages: [(code: String, tags: [String])] = [
        ("ar", ["ar", "ara"]), ("zh", ["zh", "zho", "chi"]), ("cs", ["cs", "ces", "cze"]),
        ("da", ["da", "dan"]), ("nl", ["nl", "nld", "dut"]), ("en", ["en", "eng"]),
        ("fi", ["fi", "fin"]), ("fr", ["fr", "fra", "fre"]), ("de", ["de", "deu", "ger"]),
        ("el", ["el", "ell", "gre"]), ("he", ["he", "heb"]), ("hi", ["hi", "hin"]),
        ("hu", ["hu", "hun"]), ("id", ["id", "ind"]), ("it", ["it", "ita"]),
        ("ja", ["ja", "jpn"]), ("ko", ["ko", "kor"]), ("ms", ["ms", "msa", "may"]),
        ("no", ["no", "nor", "nb", "nob"]), ("pl", ["pl", "pol"]), ("pt", ["pt", "por"]),
        ("ro", ["ro", "ron", "rum"]), ("ru", ["ru", "rus"]), ("es", ["es", "spa"]),
        ("sv", ["sv", "swe"]), ("th", ["th", "tha"]), ("tr", ["tr", "tur"]),
        ("uk", ["uk", "ukr"]), ("vi", ["vi", "vie"]),
    ]

    /// The language as Settings names it ("English"), or "Each film's own".
    public static func name(_ code: String) -> String {
        guard code != filmsOwn else { return "Each film's own" }
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    /// The languages in the order Settings lists them: by name.
    public static var listed: [String] {
        languages.map(\.code).sorted { name($0) < name($1) }
    }

    /// What the film player (mpv) is told for a language: the sound tracks and subtitles to
    /// choose, by every code they may be tagged with, and no subtitles in another language
    /// when there are none in this one (mpv's own way, which the player had until
    /// 2026-10-18, showed the first subtitles a film had: the owner's series came with
    /// Turkish sound marked as theirs, and subtitles in seven languages).
    public static func playerOptions(for code: String) -> [(String, String)] {
        guard let tags = languages.first(where: { $0.code == code })?.tags else {
            return [("subs-fallback", "yes")]  // each film's own
        }
        let list = tags.joined(separator: ",")
        return [
            ("alang", list), ("slang", list),
            ("subs-fallback", "no"),
            // Subtitles in it even when the sound is in it too, as they showed before.
            ("subs-with-matching-audio", "yes"),
        ]
    }
}

/// Where each film was watched up to, so it opens there the next time (the owner,
/// 2026-10-08: closed at 0:32, it opens at 0:32 a week later). Kept by the app on this
/// Mac, by the film's file or torrent; nothing of it is in the library.
public struct FilmPositions: Equatable, Sendable {
    public struct Place: Codable, Equatable, Sendable {
        public let seconds: Double
        public let at: Date
        /// How many seconds later (or earlier, under nothing) its subtitles were put by hand
        /// (`SubtitleTiming`, 2026-12-23), so they're right when it's carried on with. Nil: as
        /// they came.
        public let subtitlesLater: Double?

        public init(seconds: Double, at: Date, subtitlesLater: Double? = nil) {
            (self.seconds, self.at, self.subtitlesLater) = (seconds, at, subtitlesLater)
        }
    }

    /// Films remembered at most: the one watched longest ago is forgotten first.
    public static let most = 300
    /// Nearer the start than this, a film just starts again.
    public static let startS = 20.0

    public private(set) var places: [String: Place]

    public init(_ places: [String: Place] = [:]) { self.places = places }

    /// Where to open a film: nil to start at the beginning.
    public func place(of key: String) -> Double? { places[key]?.seconds }

    /// Where a film was left this way to play, and when.
    public func placed(_ key: String) -> Place? { places[key] }

    /// Where a film opens, of the place it was left this way to play on this Mac (`own`) and
    /// the place the history has for the same film or episode (`history`: this Mac's, by any
    /// way to play, or a paired device's, taken at a sync): whichever was left later (2026-12-20,
    /// the owner: "Fix the sync", after the iPad died part way through an episode and the
    /// tablet that took over wasn't where they were up to). Until then this Mac's own place
    /// always won, however much later the film was watched on a device, or here another way.
    /// Nil: from its beginning, as one the history has watched to its end since is (its place there
    /// is 0). Both have their times (this Mac's has since its first version).
    public static func start(own: Place?, history: Place?) -> Double? {
        guard let left = [own, history].compactMap({ $0 }).max(by: { $0.at < $1.at }), left.seconds > 0
        else { return nil }
        // Left at the same moment (the history is this Mac's own, noted with it): this way's.
        if let own, own.at == left.at { return own.seconds }
        return left.seconds
    }

    /// Whether a film at `seconds` of `length` has been watched: nine tenths of it (`Finished.mark`, the
    /// owner's), and nothing else. It starts again next time. (Until 2026-12-25 its last minute and a half
    /// too, so one under fifteen minutes left there was shown part watched and started again.) When the
    /// player shuts itself at a film's end is the player's own reckoning (`FilmPlayer.look`), not this.
    public static func isOver(_ seconds: Double, of length: Double) -> Bool {
        length > 0 && seconds / length >= Finished.mark  // reckoned as `WatchHistory.Entry.progress` is
    }

    /// Whether a film has moved since its place was last noted. One that hasn't isn't noted again
    /// (2026-12-23): noted as watched just now, a film left paused put its old place over a newer
    /// one from another device, and the sync gave that to every device.
    public static func hasMoved(_ seconds: Double, since noted: Double?) -> Bool {
        guard let noted else { return true }
        return abs(seconds - noted) >= 1
    }

    /// Where to carry on from as a film paused at `seconds` is played on: where another device has
    /// left it since (`entry`, the history's, after a sync), or nil to go on from where it stands.
    /// One watched to its end there isn't jumped to: whoever presses play here means to see it.
    public static func elsewhere(
        _ entry: WatchHistory.Entry, playedTo seconds: Double, pausedAt: Date
    ) -> Double? {
        guard let place = entry.place, place.seconds > 0, place.at > pausedAt, abs(place.seconds - seconds) > 5
        else { return nil }
        return place.seconds
    }

    /// Said for a few seconds then.
    public static func carriedOn(from seconds: Double) -> String {
        "Carried on from \(clockTime(seconds)), where another device left it."
    }

    /// The film was at `seconds` of `length` when it was last looked at. One that's
    /// hardly begun, or has been watched (`isOver`), is forgotten, and starts again next time.
    public mutating func watched(
        _ key: String, to seconds: Double, of length: Double, subtitlesLater: Double = 0, now: Date = Date()
    ) {
        guard length > 0 else { return }
        if seconds < Self.startS || Self.isOver(seconds, of: length) {
            places[key] = nil
            return
        }
        places[key] = Place(
            seconds: seconds, at: now, subtitlesLater: subtitlesLater == 0 ? nil : subtitlesLater)
        while places.count > Self.most, let oldest = places.min(by: { $0.value.at < $1.value.at }) {
            places[oldest.key] = nil
        }
    }

    /// Its subtitles moved while its place stays as it was: only that is noted. The place keeps
    /// its own time, since moving subtitles isn't watching it (2026-12-23).
    public mutating func subtitles(_ later: Double, for key: String) {
        guard let place = places[key] else { return }
        places[key] = Place(seconds: place.seconds, at: place.at, subtitlesLater: later == 0 ? nil : later)
    }

    /// A file the owner moved to another folder (2026-10-17, its right-click Move To):
    /// where it was left goes with it. A file is remembered by its path.
    public mutating func moved(from old: String, to new: String) {
        guard old != new, let place = places.removeValue(forKey: old) else { return }
        places[new] = place
    }

    /// A file converted: the copy beside it opens where the first was left (2026-12-30: at its beginning,
    /// and with the first in the Trash the place was gone). One the copy has of its own stays.
    public mutating func copied(from old: String, to new: String) {
        guard old != new, places[new] == nil, let place = places[old] else { return }
        places[new] = place
    }

    // MARK: kept in the app's settings

    public static let key = "filmPositions"

    public static func saved(in defaults: UserDefaults = .standard) -> FilmPositions {
        FilmPositions(KeptRecords.table(Place.self, key: key, in: defaults) ?? [:])  // entry by entry
    }

    public func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(places) { defaults.set(data, forKey: Self.key) }
    }
}

/// The films the owner asked to keep that aren't in the Movies folder yet, remembered
/// by the app on this Mac (not in the library), so a keep that was cut off when the app
/// closed carries on when it's opened again. One is forgotten when its film has been
/// kept, couldn't be, or the owner stops it. A keep is of a torrent, or (2026-10-17) of
/// a plugin's plain web address (`url`), which the engine downloads (`stream.keep`), or
/// (the same day) of a video on a web page, downloaded by yt-dlp (`page.keep`).
public struct PendingKeeps: Codable, Equatable, Sendable {
    public struct Keep: Codable, Equatable, Sendable, Identifiable {
        /// The torrent's id; empty for a web address's keep.
        public let infoHash: String
        /// The web address a plugin gave (a way to play of kind "url"), for a keep that
        /// isn't a torrent's (2026-10-17). Nil in every keep remembered before then.
        public let url: String?
        /// How big the plugin said the film is, if it did: the engine looks for room by it
        /// when the address doesn't say.
        public let size: Int?
        public let trackers: [String]
        public let title: String
        public let year: String?
        public let fileIndex: Int?
        public let convert: Bool
        /// Kept from the Finder for adults: it isn't listed with the other downloads, but
        /// on the 18+ page, and it's kept in the Movies folder's 18+ folder (2026-10-17).
        /// (Nil in a keep remembered before this was noted.)
        public let apart: Bool?
        /// What it is, which decides its folder in the Movies folder: "movie", "series",
        /// "anime" or (2026-10-17) "adult". Nil (a keep remembered before there were
        /// folders): a movie.
        public let kind: String?
        /// For an episode: the series or anime it's part of, and where it comes in it,
        /// as far as the add-on said. `title` is then the episode's own, and may be empty.
        public let show: String?
        public let season: Int?
        public let episode: Int?
        /// A video from a web page (the URL page, 2026-10-17): its place on the page, if
        /// it has no address of its own, and the quality chosen. `url` is the page's.
        public let item: Int?
        public let quality: String?
        /// Which video it was when it was chosen there (`PageVideo.mark`). Nil in every keep before
        /// 2026-12-29.
        public internal(set) var mark: String?
        /// The film or series it was downloaded from the page of, so Videos → Movies/Series
        /// knows its file as that title once it's kept (2026-11-05: `KeptTitles`). Nil for
        /// one from the Finder for adults, a page's video, and every keep before then.
        public let film: MediaItem?
        /// A plugin's web address: the quality of the way it was, and the episode's own id, so the
        /// plugin can be asked again for its ways when the address has run out (2026-12-23). Nil in
        /// every keep before then, and for any other.
        public internal(set) var wayQuality: String?
        public internal(set) var partId: String?
        /// The plugin the way came from, so the same plugin's is taken first.
        public internal(set) var wayAddon: String?

        /// The same keep, noted as from this plugin's way.
        public func fromAddon(_ addonId: String?) -> Keep {
            var keep = self
            keep.wayAddon = addonId
            return keep
        }
        /// What it goes by: its address, or its torrent's id; a page's video by its page,
        /// its place there and its quality.
        public var id: String {
            if let quality, let url { return "\(url)#\(item ?? 0)#\(quality)" }
            return url ?? infoHash
        }
        /// Downloaded from a web page by yt-dlp.
        public var isPage: Bool { quality != nil }
        public var isApart: Bool { apart == true }
        /// Downloaded from a web address, not fetched from a torrent.
        public var isAddress: Bool { url != nil }

        /// What it's kept as: "adult" for one from the Finder for adults, whatever kind
        /// was remembered with it (one asked for before 2026-10-17 said "movie", and would
        /// have gone loose in the Movies folder).
        public var keptKind: String? { isApart ? "adult" : kind }

        /// What it's called where keeps are listed (Downloads): a film's title, or for
        /// an episode its show's name and number, "East of Eden S01E02".
        public var name: String {
            guard let show else { return title }
            if let season, let episode { return String(format: "%@ S%02dE%02d", show, season, episode) }
            if let episode { return String(format: "%@ E%02d", show, episode) }
            return title.isEmpty ? show : "\(show) - \(title)"
        }

        /// What it is, in a word, where keeps are listed: "Movie", "Series", "Anime",
        /// "18+" or (a video from a page saved there) "Video".
        public var kindName: String {
            switch keptKind {
            case "series": "Series"
            case "anime": "Anime"
            case "adult": "18+"
            case "video": "Video"
            default: "Movie"
            }
        }

        /// The folder it's going to, as Downloads says it: "Videos" or "Movies".
        public var placeName: String { keptKind == "video" ? "Videos" : "Movies" }

        public init(
            infoHash: String, trackers: [String], title: String, year: String? = nil,
            fileIndex: Int? = nil, convert: Bool = true, apart: Bool = false,
            kind: String? = nil, show: String? = nil, season: Int? = nil, episode: Int? = nil,
            url: String? = nil, size: Int? = nil, item: Int? = nil, quality: String? = nil,
            film: MediaItem? = nil
        ) {
            self.apart = apart ? true : nil
            self.film = apart ? nil : film
            self.item = item
            self.quality = quality
            self.infoHash = url == nil ? infoHash.lowercased() : ""
            self.url = url
            self.size = size
            self.trackers = trackers
            self.title = title
            self.year = year
            self.fileIndex = fileIndex
            self.convert = convert
            self.kind = kind
            self.show = show
            self.season = season
            self.episode = episode
        }

        /// A film from its page, or the episode chosen there (`part`). A film is kept
        /// under its own name and year; an episode under its show's name, with its
        /// season and episode. Anime is what was found in a list of anime; anything from
        /// the Finder for adults (`apart`) is "adult", kept in the 18+ folder.
        public init(
            infoHash: String, trackers: [String], fileIndex: Int? = nil, convert: Bool = true,
            apart: Bool = false, of item: MediaItem, part: MediaDetails.Video? = nil,
            year: String? = nil, url: String? = nil, size: Int? = nil
        ) {
            let kind = apart ? "adult" : item.keptKind
            guard let part, kind != "movie" else {
                self.init(
                    infoHash: infoHash, trackers: trackers,
                    title: part?.name(in: item.name) ?? item.name,
                    year: part == nil ? year.map { String($0.prefix(4)) } : nil,
                    fileIndex: fileIndex, convert: convert, apart: apart, kind: kind,
                    url: url, size: size, film: item)
                return
            }
            self.init(
                infoHash: infoHash, trackers: trackers, title: part.title, fileIndex: fileIndex,
                convert: convert, apart: apart, kind: kind, show: item.name,
                season: part.season, episode: part.episode, url: url, size: size, film: item)
        }

        /// A way to play's keep, from its page: a torrent's, or a web address's. Nil for
        /// one that can't be downloaded (a video by its id).
        public init?(
            _ stream: MediaStream, convert: Bool = true, apart: Bool = false, of item: MediaItem,
            part: MediaDetails.Video? = nil, year: String? = nil
        ) {
            if stream.kind == "url", let url = stream.url {
                self.init(
                    infoHash: "", trackers: [], convert: convert, apart: apart, of: item,
                    part: part, year: year, url: url, size: stream.size)
                (wayQuality, partId) = (stream.quality, part?.id)
            } else if stream.kind == "torrent", let hash = stream.infoHash {
                self.init(
                    infoHash: hash, trackers: stream.trackers, fileIndex: stream.fileIndex,
                    convert: convert, apart: apart, of: item, part: part, year: year)
            } else {
                return nil
            }
        }

        /// A plugin's address that has run out: the plugin turns it away for good (HTTP 401, 403,
        /// 404 or 410, as the engine's `fetch` words it), and Try Again asking it again never works.
        public static func hasRunOut(_ error: String?) -> Bool {
            guard let error else { return false }
            return ["401", "403", "404", "410"].contains { error.contains("(HTTP \($0))") }
        }

        /// Whether the plugin can be asked again for this one's ways: a plugin's web address, its
        /// film known, and for an episode its own id (`partId`).
        public var canAskAgain: Bool {
            isAddress && !isPage && film != nil && (show == nil || partId != nil)
        }

        /// The same film or episode at the plugin's address now (2026-12-23, the second audit): of
        /// the plugins' ways asked again, a web address of the same quality, as the next episode's
        /// rule takes one: the same plugin's first (the same size first among them), then another's.
        /// Nil when there's none, or it's the same address.
        public func renewed(by answer: StreamsAnswer) -> Keep? {
            let alike = answer.ways.filter {
                $0.stream.kind == "url" && $0.stream.url != nil && $0.stream.url != url
                    && $0.stream.quality == wayQuality
            }
            let same = alike.filter { wayAddon != nil && $0.addonId == wayAddon }
            func sized(_ ways: [StreamsAnswer.Way]) -> StreamsAnswer.Way? {
                ways.first { size != nil && $0.stream.size == size } ?? ways.first
            }
            guard let way = sized(same) ?? sized(alike), let address = way.stream.url else { return nil }
            var keep = Keep(
                infoHash: "", trackers: [], title: title, year: year, fileIndex: fileIndex, convert: convert,
                apart: isApart, kind: kind, show: show, season: season, episode: episode, url: address,
                size: way.stream.size ?? size, film: film)
            (keep.wayQuality, keep.partId, keep.wayAddon) = (wayQuality, partId, way.addonId)
            return keep
        }

        /// A video chosen on the URL page, to be saved in `place`.
        public init(
            page video: PageVideo, quality: PageQuality, title: String, place: KeptPlace,
            convert: Bool = true
        ) {
            self.init(
                infoHash: "", trackers: [], title: title, convert: convert,
                apart: place == .adult, kind: place.rawValue, url: video.url,
                size: quality.size, item: video.item, quality: quality.id)
            mark = video.mark
        }

        /// What the engine is asked to keep it: `torrent.keep`, or `stream.keep` for a web
        /// address, or `page.keep` for a page's video (`keepMethod`).
        public var asked: [String: Any] {
            var asked: [String: Any] = ["title": title, "convert": convert]
            if let quality, let url {
                asked["url"] = url
                asked["quality"] = quality
                if let item { asked["item"] = item }
                if let mark { asked["mark"] = mark }
            } else if let url {
                asked["url"] = url
                if let size { asked["size"] = size }
            } else {
                asked["info_hash"] = infoHash
                asked["trackers"] = trackers
                if let fileIndex { asked["file_index"] = fileIndex }
            }
            if let year { asked["year"] = year }
            if let kind = keptKind { asked["kind"] = kind }
            if let show { asked["show"] = show }
            if let season { asked["season"] = season }
            if let episode { asked["episode"] = episode }
            return asked
        }

        /// How the engine is asked to keep it, how it's going, and to stop.
        public var keepMethod: String {
            isPage ? "page.keep" : isAddress ? "stream.keep" : "torrent.keep"
        }
        public var statusMethod: String { isAddress ? "stream.status" : "torrent.status" }
        public var stopMethod: String { isAddress ? "stream.stop" : "torrent.stop_keeping" }
        /// What says which it is, for those.
        public var which: [String: Any] {
            if let quality, let url {
                var which: [String: Any] = ["url": url, "quality": quality]
                if let item { which["item"] = item }
                return which
            }
            return url.map { ["url": $0] } ?? ["info_hash": infoHash]
        }
    }

    public private(set) var keeps: [Keep] = []
    public static let key = "filmsBeingKept"

    public init() {}

    public mutating func add(_ keep: Keep) {
        keeps.removeAll { $0.id == keep.id }
        keeps.append(keep)
    }

    /// Forget a keep, by what it goes by (`Keep.id`): a web address, or a torrent's id in
    /// any case.
    public mutating func remove(_ id: String) {
        keeps.removeAll { $0.id == id || (!$0.isAddress && $0.infoHash == id.lowercased()) }
    }

    public static func load(from defaults: UserDefaults = .standard) -> PendingKeeps {
        guard let data = defaults.data(forKey: key),
            let found = try? JSONDecoder().decode(PendingKeeps.self, from: data)
        else { return PendingKeeps() }
        return found
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}
