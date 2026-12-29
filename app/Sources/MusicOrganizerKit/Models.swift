import Foundation

/// One song in the library, as the engine's `library.tracks` describes it
/// (docs/ENGINE_API.md → Track). Paths are relative to the library root.
public struct Track: Decodable, Identifiable, Hashable, Sendable {
    public enum Lyrics: String, Decodable, Sendable {
        case synced, plain, none
    }

    public let trackId: String?
    public let path: String
    public let title: String
    public let artist: String?
    public let albumArtist: String?
    public let album: String?
    public let year: Int?
    public let track: Int?
    public let disc: Int?
    public let genre: String?
    public let durationS: Double?
    public let explicit: Bool
    public let onlyCopy: Bool
    /// Where the audio came from: "rip_copy", "youtube_music"…
    public let source: String?
    /// The YouTube video this song came from, if it came from one.
    public let sourceId: String?
    public let match: String?
    /// When the song came into the library (ISO time, so text order is time order).
    public let acquired: String?
    public let format: String?
    public let bitrateKbps: Int?
    public let cover: String?
    public let embeddedCover: Bool
    public let lyrics: Lyrics
    /// A picture on the web: only for a song played from YouTube Music, not in the library.
    public let artUrl: String?
    /// A saved video (`Music/Videos/…mp4`), and the height of its picture in lines.
    public let video: Bool?
    public let height: Int?

    public var id: String { path }
    /// Set for a song played straight from YouTube Music: its path is "yt:<videoId>".
    public var videoId: String? { path.hasPrefix("yt:") ? String(path.dropFirst(3)) : nil }
    /// Where this song's file is, in the library at `root`. Nil for a song played
    /// straight from the music service: it has no file.
    public func file(in root: URL?) -> URL? {
        guard let root, videoId == nil else { return nil }
        return root.appendingPathComponent(path, isDirectory: false)
    }
    public var artistName: String { artist ?? albumArtist ?? "Unknown Artist" }
    public var albumName: String { album ?? "" }
    /// The folder the file is in: one folder is one album.
    public var folder: String {
        path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
    }
    /// The same song, whatever has been changed about it since (its names, its file's place).
    public func isSameSong(as other: Track) -> Bool {
        if let trackId, let otherId = other.trackId { return trackId == otherId }
        return path == other.path
    }
    public var hasCover: Bool { cover != nil || embeddedCover || artUrl != nil }
    /// Copied in under its own name, still waiting to be identified.
    public var isUnconfirmed: Bool { match == "unconfirmed" }
    /// Downloaded from YouTube Music because the owner asked for it (no rip behind it).
    public var isDownload: Bool { (source == "youtube_music" || source == "soundcloud") && match == nil }
    /// A video saved in the library: it plays with its picture, and has its own list.
    public var isVideo: Bool { video == true }

    public init(
        path: String, title: String, artist: String? = nil, albumArtist: String? = nil,
        album: String? = nil, year: Int? = nil, track: Int? = nil, disc: Int? = nil,
        genre: String? = nil, durationS: Double? = nil, explicit: Bool = false,
        onlyCopy: Bool = false, match: String? = nil, format: String? = nil,
        bitrateKbps: Int? = nil, cover: String? = nil, embeddedCover: Bool = false,
        lyrics: Lyrics = .none, trackId: String? = nil, acquired: String? = nil,
        sourceId: String? = nil, artUrl: String? = nil, source: String? = nil,
        video: Bool? = nil, height: Int? = nil
    ) {
        self.trackId = trackId
        self.path = path
        self.title = title
        self.artist = artist
        self.albumArtist = albumArtist
        self.album = album
        self.year = year
        self.track = track
        self.disc = disc
        self.genre = genre
        self.durationS = durationS
        self.explicit = explicit
        self.onlyCopy = onlyCopy
        self.match = match
        self.acquired = acquired
        self.sourceId = sourceId
        self.source = source
        self.artUrl = artUrl
        self.video = video
        self.height = height
        self.format = format
        self.bitrateKbps = bitrateKbps
        self.cover = cover
        self.embeddedCover = embeddedCover
        self.lyrics = lyrics
    }
}

public struct TrackList: Decodable, Sendable {
    public let root: String
    public let tracks: [Track]
}

public struct TrackLyrics: Decodable, Sendable {
    public let synced: String?
    public let plain: String?
    /// How the lyrics were timed, when it was worked out from the sound ("audio", "captions",
    /// "caption_text", "lrclib"; "heard"): a timing the library's own files don't have.
    public let how: String?
    /// From `lyrics.for_video` only: one plain line about how it went, when there's
    /// something to say (the day's downloads are used up, say).
    public let note: String?
    /// From `lyrics.find` only: false when somewhere that may have them couldn't be asked.
    public let complete: Bool?

    /// Nothing came, and that isn't because there's nothing.
    public var couldntBeAsked: Bool { complete == false && synced == nil && plain == nil }

    /// The lyrics as the song's files have them, for Edit Details: a timing worked out by ear is
    /// kept apart from them (`library.lyrics` gives it since 2026-12-23), and saving the sheet
    /// isn't to write it in with a word put right.
    public var saved: String { (how == nil ? synced : nil) ?? plain ?? "" }

    /// What Edit Details puts in its box. A song with no lyrics of its own has the ones it's shown with
    /// (`found`), so that wrong ones can be taken away (2026-12-29: the box was empty, "Empty the box to
    /// remove the lyrics" under it, and they were back at every play): the ones timed by ear, which the
    /// engine keeps, or `shown`, looked up as it played since the app opened.
    public func toEdit(shown: [LyricLine]) -> (text: String, found: Bool) {
        guard saved.isEmpty else { return (saved, false) }
        if let synced, !synced.isEmpty { return (synced, true) }
        return (LRC.text(of: shown.map { (time: $0.time, text: $0.text) }), !shown.isEmpty)
    }
}

/// Looking a song's lyrics up by its names (`lyrics.find`), and what's said of it.
public enum LyricsLookUp {
    /// What's asked. For a song in the library, which song it is: the engine knows how long its official
    /// track is, and the file may be another cut of it (2026-12-29: the file's own length was sent as the
    /// track's, and Karaoke saved the album's timing with a rip of the music video).
    public static func asked(
        title: String, artist: String, album: String, length: Double?, for track: Track
    ) -> [String: Any] {
        var asked: [String: Any] = ["title": title]
        if !artist.isEmpty { asked["artist"] = artist }
        if !album.isEmpty { asked["album"] = album }
        if let length { asked["duration_s"] = length }
        if track.trackId != nil, track.videoId == nil, !track.isVideo {
            asked["path"] = track.path
        } else if let videoId = track.sourceId {
            asked["video_id"] = videoId
        }
        return asked
    }

    /// Under the song's name once Karaoke has found nothing that's timed. `shown`: words are up already.
    public static func nothingTimed(shown: Bool) -> String {
        shown
            ? "Only the plain lyrics it has already were found; nothing timed."
            : "No lyrics were found for this song."
    }
}

/// What Karaoke costs. Lining lyrics up with a video fetches the video's whole sound
/// from YouTube, which counts as a download; and the song's too, unless the song is a
/// file in the library (or the video is a saved one, whose sound is read from its file).
public enum KaraokeCost {
    public static func downloads(songIsAFile: Bool) -> Int { songIsAFile ? 1 : 2 }

    /// "Uses 1 download from your daily limit."
    public static func words(songIsAFile: Bool) -> String {
        songIsAFile
            ? "Uses 1 download from your daily limit."
            : "Uses 2 downloads from your daily limit: the song's sound and the video's."
    }
}

/// One result of a YouTube Music search (the engine's Candidate).
public struct SearchResult: Codable, Identifiable, Hashable, Sendable {
    public let videoId: String
    public let title: String
    public let artists: [String]
    public let album: String?
    public let durationS: Double?
    public let isExplicit: Bool?
    public let thumbnail: String?
    /// How often it's been played on YouTube Music, as it writes it ("497M").
    public let plays: String?
    /// Kept only to be handed back with a download (`candidate`).
    public let albumBrowseId: String?
    public let videoType: String?
    public let year: String?

    public init(
        videoId: String, title: String, artists: [String], album: String? = nil,
        durationS: Double? = nil, isExplicit: Bool? = nil, thumbnail: String? = nil,
        plays: String? = nil, albumBrowseId: String? = nil, videoType: String? = nil,
        year: String? = nil
    ) {
        self.albumBrowseId = albumBrowseId
        self.videoType = videoType
        self.year = year
        self.videoId = videoId
        self.title = title
        self.artists = artists
        self.album = album
        self.durationS = durationS
        self.isExplicit = isExplicit
        self.thumbnail = thumbnail
        self.plays = plays
    }

