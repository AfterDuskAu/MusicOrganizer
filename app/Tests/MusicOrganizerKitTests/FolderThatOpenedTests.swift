import XCTest

@testable import MusicOrganizerKit

/// A wrong folder chosen for a library (2026-12-24): the one that opened before it is kept, and offered
/// again; and two ways of writing a folder are one folder.
final class FolderThatOpenedTests: XCTestCase {
    func testTheFolderThatOpenedIsOfferedWhenAnotherIsChosen() throws {
        var list = ProfileList(firstNamed: "D", libraryRoot: "/Volumes/Music/Library")
        XCTAssertNil(list.folderThatOpened)  // none has opened yet
        XCTAssertTrue(list.libraryOpened("/Volumes/Music/Library", for: Profile.firstId))
        XCTAssertFalse(list.libraryOpened("/Volumes/Music/Library", for: Profile.firstId))  // no news: not saved again
        XCTAssertNil(list.folderThatOpened)  // it's the one that's open

        list.setCurrentLibrary("/Users/someone/Desktop")
        XCTAssertEqual(list.folderThatOpened, "/Volumes/Music/Library")
        // Still known the next time the app starts.
        let kept = try XCTUnwrap(ProfileList.read(JSONEncoder().encode(list)))
        XCTAssertEqual(kept.folderThatOpened, "/Volumes/Music/Library")

        // Back to it: nothing more to offer. The same folder written another way isn't another.
        list.setCurrentLibrary("/Volumes/Music/Library")
        XCTAssertNil(list.folderThatOpened)
        list.setCurrentLibrary("/volumes/music/library/")
        XCTAssertNil(list.folderThatOpened)

        // A new one that opens is the one to go back to from then on.
        list.setCurrentLibrary("/Volumes/Music/Other")
        XCTAssertTrue(list.libraryOpened("/Volumes/Music/Other", for: Profile.firstId))
        list.setCurrentLibrary("/tmp/x")
        XCTAssertEqual(list.folderThatOpened, "/Volumes/Music/Other")
    }

    func testOnlyTheProfilesOwnFolderIsRemembered() throws {
        var list = ProfileList(firstNamed: "D", libraryRoot: "/Volumes/Music/Library")
        // One the app was started with, for a check; and a profile that's gone.
        XCTAssertFalse(list.libraryOpened("/tmp/scratch", for: Profile.firstId))
        XCTAssertFalse(list.libraryOpened("/Volumes/Music/Library", for: "p_gone"))
        XCTAssertNil(list.current.openedRoot)

        // Another profile has the folder by now: it isn't offered.
        list.libraryOpened("/Volumes/Music/Library", for: Profile.firstId)
        list.setCurrentLibrary("/Volumes/Music/Other")
        try list.add(name: "C", libraryRoot: "/Volumes/Music/Library") { "p_1" }
        XCTAssertNil(list.folderThatOpened)
    }

    func testAnotherProfilesFolderIsKnownHoweverItsWritten() throws {
        var list = ProfileList(firstNamed: "D", libraryRoot: "/Volumes/Music/Library")
        try list.add(name: "C", libraryRoot: "/Users/someone/Music/Music C") { "p_1" }
        XCTAssertEqual(list.owner(of: "/users/someone/music/Music C/", besides: Profile.firstId)?.name, "C")
        XCTAssertNil(list.owner(of: "/Volumes/Music/Library/", besides: Profile.firstId))  // its own
        XCTAssertEqual(list.owner(of: "/Volumes/Music/Library/")?.name, "D")
        XCTAssertNil(list.owner(of: "/Users/someone/Music"))
    }
}
