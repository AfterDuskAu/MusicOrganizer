import Foundation
import MusicOrganizerKit
import Observation

/// Discover → Import Playlists: a playlist read from where it lives, each of its songs
/// found on YouTube Music, and what's said once its downloads are queued. And (2026-12-23)
/// a folder of the owner's song files, read and copied in.
@MainActor
@Observable
final class ImportPage {
    enum Phase: Equatable {
        case idle, reading, finding, ready
        case failed(String)
    }

    enum Note: Equatable {
        case started(String)
        case failed(String)
    }

    /// A folder of song files being copied in (the engine's `import.folder` job).
    enum FolderPhase: Equatable {
        case idle
        /// Read and looked for: what the engine last said of it.
        case working(IndexRebuild)
        /// Ready to copy in: what it would bring.
        case ready(FolderCopy)
        case copying(FolderCopy)
        /// In the queue: how many are in, and which couldn't be (2026-12-24).
        case copied(CopiedIn)
        case nothingNew(String)
        case failed(String)
    }

    /// `token`: what this reading (this looking) says how far it's got by.
    typealias Read = (_ what: ImportRequest, _ token: String) async throws -> ImportedPlaylist
    typealias List = (_ from: PlaylistLister) async throws -> [SpotifyPlaylist]
    typealias Find = (_ tracks: [ImportTrack], _ token: String) async throws -> [ImportFound]
    typealias Download = (
        _ name: String, _ owned: [String], _ songs: [ImportCandidate], _ onTheirWay: [String]
    ) async throws -> String
    typealias StartFolder = (_ path: String) async throws -> Void
    typealias CopyIn = (_ found: FolderCopy) async throws -> CopiedIn
    typealias LookAtCopying = (_ batch: String?) async throws -> CopiedIn

    private(set) var phase = Phase.idle
    /// The playlist's name where it came from: the owner's playlist gets the same one.
    private(set) var name = ""
    private(set) var rows: [ImportRow] = []
    /// How many of the songs have been looked for so far.
    private(set) var done = 0
    /// Why the looking stopped early, if it did (YouTube asked us to slow down, say).
    private(set) var problem: String?
    private(set) var downloading = false
    /// The playlist is longer than was read: only its first songs are listed.
    private(set) var tooLong = false
    /// How many of the playlist's tracks couldn't be read, and aren't among `rows`.
    private(set) var unreadTracks = 0
    /// Its songs have been put in the owner's playlist once: it's this import's own from then on.
    private(set) var isInItsPlaylist = false
    /// The playlists in the file last read, when it holds several: one is chosen.
    private(set) var filePlaylists: [String] = []
    /// The not-sure songs the owner ticked to download anyway.
    var ticked = Set<Int>()
    var note: Note?
    /// How far the reading has got, for a playlist read a track at a time (SoundCloud's).
    private(set) var readDone = 0
    private(set) var readOf = 0

    /// The playlists each place listed, to choose one from: the signed-in Spotify
    /// account's, the Music app's, the owner's own on the music service.
    private(set) var playlists: [PlaylistLister: [SpotifyPlaylist]] = [:]
    /// The places being asked for their playlists now: each on its own, so one that waits
    /// (the Music app on macOS's question) doesn't hold up another.
    private(set) var listingFrom: Set<PlaylistLister> = []
    private(set) var listProblems: [PlaylistLister: String] = [:]

    /// A folder of song files being copied in.
    private(set) var folder = FolderPhase.idle
    private(set) var folderName = ""
    /// Where that folder is, to read it again.
    private(set) var folderPath: String?
    /// Whether some of its songs came in under their own names (the sidebar's Not Identified Yet).
    private(set) var someNotIdentified = false
    /// The copying the owner has closed the page on: it isn't shown by itself again.
    @ObservationIgnored private var putAway: String?

