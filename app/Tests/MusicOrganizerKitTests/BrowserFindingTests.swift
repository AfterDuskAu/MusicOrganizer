import XCTest

@testable import MusicOrganizerKit

/// The browser window (2026-10-18): a page's videos found wherever they're written, and a
/// stream's list of parts read, HLS and DASH, with a locked or live one refused.
final class BrowserFindingTests: XCTestCase {
    private let page = URL(string: "https://www.example.test/watch/one")!

    // MARK: finding addresses

    func testWhatAnAddressIs() {
        func kind(_ text: String, _ type: String? = nil) -> MediaKind? {
            MediaLinks.kind(of: URL(string: text)!, contentType: type)
        }
        XCTAssertEqual(kind("https://a.test/x/index.m3u8"), .hls)
        XCTAssertEqual(kind("https://a.test/play?id=4", "application/vnd.apple.mpegurl"), .hls)
        XCTAssertEqual(kind("https://a.test/m.mpd"), .dash)
        XCTAssertEqual(kind("https://a.test/get?f=1", "application/dash+xml"), .dash)
        XCTAssertEqual(kind("https://a.test/film.MP4"), .file)
        XCTAssertEqual(kind("https://a.test/blob", "video/mp4"), .file)
        XCTAssertNil(kind("https://a.test/page.html"))
        XCTAssertNil(kind("blob:https://a.test/1234"))
        XCTAssertTrue(MediaLinks.isPart(URL(string: "https://a.test/v/seg-1.ts")!))
        XCTAssertTrue(MediaLinks.isPart(URL(string: "https://a.test/v/chunk-stream0-00001.m4s")!))
        XCTAssertTrue(MediaLinks.isPart(URL(string: "https://a.test/v/frag_12.mp4")!))
        XCTAssertTrue(MediaLinks.isPart(URL(string: "https://a.test/v/file.mp4?range=0-1000")!))
        XCTAssertFalse(MediaLinks.isPart(URL(string: "https://a.test/v/film-1080.mp4")!))
    }

    func testFindingsAreOneEntryAnAddressStreamsFirstAndPartsLeftOut() {
        var findings = PageFindings()
        let frame = page.absoluteString
        findings.add(
            [
                ("https://cdn.example.test/a/preview.mp4", "the player", nil),
                ("https://cdn.example.test/a/master.m3u8", "the page's requests", "application/x-mpegURL"),
                ("https://cdn.example.test/a/master.m3u8", "the page's code", nil),
                ("https://cdn.example.test/a/seg001.ts", "the page's requests", "video/mp2t"),
                ("https://cdn.example.test/a/720/index.m3u8", "the page's requests", nil),
            ], frame: frame)
        // Many numbered files in one folder are a stream's parts, however they're named.
        findings.add((1...8).map { ("https://cdn.example.test/b/piece\($0).mp4", "the page's requests", nil) }, frame: frame)
        XCTAssertEqual(
            findings.media.map(\.url.lastPathComponent), ["master.m3u8", "index.m3u8", "preview.mp4"])
        XCTAssertEqual(findings.media[0].found, ["the page's requests", "the page's code"])
        XCTAssertEqual(findings.media[0].frame, frame)
        // A size's own list, read as part of its stream, isn't listed apart, now or later.
        findings.leaveOut(["https://cdn.example.test/a/720/index.m3u8"])
        findings.add([("https://cdn.example.test/a/720/index.m3u8", "the player", nil)], frame: frame)
        XCTAssertEqual(findings.media.map(\.url.lastPathComponent), ["master.m3u8", "preview.mp4"])
        XCTAssertFalse(findings.protected)
        findings.note(protected: true)
        XCTAssertTrue(findings.protected)
    }

    // MARK: which is best (2026-10-18)

