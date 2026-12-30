import AppKit
import FilmDrawing
import Libmpv
import MusicOrganizerKit
import Observation
import OSLog
import SwiftUI
import UniformTypeIdentifiers

/// The player for films and for any video file: libmpv, which plays nearly every kind
/// (MKV, MP4, MOV, AVI…) with the Mac's graphics chip doing the decoding where it can.
/// One film at a time. It's apart from the music player, which it pauses when a film
/// starts. It only reads what it's given: a file, or an address.
@MainActor
@Observable
final class FilmPlayer {
    /// What's playing: nil when the player is shut.
    private(set) var title: String?
    private(set) var paused = false
    private(set) var time = 0.0
    private(set) var duration = 0.0
    /// Whether its length is the film's, or only what has been read of it so far (`FilmLength`).
    @ObservationIgnored private var said = FilmLength()
    /// All of it has been read, as last looked at: asked only for a film that doesn't say its length.
    @ObservationIgnored private var wholeRead = false
    /// The length its place is weighed by. (The bar has the player's own.)
    var weighedLength: Double { said.weighed(duration, at: time, whole: wholeRead || ended) }
    /// Waiting for more of the film to arrive.
    private(set) var buffering = false
    private(set) var problem: String?
    /// How loud films play, as it was left the last time the app was open (2026-12-23, as the
    /// music's is; every film began at full until then), but never silent. An unseen copy starts
    /// silent: one played a made-up film aloud on the Mac (2026-12-25).
    var volume: Double = FilmPlayer.firstVolume {
        didSet {
            set("volume", volume)
            if silenced { silence(false) }  // moving the sound brings it back
            if !Snapshot.isOn { UserDefaults.standard.set(volume, forKey: Self.volumeKey) }
        }
    }
    /// As the profile that's open now left it (2026-12-29).
    func readSettings() { volume = Self.firstVolume }
    private static let volumeKey = "filmVolume"
    private static var firstVolume: Double {
        if Snapshot.isOn { return 0 }
        return (UserDefaults.standard.object(forKey: volumeKey) as? Double).map { min(max($0, 10), 100) } ?? 100
    }

    /// Where the film is drawn. One view for the player's whole life.
    @ObservationIgnored let surface = FilmGLView()
    @ObservationIgnored private var mpv: OpaquePointer?
    @ObservationIgnored private var clock: Timer?
    /// The film's sound and subtitle tracks, for the two menus. Read once a second.
    private(set) var tracks: [FilmTrack] = []
    /// What this film is remembered by, for opening where it was left.
    @ObservationIgnored private var remembered: String?
    @ObservationIgnored private var looks = 0
    /// Hears where the film is (seconds, of how many) whenever that's noted, and whether it's a
    /// full note (a pause, its end, the film shut: `full`) or one in passing, every ten seconds
    /// while it plays (2026-12-23: one in passing is a small note, not the whole history).
    /// Answers whether the app keeps that place itself (a film or an episode it knows the title of,
    /// in its small note); a file played with no title known is kept here every ten seconds, as before.
    @ObservationIgnored var onPlace: ((_ seconds: Double, _ length: Double, _ full: Bool) -> Bool)?
    /// Hears that the film has played to its end: once, and again if it's gone back in and played to
    /// its end again. The app shuts the player then, or goes on (`AppModel.filmEnded`).
    @ObservationIgnored var onEnded: (() -> Void)?
    /// Gone back from its end, where it waited: it's playing again.
    @ObservationIgnored var onGoneBack: (() -> Void)?
    /// It's at its end, on its last picture.
    @ObservationIgnored private(set) var ended = false
    /// The film's web address (a torrent's, a plugin's: not a file on this Mac), and where
    /// and when it was last opened again where it stopped, how many times there (`reopen`).
    @ObservationIgnored private var streamed: String?
    @ObservationIgnored private var reopened: (place: Double, when: Date, times: Int)?
    /// When it last stopped part way: for one whose connection is lost, since when it's been where it is.
    var stoppedAt: Date? { reopened?.when }
    /// A film being opened again where it stopped (`reopen`) whose connection is still away
    /// (2026-12-23): it's tried again every ten seconds for three minutes, where one try that
    /// failed was the end of it, with "This film couldn't be opened" and Play doing nothing.
    @ObservationIgnored private var coming: (location: String, options: [String], since: Date, tried: Date)?
    /// The first try at opening it again failed: said under the spinner.
    private(set) var connectionLost = false
    /// The file that's playing, by its path; nil for a film from a torrent or the web.
    @ObservationIgnored private var file: String?

    /// The file that's open is in another folder now (Move To, minutes long to another disk): its place is
    /// noted by where it is (2026-12-30: by where it had been, so it opened where it was as the move ended).
    func moved(from old: String, to new: String) {
        if remembered == old { remembered = new }
        if file == old { file = new }
    }

    /// Hears that it couldn't be opened again in all that time, in words for the owner: the app
    /// lets it go and offers another way to play it (`AppModel.giveUp`).
    @ObservationIgnored var onLost: ((String) -> Void)?

    var isOpen: Bool { title != nil }
    var soundTracks: [FilmTrack] { tracks.filter { $0.kind == .sound } }
    var subtitleTracks: [FilmTrack] { tracks.filter { $0.kind == .subtitles } }

    /// Open a film and start it, where it was left the last time if it was left part
    /// way. `address` is a file's or a web address; `key` is what the film is
    /// remembered by when its address isn't the same each time (a torrent's).
    /// `remembering` false: nothing of it is kept, not even where it was got to, and it
    /// starts at its beginning (2026-10-17: a film for adults).
    func open(
        _ address: URL, title: String, key: String? = nil, fromStart: Bool = false,
        otherwiseAt: FilmPositions.Place? = nil,
        remembering: Bool = true, sameSeries: Bool = false
    ) {
        close()
        if !sameSeries { speed = 1 }
        (voices, silenced, voicesHere, softened) = (nil, false, nil, 1)
        subtitlesLater = 0
        self.title = title
        remembered = remembering ? key ?? (address.isFileURL ? address.path : address.absoluteString) : nil
        (tracks, looks, ended, noted, carriedOn) = ([], 0, false, nil, nil)
        (peeking, addedSubtitles, addedShowing) = (false, [], nil)
        (waitingSubtitles, handedSubtitles, comingSubtitles) = ([], [], nil)
        (toldTracks, subtitlesChosen) = (false, false)
        (paused, time, duration, buffering, problem) = (false, 0, 0, true, nil)
        (said, wholeRead) = (FilmLength(), false)
        guard let made = mpv_create() else {
            problem = FilmStart.playerCouldntStart
            return
        }
        mpv = made
        for (name, value) in [
            ("vo", "libmpv"),  // mpv draws into the app's own view, at the view's size
            ("hwdec", "auto-safe"),  // the graphics chip decodes what it can
            ("ytdl", "no"),  // nothing is looked up or fetched by the player itself
            ("input-default-bindings", "no"), ("input-media-keys", "no"),
            ("keep-open", "yes"),
            // Subtitles are drawn on the picture, along its bottom edge, in a window as
            // in full screen. mpv's own way puts them in the black band under the
            // picture when the window is taller than the film: at the very bottom of
            // the window, under the controls, a long way from the picture (the owner,
            // 2026-10-14: they "should be right under the video frame, not at the
            // bottom of the page"; pictured that day).
            ("sub-use-margins", "no"), ("sub-ass-force-margins", "no"),
            // A film from a torrent may take a while to start arriving.
            ("network-timeout", "180"),
        ] + FilmLanguage.playerOptions(for: Self.language) + Self.subtitleLook + FilmMemory.options(for: address) {
            mpv_set_option_string(made, name, value)
        }
        mpv_request_log_messages(made, "no")
        // MUSICORG_FILM_LOG=1: mpv says what it's doing on stderr, for finding a fault.
        if ProcessInfo.processInfo.environment["MUSICORG_FILM_LOG"] != nil {
            mpv_set_option_string(made, "terminal", "yes")
            mpv_set_option_string(made, "msg-level", "all=v")
            mpv_set_option_string(made, "msg-time", "yes")
        }
        guard mpv_initialize(made) >= 0 else {
            problem = FilmStart.playerCouldntStart
            shut()
            return
        }
        guard surface.attach(made) else {
            problem = FilmStart.playerCouldntDraw
            shut()
            return
        }
        set("volume", volume)
        if speed != 1 { set("speed", speed) }
        (noted, notedFully) = (nil, nil)  // nothing of the film before is this one's
        // Its subtitles where they were put by hand, when it's carried on with.
        if !fromStart, let remembered, let later = FilmPositions.saved().placed(remembered)?.subtitlesLater {
            subtitlesLater = later
            set("sub-delay", later)
        }
        // Where it was left this way, or where the history has it left (`otherwiseAt`: another
        // way, or on a paired device), whichever was later (`FilmPositions.start`).
        if !fromStart, remembering,
            let place = FilmPositions.start(
                own: remembered.flatMap(FilmPositions.saved().placed), history: otherwiseAt)
        {
            mpv_set_property_string(made, "start", String(Int(place)))
            (noted, notedFully) = (place.rounded(.down), place.rounded(.down))
            said = FilmLength(openedAt: place)
        }
        let location = address.isFileURL ? address.path : address.absoluteString
        (streamed, reopened, coming, connectionLost) = (address.isFileURL ? nil : location, nil, nil, false)
        file = address.isFileURL ? location : nil
        command(["loadfile", location])
        clock = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
    }

