import Foundation

/// How a list of songs is sorted by its headings: the column's own name, and which way.
/// Nothing is the list's own order (a playlist's, or the newest first).
public struct ColumnSort: Equatable, Sendable {
    public let column: String
    public let ascending: Bool

    public init(column: String, ascending: Bool) {
        self.column = column
        self.ascending = ascending
    }

    /// A heading was clicked: macOS sorts by it one way, then the other, and then the first
    /// way again. The third click goes back to the list's own order instead (2026-12-23):
    /// there was no way back to it, and a playlist can only be rearranged in its own order.
    public static func clicked(from before: ColumnSort?, to now: ColumnSort) -> ColumnSort? {
        guard let before, before.column == now.column, !before.ascending, now.ascending else { return now }
        return nil
    }
}
