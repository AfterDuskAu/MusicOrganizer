import XCTest

@testable import MusicOrganizerKit

/// A child's mark and ratings set on the Mac apply on the paired devices too (the owner's yes,
/// 2026-12-23): the Mac notes when they were last changed and gives it with the profiles.
final class ChildRatingsChangedTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func list() throws -> ProfileList {
        var list = ProfileList(firstNamed: "D", libraryRoot: "/Music/D")
        _ = try list.add(name: "Kid", libraryRoot: "/Music/Kid", newId: { "pr-kid" }, now: start)
        return list
    }

    func testEachChangeOfTheMarkOrTheRatingsIsNotedWithItsTime() throws {
        var profiles = try list()
        XCTAssertNil(profiles.profile("pr-kid")?.ratingsChanged, "not changed since")
        profiles.setChild("pr-kid", true, now: start.addingTimeInterval(10))
        XCTAssertEqual(profiles.profile("pr-kid")?.ratingsChanged, start.addingTimeInterval(10))
        profiles.setRating("pr-kid", "PG", allowed: true, now: start.addingTimeInterval(20))
        XCTAssertEqual(profiles.profile("pr-kid")?.ratingsChanged, start.addingTimeInterval(20))
        profiles.allowAnyRating("pr-kid", now: start.addingTimeInterval(30))
        XCTAssertEqual(profiles.profile("pr-kid")?.ratingsChanged, start.addingTimeInterval(30))
    }

    /// 2026-12-24: made with the child's switch on, it's kept to what was ticked as it was made (G
    /// and PG unless changed); nothing ticked is any rating, and so is a grown-up's.
    func testAProfileMadeAsAChildsIsKeptToTheRatingsTicked() throws {
        var profiles = try list()
        func made(_ id: String, isChild: Bool, _ ratings: Set<String>) throws -> Profile {
            try profiles.add(
                name: id, libraryRoot: "/Music/\(id)", isChild: isChild, ratings: ratings, newId: { id }, now: start)
        }
        let kept = try made("one", isChild: true, Set(ChildsProfile.standardRatings))
        XCTAssertEqual(kept.allowedRatings, ["G", "PG"])
        XCTAssertEqual(profiles.profile("one")?.ratingsKept, ["G", "PG"])
        XCTAssertEqual(try made("two", isChild: true, ["PG", "G", "M", "nonsense"]).allowedRatings, ["G", "PG", "M"])
        XCTAssertNil(try made("three", isChild: true, []).allowedRatings)
        XCTAssertNil(try made("four", isChild: false, ["G"]).allowedRatings)
    }

    func testVideoFinderIsInAChildsProfileOnlyWhenItsLetIn() throws {
        var profiles = try list()
        XCTAssertEqual(profiles.profile("pr-kid")?.showsVideos, true, "nobody's a child")
        profiles.setChild("pr-kid", true, now: start)
        XCTAssertEqual(profiles.profile("pr-kid")?.showsVideos, false)
        for row in ["videoFinder", "channels"] {
            XCTAssertFalse(SidebarRows.offered(row, isChild: true), row)
            XCTAssertTrue(SidebarRows.offered(row, isChild: true, videos: true), row)
            XCTAssertTrue(SidebarRows.offered(row, isChild: false), row)
        }
        profiles.setAllowsVideos("pr-kid", true)
        XCTAssertEqual(profiles.profile("pr-kid")?.showsVideos, true)
        // It's kept with the profiles, and one saved before the switch reads as not let in.
        let saved = try JSONEncoder().encode(profiles.profiles)
        XCTAssertEqual(try JSONDecoder().decode([Profile].self, from: saved).last?.allowsVideos, true)
        let old = Data(#"{"id":"a","name":"Kid","isChild":true}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(Profile.self, from: old).showsVideos, false)
    }

    func testWhatChangesNothingIsntNoted() throws {
        var profiles = try list()
        profiles.setChild("pr-kid", false, now: start.addingTimeInterval(10))  // it isn't a child's
        profiles.allowAnyRating("pr-kid", now: start.addingTimeInterval(20))  // it has no ratings
        XCTAssertNil(profiles.profile("pr-kid")?.ratingsChanged)
        profiles.setChild("pr-kid", true, now: start.addingTimeInterval(30))
        profiles.setRating("pr-kid", "G", allowed: true, now: start.addingTimeInterval(40))
        profiles.setRating("pr-kid", "G", allowed: true, now: start.addingTimeInterval(50))  // already
        XCTAssertEqual(profiles.profile("pr-kid")?.ratingsChanged, start.addingTimeInterval(40))
    }

    func testAProfileMadeAsAChildsIsAChange() throws {
        var profiles = try list()
        let made = try profiles.add(
            name: "Small", libraryRoot: "/Music/Small", isChild: true, newId: { "pr-small" }, now: start)
        XCTAssertEqual(made.ratingsChanged, start)
    }

    func testTheEngineIsGivenWhenItChangedAndItsKeptWithTheProfiles() throws {
        var profiles = try list()
        profiles.setChild("pr-kid", true, now: start)
        profiles.setRating("pr-kid", "M", allowed: true, now: start)
        let told = DeviceSetup.profiles(profiles)
        let kid = try XCTUnwrap(told.first { $0["id"] as? String == "pr-kid" })
        XCTAssertEqual(kid["changed"] as? String, WatchSync.stamp(start))
        XCTAssertEqual(kid["ratings"] as? [String], ["M"])
        XCTAssertNil(told.first { $0["id"] as? String == Profile.firstId }?["changed"])
        // Kept with the profile list, and a list from before reads with none.
        let data = try JSONEncoder().encode(profiles.profiles)
        let read = try JSONDecoder().decode([Profile].self, from: data)
        XCTAssertEqual(read.first { $0.id == "pr-kid" }?.ratingsChanged, start)
        let before = Data(#"[{"id":"default","name":"D","isNew":false,"isChild":true,"allowsExplicit":false}]"#.utf8)
        XCTAssertNil(try JSONDecoder().decode([Profile].self, from: before).first?.ratingsChanged)
    }
}
