import XCTest

@testable import MusicOrganizerKit

/// What the app reads from outside by itself, broken at random (2026-12-29): in Swift a number too big, or a
/// range that runs backwards, isn't an error to catch: it stops the app. Nothing here may.
/// (What plugins and websites say is read by the engine: its `test_outside.py` does the same.)
final class BrokenAnswersTests: XCTestCase {
    /// The same numbers each run.
    private struct Dice: RandomNumberGenerator {
        var state: UInt64 = 20_261_229
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    private static let odd = [
        "-1", "0", "", "9223372036854775807", "-9223372036854775808", "99999999999999999999", "1e300", "-1e300", "nan",
        "inf", "0.0000001", "\u{0}", "\u{B2}", "@", ":", "\"", "\n", "[", "]", "/",
    ]

    /// `good` with a few of its numbers changed for something odd, or a piece of it gone.
    private func broken(_ good: String, _ dice: inout Dice) -> String {
        var made = Array(good)
        for _ in 0..<Int.random(in: 1...3, using: &dice) where !made.isEmpty {
            let numbers = made.indices.filter { made[$0].isNumber && ($0 == 0 || !made[$0 - 1].isNumber) }
            let odd = Array(Self.odd.randomElement(using: &dice)!)
            if let at = numbers.randomElement(using: &dice), Int.random(in: 0..<10, using: &dice) < 7 {
                let end = made[at...].firstIndex { !$0.isNumber } ?? made.endIndex
                made.replaceSubrange(at..<end, with: odd)
            } else {
                let at = Int.random(in: 0..<made.count, using: &dice)
                let end = min(at + Int.random(in: 0...12, using: &dice), made.count)
                made.replaceSubrange(at..<end, with: Bool.random(using: &dice) ? odd : [])
            }
        }
        return String(made)
    }

    private func hammer(_ good: String, times: Int = 1500, _ read: (String) -> Void) {
        var dice = Dice()
        read(good)
        for _ in 0..<times { read(broken(good, &dice)) }
    }

    private let base = URL(string: "https://cdn.example.test/v/list.m3u8")!

    func testAVideosListOfPartsNeverStopsTheApp() {
        let sizes = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="English",DEFAULT=YES,URI="a.m3u8"
            #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720,CODECS="avc1.4d401f,mp4a.40.2",AUDIO="a"
            720.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=640x360
            360.m3u8
            """
        let parts = """
            #EXTM3U
            #EXT-X-PLAYLIST-TYPE:VOD
            #EXT-X-MAP:URI="init.mp4",BYTERANGE="800@0"
            #EXTINF:9.5,
            #EXT-X-BYTERANGE:1000@800
            all.mp4
            #EXTINF:4.0,
            #EXT-X-BYTERANGE:500
            all.mp4
            #EXTINF:4.0,
            two.ts
            #EXT-X-ENDLIST
            """
        let low = sizes.replacingOccurrences(of: "1280x720", with: "1280x-9223372036854775808")
        for list in [sizes, parts, low] {
            hammer(list) { text in
                switch try? HLSList.read(text, base: self.base) {
                case .sizes(let found):
                    // (The height the other way round is how `ranked` puts them in order.)
                    for one in found { _ = (MediaQuality(one).label, one.label, -(one.height ?? 1)) }
                case .parts(let found): _ = (found.all.count, MediaQuality(seconds: found.seconds).label)
                case nil: break
                }
            }
        }
    }

    func testAManifestNeverStopsTheApp() {
        let manifest = """
            <MPD type="static" mediaPresentationDuration="PT0H0M20.5S"><Period duration="PT20S">
            <AdaptationSet mimeType="video/mp4"><SegmentTemplate timescale="1000" startNumber="1" media="$Number%05d$-$Time$.m4s">
            <SegmentTimeline><S t="0" d="4000" r="2"/><S t="16000" d="4000"/></SegmentTimeline></SegmentTemplate>
            <Representation id="v" height="720" bandwidth="900000"/></AdaptationSet>
            <AdaptationSet mimeType="audio/mp4"><SegmentTemplate timescale="1000" duration="4000" media="a$Number$.m4s"/>
            <Representation id="a" bandwidth="128000"/></AdaptationSet></Period></MPD>
            """
        func read(_ text: String) {
            for one in (try? DASHList.read(text, base: base)) ?? [] { _ = (MediaQuality(one).label, one.label) }
        }
        // (Fewer: a number past all reason is a hundred thousand parts made before it stops.)
        hammer(manifest, times: 100, read)
        // By name: too rare to be met by chance. "As many as reach the end", of a length that's no number.
        let toTheEnd = manifest.replacingOccurrences(of: #"<S t="16000" d="4000"/>"#, with: #"<S d="4000" r="-1"/>"#)
        for scale in ["nan", "inf", "1e999", "-1"] {
            read(toTheEnd.replacingOccurrences(of: #"timescale="1000""#, with: "timescale=\"\(scale)\""))
        }
    }

    func testLyricsDatesNamesAndAPastedListNeverStopTheApp() {
        hammer("[offset:500]\n[00:12.50][01:02:03.4]Words\n[02:10]More") { text in
            _ = LRC.text(of: LRC.parse(text).map { (time: $0.time, text: $0.text) })
            for line in LRC.parse(text) { _ = clockTime(line.time) }
        }
        for day in ["2023-10-25", "2023-10-25T01:00:00.000Z", "2023-10-25T01:00:00+10:00"] {
            hammer(day, times: 400) { _ = Released.date($0) }
        }
        hammer("TV Shows:\n- 12. A Show (2019) S2E10 9/10\n[x] Another, season 3\n3) A Film 1984", times: 400) {
            _ = PastedList.lines($0, thisYear: 2026)
        }
        let movies = URL(fileURLWithPath: "/M", isDirectory: true)
        hammer("Series/A Show (2019)/Season 2/A Show S02E10-E12 - A Name.mp4", times: 400) { path in
            let url = movies.appendingPathComponent(path)
            _ = KeptFile(VideoFiles.File(url: url, bytes: 1), in: movies).episodesHeld
        }
        hammer("tt123:1:5:5:eJyTZwAAAEAAIA==", times: 400) { text in
            _ = StremioLibrary.Watched(text)?.episodes(in: ["tt123:1:4", "tt123:1:5", "tt123:1:6"])
        }
    }
}
