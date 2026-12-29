import Foundation

/// Songs at 256 kbps (the owner, 2026-12-07: "a 128,256 download preference and a Swap
/// 128 to 256 conversion in settings ... incase someone gets a youtube premium account
/// after downloading many 128 kbps songs"). What Settings → Downloads says; the engine
/// does the work (`settings.set`'s `song_quality`, `account.connect`, plan kind `swap`).
/// None of it says the service's name: the owner's rule.
public enum SongQuality {
    public static let standard = "128"
    public static let premium = "256"

    /// The choices, in order, with what each is called.
    public static let choices: [(value: String, name: String)] = [
        (standard, "128 kbps"), (premium, "256 kbps, with Premium"),
    ]

    /// What the engine's choice is, or the standard while it hasn't said.
    public static func chosen(_ settings: EngineSettings?) -> String {
        guard let quality = settings?.songQuality, choices.contains(where: { $0.value == quality })
        else { return standard }
        return quality
    }

    /// The line under the choice.
    public static func note(quality: String, signIn: AccountStatus.MusicService?) -> String {
        guard quality == premium else {
            return "New songs come at 128 kbps AAC, the music service's standard quality."
        }
        guard signIn?.signedIn == true else {
            return "Until an account with Premium is signed in above, new songs still come at 128 kbps."
        }
        if signIn?.works == false {
            return "Until the sign-in above works again, new songs come at 128 kbps."
        }
        if signIn?.premium == false {
            return "Premium wasn't found on the account signed in above, so new songs come at 128 "
                + "kbps. With one that has it, sign in there and check again."
        }
        return "New songs come at 256 kbps AAC where the music service has it, and at 128 "
            + "where it doesn't. Songs you already have stay as they are until you swap them."
    }

    /// What the swap will do, said before it starts.
    public static func swapWords(_ summary: PlanAnswer.Summary) -> String {
        let songs = summary.operations
        var words = [
            "\(count(songs, "song")) will be downloaded again at 256 kbps, each put in its song's "
                + "place with its name, cover, lyrics, hearts, plays and playlists."
        ]
        if let own = summary.toCheck, own > 0 {
            let which =
                songs == 1 ? "It is a file"
                : own == songs ? "All of them are files"
                : "\(own.formatted()) of them \(own == 1 ? "is a file" : "are files")"
            words.append(
                "\(which) of your own: one of real high quality (lossless, an MP3 above 256 kbps "
                    + "whose sound goes past 20 kHz, or a 256 kbps AAC file whose sound reaches 19 kHz, "
                    + "never a converter site's copy) is kept as it is, with nothing downloaded.")
        }
        words.append(
            "A song is replaced only when the new download is the same recording by its sound. "
                + "Your old files are kept in the library's _Replaced folder, and once the swap is over "
                + "Undo, here, puts them back."
                + (summary.diskMb.map { $0 >= 1000 ? " It needs about \(gb($0)) GB more on the disk." : "" } ?? ""))
        if let days = summary.days, days > 0 {
            words.append(
                "At your daily limit that's about \(count(days, "day")). The queue carries on by "
                    + "itself, and this page says how far it's got.")
        }
        let left = leftOut(summary)
        if !left.isEmpty { words.append("Left out: \(list(left)).") }
        return words.joined(separator: "\n\n")
    }

    /// How far the newest swap has got, or nil when there's been none.
    public static func progress(_ tally: QueueTally?) -> String? {
        guard let tally, tally.batchId != nil, tally.total > 0 else { return nil }
        let done = tally.count("done")
        let left = tally.count("needs_review") + tally.count("failed")
        let waiting = tally.count("queued") + tally.count("running")
        let stayed = left > 0 ? ", \(left.formatted()) left as \(left == 1 ? "it was" : "they were")" : ""
        let of = "\(done.formatted()) of \(count(tally.total, "song"))"
        if tally.undone { return "The last swap was undone." }
        guard waiting > 0 else {
            let which = switch tally.earlier {
            case nil: "The last swap"
            case "undone": "The last swap was undone. The one before it"
            default: "The last swap changed no songs. The one before it"
            }
            return "\(which) \(tally.count("cancelled") > 0 ? "was stopped" : "is over"): \(of) done\(stayed)."
        }
        if tally.isStopping { return "Stopping, once the song being swapped now is finished: \(of) done\(stayed)." }
        return tally.held == nil
            ? "Swapping: \(of) done\(stayed). The queue carries on by itself."
            : "Swapping: \(of) done\(stayed). The rest are waiting."
    }

