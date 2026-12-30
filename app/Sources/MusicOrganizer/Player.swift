import AVFoundation
import AppKit
import MusicOrganizerKit
import Observation

/// The position in the song. Its own object, so only the scrubber redraws as it moves.
@MainActor
@Observable
final class PlaybackClock {
    var time: Double = 0
    var duration: Double = 0
}

/// The video on screen: which one, and which size of its picture.
struct ShowingVideo: Equatable {
    let source: SongVideo
    let quality: SongVideo.Quality
    /// It's as long as the song, so the song's timed lyrics fit it too.
    let keepsTime: Bool

    func placeInSong(at place: Double, songLength: Double?) -> Double {
        source.placeInSong(at: place, keepsTime: keepsTime, songLength: songLength)
    }
}

/// Plays the library's files, and songs and their videos straight from YouTube. It opens
/// the library's files for reading and never changes them, and it saves nothing.
@MainActor
@Observable
final class Player {
    private(set) var queue = PlayQueue() {
        didSet { onQueueChange?() }
    }
    /// The queue changed, or the song was paused: what's kept of them for the next time the
    /// app is opened is out of date.
    @ObservationIgnored var onQueueChange: (() -> Void)?
    /// The song is as it was left when the app was closed (`putBack`), and hasn't been played
    /// since: nothing of it is open yet.
    private(set) var isPutBack = false
    private(set) var current: Track? {
        // Another song (or none) has taken over: the time the one before was heard is told.
        didSet { if oldValue != current { tellListened(of: oldValue) } }
    }
    /// How many times the owner has asked for something to be played (a click on a song,
    /// a video, Play on a list). A song that follows on by itself doesn't count.
    private(set) var playsAsked = 0
    private(set) var isPlaying = false
    /// A film's trailer, playing over the songs lined up: they're left as they are in `queue`,
    /// and come back when it's over (`endTrailer`).
    private(set) var trailer: TrailerTurn?
    /// Waiting for YouTube to say where the song can be played from.
    private(set) var isFetching = false {
        didSet { if !isFetching { stillLooking = nil } }
    }
    /// While a song is looked for: whether it plays once it's found. Pause, pressed meanwhile,
    /// says it doesn't (2026-12-23; until then Pause did nothing until the song had begun).
    private(set) var playsWhenFound = true
    /// Playing, or about to: what Pause would stop.
    var isGoing: Bool { isFetching ? playsWhenFound : isPlaying }
    /// Said under the player once a song has been looked for a while (`StillLooking`):
    /// on a busy Mac it can take half a minute, and is slow, not failed.
    private(set) var stillLooking: String?
    /// The song has stopped to wait for more of itself to arrive.
    private(set) var isBuffering = false
    var problem: String?
    /// (An unseen copy starts silent: `FilmPlayer.volume`.)
    var volume: Float = Snapshot.isOn ? 0 : UserDefaults.standard.object(forKey: "volume") as? Float ?? 1 {
        didSet {
            audio.volume = volume
            UserDefaults.standard.set(volume, forKey: "volume")
        }
    }
    let clock = PlaybackClock()

    /// Show the song's official video in place of its cover: its sound then comes from the
    /// video, not the library's file. Pressed on the player's own page, and only for as long
    /// as that page is open (the owner, 2026-12-21: "only play the downloaded version in
    /// music, unless they open the full video player and press video"): a song started from
    /// anywhere else plays the owner's own copy, and the switch is back at Song.
    private(set) var videoOn = false
    /// The player's own page, or its picture on the whole screen, is what's showing.
    @ObservationIgnored var playerPageOpen: () -> Bool = { false }
    /// The video that's playing, when there is one.
    private(set) var video: ShowingVideo? {
        didSet {
            // A different video (or none): not a different size of the same one.
            if oldValue?.source.videoId != video?.source.videoId { onVideoChange?(video) }
        }
    }
    /// What to say where the video would be: still looking, or why there's none.
    private(set) var videoNote: String?
    /// The song's video is ready, but it's another cut of the song and the song is well
    /// under way: it waits for a click (`playHeldVideo`) instead of starting it all again.
    var videoWaits: Bool { heldVideo != nil }
    private var heldVideo: (showing: ShowingVideo, item: AVPlayerItem)?
    /// The picture size last chosen. Nil is "the best there is".
    private(set) var videoPreference = Player.savedPreference()
    /// The owner switched a saved video to its cover: its sound plays on, unseen.
    private(set) var pictureHidden = false
    /// The thumbs-up count of the song playing from YouTube. It comes with the answer
    /// that says where to play it from, so it costs nothing more; a song played from
    /// the library's own file has none.
    private(set) var songLikes: Int?
    /// The thumbs-up count to show: the video's own while one is showing, else the song's.
    var likes: Int? { video != nil ? video?.source.likes : songLikes }

    @ObservationIgnored var root: URL?
    @ObservationIgnored var onTrackChange: ((Track?) -> Void)?
    @ObservationIgnored var onTick: ((Double) -> Void)?
    /// A video took over from the song, or the song is back (nil).
    @ObservationIgnored var onVideoChange: ((ShowingVideo?) -> Void)?
    /// A song played to its end (not skipped): that's what counts as a play.
    @ObservationIgnored var onFinished: ((Track) -> Void)?
    /// Where something about to start from its beginning was left, in seconds (0: from the beginning).
    @ObservationIgnored var placeLeft: ((Track) -> Double)?
    /// These were asked for as songs, not as videos played as themselves.
    @ObservationIgnored var onSongsAsked: (([Track]) -> Void)?
    /// Songs are to play now (not only put in the queue).
    @ObservationIgnored var onSongsPlayed: (() -> Void)?
    /// The song that's in it plays again: from its start, or after a pause.
    @ObservationIgnored var onPlayedAgain: (() -> Void)?
    /// The queue played to its end: this was its last song.
    @ObservationIgnored var onRanOut: ((Track) -> Void)?
    /// A trailer is over, and the songs are back.
    @ObservationIgnored var onTrailerOver: (() -> Void)?
    /// So many seconds more were spent listening to a song (2026-10-10): time it was
    /// really playing, whether or not it reached its end. Told when the song ends, is
    /// paused, or gives way to another.
    @ObservationIgnored var onListened: ((Track, Double) -> Void)?
    /// The time the song that's playing has been playing since it was last told.
    @ObservationIgnored private var played = PlayedTime()
    /// Where a YouTube video's audio can be played from (the engine asks YouTube).
    /// With it come the song's length and its thumbs-up count, when YouTube gives them.
    /// `again` says the address given before stopped working: without it the engine
    /// answers from what YouTube said moments ago, when it was asked (a video's sound
    /// and its picture are then one look-up, not two).
    @ObservationIgnored var findStream:
        ((_ videoId: String, _ again: Bool) async throws -> (URL, [String: String], Double?, Int?))?
    /// A song's official video, or nil if it has none (the engine asks YouTube Music).
    @ObservationIgnored var findVideo: ((_ track: Track, _ again: Bool) async throws -> SongVideo?)?
    @ObservationIgnored private let audio = AVPlayer()
    /// Makes Pause stop the sound at once on an AirPlay device.
    @ObservationIgnored private let pauseSilence = PauseSilence()
    @ObservationIgnored private var observers: [Any] = []

