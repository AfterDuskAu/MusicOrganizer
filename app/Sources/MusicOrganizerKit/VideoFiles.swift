import Foundation

/// Video files on this Mac that the film player can open: what Videos → Movies/Series and Videos → 18+ list
/// from the Movies folder. Only looked at, never changed.
public enum VideoFiles {
    public struct File: Identifiable, Hashable, Sendable {
        public let url: URL
        public let bytes: Int64
        /// When it came to this Mac (the file's creation date: a kept film is a copy made
        /// then), for Videos → Movies/Series' newest first. Nil when the disk doesn't say.
        public let added: Date?
        public var id: URL { url }

        public init(url: URL, bytes: Int64, added: Date? = nil) {
            (self.url, self.bytes, self.added) = (url, bytes, added)
        }
        /// The file's name without its ending: what the list shows.
        public var name: String { url.deletingPathExtension().lastPathComponent }
        public var kind: String { url.pathExtension.uppercased() }
    }

    /// The endings of the kinds of file listed. The player itself opens more than these.
    public static let endings: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "webm", "wmv", "flv", "mpg", "mpeg", "ts", "m2ts",
        "3gp", "ogv",
    ]

    public static func isVideo(_ url: URL) -> Bool {
        endings.contains(url.pathExtension.lowercased())
    }

    /// The Movies folder's own folder for what's downloaded from the Finder for adults
    /// (2026-10-17, the engine's kind "adult"). Listed on its own page, Videos → 18+, and
    /// on no other: Videos → Movies/Series leaves it out.
    public static let adultFolderName = "18+"

    public static func adultFolder(in movies: URL) -> URL {
        movies.appendingPathComponent(adultFolderName, isDirectory: true)
    }

    /// The video files in a folder and the folders inside it, by name. Hidden files, empty
    /// ones, and what's inside a package (a Final Cut library, say), are left alone.
    public static func inside(_ folder: URL) -> [File] { inside(folder, leavingOut: []) }

    /// The videos folder's own (Home's row, Videos → Channel): never what's in the Movies folder where that's
    /// inside it, which has a page of its own, and never the Movies folder's 18+ folder, which only Videos →
    /// 18+ lists (2026-12-29: with one folder for both, or the videos folder holding the Movies folder, a film
    /// for adults was listed on both, in a child's profile too).
    public static func ofVideos(_ videos: URL, movies: URL?) -> [File] {
        inside(videos, leavingOut: movies.map { [$0, adultFolder(in: $0)] } ?? [])
    }

    /// The same, without what's in any of these folders inside it (Videos, in Movies, and
    /// its 18+ folder: each has a page of its own).
    public static func inside(_ folder: URL, leavingOut others: [URL]) -> [File] {
        let top = folder.standardizedFileURL.path
        let skipped = Set(others.map { $0.standardizedFileURL.path }.filter { $0 != top })
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .creationDateKey]
        guard
            let walker = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        var found: [File] = []
        for case let url as URL in walker {
            if skipped.contains(url.standardizedFileURL.path) {
                walker.skipDescendants()
                continue
            }
            guard isVideo(url) else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            // An empty file isn't a film (2026-11-10: one left by a copy cut off part way
            // was listed as the film, at 0 KB).
            guard let bytes = values?.fileSize, bytes > 0 else { continue }
            found.append(File(url: url, bytes: Int64(bytes), added: values?.creationDate))
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// A film that's already kept, being made into one phones and tablets play
/// (`media.convert`, `media.converting`). The copy goes beside it; the film is only read.
public struct FilmConversion: Decodable, Equatable, Sendable {
    public struct Started: Decodable, Equatable, Sendable {
        /// False: phones and tablets play it as it is, and nothing was done.
        public let needed: Bool
        /// The slow kind: the picture is made again.
        public let remakesPicture: Bool
        /// Another is being converted: this one waits its turn (2026-12-23).
        public let waiting: Bool?
    }
    public struct Now: Decodable, Equatable, Sendable {
        public let path: String
        public let progress: Double
        public let remakesPicture: Bool
    }
    public struct Ended: Decodable, Equatable, Sendable {
        public let path: String
        public let saved: String?
        public let error: String?
        /// The owner stopped it (`media.stop_converting`, 2026-12-23).
        public let stopped: Bool?
        /// Its subtitles are pictures, which an MP4 for phones and tablets can't carry: the copy
        /// hasn't got them (2026-12-29).
        public let leftOutSubtitles: Bool?
    }
    public let converting: Now?
    /// Those waiting their turn, the next first (2026-12-23).
    public let waiting: [String]?
    public let last: Ended?

    public init(converting: Now?, waiting: [String]?, last: Ended?) {
        (self.converting, self.waiting, self.last) = (converting, waiting, last)
    }

    /// What a file's row says while it waits its turn.
    public static let waitingNote = "Waiting to convert"
    /// What it says once its copy is made.
    public static let convertedNote = "Converted: the MP4 is beside it"
    public static let withoutSubtitlesNote = "Converted, without its subtitles (they're pictures): the MP4 is beside it"

    /// Whether a row's note says it's being converted or waiting to be (Stop Converting is offered).
    public static func isUnderWay(_ note: String?) -> Bool {
        guard let note else { return false }
        return note == waitingNote || note.hasPrefix("Converting…")
    }

    /// The engine has stopped, and what it was converting with it: nothing more will be said of those
    /// (2026-12-25: a row said "Converting… 42%" for good). They can be converted again.
    public static func cutOff(_ notes: [String: String]) -> [String: String] {
        notes.filter { !isUnderWay($0.value) }
    }

    /// Whether anything is still being converted or waiting to be.
    public var isGoing: Bool { converting != nil || !(waiting ?? []).isEmpty }

    /// The rows' notes once the engine has said where converting stands (2026-12-23, the second
    /// audit): the one under way at its percentage, those waiting "Waiting to convert", the one that
    /// was under way and has ended says how (nothing, for one stopped), and any other note of
    /// converting the engine no longer knows of goes (it was stopped, or the engine started again:
    /// it stayed at "Converting… 42%" for good). Notes of anything else stay.
    public func notes(over old: [String: String]) -> [String: String] {
        var notes = old.filter { !Self.isUnderWay($0.value) }
        if let last, Self.isUnderWay(old[last.path]) {
            notes[last.path] =
                last.stopped == true ? nil
                : last.saved == nil ? (last.error ?? "Not converted")
                : last.leftOutSubtitles == true ? Self.withoutSubtitlesNote : Self.convertedNote
        }
        for path in waiting ?? [] { notes[path] = Self.waitingNote }
        if let converting { notes[converting.path] = Self.note(progress: converting.progress) }
        return notes
    }

    /// What a file's row says while it's being converted: "Converting… 42%".
    public static func note(progress: Double) -> String {
        "Converting… \(Int((min(max(progress, 0), 1) * 100).rounded()))%"
    }
}
