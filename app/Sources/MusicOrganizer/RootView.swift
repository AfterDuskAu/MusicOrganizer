import MusicOrganizerKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    /// The loading film has played through to the name (2026-11-06): the screen goes only
    /// then, and once the app is ready (`AppModel.showingBear`). A timing run doesn't wait,
    /// nor does the unseen copy (`Snapshot`): its window is never drawn, so the film never
    /// plays to its end there, and every picture said "Still getting ready".
    /// Nor a start at login (`LoginStart`): nobody sees it, and the window opened later shows
    /// the app, not a film.
    @State private var filmEnded = Bench.isOn || Snapshot.isOn || LoginStart.intoMenuBar

    private var loading: Bool { model.showingBear || !filmEnded }

    var body: some View {
        ZStack {
            page
            // A film has the whole window while it plays: over whichever page is there, so one from
            // this Mac keeps its picture and its controls while an engine that stopped by itself is
            // started again (2026-12-24: only its sound went on, under what the page said of that). An
            // overlay, so its controls can never change the window's layout.
            if model.film.isOpen { Color.clear.overlay { FilmPlayerView() } }
            // The loading film, while the app gets ready (the owner, 2026-10-17; the film
            // since 2026-11-05, the name in particles since 2026-11-06); the page is made
            // under it, so it's there the moment it fades.
            if loading {
                OpeningFilm(ended: { filmEnded = true })
                    .ignoresSafeArea()  // under the title bar too: the whole window is sky
                    .overlay(alignment: .bottom) { BearNote() }
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .animation(.easeOut(duration: 0.6), value: loading)
        .onChange(of: loading, initial: true) { model.underLoadingScreen = loading }
        // Nothing of the window's own over the loading film's sky but its three buttons, and
        // none over a film either (`AppModel.topBarAway`). Here, at the window's outermost
        // view: this rule overrules any further in.
        .toolbar(model.topBarAway || loading ? .hidden : .automatic, for: .windowToolbar)
        // Here and not with the pages (2026-12-24): a button that failed before a library was open (Make a
        // New Library, Choose Library Folder…, Rebuild the Index) did nothing at all.
        .alert(
            "That didn't work", isPresented: Binding(
                get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })
        ) {
            Button("OK") {}
            if model.downloader.offered, model.downloader.stage == nil, Downloader.isPerhapsWhy(model.notice) {
                Button("Update the Downloader…") { model.askToUpdateDownloader() }
            }
        } message: {
            Text(model.notice ?? "")
        }
        .alert(
            model.info?.title ?? "", isPresented: Binding(
                get: { model.info != nil }, set: { if !$0 { model.info = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(model.info?.text ?? "")
        }
    }

    @ViewBuilder
    private var page: some View {
        switch model.phase {
        case .starting:
            if !model.showingBear { ProgressView("Starting…") }
        case .loading:
            if !model.showingBear { LoadingView() }
        case .needsLibrary:
            Message(
                symbol: "music.note.house", title: "Where is your library?",
                text: "Make a new library for your music and films, in your Mac's Music folder. "
                    + "Or, if you have one already, choose the Bear Media library folder: the one "
                    + "with the Music folder inside."
            ) {
                // A first start on a Mac that has never had a library (2026-10-22: the app
                // packed to try on another Mac).
                Button(model.makeLibraryWords) { model.makeLibrary() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isMakingLibrary)
                Button("Choose Library Folder…") { model.chooseLibrary() }
            }
            // MUSICORG_BENCH starting with `makelibrary`: pressed, as a first start's click
            // would (the other steps wait for a library, so this one can't).
            .task { if Bench.steps.first?.name == "makelibrary" { model.makeLibrary() } }
        case .failed(let message):
            if let rebuilding = model.rebuilding {
                Message(
                    symbol: "hammer", title: "Rebuilding the Library's Index",
                    text: "Your songs are being read, one at a time. This takes some minutes."
                ) {
                    IndexRebuildLine(rebuilding: rebuilding).frame(width: 420)
                }
            } else if IndexRebuild.mends(message) {
                Message(
                    symbol: "exclamationmark.triangle", title: "Something's not right", text: IndexRebuild.problem
                ) {
                    VStack(spacing: 10) {
                        HStack {
                            Button("Rebuild the Index") { model.rebuildIndex() }
                                .buttonStyle(.borderedProminent)
                            Button("Try Again") { model.retry() }
                        }
                        OtherProfiles()
                    }
                }
                // MUSICORG_BENCH starting with `rebuild`: pressed, as `makelibrary` is above.
                .task { if Bench.steps.first?.name == "rebuild" { model.rebuildIndex() } }
            } else {
                // Settings, where Sync says how it is, can't be reached from here.
                let syncs = UserDefaults.standard.bool(forKey: AppModel.sharingKey)
                // A library can be made for a profile that has never had one open.
                let mayMake = model.profiles.hasNeverOpened && model.engineConnection != nil
                    && (model.profiles.current.isNew || LibraryTrouble.isNotALibrary(message))
                Message(
                    symbol: "exclamationmark.triangle", title: "Something's not right",
                    text: LibraryTrouble.words(message) + (syncs ? "\n\nUntil this is put right, your devices can't sync with this Mac." : "")
                ) {
                    VStack(spacing: 10) {
                        HStack {
                            Button("Try Again") { model.retry() }
                                .buttonStyle(.borderedProminent)
                            // Another folder was chosen, and it won't open: back to the one that did.
                            if let before = model.profiles.folderThatOpened {
                                Button("Open “\((before as NSString).lastPathComponent)”") {
                                    model.useLibrary(before)
                                }
                                .help(before)
                            }
                            if mayMake {
                                Button(model.makeLibraryWords) { model.makeLibrary() }
                                    .disabled(model.isMakingLibrary)
                                    .help("In your Mac's Music folder.")
                            }
                            Button("Choose Library Folder…") { model.chooseLibrary() }
                        }
                        OtherProfiles()
                    }
                }
                // MUSICORG_BENCH starting with one of these: pressed, as `makelibrary` is above.
                .task {
                    switch Bench.steps.first?.name {
                    case "failedmake" where mayMake: model.makeLibrary()
                    case "failedother": if let other = model.profiles.others.first { model.switchProfile(to: other.id) }
                    default: break
                    }
                }
            }
        case .ready:
            MainView()
        }
    }
}

/// The way to another profile from a page that says this one's library won't open (`ProfileList.others`).
private struct OtherProfiles: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let others = model.profiles.others
        if others.count > 3 {
            Menu("Open Another Profile") {
                ForEach(others) { other in Button(other.name) { model.switchProfile(to: other.id) } }
            }
            .fixedSize()
        } else if !others.isEmpty {
            HStack {
                ForEach(others) { other in
                    Button("Open \(other.name)'s Profile") { model.switchProfile(to: other.id) }
                }
            }
        }
    }
}

/// How far making the index again has got: its bar, and what's being read.
struct IndexRebuildLine: View {
    let rebuilding: IndexRebuild

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let share = rebuilding.share {
                ProgressView(value: share).levelTint()
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            Text(rebuilding.message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

/// Under the bear, if getting ready goes on for long: what may be holding it up.
private struct BearNote: View {
    @State private var slow = false

    var body: some View {
        Text(
            "Still getting ready. If macOS is asking whether Bear Media may use the folder your "
                + "library is in, choose Allow.")
            .font(.callout)
            .foregroundStyle(.white.opacity(0.7))
            .multilineTextAlignment(.center)
            .frame(maxWidth: 460)
            .padding(.bottom, 28)
            .opacity(slow ? 1 : 0)
            .animation(.easeIn(duration: 0.6), value: slow)
            .task {
                try? await Task.sleep(for: .seconds(15))
                slow = true
            }
    }
}

/// "Reading your library…", with a hint if it goes on for long.
private struct LoadingView: View {
    @State private var slow = false

    var body: some View {
        VStack(spacing: 12) {
            ProgressView("Reading your library…")
            if slow {
                Text(
                    "Still waiting. If macOS is asking whether Bear Media may use the folder "
                        + "your library is in, choose Allow. New songs are also read once, which "
                        + "can take a minute after a big import.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(6))
            slow = true
        }
    }
}

struct Message<Buttons: View>: View {
    let symbol: String
    let title: String
    let text: String
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text(title).font(.title2.weight(.semibold)).heading()
            Text(text)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: 460)
                // All of it, whatever else is on the page: with a list under it (the songs that
                // couldn't be copied in) it was cut to one line (2026-12-25).
                .fixedSize(horizontal: false, vertical: true)
            HStack { buttons }
                .padding(.top, 6)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// What the sidebar can show.
enum SidebarItem: Hashable {
    case songs, albums, artists, videos
    case favourites, recentlyAdded, mostPlayed, unconfirmed
    /// The songs listened to longest, by time (the owner's choice, 2026-10-11).
    case mostListened
    case importPlaylists, youtube, youtubeQueue, downloads
    /// The owner's drawing of 2026-10-07: videos and movies beside the music.
    case channels, movies, videoFinder, movieFinder
    /// The owner's drawing of 2026-10-08: Home at the top of Media Discovery, and series
    /// in a Finder of their own.
    case home, seriesFinder
    /// Anime in a Finder of its own, beside series (owner, 2026-10-08).
    case animeFinder
    /// The Watchlist: what the owner means to watch, and what they have (2026-10-14).
    case watchlist
    case calendar
    /// The lists of add-ons for adults only, in a Finder of their own (owner, 2026-10-08).
    case adultFinder
    /// Videos → 18+: what's downloaded from that Finder, in the Movies folder's 18+ folder
    /// (the owner, 2026-10-17: "These downloads would move to a new section under videos
    /// called 18+"). Never in a child's profile.
    case adultVideos
    /// The URL page (the owner, 2026-10-17): a web page's videos, one downloaded with
    /// yt-dlp. Never in a child's profile.
    case pageVideos
    /// Settings: a page like the others, opened by the cog wheel or ⌘, (no row of its own).
    case settings
    case playlist(String)

    /// A name for this entry that can be saved, and read back with `init(key:)`.
    var key: String {
        switch self {
        case .playlist(let id): "playlist:\(id)"
        case .settings: "settings"
        case .channels: "channels"
        case .movies: "movies"
        case .watchlist: "watchlist"
        case .calendar: "calendar"
        case .videoFinder: "videoFinder"
        case .movieFinder: "movieFinder"
        case .home: "home"
        case .seriesFinder: "seriesFinder"
        case .animeFinder: "animeFinder"
        case .adultFinder: "adultFinder"
        case .adultVideos: "adultVideos"
        case .pageVideos: "url"
        case .importPlaylists: "import"
        case .youtube: "youtube"
        case .youtubeQueue: "youtubeQueue"
        case .downloads: "downloads"
        default: libraryName ?? "songs"
        }
    }

    init(key: String) {
        if key.hasPrefix("playlist:") {
            self = .playlist(String(key.dropFirst(9)))
            return
        }
        switch key {
        // What's New and Find were pages of their own until 2026-10-07: one page now.
        // … and since 2026-10-08 that page is Music Finder itself.
        case "whatsNew", "find", "musicExplore": self = .youtube
        case "settings": self = .settings
        case "channels": self = .channels
        case "movies": self = .movies
        case "watchlist": self = .watchlist
        case "calendar": self = .calendar
        case "videoFinder": self = .videoFinder
        case "videoExplore": self = .videoFinder  // Explore is Video Finder itself now
        case "animeFinder": self = .animeFinder
        case "adultFinder": self = .adultFinder
        case "adultVideos": self = .adultVideos
        case "url": self = .pageVideos
        case "movieFinder": self = .movieFinder
        case "home": self = .home
        case "seriesFinder": self = .seriesFinder
        case "import": self = .importPlaylists
        // Discover → Artist was a page of its own for a few hours; it's the Artists page now.
        case "artistInfo": self = .artists
        case "youtube": self = .youtube
        case "youtubeQueue": self = .youtubeQueue
        case "downloads": self = .downloads
        default: self = SidebarItem(libraryEntry: key) ?? .songs
        }
    }

    /// The name this Library entry is saved under (`SidebarChoice`).
    var libraryName: String? {
        SidebarChoice.all.first { SidebarItem(libraryEntry: $0) == self }
    }

    /// The Library entry saved under this name (`SidebarChoice`).
    init?(libraryEntry name: String) {
        switch name {
        case "songs": self = .songs
        case "albums": self = .albums
        case "artists": self = .artists
        case "videos": self = .videos
        case "favourites": self = .favourites
        case "mostPlayed": self = .mostPlayed
        case "mostListened": self = .mostListened
        case "recentlyAdded": self = .recentlyAdded
        case "unconfirmed": self = .unconfirmed
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .songs: "Songs"
        case .albums: "Albums"
        case .artists: "Artists"
        case .videos: "Music Videos"
        case .favourites: "Favourites"
        case .recentlyAdded: "Recently Added"
        case .mostPlayed: "Most Played"
        case .mostListened: "Most Listened"
        case .unconfirmed: "Not Identified Yet"
        case .settings: "Settings"
        case .channels: "Channel"
        case .movies: "Movies/Series"
        case .watchlist: "Watchlist"
        case .calendar: "Calendar"
        case .videoFinder: "Video Finder"
        case .movieFinder: "Movie Finder"
        case .home: "Home"
        case .seriesFinder: "Series Finder"
        case .animeFinder: "Anime Finder"
        case .adultFinder: "Porn Finder"
        case .adultVideos: "18+"
        case .pageVideos: "URL"
        case .importPlaylists: "Import Playlists"
        case .youtube: "Music Finder"
        case .youtubeQueue: "Queue"
        case .downloads: "Downloads"
        case .playlist: "Playlist"
        }
    }

    var symbol: String {
        switch self {
        case .songs: "music.note"
        case .albums: "square.stack"
        case .artists: "music.mic"
        case .videos: "film"
        case .favourites: "heart"
        case .recentlyAdded: "clock"
        case .mostPlayed: "chart.bar"
        case .mostListened: "hourglass"
        case .unconfirmed: "questionmark.circle"
        case .settings: "gearshape"
        case .channels: "play.tv"
        case .movies: "popcorn"
        case .watchlist: "bookmark"
        case .calendar: "calendar"
        case .videoFinder: "play.rectangle.on.rectangle"
        case .movieFinder: "movieclapper"
        case .home: "house"
        case .seriesFinder: "tv"
        case .animeFinder: "sparkles.tv"
        case .adultFinder: "eye.slash"
        case .adultVideos: "18.circle"
        case .pageVideos: "link"
        case .importPlaylists: "square.and.arrow.down.on.square"
        case .youtube: "magnifyingglass"
        case .youtubeQueue: "text.append"
        case .downloads: "arrow.down.circle"
        case .playlist: "music.note.list"
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var item: SidebarItem? = SidebarItem(
        key: UserDefaults.standard.string(forKey: "lastSection") ?? "songs")
    /// The pages opened so far. They're kept, hidden, when another is chosen, so each
    /// one is exactly as it was left: scrolled to the same place, with the same
    /// selection and sort (Fix A-1).
    @State private var visited: [SidebarItem] = []
    /// Each of those pages as a view of its own (`PageHost`).
    @State private var store = PageStore<SidebarItem>()
    /// What's been opened inside each page (an album, an artist), page by page.
    @State private var paths: [SidebarItem: NavigationPath] = [:]
    @State private var showNowPlaying = false
    @State private var deleting: Playlist?
    /// The playlist songs are being dragged over.
    @State private var droppingOn: String?
    @AppStorage("showLyrics") private var showLyrics = false
    @AppStorage(Player.fullScreenLyricsKey) private var fullScreenLyrics = false
    /// Lyrics beside the cover or video in the big player (Settings → Play Options).
    @AppStorage(Player.bigPlayerLyricsKey) private var bigPlayerLyrics = true
    /// The Library entries the owner keeps in the sidebar, in order.
    @AppStorage("sidebarLibrary") private var savedEntries = SidebarChoice.write(SidebarChoice.all)
    /// The Library entries the owner has been offered so far: a new one is shown once.
    @AppStorage("sidebarSeen") private var seenEntries: String?
    /// The rows outside Music the owner has taken out of the sidebar.
    @AppStorage(SidebarRows.key) private var savedHidden = ""
    /// Which section each row is in, and the sections' order (`SidebarLayout`, 2026-11-11).
    @AppStorage(SidebarLayout.key) private var savedLayout = ""
    @State private var customising = false
    /// How many films `MUSICORG_BENCH`'s `openfilm` has opened (it takes the next each time).
    @State private var benchFilms = 0
    // Each group of the sidebar folds away, and stays as it was left.
    @AppStorage("openLibrary") private var openLibrary = true
    @AppStorage("openMedia") private var openMedia = true
    @AppStorage("openDiscover") private var openDiscover = true
    @AppStorage("openPlaylists") private var openPlaylists = true

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Group {
                NavigationSplitView {
                    VStack(spacing: 0) {
                        sidebar
                        StatusFooter()
                    }
                    .background(Theme.current.sidebar)
                    // Search sits beside the sidebar button (the owner's drawing,
                    // 2026-10-07). It stays there when the sidebar is shut: macOS moves
                    // both to the left of the top bar together.
                    // Before it (the owner, 2026-10-08): Customise Sidebar.
                    .toolbar {
                        // One item, set close: separate ones don't fit beside the
                        // sidebar's button, and macOS folds the last away.
                        ToolbarItem {
                            HStack(spacing: 10) {
                                customiseButton
                                searchButton
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 4)
                        }
                    }
                    // Its width is its own: a page that wants more room never squeezes it
                    // (owner, 2026-10-03). Only the sidebar button hides it.
                    .navigationSplitViewColumnWidth(min: 220, ideal: 220, max: 300)
                } detail: {
                    NavigationStack(path: pathBinding) {
                        pagesWithLyrics
                            // No page's name in the top bar (owner, 2026-10-07): each
                            // page says what it is itself.
                            .navigationTitle("")
                            .navigationDestination(for: Album.self) {
                                AlbumPage(album: $0).environment(model).belowTitleBar()
                            }
                    }
                }
                // The Warm Look's glow shows through the title bar, and the black-and-white look's page
                // runs up to the top.
                .toolbarBackground(
                    Theme.current.look.seeThroughTitleBar ? .hidden : .automatic, for: .windowToolbar)
                .onChange(of: item, initial: true) { opened(current) }
                .onChange(of: model.refreshAsked) { model.refresh(current) }
                // (The library's lists were built ahead here, one by one, just after the
                // app opened, when a list took a second to build. With AppKit's table a
                // long list opens in under half a second, and building six pages ahead
                // kept the app busy for three seconds of its first half minute, when the
                // first clicks are made: taken out 2026-10-09.)
                .task(id: model.phase) { await bench() }
                .onAppear {
                    let caughtUp = SidebarChoice.catchUp(saved: savedEntries, seen: seenEntries)
                    if caughtUp.seen != seenEntries {
                        savedEntries = caughtUp.entries
                        seenEntries = caughtUp.seen
                    }
                }
                .onChange(of: model.searchText) { paths[current] = NavigationPath() }
                // An album clicked on a page: opened over the page it was clicked on.
                .onChange(of: model.openedAlbum) {
                    guard let album = model.openedAlbum else { return }
                    model.openedAlbum = nil
                    paths[current, default: NavigationPath()].append(album)
                }
                // A page asked for from elsewhere (Artist Info on a song). `initial`: one
                // asked for while the library was still being read (Settings, from the
                // menu) is opened now; left waiting, it made every later ask do nothing.
                .onChange(of: model.goTo, initial: true) {
                    guard let wanted = model.goTo else { return }
                    model.goTo = nil
                    showNowPlaying = false
                    item = wanted
                }
                .onChange(of: model.listening.playlists) { forgetDeletedPlaylists() }
                // The arrows are the player's while its own page is the one looked at.
                .onChange(of: onPlayerPage, initial: true) { model.playerPageShowing = onPlayerPage }
            }
            // An overlay, so the big cover and lyrics can never change the window's layout.
            .overlay {
                if showNowPlaying {
                    NowPlayingView(isShown: $showNowPlaying)
                        .environment(model)
                        .ignoresSafeArea(.container, edges: .top)  // under the title bar too
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            // A film, like the big cover, has the top of the window too; and so does the
            // bear, while this page is made under it (the owner, 2026-10-17: "that bar in
            // the top loads through the loading screen"). Said in `RootView`
            // (`AppModel.topBarAway`): said here, the bear's rule there overruled it.
            .onChange(of: showNowPlaying, initial: true) { model.nowPlayingOpen = showNowPlaying }
            // Below the split view, not an inset: the sidebar runs the window's full height
            // and would otherwise sit underneath the bar.
            // The lyrics button switches the lyrics of the page that's showing. On the
            // player page that's only for now: the setting stays as chosen in Settings.
            PlayerBar(
                showLyrics: onPlayerPage
                    ? Binding(
                        get: { model.shows(Player.bigPlayerLyricsKey, setting: bigPlayerLyrics) },
                        set: {
                            model.switchForNow(
                                Player.bigPlayerLyricsKey, to: $0, setting: bigPlayerLyrics)
                        })
                    : $showLyrics,
                lyricsForPlayerPage: onPlayerPage, showNowPlaying: $showNowPlaying)
        }
        // The Warm Look's glow, behind everything, from the very top of the window: it
        // shows through the title bar and the top of the page (the sidebar covers it).
        .background { CoverWash().environment(model).ignoresSafeArea() }
        // The page under a film, or a picture with the whole screen, is hidden from macOS
        // too while it's covered: covered, it still showed its tooltips over the film.
        // The timer is here and not with the pages: an album opened over a page takes that
        // page apart.
        .background {
            PageUnderPicture(hidden: model.film.isOpen || model.pictureFullScreen)
            LyricsTimer(wanted: wantsLyrics)
        }
        // Over everything, the player bar included: the whole screen's own controls take
        // over.
        .overlay {
            // (A film is over all of this: `RootView`.)
            if !model.film.isOpen, model.pictureFullScreen {
                FullScreenPicture().environment(model)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showNowPlaying)
        .modifier(PlayerPageOpening(shown: $showNowPlaying))
        .sheet(item: $model.namePrompt) { NameSheet(prompt: $0).dressed() }
        .sheet(item: $model.editing) { EditSheet(track: $0).environment(model).dressed() }
        .modifier(AddingAgainQuestion())
        .modifier(AnotherCopyQuestion())
        .modifier(DeletingQuestions())
        .modifier(DownloaderQuestion())
        // Several downloads at once are a batch: the plan is shown before anything is queued.
        .alert(
            model.batch.map { "Download \($0.count) \($0.count == 1 ? "song" : "songs")?" } ?? "",
            isPresented: Binding(
                get: { model.batch != nil }, set: { if !$0 { model.batch = nil } })
        ) {
            Button("Download") { model.confirmBatch() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.batch.map(Self.batchNote) ?? "")
        }
        .confirmationDialog(
            "Delete the playlist “\(deleting?.name ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Delete Playlist", role: .destructive) {
                if let deleting {
                    if item == .playlist(deleting.id) { item = .songs }
                    model.delete(deleting)
                }
            }
        } message: {
            Text(
                "Only the list goes. The songs stay in your library. "
                    + "Settings → Profile → Deleted Items can put the playlist back.")
        }
    }

    /// The sidebar, as the owner has laid it out (`SidebarLayout`, Customise Sidebar): any
    /// row in any section, the sections in any order (2026-11-11).
    private var sidebar: some View {
        let shown = SidebarChoice.read(savedEntries)
        let layout = SidebarLayout.read(savedLayout)
        // The rows are SidebarItems themselves, so a click selects one. (Looping over
        // their saved names instead made every Library row unclickable.)
        return List(selection: $item) {
            ForEach(layout.sections, id: \.name) { section in
                Section(isExpanded: expanded(section.name)) {
                    // The owner's own playlists are always at the top of Playlists.
                    if section.name == SidebarLayout.playlists { ownPlaylists }
                    ForEach(rows(of: section, shown: shown), id: \.self) { entry in
                        sidebarRow(entry, shown: shown, layout: layout)
                    }
                } header: {
                    sectionHeader(section, shown: shown)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(Theme.current.listBackground)
        // In the black-and-white look the rows' names are in New York, as the owner's picture has
        // them, and the chosen row is a gold bar of its own (`chosenRow`).
        .fontDesign(Theme.current.mono != nil ? .serif : nil)
        .background(SidebarHighlightOff())
    }

    /// Each section of the sidebar folds away, and stays as it was left.
    private func expanded(_ section: String) -> Binding<Bool> {
        switch section {
        case SidebarLayout.music: $openLibrary
        case SidebarLayout.playlists: $openPlaylists
        case SidebarLayout.videos: $openMedia
        default: $openDiscover
        }
    }

    /// A section's rows that are shown, in the owner's order.
    private func rows(of section: SidebarLayout.Section, shown: [String]) -> [SidebarItem] {
        section.rows.filter { isShown($0, shown: shown) }.map(SidebarItem.init(key:))
            // Never in a child's profile, whatever the sidebar's choices say.
            .filter(offered)
            // Nothing waiting to be identified: nothing to show.
            .filter { $0 != .unconfirmed || model.library.unconfirmed.count > 0 }
    }

    /// Whether a row is shown: Music's own entries are `SidebarChoice`'s, the rest `SidebarRows`'.
    private func isShown(_ key: String, shown: [String]) -> Bool {
        SidebarChoice.all.contains(key) ? shown.contains(key) : !hiddenRows.contains(key)
    }

    /// One row, with what it does wherever it's put: a count, a place to drop a download, and
    /// (right-click) Move To and Remove from Sidebar.
    @ViewBuilder
    private func sidebarRow(_ entry: SidebarItem, shown: [String], layout: SidebarLayout) -> some View {
        let plain = row(entry)
            .badge(entry == .unconfirmed ? model.library.unconfirmed.count : entry == .downloads ? model.downloadsBadge : 0)
            .contextMenu { rowMenu(entry, shown: shown, layout: layout) }
        if entry == .favourites {
            // Any song dropped here is given its heart; a download moves into the main library too.
            plain.takesDrops(of: DroppedSong.self) { dropped in
                let songs = self.songs(in: dropped)
                guard !songs.isEmpty else { return false }
                if model.keepDownloadsSeparate {
                    model.moveDownloads(songs.filter(\.isDownload).compactMap(\.trackId), toLibrary: true)
                }
                model.setFavourite(songs, true)
                return true
            }
        } else if !model.keepDownloadsSeparate {
            // Downloads are in the main library's lists already: there's nowhere to move one.
            plain
        } else if entry == .downloads {
            // Dragged back here, a download leaves the main library's lists.
            plain.takesDrops(of: CarriedDownloads.self) { dropped in
                model.moveDownloads(CarriedDownloads.ids(in: dropped), toLibrary: false)
                return true
            }
        } else if entry.libraryName != nil {
            // A download dragged onto one of Music's own lists moves into the main library; onto Music
            // Videos only a video does. A song let go of there is told so: macOS takes the drop before
            // the row can turn it away, so it wouldn't be seen to go back.
            plain.takesDrops(of: CarriedDownloads.self) { dropped in
                var ids = CarriedDownloads.ids(in: dropped)
                if entry == .videos {
                    let videos = Set(model.everything.tracks.filter(\.isVideo).compactMap(\.trackId))
                    if !ids.allSatisfy(videos.contains) {
                        model.notice = "Music Videos holds only videos. To move a downloaded song, drop it on Songs."
                    }
                    ids.removeAll { !videos.contains($0) }
                }
                guard !ids.isEmpty else { return false }
                model.moveDownloads(ids, toLibrary: true)
                return true
            }
        } else {
            plain
        }
        if entry == .youtube, !model.youtubeQueue.isEmpty {
            // Shown while anything is queued with Up Next.
            row(.youtubeQueue, inset: 18)
                .badge(model.youtubeQueue.count)
                .tag(SidebarItem.youtubeQueue)
        }
    }

    /// The songs let go of on a playlist or on Favourites that can go there. With none, why is said:
    /// macOS takes a drop before the row can turn it away, so it wouldn't be seen to go back.
    private func songs(in dropped: [DroppedSong]) -> [Track] {
        let found = DraggedSongs.songs(
            in: DroppedSong.what(in: dropped), of: model.everything.tracks, root: model.root)
        // One of them that can't go there is left out, and said, by what takes them (`sayLeftOut`).
        guard found.isEmpty || found.contains(where: { $0.trackId != nil }) else {
            model.sayLeftOut(of: found)
            return []
        }
        let songs = DraggedSongs.ordered(found, asRows: CarriedDownloads.rows)
        if songs.isEmpty { model.notice = "Only songs from your library can be dropped there." }
        return songs
    }

    /// A row's right-click: into another section, or out of the sidebar.
    @ViewBuilder
    private func rowMenu(_ entry: SidebarItem, shown: [String], layout: SidebarLayout) -> some View {
        Menu("Move To") {
            ForEach(layout.sections.map(\.name).filter { $0 != layout.section(of: entry.key) }, id: \.self) { name in
                Button(name) { moveRow(entry.key, to: name) }
            }
        }
        if entry.libraryName != nil {
            // The sidebar keeps at least one of Music's own entries.
            Button("Remove from Sidebar") { remove(entry, from: shown) }
                .disabled(shown.count <= 1)
        } else {
            Button("Remove from Sidebar") { hide(entry) }
        }
    }

    private func moveRow(_ key: String, to section: String) {
        var layout = SidebarLayout.read(savedLayout)
        layout.move(key, to: section)
        savedLayout = layout == .standard ? "" : layout.write()
    }

    /// A section's name, with its "+": Playlists' makes a new playlist; any other's puts a
    /// row of that section taken out of the sidebar back.
    @ViewBuilder
    private func sectionHeader(_ section: SidebarLayout.Section, shown: [String]) -> some View {
        if section.name == SidebarLayout.playlists {
            header(section.name) {
                Button { model.newPlaylist() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("New playlist")
            }
        } else {
            let hidden = section.rows.filter { !isShown($0, shown: shown) }.map(SidebarItem.init(key:)).filter(offered)
            header(section.name) {
                Menu {
                    ForEach(hidden, id: \.self) { entry in
                        Button(entry.title) { showRow(entry.key, shown: shown) }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(hidden.isEmpty)
                .help(hidden.isEmpty ? "Everything is already shown" : "Add an entry to the sidebar")
            }
        }
    }

    /// A row taken out of the sidebar put back, where it was.
    private func showRow(_ key: String, shown: [String]) {
        if SidebarChoice.all.contains(key) {
            savedEntries = SidebarChoice.write(SidebarChoice.adding(key, to: shown))
        } else {
            savedHidden = SidebarRows.write(savedHidden, key, shown: true)
        }
    }

    /// The owner's own playlists, and New Playlist….
    @ViewBuilder
    private var ownPlaylists: some View {
        ForEach(model.listening.playlists.map { SidebarItem.playlist($0.id) }, id: \.self) {
            entry in
            if case .playlist(let id) = entry, let playlist = model.playlist(id) {
                row(entry, named: playlist.name)
                    .contextMenu {
                        Button("Rename…") { model.rename(playlist) }
                        Button(
                            playlist.duplicates > 0
                                ? "Remove \(playlist.duplicates) "
                                    + (playlist.duplicates == 1 ? "Duplicate" : "Duplicates")
                                : "Remove Duplicates"
                        ) { model.removeDuplicates(from: playlist) }
                        .disabled(playlist.duplicates == 0)
                        let others = model.profiles.profiles.filter {
                            $0.id != model.profiles.currentId
                        }
                        if !others.isEmpty {
                            Menu("Copy to Profile") {
                                ForEach(others) { profile in
                                    Button(profile.name) {
                                        model.copyPlaylist(playlist, to: profile.id)
                                    }
                                }
                            }
                        }
                        Button("Export Playlist…") { model.export(playlist) }
                            .disabled(playlist.trackIds.isEmpty)
                        Button("Delete…", role: .destructive) { deleting = playlist }
                    }
                    // Songs dragged here from any list go at its end, as Add to Playlist puts them
                    // (2026-12-25); the row they'd go in is marked while they're over it.
                    .takesDrops(of: DroppedSong.self) { dropped in
                        let songs = self.songs(in: dropped)
                        guard !songs.isEmpty, let playlist = model.playlist(id) else { return false }
                        model.add(songs, to: playlist)
                        return true
                    } isTargeted: { over in
                        if over { droppingOn = id } else if droppingOn == id { droppingOn = nil }
                    }
                    .background {
                        if droppingOn == id {
                            RoundedRectangle(cornerRadius: 6).fill(.tint.opacity(0.25))
                                .padding(.horizontal, -8).padding(.vertical, -5)
                        }
                    }
            }
        }
        Button { model.newPlaylist() } label: {
            Label("New Playlist…", systemImage: "plus")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    /// A row of the sidebar: a page's name and picture, opened by a click even when
    /// it's the click that brings the app forward from behind another app.
    ///
    /// macOS's list leaves that click to the window: with the app behind, a row clicked
    /// did nothing but bring it forward, and wanted a second click (found 2026-10-09).
    /// So the row takes the click itself, across its whole width, and opens its page;
    /// with the app in front the list picks the row as well, which comes to the same.
    /// The page is told of the click too: a Finder puts its search away (2026-10-17).
    private func row(_ entry: SidebarItem, named name: String? = nil, inset: CGFloat = 0) -> some View {
        Label(name ?? entry.title, systemImage: entry.symbol)
            .padding(.leading, inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture().onEnded {
                    item = entry
                    model.clickedInSidebar(entry)
                })
            .takesFirstClick()
            // The bar reaches out to where macOS draws a chosen row's.
            .chosenRow(item == entry, reach: CGSize(width: 8, height: 5))
    }

    private func header(_ title: String, @ViewBuilder button: () -> some View) -> some View {
        HStack {
            Text(title)
            Spacer()
            button()
        }
        .padding(.trailing, 6)
    }

    /// The rows outside Music that the owner has taken out (Customise Sidebar).
    private var hiddenRows: Set<String> { SidebarRows.hidden(savedHidden) }

    /// Whether a row may be in this profile's sidebar at all: the rows for adults (the
    /// Finder kept apart, and Videos → 18+) never are in a child's.
    private func offered(_ entry: SidebarItem) -> Bool {
        SidebarRows.offered(
            entry.key, isChild: model.profiles.current.isChild, videos: model.profiles.current.showsVideos)
    }

    /// Take a row out of the sidebar. It comes back from Customise Sidebar.
    private func hide(_ entry: SidebarItem) {
        savedHidden = SidebarRows.write(savedHidden, entry.key, shown: false)
        if item == entry { item = .songs }
    }

    private func remove(_ entry: SidebarItem, from shown: [String]) {
        guard let name = entry.libraryName else { return }
        savedEntries = SidebarChoice.write(shown.filter { $0 != name })
        if item == entry {
            item = shown.first { $0 != name }.flatMap(SidebarItem.init(libraryEntry:))
        }
    }

    private var current: SidebarItem { item ?? .songs }

    /// The big player is up: it shows the lyrics itself.
    private var onPlayerPage: Bool { showNowPlaying }

    /// The lyrics panel isn't a fixture: it's there only while a song with lyrics is on,
    /// and never beside a page that shows the lyrics itself. It goes by the lyrics as last
    /// known (`settled`), so it stays while the next song's are looked for: it went for
    /// that moment, the page beside it grew wider for it and narrower again, and a page of
    /// cards lost its place (the owner, 2026-11-17).
    private var lyricsPanelShown: Bool {
        showLyrics && model.lyrics.settled && model.player.current != nil
            && !showNowPlaying
    }

    /// Whether the lyrics of what's playing would be on the screen, if it has any.
    private var wantsLyrics: Bool {
        if model.pictureFullScreen {
            return model.shows(Player.fullScreenLyricsKey, setting: fullScreenLyrics)
        }
        return onPlayerPage
            ? model.shows(Player.bigPlayerLyricsKey, setting: bigPlayerLyrics) : showLyrics
    }

    /// The pages, with the lyrics beside them when there are lyrics to show. The panel
    /// is put there in one step: sliding it in made the song table lay itself out again
    /// for every frame of the slide, which looked like a glitch.
    private var pagesWithLyrics: some View {
        HStack(spacing: 0) {
            pages
            if lyricsPanelShown {
                Divider()
                LyricsView()
                    .environment(model)
                    .frame(width: 320)
                    .background(Theme.current.panel)
            }
        }
        .transaction { $0.animation = nil }
        .onChange(of: lyricsPanelShown) { _, shown in
            guard Bench.isOn else { return }
            let lyrics = model.lyrics
            let why = lyrics.state == .loading ? "looking for lyrics" : lyrics.hasLyrics ? "lyrics" : "no lyrics"
            Bench.say("BENCH lyrics panel: \(shown ? "shown" : "gone") (\(why))")
        }
    }

    private var pathBinding: Binding<NavigationPath> {
        Binding(
            get: { paths[current] ?? NavigationPath() },
            set: { paths[current] = $0 })
    }

    private var customiseButton: some View {
        Button {
            customising = true
        } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .help("Customise Sidebar: choose what the sidebar shows")
        .sheet(isPresented: $customising) {
            CustomiseSidebar(savedEntries: $savedEntries, savedHidden: $savedHidden, savedLayout: $savedLayout)
                .environment(model)
                .dressed()
                .frame(width: 460, height: 680)  // tall enough for every row without scrolling
        }
    }

    /// Search lives behind this button, so no page carries a search field it isn't using.
    private var searchButton: some View {
        Button(action: askSearch) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(model.searching && searches == .library ? Color.accentColor : .primary)
        }
        .keyboardShortcut("f")
        .help(searches.help(searching: searchBarShows))
    }

    /// The library's bar is open, and in sight: it's in the page, under an album opened from it.
    private var searchBarShows: Bool {
        model.searching && current != .songs && paths[current]?.isEmpty != false && !showNowPlaying
    }

    /// What there is to search on the page that's showing (`PageSearch`).
    private var searches: PageSearch {
        let search = PageSearch(page: current.key)
        // Under a film's page, or an album's, a page's own box is out of sight.
        if model.trail.isCovered(current) || (search == .own && paths[current]?.isEmpty == false) { return .none }
        return search
    }

    /// ⌘F and the magnifying glass. The library's bar opens over a page of its songs; a page with a
    /// search box of its own has the typing cursor put in that; from any other, it's Songs, with the
    /// cursor in its bar. Until 2026-12-28 the library's bar opened over Home, Settings, the Calendar and
    /// every Finder too, where what was typed searched nothing.
    private func askSearch() {
        // Nothing of the page's is in sight, and the keys are the film's (the button is only hidden then).
        guard !model.film.isOpen, !model.pictureFullScreen, !model.showingBear else { return }
        let (what, showed) = (searches, searchBarShows)
        showNowPlaying = false
        if what == .library, current != .songs {
            paths[current] = nil  // an album opened from the page is over the bar
            model.searchHere(!showed)
            return
        }
        if what == .own, let window = MainWindowNet.mainWindow ?? NSApp.keyWindow, PageBox.focus(in: window) { return }
        paths[.songs] = nil
        model.searchSongs()
    }

    /// The `song…` steps (`Bench.songAsked`).
    private func benchSong(_ what: String, _ title: String, _ file: String?) async {
        let player = model.player
        if what == "end" {
            player.seek(to: max(0, player.clock.duration - 1))
            return Bench.say("BENCH song end: “\(player.current?.title ?? "nothing")” a second before its end")
        }
        guard let track = model.everything.tracks.first(where: { $0.title == title }) else {
            return Bench.say("BENCH song \(what): there's no song called “\(title)”")
        }
        let isScratch = model.root.map { UnseenCopy.isScratch($0.path) } ?? false
        switch what {
        case "play":
            player.volume = 0
            player.play([track])
        case "next": player.queueNext([track])
        case "last": player.queueLast([track])
        case "delete" where isScratch: model.deleteDownloads([track], keepingFiles: true)
        case "cover" where isScratch:
            do {
                try await model.saveEdit(
                    of: track, changes: [:], lyrics: nil, coverFile: file.map { URL(fileURLWithPath: $0) })
            } catch {
                return Bench.say("BENCH song cover: \(error.localizedDescription)")
            }
        default: return Bench.say("BENCH song \(what): only with a scratch library")
        }
        Bench.say("BENCH song \(what): “\(track.title)”")
    }

    /// The library's songs `Bench`'s `picks` makes cards of, in the cards' order.
    private var benchSongs: [Track] { Array(model.everything.tracks.prefix(50)) }

    /// Discover's answer, made up from the library's songs (`Bench`'s `picks`).
    private func benchPicks() -> DiscoverAnswer? {
        let picks: [[String: Any]] = benchSongs.enumerated().map { at, song in
            [
                "video_id": "bench\(at + 1)", "title": song.title, "artists": [song.artistName],
                "duration_s": song.durationS ?? 0, "why": "Made up from “\(song.title)”", "hits": 1,
            ]
        }
        guard !picks.isEmpty,
            let json = try? JSONSerialization.data(
                withJSONObject: ["picks": picks, "wanted": picks.count, "radios": 0])
        else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(DiscoverAnswer.self, from: json)
    }

    /// A developer's check (`Bench`): the steps asked for, one after the other.
    private func bench() async {
        guard Bench.isOn, model.phase == .ready else { return }
        Bench.say(String(format: "BENCH ready %.2f s after the app was started", Bench.sinceLaunch()))
        try? await Task.sleep(for: .seconds(3))
        while Bench.switching {  // a `switches=` step's switches aren't all done yet
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        guard model.phase == .ready else { return }
        Bench.report("launch")  // everything since the app started
        // Started again when a library has opened (a profile switched to), the steps carry on
        // after the last one begun, never from the first again (2026-12-24: a `profile=` step
        // ended the steps and they began again with it, for ever).
        for (index, step) in Bench.steps.enumerated() where index >= Bench.nextStep {
            if Task.isCancelled { return }
            Bench.nextStep = index + 1
            Bench.begin()
            if step.name.hasPrefix("search=") {
                let words = String(step.name.dropFirst(7))
                model.searching = !words.isEmpty
                model.searchText = words
            } else if step.name == "find" {
                // ⌘F, and where it went.
                askSearch()
                try? await Task.sleep(for: .seconds(1))
                let typing = NSApp.windows.lazy.compactMap { PageBox.typing(in: $0) }.first
                let open = searchBarShows && searches == .library
                Bench.say("BENCH find: on \(current.key), the library's bar \(open ? "open" : "not open") over it, "
                    + "the cursor in “\(typing ?? "nothing")”, the tooltip “\(searches.help(searching: open))”")
            } else if step.name.hasPrefix("finder=") {
                model.youtubeQuery = String(step.name.dropFirst(7))
            } else if step.name.hasPrefix("type=") {
                // Typed as a hand types: a letter, then the time to the next one.
                let letters = step.name.dropFirst(5).map(String.init)
                for letter in letters {
                    if !Bench.typeLetter(letter) {
                        Bench.say("BENCH type: no search box is showing")
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(150))
                }
                Bench.say("BENCH type: \(letters.count) letters")
            } else if step.name.hasPrefix("trash=") {
                // The video file of this name in the Movies folder sent to the Trash: what
                // Move to Trash… does once the owner has said yes. Only ever with a scratch
                // Movies folder, and an engine whose Trash is a stand-in.
                let name = String(step.name.dropFirst(6))
                let movies = model.moviesFolder
                let files = await Task.detached { movies.map(VideoFiles.inside) ?? [] }.value
                if let file = files.first(where: { $0.url.lastPathComponent == name }) {
                    model.trashMedia(file)
                } else {
                    Bench.say("BENCH trash: there's no \(name) in the Movies folder")
                }
            } else if step.name.hasPrefix("browser=") {
                // A page opened in the browser window, as Open in Browser does.
                if let url = URL(string: String(step.name.dropFirst(8))) { model.openBrowser(url) }
            } else if step.name == "browserfound" {
                // What the newest browser window has found, and what it's saving.
                guard let browser = model.newestBrowser else {
                    Bench.say("BENCH browserfound: no browser window is open")
                    return
                }
                Bench.say("BENCH browserfound: \(browser.findings.media.count) found, protected: \(browser.findings.protected), page \(browser.title)")
                for (at, found) in browser.ranked.enumerated() {
                    let offered = browser.choices[found.id]?.map(\.label).joined(separator: " | ") ?? "-"
                    let best = browser.best == found.id ? " (highest quality)" : ""
                    Bench.say(
                        "BENCH browserfound \(at): \(found.kindName)\(best) \(browser.quality[found.id]?.label ?? "-") "
                            + "\(found.url.path) in [\(found.found.sorted().joined(separator: ", "))] "
                            + "choices [\(offered)] size \(browser.sizes[found.id].map(String.init) ?? "-") "
                            + "problem \(browser.problems[found.id] ?? "-") save \(browser.saves[found.id]?.line ?? "-")")
                }
            } else if step.name.hasPrefix("browsersave=") {
                // One of them saved (its number in that list), into a place: as Download does.
                let parts = step.name.dropFirst(12).split(separator: "@").map(String.init)
                if let browser = model.newestBrowser, let at = Int(parts.first ?? ""),
                    browser.ranked.indices.contains(at)
                {
                    if parts.count > 1, let place = KeptPlace(rawValue: parts[1]) { browser.place = place }
                    browser.save(browser.ranked[at])
                } else {
                    Bench.say("BENCH browsersave: nothing to save there")
                }
            } else if step.name == "browsersaves" {
                for save in model.browserSaves {
                    Bench.say("BENCH browsersaves: \(save.name) to \(save.place.name): \(save.line)")
                }
            } else if step.name.hasPrefix("moveto=") {
                // The video file of this name anywhere in the Movies folder moved into a
                // place (`KeptPlace`: movie, series, anime, video, adult): what Move To does.
                // Only ever with a scratch Movies folder.
                let parts = step.name.dropFirst(7).split(separator: "@").map(String.init)
                let movies = model.moviesFolder
                let files = await Task.detached { movies.map(VideoFiles.inside) ?? [] }.value
                if parts.count == 2, let place = KeptPlace(rawValue: parts[1]),
                    let file = files.first(where: { $0.url.lastPathComponent == parts[0] })
                {
                    model.moveMedia(file, to: place)
                } else {
                    Bench.say("BENCH moveto: there's no \(parts.first ?? "") in the Movies folder, or no such place")
                }
            } else if step.name == "lists" {
                let media = model.media
                for (kind, list) in [("movies", media.films), ("series", media.series), ("anime", media.anime)] {
                    Bench.say(
                        "BENCH lists: \(kind) shows \(list.shownFor ?? "nothing")\(list.working ? " (asking)" : ""), "
                            + "\(list.items.count) titles: \(list.items.prefix(4).map(\.name).joined(separator: ", "))")
                }
            } else if step.name == "putback" {
                // The newest song in Settings → Deleted Items put back: its Undo.
                if let newest = model.removedLog.first(where: \.canPutBack) {
                    Bench.say("BENCH putback: \(newest.title), deleted \(newest.removedAt)")
                    model.putBack(newest)
                } else {
                    Bench.say("BENCH putback: nothing in the log can be put back")
                }
            } else if step.name == "bear" || step.name == "nobear" {
                // The loading screen put back over the page that's showing, or taken away: what
                // a click or a key does while the app gets ready (2026-12-07).
                model.holdBearForBench(step.name == "bear")
            } else if step.name == "film" {
                let film = model.film
                // The window's top bar (its sidebar, Customise and search buttons).
                let main = NSApp.windows.first(where: \.canBecomeMain)
                let bar = main?.toolbar
                let items = bar?.items.map { item in
                    "\(item.itemIdentifier.rawValue.suffix(24))\(item.view?.isHiddenOrHasHiddenAncestor == true ? " hidden" : "")"
                } ?? []
                let pages = main?.contentView.flatMap(PageUnderPicture.outermostSplit(in:))
                Bench.say(
                    "BENCH film: the window's top bar is \(bar.map { $0.isVisible ? "showing" : "hidden" } ?? "absent"), "
                        + "items \(items); the page under it is \(pages.map { $0.isHidden ? "hidden" : "there" } ?? "not found"); "
                        + "the film's picture is \(film.surface.isHiddenOrHasHiddenAncestor ? "hidden" : "there")")
                Bench.say(
                    film.isOpen
                        ? String(
                            format: "BENCH film: %@, at %.1f s of %.1f, sound %.0f%@%@, music %@; %@; %@",
                            film.paused ? "paused" : "playing", film.time, film.duration, film.volume,
                            film.silenced ? " (silenced)" : "", film.clearerVoices ? ", clearer voices" : "",
                            model.player.isPlaying ? "playing" : "not playing",
                            FilmTrack.offersChoice(film.soundTracks, of: .sound)
                                ? "sound menu says \(FilmTrack.chosen(film.soundTracks, of: .sound)) of "
                                    + film.soundTracks.map(\.label).joined(separator: ", ")
                                : film.soundTracks.isEmpty ? "no sound menu" : "sound menu with one track",
                            FilmTrack.offersChoice(film.subtitleTracks, of: .subtitles)
                                ? "subtitles menu says \(FilmTrack.chosen(film.subtitleTracks, of: .subtitles)) of "
                                    + film.subtitleTracks.map(\.label).joined(separator: ", ")
                                : film.waitingSubtitles.isEmpty ? "no subtitles menu" : "subtitles only from plugins")
                            + (film.problem.map { "; says: \($0)" } ?? "")
                            + (model.sleepTimer.map { "; moon \($0.label(left: model.sleepLeft))" } ?? "")
                            + (model.trying.map { "; trying: \($0)" } ?? "")
                            + (model.stuck.map { "; won't start: \($0.words)" } ?? "")
                            + (model.startedByThemselves > 0 ? "; \(model.startedByThemselves) started by themselves" : "")
                            + (model.askingStillWatching ? "; asks: are you still watching?" : "")
                            + (model.playingAll.series.map { "; playing all of \($0)" } ?? "")
                        : "BENCH film: none open" + (model.trying.map { "; trying: \($0)" } ?? "")
                            + (model.stuck.map { "; won't start: \($0.words)" } ?? ""))
            } else if step.name == "picks" {
                // What's New, Find and Covers & Remixes filled with cards made from the
                // library's own songs, with no look-up (the unseen copy never asks the
                // service): pages of cards to test unseen. `playpick=` plays them.
                if let made = benchPicks() {
                    for page in [model.whatsNew, model.find, model.remixes] {
                        page.ask = { _, _, _, _, _ in made }
                        await page.run([.library], count: made.picks.count)
                    }
                    Bench.say("BENCH picks: \(made.picks.count) cards, from the library's songs")
                } else {
                    Bench.say("BENCH picks: the library has no songs to make cards of")
                }
            } else if step.name.hasPrefix("playpick=") {
                // The nth card (from 1) played, silently, as a click on its picture plays
                // the page's songs from it: the library's own song, so its lyrics are
                // looked up as a song's are.
                let songs = benchSongs
                if let which = Int(step.name.dropFirst(9)), songs.indices.contains(which - 1) {
                    model.player.volume = 0
                    model.player.play(songs, startAt: which - 1)
                    Bench.say("BENCH playpick: \(songs[which - 1].title)")
                } else {
                    Bench.say("BENCH playpick: there's no card of that number, of \(songs.count)")
                }
            } else if step.name == "player" {
                let player = model.player
                Bench.say(
                    String(
                        format: "BENCH player: %@, at %.1f s of %.1f, sound %.2f; the arrows' highlight is %@",
                        player.current.map { "\($0.title) \(player.isPlaying ? "playing" : "paused")" } ?? "nothing in it",
                        player.clock.time, player.clock.duration, player.volume,
                        model.cardKeys.map { keys in keys.row.map { "on \($0), card \(keys.column + 1)" } ?? "nowhere" }
                            ?? "not this page's"))
                Bench.say(
                    "BENCH player: the big player \(showNowPlaying ? "open" : "shut"), its picture "
                        + "\(player.showsPicture ? "showing" : "not showing")"
                        + "\(model.pictureFullScreen ? " on the whole screen" : ""), "
                        + "\(player.videoNote.map { "“\($0)”, " } ?? "")\(player.trailer == nil ? "no" : "a") trailer; "
                        + "lined up: \(player.queue.current?.title ?? "nothing"), then "
                        + "\(player.queue.upNext.prefix(5).map(\.title))")
            } else if step.name == "openfilm" {
                // The film named by MUSICORG_BENCH_FILM opened now, silently: a film
                // opened with the window in full screen already. Several, with spaces
                // between them: the next one at each `openfilm`. A web address is opened
                // as a torrent's or a plugin's is.
                let named = (ProcessInfo.processInfo.environment["MUSICORG_BENCH_FILM"] ?? "")
                    .split(separator: " ").map(String.init)
                if !named.isEmpty {
                    let what = named[benchFilms % named.count]
                    benchFilms += 1
                    model.film.volume = 0
                    let url = what.hasPrefix("http") ? URL(string: what) : URL(fileURLWithPath: what)
                    if let url { model.playFilm(url, title: "Check") }
                }
            } else if step.name.hasPrefix("skip=") {
                // How far a skip really goes, and how long until the film plays on (`measureSkip`).
                let asked = step.name.dropFirst("skip=".count).split(separator: "|", maxSplits: 1).map(String.init)
                let moves = (asked.first ?? "").split(separator: "@").compactMap { Double($0) }
                Bench.say(
                    "BENCH skip: "
                        + (await model.film.measureSkip(
                            moves.first ?? 10, presses: moves.count > 1 ? Int(moves[1]) : 1,
                            how: asked.count > 1 ? asked[1] : "button")))
            } else if step.name.hasPrefix("playwatched=") {
                // The first film named by MUSICORG_BENCH_FILM played as Home's Continue
                // Watching plays one: `playwatched=<seconds>@<minutes ago>` puts a made-up film
                // in the history, left at that place that long ago, and plays it by its way
                // (2026-12-20: which of that and this way's own place it starts at).
                let parts = step.name.dropFirst(12).split(separator: "@").compactMap { Double($0) }
                let named = (ProcessInfo.processInfo.environment["MUSICORG_BENCH_FILM"] ?? "")
                    .split(separator: " ").map(String.init)
                if parts.count == 2, let what = named.first,
                    let url = what.hasPrefix("http") ? URL(string: what) : URL(fileURLWithPath: what)
                {
                    let way = MediaStream.file(url)  // (a plain address of kind "url", a web one too)
                    let item = MediaItem(
                        id: "tt_bench", type: "movie", name: "Check", poster: nil, posterShape: "poster",
                        year: nil, rating: nil, genres: [])
                    var entry = WatchHistory.Entry(
                        id: item.id, kind: .movie, name: item.name, item: item, seconds: parts[0], length: 360,
                        at: Date().addingTimeInterval(-60 * parts[1]))
                    (entry.stream, entry.playName) = (way, "Check")
                    model.watching(entry)
                    model.film.volume = 0
                    Bench.say("BENCH playwatched: the history has it at \(Int(parts[0])) s, \(Int(parts[1])) min ago")
                    model.play(way, title: "Check", watching: entry)
                }
            } else if step.name.hasPrefix("sound=") || step.name.hasPrefix("subs=") {
                // A sound track or subtitles chosen, as the film's menus do: by its place
                // in the menu, from 1; `subs=off` for none.
                let film = model.film
                let sound = step.name.hasPrefix("sound=")
                let which = String(step.name.drop { $0 != "=" }.dropFirst())
                let tracks = sound ? film.soundTracks : film.subtitleTracks
                if let place = Int(which), tracks.indices.contains(place - 1) {
                    if sound { film.chooseSound(tracks[place - 1]) } else { film.chooseSubtitles(tracks[place - 1]) }
                    Bench.say("BENCH \(sound ? "sound" : "subs"): \(tracks[place - 1].label)")
                } else if !sound, let place = Int(which), film.waitingSubtitles.indices.contains(place - 1 - tracks.count) {
                    // One of a plugin's, listed under the film's own.
                    let choice = film.waitingSubtitles[place - 1 - tracks.count]
                    film.show(choice)
                    Bench.say("BENCH subs: \(choice.label), from a plugin")
                } else if !sound, which == "off" {
                    film.chooseSubtitles(nil)
                    Bench.say("BENCH subs: off")
                } else {
                    let waiting = sound ? [] : film.waitingSubtitles.map(\.label)
                    Bench.say("BENCH \(step.name): no such track, of \(tracks.map(\.label) + waiting)")
                }
            } else if step.name.hasPrefix("go=") {
                // A page of the sidebar shown, as a click on its row does: `go=watchlist`,
                // `go=home`. Its own work then runs (the Watchlist and Home read the series'
                // episodes, so what's watched and the "+2" are worked out again).
                let wanted = SidebarItem(key: String(step.name.dropFirst(3)))
                model.clickedInSidebar(wanted)
                item = wanted
            } else if step.name.hasPrefix("profile=") {
                // Another profile switched to, as Settings → Profile does: only one whose library is
                // a scratch folder (`UnseenCopy.isScratch`).
                let id = String(step.name.dropFirst("profile=".count))
                if UnseenCopy.isScratch(model.profiles.profile(id)?.libraryRoot) {
                    model.switchProfile(to: id)
                } else {
                    Bench.say("BENCH profile: not \(id): only a profile whose library is a scratch folder")
                }
            } else if step.name == "records" {
                // The profile in use, and how much of what's watched and liked it has.
                Bench.say(
                    "BENCH records: \(model.profiles.current.name): watchlist \(model.watchlist.items.map(\.id)), "
                        + "finished \(model.finished.days.count), history \(model.history.entries.count), "
                        + "favourites \(model.mediaFavourites.items.count), home rows \(model.homeLayout.shown.count), "
                        + "continue series \(model.continuingSeries.prefix(5).map(\.id)), "
                        + "new episodes \(model.newEpisodeSeries.prefix(5).map { "\($0.id) +\(model.newEpisodeCount($0.id))" })")
                Bench.say(
                    "BENCH records: thumbs down \(model.thumbsDown.items.map(\.id)), hearted "
                        + "\(model.mediaFavourites.items.prefix(5).map(\.id)), liked taste \(model.likedTaste.count), "
                        + "new episode series \(model.newEpisodeSeries.count), to watch \(model.toWatch("series").count) "
                        + "series \(model.toWatch("movie").count) movies, watched \(model.watchedItems("series").count) "
                        + "series, NEW EPISODE \(model.toWatch("series").filter { model.marks(of: $0).newEpisode }.count)")
                // The Watchlist page as it shows (never a title with a thumbs down, 2026-11-17).
                Bench.say(
                    "BENCH records: Watchlist page to watch "
                        + "\(model.watchlistPage("series", watched: false).map(\.id).prefix(8)) series "
                        + "\(model.watchlistPage("movie", watched: false).count) movies, watched "
                        + "\(model.watchlistPage("series", watched: true).map(\.id).prefix(8)) series "
                        + "\(model.watchlistPage("movie", watched: true).count) movies, Finder's Watchlist "
                        + "\(model.listed("series").count) series, thumbs down taken off "
                        + "\(model.thumbsDown.takenOff.sorted())")
                // The times kept for the sync's newer-wins rule (2026-12-20).
                Bench.say(
                    "BENCH records: Watchlist put on \(model.watchlist.added.count), first seen "
                        + "\(model.watchlist.firstSeen.count), taken off \(model.watchlist.takenOffAt.keys.sorted()), "
                        + "Not Watched \(model.finished.unmarkedAt.count), thumbs downs given "
                        + "\(model.thumbsDown.added.count), taken off \(model.thumbsDown.takenOffAt.keys.sorted())")
            } else if step.name.hasPrefix("switches=") {
                // Profiles switched to one after another, `@<seconds>` apart (`switches=b+a+b+a@1.5`),
                // as a hand clicks fast in Settings → Profile, none waited for to open: done apart
                // from these steps, which a switch ends; they carry on when the last one's library
                // has opened.
                let asked = step.name.dropFirst("switches=".count).split(separator: "@")
                let apart = asked.count > 1 ? Double(asked[1]) ?? 1 : 1
                let ids = asked.first.map { $0.split(separator: "+").map(String.init) } ?? []
                if let away = ids.first(where: { !UnseenCopy.isScratch(model.profiles.profile($0)?.libraryRoot) }) {
                    Bench.say("BENCH switches: not \(away): only profiles whose libraries are scratch folders")
                } else {
                    // The steps started again by a library opened between switches wait for the last
                    // (`Bench.switching`), so none is begun and cut off by the next switch.
                    Bench.switching = true
                    Task { @MainActor in
                        defer { Bench.switching = false }
                        for id in ids {
                            Bench.say("BENCH switches: to \(id), the phase was \(model.phase)")
                            model.switchProfile(to: id)
                            try? await Task.sleep(for: .seconds(apart))
                        }
                    }
                }
            } else if step.name == "bigplayer" {
                // A click on the cover in the player bar: the big player opened, or put away.
                showNowPlaying.toggle()
                Bench.say("BENCH bigplayer: \(showNowPlaying ? "open" : "put away")")
            } else if step.name.hasPrefix("importfolder=") {
                // Import Playlists → Copy In Song Files: this folder chosen (a made-up one, only read).
                model.importing.readFolder(String(step.name.dropFirst("importfolder=".count)))
            } else if step.name.hasPrefix("importfile=") {
                // Import Playlists → A File: this one chosen (a made-up one, only read).
                model.importing.open(.file(path: String(step.name.dropFirst("importfile=".count)), playlist: nil))
            } else if step.name == "importcopy" {
                // Its Copy In button. Only ever into a scratch library.
                if let root = model.root, UnseenCopy.isScratch(root.path) { model.importing.copyFolderIn() }
            } else if step.name == "nextsong" {
                // Next, as its button, a media key and the end of a full-screen picture's bar press it.
                model.player.next()
            } else if let asked = Bench.songAsked(step.name) {
                await benchSong(asked.what, asked.title, asked.file)
            } else if step.name.hasPrefix("until=") {
                await Bench.waitForGo(String(step.name.dropFirst(6)))
            } else if step.name == "refresh" {
                model.refresh()  // ⌘R
            } else if step.name.hasPrefix("videos=") || step.name.hasPrefix("foundsongs=") {
                model.player.volume = 0
                let asked = step.name.split(separator: "=", maxSplits: 1).last ?? ""
                let found = asked.split(separator: "|").map { $0.split(separator: "@").map(String.init) }
                    .filter { $0.count == 3 }
                    .map { SearchResult(videoId: $0[0], title: $0[1], artists: ["A Channel"], durationS: Double($0[2])) }
                if step.name.hasPrefix("videos=") {
                    model.playVideos(found, startAt: 0)
                } else {
                    model.player.play(found.map(\.track))
                }
            } else if step.name == "saveboth" {
                if let track = model.player.current {
                    if model.songState(of: track) == .ready { model.downloadSongOf(track) }
                    if model.videoState(of: track) == .ready { model.downloadVideoOf(track) }
                    try? await Task.sleep(for: .seconds(4))
                    Bench.say(
                        "BENCH saveboth: song \(model.songState(of: track)), video \(model.videoState(of: track))")
                }
            } else if step.name == "savevideo" {
                // Download Video on the big player, for the song that's playing, and how it stands.
                if let track = model.player.current {
                    if case .ready = model.videoState(of: track) { model.downloadVideoOf(track) }
                    Bench.say("BENCH savevideo: \(track.title), \(model.videoState(of: track))")
                }
            } else if step.name == "library" {
                // The songs listed, which of their files are there, and what the index's rebuild says.
                let tracks = model.library.tracks
                let missing = tracks.filter { track in
                    let file = model.root?.appendingPathComponent(track.path, isDirectory: false)
                    return !(file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
                }
                Bench.say(
                    "BENCH library: \(tracks.count) songs (\(missing.map(\.title)) not there); "
                        + "rebuilding \(model.rebuilding.map { "\($0.done)/\($0.total) \($0.message)" } ?? "no"); "
                        + "rebuilt: \(model.rebuilt ?? "-"); says: \(model.notice ?? "-")")
            } else if step.name.hasPrefix("playkept=") {
                // A card on Videos → Movies/Series clicked: its first file played, silently, as its
                // title when that's known.
                let name = String(step.name.dropFirst("playkept=".count))
                if let card = model.keptShelf.all.first(where: { $0.name == name }), let file = card.files.first {
                    model.film.volume = 0
                    model.playKept(file, of: card)
                    Bench.say("BENCH playkept: \(name), as \(card.item.map { "\($0.name) (\($0.id))" } ?? "a plain file")")
                } else {
                    Bench.say("BENCH playkept: no card \(name) of \(model.keptShelf.all.map(\.name))")
                }
            } else if step.name.hasPrefix("playway=") {
                // Play beside a film's nth way to play on its page, silently: `playway=movie:tt0000001:Name:1`.
                let named = step.name.dropFirst("playway=".count).split(separator: ":").map(String.init)
                if named.count == 4, let at = Int(named[3]) {
                    let item = MediaItem(
                        id: named[1], type: named[0], name: named[2], poster: nil, posterShape: "poster",
                        year: nil, rating: nil, genres: [])
                    let answer = try? await model.ask(
                        "addon.streams", ["type": item.type, "id": item.id, "adult": false], as: StreamsAnswer.self)
                    let ways = answer?.ways ?? []
                    if ways.indices.contains(at - 1) {
                        model.film.volume = 0
                        model.chose(ways[at - 1])
                        model.play(ways[at - 1].stream, title: item.name, watching: .watching(item), item: item)
                        Bench.say(
                            "BENCH playway: \(item.name), way \(at) of \(ways.count); the usual is "
                                + "\(model.usualWay.map { "\($0.quality ?? "?") from \($0.addonId)" } ?? "none")")
                    } else {
                        Bench.say("BENCH playway: \(item.name) has \(ways.count) ways")
                    }
                }
            } else if step.name.hasPrefix("playall=") {
                // Play All on a series' page, by its first episode's first way: `playall=tt0000001:Name`.
                let named = step.name.dropFirst("playall=".count).split(separator: ":").map(String.init)
                if named.count == 2 {
                    let series = MediaItem(
                        id: named[0], type: "series", name: named[1], poster: nil, posterShape: "poster",
                        year: nil, rating: nil, genres: [])
                    let about: [String: Any] = ["type": series.type, "id": series.id, "adult": false]
                    let episodes = (try? await model.ask("addon.details", about, as: MediaDetails.self))?.videos
                    let first = episodes?.filter { $0.season == 1 }.min { ($0.episode ?? 0) < ($1.episode ?? 0) }
                    let ways = try? await model.ask(
                        "addon.streams", ["type": series.type, "id": first?.id ?? "", "adult": false],
                        as: StreamsAnswer.self)
                    if let first, let way = ways?.ways.first {
                        model.film.volume = 0
                        model.playAll(series, from: first, by: way, episodes: episodes)
                    }
                    Bench.say("BENCH playall: \(series.name), playing all of \(model.playingAll.series ?? "nothing")")
                }
            } else if step.name.hasPrefix("resume=") {
                // Home's Continue Watching, this title's card clicked.
                let id = String(step.name.dropFirst("resume=".count))
                if let entry = model.history.entries.first(where: { $0.id == id }) { model.resume(entry) }
                Bench.say("BENCH resume: \(id), playing all of \(model.playingAll.series ?? "nothing")")
            } else if step.name == "tryanother" {
                // The player's Try Another Way, and which way it offers.
                Bench.say("BENCH tryanother: \(model.stuck?.another.map { $0.stream.key } ?? "nothing offered")")
                model.tryAnotherWay()
            } else if step.name.hasPrefix("carryon=") {
                // Home's New Episodes, this series' card clicked.
                let id = String(step.name.dropFirst("carryon=".count))
                if let item = model.newEpisodeSeries.first(where: { $0.id == id }) { model.carryOn(item) }
                Bench.say("BENCH carryon: \(id)")
            } else if step.name.hasPrefix("kidvideos=") {
                // Video Finder let into a child's profile, or taken out, as its ⋯ menu does.
                let id = String(step.name.dropFirst("kidvideos=".count))
                model.setAllowsVideos(id, !(model.profiles.profile(id)?.allowsVideos ?? false))
                Bench.say("BENCH kidvideos: \(id) \(model.profiles.profile(id)?.showsVideos ?? false)")
            } else if step.name == "nextepisode" {
                // Next Episode, as the Controls menu and the keyboard's media keys have it, which reach
                // it whatever the player is showing.
                model.playNextEpisode()
            } else if step.name.hasPrefix("snap=") {
                // A picture of the window now, named (with `MUSICORG_SNAPSHOT`).
                Snapshot.snap(String(step.name.dropFirst("snap=".count)))
            } else if step.name.hasPrefix("convert=") || step.name.hasPrefix("stopconvert=") {
                // A film in the Movies folder converted for phones, or its converting stopped, as its
                // right-click Convert and Stop Converting do: `convert=a.avi`. Only a scratch Movies folder.
                let stopping = step.name.hasPrefix("stopconvert=")
                let name = String(step.name.drop { $0 != "=" }.dropFirst())
                let movies = model.moviesFolder
                let scratch = UnseenCopy.isScratch(movies?.path)
                let files = scratch ? await Task.detached { movies.map(VideoFiles.inside) ?? [] }.value : []
                if !scratch {
                    Bench.say("BENCH \(stopping ? "stopconvert" : "convert"): only in a scratch Movies folder")
                } else if let file = files.first(where: { $0.url.lastPathComponent == name }) {
                    if stopping { model.stopConverting(file.url) } else { model.convertFilm(file.url) }
                } else {
                    Bench.say("BENCH \(stopping ? "stopconvert" : "convert"): there's no \(name) in the Movies folder")
                }
            } else if step.name.hasPrefix("dropkeep=") {
                // The ✕ beside a film's download, which leaves a click on a window that isn't in front.
                let name = String(step.name.dropFirst("dropkeep=".count))
                if let keep = model.listedKeeps.first(where: { $0.name == name }) {
                    let going = model.filmKeeps[keep.slot]?.isKeeping ?? true
                    if going { model.stopKeepingFilm(keep) } else { model.dismissKeep(keep) }
                    Bench.say("BENCH dropkeep: \(going ? "stopped" : "taken off")")
                } else {
                    Bench.say("BENCH dropkeep: \(name) isn't listed")
                }
            } else if step.name == "converting" {
                // What each film's row says of its converting, and the films in the Movies folder.
                let movies = model.moviesFolder
                let files = await Task.detached { movies.map(VideoFiles.inside) ?? [] }.value
                let notes = model.conversionNotes.map { "\(URL(fileURLWithPath: $0.key).lastPathComponent): \($0.value)" }
                Bench.say("BENCH converting: [\(notes.sorted().joined(separator: "; "))]; files \(files.map(\.url.lastPathComponent).sorted())")
            } else if step.name.hasPrefix("browserstop=") {
                // Stop beside one of the newest browser window's saves (its number in `browserfound`).
                if let browser = model.newestBrowser, let at = Int(step.name.dropFirst("browserstop=".count)),
                    browser.ranked.indices.contains(at)
                {
                    browser.stop(browser.ranked[at].id)
                } else {
                    Bench.say("BENCH browserstop: nothing to stop there")
                }
            } else if step.name == "rebuildnow" {
                // Settings → Downloads → Library index: Rebuild pressed (only a scratch library).
                if UnseenCopy.isScratch(model.root?.path) {
                    model.rebuildIndex()
                } else {
                    Bench.say("BENCH rebuildnow: only a scratch library")
                }
            } else if step.name.hasPrefix("sleep=") {
                // The moon's menu: `sleep=30`, `sleep=episode` (After This Episode), `sleep=off`.
                let what = String(step.name.dropFirst("sleep=".count))
                model.setSleepTimer(what == "episode" ? SleepTimer.Kind.afterThisEpisode : Int(what).map { SleepTimer.Kind.minutes($0) })
            } else if step.name == "voices" {
                // The Sound menu's Clearer Voices, ticked or unticked.
                model.film.setClearerVoices(!model.film.clearerVoices)
            } else if step.name.hasPrefix("watchlistadd=") {
                // Any title put on the Watchlist or taken off, as its page's button does, known to
                // the records or not (`watchlist=` is for one they know):
                // `watchlistadd=movie:tt0000001:Name:Genre`.
                let named = step.name.dropFirst("watchlistadd=".count).split(separator: ":").map(String.init)
                if named.count >= 3 {
                    model.toggleWatchlist(MediaItem(
                        id: named[1], type: named[0], name: named[2], poster: nil, posterShape: "poster",
                        year: nil, rating: nil, genres: Array(named.dropFirst(3))))
                    Bench.say("BENCH watchlist: \(model.watchlist.items.map(\.id))")
                }
            } else if step.name.hasPrefix("trashwatched=") {
                // A series' card, Move Watched Episodes to Trash…: what it says, written out; the
                // question is put away again, never answered.
                let name = String(step.name.dropFirst("trashwatched=".count))
                if let card = model.keptShelf.all.first(where: { $0.name == name }) {
                    model.notice = nil
                    model.askTrashWatched(card)
                    Bench.say("BENCH trashwatched: " + (model.trashingWatched.map { "\($0.question) \($0.staying)" }
                        ?? "says: \(model.notice ?? "nothing")"))
                    model.trashingWatched = nil
                } else {
                    Bench.say("BENCH trashwatched: no card \(name) of \(model.keptShelf.all.map(\.name))")
                }
            } else if step.name.hasPrefix("watched=") {
                // An episode or a film marked watched, or not, as its right-click does.
                let id = String(step.name.dropFirst("watched=".count))
                model.markWatched([id], !model.finished.contains(id))
                Bench.say("BENCH watched: \(id) is \(model.finished.contains(id) ? "" : "not ")watched")
            } else if step.name.hasPrefix("markcard=") {
                // A card of a Finder's list marked watched, or not if it is, as its right-click
                // menu does: `markcard=movies:1`, `markcard=series:2`, `markcard=anime:1`.
                let named = step.name.dropFirst("markcard=".count).split(separator: ":").map(String.init)
                let anime = named.first == "anime"
                let list = anime ? model.media.anime : named.first == "series" ? model.media.series : model.media.films
                let which = named.count > 1 ? Int(named[1]) ?? 1 : 1
                if list.items.indices.contains(which - 1) {
                    let item = anime ? list.items[which - 1].asAnime : list.items[which - 1]
                    let seen = model.isWatched(item.id)
                    if item.type == "series" {
                        model.markSeriesWatched(item, !seen)
                    } else {
                        model.markWatched([item.id], !seen, of: item)
                    }
                    Bench.say("BENCH markcard: \(item.name) (\(item.id)), watched \(seen) → \(!seen)")
                } else {
                    Bench.say("BENCH markcard: there is no card \(which) in \(named.first ?? ""), of \(list.items.count)")
                }
            } else if step.name.hasPrefix("paste=") || step.name.hasPrefix("pastelist=") {
                // These titles marked watched, or with `pastelist=` put on the Watchlist, as a pasted
                // list's ticked ones are (Settings → General → Paste a List):
                // `paste=movie:tt0000001:Name+series:tt0000002:Name`.
                let named = step.name.drop { $0 != "=" }.dropFirst()
                let items = named.split(separator: "+").compactMap { one -> MediaItem? in
                    let named = one.split(separator: ":").map(String.init)
                    guard named.count == 3 else { return nil }
                    return MediaItem(
                        id: named[1], type: named[0], name: named[2], poster: nil, posterShape: "poster", year: nil,
                        rating: nil, genres: [])
                }
                if step.name.hasPrefix("pastelist=") {
                    Bench.say("BENCH pastelist: \(model.addToWatchlist(pasted: items)) put on the Watchlist")
                } else {
                    let missed = await model.markWatched(pasted: items, told: { _ in })
                    Bench.say(
                        "BENCH paste: \(items.count) titles, not read \(missed.unread.sorted()), "
                            + "none out yet \(missed.notOut.sorted())")
                }
            } else if step.name.hasPrefix("pastetext=") {
                // Words put in the Mark as Watched box, as pasting them does: `pastetext=One|Two`.
                model.pasting.watched.typed = step.name.dropFirst("pastetext=".count)
                    .split(separator: "|").joined(separator: "\n")
            } else if step.name == "watchedpage" {
                // The Watchlist's Watched, by name, and the names kept only for a mark: whether each
                // is left out of Recommended and on the calendar.
                let watched = model.watchlistPage("movie", watched: true) + model.watchlistPage("series", watched: true)
                Bench.say(
                    "BENCH watchedpage: "
                        + "\(watched.map { "\($0.name)\($0.anime == true ? " (anime)" : "")" }), kept for a mark "
                        + "\(model.markedTitles.items.map(\.name)), on the calendar \(model.calendarSeries.map(\.name))")
            } else if step.name == "gaps" {
                // The silence between two songs, by the player's own clock: when the one before was at
                // its end, and when this one was at its start, each worked out from the last and the
                // first time it was seen moving (so how often it's looked at doesn't matter).
                Task { @MainActor in
                    var was: (item: ObjectIdentifier, end: Double)?
                    var last: (item: ObjectIdentifier, at: Double)?
                    while true {
                        try? await Task.sleep(for: .milliseconds(10))
                        guard let moment = model.player.moment() else { continue }
                        let now = ProcessInfo.processInfo.systemUptime
                        let moved = last.map { $0.item == moment.item && moment.seconds > $0.at } ?? false
                        last = (moment.item, moment.seconds)
                        guard moved, moment.seconds < moment.length else { continue }
                        if let before = was, before.item != moment.item {
                            Bench.say(String(
                                format: "BENCH gap: %.2f s before %@", now - moment.seconds - before.end,
                                model.player.current?.title ?? "?"))
                        }
                        was = (moment.item, now + moment.length - moment.seconds)
                    }
                }
            } else if step.name == "undo" || step.name == "redo" {
                // Edit → Undo, or Redo, in the app's window.
                let undo = (NSApp.windows.first(where: \.canBecomeMain))?.undoManager
                // What the Edit menu says of it (asked of the window's own undoing: the menu itself is
                // grey while another app is in front).
                let words = step.name == "undo" ? undo?.undoMenuItemTitle : undo?.redoMenuItemTitle
                let can = step.name == "undo" ? undo?.canUndo : undo?.canRedo
                Bench.say("BENCH \(step.name): \(words ?? "none")\(can == true ? "" : ", nothing to take back")")
                if step.name == "undo" { undo?.undo() } else { undo?.redo() }
                Bench.say("BENCH \(step.name): next is \(undo?.undoMenuItemTitle ?? "none"), \(undo?.redoMenuItemTitle ?? "none")")
            } else if step.name.hasPrefix("recentremove=") {
                // Home's Recently Watched, Remove From This Row (`rowremove=` is for Continue
                // Watching and New Episodes).
                let id = String(step.name.dropFirst("recentremove=".count))
                model.removeFromRow(id, .recentlyWatched)
                Bench.say("BENCH recentremove: \(id)")
            } else if step.name.hasPrefix("sharing=") {
                // Settings → Sync's switch. Only ever in an unseen copy, whose engine shares on this
                // computer only (`UnseenCopy`): never the home network.
                model.setSharing(step.name.hasSuffix("=on"))
            } else if step.name == "sharingstatus" {
                let status = model.sharing
                Bench.say(
                    "BENCH sharingstatus: on \(status?.on ?? false), port \(status?.port.map(String.init) ?? "-"), "
                        + "address \(status?.address ?? "-"), devices "
                        + "\((status?.devices ?? []).map { "\($0.device) (\($0.lastSynced ?? "never"))" })")
            } else if step.name.hasPrefix("codes=") {
                // Add a Device's code, kept fresh in files in a folder for as long as the app runs, for
                // devices pairing with an unseen copy. It's the one code for every device since
                // 2026-12-24, and is still written under both names the scripts read, from when there
                // were two (`pair-code.txt`, `setup-code.txt`: the code alone; `codes.txt`: with when
                // it stops working). Used under one name, a new one is there within seconds.
                // Only while the share is on this computer only (127.0.0.1): a code that could pair
                // a device on the home network is never written down (CLAUDE.md: never logged).
                let folder = URL(fileURLWithPath: String(step.name.dropFirst("codes=".count)), isDirectory: true)
                Task { @MainActor in
                    var written = ""
                    while true {
                        let soon = Date().addingTimeInterval(60)
                        guard model.sharing?.address == "127.0.0.1" else {
                            if written != "none" {
                                for name in ["pair-code.txt", "setup-code.txt", "codes.txt"] {
                                    try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
                                }
                                if model.sharing?.on == true {
                                    Bench.say("BENCH codes: none written: this share isn't on this computer only")
                                }
                                written = "none"
                            }
                            try? await Task.sleep(for: .seconds(2))
                            continue
                        }
                        if model.sharing?.on == true {
                            if model.deviceCode == nil || (model.deviceCodeUntil ?? .distantPast) < soon { model.addDevice() }
                        }
                        try? await Task.sleep(for: .seconds(2))
                        let code = model.deviceCode?.code ?? ""
                        let until = model.deviceCodeUntil.map { ISO8601DateFormatter().string(from: $0) } ?? "-"
                        let both = "pair \(code) until \(until)\nsetup \(code) until \(until)\n"
                        if both != written {
                            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            for name in ["pair-code.txt", "setup-code.txt"] {
                                try? (code + "\n").write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
                            }
                            try? both.write(to: folder.appendingPathComponent("codes.txt"), atomically: true, encoding: .utf8)
                            written = both
                        }
                        try? await Task.sleep(for: .seconds(3))
                    }
                }
            } else if step.name == "likes" {
                // The open profile's hearts, thumbs downs and Watchlist, by id.
                Bench.say(
                    "BENCH likes: \(model.profiles.currentId): hearts \(model.mediaFavourites.ids.sorted()), "
                        + "thumbs down \(model.thumbsDown.ids.sorted()), watchlist \(model.watchlist.items.map(\.id))")
            } else if step.name.hasPrefix("recent=") {
                // Home's Recently Watched of a kind (video, movie, series), as the row shows it.
                if let kind = WatchHistory.Entry.Kind(rawValue: String(step.name.dropFirst("recent=".count))) {
                    let shown = model.recentlyWatched(kind).map { "\($0.episodeId ?? $0.id) at \(Int($0.seconds)) s" }
                    Bench.say("BENCH recent: \(shown)")
                }
            } else if step.name.hasPrefix("child="), let id = model.root.map({ UnseenCopy.isScratch($0.path) }) == true
                ? String(step.name.dropFirst(6)) : nil, let profile = model.profiles.profile(id)
            {
                model.setChild(id, !profile.isChild)
                try? await Task.sleep(for: .seconds(3))
                Bench.say("BENCH child: \(!profile.isChild), plugins \(model.media.addons.map(\.name))")
            } else if step.name.hasPrefix("plugin="), UnseenCopy.isScratch(model.root?.path) {
                let address = String(step.name.dropFirst("plugin=".count))
                let there = model.media.addons.first { $0.address == address }
                let trouble = await model.media.change(
                    model, there == nil ? "addon.add" : "addon.remove",
                    there.map { ["addon_id": $0.id] } ?? ["address": address])
                Bench.say("BENCH plugin: \(trouble ?? "done"), now \(model.media.addons.map(\.name))")
            } else if step.name.hasPrefix("rating=") {
                // A child's profile's rating ticked or unticked, as Settings → Profile does:
                // `rating=kid+PG`.
                let asked = step.name.dropFirst("rating=".count).split(separator: "+").map(String.init)
                if asked.count == 2, let profile = model.profiles.profile(asked[0]) {
                    let on = profile.allowedRatings?.contains(asked[1]) ?? false
                    model.setRating(asked[0], asked[1], allowed: !on)
                    let now = model.profiles.profile(asked[0])
                    Bench.say("BENCH rating: \(asked[0]) \(now?.allowedRatings ?? []), changed \(now?.ratingsChanged.map { "\($0)" } ?? "never")")
                }
            } else if step.name.hasPrefix("nosuggest=") {
                // Don't Suggest This on What's New's nth card (`picks` first).
                if let at = Int(step.name.dropFirst("nosuggest=".count)), at >= 1, at <= model.whatsNew.picks.count {
                    let pick = model.whatsNew.picks[at - 1]
                    model.dontSuggest([pick.videoId])
                    Bench.say("BENCH nosuggest: \(pick.title) gone; What's New has \(model.whatsNew.picks.map(\.title))")
                }
            } else if step.name.hasPrefix("open=") {
                // A title's page opened over the page showing, as a click on its card does: one of
                // the profile's records by its id; or one named with its kind and name,
                // `open=series:tt0000001:Name`, or `open=series|kitsu:12|Name|anime` (an id with a
                // colon in it; `anime` as Anime Finder marks what it opens).
                let id = String(step.name.dropFirst(5))
                let named = id.contains("|")
                    ? id.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                    : id.split(separator: ":", maxSplits: 2).map(String.init)
                if let title = model.knownItem(id) {
                    model.open(title)
                } else if named.count >= 3 {
                    let title = MediaItem(
                        id: named[1], type: named[0], name: named[2], poster: nil, posterShape: "poster",
                        year: nil, rating: nil, genres: [])
                    model.open(named.count > 3 && named[3] == "anime" ? title.asAnime : title)
                } else {
                    Bench.say("BENCH open: no \(id)")
                }
            } else if step.name.hasPrefix("thumbsdown=") || step.name.hasPrefix("favourite=") {
                // A title's thumbs down, or heart, given or taken off, as its page's button does; then
                // where it stands written out. One the records don't have is named with its kind
                // ("tt7100003:series"), as a page opened from a list knows it.
                let down = step.name.hasPrefix("thumbsdown=")
                let named = String(step.name.drop { $0 != "=" }.dropFirst()).split(separator: ":").map(String.init)
                let id = named.first ?? ""
                let title = model.knownItem(id) ?? named.dropFirst().first.map {
                    MediaItem(id: id, type: $0, name: id, poster: nil, posterShape: "poster", year: nil, rating: nil, genres: [])
                }
                if let title {
                    if down { model.toggleThumbsDown(title) } else { model.toggleFavourite(title) }
                    let marks = model.marks(of: title)
                    Bench.say(
                        "BENCH \(down ? "thumbsdown" : "favourite"): \(title.name) (\(id)): thumbs down "
                            + "\(model.thumbsDown.contains(id)), hearted \(model.mediaFavourites.contains(title)), "
                            + "watched \(marks.watched), +\(marks.fresh), NEW EPISODE \(marks.newEpisode), "
                            + "in New Episodes \(model.newEpisodeSeries.contains { $0.id == id }), "
                            + "to watch \(model.toWatch(title.type).contains { $0.id == id }), "
                            + "on the Watchlist page \([false, true].contains { seen in model.watchlistPage(title.type, watched: seen).contains { $0.id == id } }), "
                            + "left out of Recommended \(model.isLeftOutOfRecommended(id)), "
                            + "on the calendar \(model.calendarSeries.contains { $0.id == id })")
                } else {
                    Bench.say("BENCH \(step.name): no title with that id in this profile's records")
                }
            } else if step.name.hasPrefix("watchlist=") {
                // A title put on the Watchlist or taken off, as its page's button does (2026-12-20:
                // taking off travels); then where it stands, and the take-offs the profile's watching
                // gives the paired devices.
                let id = String(step.name.dropFirst("watchlist=".count))
                if let title = model.knownItem(id) {
                    model.toggleWatchlist(title)
                    let given = WatchSync.state(
                        watchlist: model.watchlist, finished: model.finished, history: model.history,
                        thumbsDown: model.thumbsDown, removals: model.rowRemovals)
                    Bench.say(
                        "BENCH watchlist: \(title.name) (\(id)): on it \(model.watchlist.contains(title)), "
                            + "given at \(given.watchlist.first { $0.id == id }?.at ?? "none"), "
                            + "+\(model.newEpisodeCount(id)), in New Episodes "
                            + "\(model.newEpisodeSeries.contains { $0.id == id }), continue series "
                            + "\(model.continuingSeries.contains { $0.id == id }), takenOff given "
                            + "\((given.takenOff ?? []).map { "\($0.list) \($0.id) \($0.at)" })")
                } else {
                    Bench.say("BENCH watchlist: no \(id)")
                }
            } else if step.name.hasPrefix("seed=") {
                // Records the size of the owner's, made up and put in the profile in use
                // (never one that matters: a scratch copy's own). `seed=150x40+150`; with
                // `~3`, three of the series have a new episode (`seed=12x12+6~3`).
                let spec = String(step.name.dropFirst(5)).split(separator: "~").map(String.init)
                let halves = (spec.first ?? "").split(separator: "+").map(String.init)
                let each = halves.first?.split(separator: "x").compactMap { Int($0) } ?? []
                model.seedRecords(
                    series: each.first ?? 150, episodesEach: each.count > 1 ? each[1] : 40,
                    movies: halves.count > 1 ? Int(halves[1]) ?? 150 : 150,
                    fresh: spec.count > 1 ? Int(spec[1]) ?? 0 : 0)
            } else if step.name.hasPrefix("rowremove=") {
                // The nth card of Home's Continue Watching Movies or Series, or New Episodes,
                // taken out of its row as its right-click menu does (2026-12-12):
                // `rowremove=movies:1`, `rowremove=series:2`, `rowremove=new:1`; then what each
                // row has.
                let named = step.name.dropFirst("rowremove=".count).split(separator: ":").map(String.init)
                let which = named.count > 1 ? Int(named[1]) ?? 1 : 1
                let row = named.first ?? ""
                // As the row shows them: an entry with no title isn't a card (`HomeRow`).
                let ids: [String] = row == "new" ? model.newEpisodeSeries.map(\.id)
                    : (row == "series" ? model.continuingSeries : model.continuingFilms)
                        .filter { $0.item != nil }.map(\.id)
                if ids.indices.contains(which - 1) {
                    let id = ids[which - 1]
                    model.removeFromRow(id, row == "new" ? .newEpisodes : .continueWatching)
                    Bench.say("BENCH rowremove: \(id) out of \(row)")
                } else {
                    Bench.say("BENCH rowremove: there is no card \(which) in \(row), of \(ids.count)")
                }
                Bench.say(
                    "BENCH rows: continue movies \(model.continuingFilms.prefix(6).map(\.id)), "
                        + "continue series \(model.continuingSeries.prefix(6).map(\.id)), "
                        + "new episodes \(model.newEpisodeSeries.prefix(6).map(\.id)), "
                        + "removals \(model.rowRemovals.all.map { "\($0.list.rawValue) \($0.id)" })")
            } else if step.name.hasPrefix("mark=") {
                // The nth title of the Watchlist's To Watch marked watched, or not if it is,
                // as a click in its card's right-click menu does.
                let which = Int(step.name.dropFirst(5)) ?? 1
                let items = model.watchlistPage("series", watched: false) + model.watchlistPage("movie", watched: false)
                if let item = items.indices.contains(which - 1) ? items[which - 1] : nil {
                    let seen = model.isWatched(item.id)
                    Bench.say("BENCH mark: \(item.name) (\(item.id)), watched \(seen) → \(!seen)")
                    if item.type == "series" {
                        model.markSeriesWatched(item, !seen)
                    } else {
                        model.markWatched([item.id], !seen, of: item)
                    }
                } else {
                    Bench.say("BENCH mark: there is no title \(which) to watch, of \(items.count)")
                }
            } else if step.name == "stremio=read" {
                // What Stremio on this Mac remembers, read (only read) and written out.
                model.stremio.read()
                for _ in 0..<40 where model.stremio.stage == .reading {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                Bench.say("BENCH stremio: \(model.stremio.stage) \(model.stremio.lines.joined(separator: " | "))")
            } else if step.name == "stremio=import" {
                // That put in the profile in use (never one that matters: a scratch one).
                model.stremio.run(model)
                while model.stremio.isWorking { try? await Task.sleep(for: .milliseconds(500)) }
                Bench.say("BENCH stremio: \(model.stremio.stage)")
                Bench.say(
                    "BENCH stremio: watchlist \(model.watchlist.items.count), finished \(model.finished.days.count), "
                        + "history \(model.history.entries.count), to watch \(model.toWatch("series").count) series "
                        + "\(model.toWatch("movie").count) movies, watched \(model.watchedItems("series").count) series "
                        + "\(model.watchedItems("movie").count) movies, continue \(model.continuingSeries.count) "
                        + "series \(model.history.unfinished(.movie).count) movies")
            } else if step.name == "makelibrary" {
                // Pressed on the first start's screen (`RootView`); here, where it was made.
                Bench.say("BENCH makelibrary: the library is \(model.profiles.current.libraryRoot ?? "none")")
            } else if step.name == "closefilm" {
                model.closeFilm()
            } else if step.name.hasPrefix("openepisode=") {
                // An episode's series opened at that episode, as the film player's ✕ does:
                // `openepisode=<series id>|<episode id>|<name>` (an episode id has colons in it).
                let parts = step.name.dropFirst(12).split(separator: "|", maxSplits: 2).map(String.init)
                if parts.count == 3 {
                    model.openEpisode(
                        parts[1],
                        of: MediaItem(
                            id: parts[0], type: "series", name: parts[2], poster: nil, posterShape: "poster",
                            year: nil, rating: nil, genres: []))
                }
            } else if step.name == "back" {
                // Back, as the page on top's Back button does.
                model.goBack(on: current)
            } else if step.name == "trail" {
                // What's open over each page visited, and the page showing.
                Bench.say(
                    "BENCH trail: showing \(current.key); "
                        + visited.map { page in
                            "\(page.key) [\(model.trail.pages(on: page).map(\.id).joined(separator: ", "))]"
                        }.joined(separator: "; "))
            } else if step.name == "customise" {
                // Customise Sidebar opened, as its button in the top bar does.
                customising = true
            } else if step.name.hasPrefix("moverow=") {
                // A row moved into another section, as its right-click Move To does:
                // `moverow=calendar@Music`.
                let parts = step.name.dropFirst(8).split(separator: "@").map(String.init)
                if parts.count == 2 { moveRow(parts[0], to: parts[1]) }
            } else if step.name == "sidebar" {
                // The sidebar's sections and rows, in order.
                let layout = SidebarLayout.read(savedLayout)
                Bench.say(
                    "BENCH sidebar: "
                        + layout.sections.map { "\($0.name): \($0.rows.joined(separator: ","))" }.joined(separator: " | "))
            } else if step.name == "redbutton" {
                // The window's red button, clicked (2026-11-30: to the menu bar, with the bear).
                model.window?.standardWindowButton(.closeButton)?.performClick(nil)
            } else if step.name == "quitkey" {
                // ⌘Q, as Bear Media's menu has it.
                model.closeWindow(quitting: true)
            } else if step.name == "reopen" {
                // The app opened again from the Finder: macOS asks the app's delegate.
                _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false)
            } else if step.name == "windownet" {
                // The last step: the main window closed for good, then made again by the net
                // for a window SwiftUI didn't make as the app started (`MainWindowNet`), and
                // whether it showed written out. Done away from this view, which goes with it.
                Bench.holdsOpen = true
                let window = model.window
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    window?.close()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        let showing = { NSApp.windows.filter { $0.identifier?.rawValue == MusicOrganizerApp.mainWindowID && $0.isVisible }.count }
                        let before = showing()
                        let how = MainWindowNet.make() ?? "no way"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            Bench.say("BENCH windownet: main windows showing \(before) after closing, \(showing()) after the net (\(how)); the model's window is the new one: \(model.window !== window && model.window != nil)")
                            // And the net's other ways, as when `openWindow` made nothing.
                            NSApp.windows.first { $0.identifier?.rawValue == MusicOrganizerApp.mainWindowID }?.close()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                                let closed = showing()
                                let other = MainWindowNet.make(withoutOpenWindow: true) ?? "no way"
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                    Bench.say("BENCH windownet: without openWindow, \(closed) showing after closing, \(showing()) after the net (\(other))")
                                    NSApp.terminate(nil)
                                }
                            }
                        }
                    }
                }
                return  // (this view goes with the window: the steps end here, and it quits itself)
            } else if step.name.hasPrefix("openwith=") {
                // A film opened with the app from the Finder: macOS hands it to the app's delegate.
                let files = step.name.dropFirst("openwith=".count).split(separator: "+")
                AppDelegate.open(files.map { URL(fileURLWithPath: String($0)) })
            } else if step.name == "putaside" {
                // Two of the app's own files damaged, as the engine says it of each.
                for file in ["one.json", "two.json"] {
                    model.filePutAside("Bear Media's file \(file) was damaged, so it was put aside. (A check.)")
                }
            } else if step.name == "menubar" {
                await model.sayMenuBar()
            } else if step.name == "picture" {
                // A song's video given the whole screen, or brought back.
                model.setPictureFullScreen(!model.pictureFullScreen)
            } else if step.name == "remove=library" {
                // The newest download taken out of the library, its file kept: what
                // Delete from Library does once the owner has said yes.
                if let newest = model.downloaded.first {
                    Bench.say("BENCH remove: \(newest.path), of \(model.downloaded.count) downloads")
                    model.deleteDownloads([newest], keepingFiles: true)
                }
            } else if !Bench.took(step.name) {
                showNowPlaying = false
                item = SidebarItem(key: step.name)
            }
            try? await Task.sleep(for: .seconds(step.wait))
            Bench.report(step.name)
        }
        NSApp.terminate(nil)
    }

    private func opened(_ entry: SidebarItem) {
        if !visited.contains(entry) { visited.append(entry) }
        // A film or a series opened from here opens over this page (`AppModel.trail`).
        model.pageShowing = entry
        UserDefaults.standard.set(entry.key, forKey: "lastSection")
    }

    private func forgetDeletedPlaylists() {
        visited.removeAll { entry in
            if case .playlist(let id) = entry { model.playlist(id) == nil } else { false }
        }
    }

    /// The page that's chosen, under the library's search bar when that's open. Every
    /// page opened so far is kept exactly as it was left, out of the window (`PageHost`).
    private var pages: some View {
        VStack(spacing: 0) {
            // Songs has its own, always there. Only over a page whose songs it searches (`PageSearch`).
            if model.searching, current != .songs, searches == .library {
                SearchBar()
                Divider()
            }
            openPages
        }
    }

    private var openPages: some View {
        let model = model
        return PageHost(current: current, visited: visited, store: store) { entry, showing in
            // A page in a view of its own is told what the window's pages are told: the
            // model, and the look's colour for words.
            AnyView(
                PageView(entry: entry, active: showing)
                    // A page shorter than the window starts at the top, under the search
                    // bar, never in the middle of the window (the owner, 2026-10-08:
                    // Downloads with a search that found nothing).
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .environment(model)
                    .typedAsTyped()
                    .lookText()
                    .onAppear { if Bench.isOn { Bench.say("appear \(entry.key)") } })
        }
    }

    /// What a batch of downloads will take, said before the owner agrees to it.
    private static func batchNote(_ batch: AppModel.BatchDownload) -> String {
        batch.takes + " The songs show up on the Downloads page as they arrive."
    }
}

/// One page of the app: what a row of the sidebar opens, with whatever has been opened over
/// it (a film's or a series' page, a channel's) on top, for Back (`OverPages`).
struct PageView: View {
    let entry: SidebarItem
    /// False while another page is showing: a song list keeps its place but does no work.
    let active: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        OverPages(entry: entry, active: active) { page }
    }

    /// Whether this page is the one looked at: showing, with nothing opened over it.
    private var looked: Bool { active && !model.trail.isCovered(entry) }

    @ViewBuilder
    private var page: some View {
        switch entry {
        case .songs:
            SongList(source: .all, title: "Songs", empty: "No songs in the library yet.", isActive: active)
        case .albums:
            AlbumsView()
        case .artists:
            ArtistsPage(isActive: active)
        case .favourites:
            SongList(
                source: .favourites, title: "Favourites",
                empty: "Click the heart beside a song and it shows up here.", isActive: active)
        case .recentlyAdded:
            SongList(
                source: .recentlyAdded, title: "Recently Added",
                empty: "Nothing has been added yet.", isActive: active)
        case .mostPlayed:
            SongList(
                source: .mostPlayed, title: "Most Played",
                empty: "Songs you play all the way through are counted and show up here.",
                isActive: active)
        case .mostListened:
            SongList(
                source: .mostListened, title: "Most Listened",
                empty: "The songs you've listened to longest show up here, here and on your phone.",
                isActive: active)
        case .unconfirmed:
            SongList(
                source: .unconfirmed, title: "Not Identified Yet",
                empty: "Every song has been identified.",
                note: "These songs are here under their own names, so you can play them. "
                    + "They get their official names, covers and lyrics once they're identified.",
                isActive: active)
        case .videos:
            SongList(
                source: .videos, title: "Music Videos",
                empty: model.keepDownloadsSeparate
                    ? "Saved videos are on the Downloads page. Settings → Plugins → Downloads "
                        + "(All Library) lists them here instead."
                    : "Videos you save show up here. Play a song, click its cover in the bar "
                        + "below, switch to Video, and click Download Video.",
                isActive: active)
        case .youtube:
            MusicFinderView(isActive: active)
        case .youtubeQueue:
            YouTubeQueueView()
        case .downloads:
            VStack(spacing: 0) {
                FilmKeeps()
                PendingDownloads()
                DownloadsByGenre()
            }
        case .settings:
            SettingsView(isActive: active)
        case .animeFinder:
            MovieFinderView(kind: "anime")
        case .adultFinder:
            if model.profiles.current.isChild {
                Text("This page isn't part of this profile.").foregroundStyle(.secondary)
            } else {
                MovieFinderView(kind: "adult").environment(\.picturesOnDisk, false)
            }
        case .adultVideos:
            if model.profiles.current.isChild {
                Text("This page isn't part of this profile.").foregroundStyle(.secondary)
            } else {
                MoviesView(isActive: active)
            }
        case .pageVideos:
            if model.profiles.current.isChild {
                Text("This page isn't part of this profile.").foregroundStyle(.secondary)
            } else {
                PageVideosView()
            }
        case .movieFinder:
            MovieFinderView(kind: "movie")
        case .seriesFinder:
            MovieFinderView(kind: "series")
        case .home:
            // The arrows aren't Home's while a page is open over it.
            HomeView(isActive: looked)
        case .videoFinder:
            // Not in a child's profile that doesn't let it in (2026-12-24).
            if model.profiles.current.showsVideos {
                VideoFinderView()
            } else {
                Text("This page isn't part of this profile.").foregroundStyle(.secondary)
            }
        case .channels:
            if model.profiles.current.showsVideos {
                ChannelsView(isActive: active)
            } else {
                Text("This page isn't part of this profile.").foregroundStyle(.secondary)
            }
        case .movies:
            MoviesSeriesView(isActive: active)
        case .watchlist:
            WatchlistView()
        case .calendar:
            CalendarView()
        case .importPlaylists:
            ImportView()
        case .playlist(let id):
            if let playlist = model.playlist(id) {
                SongList(
                    source: .playlist(id), title: playlist.name,
                    empty: "Right-click any song and choose Add to Playlist.", isActive: active)
            } else {
                Text("That playlist has gone.").foregroundStyle(.secondary)
            }
        }
    }
}

/// The library search field, shown under the toolbar when the magnifying glass is on. The
/// Songs page has a bar of its own that's always there (`SongsSearchBar`), so it isn't
/// shown over that one.
private struct SearchBar: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            LibrarySearchField(
                prompt: "Search your songs, artists and albums", stays: false, focused: $focused)
            Button("Done") { model.searching = false }
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        // Opened by ⌘F or the magnifying glass it's typed in at once. Brought from Songs with
        // its words in, it leaves the space bar and the arrows to the player.
        .onAppear {
            if model.searchText.isEmpty { focused = true }
        }
        .task(id: model.searchAsked) {
            guard model.searchWanted else { return }
            await takeCursor($focused, model)
        }
    }
}

/// The search bar at the top of Songs (the owner, 2026-12-21: "a solid search bar which
/// sticks with the scroll. Easy to search for any song at any time"): always there, solid,
/// as wide as the page, and above the list, so the songs scroll under it and it never
/// moves. ⌘F and the magnifying glass put the typing cursor in it. It never takes the
/// cursor by itself: the space bar and the arrows stay the player's until it's clicked.
struct SongsSearchBar: View {
    /// Songs is the page showing.
    let isActive: Bool
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        LibrarySearchField(prompt: "Search your songs", stays: true, focused: $focused)
            .font(.title3)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(shape.fill(Theme.current.field))
            .overlay(shape.strokeBorder(focused ? AnyShapeStyle(.tint) : Theme.current.fieldEdge, lineWidth: 1))
            // Anywhere on the bar is the bar, not only the words in it.
            .contentShape(shape)
            .onTapGesture { focused = true }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            // Asked for on another page too (⌘F on Home): the bar can only take the cursor once this
            // page is in the window, a moment after it's the one showing.
            .task(id: "\(isActive) \(model.searchAsked)") {
                guard isActive, model.searchWanted else { return }
                await takeCursor($focused, model)
            }
    }
}

/// The typing cursor put in a search bar that was asked for: tried for half a second, since a bar just put
/// in the window can't take it at once.
@MainActor
private func takeCursor(_ focused: FocusState<Bool>.Binding, _ model: AppModel) async {
    model.searchWanted = false
    for _ in 0..<10 {
        focused.wrappedValue = true
        try? await Task.sleep(for: .milliseconds(50))
        if focused.wrappedValue || Task.isCancelled { return }
    }
}

/// The box both search bars share: a magnifying glass, the words, and a ✕ to clear them.
private struct LibrarySearchField: View {
    let prompt: String
    /// Songs' own bar, which is there whether anything is searched for or not.
    let stays: Bool
    @FocusState.Binding var focused: Bool
    @Environment(AppModel.self) private var model
    /// What's in the box. The lists are searched once the typing has paused for a
    /// moment, not at every letter: working a long list out again takes the app about
    /// half a second, and with that done for each letter the letters themselves were
    /// held up (the owner, 2026-10-08: "takes a long time to even be able to type").
    @State private var typed = ""

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $typed)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { search(typed) }
                .task(id: typed) {
                    guard typed != model.searchText else { return }
                    try? await Task.sleep(for: .milliseconds(250))
                    if !Task.isCancelled { search(typed) }
                }
                .onChange(of: model.searchText, initial: true) {
                    if model.searchText != typed { typed = model.searchText }
                }
                .onExitCommand {
                    typed = ""
                    model.searching = false
                    focused = false
                }
            if !typed.isEmpty {
                Button {
                    typed = ""
                    search("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Clear")
            }
        }
    }

    /// Searched for from Songs' own bar, the library is being searched on every page (as
    /// it is from the magnifying glass), so another page shows its bar with the words in.
    private func search(_ words: String) {
        if stays, model.searching == words.isEmpty { model.searching = !words.isEmpty }
        model.searchText = words
    }
}

/// A small sheet that asks for one name.
private struct NameSheet: View {
    let prompt: NamePrompt
    @State private var name = ""
    /// Return again, or held, as the sheet goes away: one playlist, not two.
    @State private var isDone = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(prompt.title).font(.headline)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
                .onSubmit(finish)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(prompt.button, action: finish)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .onAppear { name = prompt.name }
    }

    private func finish() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !isDone, !trimmed.isEmpty else { return }
        isDone = true
        prompt.done(trimmed)
        dismiss()
    }
}

/// How much of the daily download limit is used, always in view: "12/250", green while
/// there's plenty left, orange from three fifths of it, red from 85%.
private struct DailyLimitCounter: View {
    let use: DailyUse

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(colour).frame(width: 8, height: 8)
            Text(use.text)
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(colour)
            Text("downloads today").foregroundStyle(.secondary)
        }
        .help(use.explained)
        .accessibilityElement(children: .combine)
    }

    private var colour: Color {
        switch use.level {
        case .safe: .green
        case .middling: .orange
        case .nearlyOut: .red
        }
    }
}

/// The bottom of the sidebar: what's in the library, and what's still waiting.
private struct StatusFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .bottom) {
        VStack(alignment: .leading, spacing: 3) {
            if model.profiles.profiles.count > 1 {
                // Whose music this is, once there's more than one person. Click to switch.
                OpenSettings(at: "profile") {
                    Label(model.profiles.current.name, systemImage: "person.crop.circle")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.plain)
                .help("The profile in use. Click to switch (Settings → Profile).")
                .padding(.bottom, 3)
            }
            if let use = model.dailyUse {
                DailyLimitCounter(use: use)
                    .padding(.bottom, 3)
            }
            let songs = model.library.tracks.count
            Text(songs == 1 ? "1 song" : "\(songs.formatted()) songs")
            // As many as the sidebar's Not Identified Yet has.
            let unidentified = model.library.unconfirmed.count
            if unidentified > 0 {
                Text("\(unidentified.formatted()) not identified yet")
                    .foregroundStyle(.secondary)
            }
            if let version = model.engineVersion {
                Text("Engine \(version)").foregroundStyle(.tertiary)
            }
        }
        Spacer()
        OpenSettings {
            Image(systemName: "gearshape").font(.title3)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Settings")
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }
}

/// Two things about the big player page covering the window, kept out of `RootView`'s
/// body, which is as much as the compiler will take in one piece.
/// While a film, or a video, has the whole window, the page under it is
/// hidden from macOS as well as covered (the owner, 2026-10-18: "for some reason it reads
/// information behind the video": a Continue Watching card's tooltip, "S1 E1 · First
/// Period", showed over the film where the pointer rested after the click that played it).
/// The page is in a view of macOS's own beside the one the film is drawn in, and macOS
/// shows a view's tooltips wherever it lies, under whatever covers it, until it's hidden.
/// Hidden, it's also not drawn while the film plays. The sidebar and the page come back
/// as they were when the film shuts.
private struct PageUnderPicture: NSViewRepresentable {
    let hidden: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let hidden = hidden
        // Once it's in its window, and after SwiftUI has put the film over the page.
        DispatchQueue.main.async {
            guard let content = view.window?.contentView, let pages = Self.outermostSplit(in: content) else { return }
            if pages.isHidden != hidden { pages.isHidden = hidden }
        }
    }

    /// The sidebar and the page beside it: the window's outermost split view.
    static func outermostSplit(in root: NSView) -> NSSplitView? {
        var looking = [root]
        while !looking.isEmpty {
            let view = looking.removeFirst()
            if let split = view as? NSSplitView { return split }
            looking += view.subviews
        }
        return nil
    }
}

