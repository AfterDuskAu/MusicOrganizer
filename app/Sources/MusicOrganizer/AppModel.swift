import AppKit
import MusicOrganizerKit
import Network
import Observation
import UniformTypeIdentifiers
import os

/// The app's state: the engine, the library it has open, and the player.
///
/// The app never writes inside the library. It reads audio and cover files to play and
/// show them; every change goes through the engine (CLAUDE.md rule 3).
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case starting
        case needsLibrary
        case loading
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .starting {
        didSet { phaseChanged() }
    }
    /// Bear Media's loading screen (the owner, 2026-10-17: "the loading screen should
    /// load whatever is needed for the app to immediately start ... it holds it until
    /// it's done"): from the app's start until the library is read and the first page
    /// made under it, or there's something to ask. Since 2026-11-05 it's a three-second
    /// film (`OpeningFilm`, the name in particles since 2026-11-06), three seconds at least
    /// ("make it 3 seconds like the other opening screens"; five before), its last picture
    /// held until the app is ready; `RootView` also keeps it up until it has played through.
    private(set) var showingBear = true
    @ObservationIgnored private var bearGoing: Task<Void, Never>?
    static let bearAtLeast: Double = 3

    /// What the app needs is ready (or it has something to say): the bear goes, once
    /// it has been there three seconds from the app's start. A timing run doesn't wait;
    /// `MUSICORG_BEAR_SECONDS` holds it longer, for a picture of what's under it.
    private func bearMayGo() {
        guard showingBear, bearGoing == nil else { return }
        let held = ProcessInfo.processInfo.environment["MUSICORG_BEAR_SECONDS"].flatMap(Double.init)
        let left = (held ?? (Bench.isOn ? 0 : Self.bearAtLeast)) - Bench.sinceLaunch()
        bearGoing = Task { [weak self] in
            if left > 0 { try? await Task.sleep(for: .seconds(left)) }
            self?.showingBear = false
            Bench.mark("the loading screen may go")
        }
    }
    /// The main library's lists. Without the owner's downloads, if they're kept separate.
    private(set) var library = Library.empty
    /// Every song, wherever it's shown: for favourites, playlists and "is it mine already?".
    private(set) var everything = Library.empty
    /// Songs and videos downloaded from YouTube Music, newest first (Discover → Downloads).
    private(set) var downloaded: [Track] = []
    /// Saved videos (Library → Videos). Empty while downloads are kept under Discover.
    private(set) var videos: [Track] = []
    /// Settings → Downloads: downloads stay under Discover until the owner says otherwise.
    var keepDownloadsSeparate = UserDefaults.standard.object(forKey: "keepDownloadsSeparate")
        as? Bool ?? true
    {
        didSet {
            UserDefaults.standard.set(keepDownloadsSeparate, forKey: "keepDownloadsSeparate")
            Task { await arrange() }
        }
    }
    /// Goes up whenever the songs change, so lists know to work themselves out again.
    private(set) var libraryVersion = 0
    /// Goes up whenever a play is counted.
    private(set) var playsVersion = 0
    /// Goes up whenever a song's listening time changes. Apart from the plays: a list
    /// only works itself out again for it while its Listened column is showing.
    private(set) var listenedVersion = 0
    private(set) var engineSettings: EngineSettings? {
        // Movies/Series was looked for in another folder than this: before the engine had said which was
        // chosen, or before another was (2026-12-28: a series' page showed none of its episodes as here).
        didSet { if let keptLookedIn, keptLookedIn != mediaFolders { Task { await lookAtKeptFilms() } } }
    }
    private(set) var lyricsSearch: LyricsSearch?

    enum LyricsSearch: Equatable {
        case working(done: Int, total: Int)
        case finished(LyricsRun)
        case undoing(LyricsRun)
    }
    /// The same for covers (Find Missing Covers, 2026-12-25).
    private(set) var coverSearch: LyricsSearch?
    /// Which run each shows, so that one the engine was stopped under doesn't speak for the next.
    @ObservationIgnored private var lookTurns = [false: 0, true: 0]
    /// What the engine is taking back (`undo(batch:)`), to be told how it went.
    private var undoing: ((_ went: UndoEnd?) -> Void)?
    var isUndoing: Bool { undoing != nil }
    private(set) var status: LibraryStatus?
    /// What could lose the library's files, in sentences (Settings → Downloads): asked for once an
    /// opening, after the first page shows, and whenever Settings is opened (`askWarnings`).
    private(set) var libraryWarnings: [String] = []
    /// The room the songs set aside in the library's `_Replaced` folder take, asked with those.
    private(set) var setAsideRoom: SetAside?
    private(set) var root: URL?
    private(set) var engineVersion: String?
    private(set) var listening = Listening.empty
    private(set) var favourites = Set<String>()
    /// Songs from YouTube played all the way through, by YouTube id (the red checkmark
    /// on What's New, Find and YouTube Music). Kept for good, per profile.
    private(set) var heard = Set<String>()
    /// Something to tell the owner (a change the engine refused), shown as an alert.
    var notice: String? {
        didSet { if notice == nil { tellNews() } }
    }
    /// A name being asked for: a new playlist, or a new name for one.
    var namePrompt: NamePrompt?
    /// The song whose details are being edited by hand.
    var editing: Track?
    /// Something to explain to the owner that isn't a failure (a feature that's coming).
    var info: Info? {
        didSet { if info == nil { tellNews() } }
    }

    struct Info {
        let title: String
        let text: String
    }

    /// What the engine has to say that nobody asked for, till it's been told (`OwnerNews`).
    @ObservationIgnored private var news = OwnerNews()
    @ObservationIgnored private var tellingNews: Task<Void, Never>?
    /// The loading screen is up, or there's no window yet: said by `RootView`.
    @ObservationIgnored var underLoadingScreen = true {
        didSet { if !underLoadingScreen { tellNews() } }
    }

    /// The engine found one of the app's own files damaged, and put it aside (`settings.put_aside`).
    func filePutAside(_ message: String) {
        news.came(message)
        tellNews()
    }

    /// The next of it, in the app's own alert, if it can be seen now. Asked again whenever that may have
    /// changed: an alert shut, the loading screen gone, the window back from the menu bar.
    private func tellNews() {
        guard !news.waiting.isEmpty, tellingNews == nil else { return }
        tellingNews = Task {
            // A moment on: an alert that was just shut has to be gone, or the next doesn't show.
            try? await Task.sleep(for: .milliseconds(400))
            tellingNews = nil
            let alertUp = notice != nil || info != nil
            guard let text = news.next(alertUp: alertUp, seen: !underLoadingScreen && !inMenuBar) else { return }
            if Bench.isOn { Bench.say("BENCH news: \(text)") }
            info = Info(title: "One of Bear Media's Files Was Damaged", text: text)
        }
    }

    /// A song's video has the whole screen (`setPictureFullScreen`).
    private(set) var pictureFullScreen = false {
        didSet { videoOnlyInBigPlayer() }
    }
    /// The window whose title bar was made plain for its way into full screen
    /// (`plainTitleBar`), until it's the look's again.
    @ObservationIgnored private weak var plainTitled: NSWindow?
    /// Goes up at each key that worked a film, or a video on the whole screen: their
    /// controls come up for it, as they do for the mouse, so the change can be seen.
    private(set) var keyPresses = 0
    /// The app put its window into macOS's full screen for that, so it takes it out
    /// again afterwards. Kept here, not in the view: the view is rebuilt as the window
    /// changes, and forgot.
    @ObservationIgnored private var tookTheScreen = false

    /// The YouTube Queue: songs from YouTube Music put on with Up Next, in order. A
    /// playlist of songs that aren't downloaded, kept with the profile's settings. Shown
    /// under YouTube Music in the sidebar while it has anything in it.
    private(set) var youtubeQueue: [SearchResult] = AppModel.savedYouTubeQueue()
    private static let youtubeQueueKey = "youtubeQueue"

    // The YouTube Music search page.
    var youtubeQuery = ""
    private(set) var youtubeResults: [SearchResult] = []
    /// Fans' mashups and remixes for the search on the page, and the search they answer.
    private(set) var youtubeUploads: [SearchResult] = []
    @ObservationIgnored private var youtubeUploadsFor = ""
    /// Every one found since the app opened, by its id: from Up Next or the player it's
    /// downloaded under the names it was shown by here.
    @ObservationIgnored private var uploadsFound: [String: SearchResult] = [:]
    /// The songs searches found since the app opened, by id, to be handed back when one is
    /// downloaded from the player too (`SearchResult.candidate`).
    @ObservationIgnored private var songsFound: [String: SearchResult] = [:]
    private(set) var youtubeSearching = false
    /// The words and the place of the search on the page (or on its way), whatever has been typed
    /// in the box since; and which asking is the newest: an answer to an older one is dropped.
    @ObservationIgnored private var youtubeSearched: (query: String, source: MusicSearchSource)?
    @ObservationIgnored private var youtubeAsked = NewestAsked()
    /// How many results the last search asked for, and whether asking for more may find more.
    private(set) var youtubeLimit = AppModel.youtubeStep
    private(set) var youtubeHasMore = false
    static let youtubeStep = 25
    static let youtubeMost = 100
    static let soundCloudMost = 50
    private(set) var youtubeProblem: String?
    /// That's why the search couldn't be made, not that nothing was found: it can be tried again.
    private(set) var youtubeFailed = false
    /// In a child's profile: the songs the last search left out for having no clean version.
    private(set) var youtubeKidsNote: String?
    /// The owner's downloads that haven't arrived: waiting, downloading, or ended without
    /// the song. The engine's own list, so it's still right after the app restarts.
    private(set) var pending: [PendingDownload] = [] {
        // Put in place by anything else, it isn't the list the mark was given with.
        didSet { pendingMark = nil }
    }
    /// The engine's word for `pending` as it is (`DownloadsSince`).
    @ObservationIgnored private var pendingMark: String?
    /// Asked for a moment ago: the engine's list doesn't have them yet (by video id).
    private(set) var starting = Set<String>()
    /// Downloads that couldn't even be queued, and why (by video id).
    private(set) var startProblems: [String: String] = [:]
    @ObservationIgnored private var watchingDownloads = false
    /// The song that was playing, to know when the player has moved on from it.
    @ObservationIgnored private var lastTrack: Track?
    /// The player page's Download Video, with the song showing: the video found for a
    /// song (by the song's id in the app), what's being looked for, and what has none.
    private(set) var videoFor: [String: String] = [:]
    private(set) var findingVideoFor = Set<String>()
    private(set) var noVideoFor: [String: String] = [:]
    /// Why the looking for a song's video failed: it can be tried again, unlike one with none.
    private(set) var videoProblems: [String: String] = [:]
    @ObservationIgnored private var watchingDailyLimit = false
    /// What Download Automatically last started from.
    @ObservationIgnored private var lastAuto: [DiscoverSeed]?

    enum DownloadState: Equatable {
        case working
        case failed(String)
    }
    var searchText = ""
    /// An album clicked on a page, for the window to open over that page.
    var openedAlbum: Album?
    /// The search field is tucked away behind a magnifying glass until it's wanted.
    var searching = false {
        didSet { if !searching { searchText = "" } }
    }
    /// Goes up when ⌘F or the magnifying glass is used: the search bar that's showing, Songs' own or
    /// the one over another page of the library, takes the typing cursor.
    private(set) var searchAsked = 0
    /// Asked for, and not taken yet: Songs isn't the page showing.
    @ObservationIgnored var searchWanted = false

    /// Songs, with the typing cursor in its search bar (⌘F).
    func searchSongs() {
        askForCursor()
        show(.songs)
    }

    /// The library's search bar over the page that's showing, with the typing cursor in it; or put away.
    func searchHere(_ on: Bool) {
        searching = on
        if on { askForCursor() } else { searchWanted = false }
    }

    private func askForCursor() {
        searchWanted = true
        searchAsked += 1
    }

    let player = Player()
    let lyrics = LyricsModel()
    /// Discover → What's New and Discover → Find: each keeps its own picks.
    let whatsNew = DiscoverPage(named: "whatsNew")
    /// Movies and channels: the add-ons' lists, and what's open from them.
    let media = MediaBrowser()
    /// The player for films and video files (libmpv). One film at a time.
    let film = FilmPlayer()
    /// Channels found for Explore's searched sections, by the words searched: kept while
    /// the app is open, so going back to a section doesn't ask again.
    var channelSearches: [String: [ChannelRef]] = [:]
    /// The channels the owner follows (Videos → Channel), by name.
    private(set) var followedChannels: [ChannelRef] = []
    /// Films being kept, or kept since the app opened, by what tells each from the rest
    /// (`PendingKeeps.Keep.slot`): its torrent and which film of it (2026-12-24: only its
    /// torrent until then), or (2026-10-17) the web address it's downloaded from. A download
    /// from an address is shown as a torrent's keep is.
    private(set) var filmKeeps: [String: TorrentStatus] = [:]
    private var filmKeepTasks: [String: Task<Void, Never>] = [:]
    /// Which following of each download is the newest (`follow`): one that was stopped, or left with
    /// its profile, and begun again must not be written over or let go of by the old one as it ends
    /// (2026-12-23).
    @ObservationIgnored private var keepTickets: [String: Int] = [:]
    /// The torrents downloaded from since the engine started: the engine may still have one from
    /// its last film, so it's left before the next is asked of it (`KeepTurns.turn`).
    @ObservationIgnored private var keptFrom: Set<String> = []
    /// The films being kept, or just kept, that Downloads lists: what each was asked
    /// for as, in the order asked. Not the ones kept from the Finder for adults.
    private(set) var listedKeeps: [PendingKeeps.Keep] = []
    /// Those kept from the Finder for adults: listed at the top of Videos → 18+ instead,
    /// and nowhere else (2026-10-17).
    private(set) var adultKeeps: [PendingKeeps.Keep] = []
    /// Goes up each time a film or a video has been kept, or moved to the Trash, so
    /// Videos → Movies/Series looks at its folders again; and what every page goes by for what's
    /// here with it (2026-12-28: an episode put in the Trash from its series' page stayed
    /// "Downloaded" there, with a Play that couldn't).
    private(set) var keptArrived = 0 {
        didSet { Task { await lookAtKeptFilms() } }
    }
    /// A video file the owner asked to move to the Trash, waiting for their yes.
    var trashingFile: VideoFiles.File?
    /// A card of Videos → Movies/Series the owner asked to move to the Trash (a film and
    /// any copy of it, or every episode of a series that's here), waiting for their yes.
    var trashingCard: KeptShelf.Card?
    /// Videos → Movies/Series (2026-11-05): what's in the Movies folder, a card a film or a
    /// series (`KeptShelf`), each with its plugin title where that's known. Looked at when
    /// that page shows, when a film's page first needs it, and when a film has arrived.
    private(set) var keptShelf = KeptShelf()
    /// The films downloaded on paired video apps (2026-11-10): Movies/Series offers the ones
    /// that aren't on this Mac, to get from the device.
    private(set) var deviceFilms = DeviceFilms()
    /// Whether Movies/Series is showing: a device's sync then looks at its films again.
    @ObservationIgnored var deviceFilmsShown = false
    /// They've been asked about since the app opened: until then, whether one is waited for isn't known.
    @ObservationIgnored private var deviceFilmsKnown = false
    private(set) var keptShelfLooked = false
    /// The room left on the Movies folder's disk, in bytes, when it was last looked at.
    private(set) var moviesFree: Int64?
    /// The Movies folder is on a disk that isn't connected (`KeptShelf.onDiskAway`).
    private(set) var moviesOnDiskAway = false
    @ObservationIgnored private var keptTitles = KeptTitles.load()
    @ObservationIgnored private var keptFiles: [KeptFile] = []
    @ObservationIgnored private var lookingUpKept = false
    /// The cards whose title couldn't be looked for just now, somebody who may have it not having
    /// answered: when. Looked for again an hour later (`.distantPast`: at the next look at the folder), with
    /// the internet back, or by Try Again.
    @ObservationIgnored private var keptUnasked: [String: Date] = [:]
    /// Goes up as the look-up of one ends: the page saying why it has no title waits on this.
    private var keptAnswers = 0
    /// Those looked for already in the look-up under way.
    @ObservationIgnored private var keptAsked: Set<String> = []
    /// How many looks at the Movies folder have begun: only the latest one's files are kept.
    @ObservationIgnored private var keptLooks = 0
    /// The Movies and videos folders `keptShelf` was last made from (`mediaFolders`).
    @ObservationIgnored private var keptLookedIn: [String?]?
    /// What a video file's row says about being converted for phones and tablets, by the
    /// file's path: "Converting… 42%", "Converted", or why it wasn't.
    private(set) var conversionNotes: [String: String] = [:]
    private var conversionWatch: Task<Void, Never>?
    /// The torrent the film player is playing from, if it is, and how that's going.
    private(set) var filmTorrent: String?
    private(set) var filmStatus: TorrentStatus?
    /// A film or episode that didn't start (`FilmStart`, the owner, 2026-11-11: "finding film"
    /// for minutes, then "a film couldn't be opened"): what the player says, and the other way
    /// to play it that it offers, once found.
    struct Stuck {
        let words: String
        /// Another way is being looked for.
        var looking = true
        var another: StreamsAnswer.Way?
        /// Try Another Way was clicked, and that way is being opened.
        var trying = false
        /// A plugin couldn't be asked, and may have one: Try Again looks once more (2026-12-28).
        var unsure = false
        /// The way that didn't start is being tried once more (`trySameWayAgain`).
        var sameAgain = false
    }

    private(set) var stuck: Stuck?
    /// Ways started by themselves in a row after one that couldn't play (`FilmStart.startsAnother`,
    /// the owner's yes, 2026-12-23): none again once the owner plays something.
    @ObservationIgnored private var movedOn = 0
    /// Said under the spinner while a way that started by itself is starting (`FilmStart.trying`).
    private(set) var trying: String?
    /// Since when the film in the player has been starting (nil once it has, and for a file on
    /// this Mac), and for how many seconds: the player's clock under its spinner.
    private(set) var startingSince: Date?
    private(set) var startingWaited = 0.0
    /// A film or an episode as it's asked for, by one of its ways to play: what the history, the next
    /// episode and another way to play it, if it doesn't start, go by once it's in the player.
    private struct FilmPlayed {
        let stream: MediaStream
        let title: String
        /// The film, or the episode's series, as it goes in the history when it opens. Nil for one from
        /// the Finder kept apart: nothing of it is remembered, even where the last film was got to.
        let entry: WatchHistory.Entry?
        /// The episode it is, for playing the one after it when it ends.
        var episode: EpisodeNow?
        /// From the Finder kept apart: its other ways are asked of the plugins for adults only.
        let apart: Bool
        /// The film or series, when its page said.
        let item: MediaItem?
        /// It started by itself, not by the owner's hand.
        let byItself: Bool
    }

    /// What's in the film player, and what it's been asked for and hasn't opened (`FilmTurn`, 2026-12-24).
    @ObservationIgnored private var turn = FilmTurn<FilmPlayed>()
    /// Who has each torrent, as its trackers said (`torrent.scrape`), asked when a film's ways
    /// to play are shown and kept in memory for ten minutes (2026-11-12).
    private(set) var swarmBook = SwarmBook()
    /// Videos played as themselves (a channel's video, a trailer): the picture shown is
    /// that very video, not the official video of a song with its name.
    @ObservationIgnored private var exactVideos = Set<String>()
    /// The channel each of those videos is from, where it's known (video id → channel id).
    @ObservationIgnored private var videoChannels: [String: String] = [:]
    /// Videos played in passing (a film's trailer): not noted as watched.
    @ObservationIgnored private var passing = Set<String>()
    /// Videos played from the Finder kept apart: not named in Control Centre, and no lyrics are
    /// looked up for them (2026-12-23: a trailer's title went to both).
    @ObservationIgnored private var apartVideos = Set<String>()
    let find = DiscoverPage(named: "find")
    /// Music Finder → Covers & Remixes: remixes and covers of the owner's songs.
    let remixes = DiscoverPage(named: "remixes")
    /// Music Finder → Playlists: playlists around what's been played.
    private(set) var foundPlaylists: [FoundPlaylist] = []
    private(set) var findingPlaylists = false
    private(set) var playlistsProblem: String?
    private(set) var playlistsNote: String?
    private(set) var playlistsAsked = false
    private var playlistsRound = 0
    /// The found playlist that's open, its songs, and how reading it went.
    private(set) var openedPlaylist: FoundPlaylist?
    private(set) var playlistSongs: [ImportCandidate] = []
    private(set) var readingPlaylist = false
    private(set) var playlistProblem2: String?
    /// In a child's profile: what was left out of the playlist that's open.
    private(set) var playlistKidsNote: String?
    /// What had been played when the playlists on the page were found (`Listening.playedStamp`).
    @ObservationIgnored private var playlistsStamp: String?
    @ObservationIgnored private var playlistsNewest = NewestAsked()
    /// Discover → Import Playlists: a playlist from elsewhere, and what was found of it.
    let importing = ImportPage()
    /// Settings → General → Paste a List: what's pasted, found and being added in its two cards,
    /// kept here so it's all there while they're closed (2026-12-24).
    let pasting = PasteJobs()
    /// Library → Artists: the Discover side's artists, and the artist being looked at.
    let artistBrowser = ArtistBrowser()
    /// The page the Artists page's Back went to last: it's to be as it was left.
    @ObservationIgnored private var cameBackTo: SidebarItem?
    /// A page to open in the sidebar, asked for from somewhere else in the app (Artist
    /// Info on a song). The main view opens it and clears this.
    var goTo: SidebarItem?
    /// How often a button has sent the owner to a part of Settings (`openSettings`).
    private(set) var settingsAsked = 0

    /// Settings, at one of its parts by its name (`SettingsGroup`). Counted, so the same part asked
    /// for twice is gone to twice, wherever the page was scrolled to in between.
    func openSettings(at part: String) {
        UserDefaults.standard.set(part, forKey: SettingsView.tabKey)
        settingsAsked += 1
        goTo = .settings
    }
    /// The page of the sidebar that's showing (the main view says): what a film's or a
    /// series' page is opened over.
    @ObservationIgnored var pageShowing: SidebarItem = .songs {
        didSet { pageChanged() }
    }
    /// What's open over each page of the sidebar, the last opened on top, for Back to go to
    /// the page that was showing before (`BackTrail`; the owner, 2026-11-11: "Back should
    /// always go to the page it was on previously and in the same spot in the scroll").
    private(set) var trail = BackTrail<SidebarItem, OverPage>()
    /// The page an artist was opened from (Artist Info on a song, an artist on Home): the
    /// Artists page's Back goes there again once there's no artist before it to go to.
    @ObservationIgnored private var artistCameFrom: SidebarItem?
    /// How many times each page's row in the sidebar has been clicked, each page's count
    /// on its own, so a click tells only the page clicked.
    @ObservationIgnored private var sidebarClicks: [SidebarItem: SidebarClicks] = [:]

    /// A row of the sidebar clicked (or Home's View More, which is a way to the same page).
    /// A Finder puts its search away and shows its lists again, with the genres chosen
    /// before (the owner, 2026-10-17: "clicking Series Finder after a search should move
    /// it back to series finder, it stays on the searched platform until it's manually
    /// erased"). Whether its page was showing or not: a page kept out of the window
    /// (`PageHost`) is as it was left, search and all, until it's told.
    /// Whatever was open over the page (a film, a series, a channel) is put away too: the
    /// row is a way to the page itself, as a Finder's was before.
    func clickedInSidebar(_ entry: SidebarItem) {
        clicks(on: entry).count += 1
        // Only when something's open over it: every page kept reads the trail, so clearing an
        // empty one drew about twenty cards out of sight again at every click (2026-12-26).
        if trail.isCovered(entry) { trail.clear(entry) }
        pageChanged()
        artistCameFrom = nil
    }

    /// A page opened over the page that's showing (or over `base`): Back comes back to it,
    /// as it was left.
    func openOver(_ page: OverPage, on base: SidebarItem? = nil) {
        trail.open(page, on: base ?? pageShowing)
        pageChanged()
    }

    /// Another page shown, as itself (Home's View More): nothing left open over it.
    func show(_ page: SidebarItem) {
        if trail.isCovered(page) { trail.clear(page) }
        goTo = page
    }

    /// Back, from the page on top of `base`'s trail: the one under it shows again.
    func goBack(on base: SidebarItem) {
        trail.back(on: base)
        pageChanged()
    }

    /// Another page is in sight, or another title's: a card clicked on the one before, whose film or episode
    /// is still being found, starts nothing here (`CardClicked`).
    private func pageChanged() {
        if startingEpisode != nil { cardClicked.moved(to: standing) }
    }

    /// The clicks on one page's row, for that page to watch.
    func clicks(on entry: SidebarItem) -> SidebarClicks {
        if let made = sidebarClicks[entry] { return made }
        let made = SidebarClicks()
        sidebarClicks[entry] = made
        return made
    }

    // MARK: Home (the owner's drawing, 2026-10-08)

    /// Which rows the Home page shows, in order. Its Overview changes it.
    var homeLayout = AppModel.keptHomeLayout() {
        didSet { homeLayout.save() }
    }

    /// The owner's Home page, with the Recommended rows they asked for (2026-10-15),
    /// New Episodes (2026-10-18) and Recommended From Your Favourites (2026-11-17) put on it the
    /// first time it's opened since.
    private static func keptHomeLayout() -> HomeLayout {
        var layout = HomeLayout.saved()
        if !UserDefaults.standard.bool(forKey: HomeSection.recommendedAdded) {
            layout.addRecommended()
            layout.save()
            UserDefaults.standard.set(true, forKey: HomeSection.recommendedAdded)
        }
        if !UserDefaults.standard.bool(forKey: HomeSection.newEpisodesAdded) {
            layout.addNewEpisodes()
            layout.save()
            UserDefaults.standard.set(true, forKey: HomeSection.newEpisodesAdded)
        }
        // Recommended From Your Favourites (2026-11-17), once.
        if !UserDefaults.standard.bool(forKey: HomeSection.likedAdded) {
            layout.addLiked()
            layout.save()
            UserDefaults.standard.set(true, forKey: HomeSection.likedAdded)
        }
        return layout
    }
    /// What's been watched: Home's Continue Watching and Recently Watched.
    private(set) var history = WatchHistory.saved()
    /// The movies and series marked with the heart.
    private(set) var mediaFavourites = MediaFavourites.saved()
    /// The movies and series given a thumbs down (2026-11-17): never recommended, and a series
    /// never says it has new episodes (`ThumbsDown`). A profile's own.
    private(set) var thumbsDown = ThumbsDown.saved()
    /// The titles taken out of Home's Continue Watching or New Episodes (2026-12-12), each until
    /// it's played again or, for New Episodes, until another episode comes out (`RowRemovals`).
    /// A profile's own, and it travels with the sync.
    private(set) var rowRemovals = RowRemovals.saved()
    /// An episode whose ways to play its series' page is to show: the next one, when it
    /// couldn't be played by itself the way the last one was (`playEpisode(after:)`).
    struct EpisodeAsk: Equatable {
        let series: String
        let episode: String
        /// Said when only the episodes on this Mac can be listed and it isn't one: not at the player's ✕,
        /// where nothing was asked for.
        var says = true
    }
    var episodeToChoose: EpisodeAsk?
    /// The episode in the film player.
    private var episodeNow: EpisodeNow? { turn.playing?.episode }
    /// The film or episode in the film player, as the history knows it.
    private var watchingFilm: String? { turn.playing?.entry?.id }
    /// Where the film or video playing has got to, noted in passing every ten seconds and not yet
    /// in the history (`PlaceNow`, 2026-12-23): it goes in at a pause, the end, the film shut, the
    /// app quitting, the profile left, and once a minute (`foldPlaceNow`).
    @ObservationIgnored private var placeNow: PlaceNow?
    @ObservationIgnored private var placeFoldedAt = Date()
    /// The small note's own file, in the app's cache folder (never in the library).
    nonisolated static let placeNowFile: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("org.musicorganizer.app/place-now.json")
    }()

    // MARK: the records kept, and what's worked out from them (2026-11-14)

    /// The records written off the main thread, a moment after they change (`Records`): what's
    /// waiting goes at once before the app quits, before a profile is left, before the
    /// settings themselves are read, and before a paired video app is given this profile's
    /// watching. Nothing is lost by the wait.
    @ObservationIgnored let saver = Records()

    /// Counts up whenever this profile's records change. What's worked out from them (the
    /// Recommended rows' taste, what's being carried on, which series have new episodes) is
    /// kept until it does, and a page waits on this count as it would on the records
    /// themselves, so it's drawn again when they change and not otherwise.
    private(set) var recordsChanged = 0
    @ObservationIgnored private var workedOut: [String: Any] = [:]

    /// Something worked out from the records, kept until they change. Reading it makes the
    /// page wait on `recordsChanged`, as it would on the records themselves.
    private func worked<T>(_ key: String, _ make: () -> T) -> T {
        _ = recordsChanged
        // Looked for first, then read: read at once, a question not asked yet would be taken as
        // answered with nothing whenever nothing is one of its answers (2026-12-26; none is today).
        if let one = workedOut[key], let kept = one as? T { return kept }
        let made = make()
        workedOut[key] = made
        return made
    }

    /// The records changed: what was worked out from them is no longer good, and the pages
    /// that go by it are drawn again.
    private func changedRecords() {
        workedOut = [:]
        recordsChanged += 1
    }

    /// A series' episodes were read: what was worked out from them is no longer good, but the
    /// records themselves haven't changed, so nothing is drawn again for it by itself.
    private func clearWorked() { workedOut = [:] }

    /// Each of these writes that record out as JSON, which for what's been watched (thousands
    /// of ids) and the progress of every series is most of the work of a click: `Records` does
    /// it off the main thread a quarter of a second later, once however many times the record
    /// changed meanwhile.
    private func keepFinished() {
        changedRecords()
        let done = finished
        saver.save(Finished.key) { done.save() }
    }

    private func keepProgress() {
        changedRecords()
        let progress = seriesProgress
        saver.save(SeriesProgress.key) { progress.save() }
    }

    /// Progress that stands the same as far as a page shows (only when each series was read):
    /// kept for next time, with nothing drawn again for it (`SeriesProgress.sameToShow`).
    private func noteProgressQuietly(_ progress: SeriesProgress) {
        progressStore = progress
        saver.save(SeriesProgress.key) { progress.save() }
    }

    private func keepHistory() {
        changedRecords()
        let places = history
        saver.save(WatchHistory.key) { places.save() }
    }

    /// A place noted in passing: kept in memory, and in its small file (a few hundred bytes, off
    /// the main thread) in case the app is stopped hard before it goes into the history.
    private func notePlaceNow(_ note: PlaceNow) {
        // Another video or episode now (the next in a queue): the last one's note goes into the
        // history first, or its last minute would be lost.
        if let before = placeNow, before.part != note.part || before.profile != note.profile { foldPlaceNow() }
        placeNow = note
        saver.save("placeNow", toFile: true) { note.write(to: AppModel.placeNowFile) }
    }

    /// The place noted in passing put into the history (and, for a film, how far it got: the
    /// orange tick). Nothing happens when there's none.
    private func foldPlaceNow(tick: Bool = true) {
        placeFoldedAt = Date()
        guard let note = placeNow else { return }
        placeNow = nil
        guard history.take(note) else { return }
        keepHistory()
        // A full note has noted the tick itself (`film.onPlace`).
        if tick, history.entries.first(where: { $0.id == note.id })?.kind != .video {
            var noted = begun
            noted.noted(note.part, at: note.seconds, of: note.length, now: note.at)
            if noted != begun {
                begun = noted
                keepBegun()
            }
        }
    }

    /// A place noted in passing that never went into the history (the app was stopped hard, the
    /// Mac lost its power): taken when the app opens, or the profile it was noted in is opened
    /// again, if it's newer than what the history has.
    private func takeLeftPlace() {
        guard let note = PlaceNow.read(from: Self.placeNowFile), note.profile == profiles.currentId else { return }
        try? FileManager.default.removeItem(at: Self.placeNowFile)
        placeNow = note
        foldPlaceNow()
    }

    private func keepWatchlist() {
        changedRecords()
        let list = watchlist
        saver.save(Watchlist.key) { list.save() }
    }

    private func keepFavourites() {
        changedRecords()
        let hearts = mediaFavourites
        saver.save(MediaFavourites.key) { hearts.save() }
    }

    private func keepThumbsDown() {
        changedRecords()
        let down = thumbsDown
        saver.save(ThumbsDown.key) { down.save() }
    }

    private func keepRowRemovals() {
        changedRecords()
        let removals = rowRemovals
        saver.save(RowRemovals.key) { removals.save() }
    }

    private func keepBegun() {
        let part = begun
        saver.save(PartWatched.key) { part.save() }
    }

    /// The heart on a film's or a series' page, or in a card's menu. Given, it takes a thumbs
    /// down off: a title is liked or it isn't (2026-11-17).
    func toggleFavourite(_ item: MediaItem) {
        mediaFavourites.toggle(item)
        keepFavourites()
        if !mediaFavourites.contains(item) { keepNameIfWatched(item) }
        if item.type == "series" {
            // The calendar goes by it (2026-12-24: a series just hearted wasn't on it, and one whose
            // heart was taken off stayed, until some other series was read).
            seriesRead += 1
            if mediaFavourites.contains(item) { readNow(item) { [self] in mediaFavourites.contains(item) } }
        }
        if mediaFavourites.contains(item), thumbsDown.contains(item) {
            thumbsDown.remove(item.id)
            keepThumbsDown()
            recountWatched()
        }
    }

    /// The thumbs down beside the heart (the owner, 2026-11-17: "if thumbed down, dont recommend
    /// them ... wont say when theres new episodes"): one click on, one off. Given, it takes the
    /// heart off. Nothing else changes: it stays on the Watchlist and watched (`ThumbsDown`).
    func toggleThumbsDown(_ item: MediaItem) {
        Bench.time("thumbsDown") {
            thumbsDown.toggle(item)
            keepThumbsDown()
            if thumbsDown.contains(item), mediaFavourites.contains(item) {
                mediaFavourites.remove(item.id)
                keepFavourites()
                keepNameIfWatched(item)
            }
            // Whether it's watched and has a new episode go by it (the quiet rule).
            recountWatched()
        }
    }

    /// A card's Remove From Continue Watching, or Remove From New Episodes (the owner, 2026-12-12:
    /// "maybe we just add an option on holding down, to remove from the list, targeting continue
    /// watching, new episodes"): it's out of that row until it's played again, or until another
    /// episode of it comes out, here and on the paired video apps ("Yes, sync it"). Nothing else
    /// changes: not the Watchlist, what's watched, where it got to or a thumbs down.
    func removeFromRow(_ id: String, _ row: RowRemovals.Row) {
        Bench.time("removeFromRow") {
            rowRemovals.remove(id, from: row)
            keepRowRemovals()
        }
    }

    /// Settings → Profile → From Stremio: an import of what Stremio on this Mac remembers.
    let stremio = StremioImporter()

    /// The Watchlist: what the owner means to watch (the button on a film's page).
    private(set) var watchlist = Watchlist.saved()

    func toggleWatchlist(_ item: MediaItem) {
        let was = watchlist.contains(item)
        canUndo(was ? "Take Off Watchlist" : "Add to Watchlist") { $0.toggleBack([item], on: was) }
        changeWatchlist(item)
    }

    /// Edit → Undo of the Watchlist's own changes (2026-12-23): each back on it, or off it, as the
    /// owner's word now, which is the newest on every device.
    private func toggleBack(_ items: [MediaItem], on: Bool) {
        let changing = items.filter { watchlist.contains($0) != on }
        guard !changing.isEmpty else { return }
        canUndo("Watchlist") { $0.toggleBack(changing, on: !on) }
        guard changing.count > 1 else { return changing.forEach(changeWatchlist) }
        // A pasted list's: all at once, and the series not read yet a few at a time.
        var list = watchlist
        if on { list.put(changing) } else { changing.forEach { list.toggle($0) } }
        watchlist = list
        keepWatchlist()
        if !on { keepNamesIfWatched(changing) }
        followWatchlist()
        let read = changing.compactMap { item -> (series: MediaItem, episodes: [MediaDetails.Video])? in
            seriesEpisodes[item.id].map { (item, $0) }
        }
        Task {
            await learnAway(read)
            if on { await readSeries(changing, episodes: true) }
            await giveWatching(all: false)
        }
    }

    private func changeWatchlist(_ item: MediaItem) {
        watchlist.toggle(item)
        keepWatchlist()
        if !watchlist.contains(item) { keepNameIfWatched(item) }
        // Its new episodes go by whether it's on the Watchlist (2026-11-10): worked out again
        // from its episodes, when they've been read; taken off, they go at once even when they
        // haven't (2026-12-20: else Continue Watching, which leaves out a series with new
        // episodes, would leave it out of both rows).
        if let episodes = seriesEpisodes[item.id] {
            learn(item, episodes: episodes)
        } else if item.type == "series", watchlist.contains(item) {
            // Put (back) on with its episodes not read since the app opened: read now, as Mark as
            // Watched does, so a series being watched through has its "+N" at once rather than at
            // its next reading, up to six hours on.
            readNow(item) { [self] in watchlist.contains(item) }
        }
        followWatchlist()
    }

    /// A series' episodes read now, unless they have been since the app opened: taken in only if
    /// they're `wanted` still when they come, in the same profile.
    private func readNow(_ item: MediaItem, wanted: @escaping () -> Bool) {
        guard seriesEpisodes[item.id] == nil else { return }
        let profile = profiles.currentId
        Task {
            guard let found = await episodesToRead(item), profiles.currentId == profile, wanted() else { return }
            learn(item, episodes: found)
        }
    }

    /// A series' episodes, for reading it (its latest out, its new ones, the calendar's, the one to play
    /// next): the plugins', whose numbering everything goes by; TMDB's only for one that no plugin has
    /// episodes of, as on its page. Until 2026-12-28 such a series had its episodes on its page alone: no
    /// "+N", no day on the calendar, no next episode, and its card's Mark as Watched couldn't find any.
    ///
    /// Nil when they can't be known just now. A plugin that has them and didn't answer isn't one that has
    /// none: TMDB numbers some series otherwise, so its episodes are never taken in place of the plugin's.
    func episodesToRead(_ series: MediaItem, apart: Bool = false) async -> [MediaDetails.Video]? {
        try? await findEpisodes(of: series, apart: apart)
    }

    /// A series' page left open: its episodes read now and taken in, which the page follows (2026-12-28).
    func readAgain(_ series: MediaItem) async {
        let profile = profiles.currentId
        guard let found = await episodesToRead(series), profiles.currentId == profile else { return }
        learn(series, episodes: found)
    }

    /// The same, saying why when there are none to give: `hasNone` when nobody has the series, else
    /// the trouble there was. Empty when a plugin has it with no episode listed yet.
    private func findEpisodes(of series: MediaItem, apart: Bool = false) async throws -> [MediaDetails.Video] {
        var none: RPCError?
        do {
            let theirs = try await ask("addon.details", detailsOf(series, apart: apart), as: MediaDetails.self)
            if !theirs.videos.isEmpty { return theirs.videos }
            if theirs.episodesUnasked == true {
                throw RPCError(code: 0, message: "\(series.name)'s episodes couldn't be asked for just now.")
            }
        } catch let error as RPCError where error.hasNone {
            none = error
        }
        if tmdbHasKey, !apart, series.type == "series" {
            let found = try await ask(
                "tmdb.episodes", ["type": series.type, "id": series.id], as: TMDBEpisodes.self
            ).videos
            if !found.isEmpty { return found }
        }
        if let none { throw none }
        return []
    }

    /// What a title's details are asked by. `adult`: which side of the fence answers, a title from the
    /// Finder for adults being asked of those plugins only, and any other never of them. `gone`: one that
    /// hasn't answered for a week isn't waited on for whether anybody has it.
    func detailsOf(_ title: MediaItem, apart: Bool) -> [String: Any] {
        ["type": title.type, "id": title.id, "adult": apart, "gone": pluginAnswers.quiet]
    }

    /// As a profile's records are read (2026-12-20): what's on the Watchlist with no time it was
    /// put on is first seen now (a series not begun counts its new episodes from then:
    /// `Watchlist.since`), and only a series on it has new episodes (`SeriesProgress.onlyFollowing`;
    /// the owner: "new epiodes if followed in general, watched or unwatched").
    private func followWatchlist() {
        let saw = watchlist.seeFirst()
        // Titles that landed at the bottom before arrivals went in by their time (2026-12-23).
        let moved = watchlist.putInOrder()
        if saw || moved { keepWatchlist() }
        var progress = seriesProgress
        if progress.onlyFollowing(watchlist) {
            seriesProgress = progress
            keepProgress()
        }
    }

    // MARK: what's been watched to its end (the owner, 2026-10-15)

    /// Movies and episodes played to nine tenths (`Finished`), and where each series
    /// stands (`SeriesProgress`): what the Watchlist's To Watch and Watched, the green
    /// checks and an episode's check go by.
    private(set) var finished = AppModel.keptFinished()
    /// Where each series stands. Kept by hand (2026-11-14) so that reading a series again,
    /// which almost always changes only when it was read, can be kept without drawing every
    /// page again (`noteProgressQuietly`).
    var seriesProgress: SeriesProgress {
        get {
            access(keyPath: \.seriesProgress)
            return progressStore
        }
        set { withMutation(keyPath: \.seriesProgress) { progressStore = newValue } }
    }
    @ObservationIgnored private var progressStore = SeriesProgress.saved()
    /// Titles marked watched by the owner's word that nothing else here knows (a list pasted
    /// into Settings, 2026-11-14): so the Watchlist's Watched shows them, a series among them
    /// keeps up with its new episodes, and its name and poster are known though it was never
    /// played, listed or hearted. A profile's own, and it travels with an export's records.
    private(set) var markedTitles = MarkedTitles.saved()
    /// Series' episodes read while the app is open, by the series' id: the calendar's.
    private(set) var seriesEpisodes: [String: [MediaDetails.Video]] = [:]
    var readingSeries: Bool { readingSeriesFor != nil && readingSeriesFor == profiles.currentId }
    /// The profile whose series are being read (`readSeries`).
    private var readingSeriesFor: String?
    /// Counts the series' episodes read, so the calendar knows to lay out its days again.
    private(set) var seriesRead = 0

    /// What's been finished, or (the first time) what the history says was.
    private static func keptFinished() -> Finished {
        // One there and not to be read is put aside first (`KeptRecords`), never saved over.
        if let kept = Finished.saved() { return kept }
        // Made again from the history: what was marked Not Watched is a record of its own, and stays
        // (saved with it, it would have been written over with none).
        let defaults = UserDefaults.standard
        let seeded = Finished(
            Finished.seeded(from: WatchHistory.saved()).days,
            unmarked: Set(defaults.stringArray(forKey: Finished.unmarkedKey) ?? []),
            unmarkedAt: KeptRecords.table(Date.self, key: Finished.unmarkedAtKey, in: defaults) ?? [:])
        seeded.save()
        return seeded
    }

    /// Watched (the owner, 2026-10-15): a movie played to nine tenths of it ("this 10%
    /// accounts for credits"); a series whose latest episode out has been. An id the
    /// app knows as a series' is a series.
    func isWatched(_ id: String) -> Bool { watchedIds.contains(id) }

    /// The Watched switch in the Finders' bar (`WatchedShown`, 2026-11-13): on as standard, so
    /// the lists show everything; off, they leave out what's been watched. A profile's own, as
    /// everything kept for one is (`ProfileSettings` puts it away with the rest), and remembered
    /// until it's clicked again.
    var showsWatched = WatchedShown.saved() {
        didSet { WatchedShown.save(showsWatched) }
    }

    /// The quality and plugin last chosen by hand on this Mac (`UsualWay`, a profile's).
    private(set) var usualWay = UsualWay.saved()
    /// The titles whose ways to play are being asked for, by the token the engine tells of them with.
    @ObservationIgnored
    private var waysAsked: [String: (coming: WaysComing, tell: @MainActor (WaysComing.Told) -> Void)] = [:]

    /// How far each film and episode begun got, on this Mac (`PartWatched`, a profile's).
    private(set) var begun = PartWatched.saved()

    /// How far a movie, or an episode of `series`, got while it's begun and not watched (0 to
    /// 1), for the orange tick with its percentage (2026-11-09, as the tablet has it since
    /// 2026-11-07): on a series' list of episodes and a movie's page only, never on a card
    /// (the owner there: "only shows up in series, when looking at the list of episodes ...
    /// and looking at a movies title page. not in home, Watchlist, or movie/series finder").
    /// The Continue Watching place, which paired devices share (a movie's own, or its series' episode
    /// last played), else what this Mac noted (`begun`): what it opens by, too (`WatchHistory.left`).
    func howFar(_ id: String, series: String? = nil) -> Double? {
        history.howFar(series ?? id, episode: series == nil ? nil : id, begun: begun, finished: finished)
    }

    /// The owner had caught up with this series, and a new episode has come out since.
    func hasNewEpisode(_ id: String) -> Bool { newEpisodeIds.contains(id) }

    /// What's watched by the owner's rule, and the series with a new episode since they
    /// caught up: worked out once when the records change, not by every card at every
    /// redraw. With an import's thousands of records, every card on every page (those
    /// kept out of sight too) worked it out again each time one series' episodes came in,
    /// and the app slowed down (the owner, 2026-10-17).
    private(set) var watchedIds: Set<String> = []
    private(set) var newEpisodeIds: Set<String> = []

    private func recountWatched() {
        var watched = Set(finished.days.keys)
        let quiet = thumbsDown.ids
        for (id, known) in seriesProgress.series where known.latest != nil {
            // A series with a thumbs down that the owner had caught up with stays watched when a
            // new episode comes out (2026-11-17): it never says it has one.
            if seriesProgress.isWatched(id, finished: finished, quietly: quiet.contains(id)) {
                watched.insert(id)
            } else {
                watched.remove(id)
            }
        }
        let fresh = Set(seriesProgress.withNewEpisodes(finished: finished, quiet: quiet))
        // Only a real change is a change: each is every card's to draw again.
        if watched != watchedIds { watchedIds = watched }
        if fresh != newEpisodeIds { newEpisodeIds = fresh }
    }

    // MARK: a developer's check: records the size of the owner's (2026-11-14)

    /// Made-up records put in the profile in use, for a timing run (`Bench`'s `seed=` step):
    /// as many series and films as asked for, on the Watchlist, with most of their episodes
    /// watched and the newest in the history. **Only ever with a scratch copy's own profile**
    /// — it writes over what that profile has watched — and nothing of it runs without
    /// `MUSICORG_BENCH`. The ids are the ones a made-up plugin on this computer answers for.
    /// `fresh`: how many of the series not caught up have their last episode as a new one, out
    /// three days ago (Home's New Episodes; none unless asked, 2026-12-12).
    func seedRecords(series: Int, episodesEach: Int, movies: Int, fresh: Int = 0) {
        guard Bench.isOn else { return }
        func made(_ id: String, _ type: String, _ name: String) -> MediaItem {
            MediaItem(
                id: id, type: type, name: name, poster: nil, posterShape: "poster", year: "2020",
                rating: 7, genres: ["Drama", "Comedy", "Action"][(abs(id.hashValue) % 3)...].prefix(1).map { $0 })
        }
        let now = Date()
        var listed: [MediaItem] = []
        var days: [String: Date] = [:]
        var progress: [String: SeriesProgress.Known] = [:]
        var entries: [WatchHistory.Entry] = []
        for number in 0..<series {
            let id = String(format: "tt90%04d", number)
            let item = made(id, "series", "Made-up Series \(number + 1)")
            listed.append(item)
            // Every episode but the last two watched, so some are caught up and some aren't.
            let watchedTo = max(1, episodesEach - (number % 3))
            for one in 1...episodesEach where one <= watchedTo {
                days["\(id):\(one / 11 + 1):\(one % 10 + 1)"] = now.addingTimeInterval(-Double(one) * 3600)
            }
            let last = "\(id):\(episodesEach / 11 + 1):\(episodesEach % 10 + 1)"
            let isFresh = watchedTo < episodesEach && progress.values.filter { $0.fresh != nil }.count < fresh
            progress[id] = SeriesProgress.Known(
                latest: last, caughtUp: watchedTo >= episodesEach ? last : nil,
                read: now.addingTimeInterval(-7 * 3600), seen: "", fresh: isFresh ? [last] : nil,
                freshAt: isFresh ? now.addingTimeInterval(-3 * 86_400 - Double(number) * 60) : nil)
            if number < 100 {
                var entry = WatchHistory.Entry.watching(item)
                entry.seconds = 600
                entry.length = 1_500
                entry.at = now.addingTimeInterval(-Double(number) * 600)
                entry.episodeId = "\(id):1:\(number % 10 + 1)"
                entries.append(entry)
            }
        }
        for number in 0..<movies {
            let id = String(format: "tt80%04d", number)
            let item = made(id, "movie", "Made-up Film \(number + 1)")
            listed.append(item)
            if number % 3 != 0 { days[id] = now.addingTimeInterval(-Double(number) * 7200) }
            if number < 100 {
                var entry = WatchHistory.Entry.watching(item)
                entry.seconds = number % 3 == 0 ? 500 : 5_000
                entry.length = 5_400
                entry.at = now.addingTimeInterval(-Double(number) * 900)
                entries.append(entry)
            }
        }
        watchlist = Watchlist(listed)
        finished = Finished(days)
        seriesProgress = SeriesProgress(progress)
        history = WatchHistory(entries.sorted { $0.at > $1.at })
        mediaFavourites = MediaFavourites(Array(listed.prefix(60)))
        thumbsDown = ThumbsDown()  // none: a title hearted here can't have one too
        rowRemovals = RowRemovals()
        watchlist.save()
        finished.save()
        seriesProgress.save()
        history.save()
        mediaFavourites.save()
        thumbsDown.save()
        rowRemovals.save()
        changedRecords()
        recountWatched()
        Bench.say(
            "BENCH seed: watchlist \(watchlist.items.count), watched \(finished.days.count), "
                + "history \(history.entries.count), series \(seriesProgress.series.count), "
                + "favourites \(mediaFavourites.items.count)")
    }

    /// A film or episodes marked watched, or not, by the owner (an episode's menu, a card's).
    /// `title`: the film, or the episodes' series, which may be caught up by it. Watched, it's under
    /// Watched at once, by the name it has here (`MarkedTitles.follow`).
    func markWatched(_ ids: [String], _ watched: Bool, of title: MediaItem? = nil) {
        if let made = mark(ids, watched, of: title) {
            canUndo(watched ? "Mark as Watched" : "Mark as Not Watched") { $0.takeBack([made]) }
        }
        if let title { relearnKept([title], always: true) }
    }

    /// What one mark changed, for Edit → Undo: the films or episodes it changed and no others, and
    /// where their series had been caught up to.
    private struct MarkMade {
        let ids: [String]
        let watched: Bool
        let series: MediaItem?
        let caughtUp: String?
        /// The title in Continue Watching that was being watched again, though watched before: a
        /// mark put back now would be newer than its place there, and it would leave.
        var carriedOn: String?
        /// Those marked not watched that had been left part way since they were watched: the same.
        var leftSince: [String] = []
        /// The film or the series, or a pasted list's titles, whose names go by the mark (`nameMarked`).
        var named: [MediaItem] = []
    }

    /// Titles marked watched, or not, from a card or a page, or their mark undone: each one's name
    /// kept or let go with the mark (`MarkedTitles.follow`). Never one from the Finder kept apart,
    /// where nothing is marked.
    private func nameMarked(_ titles: [MediaItem], _ watched: Bool) {
        var marked = markedTitles
        let known = watched ? Set(titles.map(\.id).filter { knownItem($0) != nil }) : []
        guard marked.follow(titles, watched: watched, known: known, finished: finished) else { return }
        keepMarkedTitles(marked)
    }

    /// Taken off the Watchlist, its heart taken off or let go of by the history: a title that's
    /// watched and that nothing else here knows now keeps its name, or it would leave the
    /// Watchlist's Watched until the plugins had been asked who it was (2026-12-24).
    private func keepNameIfWatched(_ title: MediaItem) { keepNamesIfWatched([title]) }

    /// The same for several taken off together: a pasted list's, undone.
    private func keepNamesIfWatched(_ titles: [MediaItem]) {
        var marked = markedTitles
        marked.keep(titles, known: Set(titles.map(\.id).filter { knownItem($0) != nil }), finished: finished)
        if marked != markedTitles { keepMarkedTitles(marked) }
    }

    private func keepMarkedTitles(_ marked: MarkedTitles) {
        markedTitles = marked
        changedRecords()
        saver.save(MarkedTitles.key) { marked.save() }
    }

    /// The mark itself. Returns what it changed, nil when everything was so already.
    private func mark(_ ids: [String], _ watched: Bool, of title: MediaItem?) -> MarkMade? {
        let series = title?.type == "movie" ? nil : title
        let changed = finished.changed(by: ids, watched: watched)
        let caughtUp = series.flatMap { seriesProgress.series[$0.id]?.caughtUp }
        let again = watched ? nil : watchedAgain(series?.id ?? ids.first)
        let leftSince = watched ? [] : begun.leftSince(finished, of: changed)
        Bench.time("markWatched") {
            // Changed on copies and put back whole (`@Observable`'s properties aren't changed in place).
            var (done, progress) = (finished, seriesProgress)
            progress.marked(ids, watched: watched, of: series?.id, in: &done)
            (finished, seriesProgress) = (done, progress)
            keepFinished()
            keepProgress()
            recountWatched()
            if let title { nameMarked([title], watched) }
        }
        return changed.isEmpty
            ? nil
            : MarkMade(
                ids: changed, watched: watched, series: series, caughtUp: caughtUp, carriedOn: again,
                leftSince: leftSince, named: title.map { [$0] } ?? [])
    }

    /// This title, when it's watched and being watched again: part way, or a series gone back to.
    private func watchedAgain(_ id: String?) -> String? {
        guard let id, let entry = history.entries.first(where: { $0.id == id }) else { return nil }
        let own = entry.kind == .series ? entry.episodeId : entry.id
        let again =
            (own.map(finished.contains) ?? false) && entry.isPartWay(finished: finished)
            || seriesProgress.isRewatching(entry, finished: finished)
        return again ? id : nil
    }

    /// Edit → Undo of marks (2026-12-23: marking a series not watched took every episode's day off,
    /// went to every device, and nothing could bring it back). They're marked the other way **now**,
    /// not at the times they had: the newer word wins on every device (`Finished.take`), and a mark
    /// put back at its old time would lose to the take-off that has gone to them already. So a
    /// series put back is first in the Watchlist's Watched. Itself undone by Redo.
    private func takeBack(_ marks: [MarkMade]) {
        var again: [MarkMade] = []
        // In one go, however many: a pasted list of fifty, each kept and drawn on its own, would
        // hold the window still.
        Bench.time("markWatched") {
            var (done, progress, seen, left) = (finished, seriesProgress, history, begun)
            for one in marks {
                let changed = done.changed(by: one.ids, watched: !one.watched)
                if !changed.isEmpty {
                    again.append(
                        MarkMade(
                            ids: changed, watched: !one.watched, series: one.series,
                            caughtUp: one.series.flatMap { progress.series[$0.id]?.caughtUp },
                            carriedOn: one.carriedOn, leftSince: one.leftSince, named: one.named))
                }
                progress.marked(one.ids, watched: !one.watched, of: one.series?.id, in: &done)
                if let series = one.series { progress.putBack(caughtUp: one.caughtUp, of: series.id) }
                // Watched before, and being watched again: still in Continue Watching.
                if !one.watched, let id = one.carriedOn { seen.stillBeingWatched(id) }
                if !one.watched { left.stillLeft(one.leftSince) }
            }
            (finished, seriesProgress) = (done, progress)
            if left != begun {
                begun = left
                keepBegun()
            }
            if seen != history {
                history = seen
                keepHistory()
            }
            keepFinished()
            keepProgress()
            recountWatched()
            // The names go with the marks, in one go too: watched again, or not any more.
            nameMarked(marks.filter { !$0.watched }.flatMap(\.named), true)
            nameMarked(marks.filter(\.watched).flatMap(\.named), false)
        }
        if !again.isEmpty { canUndo("Mark as Watched") { $0.takeBack(again) } }
        // Their latest episodes and their new ones, worked out again with the marks as they are now.
        let read = marks.compactMap { one -> (series: MediaItem, episodes: [MediaDetails.Video])? in
            guard let series = one.series, let episodes = seriesEpisodes[series.id] else { return nil }
            return (series, episodes)
        }
        Task {
            await learnAway(read)
            await giveWatching(all: false)
        }
    }

    /// Something the owner did that Edit → Undo (⌘Z) can take back, kept with the window's own
    /// undoing, so it takes its turn with what's typed. The last thirty, until another profile is
    /// chosen (`forgetUndos`) or the app quits.
    private func canUndo(_ name: String, _ back: @escaping @MainActor (AppModel) -> Void) {
        guard let undo = (window ?? mainWindow)?.undoManager else { return }
        if undo.levelsOfUndo == 0 { undo.levelsOfUndo = 30 }
        undo.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { back(model) } }
        // While undoing, the menu's Redo keeps the name of what it was.
        if !undo.isUndoing, !undo.isRedoing { undo.setActionName(name) }
    }

    /// What the last profile did isn't undone in the next one's records.
    private func forgetUndos() {
        (window ?? mainWindow)?.undoManager?.removeAllActions(withTarget: self)
    }

    /// The series whose episodes are being found for Mark as Watched on its card.
    private(set) var markingSeries: Set<String> = []

    /// Mark as Watched in a series' card's right-click menu (the owner, 2026-11-11, for every
    /// app: "Add a new option as mark as watched, this would include every episode in it"):
    /// every episode of it that's out (`SeriesProgress.everyOut`), read from its add-on when it
    /// hasn't been. Not watched: every one of them is marked not watched, as the owner's word.
    /// A paired video app is given it with the rest of the profile's watching.
    func markSeriesWatched(_ series: MediaItem, _ watched: Bool) {
        guard series.type == "series", !markingSeries.contains(series.id) else { return }
        markingSeries.insert(series.id)
        let profile = profiles.currentId
        Task {
            defer { markingSeries.remove(series.id) }
            var (episodes, nobodyHas) = (seriesEpisodes[series.id], false)
            if episodes == nil {
                do {
                    episodes = try await findEpisodes(of: series)
                } catch {
                    nobodyHas = (error as? RPCError)?.hasNone == true
                }
            }
            guard profiles.currentId == profile else { return }  // the mark was the other profile's
            guard let episodes else {
                notice =
                    nobodyHas
                    ? "None of your plugins has \(series.name)'s episodes, so nothing was marked."
                    : "\(series.name)'s episodes couldn't be found just now, so nothing was marked. Try again in a moment."
                return
            }
            let out = SeriesProgress.everyOut(in: episodes)
            if !out.isEmpty { markWatched(out, watched, of: series) }
            // Its latest episode and its new ones, worked out again with these marks. (None listed at all:
            // announced, and nothing of it is out.)
            if !episodes.isEmpty { learn(series, episodes: episodes) }
            // Said as what it is (2026-12-23: it was under "That didn't work").
            let said = SeriesProgress.markSaid(series.name, episodes: out.count, watched: watched)
            info = Info(title: said.title, text: said.text)
        }
    }

    /// What an import from Stremio found, put in this profile (`StremioLibrary.plan`): added
    /// to the Watchlist, to what's been watched and to the history; nothing is taken away,
    /// and what was watched here more lately is kept. Each series' episodes (read for the
    /// import) give its latest. Returns how many went on the Watchlist.
    func takeStremio(_ plan: StremioLibrary.Plan, details: [String: MediaDetails]) -> Int {
        let added = watchlist.add(plan.watchlist)
        watchlist.seeFirst()  // an import's titles say no time: followed from now (2026-12-20)
        keepWatchlist()
        finished.take(imported: plan.finished)
        keepFinished()
        history.merge(plan.history)
        keepHistory()
        for (id, found) in details where found.type == "series" && !found.videos.isEmpty {
            seriesEpisodes[id] = found.videos
            seriesProgress.learned(
                id, episodes: found.videos, finished: finished, listed: watchlist.contains(id: id),
                since: watchlist.since(id))
        }
        keepProgress()
        seriesRead += 1
        recountWatched()
        return added
    }

    /// A series' episodes have been read (its page, the next episode looked for, the
    /// Watchlist, the calendar): its latest episode out is noted.
    func learn(_ series: MediaItem, episodes: [MediaDetails.Video]) {
        learn([(series, episodes)])
    }

    /// Several series' episodes read: noted together, saved once, and the pages told once.
    /// `reading` false: they're the ones in memory (`SeriesProgress.learned`).
    private func learn(_ read: [(series: MediaItem, episodes: [MediaDetails.Video])], reading: Bool = true) {
        let read = read.filter { $0.series.type == "series" && !$0.episodes.isEmpty }
        guard !read.isEmpty else { return }
        Bench.time("learn") {
            var episodes = seriesEpisodes
            var progress = seriesProgress
            for (series, videos) in read {
                episodes[series.id] = videos
                // On the Watchlist: every unwatched episode after the last one watched is new
                // (the owner, 2026-11-10, for every app).
                progress.learned(
                    series.id, episodes: videos, finished: finished, listed: watchlist.contains(series),
                    since: watchlist.since(series.id), reading: reading)
            }
            (seriesEpisodes, seriesProgress) = (episodes, progress)
            keepProgress()
            seriesRead += 1
            recountWatched()
        }
    }

    /// How many series read are taken in together (`readSeries`): every page showing cards is
    /// drawn again when they are, so they go in few, large helpings rather than many small ones.
    static let learnTogether = 40

    /// Several series read together, worked out off the main thread and put back in one go
    /// (2026-11-14, as the iPad does it since 2026-11-13): what each series' episodes say is
    /// seconds of work for the owner's hundred and fifty, and a page is being scrolled while
    /// they're read. **A series that says what it said before changes nothing on the screen**
    /// (`SeriesProgress.sameToShow`): only its reading time differs, and the pages aren't drawn
    /// again for it. `reading` false: the episodes in memory, worked through again (`relearnKept`).
    private func learnAway(
        _ read: [(series: MediaItem, episodes: [MediaDetails.Video])], reading: Bool = true
    ) async {
        let wanted = read.filter { $0.series.type == "series" && !$0.episodes.isEmpty }
        guard !wanted.isEmpty else { return }
        let profile = profiles.currentId
        let (progress, done, listed) = (seriesProgress, finished, watchlist)
        let asked = wanted.map {
            (id: $0.series.id, episodes: $0.episodes, listed: listed.contains($0.series))
        }
        // Since when each listed series is followed, for one not begun (2026-12-20).
        var since: [String: Date] = [:]
        for one in wanted { since[one.series.id] = listed.since(one.series.id) }
        let following = since
        let worked = await Task.detached(priority: .userInitiated) {
            progress.learning(asked, finished: done, since: following, reading: reading)
        }.value
        guard profiles.currentId == profile else { return }  // another profile's records are here now
        Bench.time("learn") {
            // Only the series read are put with what's here now (2026-12-21, found by a review):
            // whatever else changed meanwhile is kept, and one read whose footing changed (put on
            // or taken off the Watchlist, an episode marked) is worked out again as it is now.
            // Until then the whole of it was put back as it was, and a series taken off the
            // Watchlist meanwhile had its new episodes back (so Continue Watching, which leaves
            // out a series with new episodes, left it out of both rows).
            var learned = seriesProgress
            learned.take(
                worked, read: asked, from: progress, finished: done, since: following, finished: finished,
                watchlist: watchlist, reading: reading)
            _ = learned.onlyFollowing(watchlist)
            let same = learned.sameToShow(as: seriesProgress)
            if reading {
                // Put back here in one go.
                var episodes = seriesEpisodes
                for one in wanted { episodes[one.series.id] = one.episodes }
                seriesEpisodes = episodes
                clearWorked()
                seriesRead += 1
            } else if same {
                return  // nothing was read, and nothing's new: nothing changes at all
            }
            if same {
                noteProgressQuietly(learned)
            } else {
                seriesProgress = learned
                keepProgress()
                recountWatched()
            }
        }
    }

    /// When each series' episodes in memory were last worked through again (`relearnKept`).
    @ObservationIgnored private var relearned: [String: Date] = [:]

    /// **Which episodes are new, worked out again from the episodes in memory** (2026-12-24, as the paired
    /// video apps have it), without asking for them or counting as a reading. A "+N" was worked out only
    /// as a series was read, so one on the Watchlist just begun, here or on another device, and one with
    /// an episode out since had none for up to six hours, or a week for one that has ended. All together
    /// and off the main thread (`learnAway`), and one that says what it said before changes nothing. Each
    /// at most every quarter of an hour, unless `always` (an episode marked).
    private func relearnKept(_ items: [MediaItem], always: Bool = false, now: Date = Date()) {
        let kept = items.compactMap { item -> (series: MediaItem, episodes: [MediaDetails.Video])? in
            guard item.type == "series", let episodes = seriesEpisodes[item.id],
                always || relearned[item.id].map({ now.timeIntervalSince($0) > 15 * 60 }) ?? true
            else { return nil }
            return (item, episodes)
        }
        guard !kept.isEmpty else { return }
        for one in kept { relearned[one.series.id] = now }
        Task { await learnAway(kept, reading: false) }
    }

    // MARK: a pasted list (2026-11-14, as the iPad has it since 2026-11-13)

    /// Titles the owner pasted into Settings and ticked, marked watched: a film by their word, a
    /// series every episode of it that's out (`SeriesProgress.everyOut`), its episodes read from
    /// its plugin when they haven't been — a few at a time, so the app stays its own while fifty
    /// are done, with `told` saying how many are through. It only adds. A paired device is given
    /// it with the rest of the profile's watching, like any other mark. Returns the series nothing
    /// was marked of: those whose episodes couldn't be read, and those with none out yet. With
    /// another profile chosen part way, it stops there: the list was the first one's (2026-12-23).
    func markWatched(pasted items: [MediaItem], told: @escaping (Int) -> Void) async -> PastedList.NotMarked {
        var missed = PastedList.NotMarked()
        var done = 0
        // The whole list is one thing to undo, not a mark at a time.
        var made: [MarkMade] = []
        let films = items.filter { $0.type != "series" }
        if !films.isEmpty {
            if var changed = mark(films.map(\.id), true, of: nil) {
                changed.named = films
                made.append(changed)
            }
            done = films.count
        }
        told(done)
        let profile = profiles.currentId
        // Three series' episodes asked for at once, as the Watchlist's reading does.
        var waiting = items.filter { $0.type == "series" }[...]
        await withTaskGroup(of: (MediaItem, [MediaDetails.Video]?).self) { group in
            func next() {
                guard let one = waiting.popFirst() else { return }
                group.addTask { @MainActor in
                    if let read = self.seriesEpisodes[one.id] { return (one, read) }
                    // One nobody has is one with no episode listed: not to be found again in a while.
                    do {
                        return (one, try await self.findEpisodes(of: one))
                    } catch {
                        return (one, (error as? RPCError)?.hasNone == true ? [] : nil)
                    }
                }
            }
            for _ in 0..<3 { next() }
            // Marked in helpings, not one series at a time (2026-11-14, as the Android app
            // does it): each series on its own was a mark, a note of its episodes and every
            // page drawn again, fifty times over for fifty pasted titles.
            var read: [(series: MediaItem, episodes: [MediaDetails.Video])] = []
            for await (one, episodes) in group {
                guard profiles.currentId == profile else { return }
                if let episodes {
                    // Announced, with none listed yet, is none out as well: its plugin did answer.
                    if SeriesProgress.everyOut(in: episodes).isEmpty { missed.notOut.insert(one.id) }
                    if !episodes.isEmpty { read.append((one, episodes)) }
                    if read.count >= Self.learnTogether {
                        made += markWatched(read)
                        read = []
                    }
                } else {
                    missed.unread.insert(one.id)
                }
                done += 1
                told(done)
                next()
            }
            guard profiles.currentId == profile else { return }
            made += markWatched(read)
        }
        guard profiles.currentId == profile else { return missed }
        if !made.isEmpty {
            // Undone, its names go with its marks, those of any series that couldn't be read too.
            let unread = items.filter { item in item.type == "series" && !made.contains { $0.series?.id == item.id } }
            made.append(MarkMade(ids: [], watched: true, series: nil, caughtUp: nil, named: unread))
            canUndo("Mark Pasted List as Watched") { [made] in $0.takeBack(made) }
        }
        // Only what's watched keeps its name: one nothing was marked of would never be recommended, and
        // would stay on the calendar, with no mark to take off (2026-12-28).
        let watched = finished.titles(among: Set(items.map(\.id)))
        noteMarked(items.filter { watched.contains($0.id) })
        // Given to the paired devices now, rather than at the ten-second round.
        await giveWatching(all: false)
        return missed
    }

    /// Several series marked watched at once, their episodes read (a pasted list): every
    /// episode of each that's out is marked, each series' latest and its new ones are worked
    /// out, and all of it is put back in one go — so the records are written once and the
    /// pages are drawn again once, not once a series (2026-11-14).
    ///
    /// **Why a helping comes out the same as one at a time:** each series is marked before it's
    /// worked out, so `learned` is handed what's finished as it stands with that series' own
    /// marks in it; and `learned` asks what's finished only about the episodes of the series
    /// it's working out, so the other marks in the helping can't reach it. Keep both and a
    /// helping of any size is safe; swap the two lines and a series would be worked out as
    /// though nothing of it had been watched.
    /// Returns what it changed, for the list's own undo.
    private func markWatched(_ read: [(series: MediaItem, episodes: [MediaDetails.Video])]) -> [MarkMade] {
        guard !read.isEmpty else { return [] }
        let made = read.compactMap { one in
            let changed = finished.changed(by: SeriesProgress.everyOut(in: one.episodes), watched: true)
            return changed.isEmpty
                ? nil
                : MarkMade(
                    ids: changed, watched: true, series: one.series,
                    caughtUp: seriesProgress.series[one.series.id]?.caughtUp, named: [one.series])
        }
        Bench.time("markWatched") {
            var (done, progress) = (finished, seriesProgress)
            var episodes = seriesEpisodes
            for (series, videos) in read {
                progress.marked(
                    SeriesProgress.everyOut(in: videos), watched: true, of: series.id, in: &done)
                episodes[series.id] = videos
                // On the Watchlist: every unwatched episode after the last one watched is new.
                progress.learned(
                    series.id, episodes: videos, finished: done, listed: watchlist.contains(series),
                    since: watchlist.since(series.id))
            }
            (finished, seriesProgress, seriesEpisodes) = (done, progress, episodes)
            keepFinished()
            keepProgress()
            seriesRead += 1
            recountWatched()
        }
        return made
    }

    /// Titles the owner pasted into Settings and ticked, put on the Watchlist: those not on it go
    /// on first, in the order they were pasted; one on it already stays where it is, and nothing
    /// is taken off. Returns how many went on.
    @discardableResult
    func addToWatchlist(pasted items: [MediaItem]) -> Int {
        let fresh = items.filter { !watchlist.contains($0) }
        let added = watchlist.put(items)
        keepWatchlist()
        if !fresh.isEmpty { canUndo("Add Pasted List to Watchlist") { $0.toggleBack(fresh, on: false) } }
        // Whether each is in New Episodes goes by its being on the list, so this follows the
        // titles going on and not the other way about: `learned` asks the list whether each
        // series is listed. Worked out from the episodes already read, in one pass and not one
        // series at a time (2026-11-14): each on its own was a save of the records and every
        // page drawn again, fifty times over for fifty pasted titles. The rest are read as the
        // Watchlist shows them.
        learn(items.compactMap { item in
            guard item.type == "series", let episodes = seriesEpisodes[item.id] else { return nil }
            return (series: item, episodes: episodes)
        })
        Task { await giveWatching(all: false) }
        return added
    }

    /// Titles named by themselves (`nameUnknownWatched`): kept only in the room left, never in place
    /// of the owner's pasted ones. Which were kept.
    private func noteMarkedSpare(_ items: [MediaItem]) -> Set<String> {
        var marked = markedTitles
        let kept = marked.noteSpare(items)
        guard !kept.isEmpty else { return [] }
        keepMarkedTitles(marked)
        return kept
    }

    /// Titles the app would otherwise know nothing of (never played, listed or hearted), kept so
    /// the Watchlist's Watched and New Episodes can show them by name.
    private func noteMarked(_ items: [MediaItem]) {
        var marked = markedTitles
        marked.note(items)
        keepMarkedTitles(marked)
    }

    /// Open an episode on its series' page, with its ways to play showing (the calendar).
    /// The series' page on top already (the film player's ✕) is shown at that episode.
    func openEpisode(_ episodeId: String, of series: MediaItem, says: Bool = true) {
        episodeToChoose = EpisodeAsk(series: series.id, episode: episodeId, says: says)
        open(series)
    }

    /// A title from the Watchlist: a series with episodes out that haven't been watched, at the
    /// first of them (2026-12-23, as the iPad has it); any other, its page.
    func openFromWatchlist(_ item: MediaItem) {
        if item.type == "series", newEpisodeCount(item.id) > 0,
            let first = seriesProgress.newEpisodes(item.id, finished: finished).first
        {
            openEpisode(first, of: item)
        } else {
            open(item)
        }
    }

    // MARK: the calendar's videos

    /// The newest videos of the channels followed, for the calendar (the owner, 2026-10-12:
    /// "your favourite channel uploads without warning, it loads that there was a[n]
    /// episode uploaded 1 day ago") and Home's New Videos: every channel followed, read in turn
    /// (`ChannelNews`, 2026-12-23; until then the first eight by name, and Home the first six).
    private(set) var channelNews = ChannelNews()
    private(set) var readingUploads = false

    /// Every channel's newest eight, the newest first: the calendar's.
    var calendarUploads: [VideoHit] { channelNews.videos(of: followedChannels.map(\.channelId)) }
    /// Each channel's newest four, the newest first: Home's New Videos.
    var newVideos: [VideoHit] {
        Array(channelNews.videos(of: followedChannels.map(\.channelId), each: 4).prefix(40))
    }

    /// The open profile's, in the app's cache folder.
    private var channelNewsFile: URL {
        ChannelNews.file(for: profiles.currentId, in: Self.placeNowFile.deletingLastPathComponent())
    }

    private func saveChannelNews() {
        let (news, file) = (channelNews, channelNewsFile)
        saver.save("channelNews", toFile: true) { try? news.save(to: file) }
    }

    /// Read the followed channels' newest videos, unless they were read in the last
    /// hour. One question a channel, each through the gate to YouTube at its pace.
    /// One round, at most once an hour unless asked (⌘R): the eight channels read longest ago, one
    /// never read first (`ChannelNews.turn`). What's found is kept with when, on this Mac.
    func readUploads(force: Bool = false) async {
        let followed = followedChannels.map(\.channelId)
        // None followed may be the list that couldn't be had: what's kept stays.
        guard !readingUploads, !followed.isEmpty else { return }
        if channelNews.keepOnly(followed) { saveChannelNews() }
        // Between rounds, only a channel just followed is read.
        let round = force || channelNews.isDue()
        let asking = round ? channelNews.turn(of: followed) : channelNews.unread(of: followed)
        guard !asking.isEmpty else { return }
        readingUploads = true
        defer { readingUploads = false }
        let profile = profiles.currentId
        var found: [(channel: String, videos: [VideoHit]?)] = []
        for channel in asking {
            let page = try? await ask(
                "channel.videos", ["channel_id": channel, "limit": ChannelNews.videosEach], as: ChannelPage.self)
            guard profiles.currentId == profile else { return }
            found.append((channel, page?.videos))
        }
        let took = channelNews.took(found, at: Date(), round: round)
        uploadsUnasked = !took
        if took { saveChannelNews() }
    }

    /// None of the channels could be asked the last time (2026-12-28: Home said nothing new was found).
    private(set) var uploadsUnasked = false

    // MARK: what's watched, with a paired video app (2026-10-16)

    /// The watching last given to the engine, by profile, so the same isn't given twice.
    @ObservationIgnored private var watchingGiven: [String: Data] = [:]
    /// What the open profile's records looked like when its watching was last given: if
    /// they look the same, it isn't put together again (every ten seconds, it was the
    /// whole history and everything watched made into the sync's words: 2026-10-17).
    @ObservationIgnored private var watchingLook: [Int]?
    /// A profile that isn't open whose watching couldn't be given: tried again at the next round.
    @ObservationIgnored private var awayUngiven = false
    /// Why the engine wouldn't take a profile's watching, last time (Settings → Sync).
    private(set) var watchingProblem: String?

    private var recordsLook: [Int] {
        // The take-offs that travel, and when the newest of each was (2026-12-20): one more, or
        // one taken off again later.
        func newest(_ times: [String: Date]) -> Int { Int(times.values.max()?.timeIntervalSince1970 ?? 0) }
        return [watchingMerges, watchlist.items.count, watchlist.takenOff.count, finished.days.count, finished.unmarked.count,
         watchlist.takenOffAt.count, newest(watchlist.takenOffAt), finished.unmarkedAt.count,
         newest(finished.unmarkedAt), thumbsDown.takenOffAt.count, newest(thumbsDown.takenOffAt),
         newest(watchlist.added), newest(thumbsDown.added),
         history.entries.count, Int(history.entries.lazy.map(\.at.timeIntervalSince1970).max() ?? 0),
         history.entries.first?.id.hashValue ?? 0,
         // Which titles have a thumbs down (2026-11-17): a few hundred ids at most.
         thumbsDown.ids.hashValue,
         // The removals from Home's rows (2026-12-12): one more, or one taken out again later.
         rowRemovals.count, Int(rowRemovals.newest?.timeIntervalSince1970 ?? 0),
         // Which titles have a heart, and when the newest was given or taken off (2026-12-23).
         mediaFavourites.ids.hashValue, newest(mediaFavourites.added), mediaFavourites.takenOffAt.count,
         newest(mediaFavourites.takenOffAt)]
    }

    /// The giving of the watching under way, or the last (`giveWatching`).
    @ObservationIgnored private var watchingGiving: Task<Void, Never>?
    /// The giving waiting for that one to end, which every ask meanwhile joins; and whether
    /// one of them asked for every profile's.
    @ObservationIgnored private var watchingRound: Task<Void, Never>?
    @ObservationIgnored private var watchingRoundAll = false
    /// When the open profile's was last given: while a film plays, no more than once a minute.
    @ObservationIgnored private var watchingGivenAt = Date.distantPast
    /// How many times something a device sent changed the open profile's records: part of
    /// `recordsLook`, whose counts and newest times can all stay the same when a device got
    /// further in a film before the last thing played here (2026-12-23, found by a review).
    @ObservationIgnored private var watchingMerges = 0
    /// Goes up each time what's on Home may be old (every hour, and as the window comes back).
    private(set) var readAgainRound = 0

    /// Give the engine a profile's watching, for a paired video app to have (docs/ENGINE_API.md,
    /// section 3): the open profile's whenever it has changed; with `all`, every profile's
    /// (the others' from where they're put away), as when the app opens. Only while
    /// sharing is on: no device can ask otherwise.
    ///
    /// One at a time (2026-12-17): asked while one is under way, it's given once that one
    /// ends, however many ask meanwhile, and each ask returns once its own has been given.
    /// While a film plays it's asked every ten seconds (where it got to), and each new ask
    /// started another: on the busy disk each took the engine from ten seconds to over a
    /// minute, they piled up, and the film's own requests waited behind them for minutes.
    func giveWatching(all: Bool) async {
        watchingRoundAll = watchingRoundAll || all
        if let waiting = watchingRound {
            await waiting.value
            return
        }
        let before = watchingGiving
        let round = Task { @MainActor [weak self] in
            await before?.value
            guard let self else { return }
            // From here on, an ask waits for the next round.
            let all = self.watchingRoundAll
            (self.watchingRound, self.watchingRoundAll) = (nil, false)
            await self.giveWatchingNow(all: all)
        }
        (watchingRound, watchingGiving) = (round, round)
        await round.value
    }

    private func giveWatchingNow(all: Bool) async {
        guard phase == .ready, sharing?.on == true, engine?.connection != nil else { return }
        foldPlaceNow()  // the devices are given where the film playing is now, not a minute ago
        let look = recordsLook
        let all = all || awayUngiven
        if !all, look == watchingLook { return }
        watchingGivenAt = Date()
        // What's waiting to be written is this profile's own (`Records`): it goes into its
        // settings before the engine, and a paired device, hears of it.
        saver.flush()
        // The records as they are now; written out and encoded off the main thread (2026-11-09:
        // for a profile with two thousand titles watched, a few seconds at each of a paired
        // device's syncs, the window unable to answer meanwhile). The other profiles' are read from
        // where they're put away there too (2026-12-24).
        let (open, current) = (syncedRecords, profiles.currentId)
        var away: [String: PutAwayProfile] = [:]
        if all {
            for profile in profiles.profiles where profile.id != current {
                away[profile.id] = putAwayProfile(profile.id)
            }
        }
        let others = away
        let encoded = await Task.detached(priority: .utility) {
            // Its keys in order, always the same (2026-12-23): without that JSONEncoder writes them
            // in another order each time, so what's given below was never the same as last time,
            // and every device's sync gave every profile's watching again, a megabyte each written
            // out several times.
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            var given = [current: open]
            for (id, var profile) in others { given[id] = profile.records().records }
            return given.compactMapValues { try? encoder.encode($0.state) }
        }.value
        if all { awayUngiven = false }
        var problem: String?
        for (id, data) in encoded {
            if watchingGiven[id] == data {
                if id == profiles.currentId { watchingLook = look }
                continue
            }
            guard let object = try? JSONSerialization.jsonObject(with: data) else { continue }
            do {
                _ = try await ask("watching.set", ["profile": id, "watching": object], as: Empty.self)
                watchingGiven[id] = data
                if id == profiles.currentId { watchingLook = look }
            } catch {
                // Given again at the next round, a profile that isn't open's too; and said in Settings →
                // Sync (2026-12-28: devices kept old records with nothing said).
                if id != profiles.currentId { awayUngiven = true }
                problem = error.localizedDescription
            }
        }
        if engine?.connection != nil, watchingProblem != problem { watchingProblem = problem }
    }

    /// What paired video apps sent, added to the records of the profile each belongs to:
    /// the open one's, or another's where it's put away (it's there when that profile is
    /// opened). Adds, never takes away (`WatchSync.merge`).
    func takeWatching() async {
        struct Sent: Decodable {
            struct One: Decodable {
                let id: String
                let profile: String
                let watching: WatchSync.State
            }
            let sent: [One]
        }
        guard engine?.connection != nil,
            let answer = try? await ask("watching.sent", [:], as: Sent.self), !answer.sent.isEmpty
        else { return }
        var awayChanged = false  // a profile that isn't open: its watching is given again too
        var taken: [String] = []  // let go of in the engine: what was added up (`WatchSync.isTaken`)
        for one in answer.sent {
            let openWhenLooked = profiles.currentId
            if one.profile == openWhenLooked {
                await take(one.watching)
            } else if await take(one.watching, putAway: one.profile) {
                awayChanged = true
            }
            if WatchSync.isTaken(for: one.profile, openWhenLooked: openWhenLooked, openNow: profiles.currentId) {
                taken.append(one.id)
            }
        }
        if !taken.isEmpty {
            // Written before the engine lets go of it (2026-12-24): the records wait a quarter of a second
            // (`Records`), and what a device sent isn't sent again. `giveWatching` below writes it anyway.
            saver.flush()
            _ = try? await ask("watching.done", ["ids": taken], as: Empty.self)
        }
        // The open profile's goes only if it has changed (`recordsLook`); the rest only when one of
        // them has (2026-12-23: until then every one was read and written out at every sync).
        await giveWatching(all: awayChanged)
        nameUnknownWatched()  // a series that came only as its watched episodes, looked for by name
    }

    /// The open profile's records that a sync adds to.
    private var syncedRecords: SyncedRecords {
        SyncedRecords(
            watchlist: watchlist, finished: finished, history: history, progress: seriesProgress,
            thumbsDown: thumbsDown, favourites: mediaFavourites, removals: rowRemovals, marked: markedTitles)
    }

    /// What a device sent, added to the open profile's records (`SyncedRecords.take`): added up off the
    /// main thread (2026-11-14: about 30 ms of work with the owner's records, and a paired video app's
    /// sync brings one whenever another device changes anything), then put in place here.
    private func take(_ sent: WatchSync.State) async {
        let (profile, was, kept) = (profiles.currentId, syncedRecords, Set(seriesEpisodes.keys))
        var (made, change) = await Task.detached(priority: .utility) {
            var records = was
            let change = records.take(sent, episodesKept: kept)
            return (records, change)
        }.value
        // The profile may have been switched while it was being added up.
        guard profile == profiles.currentId else { return }
        // Something changed here while it was added up (a title taken off, a film marked, a heart
        // given: the main thread isn't held while it's away): added up again, here, with what's here
        // now, or that click would be lost under it, and a take-off never sent (2026-12-21, found by
        // a review).
        let here = syncedRecords
        if here != was {
            made = here
            change = made.take(sent, episodesKept: Set(seriesEpisodes.keys))
        }
        let parts = change.parts
        guard !parts.isEmpty else { return }
        // Only what changed is put back, so a sync that brings nothing new draws nothing again.
        if parts.contains(.watchlist) {
            watchlist = made.watchlist
            keepWatchlist()
        }
        if parts.contains(.finished) {
            finished = made.finished
            keepFinished()
        }
        if parts.contains(.history) {
            history = made.history
            keepHistory()
        }
        if parts.contains(.progress) {
            seriesProgress = made.progress
            keepProgress()
        }
        if parts.contains(.thumbsDown) {
            thumbsDown = made.thumbsDown
            keepThumbsDown()
        }
        if parts.contains(.favourites) {
            mediaFavourites = made.favourites
            keepFavourites()
        }
        if parts.contains(.removals) {
            rowRemovals = made.removals
            keepRowRemovals()
        }
        if parts.contains(.marked) { keepMarkedTitles(made.marked) }
        watchingMerges += 1
        // The calendar lays out its days again.
        if !parts.isDisjoint(with: [.watchlist, .finished, .history]) { seriesRead += 1 }
        if parts != [.removals] { recountWatched() }
        // On or off the Watchlist now (taking off travels, 2026-12-20): its new episodes are worked out
        // again from its episodes, as when it's put on or taken off here.
        learn(change.moved.compactMap { id in
            seriesEpisodes[id].flatMap { episodes in knownItem(id).map { (series: $0, episodes: episodes) } }
        }, reading: false)
        // Begun, or gone on with, on a device: its "+N" now, not at its next reading.
        relearnKept(change.goneOn.compactMap(knownItem), always: true)
        // One of either whose episodes haven't been read since the app opened: read now, as when it's put
        // on here (2026-12-24: until then at its next reading, up to six hours on). Every series that's
        // due, since only one reading goes on at a time and Home asks for them only once.
        if change.moved.union(change.goneOn).contains(where: { watchlist.contains(id: $0) && seriesEpisodes[$0] == nil }) {
            Task { await readSeries(ownSeries) }
        }
    }

    /// What a device sent, added to the records of a profile where they're put away, off the main thread
    /// too (since 2026-12-24; until then all of it was read, added up and written out in the window's own
    /// time). They're there when that profile is opened. Returns whether anything changed.
    private func take(_ sent: WatchSync.State, putAway id: String) async -> Bool {
        guard profiles.profile(id) != nil else { return false }
        let was = putAwayProfile(id)
        let made = await Task.detached(priority: .utility) { was.taking(sent) }.value
        // Opened meanwhile, it isn't put away any more (`WatchSync.isTaken`); removed, it's gone.
        guard profiles.currentId != id, profiles.profile(id) != nil else { return false }
        // Its settings changed meanwhile (opened and left again): added up again, here, with them now.
        let now = putAwayProfile(id)
        guard let kept = now.isSame(as: was) ? made : now.taking(sent) else { return false }
        UserDefaults.standard.set(kept.settings, forKey: Self.settingsKey(id))
        return true
    }

    private func putAwayProfile(_ id: String) -> PutAwayProfile {
        PutAwayProfile(UserDefaults.standard.dictionary(forKey: Self.settingsKey(id)) ?? [:])
    }

    /// The round that's looking for the films and series watched here that nothing names, and when
    /// one last started, with how much was watched then (`nameUnknownWatched`).
    @ObservationIgnored private var naming: Task<Void, Never>?
    @ObservationIgnored private var namedAt: (count: Int, at: Date)?

    /// Films and series watched here that nothing here names, looked for among the plugins
    /// (`UnnamedWatched`, 2026-12-23): a series marked on another device came only as its episodes'
    /// ids, so it had no green check here, wasn't in Watched and was still recommended. Forty at most
    /// a round, one at a time with a pause, never while a film plays; a round at most once an hour,
    /// unless more has been marked since. Each found is kept by name as a pasted list's are, and a
    /// series' episodes are taken in; one not found is looked for again a week later, but only when
    /// others in the round were found (none found is the internet away, not the titles).
    private func nameUnknownWatched() {
        guard naming == nil, phase == .ready, !film.isOpen, engine?.connection != nil else { return }
        if let last = namedAt, last.count == finished.days.count, Date().timeIntervalSince(last.at) < 3600 { return }
        namedAt = (finished.days.count, Date())
        let watched = finished.days.sorted { $0.value > $1.value }.map(\.key)  // the newest marks first
        let wanted = UnnamedWatched.toName(watched, known: { knownItem($0) != nil }, lookedFor: UnnamedWatched.saved())
        guard !wanted.isEmpty else { return }
        let profile = profiles.currentId
        naming = Task { [weak self] in
            defer { self?.naming = nil }
            var (found, missed) = ([MediaItem](), [String]())
            var read: [(series: MediaItem, episodes: [MediaDetails.Video])] = []
            for title in wanted {
                guard let self, self.profiles.currentId == profile, !self.film.isOpen, self.engine?.connection != nil
                else { return }
                if let details = try? await self.ask(
                    "addon.details", ["type": title.type, "id": title.id, "adult": false], as: MediaDetails.self)
                {
                    let item = MediaItem(
                        id: title.id, type: title.type, name: details.name, poster: details.poster,
                        posterShape: "poster", year: details.year, rating: details.rating, genres: details.genres)
                    let made = title.id.hasPrefix("kitsu:") ? item.asAnime : item
                    found.append(made)
                    if made.type == "series", !details.videos.isEmpty { read.append((made, details.videos)) }
                } else {
                    missed.append(title.id)
                }
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, self.profiles.currentId == profile else { return }
            // One not found waits a week, unless the internet was away (then nothing was found
            // because nothing could be asked, and it's asked again when it's back). One found but
            // not kept (no room left beside the owner's pasted lists: `MarkedTitles.noteSpare`)
            // waits a week too, rather than being asked for every hour.
            let kept = self.noteMarkedSpare(found)
            var looked = UnnamedWatched.saved()
            for id in kept { looked[id] = nil }
            if self.online.reachable || !found.isEmpty {
                for id in missed + found.map(\.id).filter({ !kept.contains($0) }) { looked[id] = Date() }
            }
            UnnamedWatched.save(looked)
            if !kept.isEmpty {
                self.learn(read.filter { kept.contains($0.series.id) })
                self.recountWatched()
            }
        }
    }

    /// Home's Continue Watching Series: part way through an episode, or between episodes
    /// and not caught up; the one watched last first (`WatchHistory.continuing`); never one
    /// taken out of the row and not played since (2026-12-12, `RowRemovals`). Worked out from all of what's been watched, so it's kept until the records change
    /// rather than worked out again for each of Home's rows (2026-11-14).
    var continuingSeries: [WatchHistory.Entry] {
        worked("continuing") {
            history.continuing(finished: finished, progress: seriesProgress, quiet: thumbsDown.ids)
                .filter { !rowRemovals.hides($0) }
        }
    }

    /// Home's Continue Watching Movies: the films left part way and not marked watched since
    /// (2026-11-11), the one watched last first, without one taken out of the row and not played
    /// since (2026-12-12).
    var continuingFilms: [WatchHistory.Entry] {
        worked("continuingFilms") {
            history.recent(.movie).filter { $0.isPartWay(finished: finished) && !rowRemovals.hides($0) }
        }
    }

    /// The owner's series: on the Watchlist, hearted, or watched. The ones the Watchlist
    /// and the calendar keep up with.
    var ownSeries: [MediaItem] {
        worked("ownSeries") {
            var seen = Set<String>()
            return (watchlist.of(type: "series") + mediaFavourites.of(type: "series") + history.watched(.series)
                + markedTitles.items.filter { $0.type == "series" })
                .filter { seen.insert($0.id).inserted }
        }
    }

    /// A film or series the app has a record of, by its id: the Watchlist's, then a favourite,
    /// then one in the history, then one only marked, as before. Looked up in a table made once
    /// when the records change (2026-11-14: it was asked for every series with a new episode
    /// each time a row of cards was drawn, and each ask went through all four lists).
    func knownItem(_ id: String) -> MediaItem? {
        worked("known") { () -> [String: MediaItem] in
            var found: [String: MediaItem] = [:]
            for item in watchlist.items + mediaFavourites.items + history.entries.compactMap(\.item)
                + markedTitles.items
            {
                if found[item.id] == nil { found[item.id] = item }
            }
            return found
        }[id]
    }

    /// What Home's Recommended rows go by (the owner, 2026-10-15: "takes your watchlisted
    /// watched"): what's on the Watchlist, what's been watched and what's hearted, of a kind.
    /// Worked out once and kept (2026-11-14): it is every record the profile has, put
    /// together, and each Recommended row asked for it twice whenever anything changed.
    /// Never a title with a thumbs down (2026-11-17).
    func taste(of kind: String, anime: Bool) -> [MediaItem] {
        worked("taste|\(anime ? "anime" : kind)") {
            Recommending.taste(
                of: watchlist.items + history.entries.compactMap(\.item) + mediaFavourites.items, kind: kind,
                anime: anime, without: thumbsDown)
        }
    }

    /// Whether a title is left out of every Recommended row (2026-11-17): it's on the Watchlist,
    /// watched (played, or marked by the owner's word, by the owner's rule), hearted, in the
    /// history, or has a thumbs down. What's watched is asked of the set kept for the cards, not
    /// put into a set of its own: it's thousands of ids.
    func isLeftOutOfRecommended(_ id: String) -> Bool {
        let records = worked("recordIds") { () -> Set<String> in
            var ids = Set(watchlist.items.map(\.id))
            ids.formUnion(mediaFavourites.items.map(\.id))
            ids.formUnion(history.entries.compactMap(\.item?.id))
            ids.formUnion(markedTitles.items.map(\.id))
            return ids
        }
        return records.contains(id) || thumbsDown.contains(id) || watchedIds.contains(id)
    }

    /// The films and series hearted, without any with a thumbs down: what Recommended From Your
    /// Favourites goes by (2026-11-17). Not anime: it has its own Recommended row.
    var likedTaste: [MediaItem] {
        worked("likedTaste") {
            Recommending.taste(of: mediaFavourites.items, kind: "movie", anime: false, without: thumbsDown)
                + Recommending.taste(of: mediaFavourites.items, kind: "series", anime: false, without: thumbsDown)
        }
    }

    /// The genres that taste is most made of, most met first (`Recommending.genres`).
    func tasteGenres(of kind: String, anime: Bool) -> [String] {
        worked("tasteGenres|\(anime ? "anime" : kind)") {
            Recommending.genres(of: taste(of: kind, anime: anime), most: 30)
        }
    }

    /// What a card shows over its poster (`CardMarks`): whether it's been watched, how many
    /// episodes are out to watch, and whether a new one is out since the owner caught up. A
    /// list works these out for its cards and hands them over as plain values, so a card
    /// itself waits on nothing and isn't drawn again when something else changes (2026-11-14,
    /// as the iPad has it since 2026-11-13).
    func marks(of item: MediaItem) -> CardMarks {
        guard item.type != "channel" else { return CardMarks() }
        return CardMarks(
            watched: isWatched(item.id), fresh: newEpisodeCount(item.id),
            newEpisode: hasNewEpisode(item.id))
    }

    /// The Watchlist's To Watch (the owner, 2026-10-15): what's on it and not watched yet,
    /// and a series they'd caught up with that has a new episode, on the list or not.
    func toWatch(_ type: String) -> [MediaItem] {
        worked("toWatch|\(type)") {
            var seen = Set<String>()
            // Never a series with a thumbs down (2026-11-17): it doesn't come back for a new episode.
            let fresh =
                type == "series"
                ? seriesProgress.withNewEpisodes(finished: finished, quiet: thumbsDown.ids).compactMap(knownItem) : []
            return (fresh + watchlist.of(type: type).filter { !isWatched($0.id) })
                .filter { seen.insert($0.id).inserted }
        }
    }

    /// The Watchlist's Watched: every movie played to nine tenths, and every series whose
    /// latest episode has been watched, the latest watched first.
    func watchedItems(_ type: String) -> [MediaItem] {
        worked("watchedItems|\(type)") {
            var seen = Set<String>()
            let all = (history.entries.compactMap(\.item) + watchlist.items + mediaFavourites.items
                + markedTitles.items)
                .filter { $0.type == type && isWatched($0.id) && seen.insert($0.id).inserted }
            // A series watched by the quiet rule (a thumbs down) goes by when it was caught up.
            let when = { (item: MediaItem) -> Date in
                self.finished.day(of: self.seriesProgress.latest(of: item.id) ?? item.id)
                    ?? self.seriesProgress.series[item.id]?.caughtUp.flatMap(self.finished.day(of:)) ?? .distantPast
            }
            return all.sorted { when($0) > when($1) }
        }
    }

    /// What the Watchlist page shows (the owner, 2026-11-17: "Anything that is thumbed down, but
    /// Watchlisted doesnt appear on the watchlist"): its To Watch (`toWatch`) or its Watched
    /// (`watchedItems`), without any title with a thumbs down. They're still on the list itself
    /// (a sync carries them, and taking the thumbs down off brings them back); the Finders' own
    /// Watched list still shows them. Worked out once, kept until the records change.
    func watchlistPage(_ type: String, watched: Bool) -> [MediaItem] {
        worked("watchlistPage|\(type)|\(watched)") {
            thumbsDown.without(watched ? watchedItems(type) : toWatch(type))
        }
    }

    /// The Finders' list menu's Watchlist: the films or series on the list, without any with a
    /// thumbs down, as on the Watchlist page (2026-11-17).
    func listed(_ type: String) -> [MediaItem] {
        worked("listed|\(type)") { thumbsDown.without(watchlist.of(type: type)) }
    }

    /// Read these series' episodes where they're due (every six hours; for the calendar,
    /// `episodes`, also where they haven't been read since the app opened), three at a
    /// time: their latest episodes, and the calendar's. Each is one question to the
    /// plugins, not through the gate to YouTube. What comes in is noted every two
    /// seconds, not series by series: each noting is every page's to draw again.
    ///
    /// **A reading is one profile's** (2026-12-23, found reviewing the video app): with another
    /// chosen part way, it asks nothing more and takes nothing in, and doesn't hold up the new
    /// profile's own. Until then the new profile's waited for the old one's to end, and what was
    /// read of the old one's series went into the new one's records.
    func readSeries(_ items: [MediaItem], force: Bool = false, episodes: Bool = false) async {
        guard !readingSeries else { return }
        let due = items.filter {
            $0.type == "series"
                && (force || (seriesEpisodes[$0.id] == nil && (episodes || seriesProgress.hasOneOutSince($0.id)))
                    || seriesProgress.isDue($0.id, every: 6 * 3600))
        }
        // The rest: what's out by now, from the episodes in memory.
        let read = Set(due.map(\.id))
        relearnKept(items.filter { !read.contains($0.id) })
        guard !due.isEmpty else { return }
        let profile = profiles.currentId
        readingSeriesFor = profile
        defer { if readingSeriesFor == profile { readingSeriesFor = nil } }
        var waiting = due[...]
        await withTaskGroup(of: (MediaItem, [MediaDetails.Video]?, Bool).self) { group in
            func next() {
                guard let series = waiting.popFirst() else { return }
                group.addTask { @MainActor in
                    do {
                        return (series, try await self.findEpisodes(of: series), true)
                    } catch {
                        return (series, nil, (error as? RPCError)?.hasNone == true)
                    }
                }
            }
            for _ in 0..<3 { next() }
            var unasked = seriesFailed.subtracting(read)
            // What they answer is taken in in helpings of forty, not every two seconds
            // (2026-11-14): each noting is every page's to draw again, and reading the owner's
            // hundred and fifty redrew the Watchlist eight times while they scrolled it.
            var taken: [(series: MediaItem, episodes: [MediaDetails.Video])] = []
            for await (series, episodes, wasAnswered) in group {
                guard profiles.currentId == profile else { return }
                if !wasAnswered { unasked.insert(series.id) }
                if let episodes, !episodes.isEmpty { taken.append((series, episodes)) }
                if taken.count >= Self.learnTogether {
                    await learnAway(taken)
                    taken = []
                }
                next()
            }
            guard profiles.currentId == profile else { return }
            if seriesFailed != unasked { seriesFailed = unasked }
            await learnAway(taken)
        }
    }

    /// The series nobody could be asked about the last time each was read.
    private(set) var seriesFailed: Set<String> = []

    /// Most of the owner's series have no episodes here because of it (2026-12-28: the calendar was an empty
    /// month then, as if nothing came out).
    var seriesUnasked: Bool {
        guard !seriesFailed.isEmpty else { return false }
        let own = ownSeries.filter { $0.type == "series" }
        return own.filter { seriesFailed.contains($0.id) && seriesEpisodes[$0.id] == nil }.count * 2 > own.count
    }

    /// Something has started playing: it goes to the front of what's been watched.
    /// `over`: where it was left before is done with (`WatchHistory.watched`).
    func watching(_ entry: WatchHistory.Entry, over: Bool = false) {
        history.watched(entry, over: over)
        keepHistory()
    }

    /// Home's Recently Watched of films or series: without what was taken out of it and not played
    /// since (2026-12-23), worked out once until the records change.
    func recentlyWatched(_ kind: WatchHistory.Entry.Kind) -> [WatchHistory.Entry] {
        worked("recent|\(kind)") { history.recent(kind).filter { !rowRemovals.hides($0, from: .recentlyWatched) } }
    }

    func forgetWatched(_ entry: WatchHistory.Entry) {
        history.forget(entry.id)
        keepHistory()
        if let item = entry.item { keepNameIfWatched(item) }
    }

    /// Open a channel's page over the page that's showing (Home's channels).
    func open(_ channel: ChannelRef) {
        openOver(.channel(channel))
    }

    /// Open a film's or a series' page over the page that's showing (or over `base`), for
    /// Back to come back to it, scrolled where it was (the owner, 2026-11-11: until then
    /// it was opened in its Finder, and Back left it there: "in watchlist, when clicking on
    /// a show and then pressing back it always goes to series finder").
    func open(_ item: MediaItem, on base: SidebarItem? = nil) {
        openOver(.title(item), on: base)
    }

    /// Play a video from Home's history, from where it was left. A film or an episode
    /// is played the way it was played before (the film player opens it where it was
    /// left: `FilmPositions`); one whose way wasn't remembered opens its page instead.
    /// This is the owner's click on that film, as a click on Play on its page is.
    func resume(_ entry: WatchHistory.Entry) {
        letGo(unlessFor: entry.id)
        // A series between episodes, the one it's at played to its end: on to the next
        // episode, not the same one again (`WatchHistory.continuing`).
        if entry.isBetweenEpisodes(finished: finished), let item = entry.item {
            continueSeries(item, entry: entry)
            return
        }
        if entry.kind != .video {
            // It's on this Mac (2026-12-23): played from its file, by whatever way it was played
            // before, where the history has it left. Until then an episode downloaded since it was
            // left was fetched again, and one left on another device opened its page.
            if let here = keptShelf.here(entry, episodes: seriesEpisodes[entry.id], titles: keptTitles),
                FileManager.default.fileExists(atPath: here.file.file.url.path)
            {
                playKept(
                    here.file, of: here.card, episode: here.episode, episodes: seriesEpisodes[entry.id],
                    next: entry.played)
            } else if let stream = entry.stream, stream.canPlay, !isGone(stream) {
                // An episode played again leads on to the one after it, as from its page.
                var episode: EpisodeNow?
                if entry.kind == .series, let item = entry.item, let id = entry.episodeId, let source = entry.source {
                    episode = EpisodeNow(
                        series: item, episodeId: id,
                        played: NextEpisode.Played(addonId: source, quality: stream.quality))
                }
                play(stream, title: entry.playName ?? entry.name, watching: entry, episode: episode)
            } else if let item = entry.item {
                // Its way isn't known here (it was left on another device), or its file has gone. An
                // episode of a series that has been played on this Mac: by the next-episode rule, from
                // where it was left (2026-12-23). Else its page, at that episode (the page alone
                // until then).
                // One never played on this Mac, a film too: in the usual quality (2026-12-24, `UsualWay`).
                if entry.kind == .series, let id = entry.episodeId {
                    if let played = entry.played ?? (usualWay == nil ? nil : Self.playedFromFile) {
                        carryOn(id, of: item, like: played)
                    } else {
                        openEpisode(id, of: item)
                    }
                } else if entry.kind == .movie, usualWay != nil {
                    startAsUsual(item, entry: entry)
                } else {
                    open(item)
                }
            }
            return
        }
        let video = SearchResult(
            videoId: entry.id, title: entry.name, artists: entry.detail.map { [$0] } ?? [],
            durationS: entry.length > 0 ? entry.length : nil, thumbnail: entry.picture)
        playVideos([video], startAt: 0)  // which goes on from where it was left
    }

    /// An episode begun on another device, played here from where it was left there, like the series
    /// was last played on this Mac (`NextEpisode.way`); its page, at that episode, when it can't be.
    private func carryOn(_ id: String, of series: MediaItem, like played: NextEpisode.Played) {
        guard let click = cardClicked.clicked(series.id, at: standing) else { return }
        let profile = profiles.currentId
        Task {
            defer { cardDone(click) }
            var episodes = seriesEpisodes[series.id]
            if episodes == nil {
                episodes = await episodesToRead(series)
                guard profiles.currentId == profile else { return }
                if let episodes { learn(series, episodes: episodes) }
            }
            guard isStillWanted(click) else { return }
            guard let episodes, let one = episodes.first(where: { $0.id == id }) else {
                openEpisode(id, of: series)
                return
            }
            _ = await playEpisode(
                one, of: series, like: played, apart: false, episodes: episodes, afresh: false,
                while: { self.isStillWanted(click) })
        }
    }

    /// A film with no way of its own here, played in the usual quality from where it was left
    /// (`UsualWay`, 2026-12-24): the click on its card is the click to play it, and only then is a
    /// torrent joined. Nothing that fits: its page opens, to choose.
    private func startAsUsual(_ item: MediaItem, entry: WatchHistory.Entry) {
        guard let click = cardClicked.clicked(item.id, at: standing) else { return }
        Task {
            defer { cardDone(click) }
            guard await ratingsAllow(item) else { return }
            let found = try? await ask(
                "addon.streams", ["type": item.type, "id": item.id, "adult": false], as: StreamsAnswer.self)
            let way = await wayAsUsual(in: found)
            guard isStillWanted(click) else { return }
            guard let way else {
                open(item)
                return
            }
            play(way.stream, title: entry.playName ?? item.name, watching: entry, item: item)
        }
    }

    /// Which of these ways to play is the usual one (`UsualWay.choose`), its torrents' trackers asked who
    /// has them first, for a few seconds at most: nothing is joined to ask. Nil when nothing fits.
    private func wayAsUsual(in found: StreamsAnswer?) async -> StreamsAnswer.Way? {
        guard let found, let usual = usualWay else { return nil }
        askWhoHas(UsualWay.alike(in: found, usual))
        for look in 0...40 {
            let choice = UsualWay.choose(in: found, like: usual) { stream in
                let who = whoHas(stream)
                return who == .asking && look == 40 ? .somebody : who  // not known by now: taken as it is
            }
            switch choice {
            case .play(let way): return way
            case .none: return nil
            case .waiting: try? await Task.sleep(for: .milliseconds(150))
            }
        }
        return nil
    }

    /// A title's ways to play, for a page that fills as its plugins answer (2026-12-24, `WaysComing`):
    /// `tell` is given what to show each time there's more, and last of all the whole answer. Throws
    /// when they couldn't be asked, or not to the end.
    /// `again`: the owner pressed Try Again, so a plugin that was slow lately is given its whole time.
    func waysAsTheyCome(
        type: String, id: String, adult: Bool, again: Bool = false,
        tell: @escaping @MainActor (WaysComing.Told) -> Void
    ) async throws {
        let token = UUID().uuidString
        waysAsked[token] = (WaysComing(), tell)
        defer { waysAsked[token] = nil }
        let first = Task {
            try? await Task.sleep(for: WaysComing.first)
            waysSaid(token) { $0.show() }
        }
        defer { first.cancel() }
        let whole = try await ask(
            "addon.streams", ["type": type, "id": id, "adult": adult, "token": token, "again": again],
            as: StreamsAnswer.self)
        if let coming = waysAsked[token]?.coming { tell(coming.ended(whole)) }
    }

    /// Something of a title's ways has come, or their first second has passed. One nobody waits for any
    /// more changes nothing.
    private func waysSaid(_ token: String, _ change: (inout WaysComing) -> WaysComing.Told?) {
        guard var asked = waysAsked[token] else { return }
        let told = change(&asked.coming)
        waysAsked[token] = asked
        if let told { asked.tell(told) }
    }

    /// Who has a way to play, for the usual one's choice.
    func whoHas(_ stream: MediaStream) -> UsualWay.Who {
        guard stream.kind == "torrent", let hash = stream.infoHash else { return .somebody }
        if swarmBook.isAsking(hash) { return .asking }
        return swarmBook.seeds(of: hash) == 0 ? .nobody : .somebody
    }

    /// A way to play chosen by hand, by Play or Download beside it: the usual from now on. Never from
    /// the Finder kept apart (its page doesn't say).
    func chose(_ way: StreamsAnswer.Way) {
        guard let chosen = UsualWay.chosen(way), chosen != usualWay else { return }
        usualWay = chosen
        UsualWay.save(chosen)
    }

    /// Another card clicked: what an earlier click asked for, a next episode being found or a film whose
    /// torrent is being joined (2026-12-24: it opened all the same), isn't wanted. The same card clicked
    /// again changes nothing; Play All's first episode, still being joined, isn't a card's.
    private func letGo(unlessFor id: String) {
        if playingAll.series != nil || (startingEpisode != id && turn.asked?.entry?.id != id) { letGoOfAsked() }
    }

    /// A way to play that was a file on this Mac, and isn't there any more: moved to another
    /// folder, converted and its original deleted, or put in the Trash.
    private func isGone(_ stream: MediaStream) -> Bool {
        guard stream.isFile, let url = stream.url.flatMap(URL.init(string:)) else { return false }
        return !FileManager.default.fileExists(atPath: url.path)
    }

    /// The series whose next episode is being found, after a click on its card in Home's
    /// Continue Watching or New Episodes (the card shows it), or the film. A later click, anything
    /// else played meanwhile, or another page looked at takes its place, and it isn't played.
    var startingEpisode: String? { cardClicked.id }
    private var cardClicked = CardClicked<WhereClicked<SidebarItem>>()

    /// What was asked for by a click on a card has come, or can't.
    private func cardDone(_ click: Int) {
        if startingEpisode != nil { cardClicked.ends(click) }
    }

    /// Home's New Episodes: the series with episodes out that the owner hasn't watched
    /// ("+1, +2"), the one whose latest came out last first (the owner, 2026-10-18).
    /// Never a series with a thumbs down (2026-11-17), nor one taken out of the row until
    /// another episode of it comes out (2026-12-12).
    var newEpisodeSeries: [MediaItem] {
        worked("newEpisodes") {
            // Only a series on the Watchlist (2026-12-20, the owner: "new epiodes if followed in
            // general, watched or unwatched").
            seriesProgress.withFreshEpisodes(finished: finished, quiet: thumbsDown.ids, on: watchlist)
                // Taken out of the row, until another episode comes out (2026-12-12).
                .filter { !rowRemovals.hidesNewEpisodes(of: $0, newestOut: seriesProgress.newSince($0)) }
                .compactMap(knownItem)
        }
    }

    /// How many episodes of a series are out that the owner hasn't watched: its "+N". None for a
    /// series with a thumbs down (2026-11-17), nor one off the Watchlist (2026-12-20).
    func newEpisodeCount(_ id: String) -> Int {
        seriesProgress.newEpisodes(id, finished: finished, quiet: thumbsDown.contains(id), on: watchlist).count
    }

    /// The calendar's series: the owner's (`ownSeries`), without any with a thumbs down
    /// (2026-11-17): the calendar says when their new episodes come out. Their episodes are still
    /// read, so whether each is watched stays right.
    var calendarSeries: [MediaItem] {
        worked("calendarSeries") { ownSeries.filter { !thumbsDown.contains($0.id) } }
    }

    /// A click on a series in Home's New Episodes: one left part way through an episode
    /// plays on from there; otherwise the episode to carry on with is played
    /// (`continueSeries`), as from Continue Watching.
    func carryOn(_ series: MediaItem) {
        letGo(unlessFor: series.id)
        let entry = history.entries.first { $0.id == series.id }
        if let entry, entry.isPartWay(finished: finished) {
            resume(entry)
        } else {
            continueSeries(series, entry: entry)
        }
    }

    /// A series from Home, between episodes (the owner, 2026-10-18): the episode to carry on
    /// with (`NextEpisode.toCarryOn`: the one last played if it isn't watched, else the one
    /// after it, else the first new one),
    /// played the way the last one was by the owner's rule (`NextEpisode`), as the player's
    /// Next Episode button does. A click, so a torrent is joined. One that can't be played
    /// that way, or whose last one's way isn't known (from a sync or an import), is opened
    /// on its series' page with its ways to play showing; with none to carry on with, the
    /// series' page opens.
    private func continueSeries(_ series: MediaItem, entry: WatchHistory.Entry?) {
        guard let click = cardClicked.clicked(series.id, at: standing) else { return }
        let profile = profiles.currentId
        Task {
            defer { cardDone(click) }
            var episodes = seriesEpisodes[series.id]
            if episodes == nil {
                episodes = await episodesToRead(series)
                guard profiles.currentId == profile else { return }
                if let episodes { learn(series, episodes: episodes) }
            }
            guard isStillWanted(click) else { return }
            let today = MediaDetails.Video.now()  // by the moment each comes out (2026-12-23)
            // A series being watched again carries on with the one after, watched before or not.
            let next: MediaDetails.Video? =
                if let episodes, let entry {
                    NextEpisode.toCarryOn(entry, in: episodes, progress: seriesProgress, finished: finished, today: today)
                } else if let episodes {
                    NextEpisode.toCarryOn(
                        from: nil, in: episodes, fresh: seriesProgress.newEpisodes(series.id, finished: finished),
                        finished: finished, today: today)
                } else {
                    nil
                }
            guard let episodes, let next else {
                open(series)
                return
            }
            // Its file is here (2026-12-23): played from it, though how the last one was played
            // isn't known (it was watched on another device). Else in the usual quality (2026-12-24).
            let isHere = keptShelf.card(for: series)?.file(season: next.season, episode: next.episode) != nil
            guard let played = entry?.played ?? (isHere || usualWay != nil ? Self.playedFromFile : nil) else {
                openEpisode(next.id, of: series)
                return
            }
            let done = await playEpisode(
                next, of: series, like: played, apart: false, episodes: episodes,
                afresh: !NextEpisode.startsWhereLeft(next.id, finished: finished),
                while: { self.isStillWanted(click) })
            if !done, isStillWanted(click) { openEpisode(next.id, of: series) }
        }
    }

    /// The season a series' page opens at: the one with the episode to carry on with, else
    /// the one last played (`NextEpisode.seasonReached`, 2026-11-11); nil for a series never
    /// played, which opens at its first season as before.
    func seasonReached(_ id: String, in episodes: [MediaDetails.Video]) -> Int? {
        let today = MediaDetails.Video.now()
        return NextEpisode.seasonReached(
            history.entries.first { $0.id == id }, in: episodes, progress: seriesProgress, finished: finished,
            today: today)
    }

    /// Where the owner is, for something that starts, or is asked, once an answer has come.
    var standing: WhereClicked<SidebarItem> {
        WhereClicked(
            profile: profiles.currentId, films: filmsOpened, page: pageShowing, over: trail.top(on: pageShowing)?.id,
            away: inMenuBar)
    }

    /// A question asked for there, and ready now (`WhereClicked.question`): true once the page that was clicked
    /// is in sight with nothing over it, at once as a rule; false when that page has been shut meanwhile, or
    /// another profile chosen.
    func mayAsk(from clicked: WhereClicked<SidebarItem>) async -> Bool {
        while true {
            switch clicked.question(at: standing, filmOpen: film.isOpen, open: trail.pages(on: clicked.page).map(\.id)) {
            case .now: return true
            case .never: return false
            case .later: try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    /// The film or episode a card clicked in Home is of is still wanted: no other card was clicked, nothing
    /// else was played, no film was opened and no other page looked at since.
    private func isStillWanted(_ click: Int) -> Bool {
        cardClicked.isWanted(click, at: standing) && !film.isOpen
    }

    /// Every ten seconds: where the video that's playing has got to (a video played as
    /// itself, from a channel or Video Finder; never a song).
    private func notePlace(ended: Bool = false) {
        guard let track = player.current, let id = track.videoId, exactVideos.contains(id),
            !passing.contains(id), ended || player.isPlaying, player.clock.duration > 0
        else { return }
        // Its end is noted too (2026-12-29: a short one, last noted up to ten seconds before, stayed part way).
        defer { if ended { foldPlaceNow() } }
        // In passing: into the history once a minute (`foldPlaceNow`), not every ten seconds.
        notePlaceNow(
            PlaceNow(profile: profiles.currentId, id: id, episodeId: nil, seconds: player.clock.time,
                     length: player.clock.duration))  // fmt: skip
    }
    /// Play Options switched on a page, for now (by their settings' keys). The settings
    /// themselves are the owner's standing choice and aren't touched: a page goes back
    /// to them after a while, and when the app is next opened (owner, 2026-10-03).
    private(set) var pageChanges: [String: Bool] = [:]
    @ObservationIgnored private var pageChangeTimers: [String: Task<Void, Never>] = [:]
    /// Several downloads planned and waiting for the owner's yes (Download Selected).
    var batch: BatchDownload?
    /// How Discover's Download Automatically is going, until its note is closed.
    var auto: AutoDownload?
    /// The people who use the app on this Mac, each with a library of their own, and
    /// which of them it's open for (Settings → Profile).
    private(set) var profiles = AppModel.savedProfiles()
    /// How the download queue is doing: asked for when its worker starts or stops.
    private(set) var queueStatus: QueueStatus?
    /// Which services are set up and signed in to (Settings → Profile → Accounts).
    private(set) var accounts: AccountStatus?
    /// The browser is open on a service's sign-in page, and its answer is awaited.
    private(set) var signingIn = false
    /// Why the last sign-in didn't work, until the next one is tried.
    private(set) var accountNote: String?
    /// Last.fm is being asked whether the username and key are good.
    private(set) var connectingLastfm = false
    /// Sharing with a phone player at home: what the engine says of it (nil until asked).
    private(set) var sharing: SharingStatus?
    /// Why sharing couldn't be switched on, or what's amiss with it, in plain words.
    private(set) var sharingNote: String?
    /// The code that's showing for a device to type (Add a Device: the one code for every
    /// device since 2026-12-24), and when it stops working.
    private(set) var deviceCode: PairingCode?
    private(set) var deviceCodeUntil: Date?
    /// Who used the last code, and how, to say so: "iPhone is paired with “D”…".
    private(set) var justAdded: String?
    /// Why Last.fm couldn't be set up, in plain words.
    private(set) var lastfmNote: String?

    /// Find and download in one go, with no more clicks.
    enum AutoDownload: Equatable {
        case finding(Int)
        case started(String)
        case failed(String)
    }
    /// Downloads the owner asked to delete from the computer, waiting for their yes.
    var deletingDownloads: [Track]?
    /// Downloads the owner asked to take out of the library, their files kept, waiting
    /// for their yes.
    var removingDownloads: [Track]?
    /// The downloads deleted from the library whose files were kept, newest first: the
    /// log in Settings → Deleted Items. Empty until that section has asked for it.
    private(set) var removedLog: [RemovedSong] = []
    /// Whether the engine has answered for it yet (2026-12-28: an unread log said nothing had been deleted).
    private(set) var removedLook = ListAsked.asking
    /// The ones being put back right now (their batches).
    private(set) var puttingBack: Set<String> = []
    private var removedAsked = false

    struct BatchDownload {
        let planId: String
        let videoIds: [String]
        let count: Int
        let minutes: Int
        let days: Int
        /// How many more today's limit has room for, before these, and the limit.
        let room: Int
        let limit: Int

        /// How long it takes, or what the day's limit does to it.
        var takes: String { Guided.takes(count, minutes: minutes, days: days, allowance: room, limit: limit) }
    }

    @ObservationIgnored private var engine: EngineProcess?
    /// Listening time the player has reported and the engine hasn't been told yet, in
    /// seconds by song, and the wait before it's told (`countListening`).
    @ObservationIgnored private var heldListening: [String: Double] = [:]
    @ObservationIgnored private var listeningToTell: Task<Void, Never>?
    private static let listeningWait: Duration = .seconds(5)
    /// Tells the home network this Mac is sharing, while it is.
    @ObservationIgnored private let announcer = HomeAnnouncer()
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var keyMonitor: Any?
    /// While set, the space bar does this instead of play/pause (tap-along lyrics).
    @ObservationIgnored var spaceBar: (() -> Void)?
    /// The page of cards that's showing, whose the arrows are then (Home says so while
    /// it's the page showing).
    @ObservationIgnored weak var cardKeys: CardKeys?
    /// The big player is showing (over the window, opened from the player bar): the arrows
    /// are the player's there.
    @ObservationIgnored var playerPageShowing = false {
        didSet { videoOnlyInBigPlayer() }
    }
    /// A song's video plays only while the big player is open (the owner, 2026-12-21:
    /// "video should only play when selected when the BIG player is open"): closed, the song
    /// goes on from its own file.
    private func videoOnlyInBigPlayer() {
        if !playerPageShowing, !pictureFullScreen {
            player.endTrailer()
            player.leaveVideo()
        }
    }
    /// The big player is to be opened, for a trailer, or shut again once it's over. The main view
    /// does it and clears this.
    var wantsBigPlayer: Bool?
    /// The big cover is over the window (the player page opened from the player bar).
    var nowPlayingOpen = false
    /// The window's top bar (the sidebar's button, Customise and search) is away: while the
    /// bear is up, while a film plays, while a video has the whole screen, and under the big
    /// cover. One rule, at the window's outermost
    /// view (`RootView`): a rule further in was overruled by the bear's own there, and the
    /// bar showed over every film from 2026-10-17 (the owner, the next day: "when the
    /// player is on, it shouldn't have the Sidebar, Customize, Search, Visualizer").
    var topBarAway: Bool { showingBear || film.isOpen || pictureFullScreen || nowPlayingOpen }
    /// The sidebar's last up or down arrow was its own: it's being gone through by key,
    /// and carries on past Home (`ArrowKeys`).
    @ObservationIgnored private var arrowingSidebar = false
    /// Channels' pictures found afresh, for the cards whose own address has gone.
    private(set) var channelPictures = ChannelPictures.saved()
    @ObservationIgnored private var picturesWanted: [String] = []
    @ObservationIgnored private var picturesAsked: Set<String> = []
    @ObservationIgnored private var picturesMissed: Set<String> = []
    @ObservationIgnored private var findingPictures = false
    /// Looks for the strip macOS makes across the top of a full screen (`tidyFullScreenTopBar`).
    @ObservationIgnored private var fullScreenWatch: Timer?
    private static let rootKey = "libraryRoot"

    init() {
        artistBrowser.lookUp = { [weak self] name, artistId in
            var asked: [String: Any] = [:]
            if let artistId { asked["artist_id"] = artistId } else { asked["name"] = name ?? "" }
            return try await Self.ask(self, "artist.info", asked, as: ArtistInfo.self)
        }
        artistBrowser.findArtists = { [weak self] query in
            try await Self.ask(self, "artist.search", ["query": query], as: ArtistSearchAnswer.self)
                .artists
        }
        artistBrowser.findSongs = { [weak self] list in
            try await Self.ask(self, "artist.songs", ["playlist_id": list], as: ArtistSongsAnswer.self)
        }
        artistBrowser.findAlbum = { [weak self] id in
            try await Self.ask(self, "artist.album", ["browse_id": id], as: ArtistAlbum.self)
        }
        importing.read = { [weak self] what, token in
            guard let self else { throw RPCError(code: 0, message: "The engine isn't running.") }
            return try await self.readImport(what, token)
        }
        importing.list = { [weak self] place in try await self?.importPlaylists(from: place) ?? [] }
        importing.find = { [weak self] tracks, token in try await self?.findImported(tracks, token) ?? [] }
        importing.download = { [weak self] name, owned, songs, coming in
            guard let self else { throw RPCError(code: 0, message: "The engine isn't running.") }
            return try await self.downloadImport(
                named: name, owned: owned, songs: songs, onTheirWay: coming)
        }
        importing.startFolder = { [weak self] path in
            guard let self else { throw RPCError(code: 0, message: "The engine isn't running.") }
            if self.rebuilding != nil {
                throw RPCError(
                    code: 0,
                    message: "The library's index is being made again. Copy the folder in once that's done.")
            }
            if self.isUndoing {
                throw RPCError(
                    code: 0,
                    message: "Something is being undone. Copy the folder in once that's done.")
            }
            _ = try await self.ask("import.folder", ["path": path], as: Empty.self)
        }
        importing.copyIn = { [weak self] found in
            guard let self else { throw RPCError(code: 0, message: "The engine isn't running.") }
            return try await self.copyFolderIn(found)
        }
        importing.lookAtCopying = { [weak self] batch in
            try await Self.ask(
                self, "queue.copied", batch.map { ["batch_id": $0 as Any] } ?? [:], as: CopiedIn.self)
        }
        for page in [whatsNew, find] {
            page.ask = { [weak self] seeds, count, shuffle, name, exclude in
                guard let self else { throw CancellationError() }
                return try await self.suggest(
                    seeds, count, shuffle, name, exclude: exclude + self.notSuggested.ids
                ).without(self.notSuggested.ids)
            }
        }
        // The same kind of page, asked another way: the engine starts from the owner's
        // songs itself, so the starting points aren't sent.
        remixes.ask = { [weak self] _, count, shuffle, name, exclude in
            guard let self, let connection = self.engine?.connection else {
                throw RPCError(code: 0, message: "The engine isn't running.")
            }
            var params: [String: Any] = ["count": count, "shuffle": shuffle, "token": name]
            let exclude = exclude + self.notSuggested.ids
            if !exclude.isEmpty { params["exclude"] = exclude }
            return try await connection.call("discover.remixes", params, as: DiscoverAnswer.self)
                .without(self.notSuggested.ids)
        }
        film.onPlace = { [weak self] seconds, length, full in
            guard let self, let id = self.watchingFilm else { return false }
            self.noteFinished(id, at: seconds, of: length)
            // In full (a pause, the end, the film shut): how far it got, by the episode's own id
            // when it's an episode (the orange tick). In passing, once a minute (`foldPlaceNow`).
            if full {
                let part = self.episodeNow.flatMap { $0.series.id == id ? $0.episodeId : nil } ?? id
                var noted = self.begun
                noted.noted(part, at: seconds, of: length)
                if noted != self.begun {
                    self.begun = noted
                    self.keepBegun()
                }
            }
            // Not onto another episode of it: a sync may have brought one watched later elsewhere.
            guard let entry = self.history.entries.first(where: { $0.id == id }),
                entry.episodeId == self.episodeNow?.episodeId
            else { return true }
            // Every ten seconds while it plays: only the small note (2026-12-23). In full: the history.
            self.notePlaceNow(
                PlaceNow(profile: self.profiles.currentId, id: id, episodeId: entry.episodeId, seconds: seconds,
                         length: length))  // fmt: skip
            if full { self.foldPlaceNow(tick: false) }
            return true
        }
        // Played on after a pause: from the newer place, when another device has gone on with the
        // same film or episode meanwhile (2026-12-23).
        film.onPlayingOn = { [weak self] time, since in
            guard let self, let id = self.watchingFilm,
                let entry = self.history.entries.first(where: { $0.id == id }),
                entry.episodeId == self.episodeNow?.episodeId
            else { return nil }
            return FilmPositions.elsewhere(entry, playedTo: time, pausedAt: since)
        }
        film.onEnded = { [weak self] in self?.filmEnded() }
        // Play, on the last picture where the moon left it: the owner is there, and it ends as it would have.
        film.onPlayAtEnd = { [weak self] in
            guard let self, !self.askingStillWatching else { return false }
            self.ownerIsHere()
            self.filmEnded()
            return true
        }
        film.onGoneBack = { [weak self] in self?.goneBackFromTheEnd() }
        film.onLost = { [weak self] words in self?.giveUp(words) }
        film.onTracks = { [weak self] in self?.lookForSubtitles() }
        film.subtitleText = { [weak self] choice in
            guard let self else { throw CancellationError() }
            let names = PluginSubtitles.names(of: choice.language)
            return try await self.ask(
                "addon.subtitle_text", ["addon_id": choice.addonId, "url": choice.url, "languages": names],
                as: PluginSubtitles.Words.self
            ).text
        }
        let tick = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.notePlace()
                // What's playing, noted in passing, goes into the history once a minute (2026-12-23).
                if self.placeNow != nil, Date().timeIntervalSince(self.placeFoldedAt) >= 55 { self.foldPlaceNow() }
                // While a film plays only its place changes, every ten seconds: once a minute is
                // enough for the other devices, and within ten seconds of a pause or its end
                // (2026-12-23: each time is a megabyte written, on the disk the film may be on).
                if self.film.isOpen, !self.film.paused, self.film.time > 0,
                    Date().timeIntervalSince(self.watchingGivenAt) < 55
                {
                    return
                }
                // The open profile's watching, given again if it has changed.
                Task { await self.giveWatching(all: false) }
            }
        }
        tick.tolerance = 2  // macOS may put it together with other work, which wakes the Mac less
        let hourly = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.readAgain() }
        }
        hourly.tolerance = 60
        player.playerPageOpen = { [weak self] in
            self?.playerPageShowing == true || self?.pictureFullScreen == true
        }
        player.onTrackChange = { [weak self] track in
            guard let self else { return }
            // A video played as itself (a channel's, or one found) has been watched.
            if let track, let id = track.videoId, self.exactVideos.contains(id),
                !self.passing.contains(id)
            {
                self.watching(
                    WatchHistory.Entry(
                        id: id, kind: .video, name: track.title, detail: track.artist,
                        picture: track.artUrl, channelId: self.videoChannels[id],
                        length: track.durationS ?? 0))
            }
            // The song before has been played: from the YouTube Queue, it's Played Already. Not one
            // that a trailer plays over, or Sync by Tapping: it comes back.
            if self.player.trailer == nil, !self.player.isLent {
                if let before = self.lastTrack, before != track { self.playedFromQueue(before) }
                self.lastTrack = track
            }
            // Put back from last time: a song from the service has its lyrics looked up when it's
            // played (`Player.putBack`: nothing is looked up until then).
            if self.player.isPutBack, track?.videoId != nil { return }
            self.showLyrics(for: track)
        }
        player.onTick = { [weak self] time in
            guard let self else { return }
            // A music video that isn't as long as the song isn't the song second for
            // second, so the song's timed lyrics are shown without a line lit up;
            // lyrics timed to the video itself are lit.
            let videoId = player.video?.source.videoId
            let inTime = player.lyricsInTime || (videoId != nil && lyrics.forVideo == videoId)
            if lyrics.timed != inTime { lyrics.timed = inTime }
            lyrics.follow(time)
        }
        player.onVideoChange = { [weak self] showing in self?.showLyrics(forVideo: showing) }
        player.onFinished = { [weak self] track in
            self?.notePlace(ended: true)
            self?.countPlay(of: track)
        }
        // Played as a video before, and as a song now, by the same id: it's a song (2026-12-29: it stayed a
        // video until the app was opened again, in Home's Continue Watching and begun part way).
        player.onSongsAsked = { [weak self] songs in self?.exactVideos.subtract(songs.compactMap(\.videoId)) }
        // Music put on while a film was still being found or joined: the film doesn't open over it
        // (2026-12-30, as a video played has done since the audits).
        player.onSongsPlayed = { [weak self] in
            if let self, !film.isOpen { letGoOfAsked() }
        }
        // The one that's on, played again: its lyrics are looked for again, as the panel says.
        player.onPlayedAgain = { [weak self] in self?.askForLyricsAgain() }
        player.placeLeft = { [weak self] track in self?.placeLeft(of: track) ?? 0 }
        // The last song of the queue has been played too: Played Already (2026-12-28: it stayed in the
        // Queue until another song was played).
        player.onRanOut = { [weak self] track in self?.playedFromQueue(track) }
        // It was opened for the trailer: back to the page that was clicked.
        player.onTrailerOver = { [weak self] in
            guard let self else { return }
            if pictureFullScreen { setPictureFullScreen(false) }
            wantsBigPlayer = false
        }
        player.onQueueChange = { [weak self] in self?.keepQueueSoon() }
        let centre = NowPlayingCentre(model: self)
        nowPlayingCentre = centre
        player.onNowPlaying = { [weak self, weak centre] now, picture in
            guard let self, let now, let id = self.player.current?.videoId, self.apartVideos.contains(id)
            else {
                centre?.songIs(now, picture: picture)
                return
            }
            centre?.songIs(
                NowPlaying(
                    id: "apart", title: "Bear Media", length: now.length, place: now.place, playing: now.playing),
                picture: nil)
        }
        player.onListened = { [weak self] track, seconds in
            self?.countListening(of: track, seconds)
        }
        player.findStream = { [weak self] videoId, again in
            guard let connection = self?.engine?.connection else {
                throw RPCError(code: RPCError.closed, message: "The engine isn't running.")
            }
            let found = try await connection.call(
                "youtube.stream", ["video_id": videoId, "fresh": again], as: StreamAnswer.self)
            guard let url = URL(string: found.url) else {
                throw RPCError(code: 0, message: "The service's answer couldn't be read.")
            }
            return (url, found.httpHeaders, found.durationS, found.likes)
        }
        player.findVideo = { [weak self] track, again in
            guard let connection = self?.engine?.connection else {
                throw RPCError(code: RPCError.closed, message: "The engine isn't running.")
            }
            // A song with no artist to its name can't be told from others of its title.
            // (A video played as itself needs none: it's known by its id.)
            let exact = track.videoId.map { self?.exactVideos.contains($0) == true } ?? false
            guard let artist = track.artist ?? track.albumArtist ?? (exact ? "" : nil) else {
                // Not nil, which says the service has none: it wasn't asked (2026-12-28).
                throw RPCError(
                    code: 0, message: "There's no artist's name with this song to look for its video by.")
            }
            var asked: [String: Any] = ["title": track.title, "artist": artist, "fresh": again]
            if let id = track.videoId, self?.exactVideos.contains(id) == true {
                asked["video_id"] = id
            }
            // A library song's file says which version it is (a rip named "Song R" is a
            // remix, whatever its title says), so a remix never gets the original's video.
            if track.videoId == nil { asked["path"] = track.path }
            let found = try await connection.call("youtube.video", asked, as: VideoAnswer.self)
            return SongVideo(found)
        }
    }

    // MARK: starting and stopping

    /// As the app starts, whatever becomes of its window (`AppDelegate.begin`, 2026-12-24).
    func start() async {
        // Once: a window SwiftUI made anew (one closed for good while the bear was in the
        // menu bar) doesn't start the app again.
        guard !appStarted else { return }
        appStarted = true
        if inMenuBar { holdOffNap() }  // started at login: there may never be a window to put away
        Bench.mark("the app's own start")
        noteRecordsCopy()  // the day's copy, before anything of today's is written
        takeLeftPlace()  // where a film had got to when the app was last stopped hard
        followWatchlist()
        recountWatched()
        installSpaceBar()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Whatever the records are waiting to write goes now, before macOS stops
                // the app (`Records`): nothing is lost by the wait.
                self?.keepQueue()
                self?.film.noteBeforeQuitting()  // a film still open, as if it were shut
                self?.foldPlaceNow()  // where the film or video playing has got to
                self?.saver.flush(quitting: true)
                self?.stopEngine()
            }
        }
        // The Mac is put to sleep: it says so to every app first.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.macGoesToSleep() }
        }
        // Leaving macOS's full screen by its own means (the green button, the menu)
        // puts the video back in the page as well.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main
        ) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                self?.tookTheScreen = false
                self?.pictureFullScreen = false
                // Out of full screen on the way to the Dock (`minimise`): to the Dock now.
                if let window, window === self?.minimising {
                    self?.minimising = nil
                    window.miniaturize(nil)
                }
                // Out of full screen on the way to the menu bar (`closeWindow`): away now.
                if let window, window === self?.puttingAway {
                    self?.puttingAway = nil
                    self?.putWindowAway(window)
                }
                if window === self?.window { self?.takeCloseButton() }
            }
        }
        // The app's window comes forward: its red button is the app's again (macOS may have
        // made it anew), and one brought back from the menu bar by macOS's own reopening
        // (not the bear's menu) brings the Dock's icon and the menus back with it.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let window, window === self.window else { return }
                self.takeCloseButton()
                if self.inMenuBar, self.puttingAway == nil, window.isVisible { self.backFromMenuBar() }
            }
        }
        // The window a film plays in is closed (its red button): the film stops with it,
        // and isn't left playing where nothing shows it.
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, self.film.isOpen, let window, window === self.film.surface.window else { return }
                self.closeFilm()
            }
        }
        // The window is going full screen (the green button, or a double click on a
        // film): if a picture has it, the top bar's strip is never to be seen. macOS
        // makes the strip's window a moment after this, so it's looked for from now
        // until full screen has settled.
        NotificationCenter.default.addObserver(
            forName: NSWindow.willEnterFullScreenNotification, object: nil, queue: .main
        ) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                self?.plainTitleBar(of: window, true)
                self?.watchForFullScreenTopBar()
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.willExitFullScreenNotification, object: nil, queue: .main
        ) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                self?.plainTitleBar(of: window, false)
                if let window, window === self?.puttingAway { self?.leavingFullScreen = true }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didEnterFullScreenNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tidyFullScreenTopBar() }
        }
        watchInternet()
        watchTheDay()
        channelNews = ChannelNews.load(from: channelNewsFile)
        await connect()
    }

    private func connect() async {
        phase = .starting
        guard let executable = EngineProcess.locate() else {
            phase = .failed(
                "Bear Media can't find its engine. Build the app again with "
                    + "scripts/build_app.sh from the project folder.")
            bearMayGo()
            return
        }
        // Another profile chosen while this engine was starting has one of its own (2026-12-24): this
        // one's failing isn't said over it, and its library isn't opened twice.
        var mine: EngineProcess?
        do {
            let engine = try EngineProcess(executable: executable, environment: engineEnvironment)
            mine = engine
            self.engine = engine
            // This engine is given all that's watched afresh, whatever the last one was given: after
            // one that stopped by itself, what it hadn't written yet (2026-12-23).
            (watchingGiven, watchingLook) = ([:], nil)
            stopping = false
            engine.connection.start(
                onNotification: { [weak self] method, params in
                    if method == "account.changed" {
                        let signedIn = params["signed_in"] as? Bool ?? false
                        let problem = params["problem"] as? String
                        Task { @MainActor in
                            self?.accountChanged(signedIn: signedIn, problem: problem)
                        }
                        return
                    }
                    if method == "settings.put_aside" {
                        let said = params["message"] as? String ?? ""
                        Task { @MainActor in self?.filePutAside(said) }
                        return
                    }
                    if method == "import.progress" {
                        let done = params["done"] as? Int ?? 0
                        let token = params["token"] as? String ?? ""
                        if token.hasPrefix(ImportRequest.readingToken) {
                            let total = params["of"] as? Int ?? 0
                            Task { @MainActor in self?.importing.reading(token, done: done, of: total) }
                            return
                        }
                        let found = ImportFound.told(in: params)
                        Task { @MainActor in self?.importing.progress(token, done: done, found: found) }
                        return
                    }
                    if method == "addon.answered" {
                        guard let part = AddonAnswered(params) else { return }
                        Task { @MainActor in self?.waysSaid(part.token) { $0.heard(part) } }
                        return
                    }
                    if method == "discover.progress" {
                        let page = params["token"] as? String
                        let (done, of) = (params["done"] as? Int ?? 0, params["of"] as? Int ?? 0)
                        let found = DiscoverPick.found(in: params)
                        Task { @MainActor in self?.discoverSaid(page, done: done, of: of, found: found) }
                        return
                    }
                    if method == "job.progress" || method == "job.finished" {
                        let said = IndexRebuild(heard: params)
                        let ended = method == "job.finished" ? IndexRebuild.ended(params) : nil
                        // The engine runs one such job at a time: a folder being copied in
                        // (Import Playlists, 2026-12-23), the index made again, or something
                        // undone (a run of Find Missing Lyrics, an Edit Details).
                        let went = method == "job.finished" ? UndoEnd(params) : nil
                        var folderEnd: ImportPage.FolderEnd?
                        if method == "job.finished" {
                            if params["ok"] as? Bool == true,
                                let summary = params["summary"] as? [String: Any],
                                let found = FolderCopy(summary: summary)
                            {
                                folderEnd = .read(found)
                            } else {
                                let why = params["error"] as? String
                                folderEnd = .failed(why ?? "The folder couldn't be read.")
                            }
                        }
                        Task { @MainActor in
                            guard let self else { return }
                            if self.rebuilding == nil, self.importing.folderIsWorking {
                                self.importing.folderSaid(said, ended: folderEnd)
                            } else if self.rebuilding == nil, self.isUndoing {
                                if let went { self.undoEnded(went) }
                            } else {
                                self.rebuildSaid(said, ended: ended)
                            }
                        }
                        return
                    }
                    Task { @MainActor in await self?.engineSaid(method) }
                },
                onClose: { [weak self, weak engine] in
                    Task { @MainActor in self?.engineClosed(engine) }
                })
            let hello = try await engine.connection.call(
                "engine.hello", ["client": "mac-app", "client_version": appVersion],
                as: Hello.self)
            guard self.engine === engine else { return }
            engineVersion = hello.engineVersion
            downloader.heard(version: hello.ytdlpVersion, before: hello.ytdlpBefore)
            Bench.mark("the engine answered")
        } catch {
            guard mine == nil || engine === mine else { return }
            phase = .failed("The engine didn't start: \(error.localizedDescription)")
            bearMayGo()
            return
        }
        if let root = libraryToOpen {
            await open(URL(fileURLWithPath: root))
        } else {
            phase = .needsLibrary
            bearMayGo()
        }
    }

    /// The library folder of the profile in use. A folder given when the app was
    /// started (`-libraryRoot <folder>`, a developer's check) comes before it.
    private var libraryToOpen: String? {
        let given = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        return given[Self.rootKey] as? String ?? profiles.current.libraryRoot
    }

    private func stopEngine() {
        rebuilding = nil
        importing.engineStopped()  // a folder being read won't say it's finished now
        undoEnded(nil)
        conversionNotes = FilmConversion.cutOff(conversionNotes)
        tellListeningNow()  // the last of a song's listening time, while there's an engine
        announcer.stop()  // nothing is shared once the engine has gone
        // Not known of the next one: it's given the profiles as its sharing comes on (2026-12-28).
        (sharing, deviceCode) = (nil, nil)
        stopping = true
        engine?.stop()
        engine = nil
    }

    private func engineClosed(_ closed: EngineProcess?) {
        guard !stopping, let closed, closed === engine else { return }
        engine = nil
        rebuilding = nil
        importing.engineStopped()
        undoEnded(nil)
        conversionNotes = FilmConversion.cutOff(conversionNotes)
        announcer.stop()
        (sharing, deviceCode) = (nil, nil)
        let detail = closed.lastErrors.split(whereSeparator: \.isNewline).last.map(String.init)
        let again = startEngineAgain() ? " Starting it again…" : ""
        phase = .failed("The engine stopped unexpectedly.\(again)" + (detail.map { "\n\($0)" } ?? ""))
        bearMayGo()
    }

    func retry() {
        Task { await startAfresh() }
    }

    /// The engine stopped, and started again. Films on their way are asked for again once it's open
    /// (`carryOnKeeps`): one still followed asked the new engine about a film it didn't know yet, and
    /// "That didn't work" was said of a download that was carrying on (2026-12-25).
    func startAfresh() async {
        stopFollowingKeeps()
        stopEngine()
        await connect()
    }

    /// What's added to the engine's environment: whose engine it is. (An unseen copy's shares on
    /// this computer only: `UnseenCopy`, 2026-12-24.)
    var engineEnvironment: [String: String] {
        ["MUSICORG_PROFILE": profiles.current.id].merging(UnseenCopy.engineEnvironment()) { $1 }
    }

    /// Update the Downloader (2026-12-24): `DownloaderUpdate`.
    let downloader = DownloaderUpdate()

    /// What the engine is at that starting it again would cut off, if anything.
    var engineWork: EngineWork? { EngineWork.allCases.first { isAt($0) } }

    /// What switching to another profile now would stop part way, in words, if anything.
    func stoppedBySwitching(to name: String) -> String? {
        EngineWork.allCases.lazy.filter { self.isAt($0) }.compactMap { $0.stoppedBySwitching(to: name) }.first
    }

    /// Asked first, when what was clicked would stop something part way: true to go ahead.
    func goesAhead(_ question: String, doing: String, button: String) -> Bool {
        guard let stopped = EngineWork.allCases.lazy.filter({ self.isAt($0) }).compactMap({ $0.stopped(by: doing) }).first
        else { return true }
        // (The unseen copy never puts a window of macOS's on the screen.)
        guard !Snapshot.isOn else {
            Bench.say("BENCH question: \(question) \(stopped)")
            return true
        }
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (question, stopped)
        alert.addButton(withTitle: "Not Now")
        alert.addButton(withTitle: button)
        NSApp.activate()  // (asked from the bear, with no window)
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Quit, by the app's own Quit or the bear's. (macOS's, as the Mac shuts down, isn't held up.)
    func quit() {
        guard goesAhead("Quit Bear Media now?", doing: "Quitting", button: "Quit Anyway") else { return }
        NSApp.terminate(nil)
    }

    private func isAt(_ work: EngineWork) -> Bool {
        switch work {
        case .film: film.isOpen
        case .index: rebuilding != nil
        case .folder: importing.folderIsWorking
        case .lyrics: if case .working = lyricsSearch { true } else { false }
        case .covers: if case .working = coverSearch { true } else { false }
        case .undone: isUndoing
        case .export: transfer?.working?.kind == "export"
        case .import: transfer?.working?.kind == "import"
        case .conversion: conversionNotes.values.contains { FilmConversion.isUnderWay($0) }
        case .move: !movingFiles.isEmpty
        case .browserSave: browserSaves.contains { $0.running }
        case .playlist: importing.isBusy
        case .season: !seasonFinding.isEmpty
        case .pastedList: pasting.underWay != nil
        case .stremio: stremio.isWorking
        }
    }

    // MARK: the library's index made again (2026-12-23)

    /// The index being made again, and how the last time ended (Settings → Downloads).
    private(set) var rebuilding: IndexRebuild?
    private(set) var rebuilt: String?

    /// Rebuild, in Settings, or on the page of a library that won't open for its index. Songs go on
    /// playing; the lists stay as they are until it's done, since until then the engine knows of
    /// fewer songs, or none (`reload`).
    func rebuildIndex() {
        guard rebuilding == nil, engine != nil else { return }
        // The engine does one long piece of work at a time, and the two would share its notes.
        guard !importing.folderIsWorking else {
            notice = "A folder of songs is being copied in (Import Playlists). Rebuild once it's done."
            return
        }
        guard !isUndoing else {
            notice = "Something is being undone. Rebuild once it's done."
            return
        }
        (rebuilding, rebuilt) = (IndexRebuild(), nil)
        Task {
            do {
                _ = try await ask("library.rebuild", [:], as: Empty.self)
            } catch {
                rebuilding = nil
                notice = error.localizedDescription
            }
        }
    }

    private func rebuildSaid(_ said: IndexRebuild, ended: (worked: Bool, words: String)?) {
        guard rebuilding != nil else { return }  // another long piece of the engine's work
        guard let ended else {
            rebuilding = said
            return
        }
        rebuilding = nil
        rebuilt = ended.worked ? ended.words : nil
        if !ended.worked { notice = ended.words }
        Task {
            if phase == .ready {
                await reload()
            } else if ended.worked, let root = libraryToOpen {
                await open(URL(fileURLWithPath: root))
            }
        }
    }

    /// The engine stopped, or the library didn't open: nothing syncs (`MenuBarSync.heading`).
    var syncingStopped: Bool {
        if case .failed = phase { return true }
        return false
    }

    /// With the window away in the menu bar, a stop is tried again by itself, less and less often
    /// (`MenuBarSync.retryWait`), until it works or the window is back (2026-12-01: an engine
    /// that stopped there left the devices without the Mac's watching for days, with nothing
    /// said). With the window showing, the owner has Try Again on the page.
    @ObservationIgnored private var awayRetry: Task<Void, Never>?
    private static let menuBarLog = Logger(subsystem: "org.musicorganizer.app", category: "menubar")
    private static let filmLog = Logger(subsystem: "org.musicorganizer.app", category: "film")
    private static let downloadLog = Logger(subsystem: "org.musicorganizer.app", category: "download")
    @ObservationIgnored private var awayRetries = 0

    private func phaseChanged() {
        if phase == .ready {
            awayRetries = 0
            awayRetry?.cancel()
            awayRetry = nil
            playOpenedWith()  // a film that started the app
        }
        retryWhileAway()
    }

    private func retryWhileAway() {
        guard inMenuBar, syncingStopped, awayRetry == nil else { return }
        let wait = MenuBarSync.retryWait(after: awayRetries)
        awayRetries += 1
        Self.menuBarLog.info("The window is away and syncing has stopped: trying again in \(Int(wait)) s")
        if Bench.isOn { Bench.say("BENCH menubar: syncing has stopped, trying again in \(Int(wait)) s") }
        awayRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.awayRetry = nil
            guard self.inMenuBar, self.syncingStopped, self.rebuilding == nil else { return }
            self.retry()
        }
    }

    // MARK: the internet back, and ⌘R (2026-12-23)

    /// Counts the times the internet has come back while the app was open. Lists that couldn't be
    /// had are asked for again by themselves, and so are film downloads that failed for want of it:
    /// until now a Finder opened with no internet said so until another list was chosen.
    private(set) var internetBack = 0
    @ObservationIgnored private var internet: NWPathMonitor?
    @ObservationIgnored private var online = BackOnline()

    private func watchInternet() {
        guard internet == nil else { return }
        let watch = NWPathMonitor()
        watch.pathUpdateHandler = { [weak self] path in
            let reachable = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.online.now(reachable) else { return }
                // A moment for the network to settle: names aren't answered in its first second.
                try? await Task.sleep(for: .seconds(3))
                self.internetIsBack()
            }
        }
        watch.start(queue: DispatchQueue(label: "org.musicorganizer.internet"))
        internet = watch
    }

    private func internetIsBack() {
        guard phase == .ready else { return }
        if Bench.isOn { Bench.say("BENCH internet: back") }
        internetBack += 1
        lyricsTiming.internetIsBack()
        askForLyricsAgain()
        for list in media.lists { list.internetIsBack() }
        Task { await media.load(self, again: true) }
        if !keptUnasked.isEmpty { lookForKeptAgain() }
        askForMissedPictures()
        PictureTurns.shared.askAgain()
        carryOnKeeps()
        readAgain()
    }

    /// File → Refresh (⌘R): the songs, as it always read, and what the page showing has from
    /// elsewhere. A list by its first page, which stays until the new one has come.
    private(set) var refreshAsked = 0
    private(set) var homeRefresh = 0
    /// ⌘R on the calendar: its General months are asked again.
    private(set) var calendarRefresh = 0

    /// Today, as the calendar files a day ("2026-12-23"), moved on by macOS's "the day has changed"
    /// (2026-12-23, the second audit: the app runs for weeks, and the calendar's ring round today
    /// and its month stayed where they were when it was first opened). That covers a changed clock
    /// and a woken Mac too.
    private(set) var dayNow = CalendarEntry.day(of: Date())

    private func watchTheDay() {
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                let day = CalendarEntry.day(of: Date())
                guard let self, self.dayNow != day else { return }
                self.dayNow = day
                // The new day's copy of the records: as they stand now, before its first change.
                self.noteRecordsCopy()
                Task { await self.giveRecordsCopy() }
                self.media.readAgainIfDue(self)
            }
        }
    }

    // MARK: the daily copy of the records (2026-12-23)

    /// Each profile's records as they stood when they were read, waiting to be given to the engine
    /// as the day's copy (`RecordsCopy`, `records.copy`): taken once a day, after the records are
    /// read and before the first change to them is written, and **kept until it's given**, so one
    /// the engine couldn't take yet is never taken again from records changed since (2026-12-23, a
    /// second reader). The engine dates a copy by the day it's given, so one from a day gone by
    /// goes unsaid.
    @ObservationIgnored private var recordsCopies: [String: (day: String, texts: [String: String])] = [:]
    /// The day each profile's copy was given, while the app runs (the profile's own setting says it
    /// only for the profile that was open then).
    @ObservationIgnored private var recordsGiven: [String: String] = [:]
    /// Counts the copies the engine has kept, so the page that lists the days reads them again.
    private(set) var recordsCopied = 0

    /// Takes the day's copy of the open profile's records, unless it was taken or given today.
    private func noteRecordsCopy() {
        let day = CalendarEntry.day(of: Date())
        let profile = profiles.currentId
        recordsCopies = recordsCopies.filter { $0.value.day == day }
        guard recordsCopies[profile] == nil, recordsGiven[profile] != day,
            UserDefaults.standard.string(forKey: RecordsCopy.dayKey) != day
        else { return }
        saver.flush()  // what's waiting to be written is part of the records as they stand
        let texts = RecordsCopy.texts()
        guard !texts.isEmpty, RecordsCopy.size(texts) <= RecordsCopy.most else { return }
        recordsCopies[profile] = (day, texts)
    }

    /// Gives the waiting copies to the engine. Once one is kept, or its day had a copy already, the
    /// day is noted. An engine from before has no `records.copy` (-32601): the copy is let go. One
    /// that couldn't be written waits for the next engine start or the next profile.
    private func giveRecordsCopy() async {
        guard let connection = engine?.connection else { return }
        let today = CalendarEntry.day(of: Date())
        for (profile, waiting) in recordsCopies {
            guard waiting.day == today else {
                recordsCopies[profile] = nil
                continue
            }
            do {
                _ = try await connection.call("records.copy", ["profile": profile, "records": waiting.texts])
                recordsCopies[profile] = nil
                recordsGiven[profile] = waiting.day
                recordsCopied += 1
                if profile == profiles.currentId { UserDefaults.standard.set(waiting.day, forKey: RecordsCopy.dayKey) }
            } catch let error as RPCError where error.code == -32601 {
                recordsCopies[profile] = nil
            } catch {
                Self.menuBarLog.info(
                    "The day's copy of the records wasn't kept yet: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The days the engine has a copy of this profile's records for, the newest first: Settings
    /// → Profile, What Was Watched, on Another Day. Nil when it couldn't be asked (2026-12-28: the
    /// page said no day had a copy).
    func recordsCopies() async -> [RecordsCopy.Copies.Day]? {
        (try? await ask("records.copies", ["profile": profiles.currentId], as: RecordsCopy.Copies.self))?.copies
    }

    /// One day's copy, as it was given.
    func recordsCopy(of day: String) async throws -> [String: String] {
        try await ask("records.read", ["profile": profiles.currentId, "day": day], as: RecordsCopy.Read.self).records
    }

    /// What a day's copy held, **added** to this profile's records by the sync's rules, never set in
    /// their place (the owner's yes, 2026-12-23): as an import adds an export's. The records are
    /// read again, and the paired devices are given them.
    func addRecords(from texts: [String: String]) async {
        saver.flush()  // a late write can't land on top of what's added
        RecordsCopy.add(texts)
        readRecords()
        followWatchlist()
        changedRecords()
        recountWatched()
        await giveWatching(all: false)
    }

    func refresh() {
        refreshAsked += 1
        PictureTurns.shared.askAgain()
    }

    func refresh(_ page: SidebarItem) {
        Task { await reload(asked: true) }
        if !media.unread.isEmpty { Task { await media.load(self, again: true) } }
        switch page {
        case .videoFinder: media.channels.askAgain()
        case .movieFinder: media.films.askAgain()
        case .seriesFinder: media.series.askAgain()
        case .animeFinder: media.anime.askAgain()
        case .adultFinder: media.adult.askAgain()
        case .home:
            homeRefresh += 1
            // Side by side (2026-12-28): the channels waited for every series to be read.
            Task { await readSeries(ownSeries, force: true) }
            Task { await readUploads(force: true) }
        case .watchlist, .calendar:
            if page == .calendar { calendarRefresh += 1 }
            Task { await readSeries(ownSeries, force: true) }
            if page == .calendar { Task { await readUploads(force: true) } }
        case .movies: Task { await lookAtKeptFilms() }
        case .channels, .adultVideos: keptArrived += 1  // their folders read again
        default: break
        }
    }

    /// The engine stopped by itself while the window shows: it's started again twice, after 2 and
    /// 10 seconds, and only then waits for Try Again (2026-12-23; put away in the menu bar it has
    /// started again by itself since 2026-12-01). Ten quiet minutes, and it has both tries again.
    @ObservationIgnored private var engineStops = 0
    @ObservationIgnored private var engineStoppedAt = Date.distantPast

    private func startEngineAgain() -> Bool {
        if Date().timeIntervalSince(engineStoppedAt) > 600 { engineStops = 0 }
        engineStoppedAt = Date()
        guard !inMenuBar, engineStops < 2 else { return false }
        let wait = engineStops == 0 ? 2 : 10
        engineStops += 1
        Task {
            try? await Task.sleep(for: .seconds(wait))
            // Tried by hand meanwhile, or put away in the menu bar, which tries by itself.
            guard engine == nil, syncingStopped, !inMenuBar else { return }
            retry()
        }
        return true
    }

    /// Series read again where they're due (every six hours), and the calendar's videos where
    /// they're an hour old while the window shows: every hour, and when the window comes back
    /// from the menu bar (2026-12-01). The pages that read them are kept as they were left
    /// (`PageHost`), so their own reads ran once, and with the app open for days in the menu
    /// bar, New Episodes, "+N" and the calendar went days behind the devices.
    func readAgain() {
        guard phase == .ready else { return }
        // Home's rows look whether what they show is old, while there's a window to see them in.
        if !inMenuBar { readAgainRound += 1 }
        if Bench.isOn { Bench.say("BENCH menubar: reading again, \(ownSeries.count) series, videos \(!inMenuBar)") }
        Task {
            await readSeries(ownSeries)
            if !inMenuBar { await readUploads() }
        }
        nameUnknownWatched()
    }

    // MARK: the library

    /// A first start with no library at all (a Mac that has never had one): a library is
    /// made in the Mac's Music folder, "Bear Media" (or "Bear Media 2" where that name is
    /// taken by a folder that isn't one), and opened. For one profile of several, in a new folder
    /// of its own name (2026-12-28).
    func makeLibrary() {
        guard !isMakingLibrary, let music = Self.musicFolder, let connection = engine?.connection else { return }
        isMakingLibrary = true
        let profile = profiles.current
        let only = profiles.others.isEmpty
        let roots = profiles.newLibraryRoots(in: music)
        Task {
            defer { isMakingLibrary = false }
            for root in roots {
                let there = FileManager.default.fileExists(atPath: root)
                // One left there from before is opened again, unless it may be another profile's music.
                let isLibrary = only && FileManager.default.fileExists(atPath: root + "/.musicorg")
                if there && !isLibrary { continue }
                do {
                    _ = try await connection.call("library.init", ["root": root])
                } catch {
                    if profiles.currentId == profile.id { notice = error.localizedDescription }
                    return
                }
                let taken = profiles.libraryMade(at: root, for: profile.id, insteadOf: profile.libraryRoot)
                saveProfiles()
                guard taken, profiles.currentId == profile.id else { return }  // another was opened meanwhile
                player.stop()
                tellListeningForGood()
                retry()  // an engine serves one library: a new one is started for it
                return
            }
            notice = "There's no free name for a new library in your Music folder. Choose a folder instead."
        }
    }

    /// One is being made: a second click made another beside it (2026-12-28).
    private(set) var isMakingLibrary = false
    var makeLibraryWords: String { isMakingLibrary ? "Making a New Library…" : "Make a New Library" }

    func chooseLibrary() {
        guard goesAhead("Choose another library now?", doing: "Opening another library", button: "Choose Anyway")
        else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose your Bear Media library folder (the one with Music inside)."
        panel.prompt = "Open Library"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        useLibrary(url.path)
    }

    /// The profile in use has its library at `folder` from now on: one just chosen, or, when that won't
    /// open, the one before it again (`ProfileList.folderThatOpened`, 2026-12-24: the page for a wrong
    /// folder didn't say where the right one was, and the app opened the wrong one again the next time).
    func useLibrary(_ folder: String) {
        if let owner = profiles.owner(of: folder, besides: profiles.currentId) {
            notice = ProfileList.Problem.sameFolder(owner.name).localizedDescription
            return
        }
        profiles.setCurrentLibrary(folder, isNew: profiles.isStillToBeMade)
        saveProfiles()
        player.stop()
        tellListeningForGood()
        importing.reset()  // what was read and found was the other library's
        forgetTransfer()
        (libraryWarnings, setAsideRoom) = ([], nil)  // and so were these
        forgetRuns()
        retry()  // an engine serves one library, so a new choice starts a new engine
    }

    // MARK: The YouTube Queue

    /// The Queue button (YouTube Music, What's New, Find): the song joins the YouTube
    /// Queue and plays after the song that's playing (straight away, if nothing is).
    /// Pressed again, it comes back out of both.
    func toggleQueued(_ result: SearchResult) {
        if isQueued(result) {
            removeFromYouTubeQueue(result)
        } else {
            youtubeQueue.append(result)
            saveYouTubeQueue()
            player.queueNext([result.track])
        }
    }

    func isQueued(_ result: SearchResult) -> Bool {
        youtubeQueue.contains { $0.videoId == result.videoId }
    }

    /// Songs from the YouTube Queue that have been played, newest first (Played Already).
    private(set) var youtubePlayed: [SearchResult] = AppModel.savedResults(AppModel.youtubePlayedKey)
    private static let youtubePlayedKey = "youtubeQueuePlayed"
    private static let mostPlayedKept = 300

    /// A song from the YouTube Queue has been played (the player moved on from it): it
    /// leaves the queue for Played Already.
    private func playedFromQueue(_ track: Track) {
        guard let videoId = track.videoId,
            let result = youtubeQueue.first(where: { $0.videoId == videoId })
        else { return }
        youtubeQueue.removeAll { $0.videoId == videoId }
        saveYouTubeQueue()
        youtubePlayed.removeAll { $0.videoId == videoId }
        youtubePlayed.insert(result, at: 0)
        if youtubePlayed.count > Self.mostPlayedKept {
            youtubePlayed.removeLast(youtubePlayed.count - Self.mostPlayedKept)
        }
        saveResults(youtubePlayed, Self.youtubePlayedKey)
    }

    func clearPlayedFromQueue() {
        youtubePlayed = []
        saveResults([], Self.youtubePlayedKey)
    }

    private static func savedResults(_ key: String) -> [SearchResult] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SearchResult].self, from: data)) ?? []
    }

    private func saveResults(_ results: [SearchResult], _ key: String) {
        if results.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(results) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// Ask the engine something for a page that keeps its own answers.
    func ask<T: Decodable>(_ method: String, _ params: [String: Any], as type: T.Type) async throws -> T {
        guard let connection = engine?.connection else {
            throw RPCError(code: RPCError.closed, message: "The engine isn't running.")
        }
        let answer = try await connection.call(method, params, as: type)
        if let said = (answer as? SaysWhoAnswered)?.asked {
            heard(said)
        } else if method == "addon.catalog", let id = params["addon_id"] as? String {
            heard([PluginAsked(addonId: id, answered: true)])
        }
        return answer
    }

    /// When each plugin last answered (Settings → Plugins names one gone quiet: 2026-12-25).
    private(set) var pluginAnswers = PluginAnswers.saved()

    private func heard(_ asked: [PluginAsked]) {
        guard media.loaded else { return }
        let ids = Set(media.addons.filter { !$0.isAdult }.map(\.id))
        var answers = pluginAnswers
        answers.keep(only: ids)
        answers.heard(asked.filter { ids.contains($0.addonId) }, at: Date())
        guard answers != pluginAnswers else { return }
        pluginAnswers = answers
        saver.save(PluginAnswers.key) { [answers] in answers.save() }
    }

    // MARK: channels' pictures

    /// A channel's picture couldn't be had (the address its list gave has gone): the
    /// channel is asked for as it is now, and its picture remembered. One channel at a
    /// time, the one asked for last first (it's the one on screen now), each once in a
    /// run of the app; every asking takes its turn at the engine's one gate.
    func wantPicture(of channelId: String) {
        guard picturesAsked.insert(channelId).inserted else { return }
        picturesWanted.append(channelId)
        guard !findingPictures else { return }
        findingPictures = true
        Task {
            while let next = picturesWanted.popLast() {
                let page = try? await ask(
                    "channel.videos", ["channel_id": next, "limit": 1], as: ChannelPage.self)
                if page == nil { picturesMissed.insert(next) }  // no answer: asked again, once (below)
                rememberPicture(page?.thumbnail, of: next)
            }
            findingPictures = false
        }
    }

    /// The channels there was no answer for, asked for again: the internet is back (2026-12-24: an
    /// evening without it left their cards blank for as long as the app ran). Not each time a card is
    /// made: a channel that's gone for good never answers.
    private func askForMissedPictures() {
        let missed = picturesMissed
        picturesMissed = []
        picturesAsked.subtract(missed)
        for id in missed { wantPicture(of: id) }
    }

    /// A channel's picture as it is today, come by while reading the channel.
    func rememberPicture(_ address: String?, of channelId: String) {
        guard let address, channelPictures.address(for: channelId) != address else { return }
        channelPictures.remember(address, for: channelId)
        channelPictures.save()
    }

    /// Open File… (Videos → Movies/Series): a video file from anywhere on this Mac, as a plain file.
    func playFile(_ file: URL) {
        // One in the 18+ folder leaves nothing behind however it's opened, as on its own page.
        let apart = KeptPlace.of(file, movies: moviesFolder, videos: videosFolder) == .adult
        if let why = OpenWith.whyNot(in: profiles.current, adult: apart) {
            info = Info(title: "Not in This Profile", text: why)
            return
        }
        if film.isOpen { closeFilm() }  // whose torrent, or Play All, is left as its ✕ leaves it
        playFilm(file, title: file.deletingPathExtension().lastPathComponent, remembering: !apart)
    }

    /// A film macOS handed over to play (`AppDelegate`), till it's played (`OpenWith`).
    @ObservationIgnored private var openWith = OpenWith()
    @ObservationIgnored private var openingWith: Task<Void, Never>?

    /// Open With → Bear Media, or a film dropped on the app's icon (2026-12-25).
    func openFiles(_ files: [URL]) {
        openWith.given(files)
        playOpenedWith()
    }

    /// Played once it can be: looked at five times a second while the window is still coming, and again
    /// when the library opens.
    private func playOpenedWith() {
        guard openWith.waiting != nil, openingWith == nil else { return }
        openingWith = Task {
            defer { openingWith = nil }
            // Where the Movies folder is, for `playFile`: read as the library opens, and maybe not yet.
            if phase == .ready, engineSettings == nil {
                engineSettings = try? await ask("settings.get", [:], as: EngineSettings.self)
            }
            while phase == .ready, openWith.waiting != nil {
                let seen = !underLoadingScreen && !inMenuBar && window?.isVisible == true
                if let file = openWith.take(ready: true, seen: seen) { return playFile(file) }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    /// Play a film or a video file in the film player. The music stops for it.
    /// `remembering` false: not even where it was got to is kept (2026-10-17: a film from
    /// the Finder for adults, or Videos → 18+). `asked`: which asking it opens for (`play`); none for
    /// a file opened by itself, which nothing here knows the title of.
    func playFilm(_ address: URL, title: String, key: String? = nil, remembering: Bool = true, asked: Int? = nil) {
        if player.isGoing { player.toggle() }
        let (to, now) = (turn.film(asked), Date())
        // Where it was left, whichever way it was played: as it is now, before it's watched now.
        let left = to?.entry.flatMap {
            history.left($0.id, episode: to?.episode?.episodeId, begun: begun, finished: finished)
        }
        // The next episode, started by itself, starts at its beginning: where it was
        // left another time isn't where anyone expects it to carry on from. Otherwise a
        // film this way to play hasn't been opened by before starts where it was left
        // another way (an import from Stremio brings only where, not how); and one it has
        // been opened by starts there or where the history has it, whichever was later.
        // Another way to play what couldn't be played goes on from where that one was (`FilmOpening`).
        let opening = turn.opening(asked, left: left, now: now)
        film.open(
            address, title: title, key: key, fromStart: opening.afresh,
            otherwiseAt: opening.afresh || !remembering ? nil : opening.reached ?? left,
            remembering: remembering,
            sameSeries: episodeNow != nil && episodeNow?.series.id == to?.episode?.series.id)
        // A film opened: one that didn't start before it is over with. Its start is watched
        // by `watchStart`, for one from the web or a torrent.
        (stuck, startingSince, startingWaited) = (nil, nil, 0)
        // From here on it's this one that's playing (the one before was noted as itself as it shut). An
        // episode leads on to the next; a film, or a file opened by itself, to nothing.
        turn.opens(asked)
        letGoOfAsked()  // nor is anything else that was asked for wanted now
        // Remembered as watched now that it's open, and not as Play was pressed (2026-12-24): an episode
        // let go of while its torrent was being joined, or that couldn't be joined, had taken the place
        // of the one that was left part way, here and on the paired devices.
        if let to, var entry = to.entry {
            // With the way it's played, so Home's Continue Watching can play it again.
            (entry.stream, entry.playName) = (to.stream, to.title)
            (entry.episodeId, entry.source) = (to.episode?.episodeId, to.episode?.played.addonId)
            // Watched now: one played again from Continue Watching came with the time it was last
            // watched, and a sync, which goes by that time, put it back behind the others (2026-10-18).
            entry.at = now
            // Where it got to is the history's own to say (`WatchHistory.watched`): it came with where
            // it was when it was clicked, and it may have played on since, another way.
            (entry.seconds, entry.length) = (0, 0)
            watching(entry, over: left?.seconds == 0)
        }
        askingStillWatching = false
        filmApart = !remembering
        filmsOpened += 1
        filmOpenedAt = Date()
        lookForNextEpisode()
        tidyFullScreenTopBar()
    }

    /// The film or the episode playing (`id`, as the history knows it) has got to
    /// `seconds` of `length`: past nine tenths, it's been watched (`Finished`). Nothing
    /// from the Finder kept apart is remembered.
    private func noteFinished(_ id: String, at seconds: Double, of length: Double) {
        if let now = episodeNow {
            guard !now.apart, now.series.id == id else { return }
            guard finished.played(now.episodeId, to: seconds, of: length) else {
                if finished.playedAgain(now.episodeId, to: seconds, of: length, opened: filmOpenedAt) { keepFinished() }
                return
            }
            keepFinished()
            seriesProgress.finished(now.episodeId, of: id)
            keepProgress()
            recountWatched()
            // Whether the series is watched now goes by its latest episode: read it if it never has
            // been. Which are new goes by the last one watched: from its episodes in memory, or read.
            let series = now.series
            if seriesProgress.latest(of: id) == nil || seriesEpisodes[id] == nil {
                Task { await readSeries([series], force: true) }
            } else {
                relearnKept([series], always: true)
            }
        } else if finished.played(id, to: seconds, of: length) {
            keepFinished()
            recountWatched()
        } else if finished.playedAgain(id, to: seconds, of: length, opened: filmOpenedAt) {
            keepFinished()
        }
    }

    /// The episode after the one that's opened, once it's known to be out: what the
    /// player's Next Episode button plays (the owner, 2026-10-15). Nil for a film.
    private(set) var nextEpisode: MediaDetails.Video?
    /// The episode before the one that's opened: the player's Previous Episode (the owner,
    /// 2026-11-09, for every app: "A previous episode and after button").
    private(set) var previousEpisode: MediaDetails.Video?
    /// Another episode is on its way: Next Episode (or Previous Episode) was pressed, or this one has
    /// ended and the next follows by itself, and its ways to play are being looked for or its torrent
    /// joined. The film in the player stays until it opens (`FilmEnd`), or can't (`nothingComes`).
    private(set) var findingNextEpisode = false

    private func lookForNextEpisode() {
        (nextEpisode, previousEpisode) = (nil, nil)
        guard let now = episodeNow else { return }
        func take(_ episodes: [MediaDetails.Video], handsOn: Bool = true) async {
            guard episodeNow?.episodeId == now.episodeId else { return }
            if handsOn { turn.playing?.episode?.episodes = episodes }
            // In a child's profile, only of a series its ratings allow (2026-12-24).
            guard await ratingsAllow(now.series), episodeNow?.episodeId == now.episodeId else { return }
            nextEpisode = NextEpisode.after(now.episodeId, in: episodes, today: MediaDetails.Video.now())
            previousEpisode = NextEpisode.before(now.episodeId, in: episodes)
        }
        Task {
            // Handed over, they were taken in where they were read, or aren't to be: only those on this Mac,
            // or TMDB's in place of a plugin's that couldn't be asked (a series' page, 2026-12-28).
            if let episodes = now.episodes { return await take(episodes) }
            // As they were last read, at once (2026-12-28, as the video apps have it: with a slow plugin neither
            // button came until it had answered); asked only when those may be behind: none after this one in
            // them (never handed on then: they're asked for again at its end), or not read for a while.
            if !now.apart, let kept = NextEpisode.list(for: now.episodeId, kept: seriesEpisodes[now.series.id], here: nil) {
                let goesOn = NextEpisode.after(now.episodeId, in: kept, today: MediaDetails.Video.now()) != nil
                await take(kept, handsOn: goesOn)
                if goesOn, !seriesProgress.isDue(now.series.id, every: 6 * 3600) { return }
            }
            if let read = await readAndLearn(now) {
                await take(read)
            } else if let here = episodesHere(now) {
                await take(here, handsOn: false)
            }
        }
    }

    /// The episodes of the series that's playing, read now because they weren't handed over, and taken
    /// in: whoever gets them from here hands them on, and those handed over aren't taken in again. Nil when
    /// they can't be read, or none is listed.
    private func readAndLearn(_ now: EpisodeNow) async -> [MediaDetails.Video]? {
        let profile = profiles.currentId
        guard let read = await episodesToRead(now.series, apart: now.apart), profiles.currentId == profile
        else { return nil }
        if !now.apart { learn(now.series, episodes: read) }
        return read.isEmpty ? nil : read
    }

    /// What's known here of the episodes of the series that's playing, when they can't be read (2026-12-28: a
    /// downloaded episode opened from its card, or from Continue Watching, had no Next Episode without the
    /// internet, and the next one, here too, never followed it). Never handed on: they're asked for again at
    /// the next episode, so one that isn't here isn't passed over once the internet is back.
    private func episodesHere(_ now: EpisodeNow) -> [MediaDetails.Video]? {
        guard !now.apart else { return nil }
        let here = keptShelf.card(for: now.series).flatMap { $0.offline(keptTitles.title($0.key)) }
        return NextEpisode.list(for: now.episodeId, kept: seriesEpisodes[now.series.id], here: here?.videos)
    }

    /// The player's Next Episode button: the next episode, by the owner's rule for which
    /// of its ways to play (`NextEpisode`), as when one plays by itself. A click, so a
    /// torrent is joined whatever Settings → Player's switch says.
    func playNextEpisode() {
        guard let now = episodeNow, !findingNextEpisode else { return }
        findingNextEpisode = true
        let mine = turn.number
        Task {
            _ = await playEpisode(after: now, while: { self.turn.wants(mine) && self.isStillOpen(now) })
            if turn.wants(mine) { nothingComes() }  // none after it
        }
    }

    /// The player's Previous Episode: the episode before, by the same rule as Next Episode (the
    /// same quality from the same plugin, else the next in the list with it, else its page).
    func playPreviousEpisode() {
        guard let now = episodeNow, !findingNextEpisode else { return }
        findingNextEpisode = true
        let mine = turn.number
        Task {
            var episodes = now.episodes
            if episodes == nil { episodes = await readAndLearn(now) }
            if let known = episodes ?? episodesHere(now), let previous = NextEpisode.before(now.episodeId, in: known) {
                _ = await playEpisode(
                    previous, of: now.series, like: now.played, apart: now.apart, episodes: episodes,
                    while: { self.turn.wants(mine) && self.isStillOpen(now) })
            }
            if turn.wants(mine) { nothingComes() }  // none before it
        }
    }

    /// The episode is still the one in the film player: the owner hasn't shut it, or
    /// started something else, while the next one was looked for.
    private func isStillOpen(_ now: EpisodeNow) -> Bool {
        film.isOpen && episodeNow?.episodeId == now.episodeId
    }

    /// How many films have been opened: a torrent's "how is it going" stops asking when
    /// another film has been opened since, even one from the same torrent.
    @ObservationIgnored private var filmsOpened = 0
    /// When the film in the player was opened: one watched before then is being watched again.
    @ObservationIgnored private var filmOpenedAt = Date()

    // MARK: the next episode

    /// The episode of a series that's playing: enough to play the one after it.
    struct EpisodeNow {
        let series: MediaItem
        let episodeId: String
        /// The way the owner chose: the add-on and the quality the next one is to match.
        let played: NextEpisode.Played
        /// From the Finder that's kept apart: its add-ons are asked, and nothing of it
        /// is remembered.
        var apart = false
        /// The series' episodes, when its page had them. Asked for otherwise.
        var episodes: [MediaDetails.Video]?
    }

    /// A film played to its end. With Settings → Player's switch on, or Play All, and the film
    /// an episode of a series, the next episode is played (`NextEpisode` has the owner's rule
    /// for how): only at the very end (the owner, 2026-11-09: "It doesnt move automatically to
    /// the next episode before the film ends"; the closing credits were skipped earlier that
    /// day); before it, from 95%, Next Episode is offered, one click. Otherwise, or with nothing after it, the player shuts and the page
    /// it was opened from is back (the owner, 2026-10-15: "when a series finishes or a
    /// movie ends, it moves it back to the previous page. doesn't keep a black screen"),
    /// or for an episode its series' page, as the ✕ does (`leaveFilm`, 2026-10-18). One that ends with
    /// another on its way already (Next Episode pressed in its last seconds) stays on its last picture
    /// for it (2026-12-24). Which of these it is, is `FilmEnd`'s to say.
    private func filmEnded() {
        let now = episodeNow
        switch FilmEnd.of(
            coming: findingNextEpisode, next: now.map(goesOn) ?? false,
            moon: sleepTimer?.kind == .afterThisEpisode, asleep: asleep,
            // The next one waits for the owner's answer, over the last picture (`keepWatching`, `stopWatching`).
            asks: byThemselves.asks && nextEpisode != nil)
        {
        case .leaves: leaveFilm()
        case .stays: break
        case .sleeps: sleepTimerGoesOff()  // it pauses on its last picture
        case .asks: askingStillWatching = true
        case .goesOn: if let now { goOn(after: now) }
        }
    }

    /// The next episode, by itself. Counted once it has really started (`StillWatching.Row`).
    private func goOn(after now: EpisodeNow) {
        findingNextEpisode = true
        let mine = turn.number
        Task {
            _ = await playEpisode(
                after: now, start: .nextEpisode,
                // (Gone back from its end meanwhile, it's being watched again: the next one isn't played
                // over it, and is looked for again at its end.)
                while: { self.turn.wants(mine) && self.isStillOpen(now) && !self.asleep && self.film.ended })
            guard turn.wants(mine) else { return }  // it's on its way, or the owner has moved on
            // The moon went off while it was being looked for: it stays here. Else it was the last
            // episode out: back to its series' page.
            if asleep { findingNextEpisode = false } else { nothingComes() }
        }
    }

    /// The film was gone back into from its last picture (a key, the bar, Control Centre): the owner is
    /// there, watching it again. "Are you still watching?" goes, and is answered (2026-12-24).
    private func goneBackFromTheEnd() {
        askingStillWatching = false
        // Nor does the next one, coming by itself, open over it: it follows again at the end.
        if FilmEnd.letsGo(byItself: turn.asked?.byItself == true, cutOff: cutOff) { letGoOfAsked() }
        ownerIsHere()
    }

    /// The film in the player was a torrent's, and that was left for the next one's to be joined: nothing
    /// more of it comes. (Or it won't start: `giveUp` left it, and says so.)
    private var cutOff: Bool { turn.playing?.stream.kind == "torrent" && filmTorrent == nil }

    /// What was asked for can't be had: its torrent couldn't be joined, or there's no episode to go on
    /// to. Try Another Way's button is back; and an episode that has ended meanwhile, waiting on its last
    /// picture for the next, is left now, as at any episode's end (2026-12-24; `FilmEnd.after`).
    private func nothingComes() {
        let refused = stuck?.trying == true
        stuck?.trying = false
        letGoOfAsked()
        if FilmEnd.after(open: film.isOpen, ended: film.ended, stuck: stuck != nil, cutOff: cutOff) == .leaves {
            leaveFilm()
        } else if refused {
            lookForAnotherWay()  // Try Another Way's couldn't be joined: the button offered it again
        }
    }

    /// Episodes in a row that started by themselves, with nothing pressed in the player since:
    /// at `StillWatching.after`, the next one asks "Are you still watching?" first (the owner,
    /// 2026-11-09, for every app: "add are you still watching on all apps, after 3 episodes").
    @ObservationIgnored private var byThemselves = StillWatching.Row()
    var startedByThemselves: Int { byThemselves.count }
    /// "Are you still watching?" is over the last picture, waiting for the owner's answer.
    private(set) var askingStillWatching = false

    /// The film player's moon (`SleepTimer`, the owner's yes, 2026-12-23): in memory only, never
    /// remembered. It goes on over the next episode and Play All, and is off once the player shuts.
    private(set) var sleepTimer: SleepTimer?
    /// Its seconds left, whole, for the words beside the moon.
    private(set) var sleepLeft: Double?
    @ObservationIgnored private var sleepWatch: Task<Void, Never>?
    /// The moon has gone off and nothing has been pressed since: no episode or way starts by
    /// itself meanwhile (one whose ways were being asked for when it went off would have played).
    @ObservationIgnored private var asleep = false

    /// An episode is in the player: After This Episode is offered.
    var playingAnEpisode: Bool { episodeNow != nil }

    /// The moon's menu: a time chosen, or Off.
    func setSleepTimer(_ kind: SleepTimer.Kind?) {
        sleepWatch?.cancel()
        film.soften(1)
        asleep = false
        guard let kind else {
            (sleepTimer, sleepLeft) = (nil, nil)
            return
        }
        let timer = SleepTimer(kind)
        sleepTimer = timer
        if Bench.isOn { Bench.say("BENCH film: sleep timer \(kind)") }
        sleepWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.sleepTimer == timer else { return }
                self.lookAtSleepTimer(timer)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    /// Five times a second while it's on: the time left, the fade in its last five seconds, and
    /// the pause when it's up.
    private func lookAtSleepTimer(_ timer: SleepTimer) {
        guard film.isOpen else { return }
        let left = timer.left(time: film.time, length: film.weighedLength)
        let whole = left.map { max($0, 0).rounded(.up) }
        if whole != sleepLeft { sleepLeft = whole }
        if !film.paused { film.soften(SleepTimer.loudness(left: left)) }
        if timer.isDue(left: left) { sleepTimerGoesOff() }
    }

    /// Time's up: the film pauses where it is (its place noted, as at any pause), at the owner's
    /// sound level again for when it's played on, and the moon is off.
    private func sleepTimerGoesOff() {
        sleepWatch?.cancel()
        (sleepTimer, sleepLeft) = (nil, nil)
        pauseWithNobodyThere()
        film.soften(1)
        if Bench.isOn { Bench.say("BENCH film: the sleep timer went off, paused at \(Int(film.time)) s") }
    }

    /// The film pauses with nobody at it, and nothing follows it by itself until somebody is (`ownerIsHere`).
    private func pauseWithNobodyThere() {
        asleep = true
        // Nor does what was coming by itself, its torrent being joined.
        if turn.asked?.byItself == true {
            stuck?.trying = false
            letGoOfAsked()
        }
        film.pause()
    }

    /// The Mac is put to sleep with something playing: it pauses, as in every player, its place noted
    /// (2026-12-30: it went on by itself the moment the Mac woke, its sound with it, before anybody had
    /// so much as signed in; a film then played on unseen). Play goes on with it.
    private func macGoesToSleep() {
        if player.isGoing { player.toggle() }
        if film.isOpen { pauseWithNobodyThere() }
        if Bench.isOn { Bench.say("BENCH sleep: song or video playing: \(player.isGoing), film paused: \(film.paused)") }
    }

    /// A click or a key in the player: the owner is there, and the count starts again.
    func ownerIsHere() {
        if Bench.isOn { Bench.say("BENCH player: the owner is here") }
        byThemselves.ownerIsHere()
        asleep = false
    }

    /// "Are you still watching?" answered yes: the next episode, as Next Episode plays it.
    func keepWatching() {
        askingStillWatching = false
        byThemselves.ownerIsHere()
        playNextEpisode()
    }

    /// "Are you still watching?" answered no: the player shuts, as at any episode's end.
    func stopWatching() {
        askingStillWatching = false
        leaveFilm()
    }

    /// The next episode follows this one by itself: Settings → Player's switch, or Play All.
    private func goesOn(_ now: EpisodeNow) -> Bool {
        UserDefaults.standard.bool(forKey: NextEpisode.key) || playingAll.series == now.series.id
    }

    /// Play All (2026-11-09, as the tablet has it since 2026-11-07; the owner there: "next to
    /// download all, add a play all, which would play the whole series starting from 1+. And you
    /// can select the quality you want, just like download all"): the series whose episodes are
    /// played one after another, each by the next-episode rule in the quality chosen, whatever
    /// Settings' switch says, until the player is shut or something else is played (`PlayAll`).
    private(set) var playingAll = PlayAll()

    /// An episode's file on this Mac (Videos → Movies/Series), when it's there.
    func fileHere(of episode: MediaDetails.Video, in series: MediaItem) -> URL? {
        guard let here = keptShelf.card(for: series)?.file(season: episode.season, episode: episode.episode),
            FileManager.default.fileExists(atPath: here.file.url.path)
        else { return nil }
        return here.file.url
    }

    /// Play All's start: `first` from its beginning, from its file when it's on this Mac (2026-12-29: it was
    /// fetched again), else by `way`; the rest follow by themselves, each the same.
    func playAll(
        _ series: MediaItem, from first: MediaDetails.Video, by way: StreamsAnswer.Way?, episodes: [MediaDetails.Video]?
    ) {
        guard let stream = fileHere(of: first, in: series).map(MediaStream.file) ?? way?.stream else { return }
        if let old = filmTorrent, old.lowercased() != stream.infoHash?.lowercased() {
            (filmTorrent, filmStatus) = (nil, nil)
            Task { _ = try? await ask("torrent.stop", ["info_hash": old], as: Empty.self) }
        }
        let played = way.map { NextEpisode.Played(addonId: $0.addonId, quality: $0.stream.quality) }
        play(
            stream, title: first.name(in: series.name), watching: .watching(series, episode: first),
            episode: EpisodeNow(
                series: series, episodeId: first.id, played: played ?? lastPlayed(series), episodes: episodes),
            afresh: true, all: true)
    }

    /// Play the episode after `now`. False when there's none to play (after the last one
    /// out), or the owner has moved on meanwhile (`wanted` says, once its ways to play
    /// have been found, whether it's still to be played); true when it's playing, or its
    /// page is open for the owner to choose how.
    @discardableResult
    private func playEpisode(
        after now: EpisodeNow, start: StillWatching.Start = .byHand, while wanted: () -> Bool
    ) async -> Bool {
        var episodes = now.episodes
        if episodes == nil { episodes = await readAndLearn(now) }
        // After the last episode, or with the next one not out yet, nothing follows.
        guard let known = episodes ?? episodesHere(now),
            let next = NextEpisode.after(now.episodeId, in: known, today: MediaDetails.Video.now())
        else { return false }
        return await playEpisode(
            next, of: now.series, like: now.played, apart: now.apart, episodes: episodes, start: start, while: wanted)
    }

    /// Play this episode of a series by the owner's rule for which of its ways to play
    /// (`NextEpisode.way`: like the last one, `played`). False when the owner has moved on
    /// meanwhile (`wanted`); true when it's playing, or its page is open for the owner to
    /// choose how.
    private func playEpisode(
        _ next: MediaDetails.Video, of series: MediaItem, like played: NextEpisode.Played, apart: Bool,
        episodes: [MediaDetails.Video]?, afresh: Bool = true, start: StillWatching.Start = .byHand,
        while wanted: () -> Bool
    ) async -> Bool {
        // In a child's profile, a next episode is by its ratings as everything else is (2026-12-24).
        guard await ratingsAllow(series), wanted() else { return false }
        // On this Mac already (Videos → Movies/Series): played from its file, with no
        // plugin asked, so a downloaded season plays on without the internet.
        if !apart, let here = fileHere(of: next, in: series) {
            guard wanted() else { return false }
            if let old = filmTorrent {
                (filmTorrent, filmStatus) = (nil, nil)
                _ = try? await ask("torrent.stop", ["info_hash": old], as: Empty.self)
                guard wanted() else { return false }  // the player shut meanwhile
            }
            play(
                .file(here), title: next.name(in: series.name), watching: .watching(series, episode: next),
                episode: EpisodeNow(series: series, episodeId: next.id, played: played, episodes: episodes),
                afresh: afresh, start: start)
            return true
        }
        let found = try? await ask(
            "addon.streams", ["type": series.type, "id": next.id, "adult": apart], as: StreamsAnswer.self)
        // Only if it's still wanted: the owner may have shut the film, or started
        // something else, while the next one was looked for.
        guard wanted() else { return false }
        // No way of its own to go by (the last one was a file here, or was played on another device): in
        // the usual quality, at a click (2026-12-24, `UsualWay`). One that follows by itself never is:
        // Settings → Player's switch is for a way like the last one's.
        var (way, like) = (found.flatMap { NextEpisode.way(in: $0, like: played) }, played)
        let noneLikeIt = way == nil && turn.playing?.stream.isFile == true
        if played == Self.playedFromFile || noneLikeIt, !apart, start == .byHand, let usual = usualWay {
            (way, like) = (await wayAsUsual(in: found), usual)
            guard wanted() else { return false }
        }
        guard let way else {
            // Nobody could say: the one being watched goes on (`NextEpisode.staysPlaying`).
            let playing = start == .byHand && film.isOpen && !film.ended && stuck == nil
            if NextEpisode.staysPlaying(found, playing: playing) {
                film.say(SeasonDownload.noWay(for: next.name(in: series.name), playing: true, in: found))
                return true
            }
            // Not to be had the way the last one was played: the owner is asked, on
            // the episode's own page.
            if film.isOpen { closeFilm() }
            episodeToChoose = EpisodeAsk(series: series.id, episode: next.id)
            if !apart { open(series) }
            return true
        }
        // A torrent that isn't the next episode's too is left before the next is joined.
        if let old = filmTorrent, old.lowercased() != way.stream.infoHash?.lowercased() {
            (filmTorrent, filmStatus) = (nil, nil)
            _ = try? await ask("torrent.stop", ["info_hash": old], as: Empty.self)
            guard wanted() else { return false }  // the player shut meanwhile
        }
        play(
            way.stream, title: next.name(in: series.name),
            watching: apart ? nil : .watching(series, episode: next),
            episode: EpisodeNow(series: series, episodeId: next.id, played: like, apart: apart, episodes: episodes),
            afresh: afresh, start: start)
        return true
    }

    /// In macOS's full screen, a window's top bar is drawn by a small window of its own
    /// that sits across the top of the screen, under the menu bar. Taking the bar's
    /// buttons away (as is done for a film, and for a video given the
    /// whole screen) leaves that window there, an empty strip across the picture: the
    /// owner saw it from the first full-screen video on. Asking macOS to hide it with
    /// the menu bar (`presentationOptions`) is ignored when asked from here (tried and
    /// seen on screen, 2026-10-07). So while a picture has the screen, what's in that
    /// window is hidden, and shown again afterwards.
    ///
    /// Not by making the window see-through, which is how it was done first: macOS makes
    /// it solid again a twentieth of a second after full screen is reached (measured
    /// 2026-10-12, with `MUSICORG_BENCH`'s `windows`), so the strip showed until it was
    /// asked for a second time, half a second later or more: the owner's "it disappears,
    /// but it shouldn't be there to begin with". What's in the window, macOS leaves as
    /// it's put; and with nothing in it the window draws nothing, having no colour of
    /// its own.
    func tidyFullScreenTopBar() {
        let hide = film.isOpen || pictureFullScreen
        for window in NSApp.windows
        where String(describing: type(of: window)).contains("ToolbarFullScreenWindow") {
            if window.contentView?.isHidden != hide { window.contentView?.isHidden = hide }
            // Hidden, it's still a window lying over the top of the picture: clicks go
            // through it, to the ✕ in the picture's top left corner.
            if window.ignoresMouseEvents != hide { window.ignoresMouseEvents = hide }
        }
        // The picture has gone (a film shut in full screen): the bar is the look's again.
        if !hide { plainTitleBar(of: plainTitled, false) }
    }

    /// The other place the strip came from, found on 2026-10-12 after the owner still saw
    /// it "for a second": the picture macOS shows while the window grows into full
    /// screen. macOS makes that picture itself, of where the window is going, before
    /// anything here is asked, and in the Warm Look it painted the title bar into it as
    /// a band of the window's colour across the top of the film (measured: the band was
    /// there in the Warm Look and not in the native one; `MUSICORG_BENCH`'s `windows`
    /// says what's across the top of that picture). Hiding the real strip can't reach a
    /// picture of it. What makes macOS paint the band is the Warm Look's see-through
    /// title bar (`WindowLook`), so while a picture has the screen the title bar is
    /// macOS's plain one from the moment full screen begins, which it leaves out of the
    /// picture; and it's the look's again when the picture goes, or full screen ends.
    private func plainTitleBar(of window: NSWindow?, _ plain: Bool) {
        guard Theme.current.look.seeThroughTitleBar, let window else { return }
        if plain {
            guard film.isOpen || pictureFullScreen, window.titlebarAppearsTransparent else { return }
            window.titlebarAppearsTransparent = false
            plainTitled = window
        } else if window === plainTitled {
            window.titlebarAppearsTransparent = true
            plainTitled = nil
        }
    }

    /// A window that's leaving full screen to be put in the Dock once it's out (`minimise`).
    @ObservationIgnored private weak var minimising: NSWindow?
    @ObservationIgnored private var appStarted = false

    /// A picture's yellow button in full screen (`FullScreenWindowButtons`): out of full
    /// screen, then into the Dock. macOS's own does nothing in full screen; the owner asked
    /// for one that minimises (2026-10-18).
    func minimise(_ window: NSWindow? = nil) {
        guard let window = window ?? mainWindow else { return }
        guard window.styleMask.contains(.fullScreen) else {
            window.miniaturize(nil)
            return
        }
        minimising = window
        // A picture that took the screen gives it back itself; asked twice, the window
        // would go back into full screen.
        let pictureGivesItBack = pictureFullScreen && tookTheScreen
        if pictureFullScreen { setPictureFullScreen(false) }
        if !pictureGivesItBack { window.toggleFullScreen(nil) }
    }

    /// A picture's red button in full screen: the window closes, as macOS's own red does (to
    /// the menu bar, with the bear there: `closeWindow`).
    func closeMainWindow() {
        closeWindow()
    }

    // MARK: the bear in the menu bar (2026-11-30)

    /// For the bench (`bear`, `nobear`): the loading screen over the page, as while the app
    /// gets ready, or taken away.
    func holdBearForBench(_ on: Bool) { showingBear = on }

    /// The app's own window (`MainWindowHook`), kept while it's put away in the menu bar.
    @ObservationIgnored weak var window: NSWindow?
    /// The window is put away and the bear is in the menu bar (`closeWindow`). From the first moment of
    /// a start at login, before there's a window, and if SwiftUI never makes one (2026-12-24: it was
    /// noted only as the window was put away, so without one nothing was tried again, and the window
    /// asked for first was hidden under the click).
    private(set) var inMenuBar = LoginStart.intoMenuBar
    /// Held while the window is away, so that macOS doesn't slow the app down as it does one
    /// with nothing showing (App Nap): a device's watching is taken and handed on at once. The
    /// Mac may still sleep.
    @ObservationIgnored private var awayActivity: NSObjectProtocol?
    /// Going out of full screen on the way to the menu bar (`didExitFullScreen` puts it away).
    @ObservationIgnored private weak var puttingAway: NSWindow?
    @ObservationIgnored private let redButton = ButtonTarget()

    /// Whether closing leaves the bear in the menu bar: Settings → Sync's switch, with the
    /// library shared (`MenuBarSync.staysWhenClosed`).
    var staysInMenuBar: Bool {
        MenuBarSync.staysWhenClosed(
            switchOn: UserDefaults.standard.object(forKey: MenuBarSync.key) as? Bool ?? true,
            sharing: sharingWanted)
    }

    /// The red button, ⌘W, ⌘Q and a picture's red button in full screen. With the bear in the
    /// menu bar the window is put away and the app keeps running, its engine sharing and the
    /// devices' watching taken in and handed on; without, the window closes and the app quits,
    /// as ever (`quitting`: ⌘Q, which quits whatever window is in front).
    ///
    /// Closed with `close()`, never `performClose`: that presses the red button, which is this
    /// (`takeCloseButton`), and until 2026-12-01 it pressed it again and again until the app
    /// crashed, whenever the bear wasn't to stay (the switch off, nothing shared, a new
    /// install). `close()` shuts it at once, and macOS's own quit after it writes what's waiting.
    /// (That comes by itself with the last window, but the browser's may be open still: 2026-12-28.)
    ///
    /// `first`: done once it's sure to go ahead (a film's own red button shuts the film).
    func closeWindow(quitting: Bool = false, first: () -> Void = {}) {
        guard staysInMenuBar, let window, NSApp.windows.contains(window) else {
            guard goesAhead("Quit Bear Media now?", doing: "Quitting", button: "Quit Anyway") else { return }
            first()
            if !quitting { (window ?? mainWindow)?.close() }
            NSApp.terminate(nil)
            return
        }
        first()
        guard !inMenuBar else { return }
        inMenuBar = true
        if Bench.isOn { Bench.say("BENCH menubar: closing to the menu bar") }
        // What's playing stops, as it did when closing quit.
        if player.isGoing { player.toggle() }
        closeFilm()  // open, or only asked for: none opens out of sight either
        if window.styleMask.contains(.fullScreen) {
            // Out of full screen first: put away there, it would leave an empty space.
            (puttingAway, leavingFullScreen) = (window, false)
            let pictureGivesItBack = pictureFullScreen && tookTheScreen
            if pictureFullScreen { setPictureFullScreen(false) }
            if !pictureGivesItBack { window.toggleFullScreen(nil) }
            lookItLeaves(window)
            return
        }
        if pictureFullScreen { setPictureFullScreen(false) }
        putWindowAway(window)
    }

    /// macOS has begun taking the window that's being put away out of full screen.
    @ObservationIgnored private var leavingFullScreen = false

    /// Whether macOS did begin (`MenuBarSync.leavingStep`, 2026-12-24): asked while it's still taking the
    /// window into full screen, it may pass it over, and the window was then never put away, and ⌘Q, ⌘W
    /// and the red button did nothing from then on.
    private func lookItLeaves(_ window: NSWindow, askedAgain: Bool = false) {
        DispatchQueue.main.asyncAfter(deadline: .now() + MenuBarSync.leavingCheckDelay) { [weak self, weak window] in
            guard let self, let window else { return }
            let stillFull = window === self.puttingAway && window.styleMask.contains(.fullScreen)
            switch MenuBarSync.leavingStep(
                stillFull: stillFull, leaving: self.leavingFullScreen, askedAgain: askedAgain)
            {
            case .wait: return
            case .askAgain:
                window.toggleFullScreen(nil)
                self.lookItLeaves(window, askedAgain: true)
            case .giveUp:
                self.puttingAway = nil
                self.backFromMenuBar()  // the window is still here: closing it works again
            }
        }
    }

    /// ⌘W: the window in front; the app's own goes by `closeWindow`.
    func closeKeyWindow() {
        if let front = NSApp.keyWindow, front !== window {
            front.performClose(nil)
        } else {
            closeWindow()
        }
    }

    /// Started by macOS at login (`LoginStart`, 2026-11-30): the window SwiftUI makes is
    /// unseen and lets clicks through from its first moment, and is put away as soon as it's on
    /// the screen, so there's only the bear; everything else starts as ever. Once only, and not
    /// one the owner has asked for before it was made (`MenuBarSync.putsNewWindowAway`).
    func startInMenuBar() {
        guard let window, MenuBarSync.putsNewWindowAway(doneAlready: startedInMenuBar, inMenuBar: inMenuBar)
        else { return }
        startedInMenuBar = true
        // Held as it goes, so that its becoming key meanwhile isn't taken for its coming back.
        puttingAway = window
        if !Snapshot.isOn {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            hiddenAtStart = true
        }
        putAwayOnceShown(window, tries: 100)
    }

    @ObservationIgnored private var startedInMenuBar = false
    @ObservationIgnored private var hiddenAtStart = false

    /// Every twentieth of a second until SwiftUI has put it on the screen (five seconds at
    /// most), so that it isn't shown after being put away. Once away it can be seen again.
    private func putAwayOnceShown(_ window: NSWindow, tries: Int) {
        // Brought back meanwhile (the bear's menu, the app opened again).
        guard inMenuBar else { return }
        guard window.isVisible || tries == 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak window] in
                guard let window else { return }
                self?.putAwayOnceShown(window, tries: tries - 1)
            }
            return
        }
        puttingAway = nil
        putWindowAway(window)
        seenAgain(window)
        if Bench.isOn { Bench.say("BENCH menubar: started at login, in the menu bar alone") }
    }

    /// The window hidden as the app started at login, made to be seen again (once away, or
    /// brought back first).
    private func seenAgain(_ window: NSWindow) {
        guard hiddenAtStart else { return }
        hiddenAtStart = false
        window.alphaValue = 1
        window.ignoresMouseEvents = false
    }

    private func putWindowAway(_ window: NSWindow) {
        window.orderOut(nil)
        if !Snapshot.isOn { NSApp.setActivationPolicy(.accessory) }
        holdOffNap()
        retryWhileAway()  // put away with syncing stopped
        // Pictures kept ready to show, up to 450 MB of them, with nothing to show them in: read
        // again as they're needed (2026-12-23). What's on the pages stays, as they were left.
        Pictures.forgetAll()
        Covers.shared.forgetAll()
    }

    private func holdOffNap() {
        guard awayActivity == nil else { return }
        awayActivity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Syncing with paired devices from the menu bar")
    }

    /// The window back from the menu bar (the bear's menu, the app opened again), as it was
    /// left. False when there's no window to bring back (SwiftUI closed it after all), for the
    /// caller to make one.
    @discardableResult
    func showWindow() -> Bool {
        puttingAway = nil
        guard let window, NSApp.windows.contains(window) else {
            backFromMenuBar()
            return false
        }
        if !Snapshot.isOn { NSApp.setActivationPolicy(.regular) }
        if window.isMiniaturized { window.deminiaturize(nil) }  // in the Dock (`openFiles`)
        seenAgain(window)  // asked for before the login start had put it away
        if Snapshot.isOn { window.orderFront(nil) } else { window.makeKeyAndOrderFront(nil) }
        backFromMenuBar()
        if !Snapshot.isOn {
            NSApp.activate(ignoringOtherApps: true)
            // Coming back from the menu bar, macOS can be a moment giving the app its menus.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.activate(ignoringOtherApps: true) }
        }
        return true
    }

    /// The window is showing again, however it came back (the bear's menu, or macOS's own
    /// reopening): the Dock's icon and the menus are back, and App Nap may come again.
    func backFromMenuBar() {
        guard inMenuBar else { return }
        inMenuBar = false
        if !Snapshot.isOn, NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if let awayActivity { ProcessInfo.processInfo.endActivity(awayActivity) }
        awayActivity = nil
        // The owner is here to press Try Again; and what's due is read for them to see.
        awayRetry?.cancel()
        awayRetry = nil
        tellNews()  // what waited for the window
        // Its page said it was being started again, and the window went away before it was.
        if syncingStopped, engine == nil { retry() }
        readAgain()
        Task { await refreshQueueStatus() }
        if Bench.isOn { Bench.say("BENCH menubar: the window is back") }
    }

    /// For the bench (`menubar`): where the window is, whether the engine answers and shares,
    /// and what ⌘W and ⌘Q are in the menus.
    func sayMenuBar() async {
        let status = try? await ask("sharing.status", [:], as: SharingStatus.self)
        let keys = (NSApp.mainMenu?.items ?? []).flatMap { menu in
            (menu.submenu?.items ?? []).filter { ["w", "q"].contains($0.keyEquivalent.lowercased()) }.map {
                "\(menu.title)/\($0.title) \($0.keyEquivalentModifierMask.contains(.option) ? "⌥" : "")⌘\($0.keyEquivalent)"
            }
        }
        Bench.say(
            "BENCH menubar: in the menu bar \(inMenuBar), window showing \(window?.isVisible == true), "
                + "stays when closed \(staysInMenuBar), engine answers \(status != nil), sharing \(status?.on == true), "
                + "App Nap held off \(awayActivity != nil), keys \(keys), started at login \(LoginStart.atLogin), "
                + "window seen \(window.map { $0.alphaValue > 0 && !hiddenAtStart } ?? false), ready \(phase == .ready && !showingBear)")
    }

    /// The window's red button closes through `closeWindow`. Taken again whenever the window
    /// comes forward or leaves full screen, since macOS may make its buttons anew.
    func takeCloseButton() {
        guard let button = window?.standardWindowButton(.closeButton) else { return }
        redButton.pressed = { [weak self] in self?.closeWindow() }
        button.target = redButton
        button.action = #selector(ButtonTarget.press(_:))
    }

    /// From the moment full screen begins until it has settled, the strip's window is
    /// looked for sixty times a second: macOS makes it part way through, out of sight,
    /// about half a second before it's shown, and says nothing when it does.
    private func watchForFullScreenTopBar() {
        fullScreenWatch?.invalidate()
        let until = Date().addingTimeInterval(4)
        let watch = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                self?.tidyFullScreenTopBar()
                if Date() > until { timer.invalidate() }
            }
        }
        // In every mode of the run loop: macOS's own animation runs in one of its own.
        RunLoop.main.add(watch, forMode: .common)
        fullScreenWatch = watch
        tidyFullScreenTopBar()
    }

    /// Play one of a film's streams: a web address or a torrent in the film player, a
    /// video by its id in the app's own player. `apart`: from the Finder for adults, where
    /// nothing of it is remembered, not even where it was got to. `item`: the film or series
    /// it's of, when its page says: its other ways to play are looked for if it doesn't start.
    /// `start`: who had it played, the owner unless it says so (`StillWatching`). `all`: Play All's first.
    func play(
        _ stream: MediaStream, title: String, watching entry: WatchHistory.Entry? = nil,
        episode: EpisodeNow? = nil, apart: Bool = false, item: MediaItem? = nil, afresh: Bool = false,
        start: StillWatching.Start = .byHand, all: Bool = false
    ) {
        let remembering = !(apart || episode?.apart == true)
        // The film player's (`FilmStart`): the way it's tried, in case it doesn't start.
        let filmed = stream.kind == "url" || stream.kind == "torrent"
        let what = episode?.episodeId ?? entry.map { $0.episodeId ?? $0.id } ?? item?.id ?? stream.key
        // All of what it is, in one, taken up when the film opens (a torrent's opens a moment later) and
        // by no other film (`FilmTurn`).
        let mine = turn.ask(
            FilmPlayed(
                stream: stream, title: title, entry: entry, episode: episode, apart: !remembering, item: item,
                byItself: start != .byHand),
            torrent: stream.kind == "torrent" ? stream.infoHash?.lowercased() : nil,
            way: filmed ? stream.key : nil, of: what, instead: filmed && stuck?.trying == true, afresh: afresh)
        // One being joined with a film still open is on its way (`FilmEnd`); any other opens at once.
        findingNextEpisode = stream.kind == "torrent" && film.isOpen
        if Bench.isOn { Bench.say("BENCH play: \(title)") }
        // Another series, a film, or an episode played by hand with none in the player: Play All is over.
        if all, let episode {
            playingAll.begins(episode.series.id)
        } else {
            playingAll.plays(episode?.series.id, over: episodeNow?.series.id)
        }
        // Played by the owner's hand, the count starts again.
        byThemselves.plays(start)
        askingStillWatching = false
        (movedOn, trying) = (0, nil)  // one started by itself says its own after (`moveOn`)
        // Something else played: a next episode being found from Home isn't wanted now.
        if startingEpisode != nil { cardClicked.letGo() }
        switch stream.kind {
        case "url":
            guard let url = stream.url.flatMap(URL.init(string:)) else {
                nothingComes()
                return
            }
            playFilm(url, title: title, remembering: remembering, asked: mine)
            // From the web: watched until it starts. (A file on this Mac opens at once.)
            if stream.isFile { byThemselves.started() } else { watchStart(torrent: false) }
        case "youtube":
            letGoOfAsked()  // the app's own player takes it
            if let id = stream.videoId {
                // From the Finder kept apart, nothing of it is remembered (2026-12-23: this way
                // to play was the one that went into Home's history).
                playVideos(
                    [SearchResult(videoId: id, title: title, artists: [])], startAt: 0, remember: remembering,
                    apart: !remembering)
            }
        case "torrent":
            guard let hash = stream.infoHash else {
                nothingComes()
                return
            }
            Task { await playTorrent(hash, stream, title: title, remembering: remembering, asked: mine) }
        default:
            notice = "This one can't be played in the app yet."
            nothingComes()
        }
    }

    /// Ask who has a film's torrents, as their trackers say, when its ways to play are shown
    /// (the owner, 2026-11-12: "the new Person(number) should be automatic when opening
    /// anything. not manual like the previous count we had"). Each torrent once in ten
    /// minutes (`SwarmBook`). Nothing is joined: the engine asks the trackers.
    func askWhoHas(_ ways: [MediaStream]) {
        var trackers: [String: [String]] = [:]  // each torrent's own, the same one once
        for way in ways where way.kind == "torrent" {
            guard let hash = way.infoHash?.lowercased() else { continue }
            var its = trackers[hash] ?? []
            for tracker in way.trackers where !its.contains(tracker) { its.append(tracker) }
            trackers[hash] = its
        }
        let asked = swarmBook.toAsk(Array(trackers.keys))
        guard !asked.isEmpty else { return }
        Task {
            do {
                let said = try await ask(
                    "torrent.scrape",
                    ["ways": asked.map { ["info_hash": $0, "trackers": trackers[$0] ?? []] as [String: Any] }],
                    as: TrackerCounts.self)
                swarmBook.heard(said.counts, asked: asked)
            } catch {
                swarmBook.failed(asked)  // asked again the next time they're shown
            }
        }
    }

    /// Seeders for a way to play, beside its person: what its trackers said, or while its
    /// film plays or is being downloaded, the larger of that and who the engine knows of
    /// (`Sharers.seeds`). Nil when neither says.
    func seeds(of stream: MediaStream) -> Int? {
        guard stream.kind == "torrent", let hash = stream.infoHash?.lowercased() else { return nil }
        return Sharers.seeds(asked: swarmBook.seeds(of: hash), live: liveStatus(of: hash))
    }

    /// Whether its trackers are being asked about a way to play just now.
    func isAskingWhoHas(_ stream: MediaStream) -> Bool {
        stream.infoHash.map { swarmBook.isAsking($0) } ?? false
    }

    /// How many of those connected really answered (`Sharers`), while the way's film plays or
    /// is being downloaded; nil otherwise (or when the engine doesn't say).
    func answered(of stream: MediaStream) -> Int? {
        guard stream.kind == "torrent", let hash = stream.infoHash?.lowercased() else { return nil }
        return liveStatus(of: hash)?.answered
    }

    /// The engine's own word on a torrent while its film plays or is being downloaded.
    private func liveStatus(of hash: String) -> TorrentStatus? {
        for keep in listedKeeps + adultKeeps where keep.infoHash == hash {
            if let keeping = filmKeeps[keep.slot], keeping.isKeeping, keeping.swarm != nil { return keeping }
        }
        if filmTorrent == hash, film.isOpen, let status = filmStatus, status.swarm != nil { return status }
        return nil
    }

    /// Join a torrent through the engine and play its film as it arrives. The engine is
    /// asked how it's going every two seconds, which also keeps the film open there.
    ///
    /// **Only while it's still wanted** (`asked`, the play it's for: 2026-12-24). Joining takes a
    /// second or more when libtorrent has to be started first, and the ✕ pressed meanwhile (another
    /// way starting by itself, say) shut the player only for the film to open it again.
    private func playTorrent(
        _ hash: String, _ stream: MediaStream, title: String, remembering: Bool, asked mine: Int
    ) async {
        var asked: [String: Any] = ["info_hash": hash, "trackers": stream.trackers]
        if let index = stream.fileIndex { asked["file_index"] = index }
        do {
            let playing = try await ask("torrent.play", asked, as: TorrentPlaying.self)
            guard turn.wants(mine) else {
                if Bench.isOn { Bench.say("BENCH film: joined, but not wanted any more") }
                leaveUnwanted(playing.infoHash)
                return
            }
            guard let url = URL(string: playing.url) else {
                nothingComes()
                return
            }
            // Remembered by the torrent and the file in it: its address here is new each time.
            playFilm(
                url, title: title,
                key: "torrent:\(playing.infoHash):\(stream.fileIndex.map(String.init) ?? "")",
                remembering: remembering, asked: mine)
            filmTorrent = playing.infoHash
            let opened = filmsOpened
            watchStart(torrent: true)
            while film.isOpen, filmTorrent == playing.infoHash, filmsOpened == opened {
                let said = try? await ask(
                    "torrent.status", ["info_hash": playing.infoHash], as: TorrentStatus.self)
                // Only while it's still this film's: an answer that comes after it was left
                // isn't the next one's (whether a film is starting goes by it: `FilmStart`).
                if filmTorrent == playing.infoHash, filmsOpened == opened { filmStatus = said }
                try? await Task.sleep(for: .seconds(2))
            }
        } catch {
            guard turn.wants(mine) else { return }  // nobody is waiting for it any more
            notice = error.localizedDescription
            nothingComes()
        }
    }

    /// A torrent joined after its film stopped being wanted: left again, unless the film in the
    /// player, or the one asked for since, is in it too (a season in one torrent).
    private func leaveUnwanted(_ hash: String) {
        let hash = hash.lowercased()
        guard turn.torrent != hash, filmTorrent?.lowercased() != hash else { return }
        Task {
            _ = try? await ask("torrent.stop", ["info_hash": hash], as: Empty.self)
            keepNextWaiting(of: hash)
        }
    }

    /// Until the film from the web or a torrent has started: once a second, is it worth waiting
    /// for (`FilmStart`)? When it isn't, or the player couldn't open it, it's let go of and the
    /// owner is told, with another way to play it (`giveUp`). Only before it has started: once
    /// it's playing, a part that hasn't come yet is waited for as long as the film is open.
    private func watchStart(torrent: Bool) {
        let mine = filmsOpened
        (startingSince, startingWaited) = (Date(), 0)
        Task {
            while isStarting(mine) {
                try? await Task.sleep(for: .seconds(1))
                guard isStarting(mine) else { break }
                startingWaited += 1
                if let problem = film.problem {
                    // A torrent the engine refused, its film not being one (2026-11-18): the
                    // player is told no a moment before the engine's why is next asked, so it's
                    // asked now, and the owner reads that, not the player's "couldn't be opened".
                    let refused = torrent ? await refusal(of: filmTorrent) : nil
                    guard isStarting(mine) else { break }
                    giveUp(refused ?? problem)
                    return
                }
                let verdict = torrent
                    ? FilmStart.verdict(torrent: filmStatus, waited: startingWaited)
                    : FilmStart.verdict(address: startingWaited)
                if case .stuck(let words) = verdict {
                    giveUp(words)
                    return
                }
            }
            guard filmsOpened == mine else { return }
            (startingSince, trying) = (nil, nil)
            // It has started (not shut, nor let go of): an episode started by itself counts now.
            if film.isOpen, stuck == nil { byThemselves.started() }
        }
    }

    /// Why the engine refused a film's torrent (`TorrentStatus.refused`), if it did: from what
    /// it last said, or else asked of it now.
    private func refusal(of hash: String?) async -> String? {
        if let refused = filmStatus?.refused { return refused }
        guard let hash else { return nil }
        return (try? await ask("torrent.status", ["info_hash": hash], as: TorrentStatus.self))?.refused
    }

    /// The film opened `mine`th is still in the player and hasn't started: it has no length
    /// yet, and hasn't begun to play (one from the web may play with no length).
    private func isStarting(_ mine: Int) -> Bool {
        film.isOpen && filmsOpened == mine && stuck == nil && film.duration == 0 && film.time == 0
    }

    /// The film won't start: the torrent is left, the player lets it go and says why, and
    /// another way to play it is looked for among its ways (`FilmStart.another`: the owner's
    /// rule for the next episode first, then any other), never one tried already.
    private func giveUp(_ words: String) {
        // Still starting (not one that had started and was then lost): only then does the next
        // way start by itself. One lost part way is the owner's to carry on with.
        let wasStarting = startingSince != nil
        turn.lost(begun: !wasStarting, at: film.time, when: film.stoppedAt ?? Date())
        leaveTorrent()
        film.giveUp(words)
        (startingSince, trying) = (nil, nil)
        stuck = Stuck(words: words)
        lookForAnotherWay(wasStarting ? words : nil)
    }

    /// Another way to play the film that won't start. `starts`: it starts by itself, the film having gone
    /// wrong with these words, if `FilmStart.startsAnother` has it so; nil: it's only offered.
    /// The player's Try Again asks with none, and `again`: a plugin that was slow is given its whole time.
    func lookForAnotherWay(_ starts: String? = nil, again: Bool = false) {
        let mine = filmsOpened
        stuck?.looking = true
        stuck?.another = nil
        stuck?.unsure = false
        // The episode, or the film, whose ways to play are asked for: the one in the player, whatever
        // has been asked for since (Next Episode's took its place here until 2026-12-24, and this film's
        // other way was then played, and marked watched, as that episode).
        let started = turn.playing
        let what = started?.episode?.series ?? started?.item ?? started?.entry?.item
            ?? started?.entry.flatMap { knownItem($0.id) }
        let id = started?.episode?.episodeId ?? started?.entry.map { $0.episodeId ?? $0.id } ?? started?.item?.id
        guard let started, let type = what?.type, let id else {
            stuck?.looking = false
            return
        }
        let like = NextEpisode.Played(addonId: started.episode?.played.addonId ?? "", quality: started.stream.quality)
        let tried = turn.tried.keys
        let mayBeUnread = !started.apart && type == "movie"
        Task {
            if again, mayBeUnread { await media.load(self, again: true) }
            // Asked as its page asks: of the plugins for adults only for one from the Finder
            // kept apart, and of the others for anything else.
            let ways = try? await ask(
                "addon.streams", ["type": type, "id": id, "adult": started.apart, "again": again],
                as: StreamsAnswer.self)
            // A torrent its trackers have just said nobody has all of goes after any other.
            let nobodyHas: (MediaStream) -> Bool = { [swarmBook] stream in
                stream.kind == "torrent" && stream.infoHash.flatMap { swarmBook.seeds(of: $0) } == 0
            }
            let another = ways.flatMap { FilmStart.another(in: $0, tried: tried, like: like, passOver: nobodyHas) }
            guard filmsOpened == mine, stuck != nil else { return }
            stuck?.another = another
            stuck?.unsure = ways?.someUnasked != false || (mayBeUnread && media.unread.contains("movie"))
            stuck?.looking = false
            // Without asking (Settings → Player, on as standard), unless it's from the Finder kept
            // apart, it had started, the trouble is this Mac's own (its internet included), five
            // have already, it was paused, the app is out of sight, the moon has gone off, or another
            // episode is on its way (Next Episode pressed since).
            if let another, let ways, let starts, !started.apart, Self.triesAnotherWayByItself, !isAway,
                !asleep, !findingNextEpisode,
                FilmStart.startsAnother(
                    starts, already: movedOn, online: online.reachable, paused: film.paused)
            {
                moveOn(another, left: FilmStart.ways(in: ways, tried: tried).count - 1)
            }
        }
    }

    /// Settings → Player's switch for the next way starting by itself (`FilmStart.byItselfKey`).
    private static var triesAnotherWayByItself: Bool {
        UserDefaults.standard.object(forKey: FilmStart.byItselfKey) as? Bool ?? true
    }

    /// The app is out of sight: its window put away, hidden, in the Dock or covered over. A film
    /// never starts by itself behind it. (Never in the unseen copy, whose window is never in front.)
    private var isAway: Bool {
        if Snapshot.isOn || Bench.isOn { return false }
        guard let window = film.surface.window ?? mainWindow else { return true }
        return NSApp.isHidden || !window.isVisible || window.isMiniaturized
            || !window.occlusionState.contains(.visible)
    }

    /// The next way to play starts by itself, after one that couldn't (the owner's yes, 2026-12-23).
    /// It isn't the owner pressing anything, so "Are you still watching?" counts on.
    private func moveOn(_ way: StreamsAnswer.Way, left: Int) {
        let row = movedOn + 1
        Self.filmLog.notice(
            "Film: couldn't play; another way starts by itself, \(row, privacy: .public) in a row")
        if Bench.isOn { Bench.say("BENCH film: another way starts by itself, \(row) in a row") }
        tryAnotherWay(start: .anotherWay)
        movedOn = row
        trying = FilmStart.trying(way, row: row, of: FilmStart.most(row: row, left: left))
    }

    /// The player's Try Again when its words say so (`FilmStart.triesTheSameAgain`): the way that didn't
    /// start, once more, this Mac's internet being what was wrong.
    func trySameWayAgain() {
        guard let started = turn.playing, let now = stuck, !now.trying else { return }
        stuck?.trying = true
        stuck?.sameAgain = true
        play(
            started.stream, title: started.title, watching: started.entry, episode: started.episode,
            apart: started.apart, item: started.item, start: .byHand)
    }

    /// The player's Try Another Way, after a film that didn't start: that way, as a click on
    /// Play beside it on the film's page would play it, but from where this one had got to, or at its
    /// beginning if this one was to start there (`FilmOpening`).
    func tryAnotherWay(start: StillWatching.Start = .byHand) {
        guard let started = turn.playing, let now = stuck, let way = now.another, !now.trying else { return }
        stuck?.trying = true
        stuck?.sameAgain = false
        let episode = started.episode.map {
            EpisodeNow(
                series: $0.series, episodeId: $0.episodeId,
                played: NextEpisode.Played(addonId: way.addonId, quality: way.stream.quality), apart: $0.apart,
                episodes: $0.episodes)
        }
        play(
            way.stream, title: started.title, watching: started.entry, episode: episode, apart: started.apart,
            item: started.item, start: start)
    }

    /// Keep a film in the Movies folder: the engine fetches all of it, then saves it.
    /// How it's going is asked every two seconds until it's saved or has failed.
    /// A video file's menu: make a copy phones and tablets play, beside the file. The
    /// engine does it, one at a time; the file itself is only read.
    func convertFilm(_ file: URL) {
        guard let connection = engine?.connection else { return }
        let path = file.path
        Task {
            do {
                let started = try await connection.call(
                    "media.convert", ["path": path], as: FilmConversion.Started.self)
                if started.needed {
                    // Another is being converted: this one waits its turn (2026-12-23).
                    conversionNotes[path] =
                        started.waiting == true ? FilmConversion.waitingNote : FilmConversion.note(progress: 0)
                    watchConversion(connection)
                } else {
                    conversionNotes[path] = "Plays on phones and tablets already"
                }
            } catch {
                conversionNotes[path] = error.localizedDescription
            }
        }
    }

    /// A file's menu, while it's being converted or waiting to be: the owner doesn't want it
    /// converted after all (2026-12-23). Nothing half-made is kept; the film was only ever read.
    func stopConverting(_ file: URL) {
        guard let connection = engine?.connection else { return }
        let path = file.path
        Task {
            do {
                let said = try await connection.call(
                    "media.stop_converting", ["path": path], as: FilmConversion.self)
                var notes = said.notes(over: conversionNotes)
                // Stopped: its note goes now (one under way may still be named for a moment).
                if !(said.waiting ?? []).contains(path) { notes[path] = nil }
                conversionNotes = notes
                if said.isGoing { watchConversion(connection) }
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    // MARK: Videos → Movies/Series

    /// Look at the Movies folder again (not its videos folder or its 18+ folder, which
    /// have pages of their own), then find, one at a time, the plugin title of each card
    /// that isn't known yet.
    /// What the paired video apps last said they have downloaded (`sharing.device_films`).
    /// One that has just arrived in the Movies folder has the folder looked at again.
    func lookAtDeviceFilms() async {
        guard let found = try? await ask("sharing.device_films", [:], as: DeviceFilms.self) else { return }
        deviceFilmsKnown = true
        let arrived = found.devices.flatMap(\.films).filter(\.here).count
            > deviceFilms.devices.flatMap(\.films).filter(\.here).count
        if found != deviceFilms { deviceFilms = found }
        if arrived { await lookAtKeptFilms() }
    }

    /// Ask for a film on a device (Get It): the device sends it at its next sync, while the app
    /// is open on it. Every account of the device that has it is asked, since the one open
    /// there is the one that sends.
    /// `wanted` false: it isn't wanted after all, so it isn't sent.
    func getFromDevice(_ waiting: DeviceFilms.Waiting, wanted: Bool = true) async {
        var latest: DeviceFilms?
        var problem: String?
        for device in waiting.from {
            let asked: [String: Any] = [
                "profile": device.profile, "device": device.device, "film": waiting.film.id, "want": wanted,
            ]
            do {
                latest = try await ask("sharing.want", asked, as: DeviceFilms.self)
            } catch {
                problem = error.localizedDescription
            }
        }
        // One account of the device that has it is enough.
        if let latest { deviceFilms = latest } else { notice = problem }
    }

    func lookAtKeptFilms() async {
        let movies = moviesFolder
        let videos = videosFolder
        keptLooks += 1
        let look = keptLooks
        let (files, free, away) = await Task.detached { () -> ([KeptFile], Int64?, Bool) in
            guard let movies else { return ([], nil, false) }
            // On a disk that isn't connected (a network disk gone away can keep a look waiting): here,
            // off the main thread.
            if KeptShelf.onDiskAway(movies) { return ([], nil, true) }
            let apart = VideoFiles.adultFolder(in: movies)
            let files = VideoFiles.inside(movies, leavingOut: [videos, apart].compactMap { $0 })
                .map { KeptFile($0, in: movies) }
            // How much room is left on its disk (2026-12-23), for the page's top line.
            let room = try? movies.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return (files, room?.volumeAvailableCapacityForImportantUsage, false)
        }.value
        // Only the latest look counts: one begun earlier (of the folder before the engine's
        // settings came, say) may end after it, and would put back what's gone.
        guard look == keptLooks else { return }
        moviesOnDiskAway = away
        // Told of other folders meanwhile: those are looked in instead.
        let lookedIn = [movies?.path, videos?.path]
        if lookedIn != mediaFolders { return await lookAtKeptFilms() }
        keptLookedIn = lookedIn
        keptFiles = files
        moviesFree = free
        // The same as before draws no page again: it's looked at whenever a title's page opens.
        let shelf = KeptShelf(files, titles: keptTitles)
        if shelf != keptShelf { keptShelf = shelf }
        keptShelfLooked = true
        await forgetGoneKeeps()
        await giveFilmTitles()
        Task { await lookUpKeptTitles() }
    }

    /// Why a series opens as a list of its files, and whether the plugins may be asked about it again.
    func whyFilesOnly(_ card: KeptShelf.Card) -> (words: String, asksAgain: Bool) {
        _ = keptAnswers  // drawn again when it's known
        let unasked = keptUnasked[card.key] != nil
        return (
            keptTitles.whyFilesOnly(card.key, looking: !unasked),
            unasked && keptTitles.shouldLookUp(card.key)
        )
    }

    /// Those that couldn't be looked for are looked for now.
    func lookForKeptAgain() {
        keptAsked.subtract(keptUnasked.keys)
        keptUnasked = [:]
        keptAnswers += 1
        Task {
            await media.load(self, again: true)
            await lookUpKeptTitles()
        }
    }

    /// Not known, and neither looked for in vain this week nor asked about in vain this hour.
    private func looksUp(_ key: String) -> Bool {
        keptTitles.shouldLookUp(key) && (keptUnasked[key].map { Date().timeIntervalSince($0) > 3600 } ?? true)
    }

    /// The plugin title of each card not known yet, looked for by its name (`addon.search`,
    /// which asks every plugin, one card at a time): kept once found; one none of them has
    /// is looked for again a week later. A search that couldn't be asked, of all of them, is asked again
    /// sooner (`keptUnasked`), and until then nobody is said not to have it.
    /// Cards that come while it's looking (the folder looked at again) are looked for too.
    private func lookUpKeptTitles() async {
        guard !lookingUpKept else { return }
        lookingUpKept = true
        defer { lookingUpKept = false }
        keptAsked = []
        // Which plugins there are is known first: with none read, none has it.
        if !media.loaded { await media.load(self) }
        // A card not known yet, or (2026-12-23) one noted before it was said whether it's sure,
        // looked for once more to say (`KeptTitles.sure`, for paired video apps).
        while let card = keptShelf.all.first(where: {
            !keptAsked.contains($0.key)
                && ($0.item == nil ? looksUp($0.key) && !$0.isHomeMade : keptTitles.needsCheck($0.key))
        }) {
            keptAsked.insert(card.key)
            defer { keptAnswers += 1 }
            guard
                let found = try? await ask(
                    "addon.search", ["type": card.type, "query": card.searchWords], as: MediaSearchAnswer.self)
            else {
                if card.item == nil { keptUnasked[card.key] = .distantPast }
                continue
            }
            if card.item != nil {
                guard found.problems.isEmpty || !found.items.isEmpty else { continue }
                keptTitles.checked(card.key, found: found.items, for: card)
                keptTitles.save()
                await giveFilmTitles()
                continue
            }
            let could = KeptTitles.matches(found.items, for: card)
            if let item = could.first {
                // Sure only when it's the one title of that name (a remake, two shows of one name).
                keptTitles.note(
                    card.kind == "anime" ? item.asAnime : item, for: card.key, sure: Set(could.map(\.id)).count == 1)
                keptUnasked[card.key] = nil
            } else if found.problems.isEmpty, found.asked?.contains(where: \.answered) ?? true, media.loaded,
                media.unread.isDisjoint(with: [card.type, card.kind])
            {
                // Every plugin that can be asked answered (there may be none), and none has it by that name.
                keptTitles.notFound(card.key)
                keptUnasked[card.key] = nil
            } else {
                keptUnasked[card.key] = Date()
                continue
            }
            keptTitles.save()
            keptShelf = KeptShelf(keptFiles, titles: keptTitles)
            await giveFilmTitles()
        }
    }

    /// What was last given as each film's title (`giveFilmTitles`); nil for an engine just started.
    @ObservationIgnored private var filmTitlesGiven: [[String: String]]?

    /// Which title each film in the Movies folder is, for paired video apps (2026-12-23, the second
    /// audit): until then their lists said only a name, season and number, and each device guessed.
    /// Only the titles the app is sure of (`KeptShelf.filmTitles`), never 18+; the whole set each
    /// time, given when the engine starts and whenever it changes. An engine from before it doesn't
    /// know the method, and nothing else depends on it.
    private func giveFilmTitles() async {
        guard engine?.connection != nil, keptShelfLooked else { return }
        let titles = keptShelf.filmTitles(keptTitles)
        guard titles != filmTitlesGiven else { return }
        if (try? await ask("sharing.film_titles", ["titles": titles], as: Empty.self)) != nil {
            filmTitlesGiven = titles
        }
    }

    /// What's kept on this Mac of a card's title, for its page when its plugins can't be
    /// reached.
    func keptTitle(_ card: KeptShelf.Card) -> KeptTitles.Title? { keptTitles.title(card.key) }

    /// A page of a title that's here has read its details: a little of them is kept for
    /// when its plugins can't be reached (saved only when something changed).
    func keepDetails(_ details: MediaDetails, of card: KeptShelf.Card) {
        if keptTitles.keep(details, here: card) { keptTitles.save() }
    }

    /// A film or an episode downloaded from its page has been kept at `path`: its card is
    /// that title from now on.
    private func noteKept(_ film: MediaItem, at path: String) {
        guard let movies = moviesFolder else { return }
        let kept = KeptFile(VideoFiles.File(url: URL(fileURLWithPath: path), bytes: 0), in: movies)
        keptTitles.note(film, for: kept.key, sure: true)  // downloaded from its own page
        keptTitles.save()
    }

    /// The next episode after one played from its file, when it isn't here too: there's no
    /// plugin or quality to match, so it's played in the usual quality (`UsualWay`, 2026-12-24), or
    /// with none yet its page opens for the owner to choose.
    static let playedFromFile = NextEpisode.Played(addonId: "", quality: "file")

    /// How a series was last played from a plugin, for the episode after one played from its file (2026-12-30:
    /// from its page or its card the next one was never found, though from Home's card it was). A file's own way
    /// when that isn't known.
    private func lastPlayed(_ series: MediaItem) -> NextEpisode.Played {
        history.entries.first { $0.id == series.id }?.played ?? Self.playedFromFile
    }

    /// Play a film or an episode that's on this Mac, from its file: as its title when
    /// that's known (so it counts as watched, and Continue Watching has it), otherwise as
    /// a plain file. An episode leads on to the next as from its page: played as `next` says
    /// (how this one was played before it was downloaded) when the next one isn't here too.
    func playKept(
        _ file: KeptFile, of card: KeptShelf.Card, episode: MediaDetails.Video? = nil,
        episodes: [MediaDetails.Video]? = nil, next: NextEpisode.Played? = nil
    ) {
        // Deleted since the folder was looked at (2026-12-28: the player only said it couldn't be opened).
        guard FileManager.default.fileExists(atPath: file.file.url.path) else {
            let away = moviesFolder.map { KeptShelf.onDiskAway($0) } ?? false
            notice = away
                ? "The disk your Movies folder is on isn't connected."
                : "“\(file.file.name)” isn't in your Movies folder any more."
            keptArrived += 1
            return
        }
        guard let item = card.item else {
            playFilm(file.file.url, title: file.file.name)
            return
        }
        let stream = MediaStream.file(file.file.url)
        guard card.isShow else {
            play(stream, title: item.name, watching: .watching(item))
            return
        }
        let video =
            episode
            ?? card.offline(keptTitles.title(card.key))?.videos.first {
                $0.episode == file.episode && ($0.season ?? 1) == (file.seasonOrFirst ?? 1)
            }
        guard let video else {
            playFilm(file.file.url, title: file.file.name)
            return
        }
        play(
            stream, title: video.name(in: item.name), watching: .watching(item, episode: video),
            episode: EpisodeNow(
                series: item, episodeId: video.id, played: next ?? lastPlayed(item), episodes: episodes))
    }

    /// A card's files to the Trash, after the owner's yes: a film and any copy of it, or
    /// every episode of a series that's here. Each by the engine (`media.trash`), as one
    /// file is from its row.
    func trashKept(_ card: KeptShelf.Card, only files: [KeptFile]? = nil) {
        let paths = (files ?? card.files).map(\.file.url.path)
        Task {
            // One that won't go (being converted, say) doesn't keep the rest (2026-12-24).
            var stayed: [KeptTrash.Stayed] = []
            for path in paths {
                do {
                    _ = try await ask("media.trash", ["path": path], as: Empty.self)
                    conversionNotes[path] = nil
                } catch {
                    stayed.append(KeptTrash.Stayed(path: path, why: error.localizedDescription))
                }
            }
            if let said = KeptTrash.said(stayed, of: paths.count) { notice = said }
            keptArrived += 1
            await forgetGoneKeeps()
        }
    }

    /// A series' card, Move Watched Episodes to Trash… (2026-12-23, the second audit): its files
    /// whose every episode has been watched, after a question that counts them
    /// (`KeptShelf.Card.watchedFiles`). Worked out on the click, never with the card.
    func askTrashWatched(_ card: KeptShelf.Card) {
        let files = card.watchedFiles(episodes: card.item.flatMap { seriesEpisodes[$0.id] }, isWatched: finished.contains)
        guard !files.isEmpty else {
            notice = card.item == nil
                ? "Bear Media doesn't know which series “\(card.name)” is yet, so it can't tell which episodes you've watched."
                : "None of the episodes of “\(card.name)” on this Mac has been watched yet."
            return
        }
        trashingWatched = TrashingWatched(card: card, files: files)
    }

    /// Watched episodes waiting for the owner's yes.
    struct TrashingWatched {
        let card: KeptShelf.Card
        let files: [KeptFile]

        var question: String {
            let size = ByteCountFormatter.string(fromByteCount: files.reduce(0) { $0 + $1.file.bytes }, countStyle: .file)
            let count = files.count == 1 ? "the watched episode" : "\(files.count) watched episodes"
            return "Move \(count) of “\(card.name)” (\(size)) to the Trash?"
        }

        var staying: String {
            let left = card.files.count - files.count
            if left == 0 { return "That's every episode of it on this Mac." }
            return left == 1 ? "The other one stays." : "The other \(left) stay."
        }
    }

    var trashingWatched: TrashingWatched?

    /// A video file's menu, after the owner's yes: the file goes to the Trash, from
    /// Videos → Movies or the downloaded videos under Videos → Channel (the owner,
    /// 2026-10-17: "should be able to right click and delete source material"). The
    /// engine moves it (`media.trash`), only ever to the Trash and only from the Movies
    /// or the videos folder; the lists then look at their folders again.
    func trashMedia(_ file: VideoFiles.File) {
        let path = file.url.path
        Task {
            do {
                _ = try await ask("media.trash", ["path": path], as: Empty.self)
                conversionNotes[path] = nil
            } catch {
                notice = error.localizedDescription
            }
            keptArrived += 1  // gone, or (it was gone already) not there to list
            await forgetGoneKeeps()
        }
    }

    /// A video file's menu, Move To (the owner, 2026-10-17: "it can move to any download
    /// folder, including the 18+ one, incase there is a problem with detection"): the
    /// engine moves it into the place chosen (`media.move`), never over another file; where
    /// it was left goes with it, and the lists look at their folders again.
    func moveMedia(_ file: VideoFiles.File, to place: KeptPlace) { moveMedia([file], to: place) }

    /// Kept films on their way to another folder, by where they are (`moveMedia`): each row says so,
    /// and nothing else is asked of one meanwhile.
    private(set) var movingFiles: Set<String> = []

    /// Every file of a film's card (2026-12-28: only the first went, and its copy stayed behind). One
    /// that can't be moved doesn't keep the others.
    func moveMedia(_ files: [VideoFiles.File], to place: KeptPlace) {
        // Those that are there already stay as they are.
        let paths = files.map(\.url)
            .filter { KeptPlace.of($0, movies: moviesFolder, videos: videosFolder) != place }.map(\.path)
        // Nor one that's on its way already: to another drive it's minutes (2026-12-29).
            .filter { !movingFiles.contains($0) }
        guard !paths.isEmpty else { return }
        movingFiles.formUnion(paths)
        for path in paths { conversionNotes[path] = "Moving to \(place.name)…" }
        Task {
            var stayed: [KeptTrash.Stayed] = []
            for path in paths {
                defer {
                    movingFiles.remove(path)
                    conversionNotes[path] = nil
                }
                do {
                    let moved = try await ask(
                        "media.move", ["path": path, "to": place.rawValue], as: MovedFile.self)
                    var places = FilmPositions.saved()
                    places.moved(from: path, to: moved.path)
                    places.save()
                    film.moved(from: path, to: moved.path)
                } catch {
                    stayed.append(KeptTrash.Stayed(path: path, why: error.localizedDescription))
                }
            }
            if let said = KeptTrash.said(stayed, of: paths.count, went: "to \(place.name)") { notice = said }
            keptArrived += 1  // Home's cards play it from where it is now
        }
    }

    // MARK: the URL page (2026-10-17)

    /// The videos on a web page (`page.videos`). Nothing is downloaded.
    func lookUpPage(_ address: String) async throws -> PageAnswer {
        try await ask("page.videos", ["url": address], as: PageAnswer.self)
    }

    /// Download a video chosen on the URL page, in the quality chosen, into `place`: as a
    /// film is kept, so it's listed in Downloads (or, for 18+, on Videos → 18+ alone),
    /// carries on if the app is closed first, and is converted if Settings says so.
    /// Only from the owner's click.
    /// Returns what the download goes by (`PendingKeeps.Keep.id`).
    @discardableResult
    func keepPageVideo(
        _ video: PageVideo, quality: PageQuality, title: String, place: KeptPlace
    ) -> String {
        let convert = UserDefaults.standard.object(forKey: TorrentStatus.convertKey) as? Bool ?? true
        let keep = PendingKeeps.Keep(
            page: video, quality: quality, title: title, place: place, convert: convert)
        guard filmKeeps[keep.id]?.isKeeping != true, filmKeepTasks[keep.id] == nil else {
            // For another folder this time: it's said where it's going (2026-12-28: nothing was).
            if let said = self.keep(keep.id)?.alreadyGoing(elsewhereThan: place) {
                info = Info(title: "It's Downloading Already", text: said)
            }
            return keep.id
        }
        // A video of this page downloaded before and ended (kept, or not): asked afresh.
        filmKeeps[keep.id] = nil
        listedKeeps.removeAll { $0.id == keep.id }
        adultKeeps.removeAll { $0.id == keep.id }
        var pending = PendingKeeps.load()
        pending.add(keep)
        pending.save()
        keepingChanged()
        follow(keep, quietly: false)
        return keep.id
    }

    /// The keep going by `id`, wherever it's listed.
    func keep(_ id: String) -> PendingKeeps.Keep? {
        (listedKeeps + adultKeeps).first { $0.id == id }
            ?? PendingKeeps.load().keeps.first { $0.id == id }
    }

    // MARK: the browser window (2026-10-18)

    /// The browser windows open now (`BrowserWindowController`).
    @ObservationIgnored private var browserWindows: [BrowserWindowController] = []
    /// The videos being saved from them, or saved: Downloads lists them (18+ on its own
    /// page), until each is taken off the list.
    private(set) var browserSaves: [BrowserSave] = []
    /// How to stop each of those still under way, by its id.
    @ObservationIgnored var browserStops: [String: () -> Void] = [:]

    /// Open a page in Bear Media's browser window (the owner, 2026-10-18: "It offers a
    /// open in browser option"), where the video it plays is looked for and can be saved.
    /// Never in a child's profile.
    func openBrowser(_ url: URL) {
        guard !profiles.current.isChild else { return }
        let window = BrowserWindowController(model: self, start: url)
        window.closed = { [weak self, weak window] in
            self?.browserWindows.removeAll { $0 === window }
        }
        browserWindows.append(window)
        window.show()
    }

    /// The newest browser window, for the bench.
    var newestBrowser: PageBrowser? { browserWindows.last?.browser }

    /// A browser window's save, as it is now.
    func noteBrowserSave(_ save: BrowserSave) {
        if let at = browserSaves.firstIndex(where: { $0.id == save.id }) {
            let was = browserSaves[at]
            browserSaves[at] = save
            // Kept just now: the lists look at their folders again.
            if was.running && !save.running && !save.failed { keptArrived += 1 }
        } else {
            browserSaves.append(save)
        }
    }

    func dismissBrowserSave(_ id: String) {
        browserSaves.removeAll { $0.id == id && !$0.running }
    }

    /// Asked every two seconds while a film is being converted, until it has ended.
    private func watchConversion(_ connection: RPCConnection) {
        conversionWatch?.cancel()
        conversionWatch = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let answer = try? await connection.call("media.converting", as: FilmConversion.self)
                guard !Task.isCancelled else { return }
                guard let said = answer else {
                    conversionNotes = FilmConversion.cutOff(conversionNotes)  // nothing more is heard of them
                    return
                }
                // Each row's note: under way, waiting its turn, ended (`FilmConversion.notes`).
                let before = conversionNotes
                conversionNotes = said.notes(over: before)
                if let last = said.last, let copy = last.saved, FilmConversion.isUnderWay(before[last.path]) {
                    var places = FilmPositions.saved()
                    places.copied(from: last.path, to: copy)
                    places.save()
                    keptArrived += 1  // the lists look again: the copy is there
                }
                if said.isGoing { continue }
                return
            }
        }
    }

    /// Keep a film from its page, or the episode chosen there: from a torrent, or
    /// (2026-10-17) downloaded from a plugin's web address. The engine files it by what
    /// it is: a movie loose in the Movies folder, a series' or an anime's episode in its
    /// show's folder there. `apart`: kept from the Finder for adults, in its 18+ folder.
    /// While another way to play it is still arriving nothing is begun, which is said (2026-12-27, as on
    /// the tablets); and only what's begun is the usual way from now on (`chose`).
    func keepFilm(
        _ way: StreamsAnswer.Way, of film: MediaItem, episode: MediaDetails.Video?, year: String?, apart: Bool = false
    ) {
        // Settings → Downloads: made into a file phones and tablets play, unless switched off.
        let convert = UserDefaults.standard.object(forKey: TorrentStatus.convertKey) as? Bool ?? true
        guard
            let keep = PendingKeeps.Keep(
                way.stream, convert: convert, apart: apart, of: film, part: episode, year: year)?.fromAddon(way.addonId)
        else { return }
        if let other = stillArriving(beside: keep) {
            info = Info(title: "Already Downloading", text: KeepTurns.stillArriving(other))
            return
        }
        // Here already: asked first (2026-12-23: a second one arrived beside it as "… (2)").
        if !apart, let kept = keptFile(of: film, episode: episode) {
            anotherCopy = AnotherCopy(way: way, keep: keep, file: kept)
            return
        }
        if !apart { chose(way) }
        take(keep)
    }

    private func stillArriving(beside keep: PendingKeeps.Keep) -> PendingKeeps.Keep? {
        KeepTurns.arriving(beside: keep, listed: listedKeeps + adultKeeps, waiting: seasonWaiting, statuses: filmKeeps)
    }

    /// What a way to play on a page says of its own download, never another episode's of the same
    /// torrent (2026-12-24: `KeepTurns.shown`).
    func keepShown(_ way: PendingKeeps.Keep) -> KeepTurns.Shown {
        KeepTurns.shown(way, listed: listedKeeps + adultKeeps, waiting: seasonWaiting, statuses: filmKeeps)
    }

    /// A download asked for: fetched now, or put in line behind another film of its torrent
    /// (`KeepTurns.turn`), which is true.
    @discardableResult
    private func take(_ keep: PendingKeeps.Keep) -> Bool {
        guard !keepShown(keep).isComing else { return false }  // it's on its way already
        for old in KeepTurns.letGo(for: keep, listed: listedKeeps + adultKeeps, statuses: filmKeeps) { dismissKeep(old) }
        // Asked for before, and ended: asked afresh.
        let before = (listedKeeps + adultKeeps).filter { $0.isSame(as: keep) }
        let allHere = before.contains { filmKeeps[$0.slot]?.keepWaits == true }
        for old in before { filmKeeps[old.slot] = nil }
        var pending = PendingKeeps.load()
        let remembered = pending.keeps.contains { $0.isSame(as: keep) }  // one that couldn't be asked about
        let turn = KeepTurns.turn(
            of: keep, underWay: torrentUnderWay(keep.infoHash) && !remembered, waiting: seasonWaiting,
            askedBefore: keptFrom.contains(keep.infoHash), allHere: allHere)
        guard turn != .now else {
            startKeep(keep)
            return false
        }
        listedKeeps.removeAll { $0.isSame(as: keep) }
        adultKeeps.removeAll { $0.isSame(as: keep) }
        var queue = SeasonQueue.load()
        queue.add(keep)
        queue.save()
        if remembered {
            pending.remove(keep.id)
            pending.save()
        }
        seasonWaiting = queue.waiting
        keepNextWaiting(of: keep.infoHash)
        return turn == .waits
    }

    /// Stop Downloading on a page: that way's own download, or its place in the line.
    func stopDownloading(_ way: PendingKeeps.Keep) {
        switch keepShown(way) {
        case .coming(let keep, _): stopKeepingFilm(keep)
        case .waiting(let keep): dropWaiting(keep)
        case .free, .ended: break
        }
    }

    /// A download whose file has gone (to the Trash, or moved) is off the list, and can be asked
    /// for again (2026-12-24: its page said where it had been put until the app was opened again).
    func forgetGoneKeeps() async {
        let kept = filmKeeps.filter { $0.value.keptPath != nil }
        guard !kept.isEmpty else { return }
        let gone = await Task.detached { KeepTurns.gone(kept) }.value
        for slot in gone where filmKeeps[slot] == kept[slot] {
            filmKeeps[slot] = nil
            listedKeeps.removeAll { $0.slot == slot }
            adultKeeps.removeAll { $0.slot == slot }
        }
    }

    /// The film's file on this Mac, or the episode's, if it has one.
    func keptFile(of film: MediaItem, episode: MediaDetails.Video?) -> KeptFile? {
        guard let card = keptShelf.card(for: film) else { return nil }
        if film.type == "series" { return episode.flatMap { card.file(season: $0.season, episode: $0.episode) } }
        return card.files.first
    }

    /// Download clicked on something that's on this Mac already: asked about first.
    struct AnotherCopy {
        let way: StreamsAnswer.Way
        let keep: PendingKeeps.Keep
        let file: KeptFile

        var question: String { "“\(keep.name)” is on this Mac already" }
        var words: String {
            let size = ByteCountFormatter.string(fromByteCount: file.file.bytes, countStyle: .file)
            return "It's in your Movies folder (\(file.file.kind), \(size)). Downloading it again puts "
                + "another copy beside it; the one that's here stays as it is."
        }
    }
    var anotherCopy: AnotherCopy?

    func downloadAnotherCopy() {
        guard let asked = anotherCopy else { return }
        anotherCopy = nil
        chose(asked.way)
        take(asked.keep)
    }

    /// A keep asked for: remembered until it's in the Movies folder, so it carries on if
    /// the app is closed first, and followed.
    private func startKeep(_ keep: PendingKeeps.Keep) {
        var pending = PendingKeeps.load()
        pending.add(keep)
        pending.save()
        keepingChanged()
        follow(keep, quietly: false)
    }

    // MARK: Download Season (2026-11-06)

    /// A season being downloaded from a series' page: its episodes' ways being found, by
    /// "<series id>|<season>" (`seasonKey`).
    private(set) var seasonFinding: [String: SeasonFinding] = [:]

    struct SeasonFinding: Equatable {
        var done: Int
        var of: Int
    }

    /// The episodes (and films) waiting for another one of the same torrent to be kept first
    /// (`SeasonQueue`, kept on this Mac), for Downloads to list.
    private(set) var seasonWaiting: [PendingKeeps.Keep] = SeasonQueue.load().waiting {
        didSet { keepingChanged() }
    }

    static func seasonKey(_ series: MediaItem, _ season: Int) -> String { "\(series.id)|\(season)" }

    /// What's on its way, for which episodes a season still wants: the keeps being fetched
    /// (or not heard from yet), and the episodes waiting their turn.
    var keepsComing: [PendingKeeps.Keep] {
        listedKeeps.filter { filmKeeps[$0.slot]?.isKeeping ?? true } + seasonWaiting
    }

    /// Download Season (2026-11-06): each of these episodes by the next-episode rule
    /// (`SeasonDownload.way`): the quality and plugin chosen once (`chosen`), else the next
    /// plugin in the owner's list with that quality, else that episode is left and the
    /// notice names it. Each is kept as Download on its page keeps it; one whose torrent is
    /// already being kept waits its turn (`SeasonQueue`). `first` is the episode the choice
    /// was made from, with its ways, so they aren't asked for twice.
    func downloadSeason(
        _ episodes: [MediaDetails.Video], of series: MediaItem, season: Int, like chosen: NextEpisode.Played,
        first: (episode: String, ways: StreamsAnswer)?, year: String?
    ) {
        let key = Self.seasonKey(series, season)
        guard seasonFinding[key] == nil, !episodes.isEmpty else { return }
        seasonFinding[key] = SeasonFinding(done: 0, of: episodes.count)
        // Settings → Downloads: made into a file phones and tablets play, unless switched off.
        let convert = UserDefaults.standard.object(forKey: TorrentStatus.convertKey) as? Bool ?? true
        let profile = profiles.currentId
        Task {
            var (started, waiting) = (0, 0)
            var (missing, unasked) = ([MediaDetails.Video](), [MediaDetails.Video]())
            var inFull = true  // the first question gives a plugin that was slow lately its whole time
            for (place, one) in episodes.enumerated() {
                var ways = first?.episode == one.id ? first?.ways : nil
                if ways == nil {
                    ways = try? await ask(
                        "addon.streams", ["type": series.type, "id": one.id, "adult": false, "again": inFull],
                        as: StreamsAnswer.self)
                    inFull = false
                }
                // Another profile was chosen part way: the season was the first one's, and what's
                // begun of it is remembered there (2026-12-23).
                guard profiles.currentId == profile else { return }
                if let ways, let way = SeasonDownload.way(in: ways, like: chosen),
                    let keep = PendingKeeps.Keep(way.stream, convert: convert, of: series, part: one, year: year)
                {
                    // Not beside one the owner has asked for by another way since the season was.
                    if stillArriving(beside: keep) == nil, take(keep) { waiting += 1 }
                    started += 1
                } else if ways?.someUnasked == false {
                    missing.append(one)
                } else {
                    unasked.append(one)
                }
                seasonFinding[key] = SeasonFinding(done: place + 1, of: episodes.count)
            }
            seasonFinding[key] = nil
            let said = SeasonDownload.said(
                started: started, waiting: waiting, missing: missing, unasked: unasked, season: season,
                quality: chosen.quality)
            // Good news is said as such; "That didn't work" only when nothing could be.
            if started > 0 { info = Info(title: "Download Season", text: said) } else { notice = said }
        }
    }

    /// Whether a film of this torrent is being kept, or is remembered as being kept.
    private func torrentUnderWay(_ hash: String) -> Bool {
        let hash = hash.lowercased()
        return filmKeepTasks[hash] != nil
            || PendingKeeps.load().keeps.contains { !$0.isAddress && $0.infoHash == hash }
    }

    /// The next episode waiting for this torrent (`SeasonQueue`) is asked for, once nothing
    /// of the torrent is being kept and the film player isn't playing it. The torrent is
    /// left first, so its next file starts clean: the engine keeps one film of a torrent at
    /// a time.
    private func keepNextWaiting(of hash: String) {
        let hash = hash.lowercased()
        let child = profiles.current.isChild  // one from the Finder for adults waits (`carryOnKeeps`)
        guard seasonWaiting.contains(where: { $0.infoHash == hash && !(child && $0.isApart) }), !torrentUnderWay(hash),
            filmTorrent?.lowercased() != hash
        else { return }
        let profile = profiles.currentId
        Task {
            _ = try? await ask("torrent.stop", ["info_hash": hash], as: Empty.self)
            // Taken from the queue only now: another profile may have been chosen meanwhile, whose
            // downloads these aren't, or the episode asked for already.
            guard profiles.currentId == profile, !torrentUnderWay(hash), filmTorrent?.lowercased() != hash
            else { return }
            var queue = SeasonQueue.load()
            guard let next = queue.next(of: hash, child: child) else { return }
            queue.save()
            seasonWaiting = queue.waiting
            startKeep(next)
        }
    }

    /// An episode waiting its turn is taken off (its ✕ in Downloads): it isn't fetched.
    func dropWaiting(_ keep: PendingKeeps.Keep) {
        var queue = SeasonQueue.load()
        queue.remove(slot: SeasonQueue.slot(keep))
        queue.save()
        seasonWaiting = queue.waiting
    }

    /// Ask the engine to keep a film, and follow it until it's kept, can't be, or is
    /// stopped. `quietly`: one carried on when the app opened, where a failure (no
    /// network yet, say) isn't put in front of the owner; it's tried again next time.
    private func follow(_ keep: PendingKeeps.Keep, quietly: Bool) {
        let (id, slot) = (keep.id, keep.slot)
        guard filmKeepTasks[id] == nil else { return }
        // Its own row, as each episode of one torrent follows another (2026-12-24: they were all
        // shown as the first of them).
        if keep.isApart {
            adultKeeps = KeepTurns.listing(keep, in: adultKeeps)
        } else {
            listedKeeps = KeepTurns.listing(keep, in: listedKeeps)
        }
        if !keep.isAddress { keptFrom.insert(keep.infoHash) }
        let ticket = keepTickets[id, default: 0] + 1
        keepTickets[id] = ticket
        filmKeepTasks[id] = Task {
            defer { if keepTickets[id] == ticket { filmKeepTasks[id] = nil } }
            do {
                var status = try await keepStatus(keep.keepMethod, keep.asked, of: keep)
                guard keepTickets[id] == ticket else { return }
                filmKeeps[slot] = status
                while status.isKeeping {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, keepTickets[id] == ticket else { return }
                    status = try await keepStatus(keep.statusMethod, keep.which, of: keep)
                    guard keepTickets[id] == ticket else { return }
                    filmKeeps[slot] = status
                }
                // Asked for again when the internet is back, by its Try Again, and as the app opens
                // (`carryOnKeeps`), as one that couldn't be asked about is.
                if status.staysPending(isAddress: keep.isAddress, online: online.reachable) { return }
                // It's in the Movies folder now (or couldn't be put there): done with.
                var pending = PendingKeeps.load()
                pending.remove(id)
                pending.save()
                keepingChanged()
                // Known from now on as the title it was downloaded from the page of.
                if let path = status.keptPath, let film = keep.film { noteKept(film, at: path) }
                keptArrived += 1
                // Another episode of the same torrent waiting its turn (Download Season),
                // asked for once this follow-up has ended and the torrent is free.
                if !keep.isAddress { Task { keepNextWaiting(of: keep.infoHash) } }
            } catch {
                // Stopped, or another profile's now; or the engine has gone, and the download
                // carries on when it's back (`carryOnKeeps`).
                guard !Task.isCancelled, keepTickets[id] == ticket,
                    (error as? RPCError)?.code != RPCError.closed
                else { return }
                // Said in its row, with Try Again. Still remembered: it's asked for again when the
                // internet is back, and as the app opens.
                filmKeeps[slot] = TorrentStatus(
                    state: "failed", peers: 0, bytesPerSecond: 0, progress: 0,
                    keepError: error.localizedDescription)
                if !quietly { notice = error.localizedDescription }
            }
        }
    }

    /// Try Again beside a film's download that failed (2026-12-23, as a song's has had).
    func tryKeepAgain(_ keep: PendingKeeps.Keep) {
        guard !keep.isAddress || filmKeepTasks[keep.id] == nil, filmKeeps[keep.slot]?.isKeeping != true
        else { return }
        // A plugin's address that has run out is turned away for good: the plugin is asked once more
        // for its ways, and the one of the same quality taken (2026-12-23, the second audit). With
        // none, or the internet away, the same address is asked again, as before.
        if let ended = filmKeeps[keep.slot], PendingKeeps.Keep.hasRunOut(ended.keepError), keep.canAskAgain,
            let film = keep.film, let connection = engine?.connection
        {
            // Its row says "Finding it…" meanwhile, and it's this download that's under way (2026-12-28):
            // a plugin can take many seconds, and nothing was seen to happen, a second click fetched it
            // twice, its ✕ was undone by the answer, and one still being asked about as another profile
            // was chosen was begun in that one's Downloads. Remembered first: the engine started again
            // meanwhile (Update the Downloader), or the app quit, carries on with it.
            var pending = PendingKeeps.load()
            pending.add(keep)
            pending.save()
            let (id, slot) = (keep.id, keep.slot)
            let ticket = keepTickets[id, default: 0] + 1
            keepTickets[id] = ticket
            filmKeeps[slot] = nil
            filmKeepTasks[id] = Task {
                let answer = try? await connection.call(
                    "addon.streams", ["type": film.type, "id": keep.partId ?? film.id, "adult": false],
                    as: StreamsAnswer.self)
                guard !Task.isCancelled, keepTickets[id] == ticket else { return }
                (filmKeepTasks[id], filmKeeps[slot]) = (nil, ended)
                if let renewed = answer.flatMap(keep.renewed(by:)) {
                    stopKeepingFilm(keep)  // the old address: let go, and forgotten
                    startKeep(renewed)
                } else {
                    take(keep)
                }
            }
            return
        }
        take(keep)
    }

    /// The last profile's film downloads are let go of here as another is chosen (2026-12-23): they
    /// were still listed in the next one's Downloads, and followed there until each ended in "That
    /// didn't work". Nothing is forgotten: they're remembered with their own profile's settings
    /// (`PendingKeeps`), and carry on when it's switched back to. The browser windows are that
    /// profile's too; what they were saving stops with the engine it was handed to.
    private func leaveKeeps() {
        stopFollowingKeeps()
        (filmKeeps, listedKeeps, adultKeeps, seasonFinding) = ([:], [], [], [:])
        keptFrom = []
        for window in browserWindows { window.shutNow() }
        (browserWindows, browserSaves, browserStops) = ([], [], [:])
        // The next profile's own, read from its settings.
        seasonWaiting = SeasonQueue.load().waiting
    }

    /// Nobody asks how the films on their way are getting on, until `carryOnKeeps` asks for each again.
    private func stopFollowingKeeps() {
        for (id, task) in filmKeepTasks {
            keepTickets[id, default: 0] += 1
            task.cancel()
        }
        filmKeepTasks = [:]
    }

    /// How a keep is going, as the engine says it: a torrent's status, or a download from
    /// an address's, shown the same way.
    private func keepStatus(
        _ method: String, _ asked: [String: Any], of keep: PendingKeeps.Keep
    ) async throws -> TorrentStatus {
        if keep.isAddress {
            return try await ask(method, asked, as: FetchStatus.self).asKeep
        }
        return try await ask(method, asked, as: TorrentStatus.self)
    }

    /// Stopped too late: all of it had come and it was being put in its folder, which is finished
    /// (2026-12-28: it went from Downloads, and turned up in the folder all the same).
    private func sayIfFinishing(_ answer: KeepStopped?, _ keep: PendingKeeps.Keep) {
        guard answer?.finishing == true else { return }
        info = Info(title: keep.name, text: KeepStopped.said)
    }

    /// The owner has changed their mind about a film being kept: it's the one of its torrent
    /// that's under way (`KeepTurns.shown`).
    func stopKeepingFilm(_ keep: PendingKeeps.Keep) {
        let (address, key) = (keep.isAddress, keep.id)
        var pending = PendingKeeps.load()
        pending.remove(key)
        pending.save()
        keepingChanged()
        filmKeepTasks[key]?.cancel()
        filmKeepTasks[key] = nil
        keepTickets[key, default: 0] += 1
        filmKeeps[keep.slot] = nil
        listedKeeps.removeAll { $0.slot == keep.slot }
        adultKeeps.removeAll { $0.slot == keep.slot }
        if keep.isPage {
            // A page's video, said by its page, its place there and its quality.
            Task { sayIfFinishing(try? await ask(keep.stopMethod, keep.which, as: KeepStopped.self), keep) }
            return
        }
        if address {
            // What arrived stays in the engine's cache for two days: Download carries on.
            Task { sayIfFinishing(try? await ask("stream.stop", ["url": key], as: KeepStopped.self), keep) }
            return
        }
        // Left at once, unless it's the film in the player: that one plays on.
        let playing = filmTorrent?.lowercased() == key
        Task {
            sayIfFinishing(
                try? await ask(
                    "torrent.stop_keeping", ["info_hash": key, "playing": playing], as: KeepStopped.self), keep)
            keepNextWaiting(of: key)  // another episode of it waiting its turn
        }
    }

    /// The number on Downloads' row in the sidebar: what's arrived, and what's on its
    /// way (songs, videos, and movies being kept).
    var downloadsBadge: Int {
        let keeping = listedKeeps.filter { filmKeeps[$0.slot]?.isKeeping ?? true }.count
        return downloaded.count + pending.filter(\.isActive).count + keeping + seasonWaiting.filter { !$0.isApart }.count
    }

    /// Downloads' ✕ on a film that's been kept, or couldn't be: off the list. (One still
    /// on its way is stopped with `stopKeepingFilm`.) The same on Videos → 18+.
    func dismissKeep(_ keep: PendingKeeps.Keep) {
        // One that failed is still remembered, to be asked for again by itself when the internet is
        // back or the app opens: off the list, it's forgotten (2026-12-23), so no torrent is
        // joined again that the owner has let go of.
        if PendingKeeps.load().keeps.contains(where: { $0.isSame(as: keep) }) { return stopKeepingFilm(keep) }
        filmKeeps[keep.slot] = nil
        listedKeeps.removeAll { $0.slot == keep.slot }
        adultKeeps.removeAll { $0.slot == keep.slot }
    }

    /// When the app opens: the films that were still being kept when it closed carry on.
    /// Each came from the owner's own click on Download, and Stop Downloading ends it.
    /// One from the Finder for adults waits while a child's profile is open: it carries on
    /// when a grown-up's is (2026-10-17).
    /// Tell the engine which torrents are being downloaded on this Mac, every profile's, so
    /// what's arrived of them is never cleared from its films' cache (2026-12-01, the owner's
    /// yes: a download the Mac was off for over a day started again from 0%). As the app opens,
    /// before the downloads carry on, and whenever they change (`DownloadsUnderWay`).
    func tellKeeping() async {
        let saved = UserDefaults.standard.persistentDomain(forName: Self.settingsDomain) ?? [:]
        let hashes = DownloadsUnderWay.torrents(in: saved, open: profiles.current.id)
        _ = try? await ask("torrent.keeping", ["info_hashes": hashes], as: Empty.self)
    }

    private func keepingChanged() {
        Task { await tellKeeping() }
    }

    private func carryOnKeeps() {
        let child = profiles.current.isChild
        for keep in PendingKeeps.load().keeps where !(child && keep.isApart) {
            follow(keep, quietly: true)
        }
        // Episodes of a season waiting for a torrent that nothing is keeping any more.
        for hash in SeasonQueue.load().torrents { keepNextWaiting(of: hash) }
    }

    /// Shut the film player. A film from a torrent is left; what arrived of it stays in
    /// the app's cache for a day, so it starts at once if it's played again by then.
    /// The film player's ✕, its way back: the film stops, and an episode's series page is
    /// what's shown, at that episode, whatever it was played from (the owner, 2026-10-18:
    /// "When playing a show, and pressing back it always takes you to the shows page").
    /// It's the page the film was played from, on the page of the sidebar it was opened
    /// over; played from somewhere else (Home's Continue Watching), the series' page is
    /// opened over that page, so its Back goes there (the owner, 2026-11-11: "Back should
    /// always go to the page it was on previously"). A film, or anything from the Finder
    /// kept apart, goes back to where it was opened from, as before.
    func leaveFilm() {
        let episode = episodeNow
        closeFilm()
        guard let episode, !episode.apart else { return }
        openEpisode(episode.episodeId, of: episode.series, says: false)
    }

    func closeFilm() {
        film.close()  // which notes where it got to, as itself
        turn.shut()
        playingAll.ends()
        byThemselves.ownerIsHere()
        askingStillWatching = false
        (nextEpisode, previousEpisode) = (nil, nil)
        (stuck, startingSince) = (nil, nil)
        (movedOn, trying) = (0, nil)
        letGoOfAsked()
        setSleepTimer(nil)
        tidyFullScreenTopBar()
        leaveTorrent()
    }

    /// Whatever was asked for and hasn't opened yet isn't wanted any more (2026-12-24): a film has
    /// opened, something else was clicked, or the player was shut (so too when the window is put away
    /// in the menu bar, or another profile chosen). A torrent still being joined is left when the engine
    /// answers (`playTorrent`); the next episode still being looked for isn't played, and doesn't hold up
    /// the next film's own Next Episode button. A film that's open plays on as it is; Play All goes on
    /// only with an episode of that series in the player (left on, one of them played by hand another day
    /// would have led on to the next).
    private func letGoOfAsked() {
        turn.letGo()
        openWith.letGo()
        if startingEpisode != nil { cardClicked.letGo() }
        findingNextEpisode = false
        playingAll.goesOn(with: episodeNow?.series.id)
    }

    /// The film player's torrent is left (what arrived of it stays its day in the app's
    /// cache): when the player shuts, and when its film won't start (`giveUp`).
    private func leaveTorrent() {
        guard let hash = filmTorrent else { return }
        (filmTorrent, filmStatus) = (nil, nil)
        Task {
            _ = try? await ask("torrent.stop", ["info_hash": hash], as: Empty.self)
            keepNextWaiting(of: hash)  // an episode that waited while its torrent played
        }
    }

    private struct Empty: Decodable {}

    /// Follow a channel, or stop. It's a note kept with the library, nothing more.
    func follow(_ channel: ChannelRef, on: Bool) {
        var asked: [String: Any] = ["channel_id": channel.channelId, "on": on, "name": channel.name]
        if let thumbnail = channel.thumbnail { asked["thumbnail"] = thumbnail }
        Task {
            do {
                followedChannels = try await ask("channel.follow", asked, as: ChannelsAnswer.self).channels
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func loadFollowedChannels() async {
        // Not in a child's profile that doesn't let them in: the engine refuses it too (2026-12-24).
        guard profiles.current.showsVideos else {
            followedChannels = []
            return
        }
        if await readFollowedChannels() { return }
        // Asked again if they couldn't be read: none being followed is told from not knowing
        // (2026-12-28). Not waited for: the rest of the app opens meanwhile.
        let profile = profiles.currentId
        Task {
            for wait in [2.0, 5, 15] {
                try? await Task.sleep(for: .seconds(wait))
                guard profiles.currentId == profile, await !readFollowedChannels() else { return }
            }
        }
    }

    /// False when the engine couldn't say.
    private func readFollowedChannels() async -> Bool {
        let profile = profiles.currentId
        guard let answer = try? await ask("channel.followed", [:], as: ChannelsAnswer.self).channels
        else { return false }
        if profiles.currentId == profile { followedChannels = answer }
        return true
    }

    /// Keep a video that isn't music (gaming, news, sports, learning, a podcast) in Media
    /// in the Downloads folder: its largest picture up to `height`. It goes through the
    /// same paced queue as a song, counts as one of the day's downloads, and shows in
    /// Downloads while it's on its way. Nothing of it goes into the library. `saysWhy`: one
    /// that can't be started is said in a box, since the page it's asked from doesn't say it.
    func keepVideo(_ video: SearchResult, height: Int = 1080, saysWhy: Bool = true) {
        var wanted: [String: Any] = [
            "video_id": video.videoId, "title": video.title,
            "height": height,
        ]
        if let channel = video.artists.first { wanted["channel"] = channel }
        if let length = video.durationS { wanted["duration_s"] = length }
        if let picture = video.thumbnail { wanted["thumbnail"] = picture }
        startDownload(video.videoId, ["media": [wanted]], saysWhy: saysWhy)
    }

    /// Whether this video was played as itself (from a channel or a search of videos),
    /// and so is kept in Downloads rather than saved into the library as a song's video.
    func isOwnVideo(_ videoId: String?) -> Bool {
        videoId.map(exactVideos.contains) ?? false
    }

    /// Play videos as themselves (a channel's videos, a trailer), from one of them. A trailer
    /// opens the big player, since a picture plays only there, and the songs lined up come back
    /// when it's over (2026-12-25).
    func playVideos(
        _ videos: [SearchResult], startAt index: Int, channels: [String: String] = [:],
        remember: Bool = true, apart: Bool = false, asTrailer: Bool = false
    ) {
        if !film.isOpen { letGoOfAsked() }  // a film still being joined would open over it
        exactVideos.formUnion(videos.map(\.videoId))
        // From the Finder kept apart: its name goes nowhere but its own page and the player.
        if apart {
            apartVideos.formUnion(videos.map(\.videoId))
        } else {
            apartVideos.subtract(videos.map(\.videoId))
        }
        videoChannels.merge(channels) { _, new in new }
        // A trailer isn't something watched: it stays out of Home's history.
        if remember {
            passing.subtract(videos.map(\.videoId))
        } else {
            passing.formUnion(videos.map(\.videoId))
        }
        if asTrailer, videos.indices.contains(index) {
            playerPageShowing = true
            wantsBigPlayer = true
            player.playTrailer(videos[index].track)
            return
        }
        player.play(videos.map(\.track), startAt: index, asVideos: true)
    }

    /// Left part way before (2026-12-23, the second audit): a video goes on from there, wherever it's
    /// clicked, and whenever its turn comes in a list (2026-12-29). Never a song, a trailer, or one from
    /// the Finder kept apart.
    private func placeLeft(of track: Track) -> Double {
        guard let id = track.videoId, exactVideos.contains(id), !passing.contains(id), !apartVideos.contains(id)
        else { return 0 }
        if placeNow?.id == id { foldPlaceNow() }
        return history.placeToGoOn(id)
    }

    /// How far through each video played as itself it got, 0 to 1, for the lists of videos (their
    /// bar, and the green check past nine tenths): worked out once until the records change.
    var videoProgress: [String: Double] {
        worked("videoProgress") { () -> [String: Double] in
            var found: [String: Double] = [:]
            for entry in history.entries where entry.kind == .video && entry.length > 0 && found[entry.id] == nil {
                found[entry.id] = entry.progress
            }
            return found
        }
    }

    /// Play the YouTube Queue from one of its songs.
    func playYouTubeQueue(from result: SearchResult? = nil) {
        let start = result.flatMap { youtubeQueue.firstIndex(of: $0) } ?? 0
        player.play(youtubeQueue.map(\.track), startAt: start)
    }

    func removeFromYouTubeQueue(_ result: SearchResult) {
        youtubeQueue.removeAll { $0.videoId == result.videoId }
        saveYouTubeQueue()
        player.unqueue(result.track)
    }

    /// Clear on the Queue page: nothing of it plays next either (2026-12-23; until then its
    /// songs still did).
    func clearYouTubeQueue() {
        let queued = youtubeQueue
        youtubeQueue = []
        saveYouTubeQueue()
        for result in queued { player.unqueue(result.track) }
    }

    private static func savedYouTubeQueue() -> [SearchResult] {
        guard let data = UserDefaults.standard.data(forKey: youtubeQueueKey) else { return [] }
        return (try? JSONDecoder().decode([SearchResult].self, from: data)) ?? []
    }

    private func saveYouTubeQueue() {
        if youtubeQueue.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.youtubeQueueKey)
        } else if let data = try? JSONEncoder().encode(youtubeQueue) {
            UserDefaults.standard.set(data, forKey: Self.youtubeQueueKey)
        }
    }

    // MARK: Copying a playlist to another profile

    private static let pendingSharesKey = "pendingShares"

    /// Playlists sent to other profiles, waiting for each to be opened (by profile id).
    private var pendingShares: [String: [PendingShare]] {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.pendingSharesKey) else {
                return [:]
            }
            return (try? JSONDecoder().decode([String: [PendingShare]].self, from: data)) ?? [:]
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.pendingSharesKey)
            } else if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: Self.pendingSharesKey)
            }
        }
    }

    /// Copy to Profile: the playlist's songs are copied into the other profile's library
    /// the next time it's opened, into a playlist of the same name there. This profile
    /// keeps its own; nothing of either is moved or deleted.
    func copyPlaylist(_ playlist: Playlist, to id: String) {
        guard let target = profiles.profile(id), let root else { return }
        let songs = tracks(in: playlist).filter { $0.videoId == nil }
        guard !songs.isEmpty else {
            notice = "“\(playlist.name)” has no songs in it to copy."
            return
        }
        pendingShares[id, default: []].append(
            PendingShare(
                sourceRoot: root.path, paths: songs.map(\.path), playlistName: playlist.name,
                fromName: profiles.current.name))
        info = Info(
            title: "“\(playlist.name)” will go to \(target.name)",
            text: "Its \(songs.count) \(songs.count == 1 ? "song is" : "songs are") copied into "
                + "\(target.name)'s library the next time \(target.name)'s profile is opened, "
                + "into a playlist of the same name. Yours stay exactly as they are.")
    }

    /// The profile just opened has playlists waiting for it: copy each in, through its
    /// own engine (a plan, then the queue; journaled, and Undo takes them back out).
    private func receiveShares() async {
        let id = profiles.currentId
        guard let waiting = pendingShares[id], !waiting.isEmpty,
            let connection = engine?.connection
        else { return }
        var said: [String] = []
        for waited in waiting {
            // It waits until it has been copied: the app may quit, or the engine stop, meanwhile.
            var share = waited
            do {
                // The one made at an earlier try, if it's still here.
                var into = listening.playlists.first { $0.id == share.playlistId }
                if into == nil {
                    let made = try await connection.call(
                        "playlist.create", ["name": share.nameHere(among: listening.playlists.map(\.name))],
                        as: PlaylistsAnswer.self)
                    into = made.playlists.last
                    share.playlistId = into?.id
                    settle(waited, for: id, as: share)
                    // Another library opened meanwhile has lists of its own.
                    if engine?.connection === connection { listening.playlists = made.playlists }
                }
                guard let playlist = into else {
                    throw RPCError(code: 0, message: "Its playlist couldn't be made.")
                }
                let plan = try await connection.call(
                    "plan.create",
                    [
                        "kind": "share",
                        "options": [
                            "source_root": share.sourceRoot, "paths": share.paths,
                            "playlist_id": playlist.id,
                        ],
                    ], as: PlanAnswer.self)
                let unasked = share
                share.isAsked = true
                settle(unasked, for: id, as: share)
                let batch = try await connection.call(
                    "plan.apply", ["plan_id": plan.planId], as: BatchAnswer.self)
                settle(share, for: id, as: nil)
                watchCopying(batch.batchId, of: playlist.name, from: share.fromName, connection)
                let coming = plan.summary.operations
                var line = "“\(playlist.name)” from \(share.fromName): \(coming) "
                    + (coming == 1 ? "song" : "songs")
                // The ones this library had already aren't copied a second time: the
                // playlist is given this library's own copies of them.
                if let here = plan.summary.alreadyHere, here > 0 {
                    line += here == coming
                        ? " (all here already, so nothing is copied)"
                        : " (\(here) here already, so not copied again)"
                }
                if let gone = plan.summary.gone, gone > 0 {
                    line += ", without \(gone) that \(gone == 1 ? "isn't" : "aren't") in "
                        + "\(share.fromName)'s library any more"
                }
                said.append(line)
            } catch {
                let stopped = (error as? RPCError)?.code == RPCError.closed
                let later = share.afterFailing(engineStopped: stopped)
                settle(share, for: id, as: later)
                // The engine gone (another profile chosen, say): it's taken up again when the library
                // is next opened, with nothing to tell.
                if stopped { break }
                // Let go of: the playlist made for it goes too, with nothing in it, or the next copy
                // would be named beside it.
                if later == nil, share.isAsked != true, let made = share.playlistId {
                    await deleteIfEmpty(made, connection)
                }
                guard engine?.connection === connection else { break }
                notice = "“\(share.playlistName)” from \(share.fromName) couldn't be copied: "
                    + error.localizedDescription
                    + (later == nil
                        ? " It isn't tried again: copy it once more from \(share.fromName)'s profile."
                        : " It's tried again the next time this profile is opened.")
            }
        }
        if !said.isEmpty, engine?.connection === connection {
            info = Info(
                title: "Playlists from other profiles",
                text: "Copying in " + said.joined(separator: "; ")
                    + ". Each playlist fills as its songs arrive, in a moment.")
        }
    }

    /// The songs of a playlist copied in from another profile, until each is here: one that
    /// couldn't be copied is said (2026-12-28: the playlist was short of it, with no word).
    private func watchCopying(_ batch: String, of name: String, from: String, _ connection: RPCConnection) {
        Task {
            guard let jobs = try? await untilOver(batch, of: Int.max, connection),
                engine?.connection === connection
            else { return }
            let failed = jobs.filter { !$0.worked }
            guard let first = failed.first else { return }
            let why = first.message ?? first.reason?.replacingOccurrences(of: "_", with: " ") ?? "It didn't work."
            notice = failed.count == 1
                ? "One of the songs of “\(name)” couldn't be copied from \(from)'s library: \(why)"
                : "\(failed.count) of the \(jobs.count) songs of “\(name)” couldn't be copied from "
                    + "\(from)'s library. The first: \(why)"
        }
    }

    /// A playlist that was made and never filled: deleted, if it's empty as the engine has it now.
    private func deleteIfEmpty(_ id: String, _ connection: RPCConnection) async {
        guard let now = try? await connection.call("listening.get", as: Listening.self),
            now.playlists.first(where: { $0.id == id })?.trackIds.isEmpty == true,
            let left = try? await connection.call(
                "playlist.delete", ["playlist_id": id], as: PlaylistsAnswer.self),
            engine?.connection === connection
        else { return }
        listening.playlists = left.playlists
        if let deleted = left.deletedPlaylists { listening.deletedPlaylists = deleted }
    }

    /// A playlist waiting for a profile, as it waits now; or, with nil, no longer.
    private func settle(_ share: PendingShare, for id: String, as now: PendingShare?) {
        var all = pendingShares
        guard let at = all[id]?.firstIndex(of: share) else { return }
        if let now { all[id]?[at] = now } else { all[id]?.remove(at: at) }
        if all[id]?.isEmpty == true { all[id] = nil }
        pendingShares = all
    }

    // MARK: Profiles

    private static let profilesKey = "profiles"

    /// The saved list; or, the first time, one profile with the library that was in use
    /// before there were profiles, named after this Mac's user.
    private static func savedProfiles() -> ProfileList {
        // Profile by profile (2026-12-23): one a newer build wrote is left out, not all of them.
        if let data = UserDefaults.standard.data(forKey: profilesKey), let saved = ProfileList.read(data) {
            return saved
        }
        // There and not to be read: put aside, never saved over by the new one made here.
        KeptRecords.putAside(profilesKey, in: .standard)
        return ProfileList(
            firstNamed: NSFullUserName(),
            libraryRoot: UserDefaults.standard.persistentDomain(forName: settingsDomain)?[rootKey]
                as? String)
    }

    private func saveProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: Self.profilesKey)
        }
        giveProfiles()
    }

    /// Every profile, for the engine (2026-11-06): a paired video app is told their hashes
    /// with the plugins at each sync, and says when there's one it hasn't been set up with.
    /// Given when sharing is switched on and whenever the profiles change. An engine from
    /// before it doesn't know the method; nothing else depends on it.
    private func giveProfiles() {
        guard let connection = engine?.connection else { return }
        let profiles = DeviceSetup.profiles(self.profiles)
        Task { _ = try? await connection.call("sharing.profiles", ["profiles": profiles]) }
    }

    /// Make a profile with a library folder of its own, and switch to it. The engine
    /// makes the library when it's first opened; nothing of anyone else's is touched.
    func addProfile(named name: String, libraryRoot: String, isChild: Bool = false, ratings: Set<String> = []) throws {
        let made = try profiles.add(name: name, libraryRoot: libraryRoot, isChild: isChild, ratings: ratings)
        saveProfiles()
        switchProfile(to: made.id)
    }

    /// Mark a profile as a child's, or take the mark off. A child's profile looks up
    /// only clean songs.
    func setChild(_ id: String, _ isChild: Bool) {
        profiles.setChild(id, isChild)
        saveProfiles()
        let current = id == profiles.currentId
        let again = current ? putAwayFoundSongs() : {}
        Task {
            await applyKids()
            again()
            await loadFollowedChannels()  // they aren't in a child's (`showsVideos`)
            // The plugins are another list for a child (never one for adults), and so are the downloads
            // carried on (2026-12-29: both stayed as they were until the app was opened again).
            guard current, id == profiles.currentId else { return }
            media.forget()
            await media.load(self)
            carryOnKeeps()
        }
    }

    /// Songs found before the profile in use was made a child's, or stopped being one, go from the
    /// pages they're on (2026-12-28: the explicit ones stayed, to play and to download, until the app was
    /// opened again). What's returned asks again for the pages that ask by themselves, once the engine knows.
    private func putAwayFoundSongs() -> () -> Void {
        let asking = [(whatsNew, "whatsNewCount"), (remixes, "remixesCount")].filter(\.0.hasAsked)
        for page in [whatsNew, find, remixes] { page.reset() }
        clearYouTubeSearch()
        closePlaylist()
        artistBrowser.reset()
        if !importing.folderIsWorking { importing.reset() }
        return {
            for (page, key) in asking {
                let count = UserDefaults.standard.integer(forKey: key)
                page.find([.library], count: count > 0 ? count : 50)
            }
        }
    }

    /// In a child's profile: let a song with no clean version be shown as it is, or not.
    func setAllowsExplicit(_ id: String, _ allows: Bool) {
        profiles.setAllowsExplicit(id, allows)
        saveProfiles()
        let again = id == profiles.currentId ? putAwayFoundSongs() : {}
        Task {
            await applyKids()
            again()
        }
    }

    /// In a child's profile: let Video Finder, Explore and channels in, or not.
    func setAllowsVideos(_ id: String, _ allows: Bool) {
        profiles.setAllowsVideos(id, allows)
        saveProfiles()
        Task {
            await applyKids()
            await loadFollowedChannels()
        }
    }

    /// Tell the engine whether the profile in use is a child's. The engine keeps no
    /// mark of its own: it's told each time it opens, and whenever the mark changes.
    private func applyKids() async {
        guard let connection = engine?.connection else { return }
        let profile = profiles.current
        do {
            _ = try await connection.call(
                "kids.set",
                ["on": profile.isChild, "allow_explicit": profile.allowsExplicit, "videos": profile.allowsVideos])
        } catch {
            notice = error.localizedDescription
        }
    }

    // MARK: TMDB (2026-11-05)

    /// Whether the computer has a TMDB key (Settings → Plugins → TMDB). Without one,
    /// everything is as it was before TMDB: no TMDB list, no language filter, no cast's photos; but
    /// a child's profile kept to some ratings shows nothing, since none is known (`TitleRules`).
    var tmdbHasKey: Bool { tmdbKey == true }
    /// The same, nil until the engine has said.
    private var tmdbKey: Bool? {
        didSet { media.tmdb = tmdbHasKey }
    }
    /// What TMDB said of the titles the pages list.
    let titles = TitleFilter()
    /// What each film's and series' page found for its Recommended row (2026-11-26), by the
    /// title: kept while the app runs, so a page opened again asks nothing (`PageRecommended`).
    @ObservationIgnored var pageRecommendedKept: [String: PageRecommended] = [:]

    /// What a page shows of its titles: by the original language chosen (Movie Finder and
    /// Series Finder), and in a child's profile by the ratings allowed.
    func titleRules(language: String) -> TitleRules {
        TitleRules.of(language: language, ratings: profiles.current.ratingsKept, key: tmdbKey)
    }

    // MARK: a child's ratings on what's here already (2026-12-24)

    /// What this profile shows of some films and series, by its ratings alone (`Sifted`): everything,
    /// unless it's a child's kept to some.
    func sifted<One>(_ all: [One], title: (One) -> MediaItem?) -> Sifted<One> {
        guard let decide = ratingDecision else { return Sifted(shown: all) }
        return Sifted(all, title: title, decide: decide)
    }

    /// How a title is decided by this profile's ratings; nil when it isn't kept to any.
    var ratingDecision: ((MediaItem) -> TitleRules.Decision)? {
        let rules = titleRules(language: OriginalLanguage.all)
        guard rules.ratings != nil else { return nil }
        return { [titles] in titles.decide($0, rules, languageToo: false) }
    }

    /// What a page of these is looked at again for: nothing, in a profile not kept to any rating.
    func askingRatings(_ items: [MediaItem?]) -> [String] {
        let rules = titleRules(language: OriginalLanguage.all)
        guard rules.ratings != nil else { return [] }
        return [titles.asking(rules, languageToo: false)] + items.map { $0?.id ?? "" }
    }

    /// Why TMDB couldn't say what some of these are rated, where this profile goes by it.
    func ratingsTrouble(of items: [MediaItem]) -> String? {
        let rules = titleRules(language: OriginalLanguage.all)
        guard rules.ratings != nil else { return nil }
        return titles.trouble(of: items, rules, languageToo: false)
    }

    /// Have their ratings asked for, where this profile goes by them.
    func lookAtRatings(of items: [MediaItem?]) {
        let rules = titleRules(language: OriginalLanguage.all)
        guard rules.ratings != nil else { return }
        titles.look(items.compactMap { $0 }.filter { !$0.id.isEmpty }, rules, languageToo: false, model: self)
    }

    /// Whether this profile's ratings allow a title, asked of TMDB if it isn't known yet and waited
    /// for as long as answers come. Not known is no.
    private func ratingsAllow(_ item: MediaItem) async -> Bool {
        guard ratingDecision != nil else { return true }
        lookAtRatings(of: [item])
        var patience = StillComing(most: 40)
        while ratingDecision?(item) == .waiting, patience.goesOn(titles.answers) {
            try? await Task.sleep(for: .milliseconds(150))
        }
        return ratingDecision.map { $0(item) == .show } ?? true
    }

    /// Whether the computer has a TMDB key: asked each time the engine opens. A question that fails
    /// leaves the answer from before; with none yet, it's asked again in a while.
    func readTMDB() async {
        if let said = try? await ask("tmdb.status", [:], as: TMDBStatus.self) {
            tmdbKey = said.hasKey
        } else if tmdbKey == nil {
            Task {
                try? await Task.sleep(for: .seconds(5))
                if tmdbKey == nil, engine?.connection != nil { await readTMDB() }
            }
        }
        // TMDB's genres, for its lists' menus (2026-11-11, TMDB the standard plugin).
        await media.readTMDBGenres(self)
    }

    /// Save the owner's TMDB key, once TMDB has taken it. Nil when it's saved; else why not.
    func connectTMDB(_ key: String) async -> String? {
        do {
            tmdbKey = try await ask("tmdb.connect", ["key": key], as: TMDBStatus.self).hasKey
            await media.readTMDBGenres(self)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func forgetTMDB() async {
        do {
            tmdbKey = try await ask("tmdb.forget", [:], as: TMDBStatus.self).hasKey
        } catch {
            notice = error.localizedDescription
        }
    }

    /// A rating ticked, or unticked, for a child's profile.
    func setRating(_ id: String, _ rating: String, allowed: Bool) {
        profiles.setRating(id, rating, allowed: allowed)
        saveProfiles()
    }

    func allowAnyRating(_ id: String) {
        profiles.allowAnyRating(id)
        saveProfiles()
    }

    /// A title TMDB gave by its own id ("tmdb:550": a person's film, the calendar's General)
    /// opened on its page in its Finder, by its IMDb id, which the plugins know it by. Cancelled (another
    /// was clicked meanwhile), it opens nothing and says nothing.
    func openFromTMDB(_ item: MediaItem) async {
        // Over the page it was clicked on, even if another is showing by the time TMDB answers.
        let base = pageShowing
        if item.id.hasPrefix("tt") {
            open(item, on: base)
            return
        }
        do {
            let found = try await ask("tmdb.imdb", ["type": item.type, "id": item.id], as: TMDBOpened.self)
            guard !Task.isCancelled else { return }
            guard let id = found.id else {
                notice = "TMDB doesn't know \(item.name) by the id the plugins use, so its page can't be opened."
                return
            }
            open(
                MediaItem(
                    id: id, type: item.type, name: item.name, poster: item.poster, posterShape: item.posterShape,
                    year: item.year, rating: item.rating, genres: item.genres),
                on: base)
        } catch {
            guard !Task.isCancelled else { return }
            notice = error.localizedDescription
        }
    }

    /// The Mac's own Music folder, where a new profile's library goes.
    static var musicFolder: String? {
        FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first?.path
    }

    func renameProfile(_ id: String, to name: String) throws {
        try profiles.rename(id, to: name)
        saveProfiles()
    }

    /// Take a profile off the list. Its library folder stays exactly where it is.
    func removeProfile(_ id: String) throws {
        try profiles.remove(id)
        UserDefaults.standard.removeObject(forKey: Self.settingsKey(id))
        saveProfiles()
        // Its devices, its watching and its devices' films go from the engine too (2026-12-23, the
        // second audit: its tablet went on syncing into nothing, for ever). Kept until the engine
        // has been told, should it not be running or not know how yet.
        let defaults = UserDefaults.standard
        let waiting = defaults.stringArray(forKey: ProfileSettings.profilesToForgetKey) ?? []
        defaults.set(waiting + [id], forKey: ProfileSettings.profilesToForgetKey)
        lookAtOtherProfilesSharing()
        Task { await forgetRemovedProfiles() }
    }

    /// The profiles removed whose devices the engine hasn't been told to forget yet
    /// (`sharing.forget_profile`): told now, each taken off the list once it has been.
    private func forgetRemovedProfiles() async {
        struct Forgot: Decodable { let devices: Int }
        let defaults = UserDefaults.standard
        for id in defaults.stringArray(forKey: ProfileSettings.profilesToForgetKey) ?? [] {
            guard engine?.connection != nil else { return }
            // One it couldn't forget whole (a file that can't be deleted) is asked again at the next
            // start; the ones after it are still told now (2026-12-24, a reader: their devices
            // stayed paired for ever behind it).
            guard (try? await ask("sharing.forget_profile", ["profile": id], as: Forgot.self)) != nil else { continue }
            let left = (defaults.stringArray(forKey: ProfileSettings.profilesToForgetKey) ?? []).filter { $0 != id }
            defaults.set(left, forKey: ProfileSettings.profilesToForgetKey)
        }
    }

    /// The other profiles with syncing on, while the one that's open has it off (2026-12-23): said
    /// on Settings → Sync and in the bear's menu (`MenuBarSync.offHere`). Looked at when a profile
    /// is opened or removed and when the switch changes, never as a page is drawn: each is a whole
    /// profile's settings.
    private(set) var otherProfilesSharing: [String] = []

    func lookAtOtherProfilesSharing() {
        let defaults = UserDefaults.standard
        let names = defaults.bool(forKey: Self.sharingKey) ? [] : profiles.profiles.filter {
            $0.id != profiles.currentId
                && (defaults.dictionary(forKey: Self.settingsKey($0.id))?[Self.sharingKey] as? Bool) == true
        }.map(\.name)
        if names != otherProfilesSharing { otherProfilesSharing = names }
    }

    /// Change who the app is open for: their library, playlists, sign-ins and settings.
    /// The profile being left is put away exactly as it is, and nothing is deleted.
    /// Its downloads still waiting carry on when it's switched back to.
    func switchProfile(to id: String) {
        guard id != profiles.currentId, profiles.profile(id) != nil else { return }
        // A film that's open is noted in the records of the profile being left, and nothing of it, or of
        // one still being joined or looked for, goes on in the next one's.
        closeFilm()
        keepQueue()
        queueIsBack = false  // what's kept now is this profile's; the next one's is put back
        player.stop()
        tellListeningForGood()
        // Anything waiting to be written belongs to the profile being left: it goes into the
        // settings before they're put away, so nothing of it is lost and nothing of it can
        // land in the next profile's (`Records`).
        foldPlaceNow()
        saver.flush()
        putAwaySettings(of: profiles.currentId)
        profiles.switchTo(id)
        saveProfiles()
        forgetUndos()
        bringBackSettings(of: id)
        clearForAnotherLibrary()
        retry()  // an engine serves one library and one profile: a new one starts
    }

    private static var settingsDomain: String {
        Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    }

    private static func settingsKey(_ id: String) -> String { "profileSettings.\(id)" }

    private func putAwaySettings(of id: String) {
        let all = UserDefaults.standard.persistentDomain(forName: Self.settingsDomain) ?? [:]
        UserDefaults.standard.set(ProfileSettings.toKeep(all), forKey: Self.settingsKey(id))
    }

    private func bringBackSettings(of id: String) {
        let all = UserDefaults.standard.persistentDomain(forName: Self.settingsDomain) ?? [:]
        let theirs = UserDefaults.standard.dictionary(forKey: Self.settingsKey(id)) ?? [:]
        let changes = ProfileSettings.changes(from: all, to: theirs)
        for key in changes.remove { UserDefaults.standard.removeObject(forKey: key) }
        for (key, value) in changes.set { UserDefaults.standard.set(value, forKey: key) }
    }

    /// Nothing of the last profile's stays on screen while the next one's is read.
    private func clearForAnotherLibrary() {
        media.forget()
        episodeToChoose = nil
        (library, everything, downloaded, videos, newestSongs) = (.empty, .empty, [], [], [])
        (listening, favourites, heard, status, root) = (.empty, [], [], nil, nil)
        (libraryWarnings, setAsideRoom) = ([], nil)
        forgetRuns()
        (pending, starting, startProblems) = ([], [], [:])
        (videoFor, noVideoFor, videoProblems) = ([:], [:], [:])
        (queueStatus, accounts, accountNote, signingIn) = (nil, nil, nil, false)
        (connectingLastfm, lastfmNote) = (false, nil)
        (sharing, sharingNote, deviceCode, justAdded, rebuilt) = (nil, nil, nil, nil, nil)
        syncingFailed = false
        pasting.reset()  // what was found went by the last profile's ratings
        (auto, batch, deletingDownloads, removingDownloads, lastAuto) = (nil, nil, nil, nil, nil)
        (deletingNow, dailyCapAsked) = ([], nil)
        (removedLog, puttingBack, removedAsked, removedLook) = ([], [], false, .asking)
        searchText = ""
        clearYouTubeSearch()
        libraryVersion += 1
        for page in [whatsNew, find, remixes] { page.reset() }
        (foundPlaylists, playlistsProblem, playlistsNote, playlistsAsked) = ([], nil, nil, false)
        playlistsNewest.putAway()
        (findingPlaylists, playlistsStamp) = (false, nil)
        closePlaylist()
        importing.reset()
        forgetTransfer()
        (picturesAsked, picturesMissed) = ([], [])  // each profile keeps the pictures it found
        artistBrowser.reset()
        trail.clearAll()
        artistCameFrom = nil
        stremio.reset()
        (watchingGiven, watchingLook) = ([:], nil)  // the next engine is given everything afresh
        leaveKeeps()
        for key in Array(pageChanges.keys) { forgetPageChange(key) }
        player.readSettings()
        film.readSettings()
        youtubeQueue = Self.savedYouTubeQueue()  // the next profile's own
        youtubePlayed = Self.savedResults(Self.youtubePlayedKey)
        lastTrack = nil
        // The next profile's own records of what's watched and liked, read afresh: kept
        // only in memory, the last profile's showed in the next one (the owner, 2026-10-16:
        // a Stremio import into D showed in C), and anything C saved would have written
        // D's records over C's own.
        noteRecordsCopy()  // the next profile's day's copy, as its records stand before any change
        readRecords()
        followWatchlist()
        (seriesEpisodes, relearned) = ([:], [:])
        channelNews = ChannelNews.load(from: channelNewsFile)  // the next profile's own
        (uploadsUnasked, seriesFailed) = (false, [])
        seriesRead += 1
        changedRecords()  // the next profile's: nothing worked out from the last one's holds
        recountWatched()
    }

    /// The profile's own records, read afresh from its settings: what's watched and liked, how
    /// far each film got, Home's layout and the channels' pictures. When another profile is
    /// opened, and after an import has written them. One list for both: until 2026-11-16 the
    /// import kept a copy of its own, which had left out Home's layout and the channels'
    /// pictures, so those showed what was there before the import until the app was reopened.
    private func readRecords() {
        keepDownloadsSeparate =
            UserDefaults.standard.object(forKey: "keepDownloadsSeparate") as? Bool ?? true
        homeLayout = Self.keptHomeLayout()
        history = WatchHistory.saved()
        mediaFavourites = MediaFavourites.saved()
        thumbsDown = ThumbsDown.saved()
        rowRemovals = RowRemovals.saved()
        watchlist = Watchlist.saved()
        finished = Self.keptFinished()
        seriesProgress = SeriesProgress.saved()
        markedTitles = MarkedTitles.saved()
        showsWatched = WatchedShown.saved()
        usualWay = UsualWay.saved()
        begun = PartWatched.saved()
        namedAt = nil  // another profile's, or another day's: its unknown titles are looked for
        channelPictures = ChannelPictures.saved()
        notSuggested = NotSuggested.saved()
        takeLeftPlace()
    }

    private func open(_ folder: URL) async {
        guard let serving = engine else { return }
        let connection = serving.connection
        // Another profile chosen while this one's library was opening has an engine of its own
        // (2026-12-24, a reader): what's left of this opening is let go, so its failing isn't said
        // over the other's page, and nothing of it is done with the other's engine.
        let stillThisOne = { self.engine === serving }
        phase = .loading
        do {
            if profiles.current.isNew, profiles.current.libraryRoot == folder.path {
                // A new profile's library: the engine makes it, once.
                let id = profiles.currentId
                _ = try await connection.call("library.init", ["root": folder.path])
                profiles.libraryMade(for: id)
                saveProfiles()
            }
            // The engine of the app's last time may still be stopping, and has the library
            // till it's gone: waited for, behind the bear, before it's called a problem (the
            // owner, 2026-10-17, met that screen on reopening). Its twenty seconds begin only once
            // it has done with what it was asked last, which on a busy disk can take a minute: so a
            // minute and a half (2026-12-24; half a minute until then).
            var waited = 0
            while true {
                do {
                    _ = try await connection.call("library.open", ["root": folder.path])
                    break
                } catch let error as RPCError where error.code == RPCError.locked && waited < 90 {
                    waited += 1
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            guard stillThisOne() else { return }
            Bench.mark("the library was opened")
            if profiles.libraryOpened(folder.path, for: profiles.currentId) { saveProfiles() }
            // Before anything is looked up: a child's profile finds only clean songs.
            await applyKids()
            Bench.mark("the profile's kind was told")
            await readTMDB()
            await loadFollowedChannels()
            guard stillThisOne() else { return }
            Bench.mark("the followed channels were read")
            try await load()
            guard stillThisOne() else { return }
            phase = .ready
            tellListening()  // what was held while there was no engine to tell (`stopEngine`)
            askForLyricsAgain()
            Task { await giveRecordsCopy() }  // taken when the records were read
            // A paired video app's watching: what devices sent while the app was shut is
            // taken before the first page shows (Home's Continue Watching), and the engine is
            // given every profile's at the end.
            await takeWatching()
            guard stillThisOne() else { return }
            Bench.mark("what devices sent was taken")
            // The first page has what it shows: the loading screen may go, and the rest is
            // done behind the page (2026-12-09, the owner: "is there any way to improve the
            // opening time of the app"), as it always was after a switch of profile. Until
            // then it waited for all of it, sharing and every profile's watching included.
            bearMayGo()
            readStatus()
            // Downloads asked for before the app was last closed carry on in the engine.
            await refreshDownloads()
            guard stillThisOne() else { return }
            watchDownloads()
            watchDailyLimit()
            Task { await takeUpRuns() }
            loadAccounts()
            loadSettings()  // where kept movies and videos go, for the pages that list them
            await tellKeeping()  // before anything of the films' cache is cleared
            guard stillThisOne() else { return }
            carryOnKeeps()
            // Sharing is this profile's own switch in Settings, off until it's switched
            // on there. The engine never shares by itself: it's told each time.
            if sharingWanted, let connection = engine?.connection {
                await applySharing(true, connection)
            } else {
                loadSharing()  // off: Settings still lists the paired devices
            }
            guard stillThisOne() else { return }
            Bench.mark("sharing was told")
            await receiveShares()
            await giveWatching(all: true)
            guard stillThisOne() else { return }
            Bench.mark("every profile's watching was given")
            readStatus(warnings: true)
            // What's downloaded, so Home's cards play what's here (2026-12-23: known only once
            // Movies/Series or a title's page had been opened). Last, behind everything else.
            lookAtOtherProfilesSharing()
            await forgetRemovedProfiles()  // any removed while it wasn't running
            filmTitlesGiven = nil  // a new engine knows none of them
            if !keptShelfLooked { await lookAtKeptFilms() } else { await giveFilmTitles() }
            guard stillThisOne() else { return }
            // A series a device sent only as its watched episodes, to this profile while it was put
            // away: looked for by name now, as after a sync while it's open (2026-12-24: it waited
            // for the hour's reading).
            nameUnknownWatched()
        } catch {
            guard stillThisOne() else { return }
            phase = .failed(error.localizedDescription)
        }
        bearMayGo()
    }

    /// Read the library again. If it can't be, the page stays as it is and it's tried twice
    /// more (`Rereading`); then it's said once, until a reading works, or each time when the
    /// owner `asked` for it (File → Refresh).
    func reload(asked: Bool = false) async {
        guard phase == .ready, rebuilding == nil else { return }  // it's read again when that's done
        readings += 1
        await read(mine: readings, serving: engine, asked: asked, waits: Rereading.waits)
        readStatus()
    }

    /// How many songs wait for a review, which the sidebar says. Nothing waits for it: until
    /// 2026-12-23 the loading screen did, and every reading of the library looked for the warnings
    /// too, which nobody was shown. Those are looked for only `warnings` asks, since it runs a
    /// program of macOS's.
    private func readStatus(warnings: Bool = false) {
        guard let connection = engine?.connection else { return }
        Task {
            guard let found = try? await connection.call(
                "library.status", warnings ? ["warnings": true] : [:], as: LibraryStatus.self),
                engine?.connection === connection
            else { return }
            status = found
            if warnings { libraryWarnings = found.saysOfTheFolder }
        }
    }

    /// Settings has been opened: the warnings as they are now, and the room songs set aside take.
    func askWarnings() {
        guard phase == .ready, let connection = engine?.connection else { return }
        readStatus(warnings: true)
        Task {
            let found = try? await connection.call("library.set_aside", as: SetAside.self)
            if let found, engine?.connection === connection, found != setAsideRoom { setAsideRoom = found }
        }
    }

    /// One reading, and if it fails the next after the first of `waits`, on its own: whoever asked
    /// (a download that arrived, an edit) doesn't wait for that.
    private func read(mine: Int, serving: EngineProcess?, asked: Bool, waits: [Double]) async {
        // The engine stopped (the window says so), another library is being opened, or a newer
        // reading has taken over from this one.
        let stillWanted = { self.phase == .ready && self.engine === serving && self.readings == mine }
        do {
            // File → Refresh looks at every file first; any other reading is answered at once from
            // what the engine knows, and it says so if a look afterwards finds a difference.
            try await load(looking: asked)
            readingFailed = false
        } catch {
            Self.libraryLog.error("The library couldn't be read again: \(error.localizedDescription)")
            guard stillWanted() else { return }
            guard let wait = waits.first else {
                if asked || !readingFailed { notice = Rereading.words(error.localizedDescription) }
                readingFailed = true
                return
            }
            Task {
                try? await Task.sleep(for: .seconds(wait))
                guard stillWanted() else { return }
                await read(mine: mine, serving: serving, asked: asked, waits: Array(waits.dropFirst()))
            }
        }
    }

    /// How many times the library has been read again: the newest is the one that's tried again.
    @ObservationIgnored private var readings = 0
    /// How many readings, and sortings of what was read, have been asked for (`load`, `arrange`).
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var arrangings = 0
    /// The songs as they were last read, which may still be being sorted.
    @ObservationIgnored private var newestSongs: [Track] = []
    /// The last reading failed for good, and that has been said.
    @ObservationIgnored private var readingFailed = false
    private static let libraryLog = Logger(subsystem: "org.musicorganizer.app", category: "library")

    private func load(looking: Bool = false) async throws {
        guard let connection = engine?.connection else { return }
        loads += 1
        let mine = loads
        let list = try await connection.call(
            "library.tracks", looking ? ["look": true] : [:], as: TrackList.self)
        guard engine?.connection === connection else { return }  // another library's by now
        guard loads == mine else {
            // A newer reading was asked for, which has what this has; unless it was answered while
            // the files were still being looked at.
            if looking { try await load() }
            return
        }
        Bench.mark("the songs were listed")
        root = URL(fileURLWithPath: list.root)
        player.root = root
        // Before the songs are sorted: it says which downloads were moved into the library.
        if let found = try? await connection.call("listening.get", as: Listening.self),
            engine?.connection === connection
        {
            listening = found
            favourites = Set(found.favourites)
            heard = Set(found.heard ?? [])
            playsVersion += 1
        }
        guard engine?.connection === connection, loads == mine else { return }
        await arrange(list.tracks)
        Bench.mark("the songs were sorted")
    }

    /// Sort the songs into what each part of the app shows.
    /// The newest one asked for is the one that's shown: two sorted at once may end in either
    /// order, and an older one put songs back where they had been. Another library's never is.
    private func arrange(_ read: [Track]? = nil) async {
        if let read { newestSongs = read }
        let tracks = newestSongs
        arrangings += 1
        let (mine, serving) = (arrangings, engine)
        let separate = keepDownloadsSeparate
        let moved = Set(listening.library ?? [])
        let sorted = await Task.detached {
            () -> (all: Library, main: Library, downloads: [Track], videos: [Track]) in
            // A download is in the main library once the owner moved it there, or when
            // downloads aren't kept apart at all.
            let inMain: (Track) -> Bool = {
                !$0.isDownload || !separate || ($0.trackId.map(moved.contains) ?? false)
            }
            return (
                Library(tracks: tracks),
                // A video is never among the songs, albums or artists: it has its own list.
                Library(tracks: tracks.filter { !$0.isVideo && inMain($0) }),
                tracks.filter { $0.isDownload && !(separate && inMain($0)) }
                    .sorted { ($0.acquired ?? "", $1.path) > ($1.acquired ?? "", $0.path) },
                tracks.filter { $0.isVideo && inMain($0) }
                    .sorted(keyed: { (sortKey($0.title), $0.path) }) { $0 < $1 }
            )
        }.value
        guard arrangings == mine, engine === serving else { return }
        if artistBrowser.info != nil {
            let all = sorted.all
            artistBrowser.lost(everything.tracks.filter { $0.trackId != nil && all.now($0) == nil }, from: all)
        }
        everything = sorted.all
        library = sorted.main
        libraryVersion += 1
        downloaded = sorted.downloads
        videos = sorted.videos
        refreshPlayer()
    }

    /// What's playing and what's to come, as the library has them now (2026-12-23). The lyrics
    /// go by the song's file: with a new place, or lyrics it hadn't, they're asked for again.
    private func refreshPlayer() {
        if !queueIsBack { putQueueBack() }
        let before = player.current
        player.refresh(with: everything)
        lookOnceMore()
        guard let before, let now = player.current, now != before, lyrics.trackPath == before.path,
            now.path != before.path || now.lyrics != before.lyrics
        else { return }
        showLyrics(for: now)
        // Those of the video that's showing were timed to it, and are wanted again.
        if let showing = player.video { showLyrics(forVideo: showing) }
    }

    /// A reading was without a song of the queue: one more, in ten seconds, tells a song that was
    /// deleted from one whose file was being changed at that moment (`PlayQueue.refresh`).
    private func lookOnceMore() {
        guard player.queue.isWithoutSome, lookingOnceMore == nil else { return }
        lookingOnceMore = Task {
            try? await Task.sleep(for: .seconds(10))
            lookingOnceMore = nil
            if player.queue.isWithoutSome { await reload() }
        }
    }
    @ObservationIgnored private var lookingOnceMore: Task<Void, Never>?

    // MARK: the queue, kept between openings of the app (2026-12-23)

    /// What was kept for this profile has been put back (or something was already playing by
    /// then): from there on what's in the player is what's kept.
    @ObservationIgnored private var queueIsBack = false
    @ObservationIgnored private var queueToKeep: Task<Void, Never>?

    /// The queue changed, or was paused: kept in a few seconds, with whatever else has changed
    /// by then.
    private func keepQueueSoon() {
        guard queueIsBack, queueToKeep == nil else { return }
        queueToKeep = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.keepQueue() }
        }
    }

    /// The queue, its place, shuffle and repeat go into the profile's settings (written off the
    /// main thread, as the records are). A video watched as itself isn't kept: it's in Home's
    /// Continue Watching.
    private func keepQueue() {
        queueToKeep?.cancel()
        queueToKeep = nil
        guard queueIsBack else { return }
        let kept = player.queue.kept(at: player.placeToKeep) { !isOwnVideo($0.videoId) }
        saver.save(KeptQueue.key) { kept.save() }
    }

    /// As it was left, paused: once the library has been read, since its songs come from there.
    private func putQueueBack() {
        guard player.current == nil else {
            queueIsBack = true
            return
        }
        guard let kept = KeptQueue.saved() else {
            queueIsBack = true
            player.putBack(PlayQueue(), at: 0)  // a profile's first time: not the last one's shuffle and repeat
            return
        }
        // A library with nothing in it (its drive not there yet, say): what's kept waits.
        if kept.needsLibrary, everything.tracks.isEmpty { return }
        queueIsBack = true
        let back = PlayQueue.putBack(kept, from: everything)
        player.putBack(back.queue, at: back.seconds)
    }

    /// Up Next's ✕ and Clear. A song put there with a Queue button leaves the Queue page too.
    func takeOutOfUpNext(_ lines: [PlayQueue.Coming]) {
        player.remove(coming: Set(lines.map(\.id)))
        let found = Set(lines.compactMap(\.track.videoId))
        guard youtubeQueue.contains(where: { found.contains($0.videoId) }) else { return }
        youtubeQueue.removeAll { found.contains($0.videoId) }
        saveYouTubeQueue()
    }

    /// Whether a downloaded song or video has been moved into the main library.
    func isMoved(_ track: Track) -> Bool {
        track.trackId.map { (listening.library ?? []).contains($0) } ?? false
    }

    /// Move downloads into the main library's lists, or back under Downloads. No file
    /// moves: it's where they're listed.
    func moveDownloads(_ trackIds: [String], toLibrary: Bool) {
        let ids = trackIds.filter { !$0.isEmpty }
        guard !ids.isEmpty, let connection = engine?.connection else { return }
        Task {
            do {
                let moved = try await connection.call(
                    "listening.move",
                    ["track_ids": ids, "to": toLibrary ? "library" : "downloads"],
                    as: MovedAnswer.self)
                listening.library = moved.library
                await arrange()
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func discoverSaid(_ token: String?, done: Int, of: Int, found: [DiscoverPick]) {
        let wanted = found.filter { !notSuggested.ids.contains($0.videoId) }
        for page in [whatsNew, find, remixes] {
            page.progress(token, done: done, of: of, found: wanted)  // one asking's, by its token
        }
    }

    // MARK: a profile's export and import (Settings → Profile; the engine's `transfer`)

    /// What this profile has to export, for the tick-boxes.
    private(set) var profileContents: ProfileContents?
    /// An export or an import under way, and how the last one ended.
    private(set) var transfer: TransferStatus?
    /// The export chosen to import from, and what it would bring.
    private(set) var importFolder: URL?
    private(set) var importPreview: TransferSummary?
    private(set) var transferProblem: String?
    /// An export or an import was asked for, and the engine hasn't said yet that it's at it: its button
    /// and the tick-boxes wait (2026-12-29: a second click was told an import was going already, in
    /// place of how it was going).
    private(set) var transferStarting = false
    /// What was ticked for the import under way: one that stopped part way is looked at again by it.
    @ObservationIgnored private var importParts: [String] = []
    @ObservationIgnored private var transferWatch: Task<Void, Never>?
    /// Goes up when the library or the profile changes: an answer asked for before is another's.
    @ObservationIgnored private var transferRound = 0
    /// Goes up then, and at each look at an export: an answer for other tick-boxes isn't shown either.
    @ObservationIgnored private var previewRound = 0

    /// Another library, or another profile's: how its last export or import ended isn't this one's, nor
    /// is what the chosen export would bring (2026-12-24). The export chosen stays chosen, since the page
    /// itself says to make a new profile, switch to it and import there: what it would bring here is
    /// worked out when the page is next shown (`MovingSettings`).
    private func forgetTransfer() {
        // One still under way is cut off by it: said, since what it was making isn't whole.
        if let kind = transfer?.working?.kind { notice = TransferStatus.cutOff(kind) }
        transferWatch?.cancel()
        (transferRound, previewRound) = (transferRound + 1, previewRound + 1)
        (transfer, importPreview, transferProblem, transferStarting) = (nil, nil, nil, false)
    }

    func loadProfileContents() {
        Task { profileContents = try? await ask("profile.contents", [:], as: ProfileContents.self) }
    }

    /// Ask where, then export what's ticked into a new folder there.
    func exportProfile(parts: [String]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose where the export goes: a drive, or a folder. A new folder is made there for it."
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        transferProblem = nil
        // An export is packed from the settings themselves, not from the records in memory
        // (`SettingsCarrier.pack`): whatever is waiting goes into them first (`Records`).
        saver.flush()
        let mine = transferRound
        transferStarting = true
        Task {
            do {
                _ = try await ask(
                    "profile.export",
                    ["folder": url.path, "parts": parts, "profile": profiles.current.name,
                     "app": SettingsCarrier.pack()],
                    as: Empty.self)
                guard mine == transferRound else { return }
                watchTransfer("export")
            } catch {
                guard mine == transferRound else { return }
                (transferStarting, transferProblem) = (false, error.localizedDescription)
            }
        }
    }

    /// Ask for an export's folder, and say what importing it would bring.
    func chooseExportToImport(parts: [String]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder an export made (it has export.json in it)."
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importFolder = url
        previewImport(parts: parts)
    }

    /// What the chosen export would bring, with these parts ticked. Nothing is written.
    /// `afterStop`: of an import that stopped part way, whose own reason stays the one that's shown, with
    /// Import there for the rest (2026-12-29: with its drive gone, it was said to be no export at all).
    func previewImport(parts: [String], afterStop: Bool = false) {
        guard let folder = importFolder else { return }
        if !afterStop { (importPreview, transferProblem) = (nil, nil) }
        previewRound += 1
        guard !parts.isEmpty else { return }
        let mine = previewRound
        Task {
            do {
                let found = try await ask(
                    "profile.import", ["folder": folder.path, "parts": parts, "dry_run": true],
                    as: TransferSummary.self)
                guard mine == previewRound else { return }
                importPreview = found
            } catch {
                guard mine == previewRound, !afterStop else { return }
                (importFolder, transferProblem) = (nil, error.localizedDescription)
            }
        }
    }

    func forgetImport() {
        previewRound += 1
        (importFolder, importPreview, transferProblem) = (nil, nil, nil)
    }

    /// Bring the chosen export into this profile.
    func importProfile(parts: [String]) {
        guard let folder = importFolder, !transferStarting else { return }
        transferProblem = nil
        previewRound += 1  // what it would bring, still being worked out, is no answer once it has come
        let mine = transferRound
        (transferStarting, importParts) = (true, parts)
        Task {
            do {
                _ = try await ask(
                    "profile.import", ["folder": folder.path, "parts": parts], as: Empty.self)
                guard mine == transferRound else { return }
                watchTransfer("import")
            } catch {
                guard mine == transferRound else { return }
                (transferStarting, transferProblem) = (false, error.localizedDescription)
            }
        }
    }

    /// Asked once a second while an export or an import runs, until it has ended.
    private func watchTransfer(_ kind: String) {
        transferWatch?.cancel()
        transferWatch = Task {
            while !Task.isCancelled {
                let said = try? await ask("profile.transfer", [:], as: TransferStatus.self)
                guard !Task.isCancelled else { return }
                guard let said, !TransferStatus.wasCutOff(said) else {
                    // The engine stopped, and the export or import with it (2026-12-24).
                    (transfer, transferProblem, transferStarting) = (nil, TransferStatus.cutOff(kind), false)
                    return
                }
                (transfer, transferStarting) = (said, false)
                if said.working == nil {
                    if let last = said.last, last.kind == "import" {
                        // One that stopped part way brought some of it in all the same (2026-12-28), what's
                        // watched and the plugins among it (2026-12-29: they were left in the engine).
                        await takeImportedSettings()
                        await reload()
                        await reloadListening()
                        await loadFollowedChannels()
                        if let added = last.summary?.addons, added > 0 {
                            media.forget()
                            await media.load(self)
                        }
                        guard !Task.isCancelled else { return }
                        if last.ok {
                            (importFolder, importPreview) = (nil, nil)
                        } else {
                            previewImport(parts: importParts, afterStop: true)  // what's left of it to bring
                        }
                    }
                    loadProfileContents()
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// The app's own settings an import brought back (`SettingsCarrier`: only the ones
    /// it names are ever taken). Some show once the app has been reopened.
    private func takeImportedSettings() async {
        guard let connection = engine?.connection,
            let answer = try? await connection.call("profile.transfer"),
            let said = try? JSONSerialization.jsonObject(with: answer) as? [String: Any],
            let last = said["last"] as? [String: Any], let summary = last["summary"] as? [String: Any],
            let app = summary["app"] as? [String: Any]
        else { return }
        // An import writes the settings themselves and the records are read back from them:
        // whatever was waiting goes in first, so a late write can't land on top of what was
        // brought back (`Records`).
        saver.flush()
        SettingsCarrier.unpack(app)
        readRecords()
        // An export from before 2026-12-20 brings new episodes by the old rule, and Watchlist
        // titles with no time (2026-12-21, found by a review).
        followWatchlist()
        changedRecords()
        recountWatched()  // the green checks (2026-12-24, a reader: as they were until the next mark)
    }

    private func engineSaid(_ method: String) async {
        switch method {
        case "library.changed": await reload()
        case "queue.state":
            // The queue's worker started or stopped: at the daily limit, say.
            await refreshQueueStatus()
            await refreshDownloads()
        case "sharing.changed":  // a device was paired, or has synced
            loadSharing()
            if deviceFilmsShown || deviceFilms.isAwaited || !deviceFilmsKnown { await lookAtDeviceFilms() }
        case "listening.changed": await reloadListening()  // what was done on a phone
        case "watching.changed": await takeWatching()  // what a video app sent
        case "review.changed": readStatus()
        default: break
        }
    }

    // MARK: what the screens show

    var songs: [Track] { library.search(searchText) }
    var albums: [Album] { library.albums(matching: searchText) }

    func songs(in collection: [Track]) -> [Track] { library.filter(collection, searchText) }

    // MARK: favourites, play counts, playlists (kept by the engine in the library)

    func isFavourite(_ track: Track) -> Bool {
        track.trackId.map(favourites.contains) ?? false
    }

    /// The songs among these that can't have a heart or go in a playlist, said (2026-12-28: with several
    /// picked they were left out without a word).
    func sayLeftOut(of tracks: [Track]) {
        guard let said = PutInByHand.leftOut(of: tracks) else { return }
        if tracks.contains(where: { $0.trackId != nil }) {
            info = Info(title: "Some Songs Were Left Out", text: said)
        } else {
            notice = said
        }
    }

    func setFavourite(_ tracks: [Track], _ on: Bool) {
        let ids = tracks.compactMap(\.trackId)
        if on { sayLeftOut(of: tracks) }
        for id in ids {  // shown at once; the engine's answer then settles it
            if on { favourites.insert(id) } else { favourites.remove(id) }
        }
        let mine = heartsAsked.next()
        change { connection in
            let answer = try await HeartsTogether.set(ids, on: on) { params in
                try await connection.call("listening.favourite", params, as: FavouritesAnswer.self)
            }
            // Another heart clicked meanwhile is shown already, and isn't in this answer.
            guard let answer, self.heartsAsked.isNewest(mine) else {
                // An engine asked for one at a time may have answered that one part way through.
                if ids.count > 1 { await self.reloadListening() }
                return
            }
            self.listening.favourites = answer.favourites
            self.favourites = Set(answer.favourites)
        }
    }
    @ObservationIgnored private var heartsAsked = NewestAsked()

    private func countPlay(of track: Track) {
        if track.trackId == nil, let videoId = track.videoId {
            // A song from YouTube, heard to its end: it gets the red checkmark, for good.
            heard.insert(videoId)
            change { connection in
                _ = try await connection.call(
                    "listening.heard", ["video_id": videoId], as: HeardCount.self)
            }
            return
        }
        guard let id = track.trackId else { return }
        change { connection in
            let count = try await connection.call(
                "listening.played", ["track_id": id], as: PlayCount.self)
            self.listening.plays[id] = count
            self.playsVersion += 1
        }
    }

    /// The player spent this much more time playing a song. A song played from the
    /// service isn't the owner's, and has nothing to keep its time by.
    ///
    /// The engine isn't told at once. It saves the library's records for each telling,
    /// which takes it a tenth of a second, and it answers the app's requests in turn:
    /// told at the moment of a skip, the next song's lyrics waited behind that save
    /// (measured 2026-10-10). So the time is held here and told a few seconds later,
    /// when nothing is waiting, with whatever else has been held by then.
    private func countListening(of track: Track, _ seconds: Double) {
        guard let id = track.trackId else { return }
        heldListening[id, default: 0] += seconds
        guard listeningToTell == nil else { return }
        listeningToTell = Task { [weak self] in
            try? await Task.sleep(for: Self.listeningWait)
            if !Task.isCancelled { self?.tellListening() }
        }
    }

    /// Time that couldn't be told is held again, and goes with whatever is told next, or as
    /// the app quits (2026-12-23: it was let go of before it was told, and lost if that failed).
    private func tellListening() {
        listeningToTell = nil
        guard !heldListening.isEmpty, let connection = engine?.connection else { return }
        let held = heldListening
        heldListening = [:]
        let library = profiles.current.libraryRoot
        Task {
            for (id, seconds) in held {
                do {
                    let total = try await connection.call(
                        "listening.listened", ["track_id": id, "seconds": seconds],
                        as: ListenedTotal.self)
                    listening.listened = (listening.listened ?? [:])
                        .merging([id: total.seconds]) { _, new in new }
                } catch {
                    // With another library opened meanwhile, this has nowhere to go.
                    if profiles.current.libraryRoot == library { heldListening[id, default: 0] += seconds }
                    Self.libraryLog.error("Listening time wasn't kept: \(error.localizedDescription)")
                }
            }
            listenedVersion += 1
        }
    }

    /// The engine is about to stop, or to open another library: the time held, and what
    /// the song that's playing has added since, is sent now without waiting for an
    /// answer. The engine deals with its requests in the order they were sent, so the
    /// time is kept, and kept with the library it was listened in.
    private func tellListeningNow() {
        listeningToTell?.cancel()
        listeningToTell = nil
        if let untold = player.listenedUntold(), let id = untold.track.trackId {
            heldListening[id, default: 0] += untold.seconds
        }
        // Without an engine (it stopped by itself), it's held for the one that's started next.
        guard let connection = engine?.connection else { return }
        heldListening = heldListening.filter { id, seconds in
            !connection.tell("listening.listened", ["track_id": id, "seconds": seconds])
        }
    }

    /// Another library is about to be opened: what can't be told now has nowhere to go.
    private func tellListeningForGood() {
        tellListeningNow()
        heldListening = [:]
    }

    /// A paired phone made a playlist, put a song in one, or said how long it has been
    /// listening: the playlists and listening time are read again.
    /// Try Again beside the deleted playlists, which come with it.
    func readListeningAgain() { Task { await reloadListening() } }

    private func reloadListening() async {
        guard let connection = engine?.connection,
            let found = try? await connection.call("listening.get", as: Listening.self)
        else { return }
        listening = found
        favourites = Set(found.favourites)
        playsVersion += 1
        listenedVersion += 1
    }

    func playlist(_ id: String) -> Playlist? { listening.playlists.first { $0.id == id } }

    func tracks(in playlist: Playlist) -> [Track] { everything.tracks(withIDs: playlist.trackIds) }

    /// Ask for a name, then make the playlist (with `tracks` in it, if any).
    func newPlaylist(with tracks: [Track] = []) {
        namePrompt = NamePrompt(title: "New Playlist", button: "Create", name: "") { name in
            let ids = tracks.compactMap(\.trackId)
            self.sayLeftOut(of: tracks)
            self.change { connection in
                var answer = try await connection.call(
                    "playlist.create", ["name": name], as: PlaylistsAnswer.self)
                if !ids.isEmpty, let made = answer.playlists.last {
                    answer = try await connection.call(
                        "playlist.set_tracks", ["playlist_id": made.id, "track_ids": ids],
                        as: PlaylistsAnswer.self)
                }
                self.listening.playlists = answer.playlists
            }
        }
    }

    func rename(_ playlist: Playlist) {
        namePrompt = NamePrompt(title: "Rename Playlist", button: "Rename", name: playlist.name) {
            name in
            self.playlistCall("playlist.rename", ["playlist_id": playlist.id, "name": name])
        }
    }

    func delete(_ playlist: Playlist) {
        playlistCall("playlist.delete", ["playlist_id": playlist.id])
    }

    /// Save a playlist as a file another player can open (an .m3u8: the songs' own
    /// files, by where they are on this Mac, in the playlist's order). The app only asks
    /// where; the engine writes it, and never over a file that's there.
    func export(_ playlist: Playlist) {
        let panel = NSSavePanel()
        panel.title = "Export Playlist"
        panel.prompt = "Export"
        panel.nameFieldStringValue = playlist.name + ".m3u8"
        if let kind = UTType(filenameExtension: "m3u8") { panel.allowedContentTypes = [kind] }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let asked = panel.url?.path else { return }
        change { connection in
            let saved = try await connection.call(
                "playlist.export", ["playlist_id": playlist.id, "path": asked],
                as: PlaylistExport.self)
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: saved.path)])
            // Beside what went well, not under "That didn't work" (2026-12-28).
            if let note = saved.note(asked: asked) { self.info = Info(title: "Playlist Exported", text: note) }
        }
    }

    /// Add songs to a playlist. If it has some of them already, the owner is asked
    /// first (the owner, 2026-10-08: adding every song doubled the four that were there):
    /// skip those, or add them a second time.
    func add(_ tracks: [Track], to playlist: Playlist) {
        let ids = tracks.compactMap(\.trackId)
        let sorted = playlist.sorting(adding: ids)
        let leftOut = PutInByHand.leftOut(of: tracks)
        guard !sorted.already.isEmpty else {
            setTracks(playlist.trackIds + ids, of: playlist)
            sayLeftOut(of: tracks)
            return
        }
        addingAgain = AddingAgain(
            playlistId: playlist.id, name: playlist.name, all: ids, new: sorted.new,
            already: sorted.already.count, leftOut: leftOut)
    }

    /// A playlist's menu: each song stays once, where it first comes. Only the list
    /// changes; no song leaves the library.
    func removeDuplicates(from playlist: Playlist) {
        let removed = playlist.duplicates
        guard removed > 0 else { return }
        setTracks(playlist.withoutDuplicates, of: playlist) {
            self.info = Info(
                title: "\(removed) \(removed == 1 ? "duplicate" : "duplicates") removed",
                text: "Each song is in “\(playlist.name)” once now, where it first came. "
                    + "The songs themselves are all still in your library.")
        }
    }

    /// Songs waiting on that answer.
    struct AddingAgain {
        let playlistId: String
        let name: String
        /// Everything that was asked for, as it was asked.
        let all: [String]
        /// Only the songs the playlist doesn't have.
        let new: [String]
        let already: Int
        /// The songs that can't go in a playlist at all, said (`PutInByHand`).
        let leftOut: String?
        var question: String {
            Playlist.alreadyQuestion(
                already: already, of: Set(all).count, in: name) ?? ""
        }
        var about: String { Playlist.alreadyAbout(already: already, new: new.count, leftOut: leftOut) }
    }
    var addingAgain: AddingAgain?

    /// The answer: `again` adds every song asked for, the ones already there too;
    /// without it only the new ones go in.
    func finishAdding(again: Bool) {
        guard let waiting = addingAgain else { return }
        addingAgain = nil
        guard let playlist = self.playlist(waiting.playlistId) else { return }
        let ids = again ? waiting.all : waiting.new
        if !ids.isEmpty { setTracks(playlist.trackIds + ids, of: playlist) }
    }

    func setTracks(_ ids: [String], of playlist: Playlist, then: (() -> Void)? = nil) {
        if let index = listening.playlists.firstIndex(where: { $0.id == playlist.id }) {
            listening.playlists[index].trackIds = ids
        }
        // With the list it was changed from: a song the engine has put in it since (an import's,
        // a phone's), which isn't in this copy yet, stays in it.
        playlistCall(
            "playlist.set_tracks",
            ["playlist_id": playlist.id, "track_ids": ids, "was": playlist.trackIds], then: then)
    }

    /// `then` once the engine has saved it.
    private func playlistCall(_ method: String, _ params: [String: Any], then: (() -> Void)? = nil) {
        change { connection in
            let answer = try await connection.call(method, params, as: PlaylistsAnswer.self)
            self.listening.playlists = answer.playlists
            if let deleted = answer.deletedPlaylists { self.listening.deletedPlaylists = deleted }
            then?()
        }
    }

    /// Put a deleted playlist back (its Undo in Settings → Deleted Items): its name and
    /// its songs in their order, at the end of the playlists.
    func restore(_ playlist: DeletedPlaylist) {
        // Once: a second click before the engine had answered said it couldn't be put back any more, of a
        // playlist that just had been (2026-12-28).
        guard playlistsReturning.insert(playlist.id).inserted else { return }
        change { connection in
            defer { self.playlistsReturning.remove(playlist.id) }
            let answer = try await connection.call(
                "playlist.restore", ["playlist_id": playlist.id], as: PlaylistsAnswer.self)
            self.listening.playlists = answer.playlists
            if let deleted = answer.deletedPlaylists { self.listening.deletedPlaylists = deleted }
        }
    }
    @ObservationIgnored private var playlistsReturning: Set<String> = []

    /// Ask the engine for a change; if it says no, say why and show what's really saved.
    private func change(_ work: @escaping @MainActor (RPCConnection) async throws -> Void) {
        guard let connection = engine?.connection else { return }
        Task {
            do {
                try await work(connection)
            } catch {
                notice = error.localizedDescription
                if let found = try? await connection.call("listening.get", as: Listening.self) {
                    listening = found
                    favourites = Set(found.favourites)
                }
            }
        }
    }

    // MARK: YouTube Music: search, play, download when asked

    func searchYouTube() {
        let query = youtubeQuery.trimmingCharacters(in: .whitespaces)
        // Where the search looks (the choice beside the search box): the music service,
        // or SoundCloud.
        let source = MusicSearchSource.saved()
        // The same words again while they're being looked for: they're on their way.
        if youtubeSearching, let out = youtubeSearched, out == (query, source) { return }
        runYouTubeSearch(for: query, at: source, limit: Self.youtubeStep)
    }

    /// The search on the page again, asking for the next lot of results as well. Those on the page
    /// stay, whatever comes of it, and so does what's been typed since.
    func moreFromYouTube() {
        guard !youtubeSearching, let shown = youtubeSearched else { return }
        runYouTubeSearch(for: shown.query, at: shown.source, limit: youtubeLimit + Self.youtubeStep, more: true)
    }

    /// The newest search wins (2026-12-23): one typed while another is out takes over from it, and
    /// one put away (`clearYouTubeSearch`) stays away. Until then the second was ignored, and the
    /// first one's results arrived under its words.
    private func runYouTubeSearch(for query: String, at source: MusicSearchSource, limit: Int, more: Bool = false) {
        guard !query.isEmpty, let connection = engine?.connection else { return }
        let mine = youtubeAsked.next()
        youtubeSearched = (query, source)
        youtubeSearching = true
        (youtubeProblem, youtubeFailed) = (nil, false)
        if !more { youtubeKidsNote = nil }
        // SoundCloud is asked for fifty at most.
        let onSoundCloud = source == .soundCloud
        let most = onSoundCloud ? Self.soundCloudMost : Self.youtubeMost
        let limit = min(limit, most)
        if youtubeUploadsFor != query || onSoundCloud { (youtubeUploads, youtubeUploadsFor) = ([], "") }
        Task {
            do {
                let found = try await connection.call(
                    onSoundCloud ? "search.soundcloud" : "search.ytmusic",
                    ["query": query, "limit": limit], as: SearchAnswer.self)
                guard youtubeAsked.isNewest(mine) else { return }
                youtubeResults = found.results
                for song in found.results { songsFound[song.videoId] = song }
                if !onSoundCloud { findUploads(for: query, among: found.results) }
                youtubeKidsNote = found.kidsNote
                youtubeLimit = limit
                // A full page means there may be more; YouTube Music is asked for at most 100.
                youtubeHasMore = (found.more ?? (found.results.count >= limit)) && limit < most
                if found.results.isEmpty {
                    // In a child's profile the engine says what it left out, and why.
                    youtubeProblem = found.kidsNote ?? "Nothing found for “\(query)”."
                }
            } catch {
                guard youtubeAsked.isNewest(mine) else { return }
                // Show More that fails leaves the results on the page.
                if more {
                    notice = error.localizedDescription
                } else {
                    (youtubeProblem, youtubeFailed) = (error.localizedDescription, true)
                }
            }
            youtubeSearching = false
        }
    }

    /// Fans' mashups and remixes for a search the releases don't answer (`UploadSearch`):
    /// asked for once the releases are on the page, which never wait for it. A search that
    /// fails here says nothing: the page has the releases.
    private func findUploads(for query: String, among releases: [SearchResult]) {
        guard youtubeUploadsFor != query, UploadSearch.isWanted(for: query, among: releases),
            !profiles.current.isChild, let connection = engine?.connection
        else { return }
        youtubeUploadsFor = query
        Task {
            let found = try? await connection.call(
                "search.uploads", ["query": query], as: SearchAnswer.self)
            guard youtubeUploadsFor == query else { return }
            guard let found else {  // not asked, then: the same words searched for again ask
                youtubeUploadsFor = ""
                return
            }
            let released = Set(youtubeResults.map(\.videoId))
            youtubeUploads = found.results.filter { !released.contains($0.videoId) }
            for upload in youtubeUploads { uploadsFound[upload.videoId] = upload }
        }
    }

    /// The search on the page, or on its way, run again from its start: where it looks has been
    /// changed. By what's in the box, or by its own words if that's been emptied.
    func searchAgain() {
        guard youtubeSearching || !youtubeResults.isEmpty || youtubeProblem != nil else { return }
        (youtubeResults, youtubeProblem, youtubeKidsNote, youtubeHasMore) = ([], nil, nil, false)
        let typed = youtubeQuery.trimmingCharacters(in: .whitespaces)
        runYouTubeSearch(
            for: typed.isEmpty ? youtubeSearched?.query ?? "" : typed, at: .saved(), limit: Self.youtubeStep)
    }

    /// A search that couldn't be made, made again as it was: its own words, whatever has been typed since
    /// (2026-12-30: made as the Mac woke, it said only why, with nothing to press).
    func tryYouTubeSearchAgain() {
        guard youtubeFailed, !youtubeSearching, let shown = youtubeSearched else { return }
        runYouTubeSearch(for: shown.query, at: shown.source, limit: Self.youtubeStep)
    }

    /// Music Finder's search is put away, one still on its way too: the page shows its tabs again.
    func clearYouTubeSearch() {
        youtubeAsked.putAway()
        (youtubeSearching, youtubeSearched) = (false, nil)
        (youtubeQuery, youtubeResults, youtubeProblem, youtubeKidsNote) = ("", [], nil, nil)
        (youtubeUploads, youtubeUploadsFor) = ([], "")
        youtubeHasMore = false
    }

    /// Music Finder → Playlists: playlists around what's been played lately. `different`
    /// starts from other songs, and leaves out the playlists already on the page.
    ///
    /// Those on the page stay until the new ones are here. `quietly`: nobody asked for it (the tab
    /// was come to, and a song has been played since), so one that fails says nothing, and the
    /// answer is dropped if a playlist has been opened meanwhile: Back shows the ones it was in.
    func findPlaylists(different: Bool = false, quietly: Bool = false) {
        guard !findingPlaylists, let connection = engine?.connection else { return }
        if different { playlistsRound += 1 }
        let mine = playlistsNewest.next()
        (findingPlaylists, playlistsAsked) = (true, true)
        if !quietly { playlistsProblem = nil }
        let stamp = listening.playedStamp
        // What's been played is part of the word, so the page moves on as the owner
        // listens; and the playlists shown lately are left out, so it isn't the same
        // ones again. (Until there's nothing else: then they come round again.)
        var seen = PlaylistsSeen.load()
        if different { seen.add(foundPlaylists.map(\.playlistId)) }
        var asked: [String: Any] = ["count": 24, "shuffle": "\(LocalDay.of()) \(playlistsRound) \(stamp)"]
        Task {
            defer { if playlistsNewest.isNewest(mine) { findingPlaylists = false } }
            do {
                if !seen.ids.isEmpty { asked["exclude"] = seen.ids }
                var found = try await connection.call(
                    "discover.playlists", asked, as: FoundPlaylistsAnswer.self)
                if found.playlists.isEmpty, !seen.ids.isEmpty {
                    seen.forget()
                    asked["exclude"] = nil
                    found = try await connection.call(
                        "discover.playlists", asked, as: FoundPlaylistsAnswer.self)
                }
                guard playlistsNewest.isNewest(mine), !quietly || openedPlaylist == nil else { return }
                (foundPlaylists, playlistsNote, playlistsProblem) = (found.playlists, found.note, nil)
                playlistsStamp = stamp
                seen.add(found.playlists.map(\.playlistId))
                seen.save()
            } catch {
                guard playlistsNewest.isNewest(mine), !quietly else { return }
                playlistsProblem = error.localizedDescription
            }
        }
    }

    /// Music Finder has been come to, on this tab (its page shown, its window brought back, or the
    /// tab chosen): what's here is looked for again if it's old (`DiscoverPage.renew`,
    /// `PlaylistsTurn`). Never while it's being looked at.
    func cameTo(_ tab: MusicFinderTab, count: Int) {
        let back = cameBackTo == .youtube
        cameBackTo = nil
        guard phase == .ready else { return }
        // A search's results are over the tab: it's not what's being looked at.
        let searched = youtubeSearching || !youtubeResults.isEmpty || youtubeProblem != nil
        switch tab {
        case .whatsNew: if !searched { whatsNew.renew([.library], count: count) }
        case .remixes: if !searched { remixes.renew([.library], count: count) }
        case .find: break  // it answers what was asked of it, when it's asked
        case .playlists:
            if PlaylistsTurn.asksAgain(
                found: playlistsStamp, played: listening.playedStamp, failed: playlistsProblem != nil,
                covered: openedPlaylist != nil || searched, back: back)
            {
                findPlaylists(quietly: true)
            }
        }
    }

    /// A playlist found for the owner is opened where it was found: its songs, to play
    /// (one, or all of them) and to queue or download one at a time. Nothing is
    /// downloaded for opening it (the owner, 2026-10-08).
    func open(_ playlist: FoundPlaylist) {
        (openedPlaylist, playlistSongs, playlistProblem2, playlistKidsNote) = (playlist, [], nil, nil)
        readingPlaylist = true
        Task {
            defer { if openedPlaylist == playlist { readingPlaylist = false } }
            do {
                let read = try await readImport(.youtube(link: playlist.link), toPlay: true)
                guard openedPlaylist == playlist else { return }
                // A playlist's entries are the tracks themselves: none needs finding.
                playlistSongs = read.tracks.compactMap(\.candidate)
                playlistKidsNote = read.kidsNote
                if playlistSongs.isEmpty {
                    playlistProblem2 = read.kidsNote ?? "This playlist has no songs that can be played."
                }
            } catch {
                if openedPlaylist == playlist { playlistProblem2 = error.localizedDescription }
            }
        }
    }

    /// Back to the playlists.
    func closePlaylist() {
        (openedPlaylist, playlistSongs, playlistProblem2, readingPlaylist) = (nil, [], nil, false)
        playlistKidsNote = nil
    }

    /// The whole playlist brought across as one of the owner's own, on Import
    /// Playlists: that page finds and downloads its songs when they say so.
    func importOpenedPlaylist() {
        guard let playlist = openedPlaylist else { return }
        importing.open(.youtube(link: playlist.link))
        goTo = .importPlaylists
    }

    /// Download one song into the library. Only ever called by the owner's click.
    func download(_ result: SearchResult) {
        if result.candidate != nil { songsFound[result.videoId] = result }
        downloadSong(result.videoId)
    }

    // MARK: Play Options, switched on a page for now

    /// What a page shows for a Play Options setting: what was switched on the page for
    /// now, or else the setting.
    func shows(_ key: String, setting: Bool) -> Bool {
        PageChanges.shown(pageChanges[key], setting: setting)
    }

    /// Switch a Play Options setting on a page, for now. The setting isn't changed; the
    /// page goes back to it after the time chosen in Settings → Play Options.
    func switchForNow(_ key: String, to value: Bool, setting: Bool) {
        pageChangeTimers[key]?.cancel()
        pageChangeTimers[key] = nil
        guard value != setting else {  // back to the setting: nothing to remember
            pageChanges[key] = nil
            return
        }
        pageChanges[key] = value
        let minutes =
            UserDefaults.standard.object(forKey: PageChanges.key) as? Int ?? PageChanges.standard
        guard minutes > 0 else { return }  // until the app is next opened
        pageChangeTimers[key] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled else { return }
            self?.forgetPageChange(key)
        }
    }

    /// The page goes by the setting again: the time is up, or the setting was changed.
    func forgetPageChange(_ key: String) {
        pageChangeTimers[key]?.cancel()
        pageChangeTimers[key] = nil
        pageChanges[key] = nil
    }

    // MARK: the Artist page

    /// One question to the engine, for a page that isn't the model itself.
    private static func ask<Answer: Decodable>(
        _ model: AppModel?, _ method: String, _ params: [String: Any], as type: Answer.Type
    ) async throws -> Answer {
        guard let connection = model?.engine?.connection else {
            throw RPCError(code: RPCError.closed, message: "The engine isn't running.")
        }
        return try await connection.call(method, params, as: type)
    }

    /// Open the Artists page on this artist (a song's, by name): what the owner has of
    /// theirs on one side, their page on YouTube Music on the other.
    /// Its Back goes to the page it was asked for from (2026-11-11), once there's no artist
    /// before it on the Artists page.
    func showArtist(_ name: String) {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if pageShowing != .artists { artistCameFrom = pageShowing }
        artistBrowser.open(name: name)
        goTo = .artists
    }

    /// Look Up, on the Artists page. An artist opened from what it finds goes back to the lists, not to the
    /// page the artist before was asked for from (2026-12-28).
    func lookUpArtist() {
        artistCameFrom = nil
        artistBrowser.search()
    }

    /// The Artists page's Back: the artist before, or the lists, or (an artist asked for
    /// from another page) that page again.
    func artistBack() {
        let last = !artistBrowser.canGoBack
        artistBrowser.back()
        if last, let page = artistCameFrom {
            artistCameFrom = nil
            cameBackTo = page
            goTo = page
        }
    }

    /// Where the Artists page's Back goes, for its tooltip.
    var artistBackName: String {
        if artistBrowser.canGoBack { return artistBrowser.before.last?.name ?? "the artist before" }
        return artistCameFrom?.title ?? "the lists"
    }

    /// Download a song from an artist's page. The engine is handed the song back as it
    /// gave it, so it doesn't look it up a second time.
    func download(_ song: ImportCandidate) {
        startDownload(song.videoId, ["video_ids": [song.videoId], "candidates": [song.params]])
    }

    /// Whether a YouTube song could still be downloaded: not in the library by its id,
    /// and not on its way.
    func canDownload(_ videoId: String) -> Bool {
        !everything.videoIDs.contains(videoId) && downloadState(of: videoId) != .working
    }

    /// Several of an artist's songs at once. It's a batch, so the plan comes first:
    /// how many and how long. Nothing is queued until the owner says yes.
    func planDownloads(of songs: [ImportCandidate]) {
        let wanted = songs.filter { canDownload($0.videoId) }
        guard let connection = engine?.connection else { return }
        guard !wanted.isEmpty else {
            notice = "All of those are in your library already, or on their way."
            return
        }
        Task {
            do {
                let plan = try await connection.call(
                    "plan.create",
                    [
                        "kind": "download",
                        "options": [
                            "video_ids": wanted.map(\.videoId),
                            "candidates": wanted.map(\.params),
                        ],
                    ], as: PlanAnswer.self)
                guard plan.summary.operations > 0 else { throw Self.nothingToDo(plan) }
                let today = await roomToday(connection)
                batch = BatchDownload(
                    planId: plan.planId, videoIds: wanted.map(\.videoId),
                    count: plan.summary.downloads ?? plan.summary.operations,
                    minutes: plan.summary.estMinutes ?? 0, days: plan.summary.days ?? 1,
                    room: today.room, limit: today.limit)
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    // MARK: Discover: picks, and downloading them

    /// Ask the engine for songs the owner doesn't have. Takes seconds: the engine asks
    /// YouTube Music for several radios, at its usual careful pace.
    private func suggest(
        _ seeds: [DiscoverSeed], _ count: Int, _ shuffle: String, _ page: String,
        exclude: [String] = []
    ) async throws -> DiscoverAnswer {
        guard let connection = engine?.connection else {
            throw RPCError(code: 0, message: "The engine isn't running.")
        }
        var params: [String: Any] = [
            "seeds": seeds.map(\.params), "count": count, "shuffle": shuffle, "token": page,
        ]
        if !exclude.isEmpty { params["exclude"] = exclude }
        return try await connection.call("discover.suggest", params, as: DiscoverAnswer.self)
    }

    /// Download one of Discover's picks. The engine is handed the pick back as it gave
    /// it, so it doesn't look the song up a second time.
    func download(_ pick: DiscoverPick, saysWhy: Bool = false) {
        startDownload(
            pick.videoId, ["video_ids": [pick.videoId], "candidates": [pick.candidate]], saysWhy: saysWhy)
    }

    /// Whether a pick could still be downloaded: not in the library, not on its way.
    func canDownload(_ pick: DiscoverPick) -> Bool {
        !everything.videoIDs.contains(pick.videoId) && downloadState(of: pick.videoId) != .working
    }

    /// Songs never to be suggested (`NotSuggested`): said on a pick, or a download deleted.
    @ObservationIgnored private var notSuggested = NotSuggested.saved()

    /// Don't Suggest This, on a pick: its card goes from every page, and it isn't found again.
    func dontSuggest(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        notSuggested.add(ids)
        keepNotSuggested()
        for page in [whatsNew, find, remixes] { page.remove(ids) }
    }

    /// Downloaded on purpose, or put back: it may be suggested again.
    private func suggestAgain(_ ids: some Sequence<String>) {
        if notSuggested.remove(ids) { keepNotSuggested() }
    }

    private func keepNotSuggested() {
        let kept = notSuggested
        saver.save(NotSuggested.key) { kept.save() }
    }

    /// Several picks at once. It's a batch, so the plan comes first: how many and how
    /// long. Nothing is queued until the owner says yes (`confirmBatch`).
    func planDownloads(_ picks: [DiscoverPick]) {
        Task {
            do {
                batch = try await plan(downloading: picks)
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    /// A plan for downloading these picks (the ones not already here or on their way):
    /// how many, about how long, over how many days. Nothing is queued by this.
    func plan(downloading picks: [DiscoverPick]) async throws -> BatchDownload {
        let wanted = picks.filter(canDownload)
        guard let connection = engine?.connection else {
            throw RPCError(code: RPCError.closed, message: "The engine isn't running.")
        }
        guard !wanted.isEmpty else {
            throw RPCError(code: 0, message: "All of those are in your library already, or on their way.")
        }
        let plan = try await connection.call(
            "plan.create",
            [
                "kind": "download",
                "options": [
                    "video_ids": wanted.map(\.videoId),
                    "candidates": wanted.map(\.candidate),
                ],
            ], as: PlanAnswer.self)
        guard plan.summary.operations > 0 else { throw Self.nothingToDo(plan) }
        let today = await roomToday(connection)
        return BatchDownload(
            planId: plan.planId, videoIds: wanted.map(\.videoId),
            count: plan.summary.downloads ?? plan.summary.operations,
            minutes: plan.summary.estMinutes ?? 0, days: plan.summary.days ?? 1,
            room: today.room, limit: today.limit)
    }

    /// How many more downloads today's limit has room for, those on their way counted, and the limit.
    private func roomToday(_ connection: RPCConnection) async -> (room: Int, limit: Int) {
        let status = try? await connection.call("queue.status", as: QueueStatus.self)
        let limit = status?.dailyCap ?? 250
        return (limit - (status?.dailyCount ?? 0) - pending.filter(\.isActive).count, limit)
    }

    /// Discover's Download Automatically: find this many songs from these starting
    /// points and queue every one, with nothing more to click. The click on the number
    /// is the owner's yes; the engine still makes a plan first and then applies it, so
    /// the batch is journaled like any other. The picks land on the Find page.
    func downloadAutomatically(_ seeds: [DiscoverSeed], count: Int) {
        if case .finding = auto { return }
        guard !seeds.isEmpty, let connection = engine?.connection else { return }
        auto = .finding(count)
        // Asked for again, it starts from other songs: the first lot are on their way.
        let again = lastAuto == seeds
        lastAuto = seeds
        let page = find
        let profile = profiles.currentId
        Task {
            let found = await page.run(seeds, count: count, different: again)
            // Another profile was chosen meanwhile: what's said and queued isn't for that one.
            guard profiles.currentId == profile else { return }
            guard found else {
                auto = .failed(
                    page.problem ?? "Find is busy with another search. Try again in a moment.")
                return
            }
            let picks = page.picks
            guard !picks.isEmpty else {
                auto = .failed(page.note ?? "Nothing new was found for that.")
                return
            }
            do {
                let batch = try await plan(downloading: picks)
                guard profiles.currentId == profile else { return }
                try await begin(batch)
                guard profiles.currentId == profile else { return }
                auto = .started(
                    Guided.startedNote(
                        batch.count, from: page.seeds, wanted: count, minutes: batch.minutes,
                        allowance: batch.room, limit: batch.limit))
            } catch {
                guard profiles.currentId == profile else { return }
                auto = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Import Playlists

    /// Read a playlist from where it lives: a YouTube or YouTube Music link, or one of
    /// the signed-in Spotify account's playlists. `toPlay`: its songs are played as they are, so a
    /// child's profile is given only the clean ones.
    private func readImport(
        _ what: ImportRequest, _ token: String = ImportRequest.readingToken, toPlay: Bool = false
    ) async throws -> ImportedPlaylist {
        guard let connection = engine?.connection else {
            throw RPCError(code: RPCError.closed, message: "The engine isn't running.")
        }
        var asked: [String: Any] = what.params(token: token)
        if toPlay { asked["to_play"] = true }
        return try await connection.call("import.playlist", asked, as: ImportedPlaylist.self)
    }

    /// The playlists the owner has in one place: the signed-in Spotify account, the Music
    /// app on this Mac, their own on the music service (signed in).
    private func importPlaylists(from place: PlaylistLister) async throws -> [SpotifyPlaylist] {
        guard let connection = engine?.connection else {
            throw RPCError(code: RPCError.closed, message: "The engine isn't running.")
        }
        return try await connection.call(
            "import.playlists", ["source": place.rawValue], as: SpotifyPlaylistsAnswer.self
        ).playlists
    }

    /// Copy in the songs of a folder that was read (Import Playlists → Apple Music → Copy
    /// In Song Files): the engine's plan is applied, and the queue copies each. The click
    /// is the owner's yes; the folder itself is only ever read.
    private func copyFolderIn(_ found: FolderCopy) async throws -> CopiedIn {
        let batch = try await ask("plan.apply", ["plan_id": found.planId], as: BatchAnswer.self)
        await refreshDownloads()
        return CopiedIn(batchId: batch.batchId, waiting: found.copies)
    }

    // MARK: Accounts (for reading playlists)

    /// Ask the engine which services are set up and signed in to.
    func loadAccounts() {
        guard let connection = engine?.connection else { return }
        Task {
            if let found = try? await connection.call("account.status", as: AccountStatus.self),
                found != accounts
            {
                accounts = found
            }
        }
    }

    /// Sign in to Spotify: the engine listens for Spotify's answer, and Spotify's own
    /// sign-in page opens in the browser. The password is typed there, never here.
    func signInToSpotify(clientId: String) {
        guard let connection = engine?.connection, !signingIn else { return }
        (signingIn, accountNote) = (true, nil)
        Task {
            do {
                var params: [String: Any] = ["service": "spotify"]
                let typed = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
                if !typed.isEmpty { params["client_id"] = typed }
                let answer = try await connection.call(
                    "account.sign_in", params, as: SignInAnswer.self)
                guard let page = answer.spotifyPage else {
                    throw RPCError(code: 0, message: "The engine gave an address that isn't Spotify's.")
                }
                NSWorkspace.shared.open(page)
            } catch {
                (signingIn, accountNote) = (false, error.localizedDescription)
            }
            loadAccounts()
        }
    }

    func signOutOfSpotify() {
        guard let connection = engine?.connection else { return }
        (signingIn, accountNote) = (false, nil)
        importing.forgetSpotifyPlaylists()
        Task {
            do {
                accounts = try await connection.call(
                    "account.sign_out", ["service": "spotify"], as: AccountStatus.self)
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    /// Save this profile's Last.fm username and API key, once Last.fm has answered for
    /// them. `apiKey` empty keeps the key saved before. There's no password in this.
    func connectLastfm(user: String, apiKey: String) {
        guard let connection = engine?.connection, !connectingLastfm else { return }
        (connectingLastfm, lastfmNote) = (true, nil)
        Task {
            defer { connectingLastfm = false }
            do {
                var params: [String: Any] = [
                    "service": "lastfm",
                    "user": user.trimmingCharacters(in: .whitespacesAndNewlines),
                ]
                let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty { params["api_key"] = key }
                accounts = try await connection.call(
                    "account.connect", params, as: AccountStatus.self)
            } catch {
                lastfmNote = error.localizedDescription
            }
        }
    }

    func forgetLastfm() {
        guard let connection = engine?.connection else { return }
        lastfmNote = nil
        Task {
            do {
                accounts = try await connection.call(
                    "account.sign_out", ["service": "lastfm"], as: AccountStatus.self)
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    /// Spotify answered a sign-in (or nobody came back from its page in time).
    private func accountChanged(signedIn: Bool, problem: String?) {
        signingIn = false
        accountNote = signedIn ? nil : (problem ?? "The sign-in didn't work.")
        importing.forgetSpotifyPlaylists()
        loadAccounts()
        // Back to the app from the browser, now that there's something to see.
        if signedIn { NSApp.activate(ignoringOtherApps: true) }
    }

    // MARK: Sharing with a phone player at home

    /// Where Settings keeps the switch. It's one of the profile's own settings.
    static let sharingKey = "shareWithDevices"

    private var sharingWanted: Bool { UserDefaults.standard.bool(forKey: Self.sharingKey) }

    /// Where Settings keeps "movies and videos too". Off until the owner turns it on:
    /// the Movies folder may hold more than what this app put there.
    static let sharingFilmsKey = "shareFilmsWithDevices"

    /// Where Settings keeps "keep this Mac awake while a device is syncing" (2026-10-11).
    /// On until the owner turns it off.
    static let sharingAwakeKey = "keepAwakeForDevices"

    /// Ask the engine whether it's sharing, where, and which devices are paired.
    func loadSharing() {
        guard let connection = engine?.connection else { return }
        sharingUnread = false
        Task {
            if let found = try? await connection.call("sharing.status", as: SharingStatus.self) {
                sharingSaid(found)
            } else if engine?.connection === connection {
                sharingUnread = true
            }
        }
    }

    /// Whether the paired devices are known (2026-12-28): until the engine has said, none is listed,
    /// and "No device is paired yet." isn't so.
    var devicesAsked: ListAsked { sharing != nil ? .answered : sharingUnread ? .failed : .asking }
    private var sharingUnread = false

    /// Settings' switch was turned: the engine starts listening on the home network, or
    /// stops at once.
    func setSharing(_ on: Bool) {
        lookAtOtherProfilesSharing()
        guard phase == .ready, let connection = engine?.connection else { return }
        Task { await applySharing(on, connection) }
    }

    /// Sync was asked for, and the engine couldn't start it (`MenuBarSync.heading`).
    private(set) var syncingFailed = false

    private func applySharing(_ on: Bool, _ connection: RPCConnection) async {
        (sharingNote, syncingFailed) = (nil, false)
        do {
            sharingSaid(try await connection.call(
                    "sharing.set",
                    [
                        "on": on,
                        "films": UserDefaults.standard.bool(forKey: Self.sharingFilmsKey),
                        "awake": UserDefaults.standard.object(forKey: Self.sharingAwakeKey)
                            as? Bool ?? true,
                    ],
                    as: SharingStatus.self))
        } catch {
            announcer.stop()
            (sharingNote, syncingFailed) = (error.localizedDescription, on)
        }
    }

    private func sharingSaid(_ status: SharingStatus) {
        let before = sharing
        sharing = status
        // Just switched on: a paired video app can ask for any profile's watching now.
        if status.on, before?.on != true {
            Task { await giveWatching(all: true) }
            giveProfiles()
        }
        if status.on, let port = status.port {
            // An unseen copy (a developer's check: `Snapshot` or `Bench`) never announces a share
            // on the home network: the owner's devices would find a second Mac (2026-11-18; the
            // bench's too since 2026-12-24, `UnseenCopy`). Its share is on this computer only.
            if !UnseenCopy.isOn(), !announcer.start(type: status.service, port: port) {
                sharingNote =
                    "Sync is on, but this Mac couldn't announce itself on the network, so a "
                    + "device won't find it by itself. Type the address above into the device."
            }
        } else {
            announcer.stop()
            justAdded = nil
        }
        // A code that has been used comes off the screen, and Settings says who was paired, or
        // that the device has every profile. One that ran out just goes.
        if deviceCode != nil, status.settingUp != true {
            justAdded = status.codeUsed?.said(profile: profiles.current.name)
            deviceCode = nil
        }
    }

    /// Show the six-digit code a device types, the same one for every device (2026-12-24). The
    /// engine is given each profile's name, child mark and ratings with it (2026-11-06), which
    /// it tells a video app that asks for every profile; a phone player, or a video app that
    /// asks for one account only, is paired with the profile that's open. It works once, for a
    /// few minutes.
    func addDevice() {
        guard let connection = engine?.connection else { return }
        (justAdded, sharingNote) = (nil, nil)  // what a try before this one said is over
        let profiles = DeviceSetup.profiles(self.profiles)
        Task {
            do {
                let code = try await connection.call(
                    "sharing.setup", ["profiles": profiles], as: PairingCode.self)
                deviceCodeUntil = Date().addingTimeInterval(Double(code.seconds))
                deviceCode = code
                loadSharing()  // a note that still holds (this Mac couldn't announce itself) is back
            } catch {
                sharingNote = error.localizedDescription
            }
        }
    }

    /// The code's window was closed: the code stops working. Not when it went because the code
    /// was used: a video app may still be pairing its accounts, and stopping would end that.
    func stopPairing() {
        guard deviceCode != nil else { return }
        deviceCode = nil
        guard let connection = engine?.connection else { return }
        Task {
            if let found = try? await connection.call(
                "sharing.stop_pairing", as: SharingStatus.self)
            {
                sharingSaid(found)
            }
        }
    }

    /// Unpair a device: it can't sync again until it's paired again. Its copies stay.
    func forgetDevice(_ id: String) {
        guard let connection = engine?.connection else { return }
        (justAdded, sharingNote) = (nil, nil)
        Task {
            do {
                sharingSaid(
                    try await connection.call(
                        "sharing.forget", ["device_id": id], as: SharingStatus.self))
            } catch {
                sharingNote = error.localizedDescription
                loadSharing()
            }
        }
    }

    /// Which of these songs the owner has, and what the rest are on YouTube Music.
    private func findImported(_ tracks: [ImportTrack], _ token: String) async throws -> [ImportFound] {
        guard let connection = engine?.connection else {
            throw RPCError(code: RPCError.closed, message: "The engine isn't running.")
        }
        return try await connection.call(
            "import.find", ["tracks": tracks.map(\.params), "token": token],
            as: ImportFindAnswer.self
        ).found
    }

    /// Make the owner's playlist for an import (or use the one of that name), put the
    /// songs they already have in it, and queue the rest: each joins the playlist as it
    /// arrives. The click is the owner's yes; the engine still plans and journals the
    /// batch. Returns what to say about it.
    private func downloadImport(
        named name: String, owned: [String], songs: [ImportCandidate], onTheirWay: [String]
    ) async throws -> String {
        guard let connection = engine?.connection else {
            throw RPCError(code: RPCError.closed, message: "The engine isn't running.")
        }
        var playlist = Imports.playlist(named: name, in: listening.playlists)
        if playlist == nil {
            let made = try await connection.call(
                "playlist.create", ["name": name], as: PlaylistsAnswer.self)
            listening.playlists = made.playlists
            playlist = made.playlists.last
        }
        guard let playlist else {
            throw RPCError(code: 0, message: "The playlist couldn't be made.")
        }
        let adding = owned.filter { !playlist.trackIds.contains($0) }
        if !adding.isEmpty {
            let answer = try await connection.call(
                "playlist.set_tracks",
                [
                    "playlist_id": playlist.id, "track_ids": playlist.trackIds + adding,
                    "was": playlist.trackIds,
                ], as: PlaylistsAnswer.self)
            listening.playlists = answer.playlists
        }
        let wanted = songs.filter {
            !everything.videoIDs.contains($0.videoId) && downloadState(of: $0.videoId) != .working
        }
        // Songs already on their way, or here by now, join it as they arrive (2026-12-23:
        // until then they never did).
        let wantedIds = Set(wanted.map(\.videoId))
        var seen = Set<String>()
        let arriving = (onTheirWay + songs.map(\.videoId).filter { !wantedIds.contains($0) })
            .filter { seen.insert($0).inserted }
        if !arriving.isEmpty {
            let answer = try await connection.call(
                "playlist.add_arriving", ["playlist_id": playlist.id, "video_ids": arriving],
                as: PlaylistsAnswer.self)
            listening.playlists = answer.playlists
        }
        guard !wanted.isEmpty else {
            return Imports.nothingToDownloadNote(
                playlist: playlist.name, owned: owned.count, onTheirWay: arriving.count)
        }
        let plan = try await connection.call(
            "plan.create",
            [
                "kind": "download",
                "options": [
                    "video_ids": wanted.map(\.videoId),
                    "candidates": wanted.map(\.params),
                    "playlist_id": playlist.id,
                ],
            ], as: PlanAnswer.self)
        guard plan.summary.operations > 0 else { throw Self.nothingToDo(plan) }
        let count = plan.summary.downloads ?? plan.summary.operations
        // What today's limit has room for, before these join the queue.
        let (room, limit) = await roomToday(connection)
        try await begin(
            BatchDownload(
                planId: plan.planId, videoIds: wanted.map(\.videoId), count: count,
                minutes: plan.summary.estMinutes ?? 0, days: plan.summary.days ?? 1, room: room, limit: limit))
        return Imports.startedNote(
            count, playlist: playlist.name, owned: owned.count,
            minutes: plan.summary.estMinutes ?? 0, allowance: room, limit: limit,
            onTheirWay: arriving.count)
    }

    /// Cancel every download that's still waiting its turn. The one downloading right
    /// now carries on.
    func cancelWaitingDownloads() {
        guard let connection = engine?.connection else { return }
        Task {
            do {
                pending = try await connection.call(
                    "queue.dismiss", ["waiting": true], as: DownloadsAnswer.self
                ).downloads
            } catch {
                notice = error.localizedDescription
                await refreshDownloads()
            }
        }
    }

    /// Why the waiting downloads aren't moving, if they aren't: the daily limit, or
    /// YouTube refusing this Mac for a while. Paused by hand is said with nothing waiting too
    /// (2026-12-25): the next one asked for would wait, and Resume is beside it.
    var downloadsHoldUp: String? {
        guard queueStatus?.isPaused == true || pending.contains(where: { $0.isActive && !$0.isRunning })
        else { return nil }
        return queueStatus?.holdUp { $0.formatted(date: .omitted, time: .shortened) }
    }

    func refreshQueueStatus() async {
        guard let connection = engine?.connection else { return }
        if let found = try? await connection.call("queue.status", as: QueueStatus.self),
            found != queueStatus
        {
            queueStatus = found
        }
    }

    /// How much of the daily download limit is used: the sidebar's counter. It's the
    /// engine's own count, so everything that uses the limit is in it: songs, videos,
    /// Download Automatically, and downloads made from the command line.
    var dailyUse: DailyUse? { queueStatus.map(DailyUse.init) }

    /// Keep the counter right while nothing is happening too: a download leaves the
    /// count when it's a day old, which nothing announces. Asked once a minute (the
    /// engine reads it from the library's own queue file; YouTube isn't asked).
    private func watchDailyLimit() {
        guard !watchingDailyLimit else { return }
        watchingDailyLimit = true
        Task {
            while engine != nil, !stopping {
                // Not while only the bear shows: nobody sees it, and it's asked for again as the
                // window comes back (`backFromMenuBar`, 2026-12-23).
                if !inMenuBar { await refreshQueueStatus() }
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
            }
            watchingDailyLimit = false
        }
    }

    /// The owner said yes: the planned downloads go to the queue.
    func confirmBatch() {
        guard let batch else { return }
        self.batch = nil
        start(batch)
    }

    /// Queue a planned batch of downloads. They show at the top of Discover → Downloads
    /// until they arrive.
    func start(_ batch: BatchDownload) {
        Task {
            do { try await begin(batch) } catch { notice = error.localizedDescription }
        }
    }

    /// The same, told once the queue has them: until 2026-12-28 Download Automatically and an import
    /// said they were on their way before it had answered, and it may refuse.
    private func begin(_ batch: BatchDownload) async throws {
        guard let connection = engine?.connection else {
            throw RPCError(code: RPCError.closed, message: "The engine isn't running.")
        }
        suggestAgain(batch.videoIds)
        starting.formUnion(batch.videoIds)
        let refused: Error?
        do {
            _ = try await connection.call("plan.apply", ["plan_id": batch.planId], as: BatchAnswer.self)
            refused = nil
        } catch {
            refused = error
        }
        await refreshDownloads()
        starting.subtract(batch.videoIds)
        watchDownloads()
        if let refused { throw refused }
    }

    /// Download a YouTube Music song (by its id) into the library.
    /// A fan's mashup goes with the names it was found by, wherever Download was pressed, and a
    /// song that was found goes as it was found, so it isn't looked up again.
    func downloadSong(_ videoId: String) {
        var options: [String: Any] = ["video_ids": [videoId]]
        if let upload = uploadsFound[videoId] {
            options["candidates"] = [UploadSearch.candidate(upload)]
        } else if let song = songsFound[videoId]?.candidate {
            options["candidates"] = [song]
        }
        startDownload(videoId, options)
    }

    /// What a Download or Save Video button should say about this video id.
    /// `kept`: the download into the videos folder, not the song's (`isOwnVideo`): the two have one id,
    /// and are two downloads (2026-12-29: Download Both fetched only the song, and said it of the video).
    func downloadState(of videoId: String, kept: Bool = false) -> DownloadState? {
        if starting.contains(Self.asked(videoId, kept: kept)) { return .working }
        if let found = pending.of(videoId, kept: kept).first {
            return found.isActive ? .working : .failed(found.problem ?? "It didn't work.")
        }
        return startProblems[Self.asked(videoId, kept: kept)].map(DownloadState.failed)
    }

    /// What `starting` and `startProblems` know a download by.
    private static func asked(_ videoId: String, kept: Bool) -> String { kept ? "kept \(videoId)" : videoId }

    /// What a button says while its song or video is on its way: "Downloading… 42%"
    /// once the engine can say how far along it is.
    func downloadNote(of videoId: String, saving: Bool = false, kept: Bool = false) -> String {
        if let found = pending.of(videoId, kept: kept).first(where: \.isActive) {
            if let percent = found.percent {
                return percent >= 100 ? "Finishing…" : "\(saving ? "Saving" : "Downloading")… \(percent)%"
            }
            if !found.isRunning { return found.tryingAgain == nil ? "Waiting its turn…" : "To be tried again…" }
        }
        return saving ? "Saving…" : "Downloading…"
    }

    /// Queue a download and return at once: it then shows at the top of Discover →
    /// Downloads until it arrives. One that can't even be queued isn't in Downloads, so its
    /// button says why (`downloadState`), or, asked from a page with none, a box (`saysWhy`).
    private func startDownload(_ videoId: String, _ options: [String: Any], saysWhy: Bool = false) {
        let kept = options["media"] != nil
        guard downloadState(of: videoId, kept: kept) != .working, let connection = engine?.connection
        else { return }
        let asked = Self.asked(videoId, kept: kept)
        let profile = profiles.currentId
        suggestAgain([videoId])
        starting.insert(asked)
        startProblems[asked] = nil
        let ended = pending.of(videoId, kept: kept).filter { !$0.isActive }
        Task {
            do {
                let again = options["video_ids"] == nil ? false : try await triedAgain(ended, connection)
                if !again {
                    let plan = try await connection.call(
                        "plan.create", ["kind": "download", "options": options], as: PlanAnswer.self)
                    guard plan.summary.operations > 0 else { throw Self.nothingToDo(plan) }
                    _ = try await connection.call(
                        "plan.apply", ["plan_id": plan.planId], as: BatchAnswer.self)
                    // An earlier try that ended badly leaves the list, now that this one has
                    // taken its place: before, one that couldn't be queued was lost with it.
                    for old in ended {
                        _ = try? await connection.call(
                            "queue.dismiss", ["job_id": old.jobId], as: DownloadsAnswer.self)
                    }
                }
            } catch {
                // Another profile's songs now: its engine was shut under this one, and that isn't theirs.
                guard profiles.currentId == profile else { return }
                startProblems[asked] = error.localizedDescription
                if saysWhy { notice = error.localizedDescription }
                // What went wrong in full, never which song (2026-12-21: six tries left
                // nothing to go by).
                Self.downloadLog.error("a download wasn't started: \(String(describing: error), privacy: .public)")
            }
            await refreshDownloads()
            starting.remove(asked)
            watchDownloads()
        }
    }

    /// A song whose earlier try ended badly is tried again from that one's own job, as Downloads'
    /// Try Again does, so it still goes into the playlist it was for. False with none, or when
    /// it has left the list meanwhile.
    private func triedAgain(_ ended: [PendingDownload], _ connection: RPCConnection) async throws -> Bool {
        guard let old = ended.first(where: { !$0.video }) else { return false }
        do {
            _ = try await connection.call("queue.retry", ["job_id": old.jobId], as: DownloadsAnswer.self)
            return true
        } catch let error as RPCError where error.code == RPCError.notFound {
            return false
        }
    }

    /// Ask the engine which downloads haven't arrived. One that was on its way and is
    /// off the list has arrived: the library is read again, and it shows as a song.
    func refreshDownloads() async {
        guard let connection = engine?.connection else { return }
        let seen = pendingMark
        guard
            let answer = try? await connection.call(
                "queue.downloads", seen.map { ["seen": $0] } ?? [:], as: DownloadsSince.self)
        else { return }
        // Only how far it's got, and the list was put in place by something else meanwhile (one taken
        // off it): it's asked for whole in a moment.
        if answer.downloads == nil, pendingMark != seen { return }
        let found = answer.now(pending)
        if answer.downloads == nil {
            if pending != found { pending = found }
            pendingMark = answer.mark
            return
        }
        let onTheirWay = Set(pending.filter(\.isActive).map(\.jobId))
        let here = Set(found.map(\.jobId))
        // A video on its way to Downloads that's off the list has arrived there: Videos →
        // Movies lists it. (Nothing is said in a box: `notice` is the app's "That didn't
        // work" alert, and this did.)
        if pending.contains(where: { $0.isActive && $0.isKept && !here.contains($0.jobId) }) {
            keptArrived += 1
        }
        // A download counts towards the daily limit as it starts: the counter is asked
        // for again whenever a different one is downloading, or the list got shorter.
        let before = (pending.filter(\.isRunning).map(\.jobId), pending.count)
        if pending != found { pending = found }
        pendingMark = answer.mark  // (at once: something else may put a list in place in what follows)
        if before != (pending.filter(\.isRunning).map(\.jobId), pending.count) {
            await refreshQueueStatus()
        }
        if !onTheirWay.subtracting(here).isEmpty { await reload() }
    }

    /// Keep asking, once a second, while anything is on its way (every five while all of it waits).
    func watchDownloads() {
        guard !watchingDownloads, pending.contains(where: \.isActive) else { return }
        watchingDownloads = true
        Task {
            while pending.contains(where: \.isActive) {
                // Looked at each second, so Resume or Try Now ends the longer wait at once.
                var waited = 0
                repeat {
                    try? await Task.sleep(for: .seconds(1))
                    waited += 1
                } while waited < DownloadsSince.askAgainS(pending, heldUp: downloadsHoldUp != nil)
                await refreshDownloads()
            }
            watchingDownloads = false
        }
    }

    /// Try a download again that ended without the song: from its own job (2026-12-23), so a song of
    /// an imported playlist still goes into that playlist, and a video comes at the same size.
    func retry(_ download: PendingDownload) { changeQueue("queue.retry", ["job_id": download.jobId]) }

    /// Downloads' Try All Again: every one that didn't arrive.
    func retryAllDownloads() { changeQueue("queue.retry", ["failed": true]) }

    /// These ones again, one after another.
    func retryDownloads(_ downloads: [PendingDownload]) {
        guard !downloads.isEmpty else { return }
        Task { for download in downloads { await queueChanged("queue.retry", ["job_id": download.jobId]) } }
    }

    private func changeQueue(_ method: String, _ which: [String: Any]) {
        Task { await queueChanged(method, which) }
    }

    private func queueChanged(_ method: String, _ which: [String: Any]) async {
        do {
            pending = try await ask(method, which, as: DownloadsAnswer.self).downloads
            watchDownloads()
            await refreshQueueStatus()
        } catch let error as RPCError where error.code == RPCError.notFound {
            // Off the list already: a second click on the same button (2026-12-28: "That didn't work",
            // after it had).
            await refreshDownloads()
            watchDownloads()
        } catch {
            notice = error.localizedDescription
            await refreshDownloads()
        }
    }

    /// Downloads' Resume: the queue goes on, held by itself (`QueueStatus.canResume`) or paused.
    func resumeDownloads() { tellQueue("queue.resume") }

    /// Downloads' Try Now (2026-12-26): one asked for in the middle of the service's rest.
    func tryDownloadNow() { tellQueue("queue.try_now") }

    /// Downloads' Pause Downloads (2026-12-25), for a film night: the one arriving finishes, and
    /// the rest wait for Resume. Songs and videos only: a film from a torrent isn't the queue's.
    func pauseDownloads() { tellQueue("queue.pause") }

    private func tellQueue(_ method: String) {
        Task {
            do {
                _ = try await ask(method, [:], as: Empty.self)
                await refreshQueueStatus()
                watchDownloads()
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    /// Take a download off the list: one still waiting is cancelled before it starts.
    func dismiss(_ download: PendingDownload) {
        guard let connection = engine?.connection else { return }
        Task {
            do {
                pending = try await connection.call(
                    "queue.dismiss", ["job_id": download.jobId], as: DownloadsAnswer.self
                ).downloads
            } catch let error as RPCError where error.code == RPCError.notFound {
                await refreshDownloads()  // off the list already: a second click on its ✕
            } catch {
                notice = error.localizedDescription
                await refreshDownloads()
            }
        }
    }

    // MARK: the player page's three downloads

    /// Where a Download Song or Download Video button is.
    enum SaveState: Equatable {
        case ready
        case saved
        case working(String)
        case failed(String)
        case unavailable(String)
    }

    /// The song itself, for what's playing: one from YouTube Music can be downloaded;
    /// one of the owner's own already is theirs.
    func songState(of track: Track) -> SaveState {
        guard let songId = track.videoId else {
            return track.isVideo
                ? .unavailable("This is a saved video. Find the song on the music service to download it.")
                : .saved
        }
        if everything.songIDs.contains(songId) { return .saved }
        // Its video is here, by the same id: the engine downloads neither twice (2026-12-28: "In your
        // library" was said of a song that wasn't).
        if everything.savedVideoIDs.contains(songId) { return .unavailable("It's in your library already, as a video.") }
        switch downloadState(of: songId) {
        case .working: return .working(downloadNote(of: songId))
        case .failed(let why): return .failed(why)
        case nil: return .ready
        }
    }

    func downloadSongOf(_ track: Track) {
        if let songId = track.videoId { downloadSong(songId) }
    }

    /// The song's video: the one showing, or the one found for it when Download Video was
    /// clicked with the song showing.
    func videoState(of track: Track) -> SaveState {
        if track.isVideo { return .saved }
        if findingVideoFor.contains(track.id) { return .working("Finding the video…") }
        if let why = noVideoFor[track.id] { return .unavailable(why) }
        let showing = player.current?.id == track.id ? player.video?.source.videoId : nil
        if showing == nil, let why = videoProblems[track.id] { return .failed(why) }
        // A channel's video is itself, whether its picture is showing or only its sound plays, and is
        // kept in the videos folder, whether its sound is in the library or not.
        let own = isOwnVideo(track.videoId)
        guard let videoId = own ? track.videoId : showing ?? videoFor[track.id] else { return .ready }
        if everything.savedVideoIDs.contains(videoId) { return .saved }
        if !own, everything.songIDs.contains(videoId) {
            return .unavailable("It's in your library already, as a song.")
        }
        switch downloadState(of: videoId, kept: own) {
        case .working: return .working(downloadNote(of: videoId, saving: true, kept: own))
        case .failed(let why): return .failed(why)
        case nil: return .ready
        }
    }

    /// Download Video on the player page. The video showing is saved at the size showing
    /// (or at its sharpest, if Settings → Downloads says so: `saveVideo`); otherwise the
    /// song's official video is found first and saved at its sharpest: the first size the
    /// engine lists, which is never more than the 1080p a saved video may be. A size is always
    /// the picture's own number of lines, as the engine gave it (800 for a wide film's 1080p).
    func downloadVideoOf(_ track: Track) {
        if let videoId = track.videoId, isOwnVideo(videoId) {
            // Not a song's video: it's kept in Downloads, at the size showing at most.
            let showing = player.current?.id == track.id ? player.video : nil
            let size = Player.alwaysBestDownload ? showing?.source.qualities.first : showing?.quality
            keepVideo(
                SearchResult(
                    videoId: videoId, title: track.title, artists: track.artist.map { [$0] } ?? [],
                    durationS: track.durationS, thumbnail: track.artUrl),
                height: size?.height ?? 1080, saysWhy: false)
            return
        }
        if player.current?.id == track.id, let showing = player.video {
            saveVideo(showing)
            return
        }
        guard let findVideo = player.findVideo, !findingVideoFor.contains(track.id) else { return }
        findingVideoFor.insert(track.id)
        videoProblems[track.id] = nil
        Task {
            defer { findingVideoFor.remove(track.id) }
            do {
                guard let found = try await findVideo(track, false) else {
                    noVideoFor[track.id] = "The music service has no official video for this song."
                    return
                }
                videoFor[track.id] = found.videoId
                let quality = found.qualities[0]
                startDownload(
                    found.videoId,
                    ["videos": [["video_id": found.videoId, "height": quality.height, "fps": quality.fps]]])
            } catch {
                videoProblems[track.id] = error.localizedDescription
            }
        }
    }

    /// Save the video that's playing into the library, whole, at the picture size
    /// that's showing; or, if Settings → Downloads says always the highest quality, at
    /// its sharpest whatever is showing.
    /// It lands in Downloads, like a downloaded song.
    func saveVideo(_ showing: ShowingVideo) {
        let quality = Player.alwaysBestDownload ? showing.source.qualities[0] : showing.quality
        let wanted: [String: Any] = [
            "video_id": showing.source.videoId, "height": quality.height, "fps": quality.fps,
        ]
        startDownload(showing.source.videoId, ["videos": [wanted]])
    }

    private static func nothingToDo(_ plan: PlanAnswer) -> RPCError {
        RPCError(code: 0, message: plan.summary.nothingToDo)
    }

    // MARK: a song's video on the whole screen

    /// Give the video the whole screen, or bring the app back. The window goes into macOS's full screen for it, and comes out again if it
    /// went in for this.
    func setPictureFullScreen(_ on: Bool) {
        guard on != pictureFullScreen else { return }
        pictureFullScreen = on
        tidyFullScreenTopBar()
        // The unseen copy never takes the screen: its picture only fills its window.
        guard !Snapshot.isOn, let window = mainWindow else { return }
        let isFull = window.styleMask.contains(.fullScreen)
        if on {
            if !isFull {
                tookTheScreen = true
                // A moment later, not at once: the picture has to be over the window and
                // the top bar's buttons gone before macOS makes its picture of where the
                // window is going, or the bar is in that picture, across the top, for
                // the second the window takes to grow (measured 2026-10-12).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    guard let self, self.pictureFullScreen, self.tookTheScreen,
                        !window.styleMask.contains(.fullScreen)
                    else { return }
                    window.toggleFullScreen(nil)
                }
            }
        } else if tookTheScreen {
            tookTheScreen = false
            if isFull { window.toggleFullScreen(nil) }
        }
    }

    /// A film's window into macOS's full screen, or out of it: a double click on the film, and
    /// its Full Screen button (the owner, 2026-12-17: "double click to open and close a full
    /// screen"). The window the film is in, not whichever is in front. The unseen copy only
    /// says it was asked: it never takes the screen.
    func toggleFilmFullScreen() {
        let window = film.surface.window ?? mainWindow
        if Bench.isOn {
            let full = window?.styleMask.contains(.fullScreen) == true
            Bench.say("BENCH full screen: asked, \(full ? "out of it" : "into it")")
        }
        guard !Snapshot.isOn, let window else { return }
        window.toggleFullScreen(nil)
    }

    /// The library's window (not Settings, and not a sheet).
    private var mainWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain && $0.styleMask.contains(.resizable) }
            ?? NSApp.mainWindow
    }

    /// Make a plan, apply it, and wait for its jobs to end. Throws what went wrong, in
    /// the engine's own plain words. The library is reloaded afterwards.
    @discardableResult
    func run(
        plan kind: String, _ options: [String: Any], applied: ((_ batch: String) -> Void)? = nil,
        progress: ((_ done: Int, _ total: Int) -> Void)? = nil
    ) async throws -> [JobsAnswer.Job] {
        guard let connection = engine?.connection else {
            throw RPCError(code: RPCError.closed, message: "The engine isn't running.")
        }
        let plan = try await connection.call(
            "plan.create", ["kind": kind, "options": options], as: PlanAnswer.self)
        guard plan.summary.operations > 0 else {
            if progress != nil, kind == "artwork" || kind == "lyrics" {
                let why = LyricsRun.nothing(plan.summary.skipped, covers: kind == "artwork")
                throw RPCError(code: 0, message: why)
            }
            throw Self.nothingToDo(plan)
        }
        let batch = try await connection.call(
            "plan.apply", ["plan_id": plan.planId], as: BatchAnswer.self)
        applied?(batch.batchId)
        let jobs: [JobsAnswer.Job]
        do {
            jobs = try await untilOver(
                batch.batchId, of: plan.summary.operations, connection, progress: progress)
        } catch where progress == nil {
            throw RPCError.whileWaiting(error)
        }
        if progress != nil { return jobs }  // a long run reports its own tally
        let failed = jobs.filter { !$0.worked }
        if let first = failed.first {
            throw RPCError(
                code: 0,
                message: kind == "remove"
                    ? JobsAnswer.notDeleted(failed.count, of: jobs.count, why: first.why) : first.why)
        }
        return jobs
    }

    /// The engine stopped with this begun: said as that, not as something that didn't work. False if
    /// it's another kind of trouble.
    func saidLeftForLater(_ error: Error, _ title: String) -> Bool {
        guard let error = error as? RPCError, error.code == RPCError.leftForLater else { return false }
        info = Info(title: title, text: error.message)
        return true
    }

    /// Wait for a batch's jobs to end, and read the library again.
    private func untilOver(
        _ batch: String, of count: Int, _ connection: RPCConnection,
        progress: ((_ done: Int, _ total: Int) -> Void)? = nil
    ) async throws -> [JobsAnswer.Job] {
        var jobs: [JobsAnswer.Job] = []
        repeat {
            // A long run is asked about less often: each answer lists every job.
            try await Task.sleep(for: .milliseconds(count > 50 ? 3000 : 700))
            jobs = try await connection.call("queue.jobs", ["batch_id": batch], as: JobsAnswer.self).jobs
            progress?(jobs.filter(\.isOver).count, jobs.count)
        } while !jobs.allSatisfy(\.isOver)
        await reload()
        return jobs
    }

    // MARK: settings

    /// The engine's connection, for a part of Settings in a file of its own that keeps
    /// its own state (Song Quality, `SongQualitySection`, 2026-12-07) and hands back the
    /// engine's answers that every page shows.
    var engineConnection: RPCConnection? { engine?.connection }
    func settingsChanged(_ settings: EngineSettings) { engineSettings = settings }
    func accountsChanged(_ status: AccountStatus) { accounts = status }

    func loadSettings() {
        guard let connection = engine?.connection else { return }
        Task {
            engineSettings = try? await connection.call("settings.get", as: EngineSettings.self)
        }
    }

    /// Where kept movies go: the folder chosen in Settings → Downloads, or the Mac's own
    /// Movies folder.
    var moviesFolder: URL? {
        if let chosen = engineSettings?.moviesFolder { return URL(fileURLWithPath: chosen) }
        return FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
    }

    /// Where videos that aren't music go: the folder chosen, or Videos in the Movies folder.
    var videosFolder: URL? {
        if let chosen = engineSettings?.videosFolder { return URL(fileURLWithPath: chosen) }
        return moviesFolder?.appendingPathComponent("Videos", isDirectory: true)
    }

    private var mediaFolders: [String?] { [moviesFolder?.path, videosFolder?.path] }

    /// Settings → Downloads: choose where kept movies ("movies_folder") or kept videos
    /// ("videos_folder") go. The engine keeps the choice; nothing already kept is moved.
    func chooseMediaFolder(_ setting: String, named name: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder your \(name) are kept in."
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setMediaFolder(setting, url.path)
    }

    /// "": the usual folder again.
    func setMediaFolder(_ setting: String, _ path: String) {
        guard let connection = engine?.connection else { return }
        Task {
            do {
                engineSettings = try await connection.call(
                    "settings.set", [setting: path], as: EngineSettings.self)
                keptArrived += 1  // the pages that list these folders look again
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    /// Settings → Downloads: how fast torrents send on what they've fetched.
    func setTorrentUpload(_ limit: String) {
        guard let connection = engine?.connection else { return }
        Task {
            do {
                engineSettings = try await connection.call(
                    "settings.set", ["torrent_upload": limit], as: EngineSettings.self)
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    func setDailyCap(_ downloads: Int) {
        guard let connection = engine?.connection else { return }
        dailyCapAsked = downloads
        Task {
            do {
                engineSettings = try await connection.call(
                    "settings.set", ["daily_cap": downloads], as: EngineSettings.self)
                await refreshQueueStatus()  // the sidebar's counter shows the new limit
            } catch {
                notice = error.localizedDescription
            }
            if dailyCapAsked == downloads { dailyCapAsked = nil }
        }
    }

    /// The daily limit just asked for, until the engine has answered: shown meanwhile, and counted on
    /// from (2026-12-28: two quick clicks on its arrows were one).
    private(set) var dailyCapAsked: Int?

    /// Look up lyrics for every song that has none (LRCLIB, then YouTube Music).
    func findMissingLyrics() { lookForMissing(covers: false) }

    /// Look for the cover of every song that has none, or only a converter's video frame: its
    /// album's own, from the music service. One the owner chose by hand is left.
    func findMissingCovers() { lookForMissing(covers: true) }

    /// A run the queue has still to finish goes on by itself when the app is opened again, and is
    /// shown again with its Undo (2026-12-28: Settings said nothing of it, and pressing the button
    /// put every song in the queue a second time).
    private func takeUpRuns() async {
        for covers in [false, true] {
            let kind = covers ? "artwork" : "lyrics"
            guard let connection = engine?.connection,
                let tally = try? await connection.call("queue.tally", ["kind": kind], as: QueueTally.self),
                tally.isUnderWay, engine?.connection === connection
            else { continue }
            lookForMissing(covers: covers, begun: tally)
        }
    }

    /// Another library's from now on: what the runs before it still have to say isn't shown.
    private func forgetRuns() {
        (lyricsSearch, coverSearch) = (nil, nil)
        for kind in [false, true] { lookTurns[kind, default: 0] += 1 }
    }

    private func lookForMissing(covers: Bool, begun: QueueTally? = nil) {
        switch covers ? coverSearch : lyricsSearch {
        case .working, .undoing: return
        case .finished, nil: break
        }
        let (profile, turn) = (profiles.currentId, (lookTurns[covers] ?? 0) + 1)
        lookTurns[covers] = turn
        func show(_ now: LyricsSearch) {
            guard profiles.currentId == profile, lookTurns[covers] == turn else { return }
            if covers { coverSearch = now } else { lyricsSearch = now }
        }
        func along(_ done: Int, _ total: Int) { show(.working(done: done, total: total)) }
        along(begun?.over ?? 0, begun?.total ?? 0)
        Task {
            var batch = begun?.batchId
            var ended: LyricsRun
            do {
                let jobs: [JobsAnswer.Job]
                if let batch, let connection = engine?.connection {
                    jobs = try await untilOver(batch, of: begun?.total ?? 0, connection, progress: along)
                } else {
                    jobs = try await run(
                        plan: covers ? "artwork" : "lyrics", [covers ? "missing" : "untimed": true],
                        applied: { batch = $0 }, progress: along)
                }
                ended = covers ? LyricsRun(covers: jobs, batch: batch) : LyricsRun(jobs: jobs, batch: batch)
            } catch {
                ended = LyricsRun(stopped: error.localizedDescription, batch: batch, covers: covers)
            }
            show(.finished(ended))
            if covers, profiles.currentId == profile { Covers.shared.changed() }
        }
    }

    /// Undo, beside what that run found: every song's lyrics as they were before it.
    func undoLyrics(_ run: LyricsRun) {
        guard let batch = run.batch, lyricsSearch == .finished(run) else { return }
        let began = undo(batch: batch) {
            guard self.lyricsSearch == .undoing(run) else { return }  // another library's by now
            self.lyricsSearch = .finished($0.map(run.undone) ?? run)
        }
        if began { lyricsSearch = .undoing(run) }
    }

    func undoCovers(_ run: LyricsRun) {
        guard let batch = run.batch, coverSearch == .finished(run) else { return }
        let began = undo(batch: batch) {
            guard self.coverSearch == .undoing(run) else { return }
            self.coverSearch = .finished($0.map(run.undone) ?? run)
            Covers.shared.changed()
        }
        if began { coverSearch = .undoing(run) }
    }

    /// Settings' Undo for the last swap to 256 kbps (`SongQualitySection`).
    func undoSwap(_ batch: String, then: @escaping (_ went: UndoEnd?) -> Void) {
        _ = undo(batch: batch, then: then)
    }

    /// Take a whole batch back (`journal.undo`). `then` is told how it went (the engine says so at
    /// the end of a job, `job.finished`), or nil if it couldn't be started or the engine stopped.
    /// False, and why is said, while the engine is at another long piece of work: it does one at a
    /// time, and they'd share its notes.
    private func undo(batch: String, then: @escaping (_ went: UndoEnd?) -> Void) -> Bool {
        let busy: String? =
            if rebuilding != nil {
                "The library's index is being made again. Undo once that's done."
            } else if importing.folderIsWorking {
                "A folder of songs is being copied in (Import Playlists). Undo once it's done."
            } else if isUndoing {
                "Something else is being undone. Undo this once it's done."
            } else {
                nil
            }
        if let busy {
            notice = busy
            return false
        }
        undoing = then
        Task {
            do {
                _ = try await ask("journal.undo", ["batch_id": batch, "dry_run": false], as: Empty.self)
            } catch {
                guard isUndoing else { return }  // it had ended by then
                undoEnded(nil)
                notice = error.localizedDescription
            }
        }
        return true
    }

    private func undoEnded(_ went: UndoEnd?) {
        let then = undoing
        undoing = nil
        then?(went)
    }

    // MARK: fixing a song by hand

    /// The lyrics as the owner would edit them: the timed ones if there are any. Nil when they
    /// couldn't be read, which is told from a song that has none (2026-12-28).
    /// `found`: it has none, and these are the ones it's shown with as it plays.
    func lyricsText(for track: Track) async -> (text: String, found: Bool)? {
        let kept = try? await ask("library.lyrics", ["path": track.path], as: TrackLyrics.self)
        return kept?.toEdit(shown: timedByItself[track.path]?.lines ?? [])
            ?? (track.lyrics == .none ? ("", false) : nil)
    }

    /// Look for timed lyrics for a song by its names (LRCLIB, then YouTube Music), for
    /// the Edit Details sheet. Nothing is saved until the owner saves the sheet.
    func findLyrics(
        title: String, artist: String, album: String, for track: Track
    ) async -> LyricsAsked {
        guard let connection = engine?.connection else { return .couldntBeAsked }
        // An artist's Top Songs come without their length: the player's then.
        let asked = LyricsLookUp.asked(
            title: title, artist: artist, album: album, length: await length(of: track), for: track)
        guard let found = try? await connection.call("lyrics.find", asked, as: FoundLyrics.self)
        else { return .couldntBeAsked }
        if let synced = found.synced, !synced.isEmpty { return .found(synced, timed: true, source: found.source) }
        if let plain = found.plain, !plain.isEmpty { return .found(plain, timed: false, source: found.source) }
        return found.complete == false ? .couldntBeAsked : .none
    }

    /// What came of looking for a song's lyrics: there being none is told from not knowing.
    enum LyricsAsked {
        case found(String, timed: Bool, source: String?)
        case none
        case couldntBeAsked
    }

    /// Edit → Undo (⌘Z) takes it back, called by what it was (`named`).
    func saveEdit(
        of track: Track, changes: [String: Any], lyrics: String?, coverFile: URL?,
        named: String = "Edit Details"
    ) async throws {
        var options: [String: Any] = ["path": track.path, "changes": changes]
        if let lyrics { options["lyrics"] = lyrics }
        if let coverFile { options["cover_file"] = coverFile.path }
        let library = root
        var batch: String?
        try await run(plan: "edit", options, applied: { batch = $0 })
        if lyrics != nil { timedByItself[track.path] = nil }  // its lyrics are what was saved now
        edited(track, cover: coverFile != nil)
        if let batch { offerUndo(of: batch, track, in: library, named) }
    }

    private func offerUndo(of batch: String, _ track: Track, in library: URL?, _ named: String) {
        guard root == library else { return }  // another library is open by now
        canUndo(named) { $0.undoEdit(batch, of: track, in: library, named) }
    }

    /// Edit → Undo, after Edit Details (2026-12-25): the song's file as it was before the edit, its
    /// names, its cover, its lyrics and its place in the library.
    private func undoEdit(_ batch: String, of track: Track, in library: URL?, _ named: String) {
        guard root == library else { return }
        let began = undo(batch: batch) { went in
            if let said = went?.saidOfAnEdit { self.notice = said }
            // Not taken back, but it may be yet: it's offered again.
            if went?.mayBeTriedAgain ?? true { self.offerUndo(of: batch, track, in: library, named) }
            Task {
                await self.reload()
                self.edited(track, cover: true)  // which edit it was isn't known here
            }
        }
        // The engine was at something else, which is said. (A moment later: offered while undoing,
        // it would be Redo.)
        if !began { Task { offerUndo(of: batch, track, in: library, named) } }
    }

    /// A song's file was changed: its cover (`cover`: it may have another) and its lyrics are shown
    /// as they are now.
    private func edited(_ track: Track, cover: Bool) {
        cover ? Covers.shared.changed() : Covers.shared.forgetAll()
        if player.current?.trackId == track.trackId, let id = track.trackId,
            let now = everything.tracks(withIDs: [id]).first
        {
            showLyrics(for: now)
            player.coverChanged()
        }
    }

    // MARK: a song's file, shown in the Finder

    /// Open the Finder with these songs' files picked out (the owner, 2026-10-10).
    /// Nothing is changed: the files are only pointed at.
    func showInFinder(_ tracks: [Track]) {
        let files = tracks.compactMap { $0.file(in: root) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !files.isEmpty else {
            notice = tracks.count == 1
                ? "That song's file isn't where the library last saw it."
                : "Those songs' files aren't where the library last saw them."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(files)
    }

    // MARK: deleting a download

    /// Send downloads to the Trash (after the owner's yes), or with `keepingFiles` take
    /// them out of the library and keep their files, set aside in the library's
    /// `_Replaced` folder (the owner, 2026-10-10: "delete from library, delete from
    /// computer"). Only songs and videos that were downloaded can go either way: the
    /// engine refuses anything from the owner's own files. A deleted download can be
    /// put back from the Trash, or downloaded again.
    func deleteDownloads(_ tracks: [Track], keepingFiles: Bool = false) {
        let asked = tracks.filter(\.isDownload).map(\.path)
        // Those already on their way out aren't asked for twice (2026-12-28: the second ended in "The file
        // has moved or changed").
        let paths = asked.filter { !deletingNow.contains($0) }
        guard !paths.isEmpty else {
            if !asked.isEmpty { info = goesSoon(asked.count) }
            return
        }
        // The one that's playing is about to go: the next one plays.
        deletingNow.formUnion(paths)
        player.goOn(without: deletingNow)
        let profile = profiles.currentId
        // The song downloading now is finished first, which can take a minute or two: said, once.
        let slow = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled, profiles.currentId == profile, pending.contains(where: \.isRunning) {
                info = goesSoon(paths.count)
            }
        }
        Task {
            defer {
                slow.cancel()
                if profiles.currentId == profile { deletingNow.subtract(paths) }
            }
            var allGone = false
            do {
                if keepingFiles {
                    try await setAside(paths)
                    allGone = true
                } else {
                    let jobs = try await run(plan: "remove", ["paths": paths])
                    allGone = !jobs.isEmpty && jobs.allSatisfy(\.worked)
                }
            } catch {
                if !saidLeftForLater(error, "Not Deleted Yet") { notice = error.localizedDescription }
                await reload()
            }
            // One that has gone isn't suggested again (2026-12-23): it was, the next day.
            guard profiles.currentId == profile, phase == .ready else { return }
            // (The list may still be the one from before, when another reading took over.)
            dontSuggest(tracks.filter { $0.isDownload && !$0.isVideo && (allGone || everything.now($0) == nil) }
                .compactMap(\.sourceId))
        }
    }

    /// The files being deleted now, until each has gone (or hasn't).
    @ObservationIgnored private var deletingNow: Set<String> = []

    private func goesSoon(_ count: Int) -> Info {
        let when = pending.contains(where: \.isRunning) ? "once the song that's downloading now is finished" : "in a moment"
        return Info(
            title: count == 1 ? "It's Being Deleted" : "They're Being Deleted",
            text: "\(count == 1 ? "It goes" : "They go") \(when).")
    }

    /// Take downloads out of the library and keep their files: each as a batch of its
    /// own, so Settings → Deleted Items can put back one song without the others.
    private func setAside(_ paths: [String]) async throws {
        guard let connection = engine?.connection else {
            throw RPCError(code: RPCError.closed, message: "The engine isn't running.")
        }
        var batches: [String] = []
        // One that's refused doesn't keep the others (2026-12-28: those after it were left, though
        // what was said was of that one song).
        var failed: [String] = []
        for path in paths {
            do {
                let plan = try await connection.call(
                    "plan.create", ["kind": "remove", "options": ["paths": [path], "keep": true]],
                    as: PlanAnswer.self)
                let batch = try await connection.call(
                    "plan.apply", ["plan_id": plan.planId], as: BatchAnswer.self)
                batches.append(batch.batchId)
            } catch let error as RPCError where error.code != RPCError.closed {
                failed.append(error.localizedDescription)
            }
        }
        // Each is a file moved: they're over almost as soon as they're asked for, unless a
        // download is under way, which the queue finishes first. Waited for as long as it takes:
        // one still in the queue after a minute was said not to have worked, and then went.
        for batch in batches {
            var jobs: [JobsAnswer.Job] = []
            while true {
                do {
                    jobs = try await connection.call("queue.jobs", ["batch_id": batch], as: JobsAnswer.self).jobs
                } catch { throw RPCError.whileWaiting(error) }
                if jobs.allSatisfy(\.isOver) { break }
                try await Task.sleep(for: .milliseconds(300))
            }
            if let one = jobs.first(where: { !$0.worked }) { failed.append(one.why) }
        }
        await reload()
        if removedAsked { loadRemoved() }
        guard let first = failed.first else { return }
        throw RPCError(code: 0, message: JobsAnswer.notDeleted(failed.count, of: paths.count, why: first))
    }

    // MARK: the downloads deleted from the library and kept (Settings → Deleted Items)

    /// Ask the engine for the log again.
    func loadRemoved() {
        removedAsked = true
        if removedLook == .failed { removedLook = .asking }
        let profile = profiles.currentId
        Task {
            let found = try? await ask("library.removed", [:], as: RemovedAnswer.self)
            guard profiles.currentId == profile else { return }
            if let found, removedLog != found.removed { removedLog = found.removed }
            removedLook = found == nil ? .failed : .answered
        }
    }

    /// Put one back in the library (its Undo): the file returns to where it was, and the
    /// song to the library's lists. It stays in the log, as put back.
    func putBack(_ entry: RemovedSong) {
        guard entry.canPutBack, !puttingBack.contains(entry.batchId) else { return }
        puttingBack.insert(entry.batchId)
        Task {
            defer { puttingBack.remove(entry.batchId) }
            do {
                removedLog = try await ask(
                    "library.put_back", ["batch_id": entry.batchId], as: RemovedAnswer.self
                ).removed
                await reload()  // its heart, plays and playlists come back with it
                listenedVersion += 1
                suggestAgain(everything.videoIDs)
            } catch {
                notice = error.localizedDescription
                loadRemoved()
            }
        }
    }

    // MARK: lyrics

    /// The internet or the engine is back: the lyrics that couldn't be looked up are.
    private func askForLyricsAgain() {
        if lyrics.state == .couldntBeAsked { showLyrics(for: player.current) }
    }

    private func showLyrics(for track: Track?) {
        (lyrics.videoTiming, timingOf) = (.none, nil)
        if lyrics.trackPath != track?.path { lyricsNote = nil }
        guard let track else {
            lyrics.show(.nothingPlaying, for: nil)
            return
        }
        // Looked up for now and never saved: a song played from YouTube Music, and a
        // saved video (which keeps no lyrics of its own).
        let lookUpId = track.videoId ?? (track.isVideo ? track.sourceId : nil)
        guard track.mayHaveLyrics, !(track.videoId.map(apartVideos.contains) ?? false) else {
            lyrics.show(.missing, for: track.path)
            return
        }
        guard let connection = engine?.connection else {
            lyrics.show(.couldntBeAsked, for: track.path)
            return
        }
        lyrics.show(.loading, for: track.path)
        Task {
            var found: TrackLyrics?
            var couldntBeAsked = false
            if track.isVideo, let asked = videoLyricsRequest(for: track, full: false) {
                // A saved video: lyrics already timed to it (by Karaoke, earlier), if any.
                found = try? await connection.call(
                    "lyrics.for_video", asked.params, as: TrackLyrics.self)
            }
            if found?.synced == nil, let lookUpId {
                var asked: [String: Any] = ["title": track.title, "video_id": lookUpId]
                if let artist = track.artist { asked["artist"] = artist }
                if let album = track.album { asked["album"] = album }
                // Published words are told apart by the song's length, and an artist's Top Songs come
                // without theirs: the player's then (2026-12-28: they were said to have none).
                if let length = await length(of: track) { asked["duration_s"] = length }
                guard lyrics.trackPath == track.path else { return }
                found = try? await connection.call("lyrics.find", asked, as: TrackLyrics.self)
                couldntBeAsked = found?.couldntBeAsked ?? true
            } else if found == nil {
                found = try? await connection.call(
                    "library.lyrics", ["path": track.path], as: TrackLyrics.self)
                couldntBeAsked = found == nil
            }
            // The song changed meanwhile, or lyrics timed to its video are already up.
            guard lyrics.trackPath == track.path, lyrics.forVideo == nil else { return }
            let lines = found?.synced.map(LRC.parse) ?? []
            if !lines.isEmpty {
                lyrics.show(.synced(lines), for: track.path, how: found?.how)
                lyrics.follow(player.clock.time)
            } else if let timed = timedByItself[track.path], timed.words == found?.plain {
                lyrics.show(.synced(timed.lines), for: track.path, how: timed.how)
                lyrics.follow(player.clock.time)
            } else if let plain = found?.plain, !plain.isEmpty {
                lyrics.show(.plain(plain), for: track.path)
            } else {
                lyrics.show(couldntBeAsked ? .couldntBeAsked : .missing, for: track.path)
            }
        }
    }

    /// What `lyrics.for_video` is asked for the video that's playing: a song's video
    /// from YouTube (`showing`), or a saved video played from the library. `full` is
    /// the Karaoke button; without it the engine asks YouTube nothing.
    private func videoLyricsRequest(
        for track: Track, showing: ShowingVideo? = nil, full: Bool
    ) -> (videoId: String, params: [String: Any])? {
        guard let artist = track.artist ?? track.albumArtist else { return nil }
        var asked: [String: Any] = ["title": track.title, "artist": artist, "full": full]
        if track.isVideo, let videoId = track.sourceId {
            asked["video_id"] = videoId
            asked["video_path"] = track.path
            if let length = track.durationS { asked["video_duration_s"] = length }
            return (videoId, asked)
        }
        guard let showing else { return nil }
        asked["video_id"] = showing.source.videoId
        asked["video_duration_s"] = showing.source.length
        if track.videoId == nil { asked["song_path"] = track.path }  // a library song
        if let songId = track.sourceId { asked["song_video_id"] = songId }
        if let length = track.durationS { asked["song_duration_s"] = length }
        return (showing.source.videoId, asked)
    }

    /// A song's video has started. A video is rarely the song second for second, so the
    /// song's timed lyrics may be out of step with it. What's done by itself costs
    /// YouTube nothing: lyrics already timed to this video (by Karaoke, on an earlier
    /// play) are shown; otherwise the song's own stay, lit up only if the video is as
    /// long as the song. Lining them up properly is the Karaoke button (`karaoke`).
    private func showLyrics(forVideo showing: ShowingVideo?) {
        guard let track = player.current else { return }
        // What was being timed was the song, or another video: this one is a question of its own.
        if timingOf != showing?.source.videoId { (lyrics.videoTiming, timingOf) = (.none, nil) }
        guard let showing else {
            if lyrics.forVideo != nil { showLyrics(for: track) }  // the song's own again
            return
        }
        let videoId = showing.source.videoId
        guard lyrics.forVideo != videoId else { return }  // already timed to this video
        guard !(track.videoId.map(apartVideos.contains) ?? false) else { return }
        guard let connection = engine?.connection,
            let asked = videoLyricsRequest(for: track, showing: showing, full: false)
        else { return }
        Task {
            let found = try? await connection.call(
                "lyrics.for_video", asked.params, as: TrackLyrics.self)
            guard player.video?.source.videoId == videoId, let track = player.stillOn(track)
            else { return }
            let lines = found?.synced.map(LRC.parse) ?? []
            guard !lines.isEmpty else { return }  // nothing known: the song's words stay
            lyrics.show(.synced(lines), for: track.path, forVideo: videoId, how: found?.how)
            lyrics.follow(player.clock.time)
        }
    }

    /// What's playing with no lyrics in time with it, once it's known that there are none
    /// (`LyricsTiming`): nil when there's nothing to time, or it was tried already. A
    /// channel's video or a trailer isn't a song.
    var untimedLyrics: String? {
        guard let track = player.current, player.isPlaying, lyrics.trackPath == track.path,
            lyrics.state != .loading, lyrics.videoTiming == .none, !isOwnVideo(track.videoId)
        else { return nil }
        let video = player.video
        let what = LyricsTiming.untimed(
            path: track.path, synced: lyrics.isSynced, video: video?.source.videoId,
            videoFits: video?.keepsTime ?? true,
            timedToVideo: video != nil && lyrics.forVideo == video?.source.videoId)
        return what.flatMap { lyricsTiming.isDue($0) ? $0 : nil }
    }

    /// Time the lyrics of what's playing with no click (`LyricsTimer`): a video's as
    /// Karaoke does, a song's from what's published by now or what's heard in it. The
    /// engine leaves a fifth of the day's downloads for songs the owner wants.
    func timeLyricsByItself() {
        guard let what = untimedLyrics, let track = player.current else { return }
        lyricsTiming.noteTried(what)
        if player.video != nil || track.isVideo { return karaoke(byItself: what) }
        guard let connection = engine?.connection else { return }
        var asked: [String: Any] = ["title": track.title]
        if let videoId = track.videoId {
            asked["video_id"] = videoId
            if let artist = track.artist { asked["artist"] = artist }
            if let length = track.durationS ?? playersLength(of: track) { asked["duration_s"] = length }
        } else {
            asked["path"] = track.path
        }
        let words: String? = if case .plain(let shown) = lyrics.state { shown } else { nil }
        (lyrics.videoTiming, timingOf) = (.working, nil)
        Task {
            let found = try? await connection.call("lyrics.time", asked, as: TrackLyrics.self)
            if found == nil { lyricsTiming.noteFailed(what) }  // that says nothing of the song
            await refreshQueueStatus()  // lining two sounds up counts as a download
            let lines = found?.synced.map(LRC.parse) ?? []
            // Kept for the next time it's played: they're not saved in the library.
            if !lines.isEmpty { timedByItself[track.path] = (lines, words, found?.how) }
            // Another song is on, or its video took over: that has its own timing.
            guard let track = player.stillOn(track), player.video == nil else { return }
            lyrics.videoTiming = .none
            guard !lines.isEmpty, !lyrics.isSynced else { return }  // the words stay as they were
            lyrics.show(.synced(lines), for: track.path, how: found?.how)
            lyrics.follow(player.clock.time)
        }
    }

    /// How long the player found the song that's in it to be.
    private func playersLength(of track: Track) -> Double? {
        player.current?.path == track.path && player.clock.duration > 0 ? player.clock.duration : nil
    }

    /// A song's length: as it's listed, else the player's, once it has it (ten seconds at most).
    private func length(of track: Track) async -> Double? {
        if let length = track.durationS { return length }
        for _ in 0..<40 {
            guard player.current?.path == track.path else { return nil }
            if let length = playersLength(of: track) { return length }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    /// The Karaoke button: line the lyrics up with the video that's playing, whatever it
    /// takes. The engine reads the video's sound and its captions from YouTube (once:
    /// the answer is kept, so the same video is in time by itself from then on).
    /// `byItself`: what's being timed with no click (`timeLyricsByItself`).
    func karaoke(byItself what: String? = nil) {
        let byItself = what != nil
        guard let track = player.current, let connection = engine?.connection,
            lyrics.videoTiming != .working
        else { return }
        guard var asked = videoLyricsRequest(for: track, showing: player.video, full: true) else {
            // A film's trailer, say: lyrics are looked for by a song's name and its artist's.
            if !byItself { lyricsNote = "There's no artist's name with this video to look for its lyrics by." }
            return
        }
        if byItself { asked.params["by_itself"] = true }
        let saved = track.isVideo
        (lyrics.videoTiming, timingOf) = (.working, saved ? nil : asked.videoId)
        lyricsNote = nil
        Task {
            let found = try? await connection.call(
                "lyrics.for_video", asked.params, as: TrackLyrics.self)
            if found == nil, let what { lyricsTiming.noteFailed(what) }
            // Fetching the video's sound counted as a download: the counter shows it.
            await refreshQueueStatus()
            guard let track = player.stillOn(track),
                saved || player.video?.source.videoId == asked.videoId
            else { return }
            let lines = found?.synced.map(LRC.parse) ?? []
            guard !lines.isEmpty else {
                // With nobody having asked, and no words on the screen, there's nothing to say.
                // Nor when nothing could be asked: it's tried again by itself.
                lyrics.videoTiming = byItself && (!lyrics.hasLyrics || found == nil) ? .none : .failed
                if !byItself {  // why, when the engine says
                    lyricsNote = found == nil ? Self.lyricsNotAsked : found?.note
                }
                return
            }
            lyrics.show(
                .synced(lines), for: track.path, forVideo: saved ? nil : asked.videoId,
                how: found?.how)
            lyrics.videoTiming = .none
            lyrics.follow(player.clock.time)
        }
    }

    /// Karaoke with the song showing (owner, 2026-10-03: "a karaoke button on all songs,
    /// in case there aren't lyrics: this would search for lyrics, and add them"). Lyrics
    /// are looked for by the song's names (LRCLIB, then YouTube Music; timed ones first).
    /// A song of the owner's gets them saved into its file, as Edit Details would, so
    /// they're there next time; a song played from YouTube shows them for now.
    func karaokeSong() {
        guard let track = player.current, lyrics.videoTiming != .working, !lyrics.isSynced
        else { return }
        lyrics.videoTiming = .working
        lyricsNote = nil
        Task {
            // This song's only: the next one's own timing may have begun by then.
            defer {
                if lyrics.videoTiming == .working, player.stillOn(track) != nil { lyrics.videoTiming = .none }
            }
            let asked = await findLyrics(
                title: track.title, artist: track.artist ?? track.albumArtist ?? "",
                album: track.album ?? "", for: track)
            guard let track = player.stillOn(track) else { return }
            guard case .found(let text, let timed, _) = asked else {
                if case .none = asked {
                    lyricsNote = LyricsLookUp.nothingTimed(shown: lyrics.hasLyrics)
                } else {
                    lyricsNote = Self.lyricsNotAsked
                }
                return
            }
            if !timed, lyrics.hasLyrics {
                lyricsNote = LyricsLookUp.nothingTimed(shown: true)
                return
            }
            let ownSong = track.trackId != nil && track.videoId == nil && !track.isVideo
            if ownSong {
                do {
                    try await saveEdit(
                        of: track, changes: [:], lyrics: text, coverFile: nil, named: "Save Lyrics")
                    guard player.stillOn(track) != nil else { return }  // another song's page by now
                    lyricsNote = timed
                        ? "Timed lyrics found and saved with the song."
                        : "Lyrics found and saved with the song (not timed)."
                } catch {
                    guard player.stillOn(track) != nil else {
                        notice = "Lyrics were found for “\(track.title)” but couldn't be saved: "
                            + error.localizedDescription
                        return
                    }
                    lyricsNote = error.localizedDescription
                }
            } else {
                let lines = timed ? LRC.parse(text) : []
                if !lines.isEmpty {
                    lyrics.show(.synced(lines), for: track.path)
                    lyrics.follow(player.clock.time)
                } else {
                    lyrics.show(.plain(text), for: track.path)
                }
            }
        }
    }

    static let lyricsNotAsked = "The lyrics couldn't be looked up just now. Try again in a moment."

    /// What's been tried by itself while the app has been open.
    private var lyricsTiming = LyricsTiming()
    /// The video whose lyrics are being timed now, or nil for the song's own.
    @ObservationIgnored private var timingOf: String?
    /// The songs timed since the app opened, by path, with the words they had: shown at once
    /// when one is played again.
    @ObservationIgnored private var timedByItself:
        [String: (lines: [LyricLine], words: String?, how: String?)] = [:]

    /// What Karaoke with the song showing came to, said under the song's name.
    private(set) var lyricsNote: String?

    /// The lyrics on screen were lined up with the video that's playing (by its sound
    /// or its captions), not just taken as the song's.
    var lyricsFitVideo: Bool {
        guard let track = player.current, lyrics.trackPath == track.path,
            ["audio", "captions", "caption_text"].contains(lyrics.how ?? "")
        else { return false }
        return track.isVideo || lyrics.forVideo == player.video?.source.videoId
    }

    // MARK: the space bar and the arrows

    /// Space plays and pauses, as in every music app, except while typing in a field.
    /// The arrows work whatever is playing, wherever the app is (the owner, 2026-10-12:
    /// "Arrow keys function everywhere"): left and right go back and on, up and down
    /// move the sound; on Home they move a highlight through the cards, and Return opens
    /// the card it's on. Whose they are at any moment is reckoned in the Kit
    /// (`ArrowKeys`); a list on the page keeps its own up and down, and a field its keys.
    private func installSpaceBar() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            // A click anywhere: the sidebar isn't being gone through by key any more. In the
            // film's window while it's open, the owner is there ("Are you still watching?"
            // counts again): heard here, at the press, since a click of SwiftUI's own on the
            // player kept its double click from being heard (2026-11-09 to 12-17), and under it
            // was held back until the next click.
            if event.type == .leftMouseDown {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.arrowingSidebar = false
                    if self.film.isOpen, let window = event.window, window === self.film.surface.window {
                        self.ownerIsHere()
                    }
                }
                return event
            }
            // While the loading screen is up, the page under it is made and live but unseen: no
            // key reaches it (2026-12-07). Clicks never got through the loading screen, but keys
            // did: an arrow and Return could open a card nobody could see, and keys pressed while
            // the app wasn't answering all arrive at once when it does. That's the one way left
            // that an episode on Home could have started by itself as the app opened, the owner
            // saw it once. A key with ⌘ is the menus', as ever (Quit).
            let loadingScreen = MainActor.assumeIsolated { self?.showingBear ?? false }
            if loadingScreen, !event.modifierFlags.contains(.command) { return nil }
            // The browser window's keys are its page's (2026-12-29: a space typed in a web page's box
            // played and paused the music, and never got there). What's typed there isn't known here,
            // so ⌘← and ⌘→ are always the page's.
            let browsing = event.window is BrowserWindowController.Window
            let typing = event.window?.firstResponder is NSText
            let commandAlone =
                event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command]
            if ArrowKeys.isFields(keyCode: event.keyCode, commandAlone: commandAlone, typing: typing || browsing),
                let responder = event.window?.firstResponder
            {
                responder.keyDown(with: event)
                return nil
            }
            if browsing { return event }
            // A sheet's or a panel's keys are its own (a file panel's arrows, say).
            let elsewhere = event.window?.isSheet == true || event.window is NSPanel
            // Up Next and its like are panels too, of macOS's own kind: space still pauses there.
            let popover = event.window.map { NSStringFromClass(type(of: $0)).contains("Popover") } ?? false
            let list = Self.listWithKeyboard(in: event.window)
            let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            // The film player's Esc, F, M and S (`FilmKey`, 2026-12-23): in its own window only, never
            // while typing, never with ⌘, ⌥ or ⌃, never in a sheet or a panel (a menu's keys never
            // come here). Held down, a key counts once.
            if let key = FilmKey(keyCode: event.keyCode) {
                var place = FilmKey.Place()
                (place.typing, place.elsewhere) = (typing, elsewhere)
                place.held = !event.modifierFlags.intersection([.command, .option, .control]).isEmpty
                let taken = MainActor.assumeIsolated { () -> Bool in
                    guard let self, self.film.isOpen else { return false }
                    let window = self.film.surface.window ?? self.mainWindow
                    place.inFilmWindow = event.window != nil && event.window === window
                    guard FilmKey.isTaken(at: place) else { return false }
                    if !event.isARepeat { self.pressFilm(key) }
                    return true
                }
                if taken { return nil }
            }
            // Esc leaves the video's full screen, whatever has the
            // keyboard's attention (a button's own shortcut wasn't reliable there); on
            // Home it takes the arrows' highlight off the cards.
            if event.keyCode == 53 {
                let left = MainActor.assumeIsolated { () -> Bool in
                    guard let self else { return false }
                    if self.pictureFullScreen {
                        self.setPictureFullScreen(false)
                        return true
                    }
                    guard !typing, !elsewhere, !self.film.isOpen, !self.playerPageShowing,
                        let cards = self.cardKeys, cards.hasHighlight
                    else { return false }
                    cards.clear()
                    self.arrowingSidebar = list == .sidebar
                    return true
                }
                return left ? nil : event
            }
            // Return, on Home: the card the highlight is on is opened.
            if event.keyCode == 36 || event.keyCode == 76 {
                guard plain, !typing, !elsewhere else { return event }
                let opened = MainActor.assumeIsolated { () -> Bool in
                    guard let self, !self.film.isOpen, !self.pictureFullScreen, !self.playerPageShowing
                    else { return false }
                    return self.cardKeys?.open() ?? false
                }
                return opened ? nil : event
            }
            // With ⌘, ⌥, ⌃ or Shift held it's something else's (⌘→ is Next Song).
            guard let key = PlayerKey(keyCode: event.keyCode), plain else { return event }
            let taken = MainActor.assumeIsolated {
                self?.pressed(
                    key, typing: typing, elsewhere: elsewhere && !(popover && key == .playPause),
                    held: event.isARepeat, list: list)
                    ?? false
            }
            return taken ? nil : event
        }
    }

    /// A list that has the keyboard: the sidebar, or one on the page itself.
    private enum KeyboardList { case none, sidebar, page }

    /// Which list has the keyboard in this window, if one has. The sidebar is told from
    /// a list on a page by where it is: at the window's left edge, and narrow.
    private static func listWithKeyboard(in window: NSWindow?) -> KeyboardList {
        guard let list = window?.firstResponder as? NSTableView else { return .none }
        let frame = list.convert(list.visibleRect, to: nil)
        return frame.minX < 1 && frame.width <= 300 ? .sidebar : .page
    }

    /// The keyboard's media keys, a headset's button, Control Centre and the Controls menu
    /// (2026-12-23): the film's while one is open, as the space bar is, and the music's
    /// otherwise. Next and Previous are the episodes', when there is one to go to.
    func press(_ press: MediaPress) {
        guard film.isOpen else {
            switch press {
            case .play, .pause, .toggle:
                if press.startsOrStops(playing: player.isGoing) { player.toggle() }
            case .next: player.next()
            case .previous: player.previous()
            case .place(let seconds): player.seek(to: seconds)
            }
            return
        }
        switch press {
        case .play, .pause, .toggle:
            guard stuck == nil, press.startsOrStops(playing: !film.paused) else { return }
            film.press(.playPause)
        case .next: if nextEpisode != nil { playNextEpisode() }
        case .previous: if previousEpisode != nil { playPreviousEpisode() }
        case .place(let seconds): film.seek(to: seconds)
        }
        keyPresses += 1
    }

    /// One of the film player's letter keys, or Esc (`FilmKey`).
    func pressFilm(_ key: FilmKey) {
        switch key {
        case .escape:
            let window = film.surface.window ?? mainWindow
            switch FilmKey.escape(fullScreen: window?.styleMask.contains(.fullScreen) == true) {
            case .leaveFullScreen: toggleFilmFullScreen()
            case .shut: leaveFilm()
            }
        case .fullScreen: toggleFilmFullScreen()
        case .silence: film.silence(!film.silenced)
        case .subtitles: film.toggleSubtitles()
        }
        if key != .escape { keyPresses += 1 }
    }

    /// A film has opened and its tracks are known: with no subtitles in the standard language, the
    /// plugins that offer them are asked, once, told the title's kind and id and nothing of the file
    /// (`PluginSubtitles`, 2026-12-24). Nothing is said when there are none, or a plugin can't answer.
    private func lookForSubtitles() {
        let (started, language) = (turn.playing, FilmPlayer.language)
        let what = started?.episode?.series ?? started?.item ?? started?.entry?.item
            ?? started?.entry.flatMap { knownItem($0.id) }
        let id = started?.episode?.episodeId ?? started?.entry.map { $0.episodeId ?? $0.id } ?? started?.item?.id
        guard let started, let type = what?.type, let id,
            PluginSubtitles.areAsked(film.tracks, language: language, id: id, apart: started.apart || filmApart)
        else { return }
        let mine = filmsOpened
        Task {
            let found = try? await ask(
                "addon.subtitles", ["type": type, "id": id, "languages": PluginSubtitles.names(of: language)],
                as: PluginSubtitles.Answer.self)
            guard let found, filmsOpened == mine, film.isOpen else { return }
            film.offer(PluginSubtitles.choices(found.subtitles, language: language))
        }
    }

    @ObservationIgnored private var nowPlayingCentre: NowPlayingCentre?
    /// The film that's open is one nothing is remembered of (the Finder kept apart, or Videos →
    /// 18+): Now Playing doesn't name it.
    @ObservationIgnored private(set) var filmApart = false

    /// One of the player's keys was pressed: true if it was taken here.
    /// `held`: the key is being held down, which carries on for the sound and for going
    /// back and forward, but doesn't play and pause over and over.
    private func pressed(
        _ key: PlayerKey, typing: Bool, elsewhere: Bool, held: Bool, list: KeyboardList
    ) -> Bool {
        if key == .playPause, let action = spaceBar {
            // Held down it's one press (2026-12-29: each repeat timed another line).
            if !held { action() }
            return true
        }
        guard !typing else { return false }
        var place = ArrowKeys.Place()
        place.elsewhere = elsewhere
        if key == .playPause {
            guard ArrowKeys.takesSpace(at: place) else { return false }
            if film.isOpen {
                // (Nothing to pause in one that won't start: pressed unseen, its next way would only be offered.)
                if !held, stuck == nil { film.press(key) }
                keyPresses += 1
            } else if !held {
                player.toggle()
            }
            return true
        }
        place.watching = film.isOpen || pictureFullScreen || playerPageShowing
        // A song put back from last time isn't playing yet: the arrows are the sidebar's.
        place.somethingPlaying = player.current != nil && !player.isPutBack
        place.cardsShowing = cardKeys != nil
        place.pageListHasKeyboard = list == .page
        place.arrowingSidebar = list == .sidebar && arrowingSidebar
        switch ArrowKeys.owner(of: key, at: place) {
        case .theirs:
            // Up or down left to the sidebar: it's being gone through by key.
            if list == .sidebar, key == .louder || key == .quieter { arrowingSidebar = true }
            return false
        case .cards:
            arrowingSidebar = false
            cardKeys?.press(key)
            return true
        case .player:
            if film.isOpen {
                film.press(key)
            } else if let place = key.place(from: player.clock.time, length: player.clock.duration) {
                player.seek(to: place)
            } else {
                player.volume = Float(key.volume(from: Double(player.volume), full: 1))
            }
            keyPresses += 1
            return true
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0"
    }
}

/// The clicks on one row of the sidebar (`AppModel.clickedInSidebar`): watched by that
/// row's page alone, so a click on one row doesn't make every other page work.
@MainActor
@Observable
final class SidebarClicks {
    var count = 0
}

struct NamePrompt: Identifiable {
    let id = UUID()
    let title: String
    let button: String
    let name: String
    let done: (String) -> Void
}

private struct FoundLyrics: Decodable {
    let synced: String?
    let plain: String?
    let source: String?
    let complete: Bool?
}

private struct Hello: Decodable {
    let engineVersion: String
    let ytdlpVersion: String?
    let ytdlpBefore: String?
}

/// The lyrics of the song that's playing, and the line being sung.
@MainActor
@Observable
final class LyricsModel {
    enum State: Equatable {
        case nothingPlaying
        case loading
        case synced([LyricLine])
        case plain(String)
        case missing
        /// Nobody could be asked (the internet is away, the engine is starting): it isn't known.
        case couldntBeAsked
    }

    private(set) var state: State = .nothingPlaying
    private(set) var trackPath: String?
    /// Set when these lyrics are timed to the song's video (by its id), not the song.
    private(set) var forVideo: String?
    /// How the engine timed them to a video ("audio", "captions"…), when it did.
    private(set) var how: String?
    private(set) var currentLine: Int?
    /// False while the lyrics' times don't fit what's playing (a music video that isn't
    /// the song second for second): no line is lit up then.
    var timed = true {
        didSet { if !timed { currentLine = nil } }
    }
    /// How timing the lyrics to the video that's playing is going.
    var videoTiming = VideoTiming.none

    enum VideoTiming {
        case none, working, failed
    }

    /// There are lyrics to show right now: a song is on, and its words were found.
    /// Timed lyrics are showing.
    var isSynced: Bool {
        if case .synced = state { true } else { false }
    }

    var hasLyrics: Bool {
        switch state {
        case .synced, .plain: true
        default: false
        }
    }

    /// Why there are none to show (2026-12-28: a song whose lyrics were still being looked for, or couldn't
    /// be, was said to have none).
    var noneSaid: String {
        switch state {
        case .loading: "This song's lyrics are being looked for"
        case .couldntBeAsked: "This song's lyrics couldn't be looked up just now"
        case .nothingPlaying: "Nothing is playing"
        case .missing, .synced, .plain: "This song has no lyrics to show"
        }
    }

    /// Whether there are lyrics, as last known: it holds while the next song's are being
    /// looked for. The player page makes room for lyrics by this, so the cover doesn't
    /// jump across the page and back each time a song changes.
    private(set) var settled = false

    func show(
        _ state: State, for path: String?, forVideo videoId: String? = nil, how: String? = nil
    ) {
        self.state = state
        if state != .loading { settled = hasLyrics }
        trackPath = path
        forVideo = videoId
        self.how = how
        currentLine = nil
    }

    /// Called a few times a second; only changes anything when the line changes.
    func follow(_ time: Double) {
        guard timed, case .synced(let lines) = state else { return }
        let line = LRC.current(at: time, in: lines)
        if line != currentLine { currentLine = line }
    }
}
