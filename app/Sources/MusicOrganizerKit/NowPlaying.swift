import Foundation

/// A press of the keyboard's media keys, a headset's button, Control Centre's Now Playing or
/// the Controls menu (2026-12-23). They work the film while one is open and the music
/// otherwise, as the space bar does (`AppModel.press`).
public enum MediaPress: Equatable, Sendable {
    case play, pause, toggle, next, previous
    /// Control Centre's bar, dragged to so many seconds in.
    case place(Double)

    /// Whether this press starts or stops what's playing: Play when it's playing already
    /// changes nothing.
    public func startsOrStops(playing: Bool) -> Bool {
        switch self {
        case .toggle: true
        case .play: !playing
        case .pause: playing
        case .next, .previous, .place: false
        }
    }
}

/// What macOS's Now Playing is told: the song's, or the film's while one is open.
public struct NowPlaying: Equatable, Sendable {
    /// Which song or film it is (a song's path), whatever it's called.
    public var id: String
    public var title: String
    public var artist: String?
    public var album: String?
    public var length: Double
    public var place: Double
    public var playing: Bool
    /// How fast it plays: a film's own speed.
    public var speed: Double

    public init(
        id: String, title: String, artist: String? = nil, album: String? = nil, length: Double,
        place: Double, playing: Bool, speed: Double = 1
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.length = length
        self.place = place
        self.playing = playing
        self.speed = speed
    }

    /// Whether macOS has to be told again: it was told this `seconds` ago, and `now` is how it
    /// is. macOS moves the place on by itself while something plays, so a film that's simply
    /// playing on is told once; a pause, a jump, a wait for more of the film, or a length that
    /// has come is told again.
    public func isOutOfDate(by now: NowPlaying, after seconds: Double) -> Bool {
        var same = now
        (same.place, same.length) = (place, length)
        guard same == self, abs(now.length - length) < 1 else { return true }
        return abs(now.place - (place + (playing ? seconds * speed : 0))) > 1.5
    }
}
