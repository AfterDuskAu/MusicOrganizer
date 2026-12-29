import Foundation

/// The videos a web page plays, as Bear Media's browser window finds them (the owner,
/// 2026-10-18: "if the link hits this error. It offers a open in browser option, and then
/// if you click yes, it pulls the info needed once it opens", and "even if the player is
/// hiding the stream, it searches as many places as possible for it").
///
/// The window is a real browser (Apple's WebKit), opened by the owner's click; the page is
/// looked at as any browser looks at it, and a video it plays is fetched by that browser
/// in its own requests. Nothing pretends to be a browser, and nothing it fetches is handed
/// to another program to fetch again. A video protected against copying (DRM, or a stream
/// whose parts are locked with a key) is never saved.
public enum MediaKind: String, Sendable, Codable {
    /// A whole video file (MP4, WebM, MOV…).
    case file
    /// A playlist of parts (HLS, `.m3u8`).
    case hls
    /// A DASH manifest (`.mpd`).
    case dash
}

/// One place a video was found on a page.
public struct FoundMedia: Identifiable, Hashable, Sendable {
    public let url: URL
    public let kind: MediaKind
    /// Where it was found: "the player", "the page's requests", "the page's code", "the
    /// page's details", "a link".
    public var found: Set<String>
    /// The address of the frame it was found in: what it's fetched from, so it's asked
    /// for as the page's own player asks for it.
    public var frame: String?
    public var contentType: String?

    public init(
        url: URL, kind: MediaKind, found: Set<String> = [], frame: String? = nil,
        contentType: String? = nil
    ) {
        self.url = url
        self.kind = kind
        self.found = found
        self.frame = frame
        self.contentType = contentType
    }

    public var id: String { url.absoluteString }

    /// What it is, in words: "Stream (HLS)", "Stream (DASH)", "MP4 file".
    public var kindName: String {
        switch kind {
        case .hls: "Stream (HLS)"
        case .dash: "Stream (DASH)"
        case .file:
            url.pathExtension.isEmpty ? "Video file" : "\(url.pathExtension.uppercased()) file"
        }
    }
}

/// Why the browser window couldn't open a page, in words (2026-12-24: it said nothing, and stayed
/// blank or on the page before).
public enum PageTrouble {
    /// Nil when nothing went wrong: it was stopped, another page was asked for, or it was turned
    /// down by the window itself (`notAPage` says that one).
    public static func said(_ error: Error, address: String?) -> String? {
        let error = error as NSError
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return nil }
        if error.domain == "WebKitErrorDomain", error.code == 102 { return nil }
        let address = (error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String) ?? address
        let site = address.flatMap { URL(string: $0)?.host() }
        return "\(site.map { "“\($0)”" } ?? "That page") couldn't be opened: \(error.localizedDescription)"
    }

    /// An address that's a file and not a page.
    public static let notAPage = "That address is a file, not a page, so it isn't opened here. "
        + "A video is saved from this list, once its page plays it."

    /// A page's own Download link or button (2026-12-28: clicked, nothing happened and nothing was said).
    public static let notItsDownload = "The page's own downloads aren't made here. Play the video on the page, "
        + "then choose it in this list and click Download."

    /// WebKit let go of the page (it ran out of memory, say): the window was left white and said nothing.
    public static let stopped = "The page stopped by itself. Load it again with the arrow at the top of the window."

    /// What Search Again says once it has looked: how many more it found.
    public static func searched(more: Int) -> String {
        switch more {
        case ..<1: "Nothing more was found. Start the video on the page, then search again while it plays."
        case 1: "1 more was found."
        default: "\(more) more were found."
        }
    }
}

public enum MediaLinks {
    /// The endings of whole video files.
    public static let fileEndings: Set<String> = ["mp4", "m4v", "mov", "webm", "mkv", "flv", "ogv"]

