import Foundation

/// Subtitles from the owner's plugins, for a film that has none (the owner, 2026-12-24, "All ten", to:
/// "All: subtitles from your plugins when a film has none. Your plugins would be told which film it is").
///
/// Asked for once, as a film opens, and only when it has none in the standard language (Settings →
/// Player). A plugin that says it offers them is told the title's kind and id, as when it's asked for
/// ways to play, and nothing of the file. At most three wait under the film's own in the player's
/// subtitles menu; one is fetched when it's chosen, or shown by itself when the film's sound isn't in
/// the standard language. Its text goes to the player from memory: nothing is written. A choice lasts
/// for that film. Never for a film from the Finder kept apart.
public enum PluginSubtitles {
    /// One of them, as the engine lists it (`addon.subtitles`).
    public struct Found: Decodable, Equatable, Sendable {
        public let addonId: String
        public let addon: String
        public let url: String

        public init(addonId: String, addon: String, url: String) {
            (self.addonId, self.addon, self.url) = (addonId, addon, url)
        }
    }

    public struct Answer: Decodable, Equatable, Sendable {
        public let subtitles: [Found]
    }

    /// The file's text, which the engine has read and checked (`addon.subtitle_text`).
    public struct Words: Decodable, Equatable, Sendable {
        public let text: String
    }

    /// One of them in the player's menu.
    public struct Choice: Identifiable, Hashable, Sendable {
        public let addonId: String
        public let url: String
        /// The plugin's name, with a number after it for a second one of its own.
        public let title: String
        public let language: String

        public var id: String { url }
        /// What the menu says: the language, then the plugin ("English · My Subtitles").
        public var label: String { FilmTrack.label(number: 0, title: title, language: language) }
    }

    public static let most = 3

    /// Whether the plugins are asked at all: the film is a title they know by an id, isn't from the
    /// Finder kept apart, there's a standard language, and the film has no subtitles in it.
    public static func areAsked(_ tracks: [FilmTrack], language: String, id: String?, apart: Bool) -> Bool {
        guard !apart, let id, !id.isEmpty, language != FilmLanguage.filmsOwn else { return false }
        return !tracks.contains { $0.kind == .subtitles && isIn($0.language, language) }
    }

    /// Whether the first of them is shown without being chosen: the sound that's playing says it's in
    /// another language, and no subtitles are showing. (Sound that doesn't say is most often the
    /// owner's own: they wait in the menu.)
    public static func showsByItself(_ tracks: [FilmTrack], language: String) -> Bool {
        guard !tracks.contains(where: { $0.kind == .subtitles && $0.selected }),
            let sound = tracks.first(where: { $0.kind == .sound && $0.selected })?.language?.lowercased(),
            !sound.isEmpty, sound != "und", sound != "mul", sound != "zxx"
        else { return false }
        return !isIn(sound, language)
    }

    /// Whether a track's code is the language's: "eng", "en" and "en-US" are all English.
    public static func isIn(_ tag: String?, _ language: String) -> Bool {
        guard let first = tag?.lowercased().split(whereSeparator: { "-_".contains($0) }).first else { return false }
        return FilmLanguage.languages.first { $0.code == language }?.tags.contains(String(first)) ?? false
    }

    /// Every code and name the language goes by, for the engine to know a plugin's by.
    public static func names(of language: String) -> [String] {
        let tags = FilmLanguage.languages.first { $0.code == language }?.tags ?? [language]
        return tags + [FilmLanguage.name(language)]
    }

    /// Those found, named for the menu.
    public static func choices(_ found: [Found], language: String) -> [Choice] {
        var named: [String: Int] = [:]
        return found.prefix(most).map { one in
            let number = named[one.addon, default: 0] + 1
            named[one.addon] = number
            let title = number == 1 ? one.addon : "\(one.addon) \(number)"
            return Choice(addonId: one.addonId, url: one.url, title: title, language: language)
        }
    }

    /// Said when one couldn't be had, or isn't subtitles after all (the same words in every app).
    public static func failed(_ choice: Choice) -> String { "The subtitles from \(choice.title) couldn't be used." }

    /// What the player (mpv) is given to open: the text itself, with no file anywhere. The engine has
    /// made sure of how it begins, which is what the player goes by.
    public static func address(_ text: String) -> String { "memory://" + text }
}
