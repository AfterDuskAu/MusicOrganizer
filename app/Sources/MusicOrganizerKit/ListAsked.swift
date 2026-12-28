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
    /// A list put together from several (Recommended's genres): with nothing to show, it's an answer
    /// only once every one of them has answered.
    public static func of(shown: Int, answered: Int, asked: Int) -> ListAsked {
        shown == 0 && answered < asked ? .failed : .answered
    }
}

/// What a Finder's search that found nothing says (2026-12-28: TMDB not answering, or one of the
/// app's own plugins never read, was "Nothing was found", as if they had none).
public enum NothingFound {
    /// `problems`: the plugins that couldn't be asked. `tmdbAnswered`: false when TMDB was asked and
    /// didn't answer. `unread`: one of the app's own plugins, with lists of this kind, hasn't been read
    /// yet. `failed`: it isn't known that there's nothing, so Try Again is offered.
    public static func said(
        words: String, problems: [StreamsAnswer.Problem], tmdbAnswered: Bool, unread: Bool
    ) -> (problem: String, failed: Bool) {
        if let first = problems.first { return ("\(first.addon): \(first.message)", true) }
        let none = "Nothing was found for “\(words)”"
        if !tmdbAnswered { return (none + " just now: TMDB couldn't be asked.", true) }
        if unread { return (none + " just now: one of your plugins couldn't be read yet.", true) }
        return (none + ".", false)
    }
}
