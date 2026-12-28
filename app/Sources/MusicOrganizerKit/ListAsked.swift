/// A list the app asks its engine for, and what's said in its place while it has nothing to show
/// (2026-12-28). Settings' lists said there was nothing ("Nothing has been deleted this way yet.",
/// "No device is paired yet.") from the moment they showed until the engine answered, and for good
/// when it couldn't: with the Mac busy that's seconds, and nothing told it from an empty list.
public enum ListAsked: Equatable, Sendable {
    /// Asked for, and not answered yet.
    case asking
    /// Answered: nothing listed is nothing there.
    case answered
    /// It couldn't be read. Try Again asks once more.
    case failed

    public func said(none: String) -> String {
        switch self {
        case .asking: "Looking…"
        case .answered: none
        case .failed: "This couldn't be read just now."
        }
    }
}