    /// The language films play in (Settings → Player: `FilmLanguage`), read as each opens,
    /// so a change there holds from the next film or episode on.
    static var language: String {
        UserDefaults.standard.string(forKey: FilmLanguage.key) ?? FilmLanguage.standard
    }

    /// The subtitles' size and box (Settings → Player: `SubtitleLook`), read as each film opens.
    private static var subtitleLook: [(String, String)] {
        SubtitleLook.playerOptions(
            size: UserDefaults.standard.string(forKey: SubtitleLook.sizeKey),
            box: UserDefaults.standard.bool(forKey: SubtitleLook.boxKey))
    }

    /// How many seconds later the subtitles are than they came (`SubtitleTiming`).
    private(set) var subtitlesLater = 0.0

    /// The subtitles a click later (1) or earlier (-1), or as they came (0).
    func moveSubtitles(_ clicks: Int) {
        guard mpv != nil else { return }
        subtitlesLater = clicks == 0 ? 0 : SubtitleTiming.moved(subtitlesLater, by: clicks)
        set("sub-delay", subtitlesLater)
        // Kept with its place, which hasn't moved: only this is noted, so a film left paused
        // doesn't put its old place over a newer one from another device.
        guard let remembered else { return }
        var places = FilmPositions.saved()
        places.subtitles(subtitlesLater, for: remembered)
        places.save()
    }

    /// Subtitles from a file the owner chose, shown at once. The file is only read, and nothing
    /// of it is kept: another time, it's chosen again.
    func addSubtitles(_ file: URL) {
        guard mpv != nil else { return }
        // The film is being opened again (its connection was lost): put on once it is.
        if coming != nil {
            if !addedSubtitles.contains(file) { addedSubtitles.append(file) }
            addedShowing = file.path
            return
        }
        guard command(["sub-add", file.path, "select", file.deletingPathExtension().lastPathComponent]) else {
            return say("“\(file.lastPathComponent)” couldn't be read as subtitles.")
        }
        if !addedSubtitles.contains(file) { addedSubtitles.append(file) }
        readTracks()
    }

    /// The subtitle files the owner has added to this film, and which of them was showing when it
    /// was opened again (`reopen`), which starts it with only its own: they're put back then.
    @ObservationIgnored private var addedSubtitles: [URL] = []
    @ObservationIgnored private var addedShowing: String?

    private func addSubtitlesBack() {
        for file in addedSubtitles {
            command([
                "sub-add", file.path, file.path == addedShowing ? "select" : "auto",
                file.deletingPathExtension().lastPathComponent,
            ])
        }
        for one in handedSubtitles { hand(one, showing: one.address == addedShowing) }
        addedShowing = nil
    }

    // MARK: subtitles from the owner's plugins (2026-12-24, `PluginSubtitles` in the Kit)

    /// Those found for this film that haven't been chosen: under the film's own in the menu. One
    /// that's chosen is fetched, handed to the player, and is a track like any other from then on.
    private(set) var waitingSubtitles: [PluginSubtitles.Choice] = []
    /// The one being fetched.
    private(set) var comingSubtitles: PluginSubtitles.Choice?
    private struct Handed {
        let choice: PluginSubtitles.Choice
        let address: String
    }
    /// Those the player has been handed, to hand it again when the film is opened again (`reopen`).
    @ObservationIgnored private var handedSubtitles: [Handed] = []
    /// The film's tracks are known, said once a film: the app asks the plugins then.
    @ObservationIgnored var onTracks: (() -> Void)?
    @ObservationIgnored private var toldTracks = false
    /// The text of one, from the engine.
    @ObservationIgnored var subtitleText: ((PluginSubtitles.Choice) async throws -> String)?
    /// The owner has chosen subtitles, or none, for this film: none show by themselves after that.
    @ObservationIgnored private var subtitlesChosen = false

    /// What the plugins have for this film.
    func offer(_ found: [PluginSubtitles.Choice]) {
        waitingSubtitles = found
        guard !subtitlesChosen, PluginSubtitles.showsByItself(tracks, language: Self.language) else { return }
        showFirstWaiting()
    }

    private func showFirstWaiting() {
        if let first = waitingSubtitles.first { show(first, byItself: true) }
    }

    /// One from a plugin chosen in the menu, or shown by itself: then, if it can't be had or isn't
    /// subtitles after all, the next one is tried before anything is said.
    func show(_ choice: PluginSubtitles.Choice, byItself: Bool = false) {
        guard let subtitleText, let film = mpv, comingSubtitles != choice else { return }
        if !byItself { subtitlesChosen = true }
        comingSubtitles = choice
        Task {
            let text = try? await subtitleText(choice)
            // Not for a film opened since, nor once another of them was chosen.
            guard mpv == film, comingSubtitles == choice else { return }
            comingSubtitles = nil
            waitingSubtitles.removeAll { $0 == choice }
            guard let text else {
                if byItself, !waitingSubtitles.isEmpty { showFirstWaiting() } else { say(PluginSubtitles.failed(choice)) }
                return
            }
            let handed = Handed(choice: choice, address: PluginSubtitles.address(text))
            handedSubtitles.append(handed)
            hand(handed, showing: true)
            readTracks()
        }
    }

    private func hand(_ one: Handed, showing: Bool) {
        command(["sub-add", one.address, showing ? "select" : "auto", one.choice.title, one.choice.language])
    }