    @ObservationIgnored var read: Read?
    @ObservationIgnored var list: List?
    @ObservationIgnored var find: Find?
    @ObservationIgnored var download: Download?
    @ObservationIgnored var startFolder: StartFolder?
    @ObservationIgnored var copyIn: CopyIn?
    @ObservationIgnored var lookAtCopying: LookAtCopying?
    /// What was asked for last, for Try Again.
    private(set) var lastAsked: ImportRequest?
    /// Goes up with each new playlist read: an older one's answers are dropped.
    @ObservationIgnored private var run = 0
    /// The last asking of each place for its playlists: an earlier one's answer isn't wanted, nor one that comes
    /// once another profile is in use, or another account signed in (2026-12-30: it was shown as theirs).
    @ObservationIgnored private var listAsked = 0
    @ObservationIgnored private var lastListAsked: [PlaylistLister: Int] = [:]
    /// The folder's own, as `run` is the playlist's: the two go on side by side.
    @ObservationIgnored private var folderRun = 0
    @ObservationIgnored private var chunkStart = 0
    /// The lines being looked for now.
    @ObservationIgnored private var chunk: [Int] = []
    /// The lines that couldn't be looked for at an earlier try.
    @ObservationIgnored private var unreadBefore: Set<Int> = []

    private var readingToken: String { "\(ImportRequest.readingToken)-\(run)" }
    /// Each lot's own, so what's said of one can't be put on another's lines.
    private var findingToken: String { "import-\(run)-\(chunkStart)" }

    var isBusy: Bool { phase == .reading || phase == .finding || downloading }
    var counts: Imports.Counts { Imports.counts(rows) }
    var canCarryOn: Bool { Imports.canCarryOn(rows, ready: phase == .ready, downloading: downloading) }
    var toDownload: [ImportCandidate] { Imports.toDownload(rows, ticked: ticked) }
    func isListing(_ place: PlaylistLister) -> Bool { listingFrom.contains(place) }

    /// While a folder is read and looked for, the engine's job notes are its.
    var folderIsWorking: Bool {
        if case .working = folder { return true }
        if case .copying = folder { return true }
        return false
    }

    /// The signed-in Spotify account's playlists, to choose one from.
    var spotifyPlaylists: [SpotifyPlaylist] { playlists[.spotify] ?? [] }

    /// Back to how the page starts: another profile's library is in use now. Anything
    /// still being read or looked for is dropped when it comes back.
    func reset() {
        run += 1
        (phase, rows, name, ticked, note, done, problem) = (.idle, [], "", [], nil, 0, nil)
        (tooLong, downloading, filePlaylists, readDone, readOf) = (false, false, [], 0, 0)
        (unreadTracks, isInItsPlaylist) = (0, false)
        (playlists, listProblems, lastAsked) = ([:], [:], nil)
        // The engine is started again for the other library, and a folder's job ends with it.
        (folder, folderName, folderPath, putAway) = (.idle, "", nil, nil)
        folderRun += 1
        (listingFrom, lastListAsked) = ([], [:])
    }

    /// The engine stopped (it's being started again, or it ended by itself): a folder it
    /// was reading won't say it has finished, so the page says so and can be asked again.
    func engineStopped() {
        guard folderIsWorking else { return }
        folderRun += 1
        folder = .failed(
            "Bear Media's engine was started again before the folder was finished. Choose the "
                + "folder again: it carries on where it stopped.")
    }

    /// Ask a place which playlists the owner has there.
    func listPlaylists(from place: PlaylistLister) {
        guard !listingFrom.contains(place), let list else { return }
        listingFrom.insert(place)
        listProblems[place] = nil
        listAsked += 1
        let mine = listAsked
        lastListAsked[place] = mine
        Task {
            defer { if lastListAsked[place] == mine { listingFrom.remove(place) } }
            do {
                let listed = try await list(place)
                guard lastListAsked[place] == mine else { return }
                playlists[place] = listed
            } catch {
                guard lastListAsked[place] == mine else { return }
                playlists[place] = []
                listProblems[place] = error.localizedDescription
            }
        }
    }

