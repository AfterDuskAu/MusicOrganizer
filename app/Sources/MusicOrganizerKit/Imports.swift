import Foundation

/// A YouTube Music track as the engine gives it (its "Candidate"): what an imported
/// song turned out to be, playable straight away and ready to hand back for a download.
public struct ImportCandidate: Decodable, Hashable, Sendable {
    public let videoId: String
    public let title: String
    public let artists: [String]
    public let album: String?
    public let albumBrowseId: String?
    public let durationS: Double?
    public let isExplicit: Bool?
    public let videoType: String?
    public let year: String?
    public let thumbnail: String?

    public init(
        videoId: String, title: String, artists: [String] = [], album: String? = nil,
        albumBrowseId: String? = nil, durationS: Double? = nil, isExplicit: Bool? = nil,
        videoType: String? = nil, year: String? = nil, thumbnail: String? = nil
    ) {
        self.videoId = videoId
        self.title = title
        self.artists = artists
        self.album = album
        self.albumBrowseId = albumBrowseId
        self.durationS = durationS
        self.isExplicit = isExplicit
        self.videoType = videoType
        self.year = year
        self.thumbnail = thumbnail
    }

    public var artistName: String { artists.joined(separator: ", ") }

    /// The track as a search result: playable straight from YouTube Music.
    public var result: SearchResult {
        SearchResult(
            videoId: videoId, title: title, artists: artists, album: album, durationS: durationS,
            isExplicit: isExplicit, thumbnail: thumbnail, albumBrowseId: albumBrowseId,
            videoType: videoType, year: year)
    }

    /// The track as the engine gave it, to hand back.
    public var params: [String: Any] {
        var found: [String: Any] = ["video_id": videoId, "title": title, "artists": artists]
        if let album { found["album"] = album }
        if let albumBrowseId { found["album_browse_id"] = albumBrowseId }
        if let durationS { found["duration_s"] = Int(durationS) }
        if let isExplicit { found["is_explicit"] = isExplicit }
        if let videoType { found["video_type"] = videoType }
        if let year { found["year"] = year }
        if let thumbnail { found["thumbnail"] = thumbnail }
        return found
    }
}

/// A song as the playlist it came from names it (the engine's "ImportTrack").
public struct ImportTrack: Decodable, Hashable, Sendable {
    public let title: String
    public let artists: [String]
    public let album: String?
    public let durationS: Double?
    public let isExplicit: Bool?
    /// The YouTube track it already is, for a song from a YouTube playlist.
    public let candidate: ImportCandidate?
    /// The library's own song or video that it is, for a line of a file that names one (2026-12-30).
    public let trackId: String?

    public init(
        title: String, artists: [String] = [], album: String? = nil, durationS: Double? = nil,
        isExplicit: Bool? = nil, candidate: ImportCandidate? = nil, trackId: String? = nil
    ) {
        self.title = title
        self.artists = artists
        self.album = album
        self.durationS = durationS
        self.isExplicit = isExplicit
        self.candidate = candidate
        self.trackId = trackId
    }

    public var artistName: String { artists.joined(separator: ", ") }

    /// The song as `import.find` takes it.
    public var params: [String: Any] {
        var found: [String: Any] = ["title": title, "artists": artists]
        if let album { found["album"] = album }
        if let durationS { found["duration_s"] = Int(durationS) }
        if let isExplicit { found["is_explicit"] = isExplicit }
        if let candidate { found["candidate"] = candidate.params }
        if let trackId { found["track_id"] = trackId }
        return found
    }
}

/// `import.playlist`: a playlist read from where it lives.
public struct ImportedPlaylist: Decodable, Sendable {
    public let source: String
    public let name: String
    public let tracks: [ImportTrack]
    /// The playlist is longer than was read (Spotify: more than 3,000 songs).
    public let more: Bool?
    /// How many of its tracks couldn't be read just now, and aren't among `tracks` (SoundCloud's).
    public let unread: Int?
    /// A file that holds several playlists names them all; `tracks` are one's.
    public let playlists: [String]?
    /// Read to be played (`toPlay`) in a child's profile: what was left out of it, in the engine's words.
    public let kidsNote: String?
}

