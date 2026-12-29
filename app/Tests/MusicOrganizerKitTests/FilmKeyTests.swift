import XCTest

@testable import MusicOrganizerKit

/// The film player's Esc, F, M and S (the owner's yes, 2026-12-23).
final class FilmKeyTests: XCTestCase {
    func testEscFMAndSAreTheFilmPlayers() {
        XCTAssertEqual(FilmKey(keyCode: 53), .escape)
        XCTAssertEqual(FilmKey(keyCode: 3), .fullScreen)
        XCTAssertEqual(FilmKey(keyCode: 46), .silence)
        XCTAssertEqual(FilmKey(keyCode: 1), .subtitles)
        XCTAssertNil(FilmKey(keyCode: 49))  // the space bar is PlayerKey's
        XCTAssertNil(FilmKey(keyCode: 0))  // A
    }

    func testTakenOnlyInTheFilmsWindowWithNothingHeldAndNothingBeingTyped() {
        var place = FilmKey.Place()
        XCTAssertFalse(FilmKey.isTaken(at: place), "no film open in this window")
        place.inFilmWindow = true
        XCTAssertTrue(FilmKey.isTaken(at: place))
        var typing = place
        typing.typing = true
        XCTAssertFalse(FilmKey.isTaken(at: typing), "an S typed in a field is an S")
        var held = place
        held.held = true
        XCTAssertFalse(FilmKey.isTaken(at: held), "⌘F, ⌥M and ⌃S are something else's")
        var sheet = place
        sheet.elsewhere = true
        XCTAssertFalse(FilmKey.isTaken(at: sheet), "a sheet's Esc is its own")
    }

    func testEscLeavesFullScreenFirstAndShutsOnlyAPlayerThatIsntFull() {
        XCTAssertEqual(FilmKey.escape(fullScreen: true), .leaveFullScreen)
        XCTAssertEqual(FilmKey.escape(fullScreen: false), .shut)
    }

    private func track(_ id: Int, _ language: String?, selected: Bool = false) -> FilmTrack {
        FilmTrack(id: id, kind: .subtitles, title: nil, language: language, selected: selected)
    }

    func testSPutsOnTheStandardLanguagesSubtitlesElseTheFirst() {
        let sound = FilmTrack(id: 1, kind: .sound, title: nil, language: "tur", selected: true)
        let tracks = [sound, track(1, "tur"), track(2, "ger"), track(3, "eng")]
        XCTAssertEqual(FilmKey.subtitles(tracks, language: "en"), .on(track(3, "eng")))
        XCTAssertEqual(FilmKey.subtitles(tracks, language: "de"), .on(track(2, "ger")))
        // None in the standard language, or each film's own: the first.
        XCTAssertEqual(FilmKey.subtitles(tracks, language: "fr"), .on(track(1, "tur")))
        XCTAssertEqual(FilmKey.subtitles(tracks, language: FilmLanguage.filmsOwn), .on(track(1, "tur")))
    }

    /// 2026-12-29: "en-US" wasn't taken for English, so S put on the first language in the file.
    func testAnAmericanTrackIsEnglishToo() {
        XCTAssertEqual(FilmKey.subtitles([track(1, "tur"), track(2, "en-US")], language: "en"), .on(track(2, "en-US")))
    }

    func testSTakesShowingSubtitlesOffAndDoesNothingForAFilmWithNone() {
        let showing = [track(1, "eng"), track(2, "fre", selected: true)]
        XCTAssertEqual(FilmKey.subtitles(showing, language: "en"), .off)
        let sound = FilmTrack(id: 1, kind: .sound, title: nil, language: "eng", selected: true)
        XCTAssertEqual(FilmKey.subtitles([sound], language: "en"), .none)
    }
}
