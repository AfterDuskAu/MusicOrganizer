import XCTest

@testable import MusicOrganizerKit

/// Several downloads from one torrent (2026-12-24): which one a page shows, which waits its turn,
/// what Downloads lists as one follows another, and one whose file has gone. Every name is made up.
final class KeepTurnsTests: XCTestCase {
    /// 2026-12-29: a film all here that couldn't be put in its folder was forgotten, and deleted a day later.
    func testOneThatCouldntBePutInItsFolderStaysRemembered() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func status(_ more: String) throws -> TorrentStatus {
            let text = #"{"state":"finished","peers":0,"bytes_per_second":0,"progress":1"# + more + "}"
            return try decoder.decode(TorrentStatus.self, from: Data(text.utf8))
        }
        let waits = try status(#","keep_error":"The disk is full.","keep_waits":true"#)
        XCTAssertTrue(waits.staysPending(isAddress: false, online: true))
        XCTAssertEqual(waits.keepLine, "It's all here, but couldn't be put in its folder: The disk is full.")
        let failed = try status(#","keep_error":"That isn't a film.","keep_waits":false"#)
        XCTAssertFalse(failed.staysPending(isAddress: false, online: true))
        XCTAssertFalse(failed.staysPending(isAddress: false, online: false))
        XCTAssertFalse(failed.staysPending(isAddress: true, online: true))
        XCTAssertTrue(failed.staysPending(isAddress: true, online: false))  // its address, with no internet
        XCTAssertFalse(try status(#","kept_path":"/M/Film.mp4""#).staysPending(isAddress: true, online: false))
        // One from a web address says so too, and that its address can't be reached.
        func fetched(_ more: String) throws -> TorrentStatus {
            let text = #"{"id":"a","state":"fetching","bytes":4,"size":10,"bytes_per_second":0,"progress":0.45"# + more + "}"
            return try decoder.decode(FetchStatus.self, from: Data(text.utf8)).asKeep
        }
        XCTAssertTrue(
            try fetched(#","keeping":false,"keep_error":"The disk is full.","keep_waits":true"#)
                .staysPending(isAddress: true, online: true))
        XCTAssertEqual(
            try fetched(#","keeping":true,"unreached":true"#).keepLine,
            "Downloading: 45% here. It can't be reached just now, and carries on by itself once it can.")
        XCTAssertTrue(try fetched(#","keeping":true,"unreached":true"#).isKeeping)
    }

    private let show = MediaItem(
        id: "tt0000001", type: "series", name: "Made-up Show", poster: nil, posterShape: "poster", year: "2023",
        rating: nil, genres: [])

    private func item(_ id: String, _ name: String) -> MediaItem {
        MediaItem(
            id: id, type: "movie", name: name, poster: nil, posterShape: "poster", year: nil, rating: nil, genres: [])
    }

    private func episode(_ number: Int, file: Int? = nil, hash: String = "ab", of series: MediaItem? = nil)
        -> PendingKeeps.Keep
    {
        PendingKeeps.Keep(
            infoHash: hash, trackers: [], fileIndex: file, of: series ?? show,
            part: MediaDetails.Video(
                id: "tt0000001:1:\(number)", title: "Part \(number)", season: 1, episode: number, released: nil))
    }

    private func coming(_ progress: Double = 0.4) -> TorrentStatus {
        TorrentStatus(state: "downloading", peers: 1, bytesPerSecond: 1, progress: progress, keeping: true)
    }

    private func kept(_ path: String) -> TorrentStatus {
        TorrentStatus(state: "complete", peers: 0, bytesPerSecond: 0, progress: 1, keptPath: path)
    }

    // MARK: what a page shows

    func testAPageShowsItsOwnEpisodesDownloadAndNoOthers() {
        let (one, two) = (episode(1, file: 1), episode(2, file: 2))
        func shown(_ way: PendingKeeps.Keep, _ status: TorrentStatus?) -> KeepTurns.Shown {
            KeepTurns.shown(way, listed: [one], waiting: [], statuses: status.map { [one.slot: $0] } ?? [:])
        }
        // Episode 1 has been downloaded: its own page says so, and episode 2's offers Download.
        XCTAssertTrue(shown(one, kept("/Scratch/a.mkv")).isKept)
        XCTAssertEqual(shown(two, kept("/Scratch/a.mkv")), .free)
        // On its way: Stop Downloading on its own page alone, before the engine has answered too.
        XCTAssertEqual(shown(one, coming()), .coming(one, coming()))
        XCTAssertEqual(shown(one, nil), .coming(one, nil))
        XCTAssertEqual(shown(two, coming()), .free)
        XCTAssertNil(shown(two, coming()).line)
        // One that couldn't be can be asked for again.
        let failed = TorrentStatus(state: "failed", peers: 0, bytesPerSecond: 0, progress: 0, keepError: "No room.")
        XCTAssertFalse(shown(one, failed).isKept)
        XCTAssertFalse(shown(one, failed).isComing)
        XCTAssertEqual(shown(one, failed).line, "Couldn't download it: No room.")
    }

    func testAnotherWayOfOneStillArrivingIsntBegunBesideIt() {
        let (one, other, next) = (episode(1), episode(1, hash: "cd"), episode(2, hash: "cd"))
        func arriving(_ way: PendingKeeps.Keep, _ status: TorrentStatus?, waiting: [PendingKeeps.Keep] = [])
            -> PendingKeeps.Keep?
        {
            KeepTurns.arriving(
                beside: way, listed: [one], waiting: waiting, statuses: status.map { [one.slot: $0] } ?? [:])
        }
        XCTAssertEqual(arriving(other, coming()), one)
        XCTAssertEqual(arriving(other, nil), one)  // not heard from yet
        XCTAssertEqual(
            KeepTurns.stillArriving(one),
            "Made-up Show S01E01 is still downloading: stop that first to download it another way.")
        // Its own way, another episode, and one that has ended either way: nothing's in the way.
        XCTAssertNil(arriving(one, coming()))
        XCTAssertNil(arriving(next, coming()))
        XCTAssertNil(arriving(other, kept("/Scratch/a.mkv")))
        // One that waits its turn counts too.
        XCTAssertEqual(arriving(episode(2), nil, waiting: [next]), next)
        // Two films; and a video that says no film (18+, a web page's) is never held back.
        let (film, again) = (item("tt1", "Film"), item("tt2", "Film"))
        func way(_ hash: String, _ of: MediaItem?) -> PendingKeeps.Keep {
            PendingKeeps.Keep(infoHash: hash, trackers: [], apart: of == nil, of: of ?? film)
        }
        func beside(_ way: PendingKeeps.Keep, _ listed: PendingKeeps.Keep) -> PendingKeeps.Keep? {
            KeepTurns.arriving(beside: way, listed: [listed], waiting: [], statuses: [:])
        }
        XCTAssertEqual(beside(way("b", film), way("a", film)), way("a", film))
        XCTAssertNil(beside(way("b", again), way("a", film)))
        XCTAssertNil(beside(way("b", nil), way("a", nil)))
        XCTAssertEqual(beside(way("b", item("tt1", "F1lm")), way("a", film)), way("a", film))  // another page's name for it
    }

    func testAWayThatFailedIsLetGoOfAsAnotherBegins() {
        let (one, other) = (episode(1), episode(1, hash: "cd"))
        let failed = TorrentStatus(state: "failed", peers: 0, bytesPerSecond: 0, progress: 0, keepError: "No room.")
        func letGo(_ way: PendingKeeps.Keep, _ status: TorrentStatus?) -> [PendingKeeps.Keep] {
            KeepTurns.letGo(for: way, listed: [one], statuses: status.map { [one.slot: $0] } ?? [:])
        }
        XCTAssertEqual(letGo(other, failed), [one])
        // Not itself, another episode's, one still coming or downloaded, or another file of its torrent.
        XCTAssertEqual(letGo(one, failed), [])
        XCTAssertEqual(letGo(episode(2, hash: "cd"), failed), [])
        XCTAssertEqual(letGo(other, coming()), [])
        XCTAssertEqual(letGo(other, kept("/Scratch/a.mkv")), [])
        XCTAssertEqual(
            KeepTurns.letGo(for: episode(1, file: 2), listed: [episode(1, file: 1)], statuses: [episode(1, file: 1).slot: failed]),
            [])
    }

    func testOneWaitingItsTurnSaysSo() {
        let (one, two) = (episode(1, file: 1), episode(2, file: 2))
        let shown = KeepTurns.shown(two, listed: [one], waiting: [two], statuses: [one.slot: coming()])
        XCTAssertEqual(shown, .waiting(two))
        XCTAssertTrue(shown.isComing)
        XCTAssertEqual(shown.line, "Waiting for another episode, which comes in the same torrent")
        let film = PendingKeeps.Keep(infoHash: "ab", trackers: [], of: item("tt0000002", "Film"))
        XCTAssertEqual(film.waitingLine, "Waiting for another film, which comes in the same torrent")
    }

    func testTheSameFilmOfTheSameTorrent() {
        // Two plugins list one torrent, and only one says which file it is.
        XCTAssertTrue(episode(1).isSame(as: episode(1, file: 4)))
        XCTAssertFalse(episode(1, file: 3).isSame(as: episode(1, file: 4)))
        XCTAssertFalse(episode(1).isSame(as: episode(2)))
        XCTAssertFalse(episode(1).isSame(as: episode(1, hash: "cd")))
        // By the title's id, whatever name its page had it under; else by its name.
        let renamed = MediaItem(
            id: "tt0000001", type: "series", name: "Made-up Show (US)", poster: nil, posterShape: "poster",
            year: nil, rating: nil, genres: [])
        XCTAssertTrue(episode(1).isSame(as: episode(1, of: renamed)))
        let films = ["tt0000002", "tt0000003"].map {
            PendingKeeps.Keep(infoHash: "ab", trackers: [], of: item($0, "Two of a Name"))
        }
        XCTAssertFalse(films[0].isSame(as: films[1]))
        let older = PendingKeeps.Keep(infoHash: "ab", trackers: [], title: "two of a name")
        XCTAssertTrue(films[0].isSame(as: older))
        // A web address is one download, whoever asks, and goes by what it did.
        let web = PendingKeeps.Keep(infoHash: "", trackers: [], title: "A", url: "https://films.invalid/a.mp4")
        XCTAssertTrue(
            web.isSame(as: PendingKeeps.Keep(infoHash: "", trackers: [], title: "B", url: "https://films.invalid/a.mp4")))
        XCTAssertEqual(web.slot, web.id)
    }

    // MARK: which waits

    func testASecondEpisodeOfATorrentUnderWayWaits() {
        let (one, two) = (episode(1, file: 1), episode(2, file: 2))
        func turn(_ keep: PendingKeeps.Keep, underWay: Bool = false, waiting: [PendingKeeps.Keep] = [], before: Bool = false)
            -> KeepTurns.Turn
        {
            KeepTurns.turn(of: keep, underWay: underWay, waiting: waiting, askedBefore: before)
        }
        XCTAssertEqual(turn(two), .now)
        XCTAssertEqual(turn(two, underWay: true, before: true), .waits)
        XCTAssertEqual(turn(two, waiting: [one], before: true), .waits)
        // One that's all here, and only couldn't be put in its folder, is before the rest.
        XCTAssertEqual(
            KeepTurns.turn(of: two, underWay: false, waiting: [one], askedBefore: true, allHere: true), .now)
        XCTAssertEqual(turn(two, waiting: [episode(1, hash: "cd")]), .now)
        // The one before it has ended: the engine may still have it, so the torrent is left first.
        XCTAssertEqual(turn(two, before: true), .onceLeft)
        let web = PendingKeeps.Keep(infoHash: "", trackers: [], title: "A", url: "https://films.invalid/a.mp4")
        XCTAssertEqual(turn(web, underWay: true, waiting: [one], before: true), .now)
    }

    func testOneFromTheFinderForAdultsStaysWaitingInAChildsProfile() {
        var queue = SeasonQueue()
        let apart = PendingKeeps.Keep(infoHash: "ab", trackers: [], title: "Film", apart: true)
        queue.add(apart)
        queue.add(episode(2, file: 2))
        XCTAssertEqual(queue.next(of: "ab", child: true)?.episode, 2)
        XCTAssertNil(queue.next(of: "ab", child: true))
        XCTAssertEqual(queue.next(of: "ab"), apart)
    }

    // MARK: what Downloads lists

    func testEachEpisodeHasItsOwnRowAsOneFollowsAnother() {
        let (one, two) = (episode(1, file: 1), episode(2, file: 2))
        var rows = KeepTurns.listing(one, in: [])
        rows = KeepTurns.listing(two, in: rows)
        XCTAssertEqual(rows.map(\.name), ["Made-up Show S01E01", "Made-up Show S01E02"])
        XCTAssertEqual(Set(rows.map(\.slot)).count, 2)
        // Asked for again: in its own place, once.
        XCTAssertEqual(KeepTurns.listing(episode(1), in: rows).map(\.episode), [1, 2])
    }

    // MARK: a file that has gone

    func testADownloadWhoseFileHasGoneIsForgottenButNotOneOnADiskAway() {
        let statuses = [
            "here": kept("/Scratch/Movies/a.mkv"), "gone": kept("/Scratch/Movies/b.mkv"),
            "away": kept("/Volumes/Away/Movies/c.mkv"), "coming": coming(),
        ]
        XCTAssertEqual(KeepTurns.gone(statuses) { $0 == "/Scratch/Movies/a.mkv" }, ["gone"])
        XCTAssertEqual(
            KeepTurns.gone(statuses) { ["/Scratch/Movies/a.mkv", "/Volumes/Away"].contains($0) }, ["away", "gone"])
    }

    // MARK: several files to the Trash

    func testOneThatWontGoToTheTrashIsSaidAndTheRestGo() {
        let busy = KeptTrash.Stayed(path: "/Scratch/Show S01E02.mkv", why: "It's being converted just now.")
        XCTAssertNil(KeptTrash.said([], of: 3))
        XCTAssertEqual(KeptTrash.said([busy], of: 1), "It's being converted just now.")
        XCTAssertEqual(
            KeptTrash.said([busy], of: 3),
            "2 of the 3 files went to the Trash. This one stayed:\n“Show S01E02.mkv”: It's being converted just now.")
        XCTAssertTrue(
            KeptTrash.said(Array(repeating: busy, count: 7), of: 7)?.hasSuffix("And 2 more.") ?? false)
        XCTAssertTrue(
            KeptTrash.said([busy, busy], of: 2)?.hasPrefix("None of the 2 files went to the Trash.") ?? false)
        // Move To, of a film and its copy (2026-12-28).
        XCTAssertTrue(
            KeptTrash.said([busy], of: 2, went: "to Series")?.hasPrefix("1 of the 2 files went to Series. This one stayed:")
                ?? false)
    }
}