/// Which playlist to read, and from where (`import.playlist`'s params).
public enum ImportRequest: Equatable, Sendable {
    case youtube(link: String)
    case spotify(playlistId: String)
    /// A public Deezer playlist or album, by its link.
    case deezer(link: String)
    /// One of the owner's lists on Last.fm (`LastfmList`).
    case lastfm(list: String)
    /// A playlist saved as a file (an export from Amazon Music, the Music app's own
    /// export, Spotify's copy of your data). `playlist` chooses one of the playlists in a
    /// file that holds several.
    case file(path: String, playlist: String?)
    /// One of the owner's own playlists on the music service (Liked Music is "LM"), read
    /// with their sign-in (2026-12-23).
    case youtubeAccount(playlistId: String)
    /// A public Apple Music playlist or album, by its link (2026-12-23).
    case appleMusic(link: String)
    /// One of the Music app's playlists on this Mac, by its id (2026-12-23).
    case musicApp(playlistId: String)
    /// A SoundCloud playlist, album or EP, by its link (2026-12-23). Each track is a
    /// look-up of its own, so how far it has got is said as it reads (`token`).
    case soundcloud(link: String)

    /// What the engine says how far a SoundCloud playlist's reading has got by.
    public static let readingToken = "import-reading"  // a progress tag, not a secret: secrets-ok

    public var params: [String: String] {
        switch self {
        case .youtube(let link): return ["source": "youtube", "link": link]
        case .spotify(let id): return ["source": "spotify", "playlist_id": id]
        case .deezer(let link): return ["source": "deezer", "link": link]
        case .lastfm(let list): return ["source": "lastfm", "list": list]
        case .file(let path, let playlist):
            var asked = ["source": "file", "path": path]
            if let playlist { asked["playlist"] = playlist }
            return asked
        case .youtubeAccount(let id): return ["source": "youtube", "playlist_id": id]
        case .appleMusic(let link): return ["source": "apple_music", "link": link]
        case .musicApp(let id): return ["source": "music_app", "playlist_id": id]
        case .soundcloud(let link):
            return ["source": "soundcloud", "link": link, "token": Self.readingToken]
        }
    }

    /// The same, told apart by a token of its own: a reading that was stopped goes on a while in
    /// the engine, and how far that one has got isn't how far the next has.
    public func params(token: String) -> [String: String] {
        var asked = params
        if asked["token"] != nil { asked["token"] = token }
        return asked
    }
}

/// Where `import.playlists` lists the owner's playlists to choose from (2026-12-23).
public enum PlaylistLister: String, Sendable, CaseIterable {
    case spotify
    case musicApp = "music_app"
    /// The music service, with the owner's sign-in. The word is the engine's; never shown.
    case youtube
}

/// A folder of the owner's song files (the Music app's own, an old iTunes folder, a
/// friend's) read, each song looked for, and a plan made of copying them in: the engine's
/// `import.folder` job, as its `job.finished` says it (2026-12-23). Nothing is copied
/// until the plan is applied.
public struct FolderCopy: Equatable, Sendable {
    public var songs: Int
    public var unreadable: Int
    public var planId: String
    /// Songs found for certain: they come in with their official details, keeping the
    /// owner's own file's sound.
    public var found: Int
    /// The rest, which come in under their own names.
    public var ownNames: Int
    /// How many of those are listed under Not Identified Yet (one the owner has said is an only copy
    /// isn't).
    public var notIdentified: Int
    /// Songs the library has already, which are only linked to it.
    public var already: Int
    /// Files of a kind the library doesn't take (a WAV, an AIFF, a WebM).
    public var cantCome: Int
    public var megabytes: Double
    /// How much the library's drive has room for; nil if it can't say (2026-12-24).
    public var roomMegabytes: Double?

    public init(
        songs: Int = 0, unreadable: Int = 0, planId: String = "", found: Int = 0,
        ownNames: Int = 0, notIdentified: Int = 0, already: Int = 0, cantCome: Int = 0, megabytes: Double = 0,
        roomMegabytes: Double? = nil
    ) {
        self.roomMegabytes = roomMegabytes
        (self.songs, self.unreadable, self.planId) = (songs, unreadable, planId)
        (self.found, self.ownNames, self.already) = (found, ownNames, already)
        self.notIdentified = notIdentified
        (self.cantCome, self.megabytes) = (cantCome, megabytes)
    }

