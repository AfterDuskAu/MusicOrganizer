import Foundation

/// Films and episodes being downloaded that come in one torrent (2026-12-24, found by a review).
/// The engine keeps one film of a torrent at a time, and a download was known by its torrent alone:
/// with one episode of a season's torrent downloaded, every other episode's page said it was that
/// one and couldn't be downloaded; with one on its way, Stop Downloading on another's page stopped
/// it; and Downloads named the first episode while the later ones came. So each download is known
/// by its film or episode too (`Keep.slot`, `Keep.isSame`), and what the app does with them is
/// reckoned here, without an engine.
public enum KeepTurns {
    /// What a way to play on a film's or an episode's page says of its own download.
    public enum Shown: Equatable, Sendable {
        /// It isn't being downloaded: Download.
        case free
        /// It's on its way (not heard from yet: no status): Stop Downloading.
        case coming(PendingKeeps.Keep, TorrentStatus?)
        /// It waits for another film of the same torrent: Stop Downloading.
        case waiting(PendingKeeps.Keep)
        /// It has been downloaded, or couldn't be: which, and why, is in the status.
        case ended(PendingKeeps.Keep, TorrentStatus)

        public var isComing: Bool {
            switch self {
            case .coming, .waiting: true
            case .free, .ended: false
            }
        }

        /// Downloaded, and its file is here. (One that couldn't be may be asked for again.)
        public var isKept: Bool {
            if case .ended(_, let status) = self { return status.keepError == nil }
            return false
        }

        /// What's said of it under the way to play.
        public var line: String? {
            switch self {
            case .free: nil
            case .coming(_, let status): status?.keepLine
            case .waiting(let keep): keep.waitingLine
            case .ended(_, let status): status.keepLine
            }
        }
    }

    /// Which download a way to play's page shows: `listed` are the downloads under way and ended,
    /// each with its status by its slot, and `waiting` those waiting their turn.
    public static func shown(
        _ way: PendingKeeps.Keep, listed: [PendingKeeps.Keep], waiting: [PendingKeeps.Keep],
        statuses: [String: TorrentStatus]
    ) -> Shown {
        // One that waits its turn again after it ended is waiting now.
        if let one = waiting.first(where: { $0.isSame(as: way) }) { return .waiting(one) }
        guard let one = listed.first(where: { $0.isSame(as: way) }) else { return .free }
        guard let status = statuses[one.slot] else { return .coming(one, nil) }
        return status.isKeeping ? .coming(one, status) : .ended(one, status)
    }

    /// Another way to play the same film or episode that's on its way, or waiting its turn
    /// (2026-12-27: Download on a second way fetched both, and the second was put beside the first as
    /// "… (2)"). One that's downloaded already is asked about by its file, not here.
    public static func arriving(
        beside way: PendingKeeps.Keep, listed: [PendingKeeps.Keep], waiting: [PendingKeeps.Keep],
        statuses: [String: TorrentStatus]
    ) -> PendingKeeps.Keep? {
        listed.first { $0.isAnotherWay(than: way) && statuses[$0.slot]?.isKeeping ?? true }
            ?? waiting.first { $0.isAnotherWay(than: way) }
    }

    /// The other ways of it that couldn't be downloaded, let go of as this one begins: one of them asked
    /// for again (its Try Again, or by itself once the internet is back) would come beside it. Never one
    /// of its own torrent, which the engine knows by its id alone.
    public static func letGo(
        for way: PendingKeeps.Keep, listed: [PendingKeeps.Keep], statuses: [String: TorrentStatus]
    ) -> [PendingKeeps.Keep] {
        listed.filter { $0.isAnotherWay(than: way) && $0.id != way.id && statuses[$0.slot]?.keepError != nil }
    }

    /// Said of it when Download is clicked on another way: the tablets' words.
    public static func stillArriving(_ keep: PendingKeeps.Keep) -> String {
        let quality = keep.wayQuality.map { " in \($0)" } ?? ""
        return "\(keep.name) is still downloading\(quality): stop that first to download it another way."
    }

    /// When a download asked for is fetched.
    public enum Turn: Equatable, Sendable {
        case now
        /// At once too, but its torrent is left first: the engine may still have it from the film
        /// before, and would give that one's file back for this one.
        case onceLeft
        /// After another film of the same torrent (`SeasonQueue`).
        case waits
    }

    /// `underWay`: another film of its torrent is being downloaded. `waiting`: what waits already.
    /// `askedBefore`: its torrent has been downloaded from since the engine started. `allHere`: it's
    /// all here, and only couldn't be put in its folder (2026-12-29: its Try Again sent it behind the
    /// season's others, and what had arrived of it went with the first of those).
    public static func turn(
        of keep: PendingKeeps.Keep, underWay: Bool, waiting: [PendingKeeps.Keep], askedBefore: Bool,
        allHere: Bool = false
    ) -> Turn {
        guard !keep.isAddress, !allHere else { return .now }
        if underWay || waiting.contains(where: { $0.infoHash == keep.infoHash && !$0.isSame(as: keep) }) {
            return .waits
        }
        return askedBefore ? .onceLeft : .now
    }

    /// Downloads' list once this one has begun: in its own old place if it's asked for again, else
    /// at the end. The others stay as they ended, each till it's taken off.
    public static func listing(_ keep: PendingKeeps.Keep, in rows: [PendingKeeps.Keep]) -> [PendingKeeps.Keep] {
        guard let at = rows.firstIndex(where: { $0.isSame(as: keep) }) else { return rows + [keep] }
        var rows = rows
        rows[at] = keep
        return rows
    }

    /// The downloads (by slot) whose file isn't where it was put any more: moved to the Trash, or
    /// elsewhere. Never one on a disk that isn't connected just now.
    public static func gone(
        _ statuses: [String: TorrentStatus],
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [String] {
        statuses.compactMap { slot, status in
            guard let path = status.keptPath, !exists(path),
                !KeptShelf.onDiskAway(URL(fileURLWithPath: path), exists: exists)
            else { return nil }
            return slot
        }
        .sorted()
    }
}

extension PendingKeeps.Keep {
    /// What tells this download from every other: a web address's by what it goes by (`id`), a
    /// torrent's by its film as well, since a torrent may hold many.
    public var slot: String {
        isAddress ? id : "\(infoHash.lowercased())#\(fileIndex.map(String.init) ?? "")#\(name)"
    }

    /// Whether the two are one download: the same address, or the same film or episode of the same
    /// torrent. Two plugins may list one torrent, only one of them saying which of its files it is.
    public func isSame(as other: PendingKeeps.Keep) -> Bool {
        guard id == other.id else { return false }
        if isAddress { return true }
        if let fileIndex, let theirs = other.fileIndex, fileIndex != theirs { return false }
        if let film, let theirs = other.film {
            guard film.id == theirs.id, season == other.season, episode == other.episode else { return false }
            return episode != nil || show == nil || title == other.title
        }
        return name.compare(other.name, options: .caseInsensitive) == .orderedSame
    }

    /// Whether the two are the same film or episode, by different ways to play. A film is known by its id:
    /// two pages may name it differently ("Se7en", "Seven"), but a part of one goes by its own title.
    func isAnotherWay(than other: PendingKeeps.Keep) -> Bool {
        guard let film, let theirs = other.film, film.id == theirs.id, !isSame(as: other) else { return false }
        guard season == other.season, episode == other.episode else { return false }
        return episode != nil || title == other.title || (title == film.name && other.title == theirs.name)
    }

    /// What's said of it while it waits its turn.
    public var waitingLine: String {
        "Waiting for another \(show == nil ? "film" : "episode"), which comes in the same torrent"
    }
}