    func testAHeightWrittenInAnAddressIsRead() {
        func height(_ text: String) -> Int? { MediaLinks.heightNamed(URL(string: text)!) }
        XCTAssertEqual(height("https://a.test/v/film_1080p.mp4"), 1080)
        XCTAssertEqual(height("https://a.test/v/FILM-720P.mp4"), 720)
        XCTAssertEqual(height("https://a.test/videos/480/film.mp4"), 480)
        XCTAssertEqual(height("https://a.test/v/film_1920x1080.mp4"), 1080)
        XCTAssertEqual(height("https://a.test/v/film.mp4?quality=360"), 360)
        XCTAssertEqual(height("https://a.test/v/hd1080/film.mp4"), 1080)
        XCTAssertNil(height("https://a.test/v/film.mp4"))
        XCTAssertNil(height("https://a.test/v/108007.mp4"))
        XCTAssertNil(height("https://a.test/2024/10/film.mp4"))
    }

    func testAVideosQualityIsSaidInAWord() {
        XCTAssertEqual(MediaQuality(height: 1080, bytes: 1_200_000_000, seconds: 2530).label, "1080p · 1.2 GB · 42:10")
        XCTAssertEqual(MediaQuality(height: 720).label, "720p · size not known")
        XCTAssertEqual(MediaQuality(bytes: 5_000_000, seconds: 3725).label, "5 MB · 1:02:05")
        let choice = StreamChoice(id: "a", height: 1080, bandwidth: 4_000_000, seconds: 600)
        XCTAssertEqual(MediaQuality(choice).label, "1080p · about 300 MB · 10:00")
    }

    func testTheBestComesFirstAndWhatCantBeSavedLast() {
        func found(_ name: String, _ kind: MediaKind = .file) -> FoundMedia {
            FoundMedia(url: URL(string: "https://a.test/\(name)")!, kind: kind)
        }
        let preview = found("preview.mp4")
        let small = found("small.mp4")
        let big = found("big.mp4")
        let stream = found("master.m3u8", .hls)
        let locked = found("locked.m3u8", .hls)
        let unknown = found("what.mp4")
        let quality: [String: MediaQuality] = [
            preview.id: MediaQuality(height: 240, bytes: 900_000, seconds: 10),
            small.id: MediaQuality(height: 720, bytes: 90_000_000),
            big.id: MediaQuality(height: 1080, bytes: 1_000_000_000),
            stream.id: MediaQuality(height: 1080, bytes: 2_000_000_000, estimated: true),
            locked.id: MediaQuality(height: 2160),
            unknown.id: MediaQuality(bytes: 5_000_000_000),
        ]
        let ranked = MediaLinks.ranked(
            [preview, unknown, small, locked, big, stream], by: quality, last: [locked.id])
        XCTAssertEqual(
            ranked.map(\.url.lastPathComponent),
            ["master.m3u8", "big.mp4", "small.mp4", "preview.mp4", "what.mp4", "locked.m3u8"])
    }

    // MARK: HLS