    /// What the player has been given to play.
    private enum Loaded { case file, youtubeSound, video }
    @ObservationIgnored private var loaded = Loaded.file
    /// Goes up whenever something new is started, so an answer from YouTube that arrives
    /// after the owner has moved on is dropped.
    @ObservationIgnored private var ticket = 0
    /// The ticket of the picture's size being fetched, chosen last (`setQuality`).
    @ObservationIgnored private var sizeTicket: Int?
    /// The same, for a video being looked for while the song already plays: starting
    /// the song's sound mustn't drop it, and a new song or "Song" must.
    @ObservationIgnored private var videoTicket = 0
    /// Nothing is playing because a video that stopped working is being fetched again.
    @ObservationIgnored private var waitingForVideo = false
    /// A tap on the picture being played: it says whether new frames are still coming.
    @ObservationIgnored private var frames: AVPlayerItemVideoOutput?
    @ObservationIgnored private var lastFrame = Date()
    @ObservationIgnored private var lastNudge = Date.distantPast
    @ObservationIgnored private var nudges = 0
    /// Goes up when the picture has to be taken hold of again (`VideoSurface` watches it).
    private(set) var pictureRefresh = 0
    /// How many fresh addresses have been asked for since this song was started.
    @ObservationIgnored private var retries = 0
    /// The next song's sound, fetched while this one ends (`fetchNext`).
    private struct Ahead {
        let videoId: String
        let asset: AVURLAsset
        let length: Double?
        let likes: Int?
    }
    @ObservationIgnored private var ahead: Ahead?
    /// The next song looked after already: its video id, or its file's path.
    @ObservationIgnored private var askedAhead: String?
    private static let maxRetries = 2
    /// Whether a song that can't be played is passed over for the next (`goesOn`).
    @ObservationIgnored private var passing = PassingOver()
    /// The service is turning us away: nothing is looked for ahead of time meanwhile.
    @ObservationIgnored private var hold = ServiceHold()
    /// Why the song before was passed over: it stays up while the next one plays.
    @ObservationIgnored private var passedOver: String?
    @ObservationIgnored private var itemWatch: NSKeyValueObservation?
    @ObservationIgnored private var waitingWatch: NSKeyValueObservation?
    @ObservationIgnored private var airPlayWatch: NSKeyValueObservation?
    /// The player is sending what it plays to an AirPlay device itself (the AirPlay
    /// button in the player bar), and not through the Mac's sound output.
    private(set) var isSendingToAirPlay = false
    @ObservationIgnored private var bufferingTimer: Task<Void, Never>?
    /// The videos found so far, by song. Their addresses stop working after a few hours,
    /// so each is kept for half an hour.
    @ObservationIgnored private var videos: [String: (found: SongVideo?, at: Date)] = [:]
    @ObservationIgnored private var lookUps: [String: Task<SongVideo?, Error>] = [:]
    private nonisolated static let headersKey = "AVURLAssetHTTPHeaderFieldsKey"