    public var id: String { videoId }

    /// Found on SoundCloud, not on the music service (2026-10-12): its id is "sc:" and
    /// SoundCloud's own number, and the engine takes it wherever it takes a video's id.
    public var isSoundCloud: Bool { videoId.hasPrefix("sc:") }

    /// The song as the engine found it, to hand back when it's downloaded: it isn't looked up a
    /// second time, and Download answers at once (2026-12-24). Nil for one the engine never gave
    /// as a song (a channel's video, a song kept in the queue from before): it looks that up.
    public var candidate: [String: Any]? {
        guard videoType != nil || isSoundCloud else { return nil }
        return ImportCandidate(
            videoId: videoId, title: title, artists: artists, album: album,
            albumBrowseId: albumBrowseId, durationS: durationS, isExplicit: isExplicit,
            videoType: videoType, year: year, thumbnail: thumbnail
        ).params
    }

    /// The result as a song the player can play, straight from YouTube Music.
    public var track: Track {
        Track(
            path: "yt:\(videoId)", title: title,
            artist: artists.isEmpty ? nil : artists.joined(separator: ", "), album: album,
            durationS: durationS, explicit: isExplicit ?? false, sourceId: videoId,
            artUrl: thumbnail)
    }
}

public struct SearchAnswer: Decodable, Sendable {
    public let results: [SearchResult]
    /// In a child's profile: what was left out of the results, in the engine's words
    /// ("No clean version was found for: …"). Nil when nothing was, and for anyone else.
    public let kidsNote: String?
    /// There may be more to ask for (2026-12-28; an engine from before doesn't say).
    public let more: Bool?
}

public struct StreamAnswer: Decodable, Sendable {
    public let url: String
    public let httpHeaders: [String: String]
    public let durationS: Double?
    /// The song's thumbs-up count on YouTube, when YouTube shows one.
    public let likes: Int?
}

/// A Play Options setting switched on a page (lyrics off with the button by the volume
/// slider, say) is switched only for now: the setting itself stays as chosen in
/// Settings, and the page goes back to it after a while. This is how long that while
/// can be, and how it's said.
public enum PageChanges {
    /// The key the choice is saved under: minutes, or 0 for "until the app is next opened".
    public static let key = "pageChangesLastMinutes"
    public static let standard = 30
    public static let options = [5, 30, 60, 0]

    /// "5 minutes", "1 hour", "Until the app is next opened": a choice in Settings.
    public static func label(_ minutes: Int) -> String {
        minutes <= 0 ? "Until the app is next opened" : time(minutes)
    }

    /// "in 30 minutes", "when the app is next opened": when a page goes back.
    public static func goesBack(_ minutes: Int) -> String {
        minutes <= 0 ? "when the app is next opened" : "in \(time(minutes))"
    }

