import Foundation

/// A folder that isn't a library: the engine's own words for it name its command and an option of the
/// command line, which nobody using the app has (2026-12-28).
public enum LibraryTrouble {
    private static let said = " isn't a Bear Media library. Create one with"

    public static func isNotALibrary(_ problem: String) -> Bool { problem.contains(said) }

    /// What the page says of a problem with opening the library.
    public static func words(_ problem: String) -> String {
        guard let end = problem.range(of: said)?.lowerBound else { return problem }
        let folder = (String(problem[..<end]) as NSString).lastPathComponent
        return "“\(folder)” isn't a Bear Media library. The folder to choose is the one Bear Media made, with "
            + "a Music folder inside it. If you haven't one yet, make a new library."
    }
}