    init() {
        audio.volume = volume
        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        observers.append(
            audio.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                MainActor.assumeIsolated { self?.tick(time.seconds) }
            })
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
            ) { [weak self] note in
                let item = note.object as? AVPlayerItem
                MainActor.assumeIsolated { self?.finished(item) }
            })
        observers.append(
            center.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main
            ) { [weak self] note in
                let item = note.object as? AVPlayerItem
                MainActor.assumeIsolated { self?.failed(item) }
            })
        airPlayWatch = audio.observe(\.isExternalPlaybackActive) { [weak self] player, _ in
            let sending = player.isExternalPlaybackActive
            Task { @MainActor in self?.airPlayChanged(sending) }
        }
        waitingWatch = audio.observe(\.timeControlStatus) { [weak self] player, _ in
            let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            Task { @MainActor in self?.waitingChanged(waiting) }
        }
    }

    /// The player itself, for the view that shows a video's picture.
    var screen: AVPlayer { audio }

    /// There's a picture to show: a video from YouTube, or a saved video's own.
    var showsPicture: Bool { video != nil || (current?.isVideo == true && !pictureHidden && !isPutBack) }

    /// What the Cover / Video switch says. A saved video counts as "Video" by itself.
    var pictureWanted: Bool { current?.isVideo == true ? !pictureHidden : videoOn }

    /// False while a video that isn't as long as the song is playing: the song's timed
    /// lyrics can't fit it. (A video of the same length may still be a little out:
    /// that's what the Karaoke button puts right.)
    var lyricsInTime: Bool { loaded != .video || video?.keepsTime ?? true }

    // MARK: what the screens call

    /// The position right now, to the hundredth of a second (the clock only moves five
    /// times a second, which is too coarse for timing lyrics by ear).
    var exactTime: Double {
        let seconds = audio.currentTime().seconds
        return seconds.isFinite ? max(0, seconds) : 0
    }

    /// `asVideos`: a channel's videos, or ones found, played as themselves (`AppModel.playVideos`).
    func play(_ tracks: [Track], startAt index: Int = 0, asVideos: Bool = false) {
        if !asVideos {
            onSongsAsked?(tracks)
            onSongsPlayed?()
        }
        playsAsked += 1
        dropTrailer()
        queue.play(tracks, startAt: index)
        start(queue.current)
    }

    /// A film's trailer, with its picture (the big player is open for it), over the songs lined
    /// up.
    func playTrailer(_ track: Track) {
        trailer = TrailerTurn(track, place: placeToKeep, wasPlaying: isGoing, over: trailer)
        videoOn = true
        start(track)
    }

    /// The trailer is over: it came to its end, Next was pressed, or the big player was shut. The
    /// songs lined up are back as they were.
    func endTrailer() {
        guard let turn = trailer else { return }
        let lined = queue
        switch turn.after(lined) {
        case .plays(let song, let place):
            dropTrailer()
            start(song, at: place, byItself: true)
        case .waits(let place):
            letGo()  // the trailer still on: the song that comes back isn't taken for played
            dropTrailer()
            putBack(lined, at: place)
        case .nothing:
            letGo()
            dropTrailer()
        }
        onTrailerOver?()
    }

    /// Something else plays now. Video was only on for the trailer.
    private func dropTrailer() {
        guard trailer != nil else { return }
        trailer = nil
        videoOn = false
    }

    /// Play Next: play these after the song that's playing (and after others put there the
    /// same way). With nothing playing, they play now.
    func queueNext(_ tracks: [Track]) {
        onSongsAsked?(tracks)
        if tracks.isEmpty { return }
        guard current != nil else { return play(tracks) }  // (a song whose file has gone may be lined up)
        queue.queueNext(tracks) ? goOnIfRunOut() : play(tracks)
    }

    /// Add to Queue: play these after everything that's to come.
    func queueLast(_ tracks: [Track]) {
        onSongsAsked?(tracks)
        if tracks.isEmpty { return }
        guard current != nil else { return play(tracks) }
        queue.queueLast(tracks) ? goOnIfRunOut() : play(tracks)
    }

    /// The queue had played to its end, so nothing is playing: what was just put in it plays now
    /// (2026-12-28: nothing happened, and Play then played the last song again). A trailer that's on
    /// plays out first.
    private func goOnIfRunOut() {
        guard queue.ranOut, trailer == nil, !isGoing, let track = queue.advance() else { return }
        start(track)
    }

    /// These songs are about to go from the library: when the one playing is one of them, the music
    /// goes on with the next that stays (2026-12-28: it stopped, and Up Next was emptied), paused if it
    /// was paused, and stops when there's none.
    func goOn(without going: Set<String>) {
        guard let current, going.contains(current.path) else { return }
        guard let next = queue.advance(toNext: { !going.contains($0.path) }) else { return stop() }
        // By itself: one whose file has gone already is passed over, as in any queue.
        if isGoing { return start(next, byItself: true) }
        let rest = queue
        letGo()
        putBack(rest, at: 0)
    }

    /// The Queue button pressed again: the song doesn't come next after all.
    func unqueue(_ track: Track) {
        _ = queue.removeUpcoming(track.id)
    }

    func playShuffled(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        dropTrailer()
        queue.setShuffle(true)
        queue.play(tracks, startAt: Int.random(in: tracks.indices))
        start(queue.current)
    }

    /// Up Next's ✕ and Clear: these lines of it won't be played.
    func remove(coming ids: Set<Int>) { queue.remove(coming: ids) }

    /// Lines of Up Next dragged to another place in it.
    func move(coming offsets: IndexSet, to place: Int) { queue.move(coming: offsets, to: place) }

    /// The queue as it was left when the app was last closed, paused where it was. Nothing is
    /// opened or looked up until Play is pressed, and the menu bar's Now Playing isn't told of
    /// it either: it hasn't played here yet.
    func putBack(_ kept: PlayQueue, at seconds: Double) {
        guard current == nil, !isFetching else { return }
        queue = kept
        guard let track = kept.current else { return }
        isPutBack = true
        current = track
        clock.time = seconds
        clock.duration = track.durationS ?? 0
        onTrackChange?(track)
    }

    /// What's in the player, for something that borrows it (Sync by Tapping).
    struct Lent {
        let queue: PlayQueue
        let seconds: Double
    }
    /// Borrowed: what was in it hasn't been played to its end, and comes back.
    private(set) var isLent = false
    /// Repeat as it was then: a borrowed song ends when it ends (2026-12-28).
    @ObservationIgnored private var repeatBefore = PlayQueue.Repeat.off

    /// Lent out, with what's in it now, if anything is.
    func lend() -> Lent? {
        isLent = true
        let lent = current == nil ? nil : Lent(queue: queue, seconds: placeToKeep)
        (repeatBefore, queue.repeatMode) = (queue.repeatMode, .off)
        return lent
    }

    /// The borrowed player given back: what was in it is there again, paused; nothing, when nothing was.
    func takeBack(_ lent: Lent?) {
        dropTrailer()
        letGo()
        queue.repeatMode = repeatBefore
        if let lent { putBack(lent.queue, at: lent.seconds) }
        isLent = false
    }

    /// How far into the song it is, for keeping: a place in the song, when it's its video
    /// that's playing, and the song's that gave way to a trailer.
    var placeToKeep: Double {
        if let trailer { return trailer.place }
        guard loaded == .video, let video else { return clock.time }
        return video.placeInSong(at: clock.time, songLength: current?.durationS)
    }

    /// The library was read again (2026-12-23): the queue's songs as they are now, the deleted
    /// ones gone from it, and the one playing under the names it has now. Its sound isn't
    /// touched: the file is open, whatever it's called by now.
    func refresh(with library: Library) {
        var now = queue
        let changed = now.refresh(with: library)
        if changed || now.isWithoutSome != queue.isWithoutSome { queue = now }  // only then: Up Next is drawn from it
        guard let before = current, let track = library.now(before), track != before else { return }
        current = track
        publishNowPlaying()
        publishCover(of: track)
    }

    /// The song playing, as it is now, when it's still this one: asked after a wait, in which
    /// the library may have been read again and the song given other names. Nil once another
    /// song is on.
    func stillOn(_ track: Track) -> Track? {
        current.flatMap { $0.isSameSong(as: track) ? $0 : nil }
    }

    func toggle() {
        guard let current else { return }
        if isFetching {
            // Nothing sounds yet: it plays when it's found, or waits there paused.
            playsWhenFound.toggle()
            if !playsWhenFound { stillLooking = nil }
            return
        }
        if isPlaying {
            audio.pause()
            isPlaying = false
            tellListened(of: current)
            // A device the player sends to itself pauses when it's told. Only the Mac's
            // own output needs muting to stop at once.
            if !isSendingToAirPlay { pauseSilence.paused() }
            onQueueChange?()
        } else if audio.currentItem == nil || audio.currentItem?.status == .failed {
            // Put back from last time, or it never got going (YouTube refused it): asked for
            // afresh, from where it was.
            queue.playsAgain()
            start(current, at: clock.time)
            return
        } else {
            lastFrame = Date()
            queue.playsAgain()
            audio.play()
            isPlaying = true
            onPlayedAgain?()
        }
        publishNowPlaying()
    }

    /// Whether Next has somewhere to go: a song after this one, or a trailer to end.
    var canGoNext: Bool { trailer != nil || queue.canAdvance }

    func next() {
        if trailer != nil { return endTrailer() }
        if let track = queue.advance() { start(track) }
    }

    /// Like every player: back to the start of the song, or to the song before if this
    /// one has only just begun.
    func previous() {
        if trailer != nil || clock.time > 3 || queue.position == 0 && queue.repeatMode != .all {
            seek(to: 0)
            onPlayedAgain?()
        } else if let track = queue.back() {
            start(track)
        }
    }

    func jump(toUpNext offset: Int) {
        guard let track = queue.jump(toUpNext: offset) else { return }
        dropTrailer()
        start(track)
    }

    func seek(to seconds: Double) {
        guard current != nil else { return }
        played.jumped()  // moving through a song isn't listening to it
        clock.time = seconds  // while it's still being found, where it starts (`startFromYouTube`)
        onTick?(seconds)
        lastFrame = Date()
        audio.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] _ in
            Task { @MainActor in self?.publishNowPlaying() }
        }
    }

    func setShuffle(_ on: Bool) { queue.setShuffle(on) }

    func cycleRepeat() {
        let all = PlayQueue.Repeat.allCases
        queue.repeatMode = all[(all.firstIndex(of: queue.repeatMode)! + 1) % all.count]
    }

    func stop() {
        dropTrailer()
        letGo()
        isLent = false  // the library's going, and what borrowed it with it
    }

    /// Nothing in the player any more.
    private func letGo() {
        forgetAhead()
        ticket += 1
        videoTicket += 1
        audio.pause()
        audio.replaceCurrentItem(with: nil)
        queue.play([])
        current = nil
        isPutBack = false
        isPlaying = false
        isFetching = false
        waitingForVideo = false
        problem = nil
        video = nil
        videoNote = nil
        heldVideo = nil
        clock.time = 0
        clock.duration = 0
        onTrackChange?(nil)
        publishNowPlaying()
    }

    // MARK: the song's video

    /// Show the song's official video, or go back to its cover.
    func setVideo(_ on: Bool) {
        if current?.isVideo == true {
            // A saved video is its own file: the switch only shows or hides its picture.
            pictureHidden = !on
            return
        }
        guard on != videoOn else { return }
        guard on else { return leaveVideo() }
        videoOn = true
        heldVideo = nil
        guard let track = current else { return }
        // The sound carries on (or goes on loading) while the video is looked for.
        startVideo(track, at: exactTime, interrupt: false, playing: isPlaying, asked: true)
    }

    /// Back to the song itself: Song was pressed, or the big player was closed.
    func leaveVideo() {
        guard videoOn else { return }
        videoOn = false
        heldVideo = nil
        guard let track = current, !track.isVideo else { return }
        videoTicket += 1  // a video still being looked for isn't wanted any more
        videoNote = nil
        if waitingForVideo {  // nothing else is on its way: play the song
            playSong(track, insteadAt: clock.time, inVideoTime: video != nil, playing: playsWhenFound)
        } else if loaded == .video, audio.currentItem != nil {
            playSong(track, insteadAt: exactTime, inVideoTime: true, playing: isPlaying)
        } else {
            video = nil
        }
    }

    /// The song's own sound in place of its video, from the same part of the song.
    /// `inVideoTime` says the place is one in the video that was showing.
    private func playSong(
        _ track: Track, insteadAt position: Double, inVideoTime: Bool, playing: Bool
    ) {
        let place = inVideoTime ? video?.placeInSong(at: position, songLength: track.durationS) : position
        video = nil
        startSound(track, at: place ?? 0, playing: playing)
    }

    /// The video that's waiting, from its beginning.
    func playHeldVideo() {
        guard let held = heldVideo, let track = current else { return }
        ticket += 1
        video = held.showing
        begin(track, held.item, .video, at: 0, playing: true, length: held.showing.source.length)
    }

    /// Choose the picture's size, as on YouTube. Nil is "the best there is". It's
    /// remembered for the videos that follow.
    func setQuality(_ quality: SongVideo.Quality?) {
        videoPreference = quality.map { VideoPreference(height: $0.height, label: $0.label) }
        UserDefaults.standard.set(
            videoPreference.flatMap { try? JSONEncoder().encode($0) }, forKey: "videoPreference")
        guard let showing = video, let track = current, loaded == .video else { return }
        let wanted = showing.source.quality(for: videoPreference)
        guard wanted != showing.quality else {
            // The size on screen, chosen again while another was still being fetched: that one isn't wanted
            // (2026-12-30: it took over all the same, against what the menu said).
            if ticket == sizeTicket { ticket += 1 }
            return
        }
        let mine = nextTicket()
        sizeTicket = mine
        Task {
            do {
                // The size on screen plays on until the new one is ready to take over.
                let item = try await Self.joined(showing.source, wanted, direct: isSendingToAirPlay)
                guard ticket == mine, let track = stillOn(track) else { return }
                video = ShowingVideo(
                    source: showing.source, quality: wanted, keepsTime: showing.keepsTime)
                videoNote = nil
                begin(
                    track, item, .video, at: exactTime, playing: isPlaying,
                    length: showing.source.length)
            } catch {
                guard ticket == mine else { return }
                videoNote = "\(wanted.label) couldn't be loaded: \(error.localizedDescription)"
            }
        }
    }

    /// The sound's level and the picture's size as this profile left them: another's stayed until the
    /// app was reopened (2026-12-29).
    func readSettings() {
        videoPreference = Self.savedPreference()
        if !Snapshot.isOn { volume = UserDefaults.standard.object(forKey: "volume") as? Float ?? 1 }
    }

    private static func savedPreference() -> VideoPreference? {
        UserDefaults.standard.data(forKey: "videoPreference").flatMap {
            try? JSONDecoder().decode(VideoPreference.self, from: $0)
        }
    }

    // MARK: playing

    private func nextTicket() -> Int {
        ticket += 1
        return ticket
    }

    /// Settings → Play Options: with Video on, play the song while its video loads (the
    /// standard), or wait for the video.
    static let playWhileVideoLoadsKey = "playSongWhileVideoLoads"
    /// Settings → Play Options: videos always play at their sharpest, and the big player's
    /// picture-size menu goes away.
    static let alwaysBestVideoKey = "alwaysBestVideo"
    /// Settings → Play Options: playing something opens the big player (off as standard).
    /// This and the lyrics' are saved under the names they had when that was the Visualizer
    /// page (until 2026-12-23), so what the owner chose still counts.
    static let opensBigPlayerKey = "playOpensVisualizer"
    /// Settings → Play Options: the lyrics beside the cover or video in the big player (on
    /// unless turned off), and beside a video on the whole screen (off unless turned on).
    static let bigPlayerLyricsKey = "visualizerLyrics"
    static let fullScreenLyricsKey = "fullScreenLyrics"
    /// Settings → Downloads: a video is always saved at its sharpest, whatever size is
    /// playing.
    static let alwaysBestDownloadKey = "alwaysBestVideoDownload"

    /// Whether downloads always take the highest quality. Until it's been set, it's
    /// what the one setting that used to cover both playing and downloading says.
    static var alwaysBestDownload: Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: alwaysBestDownloadKey) as? Bool
            ?? defaults.bool(forKey: alwaysBestVideoKey)
    }

    /// The picture size wanted: the owner's choice, unless Settings says always the best.
    private var wantedQuality: VideoPreference? {
        UserDefaults.standard.bool(forKey: Self.alwaysBestVideoKey) ? nil : videoPreference
    }

    /// `byItself`: it follows on from the song before, with nobody having asked for it.
    /// `why`: the song before it couldn't be played, and this is said while this one is.
    private func start(
        _ track: Track?, at position: Double = 0, byItself: Bool = false, passedOver why: String? = nil
    ) {
        guard let track else { return }
        let position = position > 0 ? position : placeLeft?(track) ?? 0
        passing.starting(byItself: byItself)
        passedOver = why
        if videoOn, !playerPageOpen() { videoOn = false }
        retries = 0
        video = nil
        videoNote = nil
        heldVideo = nil
        pictureHidden = false
        songLikes = nil
        videoTicket += 1
        // The song itself always starts at once. With Video on, its video is looked for
        // meanwhile and takes over when it's ready (owner, 2026-10-01: no waiting in
        // silence). A saved video needs nothing from YouTube.
        // Settings → Play Options can say to wait for the video instead, in silence.
        let playWhileLoading =
            UserDefaults.standard.object(forKey: Self.playWhileVideoLoadsKey) as? Bool ?? true
        // A trailer is a picture first: its sound alone isn't played while that's looked for.
        if videoOn, !track.isVideo, trailer != nil || !playWhileLoading {
            startVideo(track, at: position, interrupt: true, playing: true)
            return
        }
        startSound(track, at: position, playing: true)
        // Still this one: a song whose file is missing has been passed over by now.
        if videoOn, !track.isVideo, stillOn(track) != nil {
            startVideo(track, at: position, interrupt: false, playing: true)
        }
    }

    /// The song's own sound: the library's file, or YouTube's audio for a song that
    /// isn't in the library.
    private func startSound(_ track: Track, at position: Double, playing: Bool) {
        waitingForVideo = false
        if let videoId = track.videoId {
            startFromYouTube(track, videoId, at: position, playing: playing)
            return
        }
        ticket += 1
        isFetching = false
        guard let root else { return }
        let url = root.appendingPathComponent(track.path, isDirectory: false)
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            let away = KeptShelf.onDiskAway(root)
            let why = PassingOver.why(track.title, missing: true, diskAway: away)
            if playing, goesOn(past: track, because: why, diskAway: away) { return }
            if passing.byItself {
                // The song before has ended: this one is what's showing, and Play tries it again.
                wait(for: track, at: position, playing: false)
                isFetching = false
            }
            problem = why
            return
        }
        begin(track, AVPlayerItem(url: url), .file, at: position, playing: playing)
    }

    /// `track` can't be played. One that came by itself is passed over for the next, three in a
    /// row at most, and why is said while the music goes on (`PassingOver`). False when it stops
    /// here: it was clicked, or there's nothing after it to go on to. `turnedAway`: the service
    /// refused it, so the next one is the next in the library.
    private func goesOn(
        past track: Track, because why: String, turnedAway: Bool = false, diskAway: Bool = false
    ) -> Bool {
        guard passing.goesOn(diskAway: diskAway), let next = queue.goOn(turnedAway: turnedAway), next != track else { return false }
        PlayerLog.note("passed over: \(why)")
        start(next, byItself: true, passedOver: why)
        return true
    }

    /// The next song's sound isn't wanted any more (or it's what plays now).
    private func forgetAhead() {
        askedAhead = nil
        ahead = nil
    }

    /// Nothing can play yet: YouTube is being asked where the song or its video is.
    /// `playing`: whether it plays once it's found.
    private func wait(for track: Track, at position: Double, playing: Bool) {
        forgetAhead()
        audio.pause()
        audio.replaceCurrentItem(with: nil)
        itemWatch = nil
        let changed = current != track || isPutBack  // put back from last time, it's new now
        current = track
        isPutBack = false
        isPlaying = false
        isFetching = true
        playsWhenFound = playing
        problem = passedOver
        clock.time = position
        if changed {
            clock.duration = track.durationS ?? 0
            onTrackChange?(track)
        }
        publishNowPlaying()
    }

    /// Nothing is saved: the audio is played from YouTube's own address for it.
    private func startFromYouTube(
        _ track: Track, _ videoId: String, at position: Double, playing: Bool
    ) {
        guard let findStream else { return }
        let mine = nextTicket()
        let again = retries > 0
        if !again, !isSendingToAirPlay, let ready = ahead, ready.videoId == videoId {
            ahead = nil
            songLikes = ready.likes
            begin(
                track, AVPlayerItem(asset: ready.asset), .youtubeSound, at: position, playing: playing,
                length: (track.durationS ?? 0) > 0 ? nil : ready.length)
            return
        }
        wait(for: track, at: position, playing: playing)
        stillLooking = nil
        Task {
            try? await Task.sleep(for: StillLooking.after)
            guard ticket == mine, isGoing, isFetching else { return }  // found, failed or changed
            stillLooking = StillLooking.note(for: track.title)
        }
        Task {
            do {
                let (url, headers, length, likes) = try await findStream(videoId, again)
                if track.isTheServices { hold.answered() }
                guard ticket == mine else { return }  // something else was chosen meanwhile
                songLikes = likes
                // To an Apple TV by its own address, as it always was: macOS may hand that on,
                // and can't hand on what only this app can answer.
                let asset =
                    isSendingToAirPlay
                    ? AVURLAsset(url: Spoil.address(url), options: [Self.headersKey: headers])
                    : FetchedMedia.asset(
                        Spoil.address(url), headers: headers, headersKey: Self.headersKey)
                begin(
                    track, AVPlayerItem(asset: asset), .youtubeSound, at: clock.time,
                    playing: playsWhenFound, length: (track.durationS ?? 0) > 0 ? nil : length)
            } catch {
                if track.isTheServices { hold.failed(error) }
                guard ticket == mine else { return }
                isFetching = false
                let why = ServiceHold.why(track.title, error)
                let turnedAway = track.isTheServices && ServiceHold.isRefusal(error)
                if playsWhenFound, goesOn(past: track, because: why, turnedAway: turnedAway) { return }
                problem = why
            }
        }
    }

    /// The song's official video, picture and sound. Without `interrupt`, whatever is
    /// playing (or still loading) carries on until the video is ready to take over; a
    /// song with no video just plays on. With `interrupt` (a video that stopped working
    /// and is being started again), nothing plays while it's looked for.
    ///
    /// `position` is a place in the song, unless `inVideoTime` says it's one in the
    /// video (a video being started again where it stopped).
    private func startVideo(
        _ track: Track, at position: Double, interrupt: Bool, playing: Bool,
        inVideoTime: Bool = false, asked: Bool = false
    ) {
        guard findVideo != nil else {
            if interrupt { startSound(track, at: position, playing: playing) }
            return
        }
        videoTicket += 1
        let mine = videoTicket
        if interrupt {
            ticket += 1
            wait(for: track, at: position, playing: playing)
            waitingForVideo = true
        }
        videoNote = trailer != nil ? "Looking for the trailer…" : "Looking for this song's video…"
        let again = retries > 0
        Task {
            do {
                guard let found = try await lookUpVideo(of: track, again: again) else {
                    guard videoTicket == mine, let track = stillOn(track) else { return }
                    videoNote = "The music service has no official video for this song."
                    if interrupt {
                        playSong(
                            track, insteadAt: clock.time, inVideoTime: inVideoTime, playing: playsWhenFound)
                    }
                    return
                }
                guard videoTicket == mine, stillOn(track) != nil else { return }
                let quality = found.quality(for: wantedQuality)
                let item = try await Self.joined(found, quality, direct: isSendingToAirPlay)
                guard videoTicket == mine, let track = stillOn(track) else { return }
                let keepsTime = found.keepsTime(with: track.durationS)
                // The song's sound may still be loading (a song from YouTube): then the
                // video simply starts. Otherwise it takes over where the song is, if
                // it's the song second for second. If not, it starts from its beginning,
                // but by itself only while the song has barely begun (`takesOver`).
                let soundOn = !isFetching && audio.currentItem != nil
                // One put back from last time waits, paused, where it was left. One that's
                // still being found starts where the clock is: moved along the bar meanwhile, or
                // left part way last time, it began again from its start.
                let place = soundOn ? exactTime : isFetching || isPutBack ? clock.time : 0
                let goOn = isFetching ? playsWhenFound : soundOn ? isPlaying : !isPutBack
                let showing = ShowingVideo(source: found, quality: quality, keepsTime: keepsTime)
                videoNote = nil
                guard
                    let start = found.takesOver(
                        at: place, keepsTime: keepsTime || inVideoTime, asked: asked || interrupt)
                else {
                    heldVideo = (showing, item)
                    PlayerLog.note("the video of “\(track.title)” waits: another cut, \(Int(place)) s in")
                    return
                }
                ticket += 1  // the song's own sound, if it's still on its way, is dropped
                video = showing
                begin(track, item, .video, at: start, playing: goOn, length: found.length)
            } catch {
                guard videoTicket == mine, let track = stillOn(track) else { return }
                videos[track.id] = nil  // its addresses may be the trouble: ask afresh
                if retries < Self.maxRetries, !ServiceHold.isRefusal(error) {
                    retries += 1
                    startVideo(
                        track, at: interrupt ? clock.time : position, interrupt: interrupt,
                        playing: interrupt ? playsWhenFound : playing,
                        inVideoTime: inVideoTime, asked: asked)
                    return
                }
                let what = trailer != nil ? "The trailer" : "This song's video"
                videoNote = "\(what) couldn't be loaded: \(error.localizedDescription)"
                if interrupt {
                    retries = 0
                    playSong(
                        track, insteadAt: clock.time, inVideoTime: inVideoTime, playing: playsWhenFound)
                }
            }
        }
    }

    private func lookUpVideo(of track: Track, again: Bool = false) async throws -> SongVideo? {
        if let kept = videos[track.id], Date().timeIntervalSince(kept.at) < 30 * 60 {
            return kept.found
        }
        if let running = lookUps[track.id] { return try await running.value }
        guard let findVideo else { return nil }
        let asking = Task { try await findVideo(track, again) }
        lookUps[track.id] = asking
        defer { lookUps[track.id] = nil }
        let found: SongVideo?
        do {
            found = try await asking.value
        } catch {
            hold.failed(error)
            throw error
        }
        videos[track.id] = (found, Date())
        return found
    }

    /// Which song's sound is loaded, how far into it the player is and how long it is, this very
    /// moment (`Bench`'s `gaps`: the page's clock ticks too seldom to time a silence by).
    func moment() -> (item: ObjectIdentifier, seconds: Double, length: Double)? {
        guard let item = audio.currentItem, item.duration.isNumeric else { return nil }
        return (ObjectIdentifier(item), audio.currentTime().seconds, item.duration.seconds)
    }

    /// The next song's sound, when it comes from the service, is found and fetched in the last
    /// half minute of this one, so it starts without a silence (finding one takes over two
    /// seconds). Once for each song that follows, and nothing is kept if another is chosen.
    /// A song of the library's is read from the disk then, for the same reason (`ReadAhead`).
    private func fetchNext(_ seconds: Double) {
        let left = clock.duration - seconds
        if isPlaying, left > 3, left < 30, let next = queue.upNext.first, let file = next.file(in: root) {
            guard askedAhead != next.path, queue.repeatMode != .one else { return }
            askedAhead = next.path
            Task.detached(priority: .utility) { ReadAhead.read(file) }
            return
        }
        guard isPlaying, left > 3, left < 30, let findStream, let next = queue.upNext.first,
            let videoId = next.videoId, !next.isVideo, askedAhead != videoId,
            !(videoOn && playerPageOpen()), !isSendingToAirPlay, queue.repeatMode != .one,
            !(next.isTheServices && hold.isOn())
        else { return }
        askedAhead = videoId
        ahead = nil
        Task {
            let found: (URL, [String: String], Double?, Int?)
            do {
                found = try await findStream(videoId, false)
            } catch {
                if next.isTheServices { hold.failed(error) }
                return
            }
            guard askedAhead == videoId else { return }
            let (url, headers, length, likes) = found
            let asset = FetchedMedia.asset(url, headers: headers, headersKey: Self.headersKey)
            ahead = Ahead(videoId: videoId, asset: asset, length: length, likes: likes)
        }
    }

    /// Finding a video takes YouTube five to ten seconds. The next song's is looked for
    /// while this one plays, so one video follows another without a silence.
    private func lookAhead() {
        guard videoOn, trailer == nil, playerPageOpen(), !hold.isOn(), let next = queue.upNext.first, !next.isVideo
        else { return }
        Task { _ = try? await lookUpVideo(of: next) }
    }

    /// YouTube serves a video's picture and its sound apart. Joined into one item they
    /// play, pause and seek as one, so they can't drift apart. `direct`: by their own
    /// addresses, as a song is while the sound goes to an AirPlay device.
    private static func joined(
        _ video: SongVideo, _ quality: SongVideo.Quality, direct: Bool
    ) async throws -> AVPlayerItem {
        if video.segmented {
            // A long video: the engine's playlist has this picture and the sound in
            // it already, in short segments, and plays as it is.
            return AVPlayerItem(asset: AVURLAsset(url: Spoil.address(quality.url)))
        }
        let (whole, parts) = try await join(
            picture: Spoil.address(quality.url), sound: video.sound, headers: video.headers,
            length: video.length, direct: direct)
        let item = AVPlayerItem(asset: whole)
        FetchedMedia.keep(parts, with: item)
        return item
    }

    /// Not on the main thread: opening the two addresses and joining them is real work.
    private nonisolated static func join(
        picture: URL, sound: URL, headers: [String: String], length: Double, direct: Bool
    ) async throws -> (AVAsset, [AVURLAsset]) {
        let (pictureAsset, soundAsset) =
            direct
            ? (
                AVURLAsset(url: picture, options: [headersKey: headers]),
                AVURLAsset(url: sound, options: [headersKey: headers])
            )
            : (
                FetchedMedia.asset(picture, headers: headers, headersKey: headersKey),
                FetchedMedia.asset(sound, headers: headers, headersKey: headersKey)
            )
        async let pictures = pictureAsset.loadTracks(withMediaType: .video)
        async let sounds = soundAsset.loadTracks(withMediaType: .audio)
        guard let pictureTrack = try await pictures.first, let soundTrack = try await sounds.first
        else { throw CocoaError(.fileReadCorruptFile) }
        // Each of YouTube's streams claims to be twice as long as it is, so the length
        // YouTube gave for the video is the one that's used.
        let whole = AVMutableComposition()
        let wanted = CMTime(seconds: length, preferredTimescale: 600)
        for (track, kind) in [(pictureTrack, AVMediaType.video), (soundTrack, .audio)] {
            let has = try await track.load(.timeRange).duration
            guard
                let part = whole.addMutableTrack(
                    withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw CocoaError(.fileReadCorruptFile) }
            try part.insertTimeRange(
                CMTimeRange(start: .zero, duration: CMTimeMinimum(wanted, has)), of: track,
                at: .zero)
        }
        return (whole, [pictureAsset, soundAsset])
    }

    private func begin(
        _ track: Track, _ item: AVPlayerItem, _ kind: Loaded, at position: Double = 0,
        playing: Bool = true, length: Double? = nil
    ) {
        problem = passedOver
        isFetching = false
        waitingForVideo = false
        heldVideo = nil
        loaded = kind
        watch(item)
        frames = nil
        if kind == .video || track.isVideo {
            let tap = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            item.add(tap)
            frames = tap
        }
        lastFrame = Date()
        nudges = 0
        played.jumped()  // what's given to play now starts at a place of its own
        forgetAhead()
        audio.replaceCurrentItem(with: item)
        if position > 0 {
            audio.seek(
                to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero,
                toleranceAfter: .zero)
        }
        if playing { audio.play() }
        let changed = current != track || isPutBack
        current = track
        isPutBack = false
        isPlaying = playing
        clock.time = position
        clock.duration = length ?? track.durationS ?? 0
        if changed { onTrackChange?(track) } else { onPlayedAgain?() }
        publishNowPlaying()
        lookAhead()
        publishCover(of: track)
    }

    /// The song playing has another cover: the menu bar's Now Playing is given that one.
    func coverChanged() {
        if let current, !isPutBack { publishCover(of: current) }
    }

    /// The song's cover, for the menu bar's Now Playing, once it's been read.
    private func publishCover(of track: Track) {
        Task {
            let image = await Covers.shared.load(track, root: root, size: .large)
            if current == track { publishNowPlaying(artwork: image) }
        }
    }

    /// Tell how long a song has been playing since that was last told, and start
    /// counting again. Under a second isn't worth telling.
    private func tellListened(of track: Track?) {
        let seconds = played.take()
        if let track, seconds >= 1 { onListened?(track, seconds) }
    }

    /// The app is closing: the time not yet told, for the caller to send while it can.
    func listenedUntold() -> (track: Track, seconds: Double)? {
        let seconds = played.take()
        guard let current, seconds >= 1 else { return nil }
        return (current, seconds)
    }

    private func tick(_ seconds: Double) {
        guard current != nil, !isFetching, !isPutBack, seconds.isFinite else { return }
        played.moved(to: seconds)
        if loaded == .youtubeSound {
            // YouTube's stream claims to be twice as long as the song (its second half is
            // silence), so the length YouTube Music gave is the one that counts: the
            // song ends there.
            if clock.duration > 0, seconds >= clock.duration - 0.2 {
                // Only while it plays, and by where the player is now: stopping at the end of the
                // queue is itself told here, and the song ended twice (its play counted twice).
                if isPlaying, exactTime >= clock.duration - 0.2 { finished(audio.currentItem) }
                return
            }
        } else if let length = audio.currentItem?.duration.seconds, length.isFinite, length > 0,
            abs(length - clock.duration) > 0.5
        {
            clock.duration = length
        }
        clock.time = seconds
        if audio.timeControlStatus == .playing { passing.played(to: seconds) }
        onTick?(seconds)
        checkPicture()
        fetchNext(seconds)
    }

    /// The picture has been seen to stop on one frame while the song and its lyrics
    /// carry on (owner, 2026-10-01), and the player reports nothing wrong. So new
    /// frames are counted: none for three seconds of playing, and the picture is
    /// fetched afresh from where the song is, and its layer takes hold again. What was
    /// seen is written down, because the cause isn't known yet. Tried against two
    /// minutes of real playback with a pause and three jumps: the longest gap between
    /// frames was 0.17 s, and this never fired.
    private func checkPicture() {
        // Sent to an AirPlay device, the picture is drawn there, and none arrives here.
        guard let frames, isPlaying, audio.timeControlStatus == .playing, !isSendingToAirPlay
        else {
            lastFrame = Date()
            return
        }
        let now = audio.currentTime()
        if frames.hasNewPixelBuffer(forItemTime: now) {
            _ = frames.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: nil)
            lastFrame = Date()
            return
        }
        let stuck = Date().timeIntervalSince(lastFrame)
        guard stuck > 3, Date().timeIntervalSince(lastNudge) > 8 else { return }
        let what = video.map { "\($0.source.videoId) \($0.quality.label)" } ?? "a saved video"
        guard nudges < 3 else {
            if nudges == 3 {
                nudges += 1
                PlayerLog.note("picture still stuck after 3 nudges: \(what) at \(Int(now.seconds)) s")
            }
            return
        }
        nudges += 1
        lastNudge = Date()
        lastFrame = Date()
        PlayerLog.note(
            "no new picture for \(String(format: "%.1f", stuck)) s: \(what) at "
                + "\(Int(now.seconds)) s of “\(current?.title ?? "?")”; nudge \(nudges)")
        pictureRefresh += 1
        audio.seek(to: now, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func airPlayChanged(_ sending: Bool) {
        guard sending != isSendingToAirPlay else { return }
        isSendingToAirPlay = sending
        PlayerLog.note("AirPlay from the app: \(sending ? "on" : "off")")
    }

    private func finished(_ item: AVPlayerItem?) {
        guard item === audio.currentItem else { return }
        tellListened(of: current)
        if trailer != nil { return endTrailer() }  // not a song heard to its end
        if let current { onFinished?(current) }
        if let track = queue.advance(finished: true) {
            start(track, byItself: true)
        } else {  // the end of the queue
            // Stopped, not only said to be: a song from the service is ended by its length while
            // its stream runs on, and it played again from its start (2026-12-23).
            audio.pause()
            isPlaying = false
            audio.seek(to: .zero)
            clock.time = 0
            publishNowPlaying()
            if let current { onRanOut?(current) }
        }
    }

    // MARK: when it doesn't play

    /// Apple's player doesn't announce an address it couldn't open: the song just sits at
    /// 0:00 looking as if it's playing. So each item is watched.
    private func watch(_ item: AVPlayerItem) {
        itemWatch = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let failed = ObjectIdentifier(item)
            Task { @MainActor in self?.itemFailed(failed) }
        }
    }

    private func failed(_ item: AVPlayerItem?) {
        if let item { itemFailed(ObjectIdentifier(item)) }
    }

    /// YouTube's addresses don't always work: it refuses one now and then, and they stop
    /// working after a few hours. A fresh one is asked for, twice at most, and the song
    /// carries on from where it was.
    private func itemFailed(_ failed: ObjectIdentifier) {
        guard let item = audio.currentItem, ObjectIdentifier(item) == failed, let track = current
        else { return }
        let position = clock.time
        let playing = isPlaying
        if loaded != .file, retries < Self.maxRetries {
            retries += 1
            if loaded == .video {
                videos[track.id] = nil
                startVideo(track, at: position, interrupt: true, playing: playing, inVideoTime: true)
            } else if let videoId = track.videoId {
                startFromYouTube(track, videoId, at: position, playing: playing)
            }
            return
        }
        if loaded == .video {  // the song can still be heard
            retries = 0
            videoNote = "This song's video stopped working, so its sound is playing instead."
            playSong(track, insteadAt: position, inVideoTime: true, playing: playing)
            return
        }
        let away = loaded == .file && root.map { KeptShelf.onDiskAway($0) } == true
        let why =
            loaded == .file
            ? PassingOver.why(track.title, missing: false, diskAway: away)
            : "“\(track.title)” can't be played from the service right now. Try it again in a minute."
        if playing, goesOn(past: track, because: why, diskAway: away) { return }
        audio.pause()
        isPlaying = false
        isBuffering = false
        problem = why
        publishNowPlaying()
    }

    private func waitingChanged(_ waiting: Bool) {
        bufferingTimer?.cancel()
        guard waiting else {
            isBuffering = false
            return
        }
        // Only said after most of a second: every song waits for a moment as it starts.
        bufferingTimer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self else { return }
            if audio.timeControlStatus == .waitingToPlayAtSpecifiedRate { isBuffering = true }
        }
    }

    // MARK: the menu bar's Now Playing

    /// The song, for the menu bar's Now Playing, and its cover once that's been read. It's shown
    /// there unless a film is open (`NowPlayingCentre`). Nil with nothing in the player.
    @ObservationIgnored var onNowPlaying: ((NowPlaying?, NSImage?) -> Void)?

    private func publishNowPlaying(artwork image: NSImage? = nil) {
        guard let current, !isPutBack else {
            onNowPlaying?(nil, nil)
            return
        }
        onNowPlaying?(
            NowPlaying(
                id: current.path, title: current.title, artist: current.artistName,
                album: current.albumName, length: clock.duration, place: clock.time,
                playing: isPlaying),
            image)
    }
}

