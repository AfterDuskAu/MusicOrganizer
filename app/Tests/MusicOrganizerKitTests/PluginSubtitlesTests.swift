import XCTest

@testable import MusicOrganizerKit

/// Subtitles from the owner's plugins (2026-12-24): when they're asked for, and when one shows by itself.
final class PluginSubtitlesTests: XCTestCase {
    private func sound(_ language: String?, selected: Bool = true) -> FilmTrack {
        FilmTrack(id: 1, kind: .sound, title: nil, language: language, selected: selected)
    }

    private func subtitles(_ language: String?, selected: Bool = false) -> FilmTrack {
        FilmTrack(id: 1, kind: .subtitles, title: nil, language: language, selected: selected)
    }

    func testAskedOnlyForATitleWithNoneInTheStandardLanguage() {
        func asked(_ tracks: [FilmTrack], _ language: String = "en", id: String? = "tt1", apart: Bool = false) -> Bool {
            PluginSubtitles.areAsked(tracks, language: language, id: id, apart: apart)
        }
        XCTAssertTrue(asked([sound("eng")]))
        XCTAssertTrue(asked([sound("eng"), subtitles("tur"), subtitles(nil)]))
        for own in ["en", "eng", "ENG", "en-US"] { XCTAssertFalse(asked([sound("eng"), subtitles(own)]), own) }
        XCTAssertFalse(asked([], FilmLanguage.filmsOwn))  // "Each film's own"
        XCTAssertFalse(asked([], id: nil))  // a file nothing knows the title of
        XCTAssertFalse(asked([], apart: true))  // nothing is told of a film from the Finder kept apart
        XCTAssertTrue(asked([subtitles("eng")], "fr"))
    }

    func testOneShowsByItselfOnlyWhenTheSoundIsInAnotherLanguage() {
        XCTAssertTrue(PluginSubtitles.showsByItself([sound("jpn")], language: "en"))
        XCTAssertFalse(PluginSubtitles.showsByItself([sound("eng")], language: "en"))
        XCTAssertFalse(PluginSubtitles.showsByItself([sound("en-GB")], language: "en"))
        for unsaid in [nil, "", "und", "mul"] {
            XCTAssertFalse(PluginSubtitles.showsByItself([sound(unsaid)], language: "en"))
        }
        XCTAssertFalse(PluginSubtitles.showsByItself([], language: "en"))
        // The one that's playing counts, not another the film has.
        XCTAssertFalse(
            PluginSubtitles.showsByItself([sound("jpn", selected: false), sound("eng")], language: "en"))
        // The owner has put others on.
        XCTAssertFalse(
            PluginSubtitles.showsByItself([sound("jpn"), subtitles("fre", selected: true)], language: "en"))
    }

    func testTheyAreNamedByTheirPlugin() {
        let found = ["Mine", "Other", "Mine", "Fourth"].enumerated().map {
            PluginSubtitles.Found(addonId: "\($0)", addon: $1, url: "https://files.example/\($0)")
        }
        let choices = PluginSubtitles.choices(found, language: "en")
        XCTAssertEqual(choices.map(\.title), ["Mine", "Other", "Mine 2"])
        XCTAssertTrue(choices[0].label.hasSuffix(" · Mine"))
        XCTAssertEqual(PluginSubtitles.failed(choices[2]), "The subtitles from Mine 2 couldn't be used.")
    }

    func testTheEngineIsToldEveryNameOfTheLanguage() {
        XCTAssertEqual(PluginSubtitles.names(of: "de"), ["de", "deu", "ger", "German"])
    }

    func testTheEnginesAnswerIsRead() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let answer = try decoder.decode(PluginSubtitles.Answer.self, from: Data(
            #"{"subtitles": [{"addon_id": "a", "addon": "Mine", "url": "https://files.example/a"}], "problems": []}"#.utf8))
        XCTAssertEqual(answer.subtitles.first?.addonId, "a")
        let words = try decoder.decode(
            PluginSubtitles.Words.self, from: Data(#"{"text": "1\n00:00", "form": "srt"}"#.utf8))
        XCTAssertEqual(PluginSubtitles.address(words.text), "memory://1\n00:00")
    }
}