    private static func time(_ minutes: Int) -> String {
        if minutes % 60 == 0 {
            let hours = minutes / 60
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    /// What a page shows: the change made on it for now, or else the setting.
    public static func shown(_ change: Bool?, setting: Bool) -> Bool { change ?? setting }
}

/// A sound output that holds sound for a long time before it's heard. An AirPlay device
/// holds two seconds; the Mac's speakers, headphones and wired outputs hold a fraction
/// of one. Pause goes by it: it mutes one for a moment so the song stops at once (the app's
/// `PauseSilence`).
public enum LongDelayOutput {
    /// An output counts as one from this many seconds of delay.
    public static let threshold = 1.0

    /// Whether an output with this delay is one. With no delay known, it isn't.
    public static func isOne(delay: Double?) -> Bool {
        guard let delay else { return false }
        return delay >= threshold
    }

    /// How long the output stays muted after Pause, in seconds: until the sound that had
    /// already been sent has run out, and a little over.
    public static func silenceAfterPause(delay: Double) -> Double { delay + 0.2 }
}

/// What the big player's switch says: the song with its cover, or its video.
public enum PagePicture: String, CaseIterable, Sendable {
    case song, video

    public var label: String {
        switch self {
        case .song: "Song"
        case .video: "Video"
        }
    }

    /// What's drawn where the cover would be, on the page and on the whole screen alike: a
    /// video once its picture is ready (until then, the cover).
    public static func showing(videoReady: Bool) -> PagePicture { videoReady ? .video : .song }

    /// A video can be given the whole screen. A cover can't.
    public var canFillTheScreen: Bool { self == .video }
}

/// A big count as YouTube writes them: 950, 5.2K, 900K, 1.3M, 2.1B.
public enum CompactCount {
    public static func text(_ count: Int) -> String {
        let steps: [(Double, String)] = [(1e9, "B"), (1e6, "M"), (1e3, "K")]
        let number = Double(max(count, 0))
        for (index, (size, letter)) in steps.enumerated() {
            guard number >= size else { continue }
            let amount = number / size
            // "999.6K" would round to "1000K": that's "1M".
            if amount >= 999.5, index > 0 { return "1" + steps[index - 1].1 }
            if amount >= 9.95 { return "\(Int(amount.rounded()))\(letter)" }
            let tenths = (amount * 10).rounded() / 10
            return tenths == tenths.rounded()
                ? "\(Int(tenths))\(letter)" : String(format: "%.1f%@", tenths, letter)
        }
        return "\(Int(number))"
    }
}

/// `settings.get`: the engine's own settings that the app shows.
public struct EngineSettings: Decodable, Equatable, Sendable {
    public let dailyCap: Int
    public let dailyCapDefault: Int
    public let dailyCapMax: Int
    /// Where kept movies and kept videos go (outside the library), and the usual places.
    /// Nil from an engine that doesn't say.
    public let moviesFolder: String?
    public let videosFolder: String?
    public let moviesFolderDefault: String?
    public let videosFolderDefault: String?
    /// How fast a torrent sends on what it has fetched: "max", "5", "3", "1" (megabytes
    /// a second) or "none". Nil from an engine that doesn't say.
    public let torrentUpload: String?
    /// The quality new songs are downloaded at: "128", or "256" with the music service's
    /// Premium sign-in (2026-12-07), and the choices. Nil from an engine that doesn't say.
    public let songQuality: String?
    public let songQualities: [String]?

    /// The choices, in Settings' order, with what each is called there.
    public static let torrentUploads: [(value: String, name: String)] = [
        ("max", "Max"), ("5", "5 MB/s"), ("3", "3 MB/s"), ("1", "1 MB/s"), ("none", "None"),
    ]
    /// The engine's word for sending nothing on once a film is all here.
    public static let torrentUploadNone = "none"
    /// The speeds to give back at, for the picker: "none" is the switch under it
    /// (the owner, 2026-10-12: "once completed download, move upload speed to 0").
    public static var torrentUploadSpeeds: [(value: String, name: String)] {
        torrentUploads.filter { $0.value != torrentUploadNone }
    }
    /// Where the app keeps the speed last chosen, so that switching "0 once complete"
    /// off again goes back to it.
    public static let torrentUploadSpeedKey = "torrentUploadSpeed"

    /// What the picker shows: the engine's choice, or while that's "none" (the switch is
    /// on) the speed last chosen, or Max if none ever was.
    public static func torrentUploadSpeed(engine: String?, remembered: String?) -> String {
        let speeds = torrentUploadSpeeds.map(\.value)
        if let engine, speeds.contains(engine) { return engine }
        if let remembered, speeds.contains(remembered) { return remembered }
        return "max"
    }
}

public struct PlanAnswer: Decodable, Sendable {
    public struct Summary: Decodable, Sendable {
        public let operations: Int
        public let skipped: [String: Int]?
        /// For a plan of downloads: how many, roughly how long the queue will take, and
        /// how many days the daily limit spreads them over.
        public let downloads: Int?
        public let estMinutes: Int?
        public let days: Int?
        /// For a playlist copied in from another profile: how many of its songs this
        /// library already had, so weren't copied again.
        public let alreadyHere: Int?
        /// And how many had gone from that profile's library since the playlist was copied.
        public let gone: Int?
        /// For the 256 swap (2026-12-07): the songs that may be kept as they are (the
        /// owner's own files: a real high-quality one is), and those left out: at 256
        /// already, in a swap still going, a copy whose match isn't confirmed, a song with
        /// no track to swap to.
        public let toCheck: Int?
        public let already: Int?
        public let inQueue: Int?
        public let unconfirmed: Int?
        public let noTrack: Int?
        /// About how much room it takes. **A decimal** ("3.1" for one song): read as a whole
        /// number from 7 to 21 December 2026, no plan of a download could be read, and none
        /// was started.
        public let diskMb: Double?

        /// A download with nothing to do: why, for its button (2026-12-28: it was the engine's own
        /// word, "Nothing to do (not on youtube music).").
        public var nothingToDo: String {
            guard let why = skipped?.keys.sorted().first else { return "There's nothing to do." }
            switch why {
            case "not_on_youtube_music": return "The music service doesn't have it any more."
            case "not_on_soundcloud": return "SoundCloud doesn't have it any more."
            case "already_in_library": return "It's in your library already."
            case "already_in_library_as_a_song": return "It's in your library already, as a song."
            case "already_in_library_as_a_video": return "It's in your library already, as a video."
            case "already_downloaded": return "It's downloaded already: it's under Videos → Channel."
            default: return "There's nothing to do (\(why.replacingOccurrences(of: "_", with: " ")))."
            }
        }
    }
    public let planId: String
    public let summary: Summary
}

public struct BatchAnswer: Decodable, Sendable {
    public let batchId: String
}

/// `library.removed`: a download deleted from the library whose file was kept (set aside
/// in the library's `_Replaced` folder). The list is a log: one that was put back stays.
public struct RemovedSong: Decodable, Identifiable, Equatable, Sendable {
    public let batchId: String
    public let opId: Int
    public let title: String
    public let artist: String?
    /// Where it was in the library, and where its file was set aside.
    public let path: String
    public let keptAt: String?
    public let removedAt: String
    /// `kept` (it can be put back), `restored` (it has been), `missing` (its file is no
    /// longer where it was set aside).
    public let state: String
    public let restoredAt: String?
    /// How many songs were deleted in the same go: putting one back puts them all back.
    public let together: Int
    public let video: Bool

    public var id: String { "\(batchId)/\(opId)" }
    public var canPutBack: Bool { state == "kept" }

    public init(
        batchId: String, opId: Int = 1, title: String, artist: String? = nil, path: String = "",
        keptAt: String? = nil, removedAt: String = "", state: String = "kept",
        restoredAt: String? = nil, together: Int = 1, video: Bool = false
    ) {
        self.batchId = batchId
        self.opId = opId
        self.title = title
        self.artist = artist
        self.path = path
        self.keptAt = keptAt
        self.removedAt = removedAt
        self.state = state
        self.restoredAt = restoredAt
        self.together = together
        self.video = video
    }

    /// The line under the title: who it's by, and the day it was deleted. `day` writes
    /// one of the engine's times as a day, the way the owner reads it.
    public func detail(day: (String) -> String) -> String {
        var parts: [String] = []
        if let artist, !artist.isEmpty { parts.append(artist) }
        if video { parts.append("video") }
        let when = day(removedAt)
        parts.append(when.isEmpty ? "deleted from your library" : "deleted \(when)")
        return parts.joined(separator: " · ")
    }

    /// What stands where the Undo button was, once there's nothing to undo.
    public func outcome(day: (String) -> String) -> String? {
        switch state {
        case "kept": return nil
        case "restored":
            let when = restoredAt.map(day) ?? ""
            return when.isEmpty ? "Put back" : "Put back \(when)"
        default: return "Its file is no longer kept"
        }
    }
}

public struct RemovedAnswer: Decodable, Sendable {
    public let removed: [RemovedSong]
}

/// `library.set_aside`: how much room the files kept in the library's `_Replaced` folder take
/// (Settings → Downloads, 2026-12-25). Only said: nothing clears it but the owner, by hand.
public struct SetAside: Decodable, Equatable, Sendable {
    public let files: Int
    public let bytes: Int64

    /// "3.2 GB, 1,204 files"; nil with none, when there's nothing to say.
    public var words: String? {
        guard files > 0 else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "\(size), \(files.formatted()) \(files == 1 ? "file" : "files")"
    }
}

public struct JobsAnswer: Decodable, Sendable {
    public struct Job: Decodable, Sendable {
        public let state: String
        public let reason: String?
        public let message: String?

        public init(state: String, reason: String? = nil, message: String? = nil) {
            self.state = state
            self.reason = reason
            self.message = message
        }

        public var isOver: Bool { state != "queued" && state != "running" }
        public var worked: Bool { state == "done" }

        /// Why it didn't work, in words.
        public var why: String { message ?? reason?.replacingOccurrences(of: "_", with: " ") ?? "It didn't work." }
    }
    public let jobs: [Job]

    /// What's said when a deletion didn't go: of several, how many (2026-12-28: of twenty songs to delete,
    /// the first that couldn't be was named, and nothing was said of the rest).
    public static func notDeleted(_ count: Int, of all: Int, why: String) -> String {
        guard all > 1 else { return why }
        let some =
            count >= all ? "None of the \(all) songs could be deleted, and they're"
            : "\(count) of the \(all) songs couldn't be deleted, and \(count == 1 ? "it's" : "they're")"
        return "\(some) still in your library. \(why)"
    }
}

public struct PlayCount: Decodable, Equatable, Sendable {
    public let count: Int
    public let lastPlayed: String?

    public init(count: Int, lastPlayed: String? = nil) {
        self.count = count
        self.lastPlayed = lastPlayed
    }
}

/// `listening.listened`: a song's listening time after more was added, in seconds.
public struct ListenedTotal: Decodable, Sendable {
    public let seconds: Double
}

/// How long the song that's playing has really been playing, worked out from where the
/// player says it is in the song.
///
/// The player says its place a few times a second. A small step forward is time that
/// was played, and counts. Anything else is the song being moved through (a jump along
/// the bar, back to the start), and doesn't: listening time is time spent listening,
/// not the length of what was passed over.
public struct PlayedTime: Sendable {
    /// A step longer than this many seconds isn't playing: the player was moved.
    public static let longestStep = 2.0
    private var last: Double?
    /// What has been counted since it was last taken.
    public private(set) var seconds = 0.0

    public init() {}

    /// The player is at this place in the song now.
    public mutating func moved(to place: Double) {
        if let last, place > last, place - last <= Self.longestStep { seconds += place - last }
        last = place
    }

    /// The player was put somewhere else in the song, or given something else to play:
    /// counting starts again from the next place it says.
    public mutating func jumped() { last = nil }

    /// What has been counted, which then starts again from nothing.
    public mutating func take() -> Double {
        defer { seconds = 0 }
        return seconds
    }
}

public struct Playlist: Decodable, Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var trackIds: [String]

    public init(id: String, name: String, trackIds: [String] = []) {
        self.id = id
        self.name = name
        self.trackIds = trackIds
    }

    /// The playlist's songs with the lines at `places` moved, together and in the order
    /// they were, to just above the line that's at `place` now (`place` equal to the
    /// number of songs is the end): what a drag in the list asks for. `at` is where
    /// the first of them lands. Places that aren't lines of the playlist are passed over.
    public func moving(_ places: IndexSet, to place: Int) -> (ids: [String], at: Int) {
        let leaving = places.filter(trackIds.indices.contains)
        let moved = leaving.map { trackIds[$0] }
        var kept = trackIds.enumerated().filter { !leaving.contains($0.offset) }.map(\.element)
        // The lines above the drop that are leaving make room: the drop moves up by them.
        let at = min(max(place - leaving.filter { $0 < place }.count, 0), kept.count)
        kept.insert(contentsOf: moved, at: at)
        return (kept, at)
    }

    /// Said under a playlist's name when some of its songs' files aren't in the library any
    /// more. Nil when they all are.
    public static func missingNote(_ missing: Int) -> String? {
        guard missing > 0 else { return nil }
        return missing == 1 ? "1 song's file is missing." : "\(missing.formatted()) songs' files are missing."
    }

    /// Songs about to be added, sorted into the ones the playlist doesn't have and the
    /// ones it has already (each counted once, in the order given). A song given twice
    /// in one go is there once.
    public func sorting(adding ids: [String]) -> (new: [String], already: [String]) {
        let have = Set(trackIds)
        var seen = Set<String>()
        var new: [String] = []
        var already: [String] = []
        for id in ids where seen.insert(id).inserted {
            if have.contains(id) { already.append(id) } else { new.append(id) }
        }
        return (new, already)
    }

    /// The playlist's songs with each one kept once, where it first comes: what Remove
    /// Duplicates leaves.
    public var withoutDuplicates: [String] {
        var seen = Set<String>()
        return trackIds.filter { seen.insert($0).inserted }
    }

    /// How many entries are a song's second (or third) time in the playlist.
    public var duplicates: Int { trackIds.count - Set(trackIds).count }

    /// Under that question: what each button does, and the songs that can't go in at all (`PutInByHand`).
    public static func alreadyAbout(already: Int, new: Int, leftOut: String?) -> String {
        var said = "Add Again puts \(already == 1 ? "it" : "them") in a second time."
        if new > 0 {
            said = "Skip adds only the \(new) \(new == 1 ? "song that isn't" : "songs that aren't") there yet. "
                + "Add Again puts every one in, the ones already there a second time."
        }
        return [said, leftOut].compactMap { $0 }.joined(separator: " ")
    }

    /// What's asked before a song is put in a playlist a second time: "3 of these 10
    /// songs are already in “Road Trip”." Nil when none of them is.
    public static func alreadyQuestion(already: Int, of total: Int, in name: String) -> String? {
        guard already > 0 else { return nil }
        if total == 1 { return "This song is already in “\(name)”." }
        if already == total {
            return already == 2
                ? "Both songs are already in “\(name)”." : "All \(total) songs are already in “\(name)”."
        }
        return "\(already) of these \(total) songs \(already == 1 ? "is" : "are") already in “\(name)”."
    }
}

/// `listening.get`: the owner's favourites, play counts, listening time and playlists.
/// Songs are named by their track id, which stays the same when a file is renamed.
public struct Listening: Decodable, Sendable {
    public var favourites: [String]  // most recent first
    public var plays: [String: PlayCount]
    /// How long each song has been listened to, in seconds: one figure a song, with what
    /// this app's player played and what a paired phone player played added together.
    public var listened: [String: Double]?
    public var playlists: [Playlist]
    /// Playlists that were deleted, here or on a paired phone, and can be put back: the
    /// newest first (Settings → Deleted Items).
    public var deletedPlaylists: [DeletedPlaylist]?
    /// Downloads the owner has moved into the main library's lists.
    public var library: [String]?
    /// YouTube ids of songs played all the way through from YouTube (picks and search
    /// results, not the owner's own): the red checkmark.
    public var heard: [String]?

