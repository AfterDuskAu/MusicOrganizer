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

    // MARK: a library that won't open (2026-12-28)

    func testTheOtherProfilesAreTheWayOut() throws {
        var list = ProfileList(firstNamed: "D", libraryRoot: "/Volumes/Gone/Library")
        XCTAssertTrue(list.others.isEmpty)
        try list.add(name: "C", libraryRoot: "/Users/someone/Music/Music C") { "p_1" }
        try list.add(name: "Kids", libraryRoot: "/Users/someone/Music/Music Kids") { "p_2" }
        XCTAssertEqual(list.others.map(\.name), ["C", "Kids"])
        list.switchTo("p_1")
        XCTAssertEqual(list.others.map(\.name), ["D", "Kids"])
    }

    func testANewLibraryThatCouldntBeMadeIsMadeWhereTheNextFolderIs() throws {
        var list = ProfileList(firstNamed: "D", libraryRoot: "/Volumes/Music/Library")
        list.libraryOpened("/Volumes/Music/Library", for: Profile.firstId)
        XCTAssertFalse(list.isStillToBeMade)
        try list.add(name: "C", libraryRoot: "/Volumes/Gone/Music C") { "p_1" }
        list.switchTo("p_1")
        XCTAssertTrue(list.hasNeverOpened && list.isStillToBeMade)
        list.setCurrentLibrary("/Users/someone/Music/Music C", isNew: list.isStillToBeMade)
        XCTAssertTrue(list.current.isNew)  // so it's made there, not looked for
        list.libraryMade(for: "p_1")
        list.libraryOpened("/Users/someone/Music/Music C", for: "p_1")
        XCTAssertFalse(list.hasNeverOpened || list.isStillToBeMade)
        list.setCurrentLibrary("/Users/someone/Desktop", isNew: list.isStillToBeMade)
        XCTAssertFalse(list.current.isNew)  // it has one: another folder is only opened
    }

    /// Another profile opened while the first one's library was being made was given its folder.
    func testALibraryMadeGoesToTheProfileItWasMadeFor() throws {
        var list = ProfileList(firstNamed: "D", libraryRoot: "/Users/someone/D")
        try list.add(name: "C", libraryRoot: "/Volumes/Gone/Music C") { "p_1" }
        XCTAssertTrue(
            list.libraryMade(at: "/Users/someone/Music/Music C", for: "p_1", insteadOf: "/Volumes/Gone/Music C"))
        XCTAssertEqual(list.current.libraryRoot, "/Users/someone/D")
        list.switchTo("p_1")
        XCTAssertEqual(list.current.libraryRoot, "/Users/someone/Music/Music C")
        XCTAssertFalse(list.current.isNew)
        // Another folder was chosen for it while it was being made: that one stays.
        XCTAssertFalse(list.libraryMade(at: "/Users/someone/Music/Music C 2", for: "p_1", insteadOf: nil))
        XCTAssertEqual(list.current.libraryRoot, "/Users/someone/Music/Music C")
    }

    func testWhereANewLibraryGoes() throws {
        var list = ProfileList(firstNamed: "D", libraryRoot: nil)
        XCTAssertEqual(list.newLibraryRoots(in: "/M").prefix(2), ["/M/Bear Media", "/M/Bear Media 2"])
        try list.add(name: "Kids/2", libraryRoot: "/M/Music D") { "p_1" }
        // Its own name, and never the other's folder.
        XCTAssertEqual(list.newLibraryRoots(in: "/M").first, "/M/Music D 2")
        list.switchTo("p_1")
        XCTAssertEqual(list.newLibraryRoots(in: "/M").first, "/M/Music Kids2")
    }

    func testAFolderThatIsntALibraryIsSaidWithoutACommand() {
        let engine = "/Users/someone/Desktop/Songs isn't a Bear Media library. Create one with "
            + "`musicorg init <folder>`, or pass the right folder with --library."
        XCTAssertTrue(LibraryTrouble.isNotALibrary(engine))
        let words = LibraryTrouble.words(engine)
        XCTAssertTrue(words.hasPrefix("“Songs” isn't a Bear Media library."))
        XCTAssertFalse(words.contains("`") || words.contains("--") || words.contains("musicorg"))
        let other = "The library folder /Volumes/X doesn't exist."
        XCTAssertFalse(LibraryTrouble.isNotALibrary(other))
        XCTAssertEqual(LibraryTrouble.words(other), other)
    }
}
