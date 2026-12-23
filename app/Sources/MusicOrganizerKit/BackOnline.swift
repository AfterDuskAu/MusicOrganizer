/// Whether the internet has just come back (2026-12-23): told each time what macOS says of the
/// network, it answers true once, as it's reachable again after not being. The app starts out
/// taking it to be there, so a start with everything as it should be isn't a coming back.
public struct BackOnline: Sendable {
    /// Whether macOS says the internet can be reached.
    public private(set) var reachable = true

    public init() {}

    public mutating func now(_ isReachable: Bool) -> Bool {
        defer { reachable = isReachable }
        return isReachable && !reachable
    }
}
