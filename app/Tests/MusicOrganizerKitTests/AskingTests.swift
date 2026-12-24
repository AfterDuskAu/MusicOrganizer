import XCTest

@testable import MusicOrganizerKit

/// Which answer is still wanted, and when a page asks again (2026-12-23).
final class AskingTests: XCTestCase {
    func testOnlyTheNewestAskingIsWantedAndNoneOnceItsPutAway() {
        var asked = NewestAsked()
        let first = asked.next()
        XCTAssertTrue(asked.isNewest(first))
        let second = asked.next()
        XCTAssertFalse(asked.isNewest(first))
        XCTAssertTrue(asked.isNewest(second))
        asked.putAway()
        XCTAssertFalse(asked.isNewest(second))
        let third = asked.next()
        XCTAssertTrue(asked.isNewest(third))
    }

    /// Answers are waited for as long as they keep coming (2026-12-24).
    func testAnswersAreWaitedForAsLongAsTheyKeepComing() {
        var patience = StillComing(most: 3)
        // One comes every second look, for far longer than three looks.
        for look in 0..<40 { XCTAssertTrue(patience.goesOn(look / 2)) }
        XCTAssertTrue(patience.goesOn(19))
        XCTAssertFalse(patience.goesOn(19))  // the third look in a row with nothing new
    }

    func testTheDayIsThisMacsOwn() {
        // Half past eight in the evening in Greenwich is the next morning in Sydney.
        let evening = Date(timeIntervalSince1970: 1_798_057_800)
        XCTAssertEqual(LocalDay.of(evening, in: TimeZone(identifier: "UTC")!), "2026-12-23")
        XCTAssertEqual(LocalDay.of(evening, in: TimeZone(identifier: "Australia/Sydney")!), "2026-12-24")
    }

    func testPicksAreOldOnALaterDayOrWhenFewerWereAskedFor() {
        let asked = PicksAsked(day: "2026-12-23", count: 50)
        XCTAssertFalse(asked.isOld(on: "2026-12-23", wanting: 50))
        XCTAssertFalse(asked.isOld(on: "2026-12-23", wanting: 10))
        XCTAssertTrue(asked.isOld(on: "2026-12-24", wanting: 50))
        XCTAssertTrue(asked.isOld(on: "2027-01-01", wanting: 10))
        XCTAssertTrue(asked.isOld(on: "2026-12-23", wanting: 100))
        // A clock put back a day isn't a new day.
        XCTAssertFalse(asked.isOld(on: "2026-12-22", wanting: 50))
    }

    func testPlaylistsChangeOnlyWhenTheTabIsComeToAfresh() {
        func asks(
            _ found: String?, _ played: String, failed: Bool = false, covered: Bool = false, back: Bool = false
        ) -> Bool {
            PlaylistsTurn.asksAgain(found: found, played: played, failed: failed, covered: covered, back: back)
        }
        XCTAssertFalse(asks(nil, "a"))  // the tab asks for its first by itself
        XCTAssertFalse(asks("a", "a"))
        XCTAssertTrue(asks("a", "b"))
        XCTAssertTrue(asks("", "b"))  // found before anything had been played
        XCTAssertFalse(asks("a", "b", covered: true))
        XCTAssertFalse(asks("a", "b", back: true))
        XCTAssertTrue(asks(nil, "a", failed: true))
        XCTAssertFalse(asks(nil, "a", failed: true, back: true))
    }
}

/// A page of picks asked again: what stays, what's dropped (2026-12-23).
@MainActor
final class DiscoverPageTests: XCTestCase {
    /// The engine's side: every asking, answered when the test says.
    private final class Engine {
        struct Asked {
            let count: Int
            let shuffle: String
            let token: String
            let exclude: [String]
            let answer: CheckedContinuation<DiscoverAnswer, Error>
        }
        var asked: [Asked] = []
        var waiting: Int { asked.count }
    }

    private var engine = Engine()
    private var day = "2026-12-23"
    private var time = Date(timeIntervalSince1970: 1_798_000_000)