    public static let empty = Listening(favourites: [], plays: [:], playlists: [])

    public init(
        favourites: [String], plays: [String: PlayCount], playlists: [Playlist],
        library: [String] = []
    ) {
        self.favourites = favourites
        self.plays = plays
        self.playlists = playlists
        self.library = library
    }
}

/// `listening.heard`: how many times a YouTube song has been heard to its end.
public struct HeardCount: Decodable, Sendable {
    public let count: Int
}

public struct MovedAnswer: Decodable, Sendable {
    public let library: [String]
}

/// One of the owner's downloads that hasn't arrived (`queue.downloads`): waiting its
/// turn, downloading, or ended without the song.
extension [PendingDownload] {
    /// The download of this id: the song's (or a music video's), or the one kept as a video, which is
    /// another download though its id can be the same.
    public func of(_ videoId: String, kept: Bool) -> [PendingDownload] {
        filter { $0.videoId == videoId && ($0.kept ?? false) == kept }
    }
}

public struct PendingDownload: Decodable, Identifiable, Equatable, Sendable {
    public let jobId: Int
    public let state: String
    public let reason: String?
    public let message: String?
    public let videoId: String?
    public let title: String?
    public let artists: [String]
    public let video: Bool
    /// A video that isn't music, on its way to the Videos folder, not into the library.
    public let kept: Bool?
    public let height: Int?
    public let fps: Int?
    public let thumbnail: String?
    /// The share of it that has arrived, 0 to 1, while it's downloading and that's known.
    public let progress: Double?

    public init(
        jobId: Int, state: String, reason: String? = nil, message: String? = nil,
        videoId: String? = nil, title: String? = nil, artists: [String] = [], video: Bool = false,
        height: Int? = nil, fps: Int? = nil, thumbnail: String? = nil, progress: Double? = nil,
        kept: Bool? = nil
    ) {
        self.jobId = jobId
        self.state = state
        self.reason = reason
        self.message = message
        self.videoId = videoId
        self.title = title
        self.artists = artists
        self.video = video
        self.kept = kept
        self.height = height
        self.fps = fps
        self.thumbnail = thumbnail
        self.progress = progress
    }

    /// The same download with this much of it arrived.
    public func at(_ progress: Double?) -> PendingDownload {
        PendingDownload(
            jobId: jobId, state: state, reason: reason, message: message, videoId: videoId, title: title,
            artists: artists, video: video, height: height, fps: fps, thumbnail: thumbnail,
            progress: progress, kept: kept)
    }

    public var id: Int { jobId }
    /// Still to come: waiting its turn, or downloading now.
    public var isActive: Bool { state == "queued" || state == "running" }
    public var isRunning: Bool { state == "running" }
    public var isKept: Bool { kept == true }
    public var name: String { title ?? videoId ?? "Download" }
    /// What kind of download it is, for the list: "Song", "Video, 720p", and for one
    /// kept outside the library, "Video, up to 1080p · to Videos".
    public var kind: String {
        guard video else { return "Song" }
        guard let height else { return isKept ? "Video · to Videos" : "Video" }
        return isKept ? "Video, up to \(height)p · to Videos" : "Video, \(height)p"
    }
    public var artistName: String { artists.joined(separator: ", ") }
    /// Why it ended without the song, in the engine's plain words. Nil while it's active.
    public var problem: String? {
        guard !isActive else { return nil }
        return message ?? reason?.replacingOccurrences(of: "_", with: " ") ?? "It didn't work."
    }
    /// The share that has arrived as a whole percentage, while that's known.
    public var percent: Int? {
        guard isRunning, let progress else { return nil }
        return Int((min(max(progress, 0), 1) * 100).rounded(.down))
    }

    /// Asked for once already, and to be tried again by itself: why it didn't come (2026-12-28: it said
    /// it was waiting its turn, whatever had gone wrong).
    public var tryingAgain: String? {
        state == "queued" ? message?.replacingOccurrences(of: " Try again in a moment.", with: "") : nil
    }

    /// What the list says while it's on its way: "Waiting its turn…", "Downloading…",
    /// "Downloading… 42%", and once it has all arrived, the work that's left.
    public var progressNote: String {
        guard isRunning else {
            return tryingAgain.map { "It will be tried again by itself. \($0)" } ?? "Waiting its turn…"
        }
        guard let percent else { return "Downloading…" }
        return percent >= 100 ? "Checking and naming it…" : "Downloading… \(percent)%"
    }
}

public struct DownloadsAnswer: Decodable, Sendable {
    public let downloads: [PendingDownload]
}

/// `queue.downloads`, asked every second or so while something's on its way: the whole list when it
/// has changed since `mark` was given, and otherwise only how far the one under way has got
/// (2026-12-26: a list of a thousand songs takes days, and all of it came every second of them).
public struct DownloadsSince: Decodable, Sendable {
    public struct UnderWay: Decodable, Equatable, Sendable {
        public let jobId: Int
        public let progress: Double?
    }

    public let downloads: [PendingDownload]?
    public let mark: String?
    public let underWay: [UnderWay]?

    /// The list as it is now, `last` being the one that `mark` was given with.
    public func now(_ last: [PendingDownload]) -> [PendingDownload] {
        if let downloads { return downloads }
        guard let underWay, !underWay.isEmpty else { return last }
        let got = Dictionary(underWay.map { ($0.jobId, $0.progress) }, uniquingKeysWith: { _, new in new })
        return last.map { download in
            guard let progress = got[download.jobId], progress != download.progress else { return download }
            return download.at(progress)
        }
    }

    /// How long until it's asked for again: a second while a song is on its way, and five while they're
    /// all waiting for the service, a full drive, tomorrow or the owner's Resume.
    public static func askAgainS(_ pending: [PendingDownload], heldUp: Bool) -> Int {
        heldUp && !pending.contains(where: \.isRunning) ? 5 : 1
    }
}

/// `queue.status`: how the download queue is doing, and how much of the daily limit
/// has been used.
public struct QueueStatus: Decodable, Equatable, Sendable {
    public let state: String
    public let reason: String?
    /// Resting because the service wants to know who's asking, which a sign-in answers
    /// (2026-12-26): what to do about it, in a sentence. Nil for any other wait.
    public let signInNote: String?
    /// Songs from SoundCloud are on their way all the same, while the service refuses this Mac
    /// (2026-12-27): it's never asked for them. Nil from an engine before that.
    public let soundcloudGoesOn: Bool?
    /// When a pause by YouTube ends.
    public let resumeAt: String?
    public let queued: Int
    public let running: Int
    /// Downloads in the last 24 hours, and the most there may be.
    public let dailyCount: Int
    public let dailyCap: Int
    /// When the next download may start, while the daily limit is reached.
    public let dailyResumeAt: String?
    /// About how long what's waiting takes at the pace and the limit set, in seconds
    /// (2026-12-26). Nil with nothing waiting, or while something holds it up.
    public let timeLeftS: Int?

