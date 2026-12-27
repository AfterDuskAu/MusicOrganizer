import AppKit
import MusicOrganizerKit
import SwiftUI
import UniformTypeIdentifiers

/// The downloads being dragged to the sidebar: onto one of Music's own lists (into the main library),
/// onto Downloads (back out of it), or onto a playlist.
///
/// A line of the Downloads page carries its song's file for the Finder as macOS's promise of a copy,
/// so another app is never handed the library's own file. **Beside a promise, macOS gives SwiftUI's
/// drop nothing else that's carried:** the drop is taken, with an empty list. From 10 October, when
/// the file was added, to 27 December 2026, a download dragged onto Songs went nowhere, with nothing
/// said. So what's dragged is marked with a kind of the app's own, which is all the sidebar's rows
/// look for, and which downloads they are is kept here from the moment the drag begins: the song
/// lists' rows too, since SwiftUI doesn't read a kind that isn't one macOS knows. There's one drag at
/// a time, and nothing else is marked so.
struct CarriedDownloads: Transferable {
    let ids: [String]

    static let kind = UTType(exportedAs: "org.musicorganizer.app.downloads")
    /// What a song list's row, which is AppKit's and makes no promise, is marked with.
    static let mark = NSPasteboard.PasteboardType(kind.identifier)

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: kind) { data in
            CarriedDownloads(ids: DraggedSongs.ids(in: [String(decoding: data, as: UTF8.self)]))
        }
    }

    /// The downloads of the last drag begun, on the Downloads page or in a list of songs.
    @MainActor private static var begun: [String] = []

    /// The files of the rows of the last drag begun in a list of songs, as that list has them.
    @MainActor private(set) static var rows: [String] = []

    /// A drag of these rows begins in a list of songs: they're marked already, and the downloads among
    /// them are remembered (none, when there are none).
    @MainActor static func begin(_ songs: [Track]) {
        begun = songs.filter(\.isDownload).compactMap(\.trackId)
        rows = songs.map(\.path)
    }

    /// A drag of these begins on the Downloads page: `carried` is marked with them.
    @MainActor static func begin(_ ids: [String], in carried: NSItemProvider) {
        (begun, rows) = (ids, [])
        let text = DraggedSongs.text(of: ids)
        carried.registerDataRepresentation(forTypeIdentifier: kind.identifier, visibility: .ownProcess) { done in
            done(Data(text.utf8), nil)
            return nil
        }
    }

    /// Where macOS keeps what's being dragged. (`Bench` puts its own made-up drag here.)
    @MainActor static var board = NSPasteboard(name: .drag)

    /// Which downloads were let go of: what the drop says, or, when a promise kept it quiet, the ones
    /// that drag began with. They're one drop's, and forgotten with it; and only a drag that's marked
    /// has any, since one of these let go outside the app leaves them behind (a picture dragged here
    /// from a browser next comes as an empty list too).
    @MainActor static func ids(in dropped: [CarriedDownloads]) -> [String] {
        defer { begun = [] }
        guard dropped.isEmpty else { return dropped.flatMap(\.ids) }
        return board.types?.contains(mark) == true ? begun : []
    }
}