    /// From the job's summary; nil if it isn't one.
    public init?(summary: [String: Any]) {
        guard let planId = summary["plan_id"] as? String,
            let plan = summary["summary"] as? [String: Any]
        else { return nil }
        func count(_ value: Any?) -> Int { value as? Int ?? 0 }
        let skipped = plan["skipped"] as? [String: Any] ?? [:]
        let leftOut = count(summary["left_out"])  // AIFF and the like, never read (2026-12-25)
        self.init(
            songs: count(summary["songs"]) + leftOut, unreadable: count(summary["unreadable"]),
            planId: planId, found: count(plan["with_details"]),
            ownNames: count(plan["adopts"]) + count(plan["unconfirmed"]),
            notIdentified: count(plan["unconfirmed"]),
            // Those copied in when the folder was read before aren't in the plan (2026-12-25).
            already: count(plan["duplicates"]) + count(skipped["already_in_library"]) + count(summary["already"]),
            cantCome: count(plan["unsupported_format"]) + count(skipped["format_needs_a_download"])
                + leftOut,
            megabytes: (plan["disk_mb"] as? Double) ?? Double(count(plan["disk_mb"])),
            roomMegabytes: (summary["room_mb"] as? Double) ?? (summary["room_mb"] as? Int).map(Double.init))
    }

    /// Said before anything is copied, when the drive hasn't room for it all.
    public var wontFit: String? {
        guard let roomMegabytes, megabytes > roomMegabytes else { return nil }
        func gb(_ mb: Double) -> String {
            (mb / 1000).formatted(.number.precision(.fractionLength(0...1)))
        }
        return "They won't all fit: they take about \(gb(megabytes)) GB, and the drive your library "
            + "is on has room for \(gb(roomMegabytes)) GB. What fits is copied in, and the rest "
            + "waits until there's more room."
    }

    /// How many files the plan copies in.
    public var copies: Int { found + ownNames }

    /// "120 songs read: 96 found, which come in with their details and keep your files' own
    /// sound; 20 under their own names, to play now (18 of them in Not Identified Yet); 4 you have already."
    public var words: String {
        var parts: [String] = []
        if found > 0 {
            parts.append("\(found) found, which come in with their official details and keep "
                + "your files' own sound")
        }
        if ownNames > 0 {
            parts.append(
                "\(ownNames) under their own names, to play now"
                    + (notIdentified == 0 ? "" : notIdentified == ownNames
                        ? ", in Not Identified Yet" : " (\(notIdentified) of them in Not Identified Yet)"))
        }
        if already > 0 { parts.append("\(already) you have already") }
        if cantCome > 0 {
            parts.append(
                "\(cantCome) of a kind the library doesn't take (such as WAV or AIFF), left out")
        }
        if unreadable > 0 { parts.append("\(unreadable) that couldn't be read") }
        let read = "\(songs.formatted()) \(songs == 1 ? "song" : "songs") in the folder"
        return parts.isEmpty ? read + "." : read + ": " + parts.joined(separator: "; ") + "."
    }
}

/// How a folder of songs being copied in stands: the engine's `queue.copied` (2026-12-24:
/// nothing ever said how it ended, and a dozen songs could fail without a word).
public struct CopiedIn: Decodable, Equatable, Sendable {
    /// A song that couldn't be copied in, by its file's name, and why.
    public struct Problem: Decodable, Equatable, Identifiable, Sendable {
        public let jobId: Int
        public let name: String
        public let message: String?

        public init(jobId: Int, name: String, message: String? = nil) {
            (self.jobId, self.name, self.message) = (jobId, name, message)
        }

        public var id: Int { jobId }
        public var why: String { Wording.plain(message ?? "It couldn't be copied in.") }
    }

    public let batchId: String?
    public let copied: Int
    /// Still to come, or being copied now.
    public let waiting: Int
    /// What holds the ones still to come, in words, if something does.
    public let held: String?
    /// How many couldn't be copied in; `problems` names the first two hundred.
    public let failed: Int
    public let problems: [Problem]
    /// The folder they're copied from, while there's a song left to say it by.
    public let folder: String?

