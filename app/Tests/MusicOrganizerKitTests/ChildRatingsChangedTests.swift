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