    /// Nothing to swap: why.
    public static func nothingToSwap(_ summary: PlanAnswer.Summary) -> String {
        if let already = summary.already, already > 0,
            (summary.unconfirmed ?? 0) + (summary.noTrack ?? 0) + (summary.inQueue ?? 0) == 0
        {
            return "Every song is at 256 kbps already."
        }
        let left = leftOut(summary)
        return left.isEmpty
            ? "There are no songs to swap." : "There are no songs to swap: \(list(left))."
    }

    /// The songs a swap leaves out, and why.
    private static func leftOut(_ summary: PlanAnswer.Summary) -> [String] {
        [
            summary.already.flatMap { $0 > 0 ? "\($0.formatted()) at 256 kbps already" : nil },
            summary.inQueue.flatMap {
                $0 > 0 ? "\($0.formatted()) the swap still going will do" : nil
            },
            summary.unconfirmed.flatMap {
                $0 > 0 ? "\($0.formatted()) whose match you haven't confirmed" : nil
            },
            summary.noTrack.flatMap {
                $0 > 0 ? "\($0.formatted()) with no track on the music service" : nil
            },
        ].compactMap { $0 }
    }

    /// Whether a swap is still going: its songs waiting or one being swapped. Another
    /// can't be started meanwhile.
    public static func isSwapping(_ tally: QueueTally?) -> Bool {
        tally?.isUnderWay == true
    }

    /// The question before the last swap is undone.
    public static func undoWords(_ tally: QueueTally) -> String {
        "The songs it swapped (\(tally.count("done").formatted()) at most) go back to the files they had, at the "
            + "quality those have. The 256 kbps ones go to the library's _Replaced folder: nothing is deleted."
    }

    /// How the undoing of a swap went.
    public static func undone(_ end: UndoEnd) -> String {
        switch end {
        case .done: "The swap was undone: your songs are the files they were before it."
        case .butFor(let left):
            "The swap was undone, but for \(count(left, "song")) changed or deleted since, left as "
                + "\(left == 1 ? "it is" : "they are")."
        case .movedSince:
            "The swap can't be undone: some of its songs have been renamed or moved since. Nothing was changed."
        case .failed(let why): "The swap couldn't be undone: \(why)"
        }
    }

    private static func count(_ n: Int, _ thing: String) -> String {
        "\(n.formatted()) \(thing)\(n == 1 ? "" : "s")"
    }

    private static func gb(_ mb: Double) -> String {
        (mb / 1000).formatted(.number.precision(.fractionLength(0...1)))
    }

    private static func list(_ parts: [String]) -> String {
        guard parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + parts.last!
    }
}

/// `queue.tally`: how the newest batch of one kind of job stands, each state's count.
public struct QueueTally: Decodable, Equatable, Sendable {
    public let batchId: String?
    public let total: Int
    public let states: [String: Int]
    /// Why its songs are waiting, while they are: the swap's Premium sign-in couldn't be
    /// used, or songs in a row weren't offered at 256 kbps. A check that finds Premium
    /// lifts it.
    public let held: String?
    /// The last swap has been undone (2026-12-28), and no swap before it can be.
    public let undone: Bool
    /// Set when this is a swap before the last one, which can be undone still (2026-12-29: one stopped
    /// and started again is two, and only the second could be): the last was "undone", or swapped
    /// "nothing".
    public let earlier: String?

    private enum CodingKeys: String, CodingKey { case batchId, total, states, held, undone, earlier }

    public init(from decoder: Decoder) throws {
        let said = try decoder.container(keyedBy: CodingKeys.self)
        batchId = try said.decodeIfPresent(String.self, forKey: .batchId)
        total = try said.decode(Int.self, forKey: .total)
        states = try said.decode([String: Int].self, forKey: .states)
        held = try said.decodeIfPresent(String.self, forKey: .held)
        undone = try said.decodeIfPresent(Bool.self, forKey: .undone) ?? false
        earlier = try said.decodeIfPresent(String.self, forKey: .earlier)
    }

    public init(
        batchId: String?, total: Int, states: [String: Int], held: String? = nil, undone: Bool = false,
        earlier: String? = nil
    ) {
        self.undone = undone
        self.earlier = earlier
        self.batchId = batchId
        self.total = total
        self.states = states
        self.held = held
    }

    public func count(_ state: String) -> Int { states[state] ?? 0 }

    /// Whether some of its jobs are still to be done, and how many are over.
    public var isUnderWay: Bool { left > 0 }
    public var over: Int { max(0, total - left) }
    /// Stopped, with the song it had come to still being finished.
    public var isStopping: Bool { count("queued") == 0 && count("running") > 0 && count("cancelled") > 0 }
    /// Songs of it are waiting, so it can be stopped.
    public var canStop: Bool { count("queued") > 0 }
    /// It's over, and put something in its place, so it can be undone.
    public var canUndo: Bool { batchId != nil && !isUnderWay && !undone && count("done") > 0 }
    private var left: Int { count("queued") + count("running") }
}
