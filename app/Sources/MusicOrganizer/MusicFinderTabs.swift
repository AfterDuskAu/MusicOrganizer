import MusicOrganizerKit
import SwiftUI

/// Music Finder → Covers & Remixes: remixes and covers of songs the owner has, that they
/// don't have. The same cards as What's New. It asks by itself the first time it's opened.
struct RemixesView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("remixesCount") private var count = 50

    var body: some View {
        let page = model.remixes
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Covers & Remixes").font(.title2.weight(.semibold)).heading()
                    Text("Remixes and covers of songs you have, starting from what you've played lately.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if page.renewing { ProgressView().controlSize(.small) }
                Picker("How many", selection: $count) {
                    ForEach([10, 50, 100], id: \.self) { Text("\($0) songs").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(page.working)
                Button("Different Songs", systemImage: "arrow.triangle.2.circlepath") {
                    page.find([.library], count: count, different: true)
                }
                .disabled(page.working)
                .help("Start from other songs in your library")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            PicksView(
                page: page,
                empty: "No remixes or covers were found. Try Different Songs.",
                waiting: "Looking for remixes and covers of your songs…")
        }
        .task(id: model.phase) {
            if !page.hasAsked, model.phase == .ready { page.find([.library], count: count) }
        }
        .onChange(of: count) { page.find([.library], count: count) }
    }
}

/// Music Finder → Playlists: playlists on the music service around what the owner has
/// been playing. A click reads one on the Import Playlists page.
struct FoundPlaylistsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let opened = model.openedPlaylist {
            FoundPlaylistPage(playlist: opened)
        } else {
            list
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Playlists").font(.title2.weight(.semibold)).heading()
                    Text("Playlists around the songs you've played lately and play most. It moves on as you listen.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                // The ones here stay until the new ones have come.
                if model.findingPlaylists, !model.foundPlaylists.isEmpty { ProgressView().controlSize(.small) }
                Button("Different Playlists", systemImage: "arrow.triangle.2.circlepath") {
                    model.findPlaylists(different: true)
                }
                .disabled(model.findingPlaylists)
                .help("Start from other songs of yours")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            if model.findingPlaylists, model.foundPlaylists.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Looking for playlists around your songs…")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let problem = model.playlistsProblem {
                Message(symbol: "exclamationmark.triangle", title: "That didn't work", text: problem) {
                    Button("Try Again") { model.findPlaylists() }
                }
                .againWithTheInternet { model.findPlaylists() }
            } else if model.foundPlaylists.isEmpty {
                Text(model.playlistsNote ?? "No playlists were found. Try Different Playlists.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(40)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 168, maximum: 220), spacing: 18)],
                        alignment: .leading, spacing: 20
                    ) {
                        ForEach(model.foundPlaylists) { playlist in
                            Button { model.open(playlist) } label: { card(playlist) }
                                .buttonStyle(.plain)
                                .help("Open this playlist: see its songs, and play them")
                        }
                    }
                    .padding(20)
                }
                .keepsItsPlace()
            }
        }
        // Asked the first time the tab is opened; and again when it's come to afresh, if a song
        // has been played through since (`AppModel.cameTo`): it follows what's being listened to.
        .task(id: model.phase == .ready) {
            if model.phase == .ready, !model.playlistsAsked { model.findPlaylists() }
        }
    }

    private func card(_ playlist: FoundPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // A square the picture fills, whatever its own shape: a wide one (a video's
            // frame) spilled over the next card when it sized the card itself.
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    WebPicture(
                        address: playlist.thumbnail, symbol: "music.note.list", size: CGSize(width: 220, height: 220))
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
            Text(playlist.title).fontWeight(.medium).lineLimit(1)
            if let author = playlist.author {
                Text(author).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(playlist.why).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}

/// One found playlist, opened (the owner, 2026-10-08): its songs, with Play All, and on
/// each song the same Queue and Download as any song found. Opening it downloads nothing.
struct FoundPlaylistPage: View {
    let playlist: FoundPlaylist
    @Environment(AppModel.self) private var model

    var body: some View {
        let songs = model.playlistSongs
        let results = songs.map(\.result)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                BackButton(help: "Back to the playlists") { model.closePlaylist() }
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.title).font(.title2.weight(.semibold)).heading().lineLimit(1)
                    Text(about(songs.count)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("Play All", systemImage: "play.fill") {
                    model.player.play(results.map(\.track), startAt: 0)
                }
                .buttonStyle(.borderedProminent)
                .disabled(songs.isEmpty)
                Button("Import as a Playlist…", systemImage: "square.and.arrow.down.on.square") {
                    model.importOpenedPlaylist()
                }
                .disabled(songs.isEmpty || model.importing.isBusy)
                .help(
                    model.importing.isBusy
                        ? "Import Playlists is busy with another playlist. Once it's done, or stopped "
                            + "there, this one can be imported."
                        : "Make this one of your own playlists, on Import Playlists. Its songs are "
                            + "downloaded only when you say so there.")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            if model.readingPlaylist {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Reading the playlist…")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let problem = model.playlistProblem2 {
                Message(symbol: "exclamationmark.triangle", title: "That didn't work", text: problem) {
                    Button("Try Again") { model.open(playlist) }
                    Button("Back") { model.closePlaylist() }
                }
                .againWithTheInternet { model.open(playlist) }
            } else {
                if let note = model.playlistKidsNote {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                    Divider()
                }
                List {
                    ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                        ResultRow(
                            result: results[index],
                            owned: model.everything.videoIDs.contains(song.videoId),
                            download: { model.download(song) }
                        ) {
                            model.player.play(results.map(\.track), startAt: index)
                        }
                    }
                }
                .scrollContentBackground(Theme.current.listBackground)
            }
        }
    }

    private func about(_ count: Int) -> String {
        var parts: [String] = []
        if let author = playlist.author { parts.append("By \(author)") }
        if count > 0 { parts.append(count == 1 ? "1 song" : "\(count) songs") }
        parts.append("Nothing is saved unless you click Download")
        return parts.joined(separator: " · ")
    }
}
