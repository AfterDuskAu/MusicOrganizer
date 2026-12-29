import Foundation

/// One timed line of lyrics.
public struct LyricLine: Identifiable, Equatable, Sendable {
    public let id: Int
    public let time: Double  // seconds from the start of the song
    public let text: String  // "" is a pause between verses
}

/// Timed lyrics in the `.lrc` format: `[01:23.45]A line`. A line may carry several
/// times (a repeated chorus); tags like `[ar:…]` are skipped. One tag means something for the
/// times: `[offset:500]` says every line comes half a second sooner than it's written
/// (2026-12-23; until then those lyrics ran early or late).
public enum LRC {
    public static func parse(_ text: String) -> [LyricLine] {
        var found: [(time: Double, text: String)] = []
        var sooner = 0.0
        for raw in text.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw.trimmingCharacters(in: .whitespaces))
            var times: [Double] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let stamp = rest[rest.index(after: rest.startIndex)..<close]
                guard let time = seconds(stamp) else {
                    if let offset = offsetTag(stamp) { sooner = offset }
                    break
                }
                times.append(time)
                rest = rest[rest.index(after: close)...]
            }
            let words = rest.trimmingCharacters(in: .whitespaces)
            for time in times { found.append((time, words)) }
        }
        found.sort { $0.time < $1.time }
        return found.enumerated().map {
            LyricLine(id: $0, time: sooner == 0 ? $1.time : max(0, $1.time - sooner), text: $1.text)
        }
    }

    /// The line being sung at `time`: the last one that has started. Nil before the first.
    public static func current(at time: Double, in lines: [LyricLine]) -> Int? {
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].time <= time { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }

    /// The words alone: each line of `text` without its time stamps, blank lines and
    /// tags like `[ar:…]` left out. This is what tap-along syncing starts from.
    public static func words(of text: String) -> [String] {
        var found: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw.trimmingCharacters(in: .whitespaces))
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                rest = rest[rest.index(after: close)...]
            }
            let line = rest.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { found.append(line) }
        }
        return found
    }

    /// Timed lyrics as text: one `[mm:ss.xx]words` line for each line with its time.
    public static func text(of timed: [(time: Double, text: String)]) -> String {
        timed.map { line in
            let hundredths = Int(bounded: (max(0, line.time) * 100).rounded())
            return String(
                format: "[%02d:%02d.%02d]%@", hundredths / 6000, hundredths / 100 % 60,
                hundredths % 100, line.text)
        }.joined(separator: "\n")
    }

    /// "offset:+500" → 0.5: thousandths of a second, as seconds. Nil for any other tag.
    private static func offsetTag(_ tag: Substring) -> Double? {
        let parts = tag.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "offset",
            let thousandths = Double(parts[1].trimmingCharacters(in: .whitespaces)), thousandths.isFinite
        else { return nil }
        return thousandths / 1000
    }

    /// "01:23.45" or "1:23" → seconds, and "01:23:45", as some write the hundredths: the engine
    /// takes those too, and saved them as timed (2026-12-29: they never lit up). Nil for anything
    /// else, such as "ar:Name".
    private static func seconds(_ stamp: Substring) -> Double? {
        var parts = stamp.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 3, (1...3).contains(parts[2].count), parts[2].allSatisfy(\.isNumber),
            parts[1].allSatisfy(\.isNumber)
        {
            parts = [parts[0], "\(parts[1]).\(parts[2])"]
        }
        guard parts.count == 2, let minutes = Int(parts[0]), minutes >= 0,
            parts[1].first?.isNumber == true, let secs = Double(parts[1]), secs >= 0
        else { return nil }
        return Double(minutes) * 60 + secs
    }
}
