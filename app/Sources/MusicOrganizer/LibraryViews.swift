import MusicOrganizerKit
import SwiftUI

extension Track {
    // Never-nil values, so a table column can sort by them.
    var sortDuration: Double { durationS ?? 0 }
    var sortYear: Int { year ?? 0 }
    var sortGenre: String { genre ?? "" }
    var sortAdded: String { acquired ?? "" }
    /// "MP3 320", "AAC 128": what the audio is, for the Quality column.
    var quality: String {
        let kind = (format == "140" ? "aac" : format ?? "").uppercased()
        return [kind, bitrateKbps.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
    }
    /// "1 Oct 2026": the day the song came into the library.
    @MainActor
    var addedDay: String { acquired.map(AddedDays.day(of:)) ?? "" }
}

/// The day each "added" time falls on, worked out once. A table asks for it whenever a
/// row comes into view, and reading the time afresh each time (with a reader made for
/// the purpose) was the dearest thing in a row: a fifth of a second in every eight
/// showings of a song list (profiled 2026-10-08).
@MainActor
private enum AddedDays {
    private static var known: [String: String] = [:]
    private static let reader = ISO8601DateFormatter()

    static func day(of time: String) -> String {
        if let day = known[time] { return day }
        let day = reader.date(from: time)?.formatted(date: .abbreviated, time: .omitted) ?? ""
        known[time] = day
        return day
    }
}

// MARK: lists of songs

/// The columns of a song table that can be shown or hidden: the same choice for every
/// list, made from the menu bar (View → Columns).
enum SongColumns {
    /// (saved name, title)
    static let optional: [(id: String, title: String)] = [
        ("artist", "Artist"), ("album", "Album"), ("year", "Year"), ("genre", "Genre"),
        ("quality", "Quality"), ("added", "Added"), ("plays", "Plays"), ("time", "Time"),
        // How long the song has been listened to, here and on a paired phone (2026-10-10).
        ("listened", "Listened"),
    ]
    /// Hidden until the owner asks for them.
    static let hiddenAtFirst: Set<String> = ["genre", "quality", "added", "listened"]
    /// Each column's width. They're all set but the title's, which takes what the others
    /// leave, so the columns are in the same places in every list, however long the
    /// names are and whenever the list is opened (owner, 2026-10-02).
    static let widths: [String: CGFloat] = [
        "artist": 190, "album": 210, "year": 46, "genre": 110, "quality": 70, "added": 90,
        "plays": 40, "time": 52, "listened": 104,
    ]
    static let favouriteWidth: CGFloat = 20
    static let titleLeast: CGFloat = 200

    static func isShown(_ id: String, in columns: TableColumnCustomization<TrackRow>) -> Bool {
        switch columns[visibility: id] {
        case .visible: true
        case .hidden: false
        default: !hiddenAtFirst.contains(id)
        }
    }
}

/// View → Columns in the menu bar: what's shown beside each song, in every list.
struct ColumnsMenu: View {
    @AppStorage("songColumns") private var columns = TableColumnCustomization<TrackRow>()

    var body: some View {
        Menu("Columns") {
            ForEach(SongColumns.optional, id: \.id) { column in
                Toggle(column.title, isOn: Binding(
                    get: { SongColumns.isShown(column.id, in: columns) },
                    set: { columns[visibility: column.id] = $0 ? .visible : .hidden }))
            }
        }
    }
}

/// One line of a song table. Its id is its place in the list before any search or sort,
/// because a playlist may hold the same song twice. In a playlist it's the place in the
/// playlist itself, where a song whose file has gone leaves a gap.
struct TrackRow: Identifiable, Equatable, Sendable {
    let id: Int
    let track: Track
    let plays: Int
    /// Seconds spent listening to the song.
    let listened: Double
}

/// Which songs a list shows.
enum SongSource: Hashable, Sendable {
    case all, favourites, recentlyAdded, mostPlayed, mostListened, unconfirmed, downloads, videos
    case playlist(String)
}

/// Everything a list's rows are worked out from. The rows are only worked out again
/// when one of these changes: never because of a click or a redraw (Fix A-1).
private struct RowsKey: Hashable {
    let source: SongSource
    let active: Bool
    let library: Int
    let plays: Int
    /// The listening times' version while the Listened column shows, and -1 while it
    /// doesn't: a time that nobody can see changing doesn't work the list out again.
    let listened: Int
    let members: [String]  // the favourites, or a playlist's songs, in order
    let search: String
    let sort: [String]
    /// How many songs Most Played and Most Listened show, and 0 for every other list.
    let most: Int
}

/// A page of songs: every list in the app (all songs, favourites, a playlist…) is one.
struct SongList: View {
    let source: SongSource
    let title: String
    let empty: String
    var note: String?
    /// False while another page is showing: the list keeps its place but does no work.
    let isActive: Bool