    public init(
        state: String = "idle", reason: String? = nil, signInNote: String? = nil,
        soundcloudGoesOn: Bool? = nil, resumeAt: String? = nil, queued: Int = 0,
        running: Int = 0, dailyCount: Int = 0, dailyCap: Int = 250, dailyResumeAt: String? = nil,
        timeLeftS: Int? = nil
    ) {
        self.state = state
        self.reason = reason
        self.signInNote = signInNote
        self.soundcloudGoesOn = soundcloudGoesOn
        self.resumeAt = resumeAt
        self.queued = queued
        self.running = running
        self.dailyCount = dailyCount
        self.dailyCap = dailyCap
        self.dailyResumeAt = dailyResumeAt
        self.timeLeftS = timeLeftS
    }

    /// How many are on the way, and about how long that is: "40 downloads on the way · about an
    /// hour to go". The time only with several: one is here in a moment.
    public func onTheWay(_ active: Int) -> String {
        let said = "\(active.formatted()) \(active == 1 ? "download" : "downloads") on the way"
        guard active > 1, let timeLeftS else { return said }
        return "\(said) · \(roughTime(minutes: Int((Double(timeLeftS) / 60).rounded()))) to go"
    }

    /// Why downloads that are waiting aren't moving, and when they will: the daily
    /// limit, or YouTube refusing this computer for a while. Nil while the queue is
    /// simply working through them. `clock` writes a time the way the owner reads it.
    public func holdUp(clock: (Date) -> String) -> String? {
        if state == "paused_by_youtube" {
            let until = engineDate(resumeAt).map { " until \(clock($0))" } ?? " for a few hours"
            let meanwhile = soundcloudGoesOn == true ? " Songs from SoundCloud go on meanwhile." : ""
            if let signInNote {
                return "The service wants to check this Mac isn't a bot, so downloads are resting"
                    + "\(until), then one tries again.\(meanwhile) \(signInNote)"
            }
            return "The service is slowing this Mac down, so downloads are resting\(until). "
                + "They carry on by themselves after that.\(meanwhile)"
        }
        // The queue's own hold (2026-12-23): it says why, and when it looks again.
        if state == "held" {
            let why = reason ?? "Downloads are waiting."
            return engineDate(resumeAt).map { "\(why) Downloads carry on by themselves from \(clock($0))." } ?? why
        }
        if state == "paused" { return "Downloads are paused." }
        guard let next = engineDate(dailyResumeAt) else { return nil }
        return "That's \(dailyCap) downloads in 24 hours, your daily limit. The rest carry on "
            + "by themselves from \(clock(next))."
    }

    /// Held by the queue itself, or paused by hand: Resume lets the downloads go on. (Not while
    /// the service refuses this Mac: Try Now asks for one then.)
    public var canResume: Bool { state == "held" || state == "paused" }

    /// Resting because the service wants to know who's asking (2026-12-26): one download may be
    /// asked for now, by a click. It often comes; turned away again, the rest is as it was.
    public var canTryNow: Bool { state == "paused_by_youtube" && signInNote != nil }

    /// Paused by hand (2026-12-25): said, with Resume, whether anything is waiting or not.
    public var isPaused: Bool { state == "paused" }

    /// Downloads' Pause Downloads. Not while something else holds them: the page says that then.
    public var canPause: Bool { state == "running" || state == "idle" }
}

/// How much of the daily download limit is used: the counter at the bottom of the
/// sidebar ("12/250"), and how close to the limit that is.
public struct DailyUse: Equatable, Sendable {
    public enum Level: Sendable {
        /// Plenty left (green), a good part used (orange), nearly all used (red).
        case safe, middling, nearlyOut
    }

    public let used: Int
    public let limit: Int
    /// Downloads asked for that haven't started: they'll count as they start.
    public let waiting: Int

    public init(used: Int, limit: Int, waiting: Int = 0) {
        self.used = used
        self.limit = limit
        self.waiting = waiting
    }

    public init(_ status: QueueStatus) {
        self.init(used: status.dailyCount, limit: status.dailyCap, waiting: status.queued)
    }

    public var text: String { "\(used)/\(limit)" }

    /// Green under three fifths of the limit, orange from there, red from 85%.
    public var level: Level {
        guard limit > 0 else { return .nearlyOut }
        let share = Double(used) / Double(limit)
        return share >= 0.85 ? .nearlyOut : share >= 0.6 ? .middling : .safe
    }

    /// What the counter says when the pointer rests on it.
    public var explained: String {
        var words = "\(used) of your \(limit) downloads from the service in the last 24 hours. Songs "
            + "and videos count alike; playing and searching don't count. Each one comes off "
            + "the count a day after it was downloaded."
        if used >= limit {
            words += " The limit is reached: downloads carry on by themselves as it frees up."
        }
        if waiting > 0 {
            words += " \(waiting) more \(waiting == 1 ? "is" : "are") waiting to download."
        }
        return words + " The limit is set in Settings."
    }
}

/// A time as the engine writes it ("2026-10-02T09:30:00.250000Z"), with or without
/// parts of a second.
public func engineDate(_ text: String?) -> Date? {
    guard let text, !text.isEmpty else { return nil }
    return EngineDates.withParts.date(from: text) ?? EngineDates.whole.date(from: text)
}

/// The readers of the engine's times, made once: a reader is slow to make, and lists read
/// hundreds of times.
private enum EngineDates {
    static let withParts: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format
    }()
    static let whole = ISO8601DateFormatter()
}

/// Which of the downloads on their way the Downloads page lists. A few are all shown;
/// of hundreds (Discover's Download Automatically), the one downloading, the next few
/// in line and the first few that didn't arrive, with the rest counted.
public struct DownloadsShown: Equatable, Sendable {
    public let rows: [PendingDownload]
    public let moreWaiting: Int
    public let moreEnded: Int

    /// More than this many, and the list is shortened.
    public static let most = 6

    public init(_ pending: [PendingDownload]) {
        guard pending.count > Self.most else {
            (rows, moreWaiting, moreEnded) = (pending, 0, 0)
            return
        }
        let running = pending.filter(\.isRunning)
        // The queue takes the oldest first: the lowest job number is next in line.
        let waiting = pending.filter { $0.isActive && !$0.isRunning }.sorted { $0.jobId < $1.jobId }
        let ended = pending.filter { !$0.isActive }
        rows = running + waiting.prefix(3) + ended.prefix(2)
        moreWaiting = max(waiting.count - 3, 0)
        moreEnded = max(ended.count - 2, 0)
    }
}

public struct FavouritesAnswer: Decodable, Sendable {
    public let favourites: [String]
}

/// Hearts put on many songs, or taken off, in one question (2026-12-23). It was one a song, each
/// of them a saving of all the library's records, and each answer said only what was saved so far:
/// an album's hearts came on, went off, and came back one at a time.
public enum HeartsTogether {
    /// The favourites after it. An engine that takes one song at a time refuses the list, and is
    /// asked for each; only the last answer has them all.
    public static func set(
        _ ids: [String], on: Bool, ask: (_ params: [String: Any]) async throws -> FavouritesAnswer
    ) async throws -> FavouritesAnswer? {
        var seen = Set<String>()
        let ids = ids.filter { seen.insert($0).inserted }
        if ids.count > 1 {
            do {
                return try await ask(["track_ids": ids, "on": on])
            } catch let error as RPCError where error.code == RPCError.invalidParams {
                // One song at a time, then.
            }
        }
        var last: FavouritesAnswer?
        for id in ids { last = try await ask(["track_id": id, "on": on]) }
        return last
    }
}

public struct PlaylistsAnswer: Decodable, Sendable {
    public let playlists: [Playlist]
    /// Only a delete and its Undo say this: the deleted playlists as they are after it.
    public let deletedPlaylists: [DeletedPlaylist]?
}

/// A playlist that was deleted and is kept, so that it can be put back (`playlist.restore`).
public struct DeletedPlaylist: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    /// How many songs it had.
    public let songs: Int
    public let deletedAt: String?
    /// `computer` (deleted in this app) or `device` (deleted on a paired phone).
    public let by: String

    public init(id: String, name: String, songs: Int, deletedAt: String? = nil, by: String = "computer") {
        self.id = id
        self.name = name
        self.songs = songs
        self.deletedAt = deletedAt
        self.by = by
    }

    /// The line under the name: how many songs, the day it was deleted, and where. `day`
    /// writes one of the engine's times as a day, the way the owner reads it.
    public func detail(day: (String) -> String) -> String {
        var parts = [songs == 1 ? "1 song" : "\(songs) songs"]
        let when = deletedAt.map(day) ?? ""
        parts.append(when.isEmpty ? "deleted" : "deleted \(when)")
        if by == "device" { parts.append("on a phone") }
        return parts.joined(separator: " · ")
    }
}