    /// A few words over the picture, for a few seconds.
    func say(_ words: String) {
        carriedOn = words
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if self?.carriedOn == words { self?.carriedOn = nil }
        }
    }

    /// The mix put on for Clearer voices, if any (`ClearerVoices`).
    @ObservationIgnored private var voices: String?
    /// Clearer Voices switched in the Sound menu, for this film only (the owner's yes, 2026-12-23);
    /// nil: as Settings → Player has it, which stays the standing choice.
    private(set) var voicesHere: Bool?

    /// Whether Clearer Voices is on for the film that's open.
    var clearerVoices: Bool { voicesHere ?? UserDefaults.standard.bool(forKey: ClearerVoices.key) }

    /// The Sound menu's line: this film only. The film plays on from where it is.
    func setClearerVoices(_ on: Bool) {
        voicesHere = on
        tuneVoices()
        // Ticked for a film with no channel of its own for the voices: nothing would be heard to change.
        if on, voices == nil, let channels, channels > 0 {
            let has = [1: "is mono", 2: "is stereo"][channels] ?? "has no channel only for voices"
            say("Clearer Voices works with surround sound, and this film's sound \(has).")
        }
    }

    /// Clearer voices, on or off as Settings → Player has it, for the sound track that's playing:
    /// looked at with the tracks, once a second, so a change of either is heard at once.
    private func tuneVoices() {
        let wanted = ClearerVoices.filter(
            on: clearerVoices, channels: channels ?? 0)
        guard wanted != voices, let mpv else { return }
        voices = wanted
        mpv_set_property_string(mpv, "af", wanted ?? "")
    }

    /// How many channels the sound that's playing has, once the player knows.
    private var channels: Int? { text("audio-params/channel-count").flatMap(Int.init) }

    /// The bar is being dragged: a film that's a file on this Mac shows the picture under it, the
    /// nearest whole one, ten a second at most. One from the web or a torrent jumps once, when the
    /// bar is let go.
    func peek(at seconds: Double) {
        guard streamed == nil, mpv != nil else { return }
        peeking = true
        guard Date().timeIntervalSince(peeked) > 0.1 else { return }
        peeked = Date()
        command(["seek", String(seconds), "absolute+keyframes"])
    }
    @ObservationIgnored private var peeked = Date.distantPast
    /// The bar is held: where the picture is now isn't where the film has got to, so it isn't
    /// noted, nor taken for the film's end (2026-12-23: held past nine tenths, it was marked
    /// watched, on every device).
    @ObservationIgnored private var peeking = false

    /// How fast it plays (`FilmSpeed`).
    private(set) var speed = 1.0

    func play(atSpeed wanted: Double) {
        speed = wanted
        set("speed", wanted)
    }

    /// The app is quitting with the film open (Quit Completely, a logout, a shutdown): where it is is
    /// noted in full, as if it were shut.
    func noteBeforeQuitting() { remember() }

    func close() {
        remember()
        title = nil
        remembered = nil
        tracks = []
        shut()
    }

    /// The film won't start (`FilmStart`): the player lets it go and says why. Its title stays,
    /// so the player stays on screen with the words until the owner chooses another way or Back.
    func giveUp(_ words: String) {
        problem = words
        buffering = false
        shut()
    }

    /// Play this sound track.
    func chooseSound(_ track: FilmTrack) {
        if let mpv { mpv_set_property_string(mpv, "aid", String(track.id)) }
        readTracks()
    }

    /// Show these subtitles, or none.
    func chooseSubtitles(_ track: FilmTrack?) {
        (subtitlesChosen, comingSubtitles) = (true, nil)
        if let mpv { mpv_set_property_string(mpv, "sid", track.map { String($0.id) } ?? "no") }
        readTracks()
    }

    /// How loud it plays of its own sound while the moon fades it out (`SleepTimer.loudness`): the
    /// owner's sound level isn't touched, and comes back with 1.
    @ObservationIgnored private var softened = 1.0

    func soften(_ loudness: Double) {
        guard loudness != softened else { return }
        softened = loudness
        set("volume", volume * loudness)
    }

    /// Paused, if it's playing.
    func pause() {
        if !paused { togglePause() }
    }

    /// Silenced by M (`FilmKey`, 2026-12-23): the sound it had comes back with the next M, or as soon
    /// as the sound is moved. Never remembered: every film opens with its sound.
    private(set) var silenced = false

    func silence(_ on: Bool) {
        silenced = on
        if let mpv { mpv_set_property_string(mpv, "mute", on ? "yes" : "no") }
    }

    /// S (`FilmKey`): the subtitles that are showing taken off, or with none showing, the standard
    /// language's put on, else the film's first.
    func toggleSubtitles() {
        let own = FilmKey.subtitles(tracks, language: Self.language)
        // A plugin's in the standard language comes before the film's own in another.
        if own != .off, let first = waitingSubtitles.first,
            !subtitleTracks.contains(where: { PluginSubtitles.isIn($0.language, Self.language) })
        {
            return show(first)
        }
        switch own {
        case .on(let track): chooseSubtitles(track)
        case .off: chooseSubtitles(nil)
        // (Not while the film itself is still being found.)
        case .none: if duration > 0 { say("No subtitles have been found for this film.") }
        }
    }

    /// The place last noted: one that hasn't moved since is never noted again (2026-12-23). A film
    /// left paused was noted every ten seconds, and as it was shut, each time as watched just now:
    /// so what had been watched of it on another device since was lost here, and then everywhere.
    @ObservationIgnored private var noted: Double?
    /// The place last noted in full (`remember(full:)`): what the history and the film's own place
    /// have. A note in passing doesn't count for it, so a pause just after one is still noted.
    @ObservationIgnored private var notedFully: Double?

    /// Note where the film has got to, for the next time it's opened. In full (a pause, its end,
    /// the film shut or opened again) the history and the film's own place take it; in passing,
    /// every ten seconds while it plays, only the app's small note does (`PlaceNow`, 2026-12-23:
    /// each was the whole history and every film's place written out, a megabyte and more).
    private func remember(full: Bool = true) {
        guard let remembered, duration > 0, !peeking, !said.isInDoubt || wholeRead || ended else { return }
        guard full else {
            guard FilmPositions.hasMoved(time, since: noted) else { return }
            noted = time
            // A file with no title known has no note of the app's to cover it (a quit that doesn't
            // shut the player, or a crash, would lose up to the last pause): kept here, as before.
            if onPlace?(time, weighedLength, false) != true {
                var places = FilmPositions.saved()
                places.watched(remembered, to: time, of: weighedLength, subtitlesLater: subtitlesLater)
                places.save()
            }
            return
        }
        guard FilmPositions.hasMoved(time, since: notedFully) else { return }
        (noted, notedFully) = (time, time)
        _ = onPlace?(time, weighedLength, true)
        var places = FilmPositions.saved()
        places.watched(remembered, to: time, of: weighedLength, subtitlesLater: subtitlesLater)
        places.save()
        // Moved along the bar while it's paused: this is the newest word on where it is, and its own
        // note isn't another device's (`togglePause`).
        if paused { pausedAt = Date() }
    }

    private func text(_ name: String) -> String? {
        guard let mpv, let found = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(found) }
        return String(cString: found)
    }

    private func readTracks() {
        guard mpv != nil, let count = text("track-list/count").flatMap(Int.init) else { return }
        var found: [FilmTrack] = []
        for index in 0..<count {
            let at = "track-list/\(index)"
            guard let kind = text("\(at)/type").flatMap(FilmTrack.Kind.init(rawValue:)),
                let id = text("\(at)/id").flatMap(Int.init)
            else { continue }
            found.append(
                FilmTrack(
                    id: id, kind: kind, title: text("\(at)/title"), language: text("\(at)/lang"),
                    selected: text("\(at)/selected") == "yes"))
        }
        if found != tracks { tracks = found }
        if !toldTracks, duration > 0, !found.isEmpty {
            toldTracks = true
            onTracks?()
        }
        tuneVoices()
    }

    /// Hears that a paused film is to play on: where to carry on from, if it has been watched further,
    /// or gone back to, on another device since it was paused (`FilmPositions.elsewhere`).
    @ObservationIgnored var onPlayingOn: ((_ time: Double, _ since: Date) -> Double?)?
    @ObservationIgnored private var pausedAt = Date.distantPast
    /// "Carried on from 1:20:00, where another device left it.", for a few seconds (`say`).
    private(set) var carriedOn: String?

    /// Play was pressed on its last picture, where the moon's After This Episode left it paused: whether the
    /// app has gone on from there (2026-12-29: it did nothing).
    @ObservationIgnored var onPlayAtEnd: (() -> Bool)?

    func togglePause() {
        if paused, ended, onPlayAtEnd?() == true { return paused = false }
        if paused, let place = onPlayingOn?(time, pausedAt), place < duration {
            seek(to: place)
            (noted, notedFully) = (place, place)
            say(FilmPositions.carriedOn(from: place))
        } else if !paused {
            remember()  // where it's left, for the other devices, before anything moves on there
            pausedAt = Date()
        }
        paused.toggle()
        var flag: Int32 = paused ? 1 : 0
        if let mpv { mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &flag) }
    }

    func seek(to seconds: Double) {
        peeking = false
        skipping = Skipping(from: time, to: seconds)
        if paused { pausedAt = Date() }  // moved by hand: newer than any device's place
        time = seconds
        command(["seek", String(seconds), "absolute"])
    }

    /// A skip button's (`FilmSkip`): by keyframes, but to the very place in the film's last minute.
    func skip(_ seconds: Double) {
        // Pressed again before the clock has moved: on from where the last press goes (2026-12-26: three
        // quick ones a hundred seconds from the end were each judged from there).
        let from = seconds > 0 ? max(time, skipping?.to ?? time) : time
        guard let move = FilmSkip.move(seconds, from: from, length: duration) else { return }
        if case .to(let place) = move { return seek(to: place) }
        peeking = false
        skipping = Skipping(from: time, to: from + seconds)
        if paused { pausedAt = Date() }
        command(["seek", String(seconds), "relative"])
    }

    /// A developer's check (`Bench`'s `skip=`): the film moved this far, `presses` times a fifth of a
    /// second apart, by `how`: `button`, `key` (an arrow), `bar`, or mpv's own word for it (`relative`,
    /// `relative+exact`…). Where it went by the player's own clock, and how long until it played on.
    func measureSkip(_ seconds: Double, presses: Int, how: String) async -> String {
        func number(_ name: String) -> Double? {
            var value = 0.0
            guard let mpv, mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &value) >= 0 else { return nil }
            return value
        }
        func flag(_ name: String) -> Bool {
            var value: Int32 = 0
            guard let mpv, mpv_get_property(mpv, name, MPV_FORMAT_FLAG, &value) >= 0 else { return false }
            return value != 0
        }
        guard let from = number("time-pos"), presses > 0 else { return "no film is playing" }
        let readTo = number("demuxer-cache-time") ?? 0
        var pressed = Date()
        for press in 1...presses {
            if press > 1 { try? await Task.sleep(for: .milliseconds(200)) }
            pressed = Date()
            switch how {
            case "button": skip(seconds)
            case "key": self.press(seconds < 0 ? .back : .forward)
            case "bar": seek(to: (number("time-pos") ?? from) + seconds)
            default: command(["seek", String(seconds), how])
            }
        }
        // Moved, and playing on: its clock is somewhere else and going forward by itself.
        var landed: Double?
        while Date().timeIntervalSince(pressed) < 40, !ended {
            try? await Task.sleep(for: .milliseconds(10))
            guard !flag("seeking"), !flag("core-idle"), let now = number("time-pos"),
                abs(now - from) > min(1.5, abs(seconds) / 2)
            else { continue }
            guard let first = landed else { landed = now; continue }
            if now > first { break }
        }
        let took = Date().timeIntervalSince(pressed)
        guard let landed else {
            return String(format: "from %.2f by %@: %@ after %.1f s", from, how, ended ? "at its end" : "not playing", took)
        }
        return String(
            format: "from %.2f, %d × %+.0f s by %@: went %+.2f s, to %.2f, and played on after %.2f s; "
                + "what had been read reached %+.1f s from there; decoding: %@",
            from, presses, seconds, how, landed - from, landed, took, readTo - from, text("hwdec-current") ?? "?")
    }

    // MARK: a stream that ended part way, opened again

    /// A film from a web address that the player took for ended part way is opened again
    /// where it stopped, with the sound and subtitles it had (2026-12-17). The player (FFmpeg,
    /// inside mpv) asks again four times when an answer is cut short, after 0, 1, 3 and 7 s,
    /// and the fifth cut short makes it take the film for ended there: from then on it holds
    /// what it has read as the whole film, and asks for nothing more, not when the rest has
    /// come, not at a jump either way, not when Play is pressed. The owner that evening: an
    /// episode arriving from a torrent, the engine waiting on a piece the Mac's busy disk was
    /// slow to give, stopped dead at that piece nine minutes later, "even if i backtrack, and
    /// press play, or tryh to fastforward the show". (The engine no longer cuts an answer
    /// short for a piece that's only slow: `torrents._Joined._piece`.) Once every ten
    /// seconds at most, and three times at most at the same place: a film whose length its
    /// file overstates ends there each time, and is then left on its last picture, as before.
    /// One that can't be opened again is tried again (`openAgain`).
    private func reopen(_ location: String) {
        let now = Date()
        var times = 1
        if let last = reopened {
            if now.timeIntervalSince(last.when) < 10 { return }
            if abs(time - last.place) < 5 { times = last.times + 1 }
            if times > 3 { return }  // (`times` stays at three: left where it stopped)
        }
        reopened = (time, now, times)
        var options = [String(format: "start=%.2f", time)]
        if let sound = text("aid") { options.append("aid=\(sound)") }
        // A file the owner added isn't in the film: it's added again once it's open (`look`).
        addedShowing = text("current-tracks/sub/external-filename")
        if addedShowing == nil, let subtitles = text("sid") { options.append("sid=\(subtitles)") }
        Self.log.notice(
            "A film from a web address was taken for ended at \(Int(self.time), privacy: .public) s of \(Int(self.duration), privacy: .public): opened again there")
        if Bench.isOn { Bench.say("BENCH film: taken for ended at \(Int(time)) s of \(Int(duration)): opened again there") }
        remember()  // while its length is known: nothing is noted until it plays again
        coming = (location, options, now, now)
        load(location, options)
        // Its length is read afresh: until then the spinner shows, and if it can't be opened
        // again, it's tried again (`look`). One that was the film's own isn't doubted again.
        (duration, said, wholeRead) = (0, FilmLength(openedAt: said.isSoFar ? time : 0), false)
    }

    private func load(_ location: String, _ options: [String]) {
        // Paused by the owner, or not: the player paused itself at what it took for the end.
        // (Given with the film, not before it: unpaused there, it met the same end and paused
        // itself again before the film was opened again, found in the unseen copy.)
        let all = options + [paused ? "pause=yes" : "pause=no"]
        command(["loadfile", location, "replace", "-1", all.joined(separator: ",")])
    }

    /// The film couldn't be opened again where it stopped: once more, ten seconds after the
    /// last try, for three minutes; then the app is told, and offers another way.
    private func openAgain() {
        guard let now = coming else { return }
        connectionLost = true
        buffering = true
        if Date().timeIntervalSince(now.since) > 180 {
            coming = nil
            Self.log.notice("A film from a web address couldn't be opened again in three minutes")
            let words = FilmStart.lost
            if let onLost { onLost(words) } else { (problem, buffering) = (words, false) }
        } else if Date().timeIntervalSince(now.tried) >= 10 {
            coming?.tried = Date()
            load(now.location, now.options)
        }
    }

    // MARK: a skip that's slow, noted

    /// A jump along the film (an arrow, a ±10 button, the bar) under way: when it began,
    /// and how long of it was spent waiting for the film's bytes. A jump that takes more than
    /// two seconds to play on is noted in macOS's log (subsystem `org.musicorganizer.app`,
    /// category `film`), with what it was waiting for, so its cause can be read afterwards:
    /// the owner, 2026-10-22, "it still gets stuck for about 5 seconds when skipping time",
    /// which couldn't be made to happen on this Mac (0.35 to 1 s, local and from a torrent).
    private struct Skipping {
        let began = Date()
        let from: Double
        let to: Double
        var waitingForBytes = 0.0
    }
    @ObservationIgnored private var skipping: Skipping?
    private static let log = Logger(subsystem: "org.musicorganizer.app", category: "film")

    /// Looked at with the rest, four times a second: is the jump over, and was it slow?
    private func lookAtSkip(waitingForBytes: Bool) {
        guard var jump = skipping, let mpv else { return }
        // Waiting for the film's bytes: paused for them, or what has been read of the film
        // doesn't reach where the jump went yet (mpv doesn't call a jump's wait buffering).
        var readTo = 0.0
        let known = mpv_get_property(mpv, "demuxer-cache-time", MPV_FORMAT_DOUBLE, &readTo) >= 0
        let arriving = waitingForBytes || (known && readTo < jump.to + 0.5)
        if arriving { jump.waitingForBytes += 0.25 }
        var seeking: Int32 = 0
        mpv_get_property(mpv, "seeking", MPV_FORMAT_FLAG, &seeking)
        var restarting: Int32 = 0
        mpv_get_property(mpv, "core-idle", MPV_FORMAT_FLAG, &restarting)
        let took = Date().timeIntervalSince(jump.began)
        // Over once it's playing again (or paused by the owner, or a minute has gone).
        guard (seeking == 0 && (restarting == 0 || paused) && !waitingForBytes) || took > 60 else {
            skipping = jump
            return
        }
        skipping = nil
        guard took > 2 else { return }
        let decoding = text("hwdec-current") ?? "?"
        let sound = SoundOutput.current().map { "\($0.name), \(String(format: "%.2f", $0.delay)) s behind" } ?? "?"
        Self.log.notice(
            "A jump from \(Int(jump.from), privacy: .public) s to \(Int(self.time), privacy: .public) s took \(took, format: .fixed(precision: 1), privacy: .public) s: \(jump.waitingForBytes, format: .fixed(precision: 1), privacy: .public) s of it waiting for the film's bytes; decoding: \(decoding, privacy: .public); sound: \(sound, privacy: .public)")
    }

    /// One of the player's keys: the space bar, or an arrow (`PlayerKey` in the Kit).
    func press(_ key: PlayerKey) {
        switch key {
        case .playPause: togglePause()
        case .louder, .quieter: volume = key.volume(from: volume, full: 100)
        case .back, .forward:
            if let place = key.place(from: time, length: duration) { seek(to: place) }
        }
    }

    // MARK: talking to mpv

    /// The Mac's screen stays on while a film plays, and not while it's paused, waits at its end or
    /// couldn't be opened (2026-12-23: nothing held it, so a Mac set to turn its screen off did so in
    /// the middle of a film).
    @ObservationIgnored private var screenOn: NSObjectProtocol?
    /// Since when it has been waiting for more of itself (`ScreenLit`).
    @ObservationIgnored private var waitingSince: Date?

    private func keepScreenOn(_ on: Bool) {
        if on, screenOn == nil {
            screenOn = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleDisplaySleepDisabled], reason: "A film is playing")
        } else if !on, let held = screenOn {
            ProcessInfo.processInfo.endActivity(held)
            screenOn = nil
        }
    }

    private func shut() {
        keepScreenOn(false)
        waitingSince = nil
        clock?.invalidate()
        clock = nil
        if let mpv {
            self.mpv = nil
            surface.detach()  // before the player goes: its drawing belongs to it
            // Off the main thread: stopping waits for the picture's last frame.
            let address = Int(bitPattern: mpv)
            DispatchQueue.global().async { mpv_terminate_destroy(OpaquePointer(bitPattern: address)) }
        }
    }

    /// Read where the film is. Asked four times a second, which is plenty for a slider.
    private func look() {
        guard let mpv else { return }
        waitingSince = buffering ? waitingSince ?? Date() : nil
        keepScreenOn(ScreenLit.isHeld(moves: !paused && !ended && problem == nil, waitingSince: waitingSince))
        var seconds = 0.0
        if mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &seconds) >= 0 { time = seconds }
        var length = 0.0
        if mpv_get_property(mpv, "duration", MPV_FORMAT_DOUBLE, &length) >= 0 {
            duration = length
            if coming == nil { said.said(length, at: time) }  // (while it's opened again, mpv still answers for the one before)
        }
        // (Once it has been: gone back into from its end, it's still as long as that. 2026-12-30.)
        if said.isSoFar, !wholeRead { wholeRead = isWholeRead(mpv) }
        var waiting: Int32 = 0
        mpv_get_property(mpv, "paused-for-cache", MPV_FORMAT_FLAG, &waiting)
        var idle: Int32 = 0
        mpv_get_property(mpv, "core-idle", MPV_FORMAT_FLAG, &idle)
        // (One whose length is never known isn't looking for its film once it has played and is paused.)
        buffering = waiting != 0 || (duration == 0 && idle != 0 && !(paused && time > 0))
        lookAtSkip(waitingForBytes: waiting != 0)
        // Nothing loaded any more and it never had a length: it couldn't be opened.
        var nothing: Int32 = 0
        mpv_get_property(mpv, "idle-active", MPV_FORMAT_FLAG, &nothing)
        var atEnd: Int32 = 0
        let endKnown = mpv_get_property(mpv, "eof-reached", MPV_FORMAT_FLAG, &atEnd) >= 0
        if let coming {
            // Being opened again (`reopen`). It's open once it has a length and isn't at an end:
            // for a moment after it's asked for, mpv still answers for the film as it was, and
            // that one is at what it took for its end (2026-12-23, found on the iPad: its length
            // was taken for the new one's, and a try that then failed stood there for good). Still
            // at an end five seconds on, it's the new one: the file stops there.
            let atItsOwnEnd = Date().timeIntervalSince(coming.tried) > 5
            guard nothing == 0, duration > 0, endKnown, atEnd == 0 || atItsOwnEnd else {
                (duration, buffering) = (0, true)
                if nothing != 0 { openAgain() }
                return
            }
            (self.coming, connectionLost) = (nil, false)
            addSubtitlesBack()
        }
        if nothing != 0, duration == 0 {
            // Why, where it can be told: its disk was taken out, or it was deleted, since its page was
            // read (2026-12-29: a downloaded video, or one on Videos → 18+, only said it couldn't be opened).
            if problem == nil {
                let gone = file.flatMap { FileManager.default.fileExists(atPath: $0) ? nil : FilmStart.fileGone($0) }
                problem = gone ?? "This film couldn't be opened."
            }
            buffering = false
        }
        // The film has played to its end (it stays on its last frame: `keep-open`). Only
        // near its real end (its last minute or so, and never more than its last tenth):
        // a film whose stream stopped part way is left where it stopped, not taken for
        // finished and shut; and one from a web address is opened again there (`reopen`).
        let nearItsEnd = FilmEnd.isReached(time: time, length: duration)
        // Gone back from its end, where it waited for the next episode or the owner: it isn't at its end
        // now. The player paused itself there (`keep-open`), and plays on unless the owner has paused it.
        if ended, endKnown, atEnd == 0 {
            ended = false
            var off: Int32 = 0
            if !paused { mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &off) }
            onGoneBack?()
        }
        if atEnd != 0, duration > 0 || nothing == 0, nearItsEnd, !ended, !peeking {
            ended = true
            remember()
            onEnded?()
        } else if atEnd != 0, duration > 0, !nearItsEnd, !ended {
            if let streamed {
                reopen(streamed)
            } else if problem == nil, let file, !FileManager.default.fileExists(atPath: file) {
                remember()  // its place, for when the disk is back
                problem = FilmStart.fileGone(file)
            }
        }
        // Once a second: its tracks (they arrive with the film). Every ten: where it is.
        looks += 1
        if looks % 4 == 0 { readTracks() }
        if looks % 40 == 0 { remember(full: false) }
    }

    /// Whether the player has read all of the film (`demuxer-cache-state`'s "eof").
    private func isWholeRead(_ mpv: OpaquePointer) -> Bool {
        var state = mpv_node()
        guard mpv_get_property(mpv, "demuxer-cache-state", MPV_FORMAT_NODE, &state) >= 0 else { return false }
        defer { mpv_free_node_contents(&state) }
        guard state.format == MPV_FORMAT_NODE_MAP, let map = state.u.list?.pointee else { return false }
        for index in 0..<Int(map.num) {
            guard let key = map.keys[index], String(cString: key) == "eof" else { continue }
            return map.values[index].format == MPV_FORMAT_FLAG && map.values[index].u.flag != 0
        }
        return false
    }

    private func set(_ name: String, _ value: Double) {
        guard let mpv else { return }
        var value = value
        mpv_set_property(mpv, name, MPV_FORMAT_DOUBLE, &value)
    }

    /// False when the player refused it (a file it can't read, say).
    @discardableResult
    private func command(_ words: [String]) -> Bool {
        guard let mpv else { return false }
        var pointers: [UnsafePointer<CChar>?] = words.map { UnsafePointer(strdup($0)) }
        pointers.append(nil)
        let answer = mpv_command(mpv, &pointers)
        for pointer in pointers { free(UnsafeMutablePointer(mutating: pointer)) }
        return answer >= 0
    }
}