    @Environment(AppModel.self) private var model
    @State private var rows: [TrackRow] = []
    @State private var total = 0
    /// How many of a playlist's songs aren't in the library any more: their files have gone.
    @State private var missing = 0
    /// What a search in Songs would find under Downloads as well, while they're kept apart.
    @State private var inDownloads = 0
    @State private var ready = false
    @State private var selection = Set<Int>()
    /// The whole list the selection's places are in, before any search (`PickedSongs`).
    @State private var listed: [Track] = []
    /// The same for a playlist: its songs' ids, as they were when these places were picked.
    @State private var pickedIn: [String] = []
    @State private var sortOrder: [KeyPathComparator<TrackRow>] = []
    /// Which columns show, and in what order: the owner's choice, kept for every list.
    @AppStorage("songColumns") private var columns = TableColumnCustomization<TrackRow>()
    /// Settings → Player: how many songs Most Played and Most Listened show.
    @AppStorage(MostCount.key) private var most = MostCount.standard

    private var playlist: Playlist? {
        if case .playlist(let id) = source { model.playlist(id) } else { nil }
    }

    private var key: RowsKey {
        let members: [String] =
            switch source {
            case .favourites: model.listening.favourites
            case .playlist: playlist?.trackIds ?? []
            default: []
            }
        return RowsKey(
            source: source, active: isActive, library: model.libraryVersion,
            plays: model.playsVersion, listened: showsListened ? model.listenedVersion : -1,
            members: members, search: model.searchText,
            sort: sortOrder.map { "\($0.keyPath) \($0.order)" },
            most: [.mostPlayed, .mostListened].contains(source) ? MostCount.count(most) : 0)
    }