    func testAnHLSMasterListsItsSizesSharpestFirstWithTheirSound() throws {
        let master = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",DEFAULT=YES,URI="audio/en.m3u8"
            #EXT-X-STREAM-INF:BANDWIDTH=600000,RESOLUTION=640x360,CODECS="avc1.64001e,mp4a.40.2",AUDIO="aud"
            360/index.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=2500000,AVERAGE-BANDWIDTH=2000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2",AUDIO="aud"
            https://other.example.test/1080/index.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=64000,CODECS="mp4a.40.2"
            sound-only.m3u8
            """
        let base = URL(string: "https://cdn.example.test/v/master.m3u8")!
        guard case .sizes(let sizes) = try HLSList.read(master, base: base) else {
            return XCTFail("not read as a master list")
        }
        XCTAssertEqual(sizes.map(\.height), [1080, 360])
        XCTAssertEqual(sizes[0].list?.absoluteString, "https://other.example.test/1080/index.m3u8")
        XCTAssertEqual(sizes[1].list?.absoluteString, "https://cdn.example.test/v/360/index.m3u8")
        XCTAssertEqual(sizes[0].audioList?.absoluteString, "https://cdn.example.test/v/audio/en.m3u8")
        XCTAssertEqual(sizes[0].bandwidth, 2_000_000)
        var timed = sizes[0]
        timed.seconds = 600
        XCTAssertEqual(timed.label, "1080p · about 150 MB")
    }

    func testAnHLSListsPartsWithItsHeaderAndRanges() throws {
        let list = """
            #EXTM3U
            #EXT-X-VERSION:7
            #EXT-X-TARGETDURATION:6
            #EXT-X-MAP:URI="init.mp4",BYTERANGE="720@0"
            #EXTINF:6.0,
            #EXT-X-BYTERANGE:1000@720
            video.mp4
            #EXTINF:4.5,
            #EXT-X-BYTERANGE:500
            video.mp4
            #EXT-X-KEY:METHOD=NONE
            #EXTINF:2,
            last.m4s
            #EXT-X-ENDLIST
            """
        let base = URL(string: "https://cdn.example.test/v/720/index.m3u8")!
        guard case .parts(let parts) = try HLSList.read(list, base: base) else {
            return XCTFail("not read as a media list")
        }
        XCTAssertEqual(parts.header, StreamPart(url: URL(string: "https://cdn.example.test/v/720/init.mp4")!, range: 0...719))
        XCTAssertEqual(parts.parts.map(\.range), [720...1719, 1720...2219, nil])
        XCTAssertEqual(parts.all.count, 4)
        XCTAssertEqual(parts.seconds, 12.5, accuracy: 0.001)
    }

    /// 2026-12-29: a range of no length, or an empty one, stopped the whole app.
    func testARangeThatNamesNothingIsPassedOver() throws {
        let base = URL(string: "https://cdn.example.test/v/index.m3u8")!
        for said in ["0@720", "", "@", "x", "-5@0", "5@-9", "9223372036854775807@9223372036854775807"] {
            let list = "#EXTM3U\n#EXT-X-MAP:URI=\"i.mp4\",BYTERANGE=\"\(said)\"\n#EXTINF:6,\n"
                + "#EXT-X-BYTERANGE:\(said)\na.ts\n#EXT-X-ENDLIST\n"
            guard case .parts(let parts) = try HLSList.read(list, base: base) else { return XCTFail(said) }
            XCTAssertEqual(parts.all.map(\.range), [nil, nil], said)
        }
    }

    func testALockedOrLiveHLSIsNeverSaved() {
        let base = URL(string: "https://cdn.example.test/v/index.m3u8")!
        let locked = "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin\"\n#EXTINF:6,\na.ts\n#EXT-X-ENDLIST\n"
        XCTAssertThrowsError(try HLSList.read(locked, base: base)) { XCTAssertEqual($0 as? StreamListError, .locked) }
        let fairplay = "#EXTM3U\n#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI=\"skd://x\"\n#EXT-X-STREAM-INF:BANDWIDTH=1\na.m3u8\n"
        XCTAssertThrowsError(try HLSList.read(fairplay, base: base)) { XCTAssertEqual($0 as? StreamListError, .locked) }
        let live = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\na.ts\n"
        XCTAssertThrowsError(try HLSList.read(live, base: base)) { XCTAssertEqual($0 as? StreamListError, .live) }
        let vod = "#EXTM3U\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:6,\na.ts\n"
        XCTAssertNoThrow(try HLSList.read(vod, base: base))
        XCTAssertThrowsError(try HLSList.read("<html>", base: base)) { XCTAssertEqual($0 as? StreamListError, .notAList) }
        XCTAssertEqual(HLSList.attributes(#"#X:A=1,B="two, three",C=x"#), ["A": "1", "B": "two, three", "C": "x"])
    }

    // MARK: DASH

    func testADASHTemplateWithATimelineAndSoundApart() throws {
        let manifest = """
            <?xml version="1.0"?>
            <MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT0H0M8.0S">
              <Period>
                <BaseURL>media/</BaseURL>
                <AdaptationSet mimeType="video/mp4">
                  <SegmentTemplate timescale="1000" initialization="init-$RepresentationID$.m4s" media="chunk-$RepresentationID$-$Number%05d$.m4s" startNumber="1">
                    <SegmentTimeline><S t="0" d="4000" r="1"/></SegmentTimeline>
                  </SegmentTemplate>
                  <Representation id="v1" bandwidth="800000" width="1280" height="720" codecs="avc1.64001f"/>
                  <Representation id="v0" bandwidth="300000" width="640" height="360" codecs="avc1.64001e"/>
                </AdaptationSet>
                <AdaptationSet mimeType="audio/mp4">
                  <Representation id="a0" bandwidth="128000" codecs="mp4a.40.2">
                    <SegmentTemplate timescale="48000" duration="192000" initialization="a-init.m4s" media="a-$Time$-$Number$.m4s"/>
                  </Representation>
                </AdaptationSet>
              </Period>
            </MPD>
            """
        let base = URL(string: "https://cdn.example.test/d/manifest.mpd")!
        let choices = try DASHList.read(manifest, base: base)
        XCTAssertEqual(choices.map(\.height), [720, 360])
        XCTAssertEqual(
            choices[0].video.map(\.url.lastPathComponent),
            ["init-v1.m4s", "chunk-v1-00001.m4s", "chunk-v1-00002.m4s"])
        XCTAssertEqual(choices[0].video[0].url.absoluteString, "https://cdn.example.test/d/media/init-v1.m4s")
        XCTAssertEqual(choices[0].audio.map(\.url.lastPathComponent), ["a-init.m4s", "a--1.m4s", "a--2.m4s"])
        XCTAssertEqual(choices[0].seconds, 8)
        XCTAssertEqual(choices[0].bandwidth, 928_000)
    }

    /// 2026-12-29: `r="-1"` (as many as there's time for) was taken as one, and a few seconds of a film
    /// were kept as all of it; and a first period's parts were asked for past its end.
    func testADASHTimelineThatRepeatsToItsEnd() throws {
        func parts(_ timeline: String, period: String = "", after: String = "", length: String = "PT20S") throws -> [String] {
            let manifest = """
                <MPD type="static" mediaPresentationDuration="\(length)"><Period\(period)>
                <AdaptationSet mimeType="video/mp4">
                <SegmentTemplate timescale="1000" \(timeline.isEmpty ? #"media="$Number$" duration="4000""# : #"media="$Time$""#)>\(timeline)</SegmentTemplate>
                <Representation id="v" height="720"/></AdaptationSet></Period>\(after)</MPD>
                """
            return try DASHList.read(manifest, base: URL(string: "https://cdn.example.test/m.mpd")!)[0].video
                .map(\.url.lastPathComponent)
        }
        func timeline(_ s: String) -> String { "<SegmentTimeline>\(s)</SegmentTimeline>" }
        XCTAssertEqual(
            try parts(timeline(#"<S t="0" d="4000" r="-1"/>"#)), ["0", "4000", "8000", "12000", "16000"])
        // The last may be a short one; a start that isn't none counts from there.
        XCTAssertEqual(
            try parts(timeline(#"<S t="500" d="6000" r="-1"/>"#)), ["500", "6500", "12500", "18500"])
        // Up to the next one that says when it is.
        XCTAssertEqual(
            try parts(timeline(#"<S t="0" d="4000" r="-1"/><S t="12000" d="8000"/>"#)), ["0", "4000", "8000", "12000"])
        // One of no length, or a number past all reason: never on and on.
        XCTAssertEqual(try parts(timeline(#"<S t="0" d="0" r="-1"/>"#)), ["0"])
        XCTAssertEqual(try parts(timeline(#"<S t="0" d="1" r="9000000000"/>"#)).count, 100_000)
        // Of two periods, the first's own time.
        let advert = #"<Period start="PT8S"><AdaptationSet mimeType="video/mp4"/></Period>"#
        XCTAssertEqual(try parts(timeline(#"<S t="0" d="4000" r="-1"/>"#), after: advert), ["0", "4000"])
        XCTAssertEqual(try parts("", after: advert).count, 2)
        XCTAssertEqual(try parts("", period: #" duration="PT12S""#, after: advert).count, 3)
        XCTAssertEqual(try parts("").count, 5)
        // Lengths past all reason don't stop the app.
        XCTAssertEqual(try parts("", length: "PT1e300S").count, 100_000)
        XCTAssertEqual(try parts(timeline(#"<S t="999999999999999" d="999999999999999" r="2"/>"#)).count, 3)
        XCTAssertEqual(MediaQuality(seconds: .infinity).label, "size not known · " + MediaQuality.clock(1e15))
        XCTAssertEqual([Int(bounded: .nan), Int(bounded: -2.5), Int(bounded: 1e300)], [0, -2, 1_000_000_000_000_000])
    }

    func testADASHWholeFileAndAListOfParts() throws {
        let manifest = """
            <MPD type="static" mediaPresentationDuration="PT1M">
              <Period>
                <AdaptationSet contentType="video">
                  <Representation id="hd" bandwidth="2000000" height="1080" mimeType="video/mp4">
                    <BaseURL>https://files.example.test/hd.mp4</BaseURL>
                    <SegmentBase indexRange="800-1500"><Initialization range="0-799"/></SegmentBase>
                  </Representation>
                  <Representation id="sd" bandwidth="500000" height="480" mimeType="video/mp4">
                    <SegmentList><Initialization sourceURL="sd/init.mp4"/><SegmentURL media="sd/1.m4s"/><SegmentURL media="sd/2.m4s"/></SegmentList>
                  </Representation>
                </AdaptationSet>
              </Period>
              <Period><AdaptationSet mimeType="video/mp4"><Representation id="ad" height="2160"/></AdaptationSet></Period>
            </MPD>
            """
        let choices = try DASHList.read(manifest, base: URL(string: "https://cdn.example.test/m.mpd")!)
        XCTAssertEqual(choices.map(\.height), [1080, 480])  // the second period (an advert) isn't the video
        XCTAssertEqual(choices[0].video, [StreamPart(url: URL(string: "https://files.example.test/hd.mp4")!)])
        XCTAssertEqual(choices[1].video.map(\.url.path), ["/sd/init.mp4", "/sd/1.m4s", "/sd/2.m4s"])
        XCTAssertEqual(DASHList.seconds("PT1H2M3.5S"), 3723.5)
    }

    func testAProtectedOrLiveDASHIsNeverSaved() {
        let protected = """
            <MPD type="static"><Period><AdaptationSet mimeType="video/mp4">
              <ContentProtection schemeIdUri="urn:uuid:edef8ba9-79d6-4ace-a3c8-27dcd51d21ed"/>
              <Representation id="v" height="720"><BaseURL>v.mp4</BaseURL></Representation>
            </AdaptationSet></Period></MPD>
            """
        let base = URL(string: "https://cdn.example.test/m.mpd")!
        XCTAssertThrowsError(try DASHList.read(protected, base: base)) {
            XCTAssertEqual($0 as? StreamListError, .locked)
        }
        let live = #"<MPD type="dynamic"><Period/></MPD>"#
        XCTAssertThrowsError(try DASHList.read(live, base: base)) { XCTAssertEqual($0 as? StreamListError, .live) }
        XCTAssertThrowsError(try DASHList.read("not xml", base: base))
    }

    // MARK: a page that couldn't be opened (2026-12-24)

    func testAPageThatCouldntBeOpenedSaysWhyAndOneStoppedSaysNothing() {
        let missing = NSError(
            domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost, userInfo: [NSLocalizedDescriptionKey: "No such server."])
        XCTAssertEqual(
            PageTrouble.said(missing, address: "https://films.invalid/a"),
            "“films.invalid” couldn't be opened: No such server.")
        XCTAssertEqual(PageTrouble.said(missing, address: nil), "That page couldn't be opened: No such server.")
        XCTAssertNil(PageTrouble.said(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled), address: nil))
        // Turned down by the window itself, which says why in its own words.
        XCTAssertNil(PageTrouble.said(NSError(domain: "WebKitErrorDomain", code: 102), address: nil))
        // Search Again says what it came to, nothing new included (2026-12-28).
        XCTAssertTrue(PageTrouble.searched(more: 0).hasPrefix("Nothing more was found."))
        XCTAssertEqual(PageTrouble.searched(more: 1), "1 more was found.")
        XCTAssertEqual(PageTrouble.searched(more: 3), "3 more were found.")
    }
}