    /// What an address is, by its ending or the kind its answer said it was; nil for
    /// anything that isn't a video, a playlist of one, or a manifest.
    public static func kind(of url: URL, contentType: String? = nil) -> MediaKind? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        let type = (contentType ?? "").lowercased()
        let ending = url.pathExtension.lowercased()
        if ending == "m3u8" || type.contains("mpegurl") { return .hls }
        if ending == "mpd" || type.contains("dash+xml") { return .dash }
        if fileEndings.contains(ending) || type.hasPrefix("video/") { return .file }
        return nil
    }

    /// Whether an address looks like one part of a stream (a segment), not a whole video:
    /// players fetch hundreds of them, and none is worth listing.
    public static func isPart(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        let ending = url.pathExtension.lowercased()
        if ["ts", "m4s", "aac", "m4a", "vtt", "webvtt", "cmfv", "cmfa", "mp3"].contains(ending) {
            return true
        }
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        let partNames = ["seg", "segment", "chunk", "frag", "fragment", "part", "init"]
        if partNames.contains(where: { name.hasPrefix($0) || name.contains("-\($0)") || name.contains("_\($0)") }),
            name.rangeOfCharacter(from: .decimalDigits) != nil || name.hasPrefix("init")
        {
            return true
        }
        // A byte range asked for in the address itself: a piece of a file.
        let query = (url.query ?? "").lowercased()
        if query.contains("range=") || query.contains("bytes=") || path.contains("/range/") { return true }
        return false
    }

    /// Many addresses that differ only in their numbers, in one folder, are a stream's
    /// parts however they're named: they're left out once there are more than `most`.
    public static func withoutRunsOfParts(_ urls: [URL], most: Int = 6) -> [URL] {
        func shape(_ url: URL) -> String {
            let folder = url.deletingLastPathComponent().absoluteString
            let name = url.lastPathComponent.replacingOccurrences(
                of: #"\d+"#, with: "#", options: .regularExpression)
            return folder + name
        }
        var counts: [String: Int] = [:]
        for url in urls { counts[shape(url), default: 0] += 1 }
        return urls.filter { counts[shape($0), default: 0] <= most }
    }
}

/// What's found on a page, put together: one entry an address, with every place it was
/// found, the parts of streams left out, playlists and manifests first.
public struct PageFindings: Sendable {
    public private(set) var media: [FoundMedia] = []
    /// The page asked for protected (DRM) playback: what it plays can't be saved.
    public private(set) var protected = false
    /// The page plays a stream it builds itself (MediaSource): its parts may come from a
    /// playlist the page fetched, which is looked for among the rest.
    public private(set) var streamCodecs: Set<String> = []
    private var parts: [URL] = []
    /// What a stream read already covers: never listed again, however often it's found.
    private var covered: Set<String> = []

    public init() {}

    /// What one frame said it found: `(address, where, kind of answer)`.
    public mutating func add(_ found: [(url: String, how: String, type: String?)], frame: String?) {
        let base = frame.flatMap(URL.init(string:))
        for one in found {
            guard let url = URL(string: one.url, relativeTo: base)?.absoluteURL else { continue }
            guard let kind = MediaLinks.kind(of: url, contentType: one.type),
                !covered.contains(url.absoluteString)
            else { continue }
            if kind == .file && MediaLinks.isPart(url) { continue }
            if let at = media.firstIndex(where: { $0.url == url }) {
                media[at].found.insert(one.how)
                if media[at].contentType == nil { media[at].contentType = one.type }
                continue
            }
            if kind == .file { parts.append(url) }
            media.append(FoundMedia(url: url, kind: kind, found: [one.how], frame: frame, contentType: one.type))
        }
        // Files that turn out to be a run of numbered pieces are a stream's parts.
        let kept = Set(MediaLinks.withoutRunsOfParts(parts).map(\.absoluteString))
        media.removeAll { $0.kind == .file && !kept.contains($0.url.absoluteString) }
        // Streams first; otherwise in the order they were found.
        media = media.enumerated().sorted {
            (Self.order($0.element), $0.offset) < (Self.order($1.element), $1.offset)
        }.map(\.element)
    }

    public mutating func note(protected: Bool = false, codec: String? = nil) {
        if protected { self.protected = true }
        if let codec { streamCodecs.insert(codec) }
    }

    /// Leave out the addresses that belong to a stream read since: its parts (which can
    /// look like whole files), and each size's own list (the same video as its stream).
    public mutating func leaveOut(_ urls: Set<String>) {
        covered.formUnion(urls)
        media.removeAll { covered.contains($0.url.absoluteString) }
    }

