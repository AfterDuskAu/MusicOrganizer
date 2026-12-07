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
            return "Until Premium is signed in below, new songs still come at 128 kbps."
        }
        return "New songs come at 256 kbps AAC where the music service has it, and at 128 "
            + "where it doesn't. Songs you already have stay as they are until you swap them."
    }

    /// The sign-in's state, for the Accounts row and Settings → Downloads.
    public static func state(_ signIn: AccountStatus.MusicService?) -> String {
        guard let signIn else { return "" }
        guard signIn.signedIn, let browser = signIn.browserName else { return "Not signed in" }
        return signIn.premium == true ? "Premium, from \(browser)" : "Signed in, from \(browser)"
    }

    /// When Premium was last found, with `day` saying a date as the app does.
    public static func checked(
        _ signIn: AccountStatus.MusicService?, day: (Date) -> String
    ) -> String? {
        guard signIn?.signedIn == true, let when = engineDate(signIn?.checkedAt) else { return nil }
        return "Premium found \(day(when))"
    }

    /// What the swap will do, said before it starts.
    public static func swapWords(_ summary: PlanAnswer.Summary) -> String {
        let songs = summary.operations
        var words = [
            "\(count(songs, "song")) will be downloaded again at 256 kbps, each put in its song's "
                + "place with its name, cover, lyrics, hearts, plays and playlists."
        ]
        if let own = summary.toCheck, own > 0 {
            words.append(
                "\(own == songs ? "All" : "\(own)") of them \(own == 1 ? "is a file" : "are files") "
                    + "of your own: one of real high quality (lossless, or an MP3 above 256 kbps "
                    + "whose sound goes past 20 kHz, not a converter site's copy) is kept as it is, with "
                    + "nothing downloaded.")
        }
        words.append(
            "A song is replaced only when the new download is the same recording by its sound. "
                + "Your old files are kept in the library's _Replaced folder"
                + (summary.diskMb.map { $0 >= 1000 ? ", about \(gb($0)) GB," : "" } ?? "")
                + " and the swap can be undone.")
        if let days = summary.days, days > 0 {
            words.append(
                "At your daily limit that's about \(count(days, "day")). The queue carries on by "
                    + "itself, and this page says how far it's got.")
        }
        let left = [
            summary.already.flatMap { $0 > 0 ? "\($0) at 256 kbps already" : nil },
            summary.unconfirmed.flatMap { $0 > 0 ? "\($0) whose match you haven't confirmed" : nil },
            summary.noTrack.flatMap { $0 > 0 ? "\($0) with no track on the music service" : nil },
        ].compactMap { $0 }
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
        return waiting > 0
            ? "Swapping: \(of) done\(stayed). The queue carries on by itself."
            : "The last swap is over: \(of) done\(stayed)."
    }

    /// Nothing to swap: why.
    public static func nothingToSwap(_ summary: PlanAnswer.Summary) -> String {
        if let already = summary.already, already > 0,
            (summary.unconfirmed ?? 0) + (summary.noTrack ?? 0) == 0
        {
            return "Every song is at 256 kbps already."
        }
        let left = [
            summary.already.flatMap { $0 > 0 ? "\($0) at 256 kbps already" : nil },
            summary.unconfirmed.flatMap { $0 > 0 ? "\($0) whose match you haven't confirmed" : nil },
            summary.noTrack.flatMap { $0 > 0 ? "\($0) with no track on the music service" : nil },
        ].compactMap { $0 }
        return left.isEmpty
            ? "There are no songs to swap." : "There are no songs to swap: \(list(left))."
    }

    private static func count(_ n: Int, _ thing: String) -> String {
        "\(n.formatted()) \(thing)\(n == 1 ? "" : "s")"
    }

    private static func gb(_ mb: Int) -> String {
        (Double(mb) / 1000).formatted(.number.precision(.fractionLength(0...1)))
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

    public init(batchId: String?, total: Int, states: [String: Int]) {
        self.batchId = batchId
        self.total = total
        self.states = states
    }

    public func count(_ state: String) -> Int { states[state] ?? 0 }
}