extension PlayQueue.Repeat {
    var label: String {
        switch self {
        case .off: "Off"
        case .all: "All"
        case .one: "One Song"
        }
    }
}

/// For checking by hand that a refused address is recovered from. Started with
/// MUSICORG_SPOIL=2, the app turns the first two addresses the player is given into ones
/// YouTube refuses (as it does by itself now and then).
@MainActor
enum Spoil {
    private static var left = Int(ProcessInfo.processInfo.environment["MUSICORG_SPOIL"] ?? "") ?? 0

    static func address(_ url: URL) -> URL {
        guard left > 0 else { return url }
        left -= 1
        let spoiled = url.absoluteString.replacingOccurrences(
            of: #"expire=\d+"#, with: "expire=1700000000", options: .regularExpression)
        return URL(string: spoiled) ?? url
    }
}

/// A few lines about what the player saw when something went wrong that it can't
/// explain, kept in the app's own cache folder (never in the library), so the next
/// time it happens there's something to read. The file is started again when it grows.
enum PlayerLog {
    static let file: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("org.musicorganizer.app/player.log")
    }()

    static func note(_ text: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = Data("\(stamp) \(text)\n".utf8)
        FileHandle.standardError.write(line)
        let manager = FileManager.default
        try? manager.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let size = (try? manager.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        if size > 200_000 || !manager.fileExists(atPath: file.path) {
            try? line.write(to: file)
        } else if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }
}
