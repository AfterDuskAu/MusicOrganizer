import Foundation

/// What the engine has to tell the owner that isn't the answer to anything they did (2026-12-25): one of
/// the app's own files was damaged and put aside (`settings.put_aside`). Each is told once, in an alert of
/// its own, when there's somebody to read it: not under another alert, which would take its place, nor
/// under the loading screen, nor while the app is only in the menu bar.
public struct OwnerNews: Equatable, Sendable {
    public private(set) var waiting: [String] = []

    public init() {}

    public mutating func came(_ text: String) {
        if !text.isEmpty, !waiting.contains(text) { waiting.append(text) }
    }

    /// The next to be told now, which it then is; nil when there's none, or it has to wait.
    public mutating func next(alertUp: Bool, seen: Bool) -> String? {
        guard !alertUp, seen, !waiting.isEmpty else { return nil }
        return waiting.removeFirst()
    }
}