    private static func order(_ media: FoundMedia) -> Int {
        switch media.kind {
        case .hls: 0
        case .dash: 1
        case .file: 2
        }
    }
}

/// How good a found video is, as far as can be told (the owner, 2026-10-18: "Is there any
/// way to diferentiate which of the download links has the highest quality? And if so,
/// sort by highest quality first. Showing how big the file is"): its picture's height, how
/// big it is, and how long. A file's are read by the browser window as a browser reads a
/// video's details before playing it, else its height is taken from its name; a stream's
/// come from its list of sizes, its size reckoned from its bit rate and length.
public struct MediaQuality: Equatable, Sendable {
    public var height: Int?
    public var bytes: Int?
    public var seconds: Double?
    /// `bytes` is reckoned (a stream's bit rate times its length), not said.
    public var estimated: Bool

    public init(height: Int? = nil, bytes: Int? = nil, seconds: Double? = nil, estimated: Bool = false) {
        self.height = height
        self.bytes = bytes
        self.seconds = seconds
        self.estimated = estimated
    }

    /// A stream's, from the size of it that's chosen (or its best).
    public init(_ choice: StreamChoice) {
        var bytes: Int?
        if let bandwidth = choice.bandwidth, let seconds = choice.seconds, seconds > 0 {
            bytes = Int(bounded: Double(bandwidth) / 8 * seconds)
        }
        self.init(height: choice.height, bytes: bytes, seconds: choice.seconds, estimated: true)
    }

    /// "1080p · 1.2 GB · 42:10"; "about 1.2 GB" when it's reckoned; "size not known" when
    /// nothing says.
    public var label: String {
        var parts: [String] = []
        if let height { parts.append("\(height)p") }
        if let bytes, bytes > 0 {
            let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            parts.append(estimated ? "about \(size)" : size)
        } else {
            parts.append("size not known")
        }
        if let seconds, seconds >= 1 { parts.append(Self.clock(seconds)) }
        return parts.joined(separator: " · ")
    }

    /// "4:05", "1:02:03".
    public static func clock(_ seconds: Double) -> String {
        let whole = Int(bounded: seconds.rounded())
        let (hours, minutes, rest) = (whole / 3600, whole / 60 % 60, whole % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}

extension MediaLinks {
    /// A picture's height written in a video's address: "_1080p", "720P", "/1080/",
    /// "1920x1080", "hd1080". Nil when it says none.
    public static func heightNamed(_ url: URL) -> Int? {
        let text = (url.path + "?" + (url.query ?? "")).lowercased()
        let heights = "(4320|2160|1440|1080|720|576|540|480|432|360|288|240|180|144)"
        let patterns = [
            "\\d{3,4}x\(heights)(?![0-9])",
            "(?<![0-9])\(heights)p(?![a-z0-9])",
            "(?:hd|sd|fhd|uhd|q|h|res|quality)[_=-]?\(heights)(?![0-9])",
            "[/_.=-]\(heights)(?=[/_.&-]|$)",
        ]
        for pattern in patterns {
            guard let found = try? NSRegularExpression(pattern: pattern),
                let match = found.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                let range = Range(match.range(at: 1), in: text)
            else { continue }
            return Int(text[range])
        }
        return nil
    }

    /// Found videos, the best first: the sharpest picture, then the biggest, then the
    /// longest; those whose height isn't known after those whose is, and those that can't
    /// be saved (`last`) at the end. Otherwise in the order they were found.
    public static func ranked(
        _ media: [FoundMedia], by quality: [String: MediaQuality], last: Set<String> = []
    ) -> [FoundMedia] {
        func key(_ item: (offset: Int, element: FoundMedia)) -> (Int, Int, Int, Int, Int) {
            let known = quality[item.element.id]
            return (
                last.contains(item.element.id) ? 1 : 0,
                -(known?.height ?? -1),
                -(known?.bytes ?? -1),
                -Int(bounded: known?.seconds ?? -1),
                item.offset
            )
        }
        return media.enumerated().sorted { key($0) < key($1) }.map(\.element)
    }
}
