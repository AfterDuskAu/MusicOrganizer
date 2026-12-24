import Foundation

/// The next song's file, read once while the one before it ends (2026-12-25), so that it's in the
/// Mac's memory when it starts. Read from the disk only as it started, there was a silence of 0.3 to
/// 1.7 seconds between two songs on the start-up disk, a spinning one (measured with made-up songs);
/// read before, 0.2, which is the player's own.
///
/// macOS keeps what was read, not the app: a song chosen in its place costs nothing.
public enum ReadAhead {
    /// A song is read whole. Of anything bigger (a saved video) only what's asked for first: its
    /// start, and its end, where the list of what's in it may be.
    static let whole: UInt64 = 32_000_000
    static let start: UInt64 = 8_000_000
    static let end: UInt64 = 2_000_000

    static func parts(ofSize size: UInt64) -> [Range<UInt64>] {
        size <= whole ? [0..<size] : [0..<start, (size - end)..<size]
    }

    /// Read it, a megabyte at a time, and keep nothing. How much was read: nothing of a file that
    /// can't be, which is said when it's played.
    @discardableResult
    public static func read(_ file: URL) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: file), let size = try? handle.seekToEnd() else { return 0 }
        defer { try? handle.close() }
        var read: UInt64 = 0
        for part in parts(ofSize: size) {
            guard (try? handle.seek(toOffset: part.lowerBound)) != nil else { return read }
            var left = part.upperBound - part.lowerBound
            while left > 0 {
                let got = autoreleasepool { (try? handle.read(upToCount: Int(min(left, 1_000_000))))?.count ?? 0 }
                guard got > 0 else { return read }
                read += UInt64(got)
                left -= min(left, UInt64(got))
            }
        }
        return read
    }
}
