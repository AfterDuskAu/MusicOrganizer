import AppKit
import MediaPlayer
import MusicOrganizerKit
import Observation

/// The keyboard's media keys and Control Centre's Now Playing. This one place decides whose
/// they are (2026-12-23): the film's while one is open, and the music's otherwise. Until then
/// they were the music player's alone, so Play during a film started a paused song over it.
@MainActor
final class NowPlayingCentre {
    private weak var model: AppModel?
    /// The song's, as the player said last: shown again when a film is shut.
    private var song: NowPlaying?
    private var cover: (id: String, image: MPMediaItemArtwork)?
    /// What macOS was told last, and when.
    private var told: (now: NowPlaying, at: Date)?
    /// While a film is open: looks once a second whether macOS has to be told anything.
    private var filmWatch: Timer?

    init(model: AppModel) {
        self.model = model
        takeKeys()
        followFilm()
    }

    /// The music player's song, or nil with nothing in it; `picture` once its cover is read.
    func songIs(_ now: NowPlaying?, picture: NSImage?) {
        song = now
        if let now, let picture {
            cover = (now.id, MPMediaItemArtwork(boundsSize: picture.size) { _ in picture })
        }
        if film == nil { tell(song) }
    }

    // MARK: the film

    /// The film that's open, as Now Playing shows it. One from the Finder kept apart, or from
    /// Videos → 18+, isn't named there: nothing of those is shown outside its own page.
    private var film: NowPlaying? {
        guard let model, let title = model.film.title else { return nil }
        let film = model.film
        return NowPlaying(
            id: "film", title: model.filmApart ? "Bear Media" : title, length: film.duration,
            place: film.time,
            playing: !film.paused && !film.buffering && film.duration > 0 && film.problem == nil,
            speed: film.speed)
    }

    /// Told each time a film opens, shuts, or is paused, and then again the next time.
    private func followFilm() {
        withObservationTracking {
            _ = model?.film.title
            _ = model?.film.paused
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.filmChanged()
                self?.followFilm()
            }
        }
    }

    private func filmChanged() {
        guard let film else {
            filmWatch?.invalidate()
            filmWatch = nil
            tell(song)
            return
        }
        tell(film)
        guard filmWatch == nil else { return }
        let watch = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookAtFilm() }
        }
        watch.tolerance = 0.2
        RunLoop.main.add(watch, forMode: .common)
        filmWatch = watch
    }

    private func lookAtFilm() {
        guard let film else { return }
        if let told, !told.now.isOutOfDate(by: film, after: Date().timeIntervalSince(told.at)) { return }
        tell(film)
    }

    // MARK: macOS

    private func tell(_ now: NowPlaying?) {
        let center = MPNowPlayingInfoCenter.default()
        guard let now else {
            told = nil
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        told = (now, Date())
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: now.title,
            MPMediaItemPropertyPlaybackDuration: now.length,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: now.place,
            MPNowPlayingInfoPropertyPlaybackRate: now.playing ? now.speed : 0.0,
        ]
        if let artist = now.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = now.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let cover, cover.id == now.id { info[MPMediaItemPropertyArtwork] = cover.image }
        center.nowPlayingInfo = info
        center.playbackState = now.playing ? .playing : .paused
    }

    private func takeKeys() {
        let commands = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ press: @escaping (MPRemoteCommandEvent) -> MediaPress?) {
            command.addTarget { [weak self] event in
                guard let press = press(event) else { return .commandFailed }
                MainActor.assumeIsolated { self?.model?.press(press) }
                return .success
            }
        }
        on(commands.playCommand) { _ in .play }
        on(commands.pauseCommand) { _ in .pause }
        on(commands.togglePlayPauseCommand) { _ in .toggle }
        on(commands.nextTrackCommand) { _ in .next }
        on(commands.previousTrackCommand) { _ in .previous }
        on(commands.changePlaybackPositionCommand) {
            ($0 as? MPChangePlaybackPositionCommandEvent).map { .place($0.positionTime) }
        }
    }
}