/// `playlist.export`: where the engine saved a playlist as a file, and what's in it.
public struct PlaylistExport: Decodable, Equatable, Sendable {
    /// The file as saved. Its name has " (2)" in it if the name asked for was taken:
    /// the engine never writes over a file.
    public let path: String
    public let songs: Int
    /// Songs of the playlist whose files aren't in the library any more.
    public let leftOut: Int

    public init(path: String, songs: Int, leftOut: Int) {
        self.path = path
        self.songs = songs
        self.leftOut = leftOut
    }

    /// What to tell the owner, if anything: the file is shown in the Finder either way.
    public func note(asked: String) -> String? {
        var said: [String] = []
        let name = (path as NSString).lastPathComponent
        if name != (asked as NSString).lastPathComponent {
            said.append("There was already a file of that name, so the playlist was saved as “\(name)”.")
        }
        if leftOut > 0 {
            said.append(
                leftOut == 1
                    ? "1 song was left out: its file isn't in the library any more."
                    : "\(leftOut) songs were left out: their files aren't in the library any more.")
        }
        return said.isEmpty ? nil : said.joined(separator: " ")
    }
}

/// `library.status`: only the parts the app shows.
public struct LibraryStatus: Decodable, Sendable {
    public let itemsByState: [String: Int]
    public let tracks: Int
    /// What could lose or damage the library's files, in plain sentences: it's in a folder iCloud
    /// syncs, no Time Machine disk is set up, there's little room left. Looked for only when it's
    /// asked for (2026-12-23), and empty otherwise.
    public let warnings: [String]?

    /// The warnings in the app's words. One that ends in a command to type isn't the app's to say
    /// (an index that can't be read, which the app has a page of its own for).
    public var saysOfTheFolder: [String] {
        (warnings ?? []).filter { !$0.contains("`musicorg") }.map(Wording.plain)
    }

    public var notFound: Int { itemsByState["not_found"] ?? 0 }
}

public struct Album: Identifiable, Hashable, Sendable {
    public let id: String  // the album's folder
    public let title: String
    public let artist: String
    public let year: Int?
    public let tracks: [Track]

    /// The track whose cover stands for the album.
    public var coverTrack: Track? { tracks.first(where: \.hasCover) }
    public var duration: Double { tracks.reduce(0) { $0 + ($1.durationS ?? 0) } }

