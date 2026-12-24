import Foundation

/// A film macOS hands the app to play (2026-12-25): opened with it from the Finder (Open With), or dropped
/// on its icon. It's played as Open File… plays one, once the library is open and there's a window to see
/// it in: macOS hands it over before the app has begun, when that's what started it. The newest asked for
/// is the one that's played.
public struct OpenWith: Equatable, Sendable {
    public private(set) var waiting: URL?

    public init() {}

    /// Several chosen together: the first that's a video (its subtitles may have come with it), else the
    /// first, for the player to say what's wrong with it. Never a folder, nor a web address.
    public mutating func given(_ urls: [URL]) {
        let files = urls.filter { $0.isFileURL && !$0.hasDirectoryPath }
        guard let film = files.first(where: VideoFiles.isVideo) ?? files.first else { return }
        waiting = film
    }

    /// What's to be played now, once. `ready`: the library is open. `seen`: the window is showing, with
    /// no loading screen over it.
    public mutating func take(ready: Bool, seen: Bool) -> URL? {
        guard ready, seen, let film = waiting else { return nil }
        waiting = nil
        return film
    }

    /// Something else was opened, or the window was closed: it isn't wanted any more.
    public mutating func letGo() { waiting = nil }
}