private struct PlayerPageOpening: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var shown: Bool

    func body(content: Content) -> some View {
        content
            // Settings → Play Options: playing something opens the big player.
            .onChange(of: model.player.playsAsked) {
                if UserDefaults.standard.bool(forKey: Player.opensBigPlayerKey), !model.film.isOpen {
                    shown = true
                }
            }
            // A trailer opens it, and shuts it again when it's over.
            .onChange(of: model.wantsBigPlayer) {
                guard let wanted = model.wantsBigPlayer else { return }
                model.wantsBigPlayer = nil
                shown = wanted
            }
            // A search box left with the typing cursor would show its outline through
            // the page that has just covered it.
            .onChange(of: shown) { _, isShown in
                if isShown {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    model.searching = false
                }
            }
    }
}

/// Customise Sidebar (the owner, 2026-10-08): which rows the sidebar shows. A row taken
/// out is only out of the sidebar: nothing of its page is lost, and it comes back here.
/// Since 2026-11-11 also where each row is (the owner: "allow all the options in the
/// sidebar to be customized ... Moving to different subcategories, and mixing and matching
/// outside of their predetermined spot"): a row is dragged to another place in its section,
/// or moved up, down or into another section from its menu, and the sections are put in
/// order with their arrows. The layout of this sheet is mine, until the owner draws it.
private struct CustomiseSidebar: View {
    @Binding var savedEntries: String
    @Binding var savedHidden: String
    @Binding var savedLayout: String
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model