    public init(
        batchId: String?, copied: Int = 0, waiting: Int = 0, held: String? = nil, failed: Int = 0,
        problems: [Problem] = [], folder: String? = nil
    ) {
        (self.batchId, self.copied, self.waiting) = (batchId, copied, waiting)
        (self.held, self.failed, self.problems, self.folder) = (held, failed, problems, folder)
    }

    public var isOver: Bool { waiting == 0 }

    /// "12 of 300 copied into your library so far…", then "288 songs copied into your
    /// library · 12 couldn't be".
    public var words: String {
        func songs(_ n: Int) -> String { "\(n.formatted()) song\(n == 1 ? "" : "s")" }
        guard isOver else {
            var said = "\(copied.formatted()) of \((copied + waiting + failed).formatted()) copied into "
                + "your library so far, each showing up as it's copied. The folder itself isn't changed."
            if failed > 0 { said += " \(songs(failed)) couldn't be." }
            if let held { said += " " + Wording.plain(held) }
            return said
        }
        if copied == 0 {
            return failed == 0 ? "There's nothing left to copy in." : "\(songs(failed)) couldn't be copied in."
        }
        return "\(songs(copied)) copied into your library"
            + (failed > 0 ? " · \(failed.formatted()) couldn't be." : ".")
    }
}

/// The lists Last.fm keeps for a listener, as Import Playlists offers them (the
/// engine's "Last.fm list").
public enum LastfmList: String, CaseIterable, Identifiable, Sendable {
    case loved
    case top7day = "top_7day"
    case top1month = "top_1month"
    case top3month = "top_3month"
    case top6month = "top_6month"
    case top12month = "top_12month"
    case topOverall = "top_overall"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .loved: "Loved Tracks"
        case .top7day: "Most played: last 7 days"
        case .top1month: "Most played: last month"
        case .top3month: "Most played: last 3 months"
        case .top6month: "Most played: last 6 months"
        case .top12month: "Most played: last year"
        case .topOverall: "Most played: all time"
        }
    }
}

/// One of the signed-in Spotify account's playlists (`import.playlists`).
public struct SpotifyPlaylist: Decodable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let owner: String?
    public let total: Int?
    /// False for someone else's playlist that's only followed: Spotify lists it, but
    /// doesn't give its songs.
    public let readable: Bool

    public init(id: String, name: String, owner: String? = nil, total: Int? = nil, readable: Bool = true) {
        self.id = id
        self.name = name
        self.owner = owner
        self.total = total
        self.readable = readable
    }

    /// "Road Trip (80 songs)", and why it can't be read if it can't.
    public var label: String {
        var words = name
        if let total { words += " (\(total.formatted()) \(total == 1 ? "song" : "songs"))" }
        return readable ? words : words + ": someone else's, so Spotify won't give its songs"
    }
}

public struct SpotifyPlaylistsAnswer: Decodable, Sendable {
    public let playlists: [SpotifyPlaylist]
}

/// `account.status`: which services are set up and signed in to. Never a token.
public struct AccountStatus: Decodable, Equatable, Sendable {
    public struct Spotify: Decodable, Equatable, Sendable {
        /// The owner's own Spotify app's Client ID, once they've given it.
        public let clientId: String?
        public let signedIn: Bool
        public let name: String?
        /// What that app must have registered as its Redirect URI.
        public let redirectUri: String

        public init(clientId: String? = nil, signedIn: Bool = false, name: String? = nil, redirectUri: String = "") {
            self.clientId = clientId
            self.signedIn = signedIn
            self.name = name
            self.redirectUri = redirectUri
        }
    }

    /// Last.fm, which has no sign-in: a username and the owner's own API key. The key
    /// itself is never given out, only whether one is saved.
    public struct Lastfm: Decodable, Equatable, Sendable {
        public let user: String?
        public let hasKey: Bool
        public let connected: Bool

        public init(user: String? = nil, hasKey: Bool = false, connected: Bool = false) {
            self.user = user
            self.hasKey = hasKey
            self.connected = connected
        }
    }

    /// The owner's sign-in to the music service (2026-12-07 for Premium's 256 kbps songs; any
    /// account's since 2026-12-26: `DownloadSignIn`): it stays in the browser they signed in
    /// with, and the engine keeps only which browser that is and what its last check found.
    /// Nothing of the sign-in itself is ever here.
    public struct MusicService: Decodable, Equatable, Sendable {
        public struct Browser: Decodable, Equatable, Sendable, Identifiable {
            public let id: String
            public let name: String