    /// Most Listened is ordered by the time, so it always shows it; every other list
    /// shows it when the owner has switched the column on.
    private var showsListened: Bool {
        source == .mostListened || SongColumns.isShown("listened", in: columns)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if source == .all { SongsSearchBar(isActive: isActive) }
            Divider()
            if !ready {
                Color.clear
            } else if total == 0 {
                Text(empty)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // The table stays while a search finds nothing, out of sight under the
                // words that say so. Taken away, it was made afresh (every cell on
                // screen) when the search next found something: the letter after a
                // slip of the finger held the app a tenth of a second (2026-10-10).
                ZStack {
                    table
                        .opacity(rows.isEmpty ? 0 : 1)
                        .allowsHitTesting(!rows.isEmpty)
                        .accessibilityHidden(rows.isEmpty)
                    if rows.isEmpty {
                        ContentUnavailableView.search(text: model.searchText)
                            // It fills the page: left at its own height, the whole page (its
                            // heading too) sat in the middle of the window, under a gap.
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .task(id: key) { await workOutRows() }
    }

    /// Filter and sort off the main thread, then show the result in one go.
    private func workOutRows() async {
        guard isActive else { return }
        let (source, sortOrder, search) = (source, sortOrder, model.searchText)
        let (library, everything) = (model.library, model.everything)
        let (plays, downloaded, videos) = (model.listening.plays, model.downloaded, model.videos)
        // Only read while its column shows: hidden, every row says nothing, so a time
        // that changes makes no row different and nothing is drawn again.
        let listened = showsListened ? model.listening.listened ?? [:] : [:]
        let (members, most) = (key.members, key.most)
        let elsewhere = source == .all && !search.isEmpty && model.keepDownloadsSeparate ? downloaded : []
        let worked = await Task.detached(priority: .userInitiated) {
            () -> (rows: [TrackRow], listed: [Track], total: Int, missing: Int, inDownloads: Int) in
            // A playlist's lines keep their places in it; every other list has no gaps.
            var lines: [(place: Int, track: Track)] = []
            let tracks: [Track] =
                switch source {
                case .all: library.tracks
                case .recentlyAdded: library.recentlyAdded()
                case .mostPlayed: library.mostPlayed(plays, limit: most)
                case .mostListened: library.mostListened(listened, limit: most)
                case .unconfirmed: library.unconfirmed
                case .downloads: downloaded
                case .videos: videos
                case .favourites: everything.tracks(withIDs: members)
                case .playlist: []
                }
            if case .playlist = source {
                lines = everything.lines(withIDs: members)
            } else {
                lines = tracks.enumerated().map { ($0.offset, $0.element) }
            }
            let wanted = Set(everything.filter(lines.map(\.track), search).map(\.path))
            var rows: [TrackRow] = []
            rows.reserveCapacity(lines.count)
            for (place, track) in lines where wanted.contains(track.path) {
                let count = track.trackId.flatMap { plays[$0]?.count } ?? 0
                let time = track.trackId.flatMap { listened[$0] } ?? 0
                rows.append(TrackRow(id: place, track: track, plays: count, listened: time))
            }
            // No column chosen: the list's own order (a playlist's, or newest first).
            var missing = 0
            if case .playlist = source { missing = members.count - lines.count }
            return (
                sortOrder.isEmpty ? rows : rows.sorted(using: sortOrder), tracks, lines.count, missing,
                everything.filter(elsewhere, search).count
            )
        }.value
        guard !Task.isCancelled else { return }
        // What's picked stays the songs that were picked. A playlist's own changes set it, and which
        // songs its places are among (`pickedIn`).
        let picked: Set<Int>
        if case .playlist = source {
            picked = PickedSongs.following(selection, from: pickedIn, to: members)
            pickedIn = members
        } else {
            picked = PickedSongs.following(selection, from: listed, to: worked.listed)
            listed = worked.listed
        }
        if selection != picked { selection = picked }
        // Only what's different is set: a list shown again with the same songs in it
        // would otherwise have its table go through every row again.
        if rows != worked.rows { rows = worked.rows }
        if total != worked.total { total = worked.total }
        if inDownloads != worked.inDownloads { inDownloads = worked.inDownloads }
        if !ready { ready = true }
        // More missing than there were: said once it has been so for two seconds. A download is in
        // its playlist a moment before it's among the library's songs, and "1 song's file is
        // missing", with a button that takes it off, showed for that moment (2026-12-23).
        if worked.missing > missing {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
        }
        if missing != worked.missing { missing = worked.missing }
    }

    private func counted(_ total: Int) -> String {
        let (one, many) = source == .videos ? ("video", "videos") : ("song", "songs")
        return total == 1 ? "1 \(one)" : "\(total.formatted()) \(many)"
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.title2.weight(.semibold)).heading().lineLimit(1)
                    Text(counted(total))
                        .foregroundStyle(.secondary)
                    if let more = Library.moreInDownloads(inDownloads) {
                        Button(more) { model.goTo = .downloads }
                            .buttonStyle(.link)
                            .help("Songs kept under Downloads that match this search")
                    }
                }
                if let note {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                }
                missingLine
            }
            Spacer()
            Button("Play", systemImage: "play.fill") { model.player.play(rows.map(\.track)) }
                .mainButton()
                .help("Play these songs in order")
                .disabled(rows.isEmpty)
            Button("Shuffle", systemImage: "shuffle") { model.player.playShuffled(rows.map(\.track)) }
                .help("Play these songs in a random order")
                .disabled(rows.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// Said under a playlist's name when some of its songs' files have gone, with a button to
    /// take them off the playlist. With none of its songs here there's no button: a drive that
    /// isn't there yet looks just the same.
    @ViewBuilder
    private var missingLine: some View {
        if let playlist, let words = Playlist.missingNote(missing) {
            HStack(spacing: 6) {
                Text(words)
                if total > 0 {
                    Button("Remove") {
                        let here = Set(model.everything.lines(withIDs: playlist.trackIds).map(\.place))
                        model.setTracks(
                            playlist.trackIds.enumerated().filter { here.contains($0.offset) }.map(\.element),
                            of: playlist)
                        selection = []
                    }
                    .controlSize(.small)
                    .help("Take what's missing off this playlist. The rest stays as it is.")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    /// The list as a table of AppKit's own (`SongTable`): the rows on screen are all
    /// it ever makes.
    private var table: some View {
        SongTable(
            rows: rows, selection: $selection, sortOrder: $sortOrder,
            shown: Set(SongColumns.optional.map(\.id).filter { SongColumns.isShown($0, in: columns) })
                .union(showsListened ? ["listened"] : []),
            playing: model.player.current?.id, isPlaying: model.player.isPlaying,
            favourites: model.favourites, covers: Covers.shared.changes, model: model,
            setShown: { columns[visibility: $0] = $1 ? .visible : .hidden },
            primary: { place in model.player.play(rows.map(\.track), startAt: place) },
            menu: { ids in AnyView(menu(for: ids)) },
            reorder: ordered.map { playlist in { places, to in move(places, to: to, in: playlist) } })
    }

    /// The playlist this list is, while it shows every line of it (that has a file) in the
    /// playlist's own order: not sorted by a column and not searched. Only then does a place
    /// on screen mean one in the playlist, for Move Up, Move Down and a drag.
    private var ordered: Playlist? {
        guard let playlist, playlist.trackIds.count == total + missing, sortOrder.isEmpty,
            model.searchText.isEmpty, rows.count == total
        else { return nil }
        return playlist
    }

    /// Lines dragged to a new place in the playlist: the table's rows, and the row they
    /// were dropped above. A row's id is its place in the playlist. They stay picked
    /// where they land.
    private func move(_ dragged: IndexSet, to row: Int, in playlist: Playlist) {
        let places = IndexSet(dragged.filter(rows.indices.contains).map { rows[$0].id })
        let place = rows.indices.contains(row) ? rows[row].id : playlist.trackIds.count
        let (ids, at) = playlist.moving(places, to: place)
        guard ids != playlist.trackIds else { return }
        model.setTracks(ids, of: playlist)
        pickedIn = ids
        selection = Set(at..<(at + places.filter(playlist.trackIds.indices.contains).count))
    }

    @ViewBuilder
    private func menu(for ids: Set<Int>) -> some View {
        let picked = rows.filter { ids.contains($0.id) }
        if let first = picked.first, let index = rows.firstIndex(where: { $0.id == first.id }) {
            SongActions(songs: picked.map(\.track)) {
                let places = rows.indices.filter { ids.contains(rows[$0].id) }
                guard let wanted = PickedSongs.toPlay(rows.map(\.track), picked: places) else { return }
                model.player.play(wanted.songs, startAt: wanted.startAt)
            }
            .environment(model)
            if let playlist, playlist.trackIds.count == total + missing {
                Divider()
                // Row ids are places in the playlist, so these act on exactly those lines.
                Button("Remove from This Playlist") {
                    let kept = playlist.trackIds.enumerated().filter { !ids.contains($0.offset) }
                    model.setTracks(kept.map(\.element), of: playlist)
                    selection = []
                }
                if picked.count == 1, ordered != nil {
                    // Above the line before it, and above the line after the next one.
                    Button("Move Up") { move([index], to: index - 1, in: playlist) }
                        .disabled(index == 0)
                    Button("Move Down") { move([index], to: index + 2, in: playlist) }
                        .disabled(index >= rows.count - 1)
                }
            }
        }
    }

}

/// What can be done with the songs picked in a list: the right-click menu every list of
/// songs shares.
struct SongActions: View {
    let songs: [Track]
    /// The album whose page the list is on: there's no going to it from there.
    var on: Album.ID?
    let play: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Play", action: play)
        Button("Play Next") { model.player.queueNext(songs) }
        Button("Add to Queue") { model.player.queueLast(songs) }
        Divider()
        // Downloads kept apart can be moved into the main library, and back. First of these, and by
        // the name of the list they go to: as "Move to Library", further down, the owner couldn't
        // find it (2026-12-27).
        let downloads = songs.filter(\.isDownload)
        if model.keepDownloadsSeparate, !downloads.isEmpty {
            let ids = downloads.compactMap(\.trackId)
            if downloads.allSatisfy(model.isMoved) {
                Button("Move Back to Downloads") { model.moveDownloads(ids, toLibrary: false) }
            } else {
                Button(Library.moveIn(downloads)) { model.moveDownloads(ids, toLibrary: true) }
            }
        }
        if songs.count == 1, let only = songs.first {
            Button("Edit Details…") { model.editing = only }
            // The Artists page on this artist: the owner's side, and their page on YouTube Music.
            ArtistInfoItems(artists: model.everything.names(on: only))
            // Its album, opened over this page: Back returns to it.
            if let album = Library.album(for: only, main: model.library, everything: model.everything),
                album.id != on
            {
                Button("Go to Album") { model.openedAlbum = album }
            }
        }
        // Any song that's a file here can be pointed at in the Finder (one played
        // straight from the music service has no file).
        if songs.contains(where: { $0.videoId == nil }) {
            Button("Show in Finder") { model.showInFinder(songs) }
        }
        // A download can be deleted: from the library (its file is kept, set aside), or
        // from the computer (it goes to the Trash). The owner's own songs can't.
        if !downloads.isEmpty, downloads.count == songs.count {
            Button(
                downloads.count == 1
                    ? "Delete from Library…" : "Delete \(downloads.count) Downloads from Library…",
                role: .destructive
            ) {
                model.removingDownloads = downloads
            }
            Button(
                downloads.count == 1
                    ? "Delete from Computer…" : "Delete \(downloads.count) Downloads from Computer…",
                role: .destructive
            ) {
                model.deletingDownloads = downloads
            }
        }
        Divider()
        // A file put in the library by hand has no mark of the app's to remember it by.
        let unmarked = songs.allSatisfy { $0.trackId == nil }
        if songs.allSatisfy(model.isFavourite) {
            Button("Remove from Favourites") { model.setFavourite(songs, false) }
        } else {
            Button("Add to Favourites") { model.setFavourite(songs, true) }.disabled(unmarked)
        }
        Menu("Add to Playlist") {
            ForEach(model.listening.playlists) { playlist in
                Button(playlist.name) { model.add(songs, to: playlist) }
            }
            if !model.listening.playlists.isEmpty { Divider() }
            Button("New Playlist…") { model.newPlaylist(with: songs) }
        }
        .disabled(unmarked)
    }
}

/// The heart beside a song: filled when it's a favourite.
struct FavouriteButton: View {
    let track: Track
    @Environment(AppModel.self) private var model

    var body: some View {
        let on = model.isFavourite(track)
        Button {
            model.setFavourite([track], !on)
        } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .foregroundStyle(on ? Color.pink : Color.secondary.opacity(0.5))
        }
        .buttonStyle(.plain)
        .disabled(track.trackId == nil)
        .help(on ? "Remove from Favourites" : "Add to Favourites")
    }
}

/// A song's cover, title and small badges, as shown in lists.
struct SongTitle: View {
    let track: Track
    var showCover = true
    @Environment(AppModel.self) private var model

    var body: some View {
        let playing = model.player.current?.id == track.id
        HStack(spacing: 8) {
            if showCover {
                CoverView(track: track, size: .small, corner: 4)
                    .frame(width: 30, height: 30)
            }
            Text(track.title)
                .lineLimit(1)
                .fontWeight(playing ? .semibold : .regular)
            if track.explicit {
                Image(systemName: "e.square.fill")
                    .foregroundStyle(.secondary)
                    .help("Explicit")
            }
            if track.isVideo {
                Image(systemName: "film")
                    .foregroundStyle(.secondary)
                    .help("A saved video" + (track.height.map { " (\($0)p)" } ?? ""))
            }
            if track.isUnconfirmed {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(.orange)
                    .help("Not identified yet: shown under its own name")
            }
            if playing {
                // No accent colour: it would vanish on a selected (blue) row.
                Image(systemName: model.player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
            }
            Spacer(minLength: 0)
            if track.lyrics == .synced {
                Image(systemName: "quote.bubble")
                    .foregroundStyle(.tertiary)
                    .help("Has timed lyrics")
            }
        }
    }
}

// MARK: albums

struct AlbumsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let albums = model.albums
        if albums.isEmpty, model.library.albums.isEmpty {
            // Nothing was searched for (2026-12-28: an empty library said "No Results").
            Text("No albums in your library yet.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if albums.isEmpty {
            ContentUnavailableView.search(text: model.searchText)
                // It fills the page: left at its own height, the whole page (its heading too)
                // sat in the middle of the window, under a gap.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                AlbumGrid(albums: albums)
                    .padding(20)
            }
            .keepsItsPlace()
        }
    }
}

struct AlbumGrid: View {
    let albums: [Album]
    @Environment(AppModel.self) private var model

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 20)], spacing: 22) {
            ForEach(albums) { album in
                // The window opens it (`MainView`): a page is a view of its own, and
                // can't put another page over itself.
                Button {
                    model.openedAlbum = album
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        CoverView(track: album.coverTrack, size: .medium, corner: 8)
                            .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
                        Text(album.title)
                            .lineLimit(1)
                            .padding(.top, 4)
                        Text(album.artist)
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The menu every list of songs has, for all of the album's.
                .contextMenu {
                    SongActions(songs: album.tracks) { model.player.play(album.tracks) }
                        .environment(model)
                }
            }
        }
    }
}

/// An album's page, of the album as the library has it now (2026-12-23): it's looked up again
/// whenever the library is read, so an edited song has its new name here and plays from where
/// it is. Until then the page kept the album it was opened with.
struct AlbumPage: View {
    let album: Album
    @Environment(AppModel.self) private var model

