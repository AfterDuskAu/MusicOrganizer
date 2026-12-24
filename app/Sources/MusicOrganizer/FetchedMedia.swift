import AVFoundation
import MusicOrganizerKit
import UniformTypeIdentifiers

/// A song's sound (or a video's picture) from the service, fetched whole into memory and
/// handed to macOS's player as it arrives.
///
/// The service cuts a song into some fifty pieces inside its file, and macOS's player, given
/// the web address, asks for them one at a time, a request each, before it plays a note: 13 to
/// 30 seconds, for a file that arrives whole in about one (the owner, 2026-12-21: "songs... are
/// taking about ... 33 seconds to play after pressing play"). Read from memory the same songs
/// start in under a second. Nothing is written to the disk, and it goes when the song does.
/// What the player wants next is fetched first, so a jump, or a video taking over part way
/// through its song, waits for that part and not for everything before it.
final class FetchedMedia: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    /// More than this isn't kept in memory: the player reads its address itself, as before.
    static let most = 160_000_000
    /// How much is asked for at a time. The service refuses some addresses to anyone asking
    /// for the whole file at once, and gives the same ones in pieces (tried, 2026-12-22).
    private static let piece = 1_000_000
    /// A connection that says nothing for this long has broken off.
    private static let patience: TimeInterval = 15

    /// The player's own view of it: an asset at a made-up address, which only this answers.
    static func asset(_ url: URL, headers: [String: String], headersKey: String) -> AVURLAsset {
        guard let size = size(of: url) else {
            return AVURLAsset(url: url, options: [headersKey: headers])
        }
        let media = FetchedMedia(url, headers, size)
        let asset = AVURLAsset(url: URL(string: "bearmedia-fetched://\(UUID().uuidString)")!)
        asset.resourceLoader.setDelegate(media, queue: media.queue)
        // The asset keeps its delegate weakly: this is what keeps it, and what stops the
        // fetching when the player has let the song go.
        objc_setAssociatedObject(asset, &keeper, Keeper(media), .OBJC_ASSOCIATION_RETAIN)
        return asset
    }

    /// Keeps the assets a video is joined from for as long as it can be played: what they're
    /// joined into names them, and doesn't hold on to them.
    static func keep(_ assets: [AVURLAsset], with item: AVPlayerItem) {
        objc_setAssociatedObject(item, &keeper, assets, .OBJC_ASSOCIATION_RETAIN)
    }

    /// The service's own single files say what they are and how big in their address. A long
    /// video's playlist, and SoundCloud's sound, are left to the player.
    static func size(of url: URL) -> Int? {
        let said = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let kind = said.first { $0.name == "mime" }?.value ?? ""
        guard kind == "audio/mp4" || kind == "video/mp4",
            let size = Int(said.first { $0.name == "clen" }?.value ?? ""), size > 0, size <= most
        else { return nil }
        return size
    }

    private static nonisolated(unsafe) var keeper: UInt8 = 0

    private final class Keeper {
        let media: FetchedMedia
        init(_ media: FetchedMedia) { self.media = media }
        deinit { media.stop() }
    }

    private let queue = DispatchQueue(label: "org.musicorganizer.fetched")
    private let request: URLRequest
    private let type: String
    private let total: Int
    private var session: URLSession?
    // Everything below is only touched on `queue`.
    private var pieces: [Int: Data] = [:]  // what's here, by which million bytes it is
    private var asked = 0  // the piece on its way
    private var failures = 0  // in a row; how often it's taken up again is `FetchTries`
    private var problem: Error?
    private var waiting: [AVAssetResourceLoadingRequest] = []

    private init(_ url: URL, _ headers: [String: String], _ size: Int) {
        total = size
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.timeoutInterval = Self.patience
        self.request = request
        type = (url.absoluteString.contains("mime=audio") ? UTType.mpeg4Audio : .mpeg4Movie).identifier
        super.init()
        let own = OperationQueue()
        own.underlyingQueue = queue
        own.maxConcurrentOperationCount = 1
        session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: own)
        queue.async { self.fetch() }
    }

    private func stop() {
        queue.async {
            self.session?.invalidateAndCancel()
            self.session = nil
            self.waiting = []
        }
    }

    /// The next piece, from where it got to if it broke off.
    private func fetch() {
        guard let piece = next() else { return }
        asked = piece
        let from = piece * Self.piece + (pieces[piece]?.count ?? 0)
        var request = request
        request.setValue("bytes=\(from)-\(from + missing(piece) - 1)", forHTTPHeaderField: "Range")
        session?.dataTask(with: request).resume()
    }

    /// How much of a piece isn't here yet.
    private func missing(_ piece: Int) -> Int {
        min(Self.piece, total - piece * Self.piece) - (pieces[piece]?.count ?? 0)
    }

    /// The piece to fetch: the first the player is waiting for, by what it asked for last, and
    /// with nothing asked for, the first that isn't here. Nil when all of it is.
    private func next() -> Int? {
        let count = (total + Self.piece - 1) / Self.piece
        for one in waiting.reversed() {
            guard let wanted = one.dataRequest else { continue }
            let end = min(Int(wanted.requestedOffset) + wanted.requestedLength, total)
            let from = Int(wanted.currentOffset) / Self.piece
            let to = (end + Self.piece - 1) / Self.piece
            if from < to, let piece = (from..<to).first(where: { missing($0) > 0 }) { return piece }
        }
        return (0..<count).first { missing($0) > 0 }
    }

    /// What's here from a place on, up to the end of its piece.
    private func here(from: Int, to end: Int) -> Data? {
        let piece = from / Self.piece, start = piece * Self.piece
        guard let data = pieces[piece], from - start < data.count else { return nil }
        return data.subdata(in: (from - start)..<min(data.count, end - start))
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 206 else {
            // Refused: the player is told, and asks for the song's address afresh.
            problem = URLError(status == 403 ? .noPermissionsToReadFile : .badServerResponse)
            return completionHandler(.cancel)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive part: Data) {
        pieces[asked, default: Data()].append(part)
        serve()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard self.session != nil else { return }  // let go meanwhile
        if missing(asked) <= 0 {
            failures = 0
            if next() != nil { return fetch() }
        } else if problem == nil {
            failures += 1
            if let wait = FetchTries.wait(after: failures, begun: !pieces.isEmpty) {
                return queue.asyncAfter(deadline: .now() + wait) { self.fetch() }
            }
            problem = error ?? URLError(.networkConnectionLost)
        }
        self.session?.finishTasksAndInvalidate()  // it keeps this alive until it's told to stop
        serve()
    }

    func resourceLoader(
        _ loader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource asked: AVAssetResourceLoadingRequest
    ) -> Bool {
        waiting.append(asked)
        serve()
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel asked: AVAssetResourceLoadingRequest) {
        waiting.removeAll { $0 === asked }
    }

    /// What each question can be given of what's here.
    private func serve() {
        waiting.removeAll { asked in
            if let about = asked.contentInformationRequest {
                about.contentType = type
                about.contentLength = Int64(total)
                about.isByteRangeAccessSupported = true
            }
            guard let wanted = asked.dataRequest else {
                asked.finishLoading()
                return true
            }
            let end = min(Int(wanted.requestedOffset) + wanted.requestedLength, total)
            while Int(wanted.currentOffset) < end,
                let part = here(from: Int(wanted.currentOffset), to: end)
            {
                wanted.respond(with: part)
            }
            if Int(wanted.currentOffset) >= end {
                asked.finishLoading()
                return true
            }
            guard let problem else { return false }
            asked.finishLoading(with: problem)
            return true
        }
    }
}