    public static func == (a: Album, b: Album) -> Bool { a.id == b.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// The owner's songs by one artist: those on the artist's own albums, then the others that credit
/// them (2026-12-23: an artist who only features on songs had none, by the Artists page's left
/// side, and seven by its right).
public struct ArtistsOwn: Sendable {
    /// Nil for one who has no album of their own here.
    public let artist: Artist?
    public let alsoOn: [Track]

    public var tracks: [Track] { (artist?.albums.flatMap(\.tracks) ?? []) + alsoOn }

    /// "You have 7 of their songs". Nil for none.
    public var words: String? { ArtistInfo.words(owned: (artist?.trackCount ?? 0) + alsoOn.count) }
}

public struct Artist: Identifiable, Hashable, Sendable {
    public let id: String  // the name, folded: "JAY Z" and "Jay Z" are one artist
    public let name: String
    public let albums: [Album]
    public var trackCount: Int { albums.reduce(0) { $0 + $1.tracks.count } }

    public static func == (a: Artist, b: Artist) -> Bool { a.id == b.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// The library grouped for the screens. Built once per load, off the main thread.
public struct Library: Sendable {
    public let tracks: [Track]  // by title
    public let albums: [Album]  // by artist, then year, then title
    public let artists: [Artist]  // by name
    private let artistsByKey: [String: Artist]  // `ArtistNames.key` of the name
    private let creditsByKey: [String: [Track]]  // songs crediting an artist, their own albums' left out
    private let searchText: [String: String]  // track path → folded "title artist album genre year"
    private let byID: [String: Track]
    /// The YouTube videos the library's songs came from: "is this one mine already?"
    public let videoIDs: Set<String>
    /// Those of them that are here as a saved video, not as a song: a song and its video have each its
    /// own, now and then the same one.
    public let savedVideoIDs: Set<String>
    /// And those that are here as a song.
    public let songIDs: Set<String>

    public static let empty = Library(tracks: [])

    public init(tracks: [Track]) {
        // A name folded for sorting (no capitals, no accents) is slow to make, so each
        // is made once here. Until 2026-10-10 every comparison of every sort folded
        // both its names afresh, some hundreds of thousands of times for 2,000 songs:
        // a third of a second of the app's opening, and again after every download.
        let titles = tracks.map { fold($0.title) }
        var byFolder: [String: [Int]] = [:]
        for (place, track) in tracks.enumerated() { byFolder[track.folder, default: []].append(place) }
        let albums = byFolder.map { folder, places -> Album in
            let sorted = places.sorted {
                let (one, other) = (tracks[$0], tracks[$1])
                return (one.disc ?? 1, one.track ?? Int.max, titles[$0])
                    < (other.disc ?? 1, other.track ?? Int.max, titles[$1])
            }.map { tracks[$0] }
            let first = sorted[0]
            let named = sorted.first { $0.album != nil }
            return Album(
                id: folder,
                title: named?.album ?? folder.split(separator: "/").last.map(String.init) ?? "Unsorted",
                artist: sorted.first { $0.albumArtist != nil }?.albumArtist ?? first.artistName,
                year: sorted.compactMap(\.year).first,
                tracks: sorted)
        }.sorted(keyed: { (sortKey($0.artist), $0.year ?? 0, sortKey($0.title), $0.id) }) { $0 < $1 }
        var byArtist: [String: [Album]] = [:]
        for album in albums { byArtist[fold(album.artist), default: []].append(album) }
        self.albums = albums
        self.artists = byArtist.map { key, albums in
            Artist(id: key, name: albums[0].artist, albums: albums)
        }.sorted(keyed: { (sortKey($0.name), $0.id) }) { $0 < $1 }
        self.tracks = tracks.sorted(
            keyed: { (sortKey($0.title), sortKey($0.artistName), $0.path) }) { $0 < $1 }
        let byKey = Dictionary(artists.map { (ArtistNames.key($0.name), $0) }, uniquingKeysWith: { one, _ in one })
        artistsByKey = byKey
        creditsByKey = Self.credits(self.tracks, artists: byKey)
        var text: [String: String] = [:]
        text.reserveCapacity(tracks.count)
        for track in tracks {
            text[track.path] = fold(
                "\(track.title) \(track.artistName) \(track.albumName) \(track.genre ?? "") "
                    + (track.year.map(String.init) ?? ""))
        }
        searchText = text
        var ids: [String: Track] = [:]
        for track in tracks {
            if let id = track.trackId { ids[id] = track }
        }
        byID = ids
        savedVideoIDs = Set(tracks.filter(\.isVideo).compactMap(\.sourceId))
        songIDs = Set(tracks.filter { !$0.isVideo }.compactMap(\.sourceId))
        videoIDs = savedVideoIDs.union(songIDs)
    }

    /// The songs with these ids, in that order; ids no longer in the library are left out.
    public func tracks(withIDs ids: [String]) -> [Track] {
        ids.compactMap { byID[$0] }
    }

    /// The songs with these ids, each with its place among them: an id whose song has gone
    /// leaves a gap, so a line of a playlist is still known by its place in the playlist.
    public func lines(withIDs ids: [String]) -> [(place: Int, track: Track)] {
        ids.enumerated().compactMap { place, id in byID[id].map { (place, $0) } }
    }

    /// A song as the library has it now: found by its id, which an edit, a move or a swap of
    /// its file never changes. Nil once it's gone, and for a song that was never the library's.
    public func now(_ track: Track) -> Track? {
        track.trackId.flatMap { byID[$0] }
    }

    /// An album as the library has it now. Its id is its folder, so one given another name or
    /// artist is another album: it's followed there by its songs. Nil once none of them is left.
    public func now(_ album: Album) -> Album? {
        albums.first { $0.id == album.id }
            ?? album.tracks.lazy.compactMap { self.now($0) }.first.flatMap { self.album(of: $0) }
    }

    /// The songs each artist is credited on beside those on their own albums: a guest on somebody
    /// else's, one of several, one song of a collection. Saved videos aren't among them.
    private static func credits(_ tracks: [Track], artists: [String: Artist]) -> [String: [Track]] {
        var owner: [String: String] = [:]  // an album's folder → its artist
        for (key, artist) in artists {
            for album in artist.albums { owner[album.id] = key }
        }
        var names: [String: [String]] = [:]  // a credit is on many songs: taken apart once
        var found: [String: [Track]] = [:]
        for track in tracks where !track.isVideo {
            guard let line = track.artist ?? track.albumArtist else { continue }
            let keys: [String]
            if let known = names[line] {
                keys = known
            } else {
                var seen = Set<String>()
                keys = ArtistNames.credited(line) { artists[$0] != nil }.map(ArtistNames.key)
                    .filter { !$0.isEmpty && seen.insert($0).inserted }
                names[line] = keys
            }
            let own = owner[track.folder]
            for key in keys where key != own { found[key, default: []].append(track) }
        }
        return found
    }

    /// Each name a song credits, for Artist Info.
    public func names(on track: Track) -> [String] {
        guard let line = track.artist ?? track.albumArtist else { return [] }
        return ArtistNames.credited(line) { artistsByKey[$0] != nil }
    }

    /// What's here of an artist, however their name is spelled (the Artists page).
    public func songs(of name: String) -> ArtistsOwn {
        let key = ArtistNames.key(name)
        return ArtistsOwn(artist: artistsByKey[key], alsoOn: key.isEmpty ? [] : creditsByKey[key] ?? [])
    }

    /// Whose songs go beside an artist's page: the artist asked for by name, when there are songs of
    /// theirs here. The one the service found for it may be another (2026-12-29: "You have none of their
    /// songs yet." of an artist clicked in this very library).
    public func whose(_ found: String, asked: String?) -> String {
        asked.flatMap { songs(of: $0).words == nil ? nil : $0 } ?? found
    }

    /// Newest first: what came into the library most recently.
    public func recentlyAdded() -> [Track] {
        tracks.filter { $0.acquired != nil }
            .sorted { ($0.acquired ?? "", $1.path) > ($1.acquired ?? "", $0.path) }
    }

    /// The most played first; songs never played are left out.
    public func mostPlayed(_ plays: [String: PlayCount], limit: Int = 200) -> [Track] {
        let counted = tracks.compactMap { track -> (Track, Int)? in
            guard let id = track.trackId, let count = plays[id]?.count, count > 0 else { return nil }
            return (track, count)
        }
        return Array(counted.sorted { ($0.1, $1.0.path) > ($1.1, $0.0.path) }.map(\.0).prefix(limit))
    }

    /// The songs listened to longest first, by time and not by plays (2026-10-11); songs
    /// with no time kept are left out. `listened` is seconds by track id.
    public func mostListened(_ listened: [String: Double], limit: Int = 200) -> [Track] {
        let timed = tracks.compactMap { track -> (Track, Double)? in
            guard let id = track.trackId, let seconds = listened[id], seconds >= 1 else { return nil }
            return (track, seconds)
        }
        return Array(timed.sorted { ($0.1, $1.0.path) > ($1.1, $0.0.path) }.map(\.0).prefix(limit))
    }

    public var unconfirmed: [Track] { tracks.filter(\.isUnconfirmed) }

    /// `tracks`, in their order, narrowed to those matching every word of `query`.
    public func filter(_ tracks: [Track], _ query: String) -> [Track] {
        let words = fold(query).split(separator: " ")
        if words.isEmpty { return tracks }
        return tracks.filter { track in
            guard let text = searchText[track.path] else { return false }
            return words.allSatisfy { text.contains($0) }
        }
    }

    /// The songs matching every word of `query`, whatever the case or accents.
    public func search(_ query: String) -> [Track] {
        filter(tracks, query)
    }

    /// Said beside the songs a search found when songs kept under Downloads match it too.
    public static func moreInDownloads(_ more: Int) -> String? {
        more > 0 ? "\(more.formatted()) more in Downloads" : nil
    }

    /// What moves downloads into the main library's lists, by the name of the one they go to.
    public static func moveIn(_ downloads: [Track]) -> String {
        if downloads.allSatisfy(\.isVideo) { return "Move to Music Videos" }
        return downloads.contains(where: \.isVideo) ? "Move to Songs and Music Videos" : "Move to Songs"
    }

    public func albums(matching query: String) -> [Album] {
        let found = Set(search(query).map(\.folder))
        return albums.filter { found.contains($0.id) }
    }

    public func artists(matching query: String) -> [Artist] {
        let words = fold(query).split(separator: " ")
        if words.isEmpty { return artists }
        return artists.filter { artist in words.allSatisfy { artist.id.contains($0) } }
    }

    public func album(of track: Track) -> Album? {
        albums.first { $0.id == track.folder }
    }

    /// The album a song's Go to Album opens (2026-12-23): in the main library, or for a song kept
    /// only under Downloads, among everything. Nil for a song with no album to its name, a video
    /// (its folder is its artist's), and a song that isn't a file here.
    public static func album(for song: Track, main: Library, everything: Library) -> Album? {
        guard song.videoId == nil, !song.isVideo,
            !(song.album ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        return [main, everything].lazy.compactMap { $0.album(of: song) }
            .first { $0.tracks.contains { $0.isSameSong(as: song) } }
    }

    /// An album's page as it is now: the main library's, unless it was opened from a song that's
    /// kept only under Downloads. That one's folder may hold songs of both.
    public static func now(_ album: Album, main: Library, everything: Library) -> Album? {
        let apart = album.tracks.contains { main.now($0) == nil && everything.now($0) != nil }
        return (apart ? nil : main.now(album)) ?? everything.now(album)
    }
}

/// The sidebar's Library entries the owner has chosen, saved as text ("songs,artists").
/// Unknown names are dropped, and an empty or missing value gives the standard set.
public enum SidebarChoice {
    public static let all = [
        "songs", "albums", "artists", "videos", "favourites", "mostPlayed", "mostListened",
        "recentlyAdded", "unconfirmed",
    ]
    /// The entries the first version of the sidebar had: what a choice saved before
    /// "seen" was kept had been offered.
    static let original = [
        "songs", "albums", "artists", "favourites", "mostPlayed", "recentlyAdded", "unconfirmed",
    ]

    public static func read(_ saved: String?) -> [String] {
        guard let saved else { return all }
        var seen = Set<String>()
        let kept = saved.split(separator: ",").map(String.init)
            .filter { all.contains($0) && seen.insert($0).inserted }
        return kept.isEmpty ? all : kept
    }

    public static func write(_ entries: [String]) -> String { entries.joined(separator: ",") }

    /// The entries not shown, in the standard order: what "+" offers.
    public static func hidden(_ shown: [String]) -> [String] { all.filter { !shown.contains($0) } }

    /// Add an entry back in its standard place among those shown.
    public static func adding(_ entry: String, to shown: [String]) -> [String] {
        all.filter { shown.contains($0) || $0 == entry }
    }

    /// An entry this version brings (Videos; Most Listened) is shown once without being asked for:
    /// the owner's saved choice is from before it existed, so it can't have been
    /// removed on purpose. `seen` lists the entries already offered (nil: the original
    /// ones). Returns the choice and the "seen" list to save.
    public static func catchUp(saved: String?, seen: String?) -> (entries: String, seen: String) {
        let offered = seen.map { $0.split(separator: ",").map(String.init) } ?? original
        var shown = read(saved)
        for entry in all where !offered.contains(entry) { shown = adding(entry, to: shown) }
        return (write(shown), write(all))
    }
}

/// How a "find missing lyrics" run went, from its jobs' messages.
public struct LyricsTally: Equatable, Sendable {
    public var timed = 0, plain = 0, none = 0
    /// Nobody could be asked about it, or its file couldn't be changed: not the same as having none
    /// (2026-12-28: they were counted as having none to be found).
    public var unasked = 0
    /// Its lyrics had been set by hand, or timed, since the run was asked for.
    public var left = 0

    public init(_ jobs: [JobsAnswer.Job]) {
        for job in jobs {
            let message = job.worked ? job.message ?? "" : "unasked"
            if message.hasPrefix("synced") {
                timed += 1
            } else if message.hasPrefix("plain") {
                plain += 1
            } else if message.hasPrefix("unasked") {
                unasked += 1
            } else if message.hasPrefix("left as they are") {
                left += 1
            } else {
                none += 1
            }
        }
    }
}

/// How taking a batch back went, as the engine says it when it's over (`job.finished`).
public enum UndoEnd: Equatable, Sendable {
    case done
    /// Some of its songs were changed or deleted since, and are left as they are: how many.
    case butFor(Int)
    /// Its songs have been renamed or moved since, so nothing was changed. Trying again can't help.
    case movedSince
    case failed(String)

    public init(_ params: [String: Any]) {
        guard params["ok"] as? Bool == true else {
            let why = params["error"] as? String ?? "The engine didn't say why."
            // The engine's own sentence is about batches and what to type for them.
            self = why.contains("renamed or moved by a later") ? .movedSince : .failed(Self.plain(why))
            return
        }
        let steps = (params["summary"] as? [String: Any])?["operations"] as? [[String: Any]] ?? []
        // A song has two: its tags, and the lyrics file beside it. The album's picture isn't a song. Nor is
        // what an earlier try took back already, or a working file's place (2026-12-29: they were counted as
        // songs changed since).
        let left = Set(
            steps.filter { $0["status"] as? String == "skipped" }
                .filter { !($0["note"] as? String ?? "").hasPrefix("Already undone") }
                .filter { !($0["path"] as? String ?? "").hasPrefix("_Staging/") }
                .map { ($0["path"] as? String ?? "") as NSString }
                .filter { $0.lastPathComponent != "cover.jpg" }
                .map(\.deletingPathExtension)
        ).count
        self = left == 0 ? .done : .butFor(left)
    }

    /// The engine's sentence without its batches and what to type for them: the page has a button.
    static func plain(_ why: String) -> String {
        why.replacingOccurrences(of: #" \(as batch b_[^)]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"run `musicorg undo [^`]*` again"#, with: "undo it again", options: .regularExpression)
            .replacingOccurrences(of: #"\b1 operations were undone"#, with: "1 change was undone", options: .regularExpression)
            .replacingOccurrences(of: "operations were undone", with: "changes were undone")
    }

    /// What's said of one song's edit taken back (Edit → Undo): nothing when it was, since the song
    /// shows it.
    public var saidOfAnEdit: String? {
        switch self {
        case .done: nil
        case .butFor:
            "The song has been changed or deleted since that edit, so some or all of it was left as it is."
        case .movedSince:
            "That edit can't be undone: the song has been renamed or moved since. Nothing was changed."
        case .failed(let why): "That edit couldn't be undone: \(why)"
        }
    }

    /// Nothing was taken back, and it may be if it's asked again.
    public var mayBeTriedAgain: Bool {
        if case .failed = self { true } else { false }
    }
}

/// What Find Missing Lyrics ended with (Settings → Lyrics), and taking the whole run back
/// (2026-12-23: the page said it could be, and nothing in the app did it). And, since
/// 2026-12-25, Find Missing Covers.
public struct LyricsRun: Equatable, Sendable {
    public let words: String
    /// The run's batch, while there's something of it to undo.
    public let batch: String?
    /// It looked for covers, not lyrics.
    public let covers: Bool

    public init(words: String, batch: String? = nil, covers: Bool = false) {
        (self.words, self.batch, self.covers) = (words, batch, covers)
    }

    /// Find Missing Covers with nothing to look for.
    public static let noCovers = "Every song whose album the music service knows has its cover."

    /// A run with nothing to look for: what its plan left out says why.
    public static func nothing(_ skipped: [String: Int]?, covers: Bool) -> String {
        if (skipped?["on_its_way"] ?? 0) > 0 {
            return "The \(covers ? "covers" : "songs") still to be looked for are in an earlier run, which is "
                + "going on: what it finds is saved as it goes."
        }
        return covers ? noCovers : "Every song has timed lyrics already, or lyrics you set yourself."
    }

    /// How a run of Find Missing Covers went. Undo is offered if it saved any.
    public init(covers jobs: [JobsAnswer.Job], batch: String?) {
        let got = jobs.filter { $0.worked && $0.message?.hasPrefix("cover ") == true }.count
        let left = jobs.count - got
        self.init(
            words: "Looked for \(jobs.count.formatted()) \(jobs.count == 1 ? "cover" : "covers"): "
                + "\(got.formatted()) \(got == 1 ? "song has its" : "songs have theirs") now"
                + (left == 0 ? "." : ", and \(left.formatted()) couldn't be had."),
            batch: got > 0 ? batch : nil, covers: true)
    }

    /// How a run went. Undo is offered if it saved anything.
    public init(jobs: [JobsAnswer.Job], batch: String?) {
        covers = false
        let tally = LyricsTally(jobs)
        var said =
            "Looked at \(jobs.count.formatted()) \(jobs.count == 1 ? "song" : "songs"): "
            + "\(tally.timed.formatted()) got timed lyrics, \(tally.plain.formatted()) "
            + "\(tally.plain == 1 ? "has its" : "have their") words but no timing, and "
            + "\(tally.none.formatted()) \(tally.none == 1 ? "has" : "have") none to be found."
        if tally.left > 0 {
            said += " \(tally.left.formatted()) had been given lyrics since, and "
                + "\(tally.left == 1 ? "was" : "were") left as \(tally.left == 1 ? "it is" : "they are")."
        }
        if tally.unasked > 0 {
            said += " \(tally.unasked.formatted()) couldn't be looked up just now: Find Missing Lyrics "
                + "tries \(tally.unasked == 1 ? "it" : "them") again."
        }
        words = said
        self.batch = tally.timed + tally.plain > 0 ? batch : nil
    }

    /// A run that stopped part way. `batch` if it had begun: what it had saved can be undone.
    public init(stopped why: String, batch: String?, covers: Bool = false) {
        self.init(
            words: batch == nil ? why : "\(why)\n\nUndo takes back what it had saved before that.",
            batch: batch, covers: covers)
    }

    /// How its undoing went, as the engine says it (`job.finished`). One that couldn't be done
    /// can be tried again, unless trying again can't help.
    public func undone(_ end: UndoEnd) -> LyricsRun {
        func said(_ words: String, again: String? = nil) -> LyricsRun {
            LyricsRun(words: words, batch: again, covers: covers)
        }
        switch end {
        case .done:
            return said("Undone: your songs' \(covers ? "covers" : "lyrics") are as they were before it.")
        case .butFor(let left):
            return said(
                "Undone, but for \(left == 1 ? "one song" : "\(left.formatted()) songs") changed or "
                    + "deleted since: \(left == 1 ? "it was" : "they were") left as \(left == 1 ? "it is" : "they are").")
        case .movedSince:
            return said(
                "It can't be undone: some of its songs have been renamed or moved since. Nothing was changed.")
        case .failed(let why):
            return said("It couldn't be undone: \(why)", again: batch)
        }
    }
}

/// Lower case, no accents: for comparing and searching.
public func fold(_ text: String) -> String {
    text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
}

/// What a name sorts by: folded, without a leading "The".
public func sortKey(_ text: String) -> String {
    let folded = fold(text)
    return folded.hasPrefix("the ") ? String(folded.dropFirst(4)) : folded
}

extension Sequence {
    /// Sorted by something made once for each element, where `sorted(by:)` would make
    /// it again at every comparison (a name's `sortKey` is slow to make).
    public func sorted<Key>(
        keyed key: (Element) -> Key, by inOrder: (Key, Key) -> Bool
    ) -> [Element] {
        map { (key: key($0), element: $0) }.sorted { inOrder($0.key, $1.key) }.map(\.element)
    }
}

/// How long a song has been listened to, in the owner's own form: "255 min 24 sec".
/// Under a minute it's "24 sec", and no time at all is "".
public func listenedTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 1 else { return "" }
    let whole = Int(min(seconds, 1e12).rounded(.down))
    let (minutes, secs) = (whole / 60, whole % 60)
    return minutes == 0 ? "\(secs) sec" : "\(minutes) min \(secs) sec"
}

extension Int {
    /// A whole number of what a web page, a plugin or a player said, whatever it said: one too big to hold,
    /// or no number at all, stops the app if it's turned into one as it is (2026-12-29).
    public init(bounded said: Double) {
        self = said.isNaN ? 0 : Int(Swift.min(Swift.max(said, -1e15), 1e15))
    }
}

/// "3:07", "1:02:45".
public func clockTime(_ seconds: Double?) -> String {
    guard let seconds, seconds.isFinite, seconds >= 0 else { return "–:––" }
    let whole = Int(bounded: seconds.rounded(.down))
    let (hours, minutes, secs) = (whole / 3600, whole / 60 % 60, whole % 60)
    return hours > 0
        ? String(format: "%d:%02d:%02d", hours, minutes, secs)
        : String(format: "%d:%02d", minutes, secs)
}
