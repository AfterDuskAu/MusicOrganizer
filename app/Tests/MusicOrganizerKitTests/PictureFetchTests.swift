import XCTest

@testable import MusicOrganizerKit

/// A picture is asked for again when its server drops or stalls the request (2026-11-11).
final class PictureFetchTests: XCTestCase {
    private let url = URL(string: "https://pictures.example/poster.jpg")!

    private func answer(_ code: Int) -> URLResponse {
        HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/2", headerFields: nil)!
    }

    func testADroppedOrStalledRequestIsAskedAgain() async {
        var asked = 0
        let got = await PictureFetch.ask(waits: [0, 0, 0]) {
            asked += 1
            if asked == 1 { throw URLError(.networkConnectionLost) }
            if asked == 2 { throw URLError(.timedOut) }
            return (Data("poster".utf8), self.answer(200))
        }
        XCTAssertEqual(got, .got(Data("poster".utf8)))
        XCTAssertEqual(asked, 3)
    }

    func testAServersOwnFaultIsTriedAgainButAMissingPictureIsBelieved() async {
        var asked = 0
        let after503 = await PictureFetch.ask(waits: [0, 0]) {
            asked += 1
            return (Data("poster".utf8), self.answer(asked == 1 ? 503 : 200))
        }
        XCTAssertEqual(after503, .got(Data("poster".utf8)))
        XCTAssertEqual(asked, 2)

        asked = 0
        let gone = await PictureFetch.ask(waits: [0, 0, 0]) {
            asked += 1
            return (Data(), self.answer(404))
        }
        XCTAssertEqual(gone, .gone)  // never asked for again
        XCTAssertEqual(asked, 1)
    }

    func testAServerAskingForAMomentIsAskedAgain() async {
        var asked = 0
        let busy = await PictureFetch.ask(waits: [0, 0]) {
            asked += 1
            return (Data(), self.answer(asked == 1 ? 429 : 408))
        }
        XCTAssertEqual(busy, .missed)  // not gone: it's asked for again later
        XCTAssertEqual(asked, 2)
    }

    func testItGivesUpAfterEveryTryAndWhenTheCardHasGone() async {
        var asked = 0
        let never = await PictureFetch.ask(waits: [0, 0, 0]) {
            asked += 1
            throw URLError(.timedOut)
        }
        XCTAssertEqual(never, .missed)  // asked for again once it may be had (`PictureTurns`)
        XCTAssertEqual(asked, 3)

        asked = 0
        let cancelled = await PictureFetch.ask(waits: [0, 0, 0]) {
            asked += 1
            throw URLError(.cancelled)
        }
        XCTAssertEqual(cancelled, .missed)
        XCTAssertEqual(asked, 1)
    }
}
