import AppKit
import ImageIO
import MusicOrganizerKit
import SwiftUI

/// Pictures from the web (films' and series' posters, channels' pictures, videos' frames, people's
/// photos), decoded once and kept ready to show (`WebPicture`). The owner, 2026-11-07, as on the
/// iPad: smoother. Each is fetched, then decoded by ImageIO off the main thread, no bigger than
/// the frame it's drawn in, and kept in memory while there's room, so a card scrolled back into a
/// list shows its picture at once. Until then it was AsyncImage, which fetched and decoded a
/// picture again, at its full size, every time its card came back into view. The files are kept
/// by URLSession's cache, in the app's cache folder (`session`).
@MainActor
enum Pictures {
    private static let kept: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 256 << 20  // bytes of decoded pictures: about 260 posters
        return cache
    }()

    /// A few decoded at once, as `Covers` does: a fast scroll asks for dozens, and decoding them
    /// all together is what makes scrolling stutter.
    private static let gate = Gate(4)

    /// Let go of every picture kept ready (the window put away to the menu bar).
    static func forgetAll() { kept.removeAllObjects() }

    /// What a picture is kept by: its address, and the frame it's drawn in.
    static func key(_ address: String, size: CGSize?) -> String {
        guard let size else { return "full|\(address)" }
        return "\(Int(size.width))x\(Int(size.height))|\(address)"
    }

    /// The picture, if it's ready now (nothing is fetched or decoded).
    static func ready(_ address: String, size: CGSize?) -> NSImage? {
        kept.object(forKey: key(address, size: size) as NSString)
    }

    /// What asking for a picture came to. `missed`: no answer, so it's worth asking for again
    /// (`PictureTurns`), or the card asking has gone.
    enum Answer {
        case ready(NSImage)
        case gone
        case missed

        var isMissed: Bool {
            if case .missed = self { return true }
            return false
        }
    }

    /// The picture, fetched and decoded off the main thread, then kept.
    /// `onDisk` false: its file is never written (`passing`).
    static func load(_ url: URL, address: String, size: CGSize?, onDisk: Bool = true) async -> Answer {
        let name = key(address, size: size) as NSString
        if let found = kept.object(forKey: name) { return .ready(found) }
        let data: Data
        switch await fetched(url, by: onDisk ? session : passing) {
        case .got(let bytes): data = bytes
        case .gone: return .gone
        case .missed: return .missed
        }
        guard !Task.isCancelled else { return .missed }
        await gate.enter()
        defer { Task { await gate.leave() } }
        // A card that has scrolled away gives up its turn.
        if Task.isCancelled { return .missed }
        if let found = kept.object(forKey: name) { return .ready(found) }
        // In pixels on a Retina screen, as `Covers` and `WebPictures.sized` count them.
        let frame = size.map { CGSize(width: $0.width * 2, height: $0.height * 2) }
        let screen = largestScreen()
        let decoded = await Task.detached(priority: .userInitiated) {
            Self.decoded(data, filling: frame, most: screen)
        }.value
        guard let decoded else { return .gone }  // what came isn't a picture
        let image = NSImage(
            cgImage: decoded,
            size: NSSize(width: CGFloat(decoded.width) / 2, height: CGFloat(decoded.height) / 2))
        kept.setObject(image, forKey: name, cost: decoded.bytesPerRow * decoded.height)
        return .ready(image)
    }

    /// Pictures are asked for with a shorter wait than URLSession's minute: a server that stalls
    /// a request is given up on after 20 seconds of silence and asked again (`PictureFetch`).
    /// Their files are kept in the app's own cache folder, up to 300 MB of them (2026-12-23):
    /// macOS's own cache, used until then, had 6 MB in all, so nearly every poster was fetched
    /// again each time the app was opened. The covers of the service's songs are here too.
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            config.urlCache = URLCache(
                memoryCapacity: 8 << 20, diskCapacity: 300 << 20,
                directory: caches.appendingPathComponent("org.musicorganizer.app/pictures", isDirectory: true))
        }
        return URLSession(configuration: config)
    }()

    /// For the pages that remember nothing: the Finder for adults, a page opened from it, and the
    /// URL page. Their pictures are kept in memory only, and gone when the app quits.
    private static let passing: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    /// The picture's bytes, asked for a few times (`PictureFetch`).
    static func fetched(_ url: URL, by chosen: URLSession? = nil) async -> PictureFetch.Answer {
        let session = chosen ?? Pictures.session
        return await PictureFetch.ask { try await session.data(from: url) }
    }

    /// The longest side of the largest screen, in pixels: a picture with no frame of its own (a
    /// film page's background) is decoded no bigger.
    private static func largestScreen() -> Int {
        let sides = NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }
        return Int(sides.max() ?? 5120)
    }

    /// Decoded just big enough to fill `frame` (cut to fill it, as it's drawn), or no bigger than
    /// `most` pixels on its longest side when there's no frame; never bigger than it is. Drawn
    /// once now (`kCGImageSourceShouldCacheImmediately`), so showing it costs nothing more.
    private nonisolated static func decoded(_ data: Data, filling frame: CGSize?, most: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        var longest = most
        if let own = pixelSize(source) {
            let ownLongest = max(own.width, own.height)
            if let frame, own.width > 0, own.height > 0 {
                let scale = max(frame.width / own.width, frame.height / own.height)
                longest = Int((ownLongest * scale).rounded(.up))
            }
            longest = min(longest, Int(ownLongest))
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(longest, 1),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The picture's size as it's shown (turned the way its own details say), read without
    /// decoding it.
    private nonisolated static func pixelSize(_ source: CGImageSource) -> CGSize? {
        guard let details = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = details[kCGImagePropertyPixelWidth] as? Int,
            let height = details[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let turned = (details[kCGImagePropertyOrientation] as? Int).map { $0 >= 5 } ?? false
        return turned
            ? CGSize(width: height, height: width)
            : CGSize(width: width, height: height)
    }
}

/// Counts each time pictures that couldn't be fetched may be had after all: the internet is back, ⌘R,
/// or the app has come forward (once a minute at most). As the iPad has it (2026-12-24): tried three
/// times in some seconds, a picture stayed a plain tile for as long as its card lasted, and on the Mac
/// a page is kept until the app quits (2026-12-28).
@MainActor
@Observable
final class PictureTurns {
    static let shared = PictureTurns()
    private(set) var count = 0
    @ObservationIgnored private var last = Date.distantPast
    @ObservationIgnored private var watch: NSObjectProtocol?

    private init() {
        watch = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Date().timeIntervalSince(self.last) > 60 else { return }
                self.askAgain()
            }
        }
    }

    func askAgain() {
        last = Date()
        count += 1
    }
}

extension View {
    /// Counts `again` up each time a picture that was `missed` may be had after all, for its task to
    /// go by. Only a view that missed its picture is told: the rest never read the count.
    func picturesAskedAgain(if missed: Bool, _ again: Binding<Int>) -> some View {
        onChange(of: missed ? PictureTurns.shared.count : nil) { was, now in
            if was != nil, now != nil { again.wrappedValue += 1 }
        }
    }
}

extension EnvironmentValues {
    /// Whether the pictures here may be kept on the disk (`Pictures.session`): not on a page that
    /// remembers nothing.
    @Entry var picturesOnDisk = true
}