            public init(id: String, name: String) {
                self.id = id
                self.name = name
            }
        }

        public let signedIn: Bool
        /// Its id, one of `browsers`'.
        public let browser: String?
        /// What the last check found: Premium, or nil when it couldn't tell.
        public let premium: Bool?
        /// Whether the last check could use it at all. Nil from one made before 2026-12-26.
        public let works: Bool?
        public let checkedAt: String?
        /// The browsers it can be read from, in the order to offer them.
        public let browsers: [Browser]

        public init(
            signedIn: Bool = false, browser: String? = nil, premium: Bool? = nil,
            works: Bool? = nil, checkedAt: String? = nil, browsers: [Browser] = []
        ) {
            self.signedIn = signedIn
            self.browser = browser
            self.premium = premium
            self.works = works
            self.checkedAt = checkedAt
            self.browsers = browsers
        }

        /// What the browser it's read from is called.
        public var browserName: String? {
            guard let browser else { return nil }
            return browsers.first { $0.id == browser }?.name ?? browser.capitalized
        }
    }

    public let spotify: Spotify
    /// Nil from an engine older than Last.fm.
    public let lastfm: Lastfm?
    /// The engine's word is "youtube"; never shown. Nil from an engine older than it.
    public let youtube: MusicService?

    public init(spotify: Spotify = Spotify(), lastfm: Lastfm? = nil, youtube: MusicService? = nil) {
        self.spotify = spotify
        self.lastfm = lastfm
        self.youtube = youtube
    }
}

/// `account.sign_in`: the address to open in the browser.
public struct SignInAnswer: Decodable, Sendable {
    public let authorizeUrl: String

    /// The address, if it really is Spotify's own sign-in page over https: nothing else
    /// is ever opened for a sign-in.
    public var spotifyPage: URL? {
        guard let url = URL(string: authorizeUrl), url.scheme == "https",
            url.host == "accounts.spotify.com"
        else { return nil }
        return url
    }
}

/// What one imported song is to the owner (`import.find`).
public struct ImportFound: Decodable, Hashable, Sendable {
    public enum State: String, Sendable {
        case owned, queued, found, unsure
        case notFound = "not_found"
    }

    public let state: String
    public let candidate: ImportCandidate?
    public let trackId: String?
    public let why: String?
    public let unread: Bool?

    public init(
        state: State, candidate: ImportCandidate? = nil, trackId: String? = nil, why: String? = nil,
        unread: Bool? = nil
    ) {
        self.unread = unread
        self.state = state.rawValue
        self.candidate = candidate
        self.trackId = trackId
        self.why = why
    }

    /// The state as the app knows it; one it doesn't know reads as not found.
    public var kind: State { State(rawValue: state) ?? .notFound }

    /// It couldn't be looked for just now, which is told from one nobody has (2026-12-28). By the
    /// engine's own mark: a song with no clean version, in a child's profile, has a `why` too.
    public var isUnread: Bool { kind == .notFound && unread == true }

    /// The answer a progress note carries: the song that has just been looked for.
    public static func told(in params: [String: Any]) -> ImportFound? {
        guard let given = params["found"], JSONSerialization.isValidJSONObject(given),
            let data = try? JSONSerialization.data(withJSONObject: given)
        else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(ImportFound.self, from: data)
    }
}

public struct ImportFindAnswer: Decodable, Sendable {
    public let found: [ImportFound]
}

/// One line of an import: the song as its playlist names it, and what was found for it
/// (nil until it has been looked for).
public struct ImportRow: Identifiable, Hashable, Sendable {
    public let id: Int  // its place in the playlist
    public let track: ImportTrack
    public var found: ImportFound?

    public init(id: Int, track: ImportTrack, found: ImportFound? = nil) {
        self.id = id
        self.track = track
        self.found = found
    }
}

/// The sums and the words of an import: what's the owner's already, what will download.
public enum Imports {
    /// How many songs `import.find` is asked about at a time.
    public static let atOnce = 50

