import AppKit
import MusicOrganizerKit
import SwiftUI

/// Fix a song by hand: its names, its cover, its lyrics. The engine makes the change
/// (checked, journaled, undoable); this sheet only collects what the owner wants.
struct EditSheet: View {
    let track: Track
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var artist = ""
    @State private var albumArtist = ""
    @State private var album = ""
    @State private var genre = ""
    @State private var year = ""
    @State private var number = ""
    @State private var explicit = false
    @State private var lyrics = ""
    @State private var lyricsAsLoaded: String?
    @State private var coverFile: URL?
    @State private var saving = false
    @State private var problem: String?
    @State private var looking = false
    @State private var lyricsNote: String?
    @State private var tapping = false
    /// Whether the sheet is still there, for a save that ends after it's closed.
    @State private var sheet = StillOpen()

    private final class StillOpen { var isOpen = true }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit Details").font(.headline)
            HStack(alignment: .top, spacing: 18) {
                VStack(spacing: 8) {
                    Group {
                        if let coverFile, let image = NSImage(contentsOf: coverFile) {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                        } else {
                            CoverView(track: track, size: .medium, corner: 0)
                        }
                    }
                    .frame(width: 150, height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    Button("Choose Picture…", action: chooseCover)
                    if coverFile != nil {
                        Button("Keep the Old Cover") { coverFile = nil }.controlSize(.small)
                    }
                }
                Form {
                    TextField("Title", text: $title)
                    TextField("Artist", text: $artist)
                    TextField("Album", text: $album)
                    TextField("Album artist", text: $albumArtist)
                    TextField("Genre", text: $genre)
                    HStack {
                        TextField("Year", text: $year).frame(width: 130)
                        TextField("Track", text: $number).frame(width: 130)
                    }
                    Toggle("Explicit", isOn: $explicit)
                        .help(
                            "The E beside a song. For your own rips it was copied from the match "
                                + "on the music service, so a censored copy can be marked wrongly: untick it here.")
                }
                .frame(width: 380)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Lyrics").font(.subheadline.weight(.medium))
                    Spacer()
                    if looking { ProgressView().controlSize(.small) }
                    Button("Find Timed Lyrics", action: findLyrics)
                        .disabled(looking || lyricsAsLoaded == nil)
                        .help("Look this song up by its title and artist, and fill the box with what's found")
                    Button("Sync by Tapping…") { tapping = true }
                        .disabled(looking || LRC.words(of: lyrics).isEmpty)
                        .help("Play the song and tap as each line starts, to time the words yourself")
                }
                .controlSize(.small)
                TextEditor(text: $lyrics)
                    .font(.body.monospaced())
                    .frame(height: 190)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                    // Nor while others are looked for (2026-12-30): what was typed meanwhile went as they came.
                    .disabled(lyricsAsLoaded == nil || looking)
                Text(lyricsNote ?? (lyricsAsLoaded == nil
                    ? "Reading this song's lyrics…"
                    : "Type or paste the words. Lines that start with a time, like [01:23.45], light up "
                        + "as the song plays. Empty the box to remove the lyrics."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let problem {
                Text(problem).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Text("Edit → Undo (⌘Z) takes it back afterwards.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                // Once Save is pressed the change is on its way, and this doesn't take it back.
                Button(saving ? "Close" : "Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .help(saving ? "It goes on being saved. If it can't be, you're told." : "")
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 600)
        .sheet(isPresented: $tapping) {
            TapSyncSheet(track: track, words: LRC.words(of: lyrics)) { timed in
                lyrics = timed
                lyricsNote = "Timed by tapping. Save to keep it."
            }
            .environment(model)
            .dressed()
        }
        .onAppear { sheet.isOpen = true }
        .onDisappear { sheet.isOpen = false }
        .task {
            title = track.title
            artist = track.artist ?? ""
            albumArtist = track.albumArtist ?? ""
            album = track.album ?? ""
            genre = track.genre ?? ""
            year = track.year.map(String.init) ?? ""
            number = track.track.map(String.init) ?? ""
            explicit = track.explicit
            guard let (text, found) = await model.lyricsText(for: track) else {
                // An empty box read as a song with no lyrics, and words typed in it took their place.
                lyricsNote = "This song's lyrics couldn't be read just now, so they stay as they are. "
                    + "Close this and open it again to change them."
                return
            }
            lyrics = text
            lyricsAsLoaded = text
            if found {
                lyricsNote = "The song is shown with these, which were found for it and aren't saved with it. "
                    + "Change them to save them as yours, or empty the box and Save to take them away."
            }
        }
    }

    private func findLyrics() {
        looking = true
        lyricsNote = nil
        Task {
            let asked = await model.findLyrics(
                title: title.trimmingCharacters(in: .whitespaces),
                artist: artist.trimmingCharacters(in: .whitespaces),
                album: album.trimmingCharacters(in: .whitespaces), for: track)
            looking = false
            guard case .found(let text, let timed, let source) = asked else {
                if case .none = asked {
                    lyricsNote = "No lyrics were found for this title and artist. Check the names "
                        + "above, or type the words and use Sync by Tapping."
                } else {
                    lyricsNote = AppModel.lyricsNotAsked
                }
                return
            }
            lyrics = text
            let from = source.map { " from \($0)" } ?? ""
            lyricsNote = timed
                ? "Found timed lyrics\(from). Save to keep them."
                : "Found the words\(from), but not timed. Use Sync by Tapping to time them, or save as they are."
        }
    }

    private func chooseCover() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a picture for this song's cover. The picture itself isn't changed."
        if panel.runModal() == .OK { coverFile = panel.url }
    }

    private func save() {
        var changes: [String: Any] = [:]
        func text(_ key: String, _ new: String, _ old: String?) {
            let trimmed = new.trimmingCharacters(in: .whitespaces)
            if trimmed != (old ?? "") { changes[key] = trimmed.isEmpty ? NSNull() : trimmed }
        }
        text("title", title, track.title)
        text("artist", artist, track.artist)
        text("album_artist", albumArtist, track.albumArtist)
        text("album", album, track.album)
        text("genre", genre, track.genre)
        for (key, typed, old) in [("year", year, track.year), ("track", number, track.track)] {
            let trimmed = typed.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if old != nil { changes[key] = NSNull() }
            } else if let value = Int(trimmed) {
                if value != old { changes[key] = value }
            } else {
                problem = "\(key.capitalized) should be a number."
                return
            }
        }
        if explicit != track.explicit { changes["explicit"] = explicit }
        let newLyrics = lyricsAsLoaded != nil && lyrics != lyricsAsLoaded ? lyrics : nil
        if changes.isEmpty && newLyrics == nil && coverFile == nil {
            dismiss()
            return
        }
        saving = true
        problem = nil
        let sheet = sheet
        Task {
            do {
                try await model.saveEdit(
                    of: track, changes: changes, lyrics: newLyrics, coverFile: coverFile)
                if sheet.isOpen { dismiss() }
            } catch {
                // Closed meanwhile (2026-12-28): a change that couldn't be saved was lost with no word.
                guard sheet.isOpen else {
                    if model.saidLeftForLater(error, "The changes to “\(track.title)” Aren't Saved Yet") { return }
                    model.notice = "The changes to “\(track.title)” couldn't be saved: "
                        + error.localizedDescription
                    return
                }
                problem = error.localizedDescription
                saving = false
            }
        }
    }
}
