import XCTest

@testable import MusicOrganizerKit

/// The films on paired video apps, offered on the Mac (2026-11-10).
final class DeviceFilmsTests: XCTestCase {
    func testTheEnginesAnswerIsRead() throws {
        let said = #"""
            {"devices": [{"device": "d1", "profile": "default", "kind": "Android TV", "at": "2026-11-10T08:00:00Z",
              "films": [
                {"id": "dl-1", "kind": "movie", "title": "Heart of the Beast", "year": "2026", "show": "",
                 "season": null, "episode": null, "type": "mkv", "size": 4000000000,
                 "poster": "https://pictures.example/1.jpg", "item": "tt1", "here": false, "wanted": true,
                 "arriving": 0.25},
                {"id": "dl-2", "kind": "series", "title": "Pilot", "year": null, "show": "A Show",
                 "season": 1, "episode": 2, "type": "mp4", "size": 900, "here": true, "wanted": false}
              ]}]}
            """#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let found = try decoder.decode(DeviceFilms.self, from: Data(said.utf8))
        let (film, episode) = (found.devices[0].films[0], found.devices[0].films[1])
        XCTAssertEqual(film.name, "Heart of the Beast (2026)")
        XCTAssertEqual(film.card.id, "tt1")
        XCTAssertEqual(film.card.poster, "https://pictures.example/1.jpg")
        XCTAssertEqual(film.arriving, 0.25)
        XCTAssertEqual(episode.name, "A Show · S1 E2 · Pilot")
        XCTAssertEqual(episode.card.type, "series")
        // Only what isn't here is offered.
        XCTAssertEqual(found.waiting.map(\.kind), ["Android TV"])
        XCTAssertEqual(found.waiting.first?.films.map(\.film.id), ["dl-1"])
        XCTAssertEqual(found.waitingCount, 1)
    }

    func testAFilmIsOfferedOnceHoweverManyAccountsOfTheDeviceSaidIt() {
        let film = DeviceFilms.Film(id: "dl-1", title: "A Film", year: "2021", size: 10)
        let asked = DeviceFilms.Film(id: "dl-1", title: "A Film", year: "2021", size: 10, wanted: true)
        let other = DeviceFilms.Film(id: "dl-9", title: "Another", size: 10)
        let gone = DeviceFilms.Film(id: "dl-0", title: "Deleted There", size: 10)
        let found = DeviceFilms(devices: [
            .init(device: "tv-d", profile: "default", kind: "Android TV", at: "2026-11-09T08:00:00Z", films: [asked, gone]),
            .init(device: "tv-c", profile: "p_c", kind: "Android TV", at: "2026-11-10T08:00:00Z", films: [film, other]),
            .init(device: "ipad", profile: "default", kind: "iPad", at: "2026-11-10T09:00:00Z", films: [film]),
        ])
        let waiting = found.waiting
        XCTAssertEqual(waiting.map(\.kind), ["Android TV", "iPad"])
        // The list said last is what the device has: not the film an older list named.
        let tv = waiting[0].films
        XCTAssertEqual(tv.map(\.film.id), ["dl-1", "dl-9"])
        // Asked for under another of its accounts: shown as asked for, and each is asked.
        XCTAssertTrue(tv[0].film.wanted)
        XCTAssertEqual(tv[0].from.map(\.device), ["tv-d", "tv-c"])
        XCTAssertEqual(found.waitingCount, 3)
        XCTAssertEqual(DeviceFilms().waitingCount, 0)
    }

    /// 2026-12-29: one that stopped coming said "Arriving 43%" for two days.
    func testAFilmThatStoppedComingWaitsForItsDevice() throws {
        func film(_ arriving: Double?, stopped: Bool? = nil, wanted: Bool = false) -> DeviceFilms.Film {
            DeviceFilms.Film(id: "dl-1", title: "A Film", size: 10, wanted: wanted, arriving: arriving, stopped: stopped)
        }
        XCTAssertEqual(film(0.43).standing, .arriving(0.43))
        XCTAssertEqual(film(0.43, stopped: true).standing, .waiting(0.43))
        XCTAssertEqual(film(nil, wanted: true).standing, .waiting(nil))
        XCTAssertEqual(film(nil).standing, .offered)
        XCTAssertEqual(DeviceFilms.Film.percent(0.439), "43%")
        XCTAssertEqual(DeviceFilms.Film.percent(1), "99%")  // all here, and being put in the folder
        // As the engine says it.
        let decoder = JSONDecoder()
        let said = #"{"id":"dl-1","kind":"movie","title":"A Film","type":"mkv","size":10,"here":false,"wanted":true,"arriving":0.5,"stopped":true}"#
        XCTAssertEqual(try decoder.decode(DeviceFilms.Film.self, from: Data(said.utf8)).standing, .waiting(0.5))
        // Under two accounts: the one that's arriving now is what shows, else what stopped part way.
        func shown(_ films: [DeviceFilms.Film]) -> DeviceFilms.Film.Standing? {
            let devices = films.enumerated().map { at, film in
                DeviceFilms.Device(
                    device: "d\(at)", profile: "p\(at)", kind: "iPad", at: "2026-12-2\(at)T08:00:00Z", films: [film])
            }
            return DeviceFilms(devices: devices).waiting.first?.films.first?.film.standing
        }
        XCTAssertEqual(shown([film(0.4, stopped: true), film(0.6)]), .arriving(0.6))
        XCTAssertEqual(shown([film(nil, wanted: true), film(0.4, stopped: true)]), .waiting(0.4))
    }

    /// 2026-12-29: one kept while another page showed wasn't among the films here till the page was opened.
    func testOneAskedForOrArrivingIsLookedForWhicheverPageShows() {
        func said(_ film: DeviceFilms.Film) -> Bool {
            DeviceFilms(devices: [.init(device: "d", profile: "p", kind: "iPad", films: [film])]).isAwaited
        }
        XCTAssertFalse(DeviceFilms().isAwaited)
        XCTAssertFalse(said(.init(id: "1", title: "A Film", size: 10)))
        XCTAssertTrue(said(.init(id: "1", title: "A Film", size: 10, wanted: true)))
        XCTAssertTrue(said(.init(id: "1", title: "A Film", size: 10, arriving: 0.1)))
        XCTAssertFalse(said(.init(id: "1", title: "A Film", size: 10, here: true, wanted: true)))
    }

    /// 2026-12-28: two televisions in one profile hid each other's films, by which had spoken last.
    func testTwoDevicesOfAKindBothOfferTheirs() {
        func film(_ id: String) -> DeviceFilms.Film { DeviceFilms.Film(id: id, title: id, size: 10) }
        func tv(_ device: String, _ profile: String, _ at: String, _ ids: [String]) -> DeviceFilms.Device {
            .init(device: device, profile: profile, kind: "Android TV", at: at, films: ids.map(film))
        }
        // The one that spoke last has none; the other's older list under another account names a film
        // since deleted there.
        let devices = [
            tv("den", "d", "2026-12-28T03:20:00Z", []), tv("lounge", "d", "2026-12-23T12:00:00Z", ["a", "b"]),
            tv("lounge-c", "c", "2026-12-07T01:00:00Z", ["a", "b", "gone"]),
        ]
        XCTAssertEqual(DeviceFilms(devices: devices).waiting.map { $0.films.map(\.film.id) }, [["a", "b"]])
        // Both have some.
        let both = devices + [tv("den-c", "c", "2026-12-28T03:30:00Z", ["z"])]
        XCTAssertEqual(DeviceFilms(devices: both).waiting.map { $0.films.map(\.film.id) }, [["z", "a", "b"]])
        // Both have the same film: the rest of the other's stay.
        let shared = [tv("den", "d", "2026-12-28T03:20:00Z", ["a"]), devices[1], devices[2]]
        let offered = DeviceFilms(devices: shared).waiting
        XCTAssertEqual(offered.map { $0.films.map(\.film.id) }, [["a", "b"]])
        XCTAssertEqual(offered[0].films[0].from.map(\.device), ["den", "lounge", "lounge-c"])
        // One device, two accounts: only what it said last, as before.
        let one = DeviceFilms(devices: [devices[0], devices[2]])
        XCTAssertEqual(one.waiting.count, 0)
    }
}