    var body: some View {
        let shown = SidebarChoice.read(savedEntries)
        let layout = SidebarLayout.read(savedLayout)
        VStack(spacing: 0) {
            HStack {
                Text("Customise Sidebar").font(.title2.weight(.semibold)).heading()
                Spacer()
                Button("Standard Order") { savedLayout = "" }
                    .disabled(layout == .standard)
                    .help("Every row back in the section and place it started in. What's shown stays as it is.")
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            List {
                ForEach(Array(layout.sections.enumerated()), id: \.element.name) { place, section in
                    let keys = section.rows.filter(offered)
                    Section {
                        if keys.isEmpty {
                            Text(
                                section.name == SidebarLayout.playlists
                                    ? "Your playlists" : "Nothing here. Move a row in from its menu.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(keys, id: \.self) { key in
                            row(key, in: section, layout: layout, shown: shown)
                        }
                        .onMove { from, to in
                            // Places among the rows shown here, as places in the whole section.
                            let all = section.rows
                            let offsets = from.compactMap { all.firstIndex(of: keys[$0]) }
                            let destination = to < keys.count ? all.firstIndex(of: keys[to]) ?? all.count : all.count
                            change { $0.move(in: section.name, from: offsets, to: destination) }
                        }
                    } header: {
                        HStack {
                            Text(section.name)
                            Spacer()
                            Button { change { $0.nudgeSection(section.name, by: -1) } } label: {
                                Image(systemName: "chevron.up")
                            }
                            .disabled(place == 0)
                            .help("Move \(section.name) up")
                            Button { change { $0.nudgeSection(section.name, by: 1) } } label: {
                                Image(systemName: "chevron.down")
                            }
                            .disabled(place == layout.sections.count - 1)
                            .help("Move \(section.name) down")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .scrollContentBackground(Theme.current.listBackground)
            Text(
                "Drag a row to another place in its section, or use its menu to move it to another "
                    + "section. Your own playlists are always at the top of Playlists. Settings is beside "
                    + "your name.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
    }

    /// One row: shown or not, and its menu (up, down, into another section).
    private func row(_ key: String, in section: SidebarLayout.Section, layout: SidebarLayout, shown: [String])
        -> some View
    {
        let entry = SidebarItem(key: key)
        let library = SidebarChoice.all.contains(key)
        let rows = section.rows.filter(offered)
        return HStack {
            Toggle(
                isOn: Binding(
                    get: { library ? shown.contains(key) : !SidebarRows.hidden(savedHidden).contains(key) },
                    set: { on in
                        if library {
                            savedEntries = SidebarChoice.write(
                                on ? SidebarChoice.adding(key, to: shown) : shown.filter { $0 != key })
                        } else {
                            savedHidden = SidebarRows.write(savedHidden, key, shown: on)
                        }
                    })
            ) { Label(entry.title, systemImage: entry.symbol) }
            // The sidebar keeps at least one of Music's own entries.
            .disabled(library && shown == [key])
            Spacer()
            Menu {
                Button("Move Up") { change { $0.nudge(key, by: -1, offered: offered) } }
                    .disabled(rows.first == key)
                Button("Move Down") { change { $0.nudge(key, by: 1, offered: offered) } }
                    .disabled(rows.last == key)
                Divider()
                ForEach(layout.sections.map(\.name).filter { $0 != section.name }, id: \.self) { name in
                    Button("Move to \(name)") { change { $0.move(key, to: name) } }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Move \(entry.title) up, down or to another section")
        }
    }

    /// The rows this profile may have at all (none for adults in a child's).
    private func offered(_ key: String) -> Bool {
        SidebarRows.offered(key, isChild: model.profiles.current.isChild, videos: model.profiles.current.showsVideos)
    }

    private func change(_ edit: (inout SidebarLayout) -> Void) {
        var layout = SidebarLayout.read(savedLayout)
        edit(&layout)
        savedLayout = layout == .standard ? "" : layout.write()
    }
}

/// Asked before a song goes into a playlist that has it already: skip those, or add
/// them again. (A modifier of its own: the main view's body is long enough as it is.)
/// The two questions before a download is deleted: from the computer (to the Trash), and
/// from the library only (its file kept). Kept apart from the window's own view, which
/// is as much as the compiler will take in one piece.
private struct DeletingQuestions: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                Self.question(model.deletingDownloads ?? []),
                isPresented: Binding(
                    get: { model.deletingDownloads != nil },
                    set: { if !$0 { model.deletingDownloads = nil } })
            ) {
                Button("Move to Trash", role: .destructive) {
                    if let tracks = model.deletingDownloads { model.deleteDownloads(tracks) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "It goes to the Trash with its lyrics, and comes off your playlists and "
                        + "favourites. You can download it again.")
            }
            // A video file in the Movies folder or the videos folder (2026-10-17): only
            // to the Trash, where the Finder can put it back.
            .confirmationDialog(
                "Move “\(model.trashingFile?.url.lastPathComponent ?? "")” to the Trash?",
                isPresented: Binding(
                    get: { model.trashingFile != nil },
                    set: { if !$0 { model.trashingFile = nil } })
            ) {
                Button("Move to Trash", role: .destructive) {
                    if let file = model.trashingFile { model.trashMedia(file) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "The file itself goes to the Trash, and leaves the app's lists. The Finder can "
                        + "put it back from the Trash.")
            }
            // A card of Videos → Movies/Series: a film (and any copy of it), or every episode
            // of a series that's here, to the Trash one file at a time (2026-11-05).
            .confirmationDialog(
                Self.trashQuestion(model.trashingCard),
                isPresented: Binding(
                    get: { model.trashingCard != nil },
                    set: { if !$0 { model.trashingCard = nil } })
            ) {
                Button("Move to Trash", role: .destructive) {
                    if let card = model.trashingCard { model.trashKept(card) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "The files themselves go to the Trash, and leave the app's lists. The Finder can "
                        + "put them back from the Trash.")
            }
            // A series' watched episodes (2026-12-23): only files whose every episode is watched.
            .confirmationDialog(
                model.trashingWatched?.question ?? "",
                isPresented: Binding(
                    get: { model.trashingWatched != nil },
                    set: { if !$0 { model.trashingWatched = nil } })
            ) {
                Button("Move to Trash", role: .destructive) {
                    if let watched = model.trashingWatched { model.trashKept(watched.card, only: watched.files) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    (model.trashingWatched?.staying ?? "") + " The files themselves go to the Trash; the Finder can "
                        + "put them back from there.")
            }
            .confirmationDialog(
                Self.question(model.removingDownloads ?? [], fromLibrary: true),
                isPresented: Binding(
                    get: { model.removingDownloads != nil },
                    set: { if !$0 { model.removingDownloads = nil } })
            ) {
                Button("Delete from Library", role: .destructive) {
                    if let tracks = model.removingDownloads {
                        model.deleteDownloads(tracks, keepingFiles: true)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "It leaves your library, playlists and favourites. Its file stays on this "
                        + "Mac, with its lyrics: set aside in the library folder's “_Replaced” "
                        + "folder, where nothing is ever deleted for you.")
            }
    }

    /// "Move the 3 episodes of “Silo” to the Trash?", "Move “Nosferatu” to the Trash?"
    private static func trashQuestion(_ card: KeptShelf.Card?) -> String {
        guard let card else { return "" }
        let count = card.files.count
        if card.isShow {
            return count == 1
                ? "Move the episode of “\(card.name)” to the Trash?"
                : "Move the \(count) episodes of “\(card.name)” to the Trash?"
        }
        return count == 1 ? "Move “\(card.name)” to the Trash?" : "Move “\(card.name)” and its copy to the Trash?"
    }

    private static func question(_ tracks: [Track], fromLibrary: Bool = false) -> String {
        let whence = fromLibrary ? " from your library" : ""
        if tracks.count == 1, let only = tracks.first {
            return "Delete “\(only.title)”\(only.isVideo ? " (the video)" : "")\(whence)?"
        }
        return "Delete \(tracks.count) downloads\(whence)?"
    }
}

/// Download clicked on a film or an episode that's on this Mac already (2026-12-23).
private struct AnotherCopyQuestion: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.alert(
            model.anotherCopy?.question ?? "",
            isPresented: Binding(get: { model.anotherCopy != nil }, set: { if !$0 { model.anotherCopy = nil } })
        ) {
            Button("Download Another Copy") { model.downloadAnotherCopy() }
            Button("Cancel", role: .cancel) { model.anotherCopy = nil }
        } message: {
            Text(model.anotherCopy?.words ?? "")
        }
    }
}

private struct AddingAgainQuestion: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let waiting = model.addingAgain
        content.alert(
            waiting?.question ?? "",
            isPresented: Binding(
                get: { model.addingAgain != nil }, set: { if !$0 { model.addingAgain = nil } })
        ) {
            if let waiting {
                if waiting.new.isEmpty {
                    Button("Add Again") { model.finishAdding(again: true) }
                    Button("Don't Add", role: .cancel) { model.addingAgain = nil }
                } else {
                    Button("Skip \(waiting.already == 1 ? "It" : "Them")") {
                        model.finishAdding(again: false)
                    }
                    .keyboardShortcut(.defaultAction)
                    Button("Add Again") { model.finishAdding(again: true) }
                    Button("Cancel", role: .cancel) { model.addingAgain = nil }
                }
            }
        } message: {
            if let waiting {
                Text(waiting.about)
            }
        }
    }
}

extension View {
    /// Songs let go of on this row of the sidebar. A drop is taken as far out as a chosen row's bar
    /// reaches (`chosenRow`): put on the row's words alone, it was 16 points of the row's 28, and songs
    /// let go near its edge went nowhere (2026-12-25).
    fileprivate func takesDrops<Dropped: Transferable>(
        of kind: Dropped.Type, _ take: @escaping ([Dropped]) -> Bool, isTargeted: @escaping (Bool) -> Void = { _ in }
    ) -> some View {
        padding(.horizontal, 8).padding(.vertical, 5)
            .dropDestination(for: kind) { dropped, _ in take(dropped) } isTargeted: { isTargeted($0) }
            .padding(.horizontal, -8).padding(.vertical, -5)
    }
}

/// What can be dropped on a playlist in the sidebar, or on Favourites (`DraggedSongs.songs`): downloads by their ids
/// (every one picked on the Downloads page), any other song by its file.
private struct DroppedSong: Transferable {
    let what: DraggedSongs.Dropped

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: CarriedDownloads.kind) { data in
            DroppedSong(what: .text(String(decoding: data, as: UTF8.self)))
        }
        ProxyRepresentation(importing: { (file: URL) in DroppedSong(what: .file(file)) })
    }

    /// What was let go of: a drag from the Downloads page says nothing for itself (`CarriedDownloads`).
    @MainActor static func what(in dropped: [DroppedSong]) -> [DraggedSongs.Dropped] {
        dropped.isEmpty
            ? [.text(DraggedSongs.text(of: CarriedDownloads.ids(in: [])))] : dropped.map(\.what)
    }
}
