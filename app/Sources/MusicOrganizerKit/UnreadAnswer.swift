import Foundation
import os

/// An answer of the engine's that the app couldn't read: one side gives something the other
/// doesn't expect. From 7 to 21 December 2026 no download could be started because a plan's
/// `disk_mb` was a decimal, and all anyone was told was that "the data couldn't be read because
/// it isn't in the correct format", and where the answer wasn't needed, nothing at all. So it's
/// said here, once for all of them, by the request's name and the field's: in the log, and in
/// the words on the screen. **Never anything the answer said**: it may name a song or a file.
enum UnreadAnswer {
    private static let log = Logger(subsystem: "org.musicorganizer.app", category: "engine")
    /// What's been logged: a list asked for every second says it once.
    private static let said = OSAllocatedUnfairLock(initialState: Set<String>())

    static func error(_ method: String, _ error: Error) -> RPCError {
        let what = "\(method): \(reason(error))"
        if said.withLock({ $0.insert(what).inserted }) {
            log.error("an answer couldn't be read: \(what, privacy: .public)")
        }
        return RPCError(
            code: RPCError.unread,
            message: "Bear Media couldn't read its engine's answer (\(what)). Quit Bear Media "
                + "completely and open it again. If it goes on, it's a fault in the app, and what's "
                + "in the brackets says where.")
    }

    /// "summary.diskMb isn't what was expected", "jobs[].state is missing".
    static func reason(_ error: Error) -> String {
        switch error as? DecodingError {
        case .typeMismatch(_, let at): "\(path(at.codingPath)) isn't what was expected"
        case .valueNotFound(_, let at): "\(path(at.codingPath)) is empty"
        case .keyNotFound(let key, let at): "\(path(at.codingPath + [key])) is missing"
        case .dataCorrupted(let at): "\(path(at.codingPath)) can't be read"
        default: "it can't be read"
        }
    }

    /// The app's own names for the fields on the way there. A place in a list is `[]`, and a
    /// name that came with the answer (a song's id in a table of them) isn't given.
    private static func path(_ keys: [CodingKey]) -> String {
        var path = ""
        for key in keys {
            if key.intValue != nil {
                path += "[]"
            } else {
                let ours = String(describing: type(of: key)).hasSuffix("Keys")
                path += (path.isEmpty ? "" : ".") + (ours ? key.stringValue : "…")
            }
        }
        return path.isEmpty ? "it" : path
    }
}
