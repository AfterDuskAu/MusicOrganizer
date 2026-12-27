import Foundation

/// Which lines of a list are picked, for a page that draws its own lines (Discover →
/// Downloads). It works the way a Mac list does: a click picks one line, ⌘-click adds a
/// line or takes it away, and Shift-click picks every line from the last one clicked to
/// this one.
public struct RowSelection: Equatable, Sendable {
    public enum Click: Sendable {
        /// A plain click: this line and no other.
        case one
        /// ⌘-click: this line joins the others, or leaves them.
        case toggle
        /// Shift-click: every line from the last one clicked to this one.
        case extend
    }

    public private(set) var chosen: Set<String> = []
    /// Where a Shift-click measures from: the last line clicked without Shift.
    private var anchor: String?

    public init() {}

    public var isEmpty: Bool { chosen.isEmpty }

    public func contains(_ id: String) -> Bool { chosen.contains(id) }

    /// A click on one line. `order` is every line on the page, top to bottom.
    public mutating func click(_ id: String, _ kind: Click, in order: [String]) {
        switch kind {
        case .one:
            chosen = [id]
            anchor = id
        case .toggle:
            if chosen.contains(id) {
                chosen.remove(id)
            } else {
                chosen.insert(id)
            }
            anchor = id
        case .extend:
            guard let from = anchor.flatMap({ order.firstIndex(of: $0) }),
                let to = order.firstIndex(of: id)
            else {
                // Nothing to measure from: the same as a plain click.
                chosen = [id]
                anchor = id
                return
            }
            chosen = Set(order[min(from, to)...max(from, to)])
        }
    }

    public mutating func clear() {
        chosen = []
        anchor = nil
    }

    /// Forget lines that are no longer on the page (moved, deleted, or searched away).
    public mutating func keep(only order: [String]) {
        chosen.formIntersection(order)
        if let anchor, !order.contains(anchor) { self.anchor = nil }
    }

    /// What a right-click or a drag on one line is about: every picked line when this is
    /// one of them, and otherwise this line alone. In the page's order.
    public func acting(on id: String, in order: [String]) -> [String] {
        guard chosen.contains(id) else { return [id] }
        return order.filter(chosen.contains)
    }
}

/// The order a table's columns are shown in, when the owner can drag them about.
public enum ColumnOrder {
    /// The columns as they should stand: `first` (one that never moves), then the ones
    /// the owner has put in an order, in that order, then any that aren't in it (a
    /// column added since), in their usual order. Names that are no longer columns are
    /// left out, and so is a name that comes twice.
    public static func arranged(kept: [String], all: [String], first: String) -> [String] {
        var seen: Set<String> = [first]
        var order = [first]
        for name in kept + all where all.contains(name) && seen.insert(name).inserted {
            order.append(name)
        }
        return order
    }
}

/// The song lists' columns made wider or narrower by the line between two headings (the
/// owner, 2026-12-21: "click and separate, to close space or separate it"). The columns
/// always fill the list exactly, so what one takes the others give: the one on the other
/// side of the line first, then the next along once that one is as narrow as it goes.
public enum ColumnWidths {
    /// Where the widths are kept, by column.
    public static let key = "songColumnWidths"

    /// A column: how wide it is, and the narrowest it can be made.
    public struct Column: Equatable, Sendable {
        public var width: Double
        public let least: Double

        public init(width: Double, least: Double) {
            (self.width, self.least) = (width, least)
        }
    }

    /// The columns' widths with the line after column `line` moved `by` points along
    /// (to the left when it's less than nothing), as far as there's room for.
    public static func dragged(_ columns: [Column], line: Int, by: Double) -> [Double] {
        var widths = columns.map(\.width)
        guard columns.indices.contains(line), columns.indices.contains(line + 1) else { return widths }
        let left = Array((0...line).reversed()), right = Array((line + 1)..<columns.count)
        let (growing, giving) = by > 0 ? (left, right) : (right, left)
        guard let takes = growing.first(where: { stretches(columns[$0]) }) else { return widths }
        var wanted = abs(by), taken = 0.0
        for column in giving where wanted > 0 && stretches(columns[column]) {
            let gives = min(wanted, max(0, widths[column] - columns[column].least))
            widths[column] -= gives
            wanted -= gives
            taken += gives
        }
        widths[takes] += taken
        return widths
    }

    private static func stretches(_ column: Column) -> Bool { column.least < .infinity }

    /// One that keeps its width whatever is dragged (the heart).
    public static func fixed(_ width: Double) -> Column { Column(width: width, least: .infinity) }
}

/// How many songs Most Played and Most Listened show (the owner, 2026-12-21, of the phone
/// player's choice of 25, 50, 100 or 200: "should be on the mac version too").
public enum MostCount {
    public static let key = "mostCount"
    public static let choices = [25, 50, 100, 200]
    /// What they always showed before there was a choice.
    public static let standard = 200

    public static func count(_ chosen: Int) -> Int { choices.contains(chosen) ? chosen : standard }
}

/// Several songs' ids carried by one drag. A drag carries one piece of text, so the ids
/// travel as its lines.
public enum DraggedSongs {
    public static func text(of ids: [String]) -> String {
        ids.joined(separator: "\n")
    }

    public static func ids(in dropped: [String]) -> [String] {
        dropped.flatMap { $0.split(separator: "\n").map(String.init) }
    }

    /// One thing dropped on a playlist in the sidebar (2026-12-25): a song's own file, which a row
    /// of every list of songs carries, or the ids that a line of the Downloads page does.
    public enum Dropped: Equatable, Sendable {
        case file(URL)
        case text(String)
    }

    /// The library's songs among what was dropped, in the order they came. Anything else (a file
    /// from somewhere else on the Mac, words from another app) is none of them.
    public static func songs(in dropped: [Dropped], of tracks: [Track], root: URL?) -> [Track] {
        guard let folder = root?.standardizedFileURL.path else { return [] }
        let byPath = Dictionary(tracks.map { ($0.path, $0) }) { first, _ in first }
        let byId = Dictionary(tracks.compactMap { track in track.trackId.map { ($0, track) } }) { first, _ in first }
        return dropped.flatMap { one -> [Track] in
            switch one {
            case .text(let text): return ids(in: [text]).compactMap { byId[$0] }
            case .file(let file):
                let path = file.standardizedFileURL.path
                guard path.hasPrefix(folder + "/") else { return [] }
                return byPath[String(path.dropFirst(folder.count + 1))].map { [$0] } ?? []
            }
        }
    }

    /// Those songs in the order their list had them, by the files of the rows that were dragged
    /// (2026-12-27: macOS hands over several songs in whatever order it has them ready, so two dragged
    /// onto a playlist went in either way round). Any that weren't among the rows come last, as they came.
    public static func ordered(_ songs: [Track], asRows paths: [String]) -> [Track] {
        let places = Dictionary(paths.enumerated().map { ($1, $0) }) { first, _ in first }
        return songs.enumerated()
            .sorted { (places[$0.element.path] ?? .max, $0.offset) < (places[$1.element.path] ?? .max, $1.offset) }
            .map(\.element)
    }
}