    var body: some View {
        if let now = Library.now(album, main: model.library, everything: model.everything) {
            AlbumSongs(album: now)
        } else {
            ContentUnavailableView(
                "This album isn't in your library any more", systemImage: "square.stack")
        }
    }
}

private struct AlbumSongs: View {
    let album: Album
    @Environment(AppModel.self) private var model
    @State private var selection = Set<Track.ID>()

    var body: some View {
        List(selection: $selection) {
            header
                .listRowSeparator(.hidden)
                .selectionDisabled()
            ForEach(Array(album.tracks.enumerated()), id: \.element.id) { index, track in
                HStack(spacing: 10) {
                    Text(track.track.map(String.init) ?? "\(index + 1)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 26, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 1) {
                        SongTitle(track: track, showCover: false)
                        if track.artistName != album.artist {
                            Text(track.artistName).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text(clockTime(track.durationS))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
                .tag(track.id)
            }
        }
        .contextMenu(forSelectionType: Track.ID.self) { ids in
            // The menu every list of songs has.
            if index(of: ids) != nil {
                SongActions(songs: album.tracks.filter { ids.contains($0.id) }, on: album.id) {
                    let places = album.tracks.indices.filter { ids.contains(album.tracks[$0].id) }
                    guard let wanted = PickedSongs.toPlay(album.tracks, picked: places) else { return }
                    model.player.play(wanted.songs, startAt: wanted.startAt)
                }
                .environment(model)
            }
        } primaryAction: { ids in
            if let index = index(of: ids) { model.player.play(album.tracks, startAt: index) }
        }
        .scrollContentBackground(Theme.current.listBackground)
        .navigationTitle("")  // no page's name in the top bar (owner, 2026-10-07)
    }

    private func index(of ids: Set<Track.ID>) -> Int? {
        album.tracks.firstIndex { ids.contains($0.id) }
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 20) {
            CoverView(track: album.coverTrack, size: .large, corner: 10)
                .frame(width: 210, height: 210)
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            VStack(alignment: .leading, spacing: 6) {
                Text(album.title).font(.largeTitle.weight(.bold)).heading().lineLimit(2)
                Text(album.artist).font(.title2).foregroundStyle(.secondary)
                Text(summary).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Play", systemImage: "play.fill") { model.player.play(album.tracks) }
                        .buttonStyle(.borderedProminent)
                    Button("Shuffle", systemImage: "shuffle") {
                        model.player.playShuffled(album.tracks)
                    }
                }
                .controlSize(.large)
                .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
    }

    private var summary: String {
        var parts: [String] = []
        if let year = album.year { parts.append(String(year)) }
        parts.append(album.tracks.count == 1 ? "1 song" : "\(album.tracks.count) songs")
        parts.append("\(max(1, Int((album.duration / 60).rounded()))) min")
        return parts.joined(separator: " · ")
    }
}