    /// The song just looked for, put on its line: the `done`th of those asked about, whose lines are
    /// `places`. Until 2026-12-25 the lines waited for all fifty, two minutes or more, so
    /// Stop kept nothing of them though it said it had.
    public static func put(_ found: ImportFound?, done: Int, of places: [Int], in rows: inout [ImportRow]) {
        guard let found, places.indices.contains(done - 1), rows.indices.contains(places[done - 1])
        else { return }
        rows[places[done - 1]].found = found
    }

    /// Whether this could be a Last.fm API key: 32 hexadecimal digits.
    public static func looksLikeLastfmKey(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count == 32 && trimmed.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    /// Whether this could be a Spotify Client ID: 32 letters and digits.
    public static func looksLikeSpotifyClientId(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count == 32 && trimmed.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    public struct Counts: Equatable, Sendable {
        public var owned = 0
        public var queued = 0
        public var found = 0
        public var unsure = 0
        public var notFound = 0
        public var unread = 0  // couldn't be looked for just now
        public var waiting = 0  // not looked for yet
    }

    /// Whether Carry On looks for the rest now: not while a download is being put in the queue
    /// (2026-12-25: Stop, pressed after it, left the download's spinner and its button off for good).
    public static func canCarryOn(_ rows: [ImportRow], ready: Bool, downloading: Bool) -> Bool {
        ready && !downloading && rows.contains { $0.found == nil || $0.found?.isUnread == true }
    }

    /// The lines still to be looked for, in the order they are: those that couldn't be before (`later`)
    /// after the ones never looked for. Several in a row that can't be stop the finding, so in front
    /// they'd keep the rest from ever being looked for.
    public static func stillToFind(_ rows: [ImportRow], later: Set<Int>) -> [Int] {
        let waiting = rows.indices.filter { rows[$0].found == nil }
        return waiting.filter { !later.contains($0) } + waiting.filter(later.contains)
    }

    public static func counts(_ rows: [ImportRow]) -> Counts {
        var counts = Counts()
        for row in rows {
            switch row.found?.kind {
            case .owned: counts.owned += 1
            case .queued: counts.queued += 1
            case .found: counts.found += 1
            case .unsure: counts.unsure += 1
            case .notFound where row.found?.isUnread == true: counts.unread += 1
            case .notFound: counts.notFound += 1
            case nil: counts.waiting += 1
            }
        }
        return counts
    }

    /// The tracks to download: every certain one, and the unsure ones the owner
    /// ticked. Each YouTube track once, in the playlist's order.
    public static func toDownload(_ rows: [ImportRow], ticked: Set<Int>) -> [ImportCandidate] {
        var seen = Set<String>()
        return rows.compactMap { row -> ImportCandidate? in
            guard let found = row.found, let candidate = found.candidate else { return nil }
            guard found.kind == .found || (found.kind == .unsure && ticked.contains(row.id))
            else { return nil }
            return seen.insert(candidate.videoId).inserted ? candidate : nil
        }
    }

    /// The songs already on their way (in the download queue before this import), each
    /// once: they join the playlist when they arrive (`playlist.add_arriving`, 2026-12-23;
    /// until then they never did).
    public static func onTheirWay(_ rows: [ImportRow]) -> [String] {
        var seen = Set<String>()
        return rows.compactMap { row -> String? in
            guard row.found?.kind == .queued, let id = row.found?.candidate?.videoId else {
                return nil
            }
            return seen.insert(id).inserted ? id : nil
        }
    }

    /// Said when some of a playlist's tracks couldn't be read (SoundCloud asks for each by itself:
    /// 2026-12-30, those it refused were left out and what was left was counted as all of it).
    public static func unreadNote(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return count == 1
            ? "One of its tracks couldn't be read just now, and isn't in this list. Read the playlist again to look for it."
            : "\(count) of its tracks couldn't be read just now, and aren't in this list. Read the playlist again to look for them."
    }

    /// The owner's playlist that an import of this name goes into, if they have one: the same name,
    /// in capitals or not.
    public static func playlist(named name: String, in playlists: [Playlist]) -> Playlist? {
        playlists.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    /// Said before the button is pressed, when the import goes into a playlist that's there already
    /// (2026-12-30: a friend's "Summer" was mixed into the owner's own, and the page said it "makes" one).
    public static func joinsNote(_ playlist: Playlist) -> String {
        let songs = playlist.trackIds.count
        let has = songs == 0 ? "with nothing in it" : songs == 1 ? "with 1 song" : "with \(songs) songs"
        return "You already have a playlist called \"\(playlist.name)\", \(has): these join it."
    }

    /// The owner's own copies of the playlist's songs, each once, in the playlist's
    /// order: they go into the new playlist straight away.
    public static func ownedIds(_ rows: [ImportRow]) -> [String] {
        var seen = Set<String>()
        return rows.compactMap { row -> String? in
            guard row.found?.kind == .owned, let id = row.found?.trackId else { return nil }
            return seen.insert(id).inserted ? id : nil
        }
    }

    /// "212 songs: 20 in your library, 180 to download, 8 not sure, 4 not found".
    public static func summary(_ counts: Counts, ticked: Int = 0) -> String {
        let total =
            counts.owned + counts.queued + counts.found + counts.unsure + counts.notFound
            + counts.unread + counts.waiting
        var parts: [String] = []
        if counts.owned > 0 { parts.append("\(counts.owned) in your library") }
        if counts.found + ticked > 0 { parts.append("\(counts.found + ticked) to download") }
        if counts.queued > 0 { parts.append("\(counts.queued) already on the way") }
        if counts.unsure - ticked > 0 { parts.append("\(counts.unsure - ticked) not sure") }
        if counts.notFound > 0 { parts.append("\(counts.notFound) not found") }
        if counts.unread > 0 { parts.append("\(counts.unread) couldn't be looked for just now") }
        let songs = "\(total) \(total == 1 ? "song" : "songs")"
        return parts.isEmpty ? songs : songs + ": " + parts.joined(separator: ", ")
    }

    /// What the owner is told when an import has nothing new to download: the songs they
    /// had are in the playlist, and those already on their way join it as they arrive.
    public static func nothingToDownloadNote(playlist: String, owned: Int, onTheirWay: Int)
        -> String
    {
        guard owned > 0 || onTheirWay > 0 else { return "There was nothing to download." }
        var parts: [String] = []
        if owned > 0 {
            parts.append(
                "Your playlist \"\(playlist)\" has the \(owned) \(owned == 1 ? "song" : "songs") "
                    + "you already had.")
        }
        if onTheirWay > 0 {
            let they = onTheirWay == 1
                ? "1 song that was already on the way joins"
                : "\(onTheirWay) songs that were already on the way join"
            parts.append(
                (owned > 0 ? "" : "Your playlist \"\(playlist)\" is made. ")
                    + "\(they) it as \(onTheirWay == 1 ? "it arrives" : "they arrive").")
        }
        return parts.joined(separator: " ") + " Nothing needed downloading."
    }

    /// What the owner is told once an import's downloads are queued. `allowance` is how
    /// many more downloads the daily limit has room for (before these).
    /// `onTheirWay`: songs that were already on their way, which join it as well.
    public static func startedNote(
        _ count: Int, playlist: String, owned: Int, minutes: Int, allowance: Int, limit: Int,
        onTheirWay: Int = 0
    ) -> String {
        var note = "\(count) \(count == 1 ? "song is" : "songs are") on the way, and "
            + "\(count == 1 ? "joins" : "join") your playlist \"\(playlist)\" as "
            + "\(count == 1 ? "it arrives" : "they arrive")"
        note += owned > 0
            ? " (\(owned) you already had \(owned == 1 ? "is" : "are") in it now). " : ". "
        if onTheirWay > 0 {
            note += "\(onTheirWay) that \(onTheirWay == 1 ? "was" : "were") already on the way "
                + "\(onTheirWay == 1 ? "joins" : "join") it too. "
        }
        let now = min(count, max(allowance, 0))
        if now == count {
            note += "It takes \(roughTime(minutes: minutes)), paced so the service doesn't refuse "
                + "this Mac."
        } else if now == 0 {
            note += "Your limit of \(limit) downloads in 24 hours is used up for now, so they "
                + "start by themselves as it frees up."
        } else {
            note += "Your limit of \(limit) downloads in 24 hours has room for \(now) now; the "
                + "other \(count - now) start by themselves as it frees up."
        }
        return note + " Leave Bear Media open: the Mac stays awake while they download."
    }
}
