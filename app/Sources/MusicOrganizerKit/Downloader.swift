import Foundation

/// The downloader (yt-dlp) the engine fetches songs with, and Update the Downloader (the owner,
/// 2026-12-24, "All ten", to: "an Update the Downloader button, with a way back. It fetches a new
/// downloader from the internet when songs stop working"). Only ever from the owner's click and
/// their yes; the app never looks for a newer one by itself.
///
/// The work is the engine's (`musicorg doctor --update-ytdlp`, `docs/ENGINE_API.md`): the new one
/// goes beside the one in use, is loaded once to see that it can be, and only then is it used,
/// from the engine's next start on. Here: when the button is offered, and its words.
public enum Downloader {
    /// The engine's words in a sentence whose reason may be the downloader
    /// (`youtube.MAY_NEED_UPDATING`): never a bot check, an age limit or the internet.
    public static let mayBeWhy = "The downloader may need updating."

    /// Whether a sentence shown to the owner says so: the button is offered beside it.
    public static func isPerhapsWhy(_ sentence: String?) -> Bool {
        sentence?.contains(mayBeWhy) ?? false
    }

    /// Whether this app's engine can be given a new downloader. Not one packed inside the app
    /// (`EngineProcess.packedEngine`): a new version of that app brings its own.
    public static func canUpdate(engine: URL?) -> Bool {
        guard let engine else { return false }
        return !engine.path.hasSuffix("/" + EngineProcess.packedEngine)
    }

    /// Its version is the day it came out: "2026.12.12" → "12 December 2026" (a second one of a
    /// day has a number after it). As it is, when it isn't a date.
    public static func dated(_ version: String) -> String {
        let parts = version.split(separator: ".").prefix(3).compactMap { Int($0) }
        guard parts.count == 3, parts[0] > 2000, (1...12).contains(parts[1]), (1...31).contains(parts[2])
        else { return version }
        return "\(parts[2]) \(months[parts[1] - 1]) \(parts[0])"
    }

    private static let months = [
        "January", "February", "March", "April", "May", "June", "July", "August", "September",
        "October", "November", "December",
    ]

    /// "2026.12.12, from 12 December 2026".
    public static func named(_ version: String) -> String {
        let day = dated(version)
        return day == version ? version : "\(version), from \(day)"
    }

    /// The engine's command for each of the two, and what it answers.
    public enum Change: String, Sendable {
        case update = "--update-ytdlp"
        case goBack = "--rollback-ytdlp"
    }

    public struct Changed: Decodable, Equatable, Sendable {
        public let before: [String: String?]
        public let after: [String: String?]

        public var from: String? { before["yt-dlp"] ?? nil }
        public var to: String? { after["yt-dlp"] ?? nil }
        public var isNew: Bool { before != after }
    }

    /// What the engine's command printed: what changed, or why nothing did.
    public static func read(_ answer: Data) throws -> Changed {
        if let changed = try? JSONDecoder().decode(Changed.self, from: answer) { return changed }
        struct Failed: Decodable {
            struct Why: Decodable { let message: String }
            let error: Why
        }
        let why = try? JSONDecoder().decode(Failed.self, from: answer).error.message
        throw Problem(words: why.map(Wording.plain) ?? "The engine couldn't do it, and nothing was changed.")
    }

    public struct Problem: LocalizedError {
        public let words: String
        public init(words: String) { self.words = words }
        public var errorDescription: String? { words }
    }

    // MARK: the engine started again on another downloader

    public enum Start: Equatable, Sendable {
        case answered, starting, didNotAnswer
    }

    /// How the engine's start stands, by the downloader it says it uses (`engine.hello`; nil: it hasn't
    /// said). Another profile chosen meanwhile has an engine of its own, on the same new downloader, that's
    /// still starting: that isn't one that didn't answer (2026-12-25: a good one was gone back from).
    public static func start(heard version: String?, starting: Bool) -> Start {
        if version != nil { return .answered }
        return starting ? .starting : .didNotAnswer
    }

    /// Whether the engine that's running is on it already: started again for another reason while this waited.
    public static func isInUse(_ wanted: String?, heard version: String?) -> Bool {
        version != nil && version == wanted
    }

    // MARK: words

    public static let question = "Update the Downloader?"
    public static let questionWords =
        "A new one is fetched from the internet, from the same place this one came from, and "
        + "nothing else is. It takes a minute or two. Then the engine stops and starts again, "
        + "which takes up to a minute: what's being downloaded waits for it, and carries on after.\n\n"
        + "The one you have is kept, so you can go back to it in Settings → Plugins → Downloads."