/// Where the film is drawn: the player's own view, the size SwiftUI gives it.
struct FilmSurface: NSViewRepresentable {
    let view: FilmGLView

    func makeNSView(context: Context) -> FilmGLView { view }

    func updateNSView(_ view: FilmGLView, context: Context) {}
}

/// A film over the whole window: the picture, and its controls along the bottom, which
/// go away while the mouse rests.
struct FilmPlayerView: View {
    @Environment(AppModel.self) private var model
    @State private var controlsShown = true
    @State private var lastMove = Date()
    /// How wide the menus and the sound are, on the right of the controls.
    @State private var rightWidth: CGFloat = 0
    /// The film's window is in macOS's full screen.
    @State private var fullScreen = false

    var body: some View {
        let film = model.film
        ZStack(alignment: .bottom) {
            Color.black
            FilmSurface(view: film.surface)
            if let stuck = model.stuck {
                wontStart(stuck).frame(maxHeight: .infinity)
            } else if let problem = film.problem {
                Text(problem).foregroundStyle(.white).frame(maxHeight: .infinity)
            } else if film.buffering {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    startingLine
                }
                .frame(maxHeight: .infinity)
            }
            if controlsShown || film.paused || film.problem != nil, model.stuck == nil {
                controls(film)
            }
            if model.askingStillWatching { stillWatching }
        }
        // The ✕ is in the top left corner (the owner, 2026-10-12), with the controls; and
        // an episode's Next Episode in the top right, opposite it (2026-10-15), once the
        // next one is known to be out.
        .overlay(alignment: .topLeading) {
            if controlsShown || film.paused || film.problem != nil {
                CornerClose(help: "Stop the film and go back") { close() }
                    // In full screen, the window's own three buttons above it (2026-10-18),
                    // in the corner the ✕ is measured from.
                    .overlay(alignment: .topLeading) {
                        if fullScreen {
                            FullScreenWindowButtons(
                                close: { model.closeWindow { close() } },  // to the menu bar, with the bear there
                                minimise: { if let window = film.surface.window { model.minimise(window) } },
                                leave: { film.surface.window?.toggleFullScreen(nil) }
                            )
                            .fixedSize()
                        }
                    }
            }
        }
        .overlay(alignment: .topTrailing) {
            // From 95% of an episode, on its own whether the controls show or not (the owner,
            // 2026-11-09: "At 95% of runtime, it offers the play next episode").
            NextEpisodeCorner()
        }
        .overlay(alignment: .top) {
            // Played on after a pause from where another device left it, or why the next episode didn't
            // come: said for a few seconds.
            if let words = film.carriedOn {
                Text(words)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(.top, 24)
                    .allowsHitTesting(false)
            }
        }
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .onContinuousHover { _ in
            lastMove = Date()
            controlsShown = true
        }
        // A double click on the film: into full screen, and out of it again (the owner,
        // 2026-12-17). The player's only click of SwiftUI's own: with a single click inside
        // it (2026-11-09 to 12-17), the double click was never heard. A click is heard by the
        // model, at the press (`installSpaceBar`): the owner is there.
        .onTapGesture(count: 2) { model.toggleFilmFullScreen() }
        // A key that worked the film (space, an arrow) brings the controls up as the
        // mouse does, so the sound's or the film's bar is seen to move.
        .onChange(of: model.keyPresses) {
            lastMove = Date()
            controlsShown = true
            model.ownerIsHere()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            if note.object as? NSWindow === film.surface.window { fullScreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
            if note.object as? NSWindow === film.surface.window { fullScreen = false }
        }
        .task {
            // A film opened in a window that's in full screen already.
            try? await Task.sleep(for: .milliseconds(100))
            fullScreen = film.surface.window?.styleMask.contains(.fullScreen) == true
        }
        .task {
            // The controls go away five seconds after the mouse last moved, and in full
            // screen the pointer goes with them, back at the slightest move (the owner,
            // 2026-10-17: "The mouse should disappear with all the other things on the
            // screen after 5 seconds when using full screen").
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard controlsShown, Date().timeIntervalSince(lastMove) > 5 else { continue }
                controlsShown = false
                if !film.paused, film.problem == nil, NSApp.keyWindow?.styleMask.contains(.fullScreen) == true {
                    NSCursor.setHiddenUntilMouseMoves(true)
                }
            }
        }
        .onDisappear { NSCursor.setHiddenUntilMouseMoves(false) }
    }

    /// Under the spinner, before a torrent's film has started: how long it's been looking and
    /// who's been found (`FilmStart.line`, the owner, 2026-11-11: "finding film" for minutes with
    /// nothing to say why), once a second.
    @ViewBuilder private var startingLine: some View {
        // The way that couldn't play, and the one starting by itself in its place (2026-12-23).
        if model.startingSince != nil, let trying = model.trying {
            Text(trying).font(.callout).foregroundStyle(.white.opacity(0.8))
        }
        if model.startingSince != nil, model.filmTorrent != nil {
            Text(FilmStart.line(model.filmStatus, waited: model.startingWaited))
                .font(.callout).monospacedDigit().foregroundStyle(.white.opacity(0.8))
        } else if model.film.connectionLost {
            Text("The connection to this film was lost. Trying again…")
                .font(.callout).foregroundStyle(.white.opacity(0.8))
        } else if model.filmTorrent != nil, let stopped = model.filmStatus?.stopped {
            // Part way through, its next part isn't coming, and why (2026-12-21).
            Text(stopped).font(.callout).foregroundStyle(.white.opacity(0.8))
        }
    }

    /// A film that won't start (`FilmStart`): said plainly, with another way to play it, once
    /// one is found, and Back (the ✕'s own way: its series' page at that episode, or where it
    /// was opened from).
    private func wontStart(_ stuck: AppModel.Stuck) -> some View {
        VStack(spacing: 14) {
            Text(stuck.words).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            if stuck.trying || stuck.looking {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(
                        stuck.trying
                            ? model.trying ?? (stuck.sameAgain ? "Trying it once more…" : "Trying another way…")
                            : "Looking for another way to play it…")
                }
                .foregroundStyle(.white.opacity(0.8))
            } else if stuck.another == nil {
                Text(FilmStart.noOther(unsure: stuck.unsure)).multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.8))
            }
            HStack(spacing: 18) {
                // Its words say to try again (this Mac's internet): the same way. Else a plugin couldn't
                // be asked: another way is looked for once more.
                let same = FilmStart.triesTheSameAgain(stuck.words)
                if !stuck.trying, same || (stuck.unsure && stuck.another == nil && !stuck.looking) {
                    Button { if same { model.trySameWayAgain() } else { model.lookForAnotherWay(again: true) } } label: {
                        Text("Try Again").font(.body.weight(.semibold)).padding(.horizontal, 22).frame(height: 44)
                    }
                    .buttonStyle(SolidPictureButtonStyle())
                    .help(same ? "Play it this way once more" : "Ask your plugins for another way once more")
                }
                if let another = stuck.another, !stuck.trying {
                    Button { model.tryAnotherWay() } label: {
                        VStack(spacing: 2) {
                            Text("Try Another Way").font(.body.weight(.semibold))
                            Text(FilmStart.describe(another)).font(.caption).opacity(0.8)
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 6)
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(SolidPictureButtonStyle())
                    .help("Play it this way instead")
                }
                Button { close() } label: {
                    Text("Back").font(.body.weight(.semibold)).padding(.horizontal, 22).frame(height: 44)
                }
                .buttonStyle(SolidPictureButtonStyle())
                .help("Stop the film and go back")
            }
            .padding(.top, 4)
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(maxWidth: 560)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
        .padding(24)
    }

    /// "Are you still watching?" over the last picture (the owner, 2026-11-09, for every app: "add
    /// are you still watching on all apps, after 3 episodes"): Continue Watching (Return) plays the
    /// next one, as Next Episode does; Stop shuts the player.
    private var stillWatching: some View {
        ZStack {
            Color.black.opacity(0.6)
            VStack(spacing: 14) {
                Text("Are you still watching?").font(.largeTitle.weight(.bold))
                if let next = model.nextEpisode {
                    Text("Next: " + [next.number, next.title.isEmpty ? nil : next.title].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 14) {
                    Button("Stop") { model.stopWatching() }
                    Button("Continue Watching") { model.keepWatching() }
                        .keyboardShortcut(.defaultAction)
                }
                .controlSize(.large)
                .padding(.top, 8)
            }
            .padding(24)
        }
    }

    private func controls(_ film: FilmPlayer) -> some View {
        VStack(spacing: 8) {
            Text(film.title ?? "").font(.headline).lineLimit(1)
            if let status = model.filmStatus {
                Text(status.line).font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                FilmTimeBar()
            }
            // Play and pause in the very middle, whatever is on the right: as much room
            // is left empty on the left as the menus and the sound take on the right.
            // In a narrow window that room gives way first, so nothing is ever drawn
            // over anything else (laid over each other, as these were for two days,
            // Play sat on top of the sound-track menu in a window 900 points wide).
            HStack(spacing: 18) {
                Color.clear.frame(maxWidth: rightWidth, maxHeight: 1)
                Spacer(minLength: 0)
                // An episode's Previous Episode and Next Episode (the owner, 2026-11-09, for
                // every app: "There should always be a button to skip to the next episode. incase
                // it was loaded incorrectly ... This button is not considering the time of the
                // show. A previous episode and after button"): whenever the controls show, each
                // by the next-episode rule. Next Episode's own button from 95% stays as it is.
                if model.previousEpisode != nil {
                    Button("Previous Episode", systemImage: "backward.end.fill") { model.playPreviousEpisode() }
                        .help("Previous Episode")
                        .disabled(model.findingNextEpisode)
                }
                Button("Back 10 Seconds", systemImage: "gobackward.10") { film.skip(-10) }
                Button(film.paused ? "Play" : "Pause", systemImage: film.paused ? "play.fill" : "pause.fill") {
                    film.togglePause()
                }
                .font(.title)
                Button("Forward 30 Seconds", systemImage: "goforward.30") { film.skip(30) }
                if model.nextEpisode != nil {
                    Button("Next Episode", systemImage: "forward.end.fill") { model.playNextEpisode() }
                        .help("Next Episode")
                        .disabled(model.findingNextEpisode)
                }
                Spacer(minLength: 0)
                HStack(spacing: 18) {
                // Each menu is there only when the film has something to choose between
                // (two sound tracks or more; any subtitles), and says which is chosen.
                // With one sound track too, for Clearer Voices (2026-12-23).
                if !film.soundTracks.isEmpty {
                    Menu {
                        if FilmTrack.offersChoice(film.soundTracks, of: .sound) {
                            ForEach(film.soundTracks) { track in
                                Toggle(track.label, isOn: Binding(
                                    get: { track.selected }, set: { _ in film.chooseSound(track) }))
                            }
                            Divider()
                        }
                        Toggle("Clearer Voices", isOn: Binding(
                            get: { film.clearerVoices }, set: { film.setClearerVoices($0) }))
                    } label: {
                        Label(FilmTrack.chosen(film.soundTracks, of: .sound), systemImage: "waveform")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .labelStyle(.titleAndIcon)
                    .font(.callout)
                    .fixedSize()
                    .help("The sound track that's playing. Click to choose another, or for Clearer Voices.")
                }
                if FilmTrack.offersChoice(film.subtitleTracks, of: .subtitles) || !film.waitingSubtitles.isEmpty {
                    Menu {
                        Toggle("Off", isOn: Binding(
                            get: { !film.subtitleTracks.contains(where: \.selected) },
                            set: { _ in film.chooseSubtitles(nil) }))
                        Divider()
                        ForEach(film.subtitleTracks) { track in
                            Toggle(track.label, isOn: Binding(
                                get: { track.selected }, set: { _ in film.chooseSubtitles(track) }))
                        }
                        // From the owner's plugins, fetched when they're chosen.
                        ForEach(film.waitingSubtitles) { one in
                            Toggle(one == film.comingSubtitles ? "\(one.label) (fetching…)" : one.label, isOn: Binding(
                                get: { false }, set: { _ in film.show(one) }))
                        }
                        Divider()
                        SubtitleItems(film: film)
                    } label: {
                        Label(FilmTrack.chosen(film.subtitleTracks, of: .subtitles), systemImage: "captions.bubble")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .labelStyle(.titleAndIcon)
                    .font(.callout)
                    .fixedSize()
                    .help("The subtitles that are showing. Click to choose others, or none.")
                }
                SleepTimerMenu(model: model)
                Button(film.silenced ? "Sound" : "Silence",
                    systemImage: film.silenced ? "speaker.slash.fill" : "speaker.wave.2.fill"
                ) { film.silence(!film.silenced) }
                .help(film.silenced ? "Bring the sound back (M)" : "Silence the film (M)")
                Slider(value: Bindable(film).volume, in: 0...100).levelTint().frame(width: 110)
                Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                    model.toggleFilmFullScreen()
                }
                }
                .fixedSize()
                .background {
                    GeometryReader { room in
                        Color.clear
                            .onAppear { rightWidth = room.size.width }
                            .onChange(of: room.size.width) { _, now in rightWidth = now }
                    }
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .font(.title3)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(.black.opacity(0.6))
    }

    private func close() {
        model.leaveFilm()
    }

    /// Seconds as a film's clock: 1:02:03, or 2:03 under an hour; a time before the start is
    /// 0:00. The Kit's own clock (`clockTime`), which shows "–:––" for a time that isn't a real
    /// number: `Int()` of one, as this did by itself until 2026-11-16, stops the app.
    static func clock(_ seconds: Double) -> String {
        clockTime(max(seconds, 0))
    }
}

/// The moon among the player's buttons (`SleepTimer`, 2026-12-23): Off, After This Episode (an
/// episode only), In 30 Minutes, In 60 Minutes; while it's on, the time left beside it.
private struct SleepTimerMenu: View {
    let model: AppModel

    var body: some View {
        let timer = model.sleepTimer
        let menu = Menu {
            choice("Off", on: timer == nil) { model.setSleepTimer(nil) }
            if model.playingAnEpisode {
                choice("After This Episode", on: timer?.kind == .afterThisEpisode) {
                    model.setSleepTimer(.afterThisEpisode)
                }
            }
            ForEach(SleepTimer.choices, id: \.self) { minutes in
                choice("In \(minutes) Minutes", on: timer?.kind == .minutes(minutes)) {
                    model.setSleepTimer(.minutes(minutes))
                }
            }
        } label: {
            if let timer {
                Label(timer.label(left: model.sleepLeft), systemImage: "moon.fill").monospacedDigit()
            } else {
                Label("Sleep Timer", systemImage: "moon")
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(timer == nil ? "Pause the film later: after this episode, or in 30 or 60 minutes" : "The sleep timer")
        if timer == nil {
            menu.labelStyle(.iconOnly)
        } else {
            menu.labelStyle(.titleAndIcon).font(.callout)
        }
    }

    /// Ticked when it's the one on; chosen again, a time starts again from now.
    private func choice(_ words: String, on: Bool, _ choose: @escaping () -> Void) -> some View {
        Toggle(words, isOn: Binding(get: { on }, set: { _ in choose() }))
    }
}

/// What can be done with a film's subtitles beside choosing them (2026-12-23): in the player's
/// subtitles menu, and in Controls in the menu bar, where they are for a film with none of its own.
struct SubtitleItems: View {
    let film: FilmPlayer

    var body: some View {
        if film.subtitleTracks.contains(where: \.selected) {
            if let words = SubtitleTiming.words(film.subtitlesLater) { Text(words) }
            Button("Half a Second Later") { film.moveSubtitles(1) }
            Button("Half a Second Earlier") { film.moveSubtitles(-1) }
            if film.subtitlesLater != 0 { Button("As They Came") { film.moveSubtitles(0) } }
            Divider()
        }
        Button("Add a Subtitle File…") { choose() }
            .disabled(film.problem != nil)  // the film couldn't be opened, or was let go
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ["srt", "ass", "ssa", "vtt", "sub"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsOtherFileTypes = true
        panel.message = "Choose subtitles for “\(film.title ?? "this film")”. The file is only read."
        if panel.runModal() == .OK, let file = panel.url, film.isOpen { film.addSubtitles(file) }
    }
}

/// Where the film is, its bar and how long it is. A view of its own (2026-12-23), as Next
/// Episode's corner is: the place changes four times a second, and until then the whole player,
/// its menus and buttons too, was worked out again each time.
private struct FilmTimeBar: View {
    @Environment(AppModel.self) private var model
    @State private var dragging: Double?

    var body: some View {
        let film = model.film
        Text(FilmPlayerView.clock(dragging ?? film.time)).monospacedDigit()
        Slider(
            value: Binding(
                get: { dragging ?? film.time },
                set: {
                    dragging = $0
                    film.peek(at: $0)
                }),
            in: 0...max(film.duration, 1)
        ) { editing in
            if !editing, let dragging {
                film.seek(to: dragging)
                self.dragging = nil
            }
        }
        .levelTint()
        .disabled(film.duration == 0)
        Text(FilmPlayerView.clock(film.duration)).monospacedDigit()
    }
}

/// An episode's Next Episode, once the film has got to where it's offered.
private struct NextEpisodeCorner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let next = model.nextEpisode, !model.askingStillWatching,
            NextEpisode.isOffered(time: model.film.time, duration: model.film.weighedLength)
        {
            NextEpisodeButton(next: next, finding: model.findingNextEpisode) { model.playNextEpisode() }
        }
    }
}

/// The ✕ in the top left corner of a picture that has the window or the whole screen: a
/// film, a video (the owner, 2026-10-12: "the X appears in the top left,
/// not the bottom left"). It's a little way down from the corner: in a window, clear of
/// the window's own red, yellow and green buttons; in full screen, clear of the edge
/// where macOS brings its menu bar down when the pointer touches it.
struct CornerClose: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.title3.weight(.bold))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(SolidPictureButtonStyle())
        .help(help)
        .padding(.leading, 20)
        .padding(.top, 56)
    }
}

/// The window's three buttons (close, minimise, leave full screen) over a picture that has
/// the whole screen, where macOS keeps its own out of sight: they come with the controls
/// when the mouse moves and go with them (the owner, 2026-10-18: "When in fullscreen it
/// should have the 3 button, exit, minimize, maximise, only when the mouse is moved and
/// disappears"). macOS shows its own only when the pointer touches the top edge, in the
/// strip across the top that's kept hidden over a picture (`AppModel.tidyFullScreenTopBar`),
/// so these are drawn as macOS draws them, in the corner where they'd be.
struct FullScreenWindowButtons: View {
    let close: () -> Void
    let minimise: () -> Void
    let leave: () -> Void
    @State private var hovering = false

    var body: some View {
        // 20 points from one's middle to the next, as macOS spaces its own (each is 12
        // across, with 2 more around it to hit).
        HStack(spacing: 4) {
            light(Color(red: 1, green: 0.373, blue: 0.341), "xmark", "Close the window", close)
            light(Color(red: 0.996, green: 0.737, blue: 0.180), "minus", "Minimise the window", minimise)
            light(
                Color(red: 0.157, green: 0.784, blue: 0.251), "arrow.down.right.and.arrow.up.left",
                "Leave full screen", leave)
        }
        // Their marks show while the pointer is over any of them, as macOS's do.
        .onHover { hovering = $0 }
        .padding(.leading, 20)
        .padding(.top, 18)
    }

    private func light(_ colour: Color, _ mark: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(colour)
                .overlay(Circle().strokeBorder(.black.opacity(0.18), lineWidth: 0.5))
                .overlay {
                    Image(systemName: mark)
                        .font(.system(size: 7, weight: .heavy))
                        .foregroundStyle(.black.opacity(0.55))
                        .opacity(hovering ? 1 : 0)
                }
                .frame(width: 12, height: 12)
                .padding(2)  // a little more to hit than to see
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

/// A film's Next Episode, in the top right corner, opposite the ✕ (the owner, 2026-10-15:
/// "add a button on series pages to go to next episode. can be on opposite side of the X").
/// It plays the next episode the way the next one plays by itself (`NextEpisode`).
struct NextEpisodeButton: View {
    let next: MediaDetails.Video
    /// Its ways to play are being looked for.
    let finding: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text("Next Episode").font(.body.weight(.semibold))
                if finding {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "forward.end.fill")
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 44)
        }
        .buttonStyle(SolidPictureButtonStyle())
        .disabled(finding)
        .help("Play " + ([next.number, next.title.isEmpty ? nil : next.title].compactMap { $0 }.joined(separator: " · ")))
        .padding(.trailing, 20)
        .padding(.top, 56)
    }
}

/// A button over a picture that looks like one you can press (the owner, 2026-10-15: "Give
/// X and that button a solid pressable button"): solid, edged, lighter under the pointer,
/// and pressed in while it's held. The picture is always dark, so it's always light on dark.
struct SolidPictureButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Solid(label: configuration.label, pressed: configuration.isPressed)
    }

    private struct Solid<Label: View>: View {
        let label: Label
        let pressed: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            label
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.6))
                .background(Capsule().fill(Color(white: pressed ? 0.1 : hovering ? 0.3 : 0.2)))
                .overlay(Capsule().strokeBorder(.white.opacity(hovering ? 0.6 : 0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.55), radius: pressed ? 1 : 5, y: pressed ? 0 : 2)
                .scaleEffect(pressed ? 0.93 : 1)
                .animation(.easeOut(duration: 0.08), value: pressed)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
        }
    }
}