    private func page() -> DiscoverPage {
        let page = DiscoverPage(named: "whatsNew")
        page.today = { [weak self] in self?.day ?? "" }
        page.now = { [weak self] in self?.time ?? Date() }
        page.ask = { [engine] _, count, shuffle, token, exclude in
            try await withCheckedThrowingContinuation { answer in
                engine.asked.append(
                    .init(count: count, shuffle: shuffle, token: token, exclude: exclude, answer: answer))
            }
        }
        return page
    }

    private func pick(_ id: String) -> DiscoverPick {
        DiscoverPick(
            videoId: id, title: id, artists: ["A"], album: nil, albumBrowseId: nil, durationS: nil,
            isExplicit: nil, videoType: nil, year: nil, thumbnail: nil, why: "", hits: 1, genre: nil)
    }

    private func answer(_ which: Int, _ ids: [String]) async {
        engine.asked[which].answer.resume(
            returning: DiscoverAnswer(picks: ids.map(pick), wanted: ids.count, radios: 1, note: nil, seeds: nil))
        await settle()
    }

    private func fail(_ which: Int) async {
        engine.asked[which].answer.resume(throwing: RPCError(code: -32000, message: "No."))
        await settle()
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    private func filled(_ count: Int = 50) async -> DiscoverPage {
        let page = page()
        page.find([.library], count: count)
        await settle()
        await answer(0, ["a", "b"])
        return page
    }

    func testTheSameDayWithAsManyIsntAskedAgain() async {
        let page = await filled()
        page.renew([.library], count: 50)
        page.renew([.library], count: 20)
        await settle()
        XCTAssertEqual(engine.waiting, 1)
    }

    func testBeforeItsFirstAskingNothingIsRenewed() async {
        let page = page()
        page.renew([.library], count: 50)
        await settle()
        XCTAssertEqual(engine.waiting, 0)
    }

    func testALaterDayAsksAgainAndTheSongsStayMeanwhile() async {
        let page = await filled()
        day = "2026-12-24"
        page.renew([.library], count: 20)  // Home's row, which asks for fewer
        await settle()
        XCTAssertEqual(engine.asked.last?.count, 50)
        XCTAssertEqual(engine.asked.last?.shuffle, "2026-12-24 0")
        XCTAssertEqual(page.picks.map(\.id), ["a", "b"])
        XCTAssertFalse(page.working)
        XCTAssertTrue(page.renewing)
        await answer(1, ["c"])
        XCTAssertEqual(page.picks.map(\.id), ["c"])
        XCTAssertFalse(page.renewing)
        page.renew([.library], count: 50)
        await settle()
        XCTAssertEqual(engine.waiting, 2)
    }

    func testAPageFilledByHomesTwentyIsAskedForItsOwnFifty() async {
        let page = await filled(20)
        page.renew([.library], count: 50)
        await settle()
        XCTAssertEqual(engine.asked.last?.count, 50)
    }

    func testFiftyAreAskedForAfterTheTwentyThatAreOnTheirWay() async {
        let page = page()
        page.find([.library], count: 20)
        await settle()
        page.renew([.library], count: 50)
        await settle()
        XCTAssertEqual(engine.waiting, 1)
        await answer(0, ["a"])
        XCTAssertEqual(page.picks.map(\.id), ["a"])
        XCTAssertEqual(engine.asked.map(\.count), [20, 50])
        await answer(1, ["a", "b"])
        XCTAssertEqual(page.picks.map(\.id), ["a", "b"])
        XCTAssertEqual(engine.waiting, 2)
    }

    func testAPageWithTicksIsLeftAlone() async {
        let page = await filled()
        day = "2026-12-24"
        page.selected = ["a"]
        page.renew([.library], count: 50)
        await settle()
        XCTAssertEqual(engine.waiting, 1)
        // Ticked while the new ones were on their way: they're dropped, and asked for next time.
        page.selected = []
        page.renew([.library], count: 50)
        await settle()
        page.selected = ["b"]
        await answer(1, ["c"])
        XCTAssertEqual(page.picks.map(\.id), ["a", "b"])
        XCTAssertEqual(page.selected, ["b"])
        page.selected = []
        page.renew([.library], count: 50)
        await settle()
        XCTAssertEqual(engine.waiting, 3)
    }

    func testAQuietAskingThatFailsSaysNothingAndIsTriedAgainNextTime() async {
        let page = await filled()
        day = "2026-12-24"
        page.renew([.library], count: 50)
        await settle()
        await fail(1)
        XCTAssertNil(page.problem)
        XCTAssertEqual(page.picks.map(\.id), ["a", "b"])
        // Not at every visit: the service may be refusing us.
        page.renew([.library], count: 50)
        time += DiscoverPage.quietAfterFailure - 1
        page.renew([.library], count: 50)
        await settle()
        XCTAssertEqual(engine.waiting, 2)
        time += 1
        page.renew([.library], count: 50)
        await settle()
        XCTAssertEqual(engine.waiting, 3)
        // One that worked leaves nothing to wait out.
        await answer(2, ["c"])
        day = "2026-12-25"
        page.renew([.library], count: 50)
        await settle()
        XCTAssertEqual(engine.waiting, 4)
    }

    func testSongsAddedByShowMoreArentTakenAwayTheSameDay() async {
        let page = await filled(20)  // Home's row
        page.more()
        await settle()
        await answer(1, ["c"])
        page.renew([.library], count: 50)  // What's New opened
        await settle()
        XCTAssertEqual(engine.waiting, 2)
        XCTAssertEqual(page.picks.map(\.id), ["a", "b", "c"])
        day = "2026-12-24"
        page.renew([.library], count: 50)
        await settle()
        XCTAssertEqual(engine.asked.last?.count, 50)
    }

    func testAPageThatOnlySaysWhyItFailedIsAskedAgain() async {
        let page = await filled()
        page.again(different: true)
        await settle()
        await fail(1)
        XCTAssertEqual(page.problem, "No.")
        time += DiscoverPage.quietAfterFailure
        page.renew([.library], count: 50)
        await settle()
        await answer(2, ["c"])
        XCTAssertNil(page.problem)
        XCTAssertEqual(page.picks.map(\.id), ["c"])
    }

    func testWhatTheOwnerAsksForTakesOverFromAQuietAsking() async {
        let page = await filled()
        day = "2026-12-24"
        page.renew([.library], count: 50)
        await settle()
        page.find([.library], count: 10)
        await settle()
        XCTAssertEqual(engine.asked.map(\.count), [50, 50, 10])
        await answer(2, ["ten"])
        await answer(1, ["quiet"])
        XCTAssertEqual(page.picks.map(\.id), ["ten"])
    }

    func testShowMoreKeepsWhatIsHereAndDropsTheQuietAnswer() async {
        let page = await filled()
        day = "2026-12-24"
        page.renew([.library], count: 50)
        await settle()
        page.more()
        await settle()
        XCTAssertEqual(engine.asked.last?.exclude, ["a", "b"])
        await answer(1, ["quiet"])
        XCTAssertEqual(page.picks.map(\.id), ["a", "b"])
        XCTAssertTrue(page.loadingMore)
        await answer(2, ["c"])
        XCTAssertEqual(page.picks.map(\.id), ["a", "b", "c"])
        XCTAssertFalse(page.loadingMore)
    }

    func testNothingOnItsWayForTheLastProfileIsShown() async {
        let page = page()
        page.find([.library], count: 50)
        await settle()
        page.reset()
        XCTAssertFalse(page.working)
        page.find([.library], count: 50)
        await settle()
        XCTAssertEqual(engine.waiting, 2)
        await fail(0)
        XCTAssertNil(page.problem)
        XCTAssertTrue(page.working)
        await answer(1, ["theirs"])
        XCTAssertEqual(page.picks.map(\.id), ["theirs"])
    }

    func testASongNotWantedLeavesThePage() async {
        let page = await filled()
        page.selected = ["a", "b"]
        page.remove(["a"])
        XCTAssertEqual(page.picks.map(\.id), ["b"])
        XCTAssertEqual(page.selected, ["b"])
        let late = DiscoverAnswer(picks: [pick("a"), pick("c")], wanted: 2, radios: 1, note: "n", seeds: nil)
        XCTAssertEqual(late.without(["a"]).picks.map(\.id), ["c"])
        XCTAssertEqual(late.without(["a"]).note, "n")
    }

    // MARK: shown as they're found

    private func found(_ page: DiscoverPage, _ which: Int, _ ids: [String]) {
        page.progress(engine.asked[which].token, done: 1, of: 4, found: ids.map(pick))
    }

    func testSongsAreShownAsTheyreFoundAndTheAnswerPutsThemInOrder() async {
        let page = page()
        page.find([.library], count: 50)
        await settle()
        XCTAssertFalse(page.arriving)
        found(page, 0, ["b"])
        found(page, 0, ["b", "c"])
        XCTAssertTrue(page.arriving)
        XCTAssertTrue(page.working)
        XCTAssertEqual(page.picks.map(\.id), ["b", "c"])
        page.selected = ["b", "c"]
        await answer(0, ["a", "b"])
        XCTAssertFalse(page.arriving)
        XCTAssertEqual(page.picks.map(\.id), ["a", "b"])
        XCTAssertEqual(page.selected, ["b"])  // ticked meanwhile, and still here
    }

    func testTheFirstFoundTakeTheLastAskingsPlaceAndItsTicks() async {
        let page = await filled()
        page.selected = ["a"]
        page.find([.library], count: 50, different: true)
        await settle()
        page.progress(engine.asked[1].token, done: 1, of: 4)
        XCTAssertEqual(page.picks.map(\.id), ["a", "b"])  // nothing found yet
        XCTAssertFalse(page.arriving)
        found(page, 1, ["c"])
        XCTAssertEqual(page.picks.map(\.id), ["c"])
        XCTAssertEqual(page.selected, [])
    }

    func testWhatWasFoundStaysWhenTheAskingFailsPartWay() async {
        let page = page()
        page.find([.library], count: 50)
        await settle()
        found(page, 0, ["a"])
        await fail(0)
        XCTAssertEqual(page.picks.map(\.id), ["a"])
        XCTAssertFalse(page.working)
        XCTAssertFalse(page.arriving)
        XCTAssertNil(page.problem)
        XCTAssertEqual(page.problemWithMore, "No.")
        // It isn't all there is: come to again later, the page asks again.
        time += DiscoverPage.quietAfterFailure
        page.renew([.library], count: 50)
        await settle()
        XCTAssertEqual(engine.waiting, 2)
    }

    func testOnlyTheOwnersOwnNewestAskingShowsWhatItFinds() async {
        let page = await filled()
        found(page, 0, ["z"])  // it has ended
        day = "2026-12-24"
        page.renew([.library], count: 50)
        await settle()
        found(page, 1, ["y"])  // a quiet one
        XCTAssertEqual(page.picks.map(\.id), ["a", "b"])
        page.find([.library], count: 50, different: true)
        await settle()
        found(page, 1, ["y"])  // the quiet one again, which isn't the newest any more
        XCTAssertEqual(page.picks.map(\.id), ["a", "b"])
        XCTAssertFalse(page.arriving)
    }

    func testShowMoreAddsWhatItFindsAndKnowsItFoundSomething() async {
        let page = await filled()
        page.more()
        await settle()
        found(page, 1, ["a", "c"])
        XCTAssertEqual(page.picks.map(\.id), ["a", "b", "c"])
        await answer(1, ["c"])
        XCTAssertEqual(page.picks.map(\.id), ["a", "b", "c"])
        XCTAssertFalse(page.noMore)
        page.more()
        await settle()
        await answer(2, [])
        XCTAssertTrue(page.noMore)
    }

    func testTheSongsInAProgressNoteAreRead() {
        let song: [String: Any] = [
            "video_id": "v1", "title": "One", "artists": ["A"], "why": "a remix of yours", "hits": 1,
        ]
        XCTAssertEqual(DiscoverPick.found(in: ["done": 1, "picks": [song]]).map(\.videoId), ["v1"])
        XCTAssertEqual(DiscoverPick.found(in: ["done": 1]).count, 0)  // an engine from before
        XCTAssertEqual(DiscoverPick.found(in: ["picks": "?"]).count, 0)
    }
}