    public static let backQuestion = "Go Back to the One Before?"
    public static func backWords(_ version: String) -> String {
        "The downloader you had before (\(named(version))) is used again. Nothing is fetched. "
            + "The engine stops and starts again, which takes up to a minute: what's being "
            + "downloaded waits for it, and carries on after."
    }

    /// How it ended, said once it has: a title and a sentence.
    public static func ended(_ change: Change, _ changed: Changed) -> (title: String, text: String) {
        let (from, to) = (changed.from.map(named) ?? "none", changed.to.map(named) ?? "none")
        guard changed.isNew else {
            return ("There's No Newer Downloader", "The one you have (\(to)) is the newest there is.")
        }
        let words = "Before: \(from).\nNow: \(to)."
        return change == .update
            ? ("The Downloader Is Updated", words) : ("The One Before Is Back", words)
    }

    /// The engine wouldn't start on the new one, and was started on the one before.
    public static func wentBack(_ changed: Changed) -> (title: String, text: String) {
        (
            "The New Downloader Didn't Work",
            "The engine didn't start with it (\(changed.to.map(named) ?? "the new one")), so the app went "
                + "back to the one you had: \(changed.from.map(named) ?? "the one before")."
        )
    }

    // MARK: the engine's command

    /// Run one of the two with the engine's own program, and wait for its answer: minutes, on a
    /// slow line. If the app is quit meanwhile it goes on by itself, and is harmless cut off.
    public static func run(
        _ change: Change, engine: URL, environment: [String: String] = [:]
    ) async throws -> Changed {
        try await withCheckedThrowingContinuation { answer in
            DispatchQueue.global(qos: .userInitiated).async {
                answer.resume(with: Result { try runAndWait(change, engine: engine, environment: environment) })
            }
        }
    }

    private static func runAndWait(
        _ change: Change, engine: URL, environment: [String: String]
    ) throws -> Changed {
        let (process, said) = (Process(), Pipe())
        process.executableURL = engine
        process.arguments = ["doctor", change.rawValue, "--json"]
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = said
        process.standardError = FileHandle.nullDevice  // it's in the engine's log
        try process.run()
        let printed = said.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return try read(printed)
    }
}

/// What the engine can be at that starting it again would cut off for good, or leave half done. Update the
/// Downloader waits for it, and says what for. (Downloads aren't here: they carry on by themselves.)
public enum EngineWork: CaseIterable, Sendable {
    case film, index, folder, lyrics, covers, undone, export, `import`, conversion, move, browserSave
    case playlist, season, pastedList, stremio

    public var waiting: String {
        switch self {
        case .film: "Waiting for the film to be closed"
        case .index: "Waiting for the library's index to be made again"
        case .folder: "Waiting for a folder of songs to be copied in"
        case .lyrics: "Waiting for Find Missing Lyrics to finish"
        case .covers: "Waiting for Find Missing Covers to finish"
        case .undone: "Waiting for a change to be undone"
        case .export: "Waiting for the profile's export to finish"
        case .import: "Waiting for the profile's import to finish"
        case .conversion: "Waiting for a film to be converted"
        case .move: "Waiting for a film to be moved"
        case .browserSave: "Waiting for a video to be saved from the browser window"
        case .playlist: "Waiting for a playlist's songs to be found"
        case .season: "Waiting for a season's episodes to be found"
        case .pastedList: "Waiting for a pasted list to be looked up"
        case .stremio: "Waiting for the import from Stremio to finish"
        }
    }

    /// Asked before another profile is switched to, or made, which stops it part way (2026-12-28: an
    /// import or an export of a thousand songs ended there with nothing said). Nil for what carries on
    /// when the profile is switched back to, and for a film, which is on the screen.
    public func stoppedBySwitching(to name: String) -> String? { stopped(by: "Switching to \(name)") }

    /// The same, asked before anything else that starts the engine again, or ends it: another library
    /// chosen, the app reopened in its other look, or quit (2026-12-28).
    public func stopped(by doing: String) -> String? {
        let what: String? =
            switch self {
            case .film, .lyrics, .covers: nil
            case .index: "Making the library's index again"
            case .folder: "Reading a folder of songs to copy in"
            case .undone: "Undoing a change"
            case .export: "This profile's export"
            case .import: "This profile's import"
            case .conversion: "Converting a film"
            case .move: "Moving a film to another folder"
            case .browserSave: "Saving a video from the browser window"
            case .playlist: "Finding a playlist's songs"
            case .season: "Finding a season's episodes"
            case .pastedList: "Looking up a pasted list"
            case .stremio: "The import from Stremio"
            }
        return what.map { "\($0) isn't finished. \(doing) stops it part way." }
    }
}