    /// Ask Spotify which playlists the signed-in account has.
    func listSpotifyPlaylists() { listPlaylists(from: .spotify) }

    /// Signed out, or signed in as someone else: the old list isn't theirs.
    func forgetPlaylists(of place: PlaylistLister) {
        (playlists[place], listProblems[place], lastListAsked[place]) = (nil, nil, nil)
        listingFrom.remove(place)
    }

    func forgetSpotifyPlaylists() { forgetPlaylists(of: .spotify) }

    /// Read a playlist from where it lives, then look for each of its songs.
    func open(_ what: ImportRequest) {
        guard !isBusy, let read else { return }
        lastAsked = what
        run += 1
        let mine = run
        (phase, rows, name, ticked, note, done, problem) = (.reading, [], "", [], nil, 0, nil)
        (readDone, readOf) = (0, 0)
        unreadBefore = []
        (unreadTracks, isInItsPlaylist) = (0, false)
        let token = readingToken
        if case .file = what {} else { filePlaylists = [] }
        Task {
            do {
                let playlist = try await read(what, token)
                guard mine == run else { return }
                name = playlist.name
                if case .file = what { filePlaylists = playlist.playlists ?? [] }
                rows = playlist.tracks.enumerated().map { ImportRow(id: $0.offset, track: $0.element) }
                guard !rows.isEmpty else {
                    phase = .failed("That playlist has no songs in it that can be read.")
                    return
                }
                (tooLong, unreadTracks) = (playlist.more == true, playlist.unread ?? 0)
                await findRest(mine)
            } catch {
                guard mine == run else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Stop, pressed while a playlist is read or its songs are looked for: a long one held every
    /// control here for half an hour (2026-12-24). What's been found is kept, and Carry On looks
    /// for the rest. What the engine is still on comes to nothing.
    func stop() {
        switch phase {
        case .reading: phase = .idle
        case .finding: phase = .ready
        default: return
        }
        run += 1
    }

    /// Look for the songs that haven't been looked for yet (after the looking stopped
    /// early: what was found before then is kept).
    func carryOn() {
        guard canCarryOn else { return }
        for index in rows.indices where rows[index].found?.isUnread == true {
            rows[index].found = nil
            unreadBefore.insert(index)
        }
        let mine = run
        Task { await findRest(mine) }
    }

    private func findRest(_ mine: Int) async {
        guard let find else { return }
        (phase, problem) = (.finding, nil)
        // Only those not looked for yet: one that couldn't be may be among many that were.
        let waiting = Imports.stillToFind(rows, later: unreadBefore)
        let looked = rows.count - waiting.count
        done = looked
        for start in stride(from: 0, to: waiting.count, by: Imports.atOnce) {
            chunk = Array(waiting[start..<min(start + Imports.atOnce, waiting.count)])
            chunkStart = looked + start
            do {
                let found = try await find(chunk.map { rows[$0].track }, findingToken)
                guard mine == run else { return }
                for (place, answer) in zip(chunk, found) { rows[place].found = answer }
            } catch {
                guard mine == run else { return }
                problem = error.localizedDescription
                break
            }
            done = chunkStart + chunk.count
        }
        phase = .ready
    }

    /// The engine says how far one lot of songs has got, and what it found for the last of them.
    func progress(_ token: String, done: Int, found: ImportFound?) {
        guard phase == .finding, token == findingToken else { return }
        self.done = min(chunkStart + done, rows.count)
        Imports.put(found, done: done, of: chunk, in: &rows)
    }

    /// The engine says how far the reading of a playlist has got (one read a track at a
    /// time: SoundCloud's).
    func reading(_ token: String, done: Int, of total: Int) {
        if phase == .reading, token == readingToken { (readDone, readOf) = (done, total) }
    }

    /// Make the owner's playlist of the same name, put the songs they already have in
    /// it, and queue the rest: each joins the playlist as it arrives.
    func downloadAutomatically() {
        guard phase == .ready, !downloading, let download else { return }
        let songs = toDownload
        let owned = Imports.ownedIds(rows)
        let coming = Imports.onTheirWay(rows)
        guard !songs.isEmpty || !owned.isEmpty || !coming.isEmpty else {
            note = .failed("There's nothing here that can be put in a playlist.")
            return
        }
        downloading = true
        let mine = run
        Task {
            defer { if mine == run { downloading = false } }
            do {
                let words = try await download(name, owned, songs, coming)
                guard mine == run else { return }
                // What was sent is on its way now: it isn't offered a second time.
                let sent = Set(songs.map(\.videoId))
                for index in rows.indices {
                    if let found = rows[index].found, let candidate = found.candidate,
                        sent.contains(candidate.videoId), found.kind != .owned
                    {
                        rows[index].found = ImportFound(state: .queued, candidate: candidate)
                    }
                }
                (ticked, isInItsPlaylist) = ([], true)
                note = .started(words)
            } catch {
                guard mine == run else { return }  // another profile's page by now
                note = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: a folder of song files (2026-12-23)

    /// Read a folder of song files and look for each song: the engine's job, whose notes
    /// come to `folderSaid`. Nothing is copied yet.
    func readFolder(_ path: String) {
        guard !folderIsWorking, let startFolder else { return }
        (folderName, folderPath) = (URL(fileURLWithPath: path).lastPathComponent, path)
        folder = .working(IndexRebuild(message: "Starting…"))
        folderRun += 1
        let mine = folderRun
        Task {
            do {
                try await startFolder(path)
            } catch {
                if mine == folderRun, case .working = folder { folder = .failed(error.localizedDescription) }
            }
        }
    }

    /// What the engine says of the folder's job: how far it has got, or how it ended.
    func folderSaid(_ said: IndexRebuild, ended: FolderEnd?) {
        guard case .working = folder else { return }
        switch ended {
        case nil: folder = .working(said)
        case .failed(let why): folder = .failed(why)
        case .read(let found):
            folder = found.copies > 0 ? .ready(found) : .nothingNew(Self.nothingNew(found))
        }
    }

    enum FolderEnd: Sendable {
        case read(FolderCopy)
        case failed(String)
    }

    /// Copy the songs in: the plan is applied, and the queue copies each.
    func copyFolderIn() {
        guard case .ready(let found) = folder, let copyIn else { return }
        folder = .copying(found)
        folderRun += 1
        let mine = folderRun
        Task {
            do {
                let copied = try await copyIn(found)
                guard mine == folderRun else { return }  // another profile's page by now
                folder = .copied(copied)
                someNotIdentified = found.notIdentified > 0
            } catch {
                guard mine == folderRun else { return }
                folder = .failed(error.localizedDescription)
            }
        }
    }

    /// Ask the engine how the copying stands, while it's going on.
    func lookAgain() async {
        guard case .copied(let was) = folder, !was.isOver, let lookAtCopying,
            let now = try? await lookAtCopying(was.batchId),
            case .copied(let still) = folder, still.batchId == was.batchId, now != still
        else { return }
        folder = .copied(now)
    }

    /// A folder still being copied in when the app was closed goes on by itself once it's
    /// opened again: the page says how it stands.
    func findCopying() async {
        guard folder == .idle, let lookAtCopying, let now = try? await lookAtCopying(nil),
            folder == .idle, !now.isOver, now.batchId != putAway
        else { return }
        folderPath = now.folder
        folderName = now.folder.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Your song files"
        (folder, someNotIdentified) = (.copied(now), false)
    }

    func closeFolder() {
        if folderIsWorking { return }
        if case .copied(let stands) = folder { putAway = stands.batchId }
        (folder, folderName) = (.idle, "")
    }

    static func nothingNew(_ found: FolderCopy) -> String {
        found.words + " There's nothing new to copy in."
    }
}
