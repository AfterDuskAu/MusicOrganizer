import MusicOrganizerKit
import SwiftUI
import UniformTypeIdentifiers

/// Discover → Import Playlists: choose a playlist from somewhere else, see which of its
/// songs you have and which were found on YouTube Music, and download the rest in one
/// go. They arrive in a playlist of the same name.
///
/// Built so far: YouTube and YouTube Music playlists by their link (no sign-in), and since
/// 2026-12-23 the owner's own and Liked Music with their sign-in; Spotify once signed in
/// (Settings → Profile → Spotify), or from Spotify's own copy of your data; Apple Music by
/// a playlist's link, from the Music app on this Mac, from the Music app's own export, or
/// by copying in its song files; SoundCloud playlists by their link; Deezer playlists and
/// albums by their link (no sign-in); any playlist saved as a file (the way in for Amazon
/// Music); and your Loved Tracks and most played on Last.fm, once it's set up (Settings →
/// Profile → Last.fm). The layout of the new places is mine, made of the page's own pieces,
/// until the owner draws it.
struct ImportView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("importSource") private var source = Source.youtube
    @AppStorage("importLink") private var link = ""
    @AppStorage("importDeezerLink") private var deezerLink = ""
    @AppStorage("importAppleLink") private var appleLink = ""
    @AppStorage("importSoundCloudLink") private var soundcloudLink = ""
    @AppStorage("importAppleWay") private var appleWay = AppleWay.musicApp
    @AppStorage("importLastfmList") private var lastfmList = LastfmList.loved
    @State private var spotifyChoice = ""
    @State private var musicAppChoice = ""
    @State private var youtubeChoice = ""
    /// The playlist file chosen in each place, for as long as this page is open: it isn't
    /// remembered.
    @State private var filePaths: [Source: String] = [:]
    /// Which playlist of a file that holds several.
    @State private var fileChoice: String?
    /// The place whose file was read last: the page's list of its playlists is that one's.
    @State private var fileFrom: Source?

    enum Source: String, CaseIterable, Identifiable {
        // "amazon" is what the file's place was saved as before it was named "A File".
        case youtube, spotify, apple, soundcloud, deezer, lastfm, file = "amazon"

        var id: String { rawValue }
        var title: String {
            switch self {
            case .youtube: "YouTube"  // the one place the app says the name (owner, 2026-10-07)
            case .spotify: "Spotify"
            case .apple: "Apple Music"
            case .soundcloud: "SoundCloud"
            case .deezer: "Deezer"
            case .lastfm: "Last.fm"
            case .file: "A File"
            }
        }
    }

    /// The four ways in from Apple Music and the Music app (the owner's choice, 2026-12-23).
    enum AppleWay: String, CaseIterable, Identifiable {
        case musicApp, link, file, folder

        var id: String { rawValue }
        var title: String {
            switch self {
            case .musicApp: "From the Music App"
            case .link: "By Its Link"
            case .file: "From an Exported File"
            case .folder: "Copy In Song Files"
            }
        }
    }

    var body: some View {
        let page = model.importing
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import Playlists").font(.title2.weight(.semibold)).heading()
                    Text(
                        "Bring a playlist across. Its songs are found on the music service and "
                            + "downloaded into a playlist of the same name here."
                    )
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // On a row of its own: the places to bring a playlist from don't fit
                // beside the title in a narrow window.
                Picker("From", selection: $source) {
                    ForEach(Source.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).goldSegments()
                .labelsHidden()
                .fixedSize()
                .disabled(page.isBusy)
                switch source {
                case .youtube: youtube(page)
                case .spotify: spotify(page)
                case .apple: apple(page)
                case .soundcloud: soundcloud(page)
                case .deezer: deezer(page)
                case .file: file(page)
                case .lastfm: lastfm(page)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            if let note = page.note, !showsFolder {
                Divider()
                ImportNote(note: note) { page.note = nil }
            }
            Divider()
            if showsFolder {
                folder(page)
            } else {
                content(page)
            }
        }
        // Whether Last.fm and the sign-ins are set up is asked for when the page opens.
        .onAppear { if model.accounts == nil { model.loadAccounts() } }
        // Another browser or account, or none: the playlists listed were the old one's.
        .onChange(of: model.accounts?.youtube) { page.forgetPlaylists(of: .youtube) }
    }

    private var linkIsEmpty: Bool { link.trimmingCharacters(in: .whitespaces).isEmpty }
    private var youtubeSignedIn: Bool { model.accounts?.youtube?.signedIn == true }

    /// Copy In Song Files has its own lower half: what the folder would bring.
    private var showsFolder: Bool { source == .apple && appleWay == .folder }

    // MARK: where from

    @ViewBuilder
    private func youtube(_ page: ImportPage) -> some View {
        HStack(spacing: 10) {
            TextField("A YouTube or YouTube Music playlist's link (Share → Copy link)", text: $link)
                .textFieldStyle(.roundedBorder)
                .onSubmit { page.open(.youtube(link: link)) }
            Button("Read Playlist", systemImage: "list.bullet.rectangle") {
                page.open(.youtube(link: link))
            }
            .keyboardShortcut(linkIsEmpty && youtubeSignedIn ? nil : .defaultAction)
            .disabled(page.isBusy || link.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        if let account = model.accounts?.youtube, account.signedIn {
            HStack(spacing: 10) {
                Text("Your own:").foregroundStyle(.secondary)
                listed(
                    page, from: .youtube, choice: $youtubeChoice,
                    asking: "Asking for your playlists…", show: "Show My Playlists",
                    isDefault: linkIsEmpty, read: { .youtubeAccount(playlistId: $0) })
            }
            caption(
                "A playlist by its link has to be Public or Unlisted. Your own playlists and "
                    + "Liked Music are read with your sign-in from "
                    + "\(account.browserName ?? "your browser").")
        } else {
            caption(
                "The playlist has to be Public or Unlisted: nothing is signed in to. Your own "
                    + "playlists and Liked Music can be read once your sign-in is set up in "
                    + "Settings → Plugins → Downloads.")
        }
    }

    @ViewBuilder
    private func spotify(_ page: ImportPage) -> some View {
        if model.accounts?.spotify.signedIn == true {
            let lists = page.spotifyPlaylists
            HStack(spacing: 10) {
                listed(
                    page, from: .spotify, choice: $spotifyChoice,
                    asking: "Asking Spotify for your playlists…", show: nil,
                    read: { .spotify(playlistId: $0) })
            }
            .task {
                // Asked once, when Spotify is first chosen; after that only when told to.
                if page.playlists[.spotify] == nil { page.listSpotifyPlaylists() }
            }
            .onChange(of: lists) { chooseFirst(lists, in: $spotifyChoice) }
            .onAppear { chooseFirst(lists, in: $spotifyChoice) }
            caption(
                "Signed in as \(model.accounts?.spotify.name ?? "your Spotify account"). Each song "
                    + "is looked up on the music service, a couple of seconds apiece.")
        } else {
            HStack(spacing: 10) {
                Text("Spotify isn't signed in to yet.")
                OpenSettings(at: "profile", account: "Spotify") { Text("Open Settings…") }
                Spacer(minLength: 0)
            }
            caption(
                "Settings → Profile → Spotify has the steps: your own free app at Spotify, which needs "
                    + "your account to have Premium, then a sign-in on Spotify's own page.")
        }
        // No sign-in and no Premium needed: the copy of your data Spotify sends on request.
        fileRow(
            page, from: .spotify, button: "Choose Spotify's Data…", types: ["zip", "json"],
            message: "Choose the zip Spotify sent you, or a Playlist1.json from inside it.")
        caption(
            "Or Spotify's own copy of your data, with no sign-in: on Spotify's website, Account → "
                + "Privacy → Download your data (it comes by email within days). Its zip has "
                + "your playlists, Liked Songs, and what you've played most.")
    }

    @ViewBuilder
    private func apple(_ page: ImportPage) -> some View {
        HStack(spacing: 10) {
            Picker("Way", selection: $appleWay) {
                ForEach(AppleWay.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(page.isBusy || page.folderIsWorking)
            switch appleWay {
            case .musicApp:
                listed(
                    page, from: .musicApp, choice: $musicAppChoice,
                    asking: "Asking the Music app for its playlists…",
                    show: "Ask the Music App", read: { .musicApp(playlistId: $0) })
            case .link:
                TextField(
                    "An Apple Music playlist's or album's link (··· → Share → Copy Link)",
                    text: $appleLink
                )
                .textFieldStyle(.roundedBorder)
                .onSubmit { page.open(.appleMusic(link: appleLink)) }
                Button("Read Playlist", systemImage: "list.bullet.rectangle") {
                    page.open(.appleMusic(link: appleLink))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(page.isBusy || appleLink.trimmingCharacters(in: .whitespaces).isEmpty)
            case .file:
                fileRow(
                    page, from: .apple, button: "Choose File…",
                    types: ["xml", "txt", "m3u", "m3u8"],
                    message: "Choose what the Music app exported: Library.xml, or a playlist's "
                        + "text or M3U file.")
            case .folder:
                Button("Choose Folder…", systemImage: "folder") { chooseFolder(page) }
                    .disabled(page.folderIsWorking)
                if let folderPath = page.folderPath {
                    Text(URL(fileURLWithPath: folderPath).lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
        }
        caption(appleCaption)
    }

    private var appleCaption: String {
        switch appleWay {
        case .musicApp:
            "Your playlists in the Music app on this Mac. The first time, macOS asks whether "
                + "Bear Media may control Music: choose OK. Only the names of the songs are read; "
                + "nothing in the Music app changes."
        case .link:
            "A playlist or album on Apple Music that's public, or one of yours once it's shared "
                + "(··· → Share → Copy Link). Nothing is signed in to."
        case .file:
            "In the Music app, File → Library → Export Library… saves every playlist as one "
                + "file; or select a playlist and choose File → Library → Export Playlist…. "
                + "The file is only read."
        case .folder:
            "Song files you already have (the Music app keeps them in Music → Music → Media in "
                + "your home folder) are copied into your library, each looked for first so it "
                + "comes in with its proper details. Nothing is copied until you say so, and "
                + "the folder itself is never changed."
        }
    }

    @ViewBuilder
    private func soundcloud(_ page: ImportPage) -> some View {
        HStack(spacing: 10) {
            TextField(
                "A SoundCloud playlist's, album's or EP's link (Share → Copy link)",
                text: $soundcloudLink
            )
            .textFieldStyle(.roundedBorder)
            .onSubmit { page.open(.soundcloud(link: soundcloudLink)) }
            Button("Read Playlist", systemImage: "list.bullet.rectangle") {
                page.open(.soundcloud(link: soundcloudLink))
            }
            .keyboardShortcut(.defaultAction)
            .disabled(page.isBusy || soundcloudLink.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        caption(
            "A public playlist, or a private one by its private link. Each track is read on its "
                + "own, a couple of seconds apiece. A track found for certain on the music "
                + "service comes from there; any other comes from SoundCloud, in your library's "
                + "one format. One SoundCloud only plays locked is looked for by its name.")
    }

    @ViewBuilder
    private func deezer(_ page: ImportPage) -> some View {
        HStack(spacing: 10) {
            TextField("A Deezer playlist's or album's link (Share → Copy link)", text: $deezerLink)
                .textFieldStyle(.roundedBorder)
                .onSubmit { page.open(.deezer(link: deezerLink)) }
            Button("Read Playlist", systemImage: "list.bullet.rectangle") {
                page.open(.deezer(link: deezerLink))
            }
            .keyboardShortcut(.defaultAction)
            .disabled(page.isBusy || deezerLink.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        caption(
            "The playlist has to be public: nothing is signed in to. Each song is looked up on "
                + "the music service, a couple of seconds apiece.")
    }

    /// A playlist saved as a file: the way in for Amazon Music, which has no export of
    /// its own and can't be read from outside, and for any other service's.
    @ViewBuilder
    private func file(_ page: ImportPage) -> some View {
        fileRow(
            page, from: .file, button: "Choose File…", types: ["csv", "tsv", "txt", "m3u", "m3u8"],
            message: "Choose a playlist file: a CSV, a text file or an M3U playlist.")
        caption(
            "Amazon Music can't be read directly and has no export of its own. A service such "
                + "as TuneMyMusic or Soundiiz can save one of your Amazon playlists as a CSV or "
                + "text file: choose that file here. Any playlist file works, from any service: "
                + "a CSV with Title and Artist columns, a text file with Artist - Title on each "
                + "line, or an M3U playlist. The file is only read.")
    }

    /// Choose a file, and which of its playlists when it holds several.
    @ViewBuilder
    private func fileRow(
        _ page: ImportPage, from place: Source, button: String, types: [String], message: String
    ) -> some View {
        HStack(spacing: 10) {
            Button(button, systemImage: "doc") {
                chooseFile(page, from: place, types: types, message: message)
            }
            .disabled(page.isBusy)
            if let path = filePaths[place] {
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if fileFrom == place, page.filePlaylists.count > 1 {
                    Picker(
                        "Playlist",
                        selection: Binding(
                            get: {
                                fileChoice.flatMap { page.filePlaylists.contains($0) ? $0 : nil }
                                    ?? page.filePlaylists[0]
                            },
                            set: { chosen in
                                fileChoice = chosen
                                page.open(.file(path: path, playlist: chosen))
                            })
                    ) {
                        ForEach(page.filePlaylists, id: \.self) { Text($0).tag($0) }
                    }
                    .frame(maxWidth: 300)
                    .disabled(page.isBusy)
                    .help("This file holds several playlists: choose which one to bring across")
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func chooseFile(_ page: ImportPage, from place: Source, types: [String], message: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
        panel.message = message
        panel.prompt = "Read Playlist"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        filePaths[place] = url.path
        (fileChoice, fileFrom) = (nil, place)
        page.open(.file(path: url.path, playlist: nil))
    }

    /// Choose the folder of song files to copy in: the Music app's own to start with.
    private func chooseFolder(_ page: ImportPage) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        let music = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music")
        let usual = [
            music.appendingPathComponent("Music/Media.localized"),
            music.appendingPathComponent("Music/Media"),
            music.appendingPathComponent("iTunes/iTunes Media"),
        ]
        panel.directoryURL = usual.first { FileManager.default.fileExists(atPath: $0.path) } ?? music
        panel.message = "Choose the folder that holds your song files. It's only read."
        panel.prompt = "Read Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        page.readFolder(url.path)
    }

    @ViewBuilder
    private func lastfm(_ page: ImportPage) -> some View {
        if let account = model.accounts?.lastfm, account.connected {
            HStack(spacing: 10) {
                Picker("List", selection: $lastfmList) {
                    ForEach(LastfmList.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: 300)
                Button("Read List", systemImage: "list.bullet.rectangle") {
                    page.open(.lastfm(list: lastfmList.rawValue))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(page.isBusy)
                Spacer(minLength: 0)
            }
            caption(
                "From \(account.user ?? "your")'s Last.fm, up to 1,000 songs. Each song is looked "
                    + "up on the music service, a couple of seconds apiece.")
        } else {
            HStack(spacing: 10) {
                Text("Last.fm isn't set up yet.")
                OpenSettings(at: "profile", account: "Last.fm") { Text("Open Settings…") }
                Spacer(minLength: 0)
            }
            caption(
                "Settings → Profile → Last.fm has the steps: your Last.fm username, and a free "
                    + "API key from Last.fm. There's no password to type.")
        }
    }

    /// The playlists a place listed, to choose one from; or, before it's asked (`show`), a
    /// button that asks it.
    @ViewBuilder
    private func listed(
        _ page: ImportPage, from place: PlaylistLister, choice: Binding<String>, asking: String,
        show: String?, isDefault: Bool = true, read: @escaping (String) -> ImportRequest
    ) -> some View {
        let lists = page.playlists[place]
        if page.isListing(place) {
            ProgressView().controlSize(.small)
            Text(asking).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        } else if lists == nil, let show {
            Button(show, systemImage: "music.note.list") { page.listPlaylists(from: place) }
                .disabled(page.isListing(place) || page.isBusy)
            Spacer(minLength: 0)
        } else if let lists, !lists.isEmpty {
            Picker("Playlist", selection: choice) {
                ForEach(lists) { list in
                    Text(list.label).tag(list.id).disabled(!list.readable)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 420)
            .onAppear { chooseFirst(lists, in: choice) }
            .onChange(of: lists) { chooseFirst(lists, in: choice) }
            Button("Read Playlist", systemImage: "list.bullet.rectangle") {
                page.open(read(choice.wrappedValue))
            }
            .keyboardShortcut(isDefault ? .defaultAction : nil)
            .disabled(page.isBusy || lists.first { $0.id == choice.wrappedValue }?.readable != true)
            Spacer(minLength: 0)
            Button("Refresh", systemImage: "arrow.clockwise") { page.listPlaylists(from: place) }
                .disabled(page.isListing(place) || page.isBusy)
                .help("Ask for the playlists again")
        } else {
            Text(page.listProblems[place] ?? "No playlists were found.")
                .foregroundStyle(page.listProblems[place] == nil ? Color.secondary : Color.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Refresh", systemImage: "arrow.clockwise") { page.listPlaylists(from: place) }
                .disabled(page.isListing(place) || page.isBusy)
                .help("Ask for the playlists again")
        }
    }

    /// Keep the choice on a playlist that's there and can be read.
    private func chooseFirst(_ lists: [SpotifyPlaylist], in choice: Binding<String>) {
        if lists.first(where: { $0.id == choice.wrappedValue })?.readable != true {
            choice.wrappedValue = lists.first { $0.readable }?.id ?? ""
        }
    }

    private func caption(_ words: String) -> some View {
        Text(words)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: a folder of song files

    @ViewBuilder
    private func folder(_ page: ImportPage) -> some View {
        switch page.folder {
        case .idle:
            Message(
                symbol: "folder", title: "Copy in your song files",
                text: "Choose the folder that holds them above. You'll see what was found, and how "
                    + "they'd come in, before anything is copied."
            ) {}
            .task { await page.findCopying() }
        case .working(let said):
            VStack(spacing: 12) {
                if let share = said.share {
                    ProgressView(value: share).levelTint().frame(maxWidth: 320)
                } else {
                    ProgressView()
                }
                Text(page.folderName).font(.headline)
                Text(said.total > 1 ? "\(said.message): \(said.done) of \(said.total)" : said.message)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text(
                    "Each song is looked for on the music service, a couple of seconds apiece. If "
                        + "Bear Media is closed meanwhile, choosing the folder again carries on "
                        + "where it stopped."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready(let found), .copying(let found):
            let copying = page.folder == .copying(found)
            Message(
                symbol: "folder.badge.plus", title: page.folderName,
                text: [found.words, found.wontFit].compactMap { $0 }.joined(separator: "\n\n")
            ) {
                Button("Choose Another Folder") { page.closeFolder() }
                    .disabled(copying)
                Button("Copy In (\(found.copies.formatted()))", systemImage: "square.and.arrow.down") {
                    page.copyFolderIn()
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .disabled(copying)
                .help(
                    (found.copies == 1 ? "Copies this song" : "Copies these \(found.copies) songs") + " into your library, about "
                        + "\(Int(found.megabytes.rounded())) MB. The folder isn't changed.")
            }
        case .copied(let stands):
            VStack(spacing: 0) {
                Message(
                    // The check only once they're all in: beside "1 of 11 so far" it said done.
                    symbol: !stands.isOver ? "folder.badge.plus"
                        : stands.failed > 0 ? "exclamationmark.triangle" : "checkmark.circle",
                    title: page.folderName,
                    text: stands.words
                        + (page.someNotIdentified
                            ? " Those that weren't found are in the sidebar's Not Identified Yet." : "")
                ) {
                    if stands.isOver, stands.failed > 0, let folderPath = page.folderPath {
                        Button("Try Again") { page.readFolder(folderPath) }
                            .help("Reads the folder again, and shows what's left to copy in.")
                    }
                    Button(stands.isOver ? "Done" : "Choose Another Folder") { page.closeFolder() }
                }
                if !stands.problems.isEmpty { notCopied(stands) }
            }
            .task(id: stands.batchId) {
                // Only while this is the page showing: a page out of sight keeps its work going.
                while !Task.isCancelled {
                    if model.pageShowing == .importPlaylists, !model.inMenuBar {
                        await page.lookAgain()
                    }
                    try? await Task.sleep(for: .seconds(4), tolerance: .seconds(1))
                }
            }
        case .nothingNew(let words):
            Message(symbol: "checkmark.circle", title: page.folderName, text: words) {
                Button("Done") { page.closeFolder() }
            }
        case .failed(let why):
            Message(symbol: "exclamationmark.triangle", title: "That didn't work", text: why) {
                if let folderPath = page.folderPath {
                    Button("Try Again") { page.readFolder(folderPath) }
                }
            }
        }
    }

    /// The songs that couldn't be copied in, each with why.
    private func notCopied(_ stands: CopiedIn) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(stands.problems) { problem in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(problem.name).lineLimit(1).truncationMode(.middle)
                        Text(problem.why).font(.callout).foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                }
                if stands.failed > stands.problems.count {
                    Text("And \((stands.failed - stands.problems.count).formatted()) more.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        .frame(maxHeight: 260)
    }

    // MARK: what was read

    @ViewBuilder
    private func content(_ page: ImportPage) -> some View {
        switch page.phase {
        case .idle:
            Message(
                symbol: "square.and.arrow.down.on.square", title: "Bring a playlist across",
                text: "Choose a playlist above. You'll see which of its songs you already have "
                    + "and which were found, before anything is downloaded."
            ) {}
        case .reading:
            VStack(spacing: 12) {
                ProgressView()
                if page.readOf > 0 {
                    Text("Reading its tracks: \(page.readDone) of \(page.readOf)").monospacedDigit()
                } else {
                    Text("Reading the playlist…")
                }
                Button("Stop") { page.stop() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let why):
            Message(symbol: "exclamationmark.triangle", title: "That didn't work", text: why) {
                Button("Try Again") { again(page) }
            }
        case .finding, .ready:
            VStack(spacing: 0) {
                summary(page)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(page.rows) { row in
                            ImportRowView(
                                row: row,
                                ticked: page.ticked.contains(row.id),
                                tick: { on in
                                    if on { page.ticked.insert(row.id) } else { page.ticked.remove(row.id) }
                                })
                            Divider().padding(.leading, 62)
                        }
                    }
                }
            }
        }
    }

    private func again(_ page: ImportPage) {
        if let asked = page.lastAsked { page.open(asked) }
    }

    /// The playlist's name, the sums, and the one button.
    private func summary(_ page: ImportPage) -> some View {
        let counts = page.counts
        let songs = page.toDownload.count
        // (Not while it's being sent: the playlist it's making is there a moment before its songs.)
        let joins =
            page.isInItsPlaylist || page.downloading
            ? nil : Imports.playlist(named: page.name, in: model.listening.playlists)
        let makes = joins == nil ? "Makes your playlist" : "Adds to your playlist"
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(page.name).font(.title3.weight(.semibold)).heading().lineLimit(1)
                if page.phase == .finding {
                    ProgressView(value: Double(page.done), total: Double(max(page.rows.count, 1))).levelTint()
                        .frame(maxWidth: 260)
                    Text("Finding its songs on the music service: \(page.done) of \(page.rows.count)")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Text(Imports.summary(counts, ticked: min(page.ticked.count, counts.unsure)))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if let problem = page.problem {
                        Text(problem).font(.callout).foregroundStyle(.orange)
                    }
                    if page.tooLong {
                        Text("It's longer than can be read at once: these are its first songs.")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    if let unread = Imports.unreadNote(page.unreadTracks) {
                        Text(unread).font(.callout).foregroundStyle(.orange)
                    }
                    if let joins {
                        Text(Imports.joinsNote(joins)).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if page.phase == .finding {
                Button("Stop") { page.stop() }
                    .help("Stop looking. What's been found so far is kept.")
            }
            let left = counts.waiting + counts.unread
            if page.phase == .ready, left > 0 {
                Button("Carry On") { page.carryOn() }
                    .disabled(!page.canCarryOn)
                    .help(
                        left == 1
                            ? "Look for the song that hasn't been looked for yet"
                            : "Look for the \(left) songs that haven't been looked for yet")
            }
            if page.downloading {
                ProgressView().controlSize(.small)
            }
            Button(
                songs > 0
                    ? "Download Automatically (\(songs))"
                    : joins == nil ? "Make the Playlist" : "Add to the Playlist",
                systemImage: songs > 0 ? "arrow.down.circle" : "music.note.list"
            ) {
                page.downloadAutomatically()
            }
            .controlSize(.large)
            .disabled(
                page.phase != .ready || page.downloading
                    || (songs == 0 && counts.owned == 0 && counts.queued == 0))
            .help(
                songs > 0
                    ? "\(makes) \"\(page.name)\" and downloads \(songs == 1 ? "this song" : "these \(songs) songs") into "
                        + "it, with nothing more to click. \(songs == 1 ? "It counts" : "They count") towards your daily limit."
                    : joins == nil
                        ? "Makes your playlist \"\(page.name)\" from the songs you already have"
                        : "Adds the songs you already have to your playlist \"\(page.name)\"")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}

/// One song of the playlist: what it's called there, and what it is to the owner.
private struct ImportRowView: View {
    let row: ImportRow
    let ticked: Bool
    let tick: (Bool) -> Void
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        let candidate = row.found?.candidate
        HStack(spacing: 12) {
            Group {
                if let candidate {
                    CoverView(track: candidate.result.track, size: .small, corner: 4)
                } else {
                    RoundedRectangle(cornerRadius: 4).fill(.quaternary)
                        .overlay { Image(systemName: "music.note").foregroundStyle(.secondary) }
                }
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.track.title).lineLimit(1)
                Text(row.track.artistName).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            state
        }
        .padding(.horizontal, 20)
        .frame(height: 44)
        .background(hovering ? AnyShapeStyle(.quaternary.opacity(0.5)) : AnyShapeStyle(.clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) {
            // Hear what was found before downloading it. Nothing is saved.
            if let candidate { model.player.play([candidate.result.track], startAt: 0) }
        }
        .takesFirstClick()
        .help(candidate == nil ? "" : "Double-click to play what was found, from the music service")
    }

    @ViewBuilder
    private var state: some View {
        switch row.found?.kind {
        case nil:
            Text("Waiting").foregroundStyle(.tertiary)
        case .owned:
            Label("In your library", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .queued:
            Label("On its way", systemImage: "arrow.down.circle").foregroundStyle(.secondary)
        case .found:
            Label("Will download", systemImage: "arrow.down.circle.fill")
                .foregroundStyle(Color.accentColor)
        case .unsure:
            VStack(alignment: .trailing, spacing: 1) {
                Toggle(
                    "Download anyway",
                    isOn: Binding(get: { ticked }, set: { tick($0) })
                )
                .toggleStyle(.checkbox)
                Text(unsureWords).font(.caption).foregroundStyle(.orange).lineLimit(1)
            }
        case .notFound where row.found?.isUnread == true:
            Label("Not looked for yet", systemImage: "arrow.clockwise").foregroundStyle(.orange)
                .help((row.found?.why ?? "") + " Carry On looks for it again.")
        case .notFound:
            Label("Not found", systemImage: "questionmark.circle").foregroundStyle(.secondary)
                .help(row.found?.why ?? "")
        }
    }

    /// Why it isn't certain, and what the likeliest song is called.
    private var unsureWords: String {
        let why = row.found?.why ?? "Not a certain match."
        guard let candidate = row.found?.candidate else { return why }
        return "\(why) Found: \(candidate.title), \(candidate.artistName)"
    }
}

/// What's said once an import's downloads are queued, or what went wrong.
private struct ImportNote: View {
    let note: ImportPage.Note
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            switch note {
            case .started:
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            // The words take the room there is and wrap inside it.
            Text(words).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Close this note. The downloads carry on.")
        }
        .font(.callout)
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(Theme.current.panel)
    }

    private var words: String {
        switch note {
        case .started(let words): words
        case .failed(let why): why
        }
    }
}
