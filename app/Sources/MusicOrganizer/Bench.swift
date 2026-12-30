import AppKit
import os

/// A developer's check, like `Snapshot`: how long the app can't answer after each click.
/// With `MUSICORG_BENCH=<steps>` the app takes the steps by itself once the library has
/// loaded, writes how long its main thread was busy after each to the error stream
/// ("BENCH favourites 412 ms, longest 380"), and quits. A change to the pages is
/// measured with it, the same way each time.
///
/// The steps have commas between them. Each is a page's saved name (`SidebarItem.key`:
/// "songs", "favourites", "youtube", "home", "settings"…), or one of:
///
/// - `search=<words>`: the library search with these words in it (`search=` shuts it)
/// - `finder=<words>`: these words in Music Finder's search box, as if typed (not searched for)
/// - `remove=library`: the newest download taken out of the library, its file kept (never
///   on a library that matters: it's what Delete from Library does after the owner's yes)
/// - `putback`: the newest song in Settings → Deleted Items put back (its Undo); the
///   section has to have been opened first (`settings=deleted`)
/// - `sort=<column>`: the song table showing, sorted by this column (`sort=-year`: backwards)
/// - `select=<row>+<row>`: these rows of it selected
/// - `column=<name>`: this column of it shown, or hidden if it's showing
/// - `stretch=<column>@<points>`: the line after this column's heading dragged this far, as a
///   hand drags it (`stretch=title@-120`: the title narrower), and every width written out
/// - `menu=<row>`: this row right-clicked; the menu's items are written out, and it isn't opened;
///   `menu=<row>|<item>`: that item of it chosen, as a click on it does (`menu=1|Edit Details…`), one
///   in a menu inside it by the way to it (`menu=1|Add to Playlist > Test`)
/// - `fill=<n>|<words>`: these words put in place of what's in the nth box of the sheet that's up
///   (from 1, from the top), as typing over it does
/// - `answer=<button>`: this button of the question that's up pressed ("Delete Playlist")
/// - `dragover=<row>+<row>@<x>x<y>`: these rows of the song list held over this spot of the window, as
///   a drag by hand holds them (a playlist in the sidebar marks itself); `letgo`: dropped there
/// - `gaps`: from here on, the silence between one song and the next written out, by the player's
///   own clock
/// - `scroll=<row>`: the table scrolled to this row
/// - `heart=<row>`: this row's heart clicked
/// - `drag=rows`: how many rows can be dragged, and what the first carries, written out
/// - `move=<row>+<row>@<row>`: these rows dropped above that row of their own list, as a drag
///   by hand ends (a playlist in its own order takes it; any other list says it isn't allowed)
/// - `first=<x>x<y>`: whether the thing at this spot of the window (points from its top
///   left, as a picture of it shows) takes the click that brings the app forward
/// - `click=<x>x<y>`: the mouse pressed and let go at this spot, as a click by hand arrives
///   (with the unseen copy, which is never in front, that's a click on an app behind
///   another; it works the pages' own lines and buttons, but a song list's rows don't
///   answer a made-up press at all, in front or not); with a sheet up, a spot of the sheet's
/// - `pull=<x>x<y>@<x>x<y>`: whatever is at the first spot dragged to the second and held there, for the
///   pages SwiftUI draws (the Downloads page's lines); then `letgo`
/// - `rightclick=<x>x<y>[|<item>]`: the right-click menu at this spot, written out without being shown,
///   and that item of it chosen
/// - `double=<x>x<y>`: a double click at this spot, as one by hand arrives (a film's double
///   click asks for full screen, which the unseen copy only writes out)
/// - `down=<points>`: the page that's showing (one that isn't a song list) scrolled down
///   this far, and how long it is written out
/// - `windownet`: the last step: the main window closed for good and made again by the net for a
///   window SwiftUI didn't make as the app started (`MainWindowNet`); whether it showed
/// - `size=<w>x<h>`: the window dragged to this size in twelve steps, and how long a
///   step took written out
/// - `settings=<part>`: the Settings page gone to this group ("profile", "player", "plugins",
///   "sync", "general") or part of one ("play", "downloads", "lyrics", "addons", "sharing",
///   "deleted", "moving", "look", "legal", "paste"), with the Settings page showing
/// - `flip=<key>`: a yes-or-no setting switched over, by its saved name
/// - `fullscreen`: the window sent into macOS's full screen, or brought out of it, as the
///   green button does it (only a copy that's seen can: it takes the whole screen)
/// - `windows`: from here on, every change to the app's own windows written out (which
///   there are, where, how see-through, whether what's in them is hidden), with the
///   moments full screen begins and ends; and for four seconds after each such moment,
///   how much of macOS's strip across the top of a full screen is drawn, and what's
///   across the top of the picture macOS shows while the window grows (with
///   `MUSICORG_WINDOW_SHOTS=<folder>`, small pictures of that are saved there)
/// - `openfilm`, `closefilm`: the film named by `MUSICORG_BENCH_FILM` opened silently (as
///   one opened with the window in full screen already), and the open film shut. Several
///   named, with spaces between them: the next at each `openfilm`; a web address is opened
///   as a torrent's or a plugin's is
/// - `makelibrary`, as the first step: Make a New Library pressed on a first start with none
///   (only with a scratch home: `HOME` and `CFFIXED_USER_HOME` set, so it's made in that
///   Music folder), and once it's open, where it is written out
/// - `rebuild`, as the first step: Rebuild the Index pressed on the page of a library that won't
///   open for its index (only with a scratch library whose `index.sqlite` was spoiled for it)
/// - `sound=<n>`, `subs=<n>`, `subs=off`: the film's nth sound track or subtitles chosen (from
///   1, in the menu's order), or none, as its menus do
/// - `picture`: a song's video given the whole screen, or brought back, as
///   its Full Screen button does it
/// - `bear`, `nobear`: the loading screen put back over the page that's showing, as while the
///   app gets ready, or taken away (what a click or a key does then)
/// - `redbutton`, `quitkey`, `reopen`: the window's red button clicked, ⌘Q, and the app opened
///   again from the Finder (macOS's question to the app's delegate); with the bear in the menu
///   bar (2026-11-30) the first two put the window away and the third brings it back
/// - `openwith=<path>[+<path>…]`: these files opened with the app, as Open With in the Finder or a
///   drop on its icon does. (`MUSICORG_BENCH_OPEN_WITH=<path>`, in the unseen copy: that one handed
///   over before the app has begun, as when it's what starts it.)
/// - `putaside`: two of the app's own files said to be damaged, as the engine says it: each is
///   told in an alert of its own, written out as it is ("BENCH news")
/// - `menubar`: where the window is, whether the engine answers and shares, whether App Nap is
///   held off, and what ⌘W and ⌘Q are in the menus; whether the start was macOS's at login
///   (the app started with `--menu-bar-at-login`, as the agent starts it), whether the window
///   can be seen once it's showing, and whether the app is ready under it
/// - `mouse=top`, `mouse=middle`: the pointer put at the top of the screen, where macOS
///   brings the menu bar down over a full screen, or in its middle (only a copy that's
///   seen: it's the owner's own pointer)
/// - `popups`: every pop-up menu showing in the window, with what it offers and what's chosen
/// - `shot`: a picture of the window as the screen has it, a film's picture included (only a
///   copy that's seen), saved in the folder `MUSICORG_WINDOW_SHOTS` names
/// - `key=<name>`: a key pressed, as one on the keyboard arrives: `space`, `up`, `down`,
///   `left`, `right`, `return`, `esc`, or the film player's `f`, `m` and `s`
/// - `player`: what's in the music player, where it has got to and how loud, whether the big
///   player is open with a picture, what's lined up, and where the arrows' highlight is on a page
///   of cards, written out
/// - `picks`: What's New, Find and Covers & Remixes filled with cards made from the
///   library's own songs, with no look-up; `playpick=<n>`: the nth of them played
///   silently, as a click on its picture does (each time the lyrics panel beside the
///   pages comes or goes, that's written out too)
/// - `type=<letters>`: these letters typed into the page's search box (the widest one
///   showing), one every 150 ms as a hand types them; `enter`: Return pressed in it;
///   `erase`: everything in it deleted
/// - `pick=<item>`: this item chosen in the first pop-up menu showing that offers it, as
///   a click on it does
/// - `lists`: what the Finders' lists are showing (what they were asked with, and their
///   first few titles), written out
/// - `trash=<file name>`: that video file in the Movies folder moved to the Trash, as Move
///   to Trash… does after the owner's yes (never with a Movies folder that matters: only a
///   scratch one, with an engine whose Trash is a stand-in)
/// - `browser=<web address>`: the page opened in the browser window, as Open in Browser
///   does (unseen in the unseen copy); `browserfound`: what the newest window has found,
///   its sizes and what's being saved, written out; `browsersave=<number>@<place>`: the one
///   of that number saved into a place, as its Download does; `browsersaves`: the saves
///   Downloads lists, written out (only ever with a scratch Movies folder)
/// - `moveto=<file name>@<place>`: that video file, anywhere in the Movies folder, moved
///   into `movie`, `series`, `anime`, `video` or `adult`, as Move To does (only ever with a
///   scratch Movies folder)
/// - `go=<page>`: a page of the sidebar shown, as a click on its row does (`go=watchlist`,
///   `go=home`, `go=calendar`): its own work then runs, so the Watchlist and Home read the
///   series' episodes again and what's watched and the "+2" are worked out
/// - `switches=<id>+<id>…@<seconds>`: profiles switched to one after another, that far apart, none
///   waited for to open, as fast clicks in Settings → Profile do; the steps after it carry on once
///   the last one's library has opened (only profiles whose libraries are scratch folders, in a
///   folder for temporary files: `UnseenCopy.isScratch`)
/// - `bigplayer`: a click on the player bar's cover: the big player opened, or put away
/// - `importfolder=<path>`, `importcopy`: Import Playlists → Copy In Song Files' folder chosen, and
///   its Copy In button (only with a scratch library)
/// - `importfile=<path>`: Import Playlists → A File chosen, and its songs looked for
/// - `songplay=<title>`: that song of the library played alone, silently; `songnext=<title>`,
///   `songlast=<title>`: Play Next and Add to Queue in its menu; `songend`: the one playing moved to a
///   second before its end; `songcover=<title>@<picture>`: Edit Details' Choose Cover and Save, and
///   `songdelete=<title>`: Delete from Library, after the owner's yes (both only with a scratch library)
/// - `videos=<id>@<name>@<seconds>|…`: these videos played as themselves, silently, from the first, as a
///   channel's page plays its own; `foundsongs=…`: the same as songs, as Music Finder does; `savevideo` and `saveboth`: the big player's Download Video and
///   Download Both, for what's playing, and how each stands
/// - `nextsong`: Next pressed, wherever its button is (over a picture with the whole screen too)
/// - `refresh`: File → Refresh (⌘R), for the page that's showing
/// - `until=<name>`: goes on once a file of that name is in the folder `MUSICORG_BENCH_GO` names: the
///   script that asked for the steps makes it when it has seen what the last one did
///   (`scripts/check_clicks.py`; 20 seconds at most)
/// - `savevideo`: Download Video for the song that's playing, and what its button says (again: only that)
/// - `library`: the songs listed, which files aren't there, and what a rebuild of the index says
/// - `playkept=<card name>`: that Videos → Movies/Series card's first file played, silently
/// - `playway=<kind>:<id>:<name>:<n>`: Play beside a film's nth way to play on its page, silently
/// - `playall=<series id>:<name>`: Play All on that series' page, silently, by its first episode's
///   first way; `resume=<id>`: that title's card in Continue Watching clicked; `nextepisode`: Next
///   Episode, as the Controls menu has it; `tryanother`: the player's Try Another Way
/// - `snap=<name>`: a picture of the window now, `<name>.png`, and of another window or a sheet
///   `<name>-2.png` and on (with `MUSICORG_SNAPSHOT`)
/// - `sharing=on|off`, `sharingstatus`: Settings → Sync's switch, and what the share says (only an
///   unseen copy, which shares on this computer only)
/// - `codes=<folder>`: Add a Device's code kept fresh in files there, only while the share is on
///   this computer only (127.0.0.1: an unseen copy's)
/// - `likes`: the open profile's hearts, thumbs downs and Watchlist
/// - `recent=<kind>`: Home's Recently Watched of a kind (video, movie, series)
/// - `convert=<file>`, `stopconvert=<file>`, `converting`: a film in the Movies folder converted, its
///   converting stopped, and what each row says (only a scratch Movies folder)
/// - `dropkeep=<name>`: the ✕ beside this film's download in Downloads
/// - `browserstop=<n>`: Stop beside one of the newest browser window's saves
/// - `rebuildnow`: Settings → Downloads → Library index: Rebuild pressed (only a scratch library)
/// - `sleep=<minutes>`, `sleep=episode`, `sleep=off`: the film player's moon menu
/// - `voices`: the Sound menu's Clearer Voices ticked or unticked
/// - `watchlistadd=<kind>:<id>:<name>[:<genre>…]`: that title put on the Watchlist, or taken off,
///   known to the records or not
/// - `trashwatched=<series name>`: what a series' Move Watched Episodes to Trash… asks, written
///   out, and never answered
/// - `watched=<id>`: that episode or film marked watched, or not, as its right-click does
/// - `markcard=<list>:<n>`: the nth card of a Finder's list (`movies`, `series`, `anime`) marked
///   watched, or not if it is, as its right-click menu does; `watchedpage`: the Watchlist's Watched
///   by name, and the names kept only for a mark; `undo`, `redo`: the Edit menu's
/// - `paste=<kind>:<id>:<name>+…`, `pastelist=…`: these titles marked watched, or put on the
///   Watchlist, as a pasted list's are
/// - `pastetext=<line>|<line>…`: these lines put in Paste a List's Mark as Watched box
/// - `recentremove=<id>`: Home's Recently Watched, Remove From This Row
/// - `child=<profile id>`: that profile made a child's, or not one any more, as Settings → Profile does,
///   and the plugins then listed (only with a scratch library)
/// - `plugin=<address>`: that plugin added, or taken out if it's in the list, as Settings → Plugins does
///   (only with a scratch library)
/// - `rating=<profile id>+<rating>`: that rating ticked or unticked for a child's profile
/// - `nosuggest=<n>`: Don't Suggest This on What's New's nth card (after `picks`)
/// - `profile=<id>`: another profile switched to, as Settings → Profile does (only one whose
///   library is a scratch folder)
/// - `records`: the profile in use, and how much of what's watched and liked it has (and what has
///   a thumbs down, what's hearted, and what the Watchlist and New Episodes come to)
/// - `seed=<series>x<episodes>+<movies>`: records the size of the owner's made up and put in
///   the profile in use (`seed=150x40+150`: 150 series of 40 episodes, 150 movies, so 300 on
///   the Watchlist, about 5,000 watched and 200 in the history), so a change to the pages can
///   be timed on a big account. Only ever with a scratch copy's own profile: it writes over
///   what that profile has watched
/// - `mark=<number>`: the nth title of the Watchlist's To Watch (from 1) marked watched, or
///   not if it is, as a click in its card's right-click menu does (a series: every episode
///   of it that's out)
/// - `thumbsdown=<id>`, `favourite=<id>`: that title (one of the profile's records, or another
///   named with its kind, `tt7100003:series`) given a thumbs down or a heart, or that taken off,
///   as its page's buttons do; then whether it's watched, its "+N", NEW EPISODE, New Episodes,
///   To Watch, Recommended and the calendar, written out
/// - `open=<id>`: that title's page (one of the profile's records) opened over the page showing;
///   or one named with its kind and name, `open=movie:tt0000001:Name`, or with `|` for an id with
///   a colon in it, `open=series|kitsu:12|Name|anime` (`anime`: marked as Anime Finder marks it)
/// - `stremio=read`, `stremio=import`: what Stremio on this Mac remembers read (only read)
///   and written out; then put in the profile in use, and what that profile then has written
///   out (only ever with a scratch profile)
/// - `skip=<seconds>[@<presses>][|<how>]`: the open film moved that far, once or more in a row, and how
///   far it really went and how long until it played on, written out. By its button (the standard),
///   `key` (an arrow), `bar`, or mpv's own word (`skip=-10@2|relative+exact`)
/// - `film`: whether a film is open and playing, where it has got to and how loud, written out
/// - `state`: the page showing, the song rows picked and whether the app is in front, written out
/// - `macsleeps`: what macOS says to every app as the Mac is put to sleep, said to this one alone
/// - `hide`, `show`: the app hidden, and brought back
/// - `shrink`, `grow`: the window put in the Dock, and brought back
/// - `wait`: nothing, to see what the app does by itself
///
/// `/<seconds>` after a step waits that long before the next (4 otherwise):
/// `youtube/10`, `type=https://example.test/page/6`. The first lines written are `ready`
/// (how long after macOS started the app its library was showing) and `launch`: how long
/// the app was busy from its start to its first step.
@MainActor
enum Bench {
    struct Step {
        let name: String
        let wait: Double
    }

    static let steps: [Step] = (ProcessInfo.processInfo.environment["MUSICORG_BENCH"] ?? "")
        .split(separator: ",")
        .map { step in
            // The wait is after the last "/", when that's a number: a web address typed
            // (`type=https://…/page/6`) keeps its own.
            if let slash = step.lastIndex(of: "/"), let wait = Double(step[step.index(after: slash)...]) {
                return Step(name: String(step[..<slash]), wait: wait)
            }
            return Step(name: String(step), wait: 4)
        }
    static var isOn: Bool { !steps.isEmpty }
    /// How long something is good for, or `MUSICORG_BENCH_OLD` seconds: hours needn't be waited to see it read again.
    static func good(for wait: TimeInterval) -> TimeInterval {
        guard isOn, let said = ProcessInfo.processInfo.environment["MUSICORG_BENCH_OLD"] else { return wait }
        return Double(said) ?? wait
    }
    /// The step to take next: the steps started again when a library has opened carry on from
    /// here (`RootView.bench`).
    static var nextStep = 0
    /// While a `switches=` step's switches are under way: the steps wait for the last.
    static var switching = false
    /// `MUSICORG_BENCH_NO_WINDOW=<seconds>` (the unseen copy only; macOS 15): SwiftUI is told not to make
    /// the main window as the app starts, as on 8 December, and that many seconds later the app is opened
    /// as the bear's Open Bear Media does it. Before and after, where the window is and whether the engine
    /// answers and shares are written out (`openLater`); then the steps, which need a window, are taken.
    static let opensAfter: Double? = Snapshot.isOn
        ? ProcessInfo.processInfo.environment["MUSICORG_BENCH_NO_WINDOW"].flatMap(Double.init) : nil

    @MainActor static func openLater(_ model: AppModel) {
        guard let seconds = opensAfter else { return }
        Task { @MainActor in
            for opened in [false, true] {
                try? await Task.sleep(for: .seconds(opened ? 1.5 : seconds))
                let window = MainWindowNet.mainWindow
                say("BENCH no window: opened \(opened), made \(window != nil), showing \(window?.isVisible == true)")
                await model.sayMenuBar()
                if !opened, !model.showWindow() { MainWindowNet.make() }
            }
        }
    }

    /// `MUSICORG_BENCH_OPEN_WITH=<path>` (`openwith=`, above): a film that's what started the app.
    static let openedWith: URL? = Snapshot.isOn
        ? ProcessInfo.processInfo.environment["MUSICORG_BENCH_OPEN_WITH"].map { URL(fileURLWithPath: $0) } : nil

    /// The app isn't to quit when its last window closes (`windownet`).
    static var holdsOpen = false
    private static let meter = BusyMeter()

    static func startIfAsked() {
        if isOn { meter.start() }
    }

    /// A moment of the app's opening, written with how long after its start it came. Also
    /// in the system log at every opening (2026-12-09, category `opening`): the owner's own
    /// openings are the ones worth timing, on their library and their disk, and there's no
    /// bench on those. Read with `/usr/bin/log show --predicate 'subsystem ==
    /// "org.musicorganizer.app" AND category == "opening"'` (zsh's own `log` isn't it).
    static func mark(_ what: String) {
        let seconds = sinceLaunch()
        openingLog.notice("opening: \(String(format: "%.2f", seconds), privacy: .public) s \(what, privacy: .public)")
        if isOn { say(String(format: "BENCH opening: %.2f s %@", seconds, what)) }
    }
    private static let openingLog = Logger(subsystem: "org.musicorganizer.app", category: "opening")

    /// How long ago macOS started this app: by its own record, so the time the app
    /// takes to be loaded is in it too.
    static func sinceLaunch() -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return 0 }
        let born = info.kp_proc.p_starttime
        return Date().timeIntervalSince1970 - (Double(born.tv_sec) + Double(born.tv_usec) / 1_000_000)
    }

    /// Forget what's been measured: the next step starts from nothing.
    static func begin() {
        _ = meter.take()
        (bodies, work) = ([:], [:])
    }

    // MARK: what was drawn again, and what it cost (2026-11-14)

    /// Views whose body was worked out again since the last step, by name ("card", "menu",
    /// "row"): the cost a change to the pages is measured by, as the iPad's `--perf` counts
    /// them. A card that reads the whole model is drawn again whenever anything in it
    /// changes, which a timing alone doesn't show.
    private static var bodies: [String: Int] = [:]
    /// Work timed on the main thread since the last step, by name: how many times, and how long.
    private static var work: [String: (times: Int, ms: Double)] = [:]

    /// A view's body was worked out again. Nothing is counted without the switch.
    static func body(_ name: String) {
        if isOn { bodies[name, default: 0] += 1 }
    }

    /// Time a piece of work on the main thread, by name (`markWatched`, `learn`).
    @discardableResult
    static func time<T>(_ name: String, _ run: () -> T) -> T {
        guard isOn else { return run() }
        let began = ProcessInfo.processInfo.systemUptime
        let made = run()
        let ms = (ProcessInfo.processInfo.systemUptime - began) * 1000
        let was = work[name] ?? (0, 0)
        work[name] = (was.times + 1, was.ms + ms)
        return made
    }

    static func report(_ name: String) {
        let (total, longest) = meter.take()
        let drawn = bodies.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        let cost = work.sorted { $0.key < $1.key }
            .map { String(format: "%@ ×%d %.0f ms", $0.key, $0.value.times, $0.value.ms) }
            .joined(separator: ", ")
        (bodies, work) = ([:], [:])
        say(
            String(format: "BENCH %@ %.0f ms, longest %.0f", name, total, longest)
                + (drawn.isEmpty ? "" : "; drawn again: \(drawn)")
                + (cost.isEmpty ? "" : "; work: \(cost)"))
    }

    /// `until=`: a slow disk is waited for, and a quick one isn't waited on.
    static func waitForGo(_ name: String) async {
        guard let folder = ProcessInfo.processInfo.environment["MUSICORG_BENCH_GO"] else {
            return say("BENCH until: MUSICORG_BENCH_GO names no folder")
        }
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: "\(folder)/\(name)") { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        say("BENCH until: no word came for \(name)")
    }

    static func say(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    /// The song table on the page that's showing.
    private static func songTable() -> NSTableView? {
        func find(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, table.numberOfColumns > 1, !table.isHiddenOrHasHiddenAncestor {
                return table
            }
            for child in view.subviews {
                if let found = find(in: child) { return found }
            }
            return nil
        }
        return NSApp.windows.first { $0.canBecomeMain }?.contentView.flatMap(find(in:))
    }

    /// The steps that work the song table as a click would.
    private static func tookTable(_ name: String) -> Bool {
        let parts = name.split(separator: "=", maxSplits: 1).map(String.init)
        let steps = ["sort", "select", "column", "stretch", "menu", "scroll", "heart", "drag", "move", "dragover"]
        guard parts.count == 2, steps.contains(parts[0]) else {
            return false
        }
        guard let table = songTable() else {
            say("BENCH \(name): no song table is showing")
            return true
        }
        // Only the song lists' own table: a table of SwiftUI's keeps its sort and its
        // columns to itself, and stops the app if they're set from outside.
        guard table.delegate is SongTable.Coordinator || parts[0] == "scroll" else {
            say("BENCH \(name): that isn't a song list's table")
            return true
        }
        let value = parts[1]
        switch parts[0] {
        case "sort":
            let backwards = value.hasPrefix("-")
            table.sortDescriptors = [
                NSSortDescriptor(key: backwards ? String(value.dropFirst()) : value, ascending: !backwards)
            ]
        case "select":
            table.selectRowIndexes(
                IndexSet(value.split(separator: "+").compactMap { Int($0) }), byExtendingSelection: false)
        case "column":
            guard let menu = table.headerView?.menu else { break }
            menu.delegate?.menuNeedsUpdate?(menu)
            if let place = menu.items.firstIndex(where: { $0.representedObject as? String == value }) {
                menu.performActionForItem(at: place)
            }
        case "stretch":
            let halves = value.split(separator: "@")
            guard halves.count == 2, let by = Double(halves[1]), let window = table.window,
                let grip = SongTable.grip(after: String(halves[0]), in: table)
            else {
                say("BENCH stretch: no such line")
                break
            }
            let end = NSPoint(x: grip.x + by, y: grip.y)
            for event in [
                mouse(.leftMouseDragged, at: NSPoint(x: grip.x + by / 2, y: grip.y), in: window),
                mouse(.leftMouseDragged, at: end, in: window), mouse(.leftMouseUp, at: end, in: window),
            ] {
                event.map { window.postEvent($0, atStart: false) }
            }
            // Handed to what's under the mouse there: the window itself drops the first click on
            // an app that isn't in front, as this copy never is.
            let under = window.contentView?.superview?.hitTest(grip)
            say("BENCH stretch: under the mouse there is \(under.map { "\(type(of: $0))" } ?? "nothing")")
            if let down = mouse(.leftMouseDown, at: grip, in: window) { under?.mouseDown(with: down) }
            let shown = table.tableColumns.filter { !$0.isHidden }
            say(
                "BENCH stretch: "
                    + shown.map { "\($0.identifier.rawValue) \(Int($0.width))" }.joined(separator: ", ")
                    + "; the table \(Int(table.frame.width)) in \(Int(table.enclosingScrollView?.contentSize.width ?? 0))")
        case "menu":
            let halves = value.split(separator: "|", maxSplits: 1).map(String.init)
            guard let row = halves.first.flatMap({ Int($0) }), row < table.numberOfRows, let window = table.window
            else { break }
            let spot = table.convert(table.rect(ofRow: row).insetBy(dx: 60, dy: 4).origin, to: nil)
            let click = NSEvent.mouseEvent(
                with: .rightMouseDown, location: spot, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            let menu = click.flatMap { table.menu(for: $0) }
            menu?.update()
            say("BENCH menu: " + (menu?.items.map { $0.isSeparatorItem ? "---" : $0.title } ?? ["none"]).joined(separator: " | "))
            if halves.count == 2 {
                // An item of a menu inside it is named by the way to it ("Add to Playlist > Test").
                let path = halves[1].components(separatedBy: " > ")
                var inside = menu
                for name in path.dropLast() {
                    inside = inside?.item(withTitle: name)?.submenu
                    inside.map { $0.delegate?.menuNeedsUpdate?($0) }
                    inside?.update()
                }
                let place = inside?.indexOfItem(withTitle: path.last ?? "") ?? -1
                let off = place >= 0 && inside?.item(at: place)?.isEnabled == false
                if place >= 0, !off { inside?.performActionForItem(at: place) }
                say("BENCH menu: \(halves[1]) \(place < 0 ? "isn't there" : off ? "is greyed out" : "chosen")")
                if place < 0, path.count > 1 {
                    say("BENCH menu: in it: \(inside?.items.map(\.title).joined(separator: " | ") ?? "no such menu")")
                }
            }
        case "heart":
            guard let row = Int(value), row < table.numberOfRows else { break }
            // The mouse pressed and let go over the heart, through the window, as a click
            // by hand arrives: the let-go is waiting when the press is answered.
            guard let window = table.window,
                let heart = table.view(atColumn: 0, row: row, makeIfNecessary: true)?.subviews.first
            else { break }
            let spot = heart.convert(NSPoint(x: heart.bounds.midX, y: heart.bounds.midY), to: nil)
            let (down, up) = (mouse(.leftMouseDown, at: spot, in: window), mouse(.leftMouseUp, at: spot, in: window))
            if let down, let up {
                window.postEvent(up, atStart: false)
                window.sendEvent(down)
            }
        case "drag":
            let carried = (0..<table.numberOfRows).compactMap {
                table.dataSource?.tableView?(table, pasteboardWriterForRow: $0) as? NSPasteboardItem
            }
            let files = carried.filter { $0.types.contains(.fileURL) }.count
            let ids = carried.filter { $0.types.contains(CarriedDownloads.mark) }.count
            let first = carried.first.map { item in
                item.types.map { "\($0.rawValue) = \(item.string(forType: $0) ?? "?")" }.joined(separator: "; ")
            }
            say(
                "BENCH drag: \(carried.count) of \(table.numberOfRows) rows can be dragged, \(files) with "
                    + "their file and \(ids) with a download's id; out of the app they may be "
                    + "\(table.draggingSession(NSDraggingSession(), sourceOperationMaskFor: .outsideApplication) == .copy ? "copied only" : "more than copied"); "
                    + "the first carries \(first ?? "nothing")")
        case "move":
            // Rows dropped at another place in their own list ("1+3@0": rows 1 and 3,
            // above row 0), as a drop by hand arrives: what the rows carry goes on a
            // pasteboard of this step's own (never the owner's clipboard), and the table
            // is asked the two questions macOS asks it.
            let halves = value.split(separator: "@")
            guard halves.count == 2, let to = Int(halves[1]) else { break }
            let dragged = halves[0].split(separator: "+").compactMap { Int($0) }
            let board = NSPasteboard.withUniqueName()
            board.clearContents()
            board.writeObjects(
                dragged.compactMap { table.dataSource?.tableView?(table, pasteboardWriterForRow: $0) })
            let drop = MadeUpDrop(from: table, carrying: board)
            let asked =
                table.dataSource?.tableView?(
                    table, validateDrop: drop, proposedRow: to, proposedDropOperation: .above) ?? []
            let taken =
                asked == .move
                && (table.dataSource?.tableView?(table, acceptDrop: drop, row: to, dropOperation: .above)
                    ?? false)
            say(
                "BENCH move: rows \(dragged) above row \(to): "
                    + (asked == .move ? (taken ? "moved" : "allowed, then refused") : "not allowed here"))
            board.releaseGlobally()
        case "dragover":
            // Held over whatever takes drops there, the frontmost first. Found by its place and not by a
            // click's rule: SwiftUI's `dropDestination` is a view of its own that clicks go through, as
            // big as what it's put on.
            let halves = value.split(separator: "@")
            let spot = halves.last.map { $0.split(separator: "x").compactMap { Double($0) } } ?? []
            guard halves.count == 2, spot.count == 2, let window = table.window else { break }
            let place = NSPoint(x: spot[0], y: window.frame.height - spot[1])
            // Of this drag's own: a named one is the whole Mac's, and two copies looked at side by side
            // would carry each other's songs.
            let board = NSPasteboard.withUniqueName()
            let dragged = halves[0].split(separator: "+").compactMap { Int($0) }
            board.writeObjects(dragged.compactMap { table.dataSource?.tableView?(table, pasteboardWriterForRow: $0) })
            // As macOS says when a drag by hand begins.
            table.dataSource?.tableView?(
                table, draggingSession: NSDraggingSession(), willBeginAt: .zero, forRowIndexes: IndexSet(dragged))
            let drop = MadeUpDrop(from: table, carrying: board, at: place)
            hold(drop, over: takers(at: place, in: window))
        default:
            if let row = Int(value) { table.scrollRowToVisible(min(row, table.numberOfRows - 1)) }
        }
        return true
    }

    /// The first of `takers`, the frontmost first, to say yes to `drop` holds it until `letgo`.
    private static func hold(_ drop: MadeUpDrop, over takers: [NSView]) {
        var asked: [String] = []
        held = nil
        CarriedDownloads.board = drop.draggingPasteboard
        for view in takers.reversed() where held == nil {
            let says = view.draggingEntered(drop).union(view.draggingUpdated(drop))
            let its = view.convert(view.bounds, to: nil)
            asked.append(
                "\(type(of: view)), \(Int(its.width)) by \(Int(its.height)), \(says.isEmpty ? "no" : "yes")")
            if says.isEmpty { view.draggingExited(drop) } else { held = (view, drop) }
        }
        say("BENCH dragover: \(asked.isEmpty ? "nothing there takes a drop" : asked.joined(separator: ", then "))")
    }

    /// Every view there that takes drops, the furthest back first.
    private static func takers(at place: NSPoint, in window: NSWindow) -> [NSView] {
        var takers: [NSView] = []
        func look(in view: NSView) {
            guard !view.isHidden else { return }
            if !view.registeredDraggedTypes.isEmpty, view.convert(view.bounds, to: nil).contains(place) {
                takers.append(view)
            }
            view.subviews.forEach(look(in:))
        }
        window.contentView?.superview.map(look(in:))
        return takers
    }

    /// A drag caught as it begins, for `pull`: macOS would move the owner's own pointer's picture with
    /// it, and end it only at a real let-go.
    @MainActor private enum CaughtDrag {
        private static var items: [any NSPasteboardWriting]?
        /// What another app may do with it: a song's file is only ever to be copied.
        private(set) static var outside = ""
        private static let method = class_getInstanceMethod(
            NSView.self, #selector(NSView.beginDraggingSession(with:event:source:)))
        private static var own: IMP?

        static func begin() {
            guard let method, own == nil else { return }
            items = nil
            let catching: @convention(block) (NSView, NSArray, NSEvent, AnyObject) -> NSDraggingSession = {
                _, dragged, _, source in
                MainActor.assumeIsolated {
                    let may = (source as? any NSDraggingSource)?
                        .draggingSession(NSDraggingSession(), sourceOperationMaskFor: .outsideApplication)
                    outside = may == .copy ? "copied only" : may.map { "more than copied (\($0.rawValue))" } ?? "unknown"
                    items = dragged.compactMap { ($0 as? NSDraggingItem)?.item as? any NSPasteboardWriting }
                }
                return NSDraggingSession()
            }
            own = method_setImplementation(method, imp_implementationWithBlock(catching))
        }

        static func end() -> [any NSPasteboardWriting]? {
            if let method, let own { method_setImplementation(method, own) }
            own = nil
            defer { items = nil }
            return items
        }
    }

    /// What `dragover` or `pull` holds, and over what, until `letgo`.
    private static var held: (over: NSView, drop: MadeUpDrop)?

    /// A drop no hand made, for the `move` and `dragover` steps: where it's from, where it is and
    /// what it carries are real, and nothing else about it is asked.
    private final class MadeUpDrop: NSObject, NSDraggingInfo {
        private let table: NSView
        private let board: NSPasteboard
        private let place: NSPoint

        init(from table: NSView, carrying board: NSPasteboard, at place: NSPoint = .zero) {
            self.table = table
            self.board = board
            self.place = place
        }

        var draggingDestinationWindow: NSWindow? { table.window }
        var draggingSourceOperationMask: NSDragOperation { [.copy, .move] }
        var draggingLocation: NSPoint { place }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingPasteboard: NSPasteboard { board }
        var draggingSource: Any? { table }
        var draggingSequenceNumber: Int { board.changeCount }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 0
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(
            options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
            classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
            using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {
            var stop = ObjCBool(false)
            let carried = board.readObjects(forClasses: classArray, options: searchOptions) ?? []
            for (place, one) in carried.enumerated() where !stop.boolValue {
                guard let writer = one as? NSPasteboardWriting else { continue }
                block(NSDraggingItem(pasteboardWriter: writer), place, &stop)
            }
        }
    }

    private static func mouse(
        _ kind: NSEvent.EventType, at spot: NSPoint, in window: NSWindow, count: Int = 1
    ) -> NSEvent? {
        NSEvent.mouseEvent(
            with: kind, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)
    }

    /// A press and a let-go at this spot of the window, the let-go waiting when the press is
    /// answered, as a click by hand arrives; `count` 2 is a double click's second.
    private static func click(at place: NSPoint, in window: NSWindow, count: Int = 1) {
        guard let down = mouse(.leftMouseDown, at: place, in: window, count: count),
            let up = mouse(.leftMouseUp, at: place, in: window, count: count)
        else { return }
        window.postEvent(up, atStart: false)
        NSApp.sendEvent(down)
    }

    /// The editor of the page's search box (the widest box that can be typed in), given
    /// the keyboard first if it hasn't it: what a click in the box does.
    static func searchEditor(in window: NSWindow) -> NSTextView? {
        var widest: NSTextField?
        func look(in view: NSView) {
            if let field = view as? NSTextField, field.isEditable, !field.isHiddenOrHasHiddenAncestor,
                field.frame.width > (widest?.frame.width ?? 0)
            {
                widest = field
            }
            view.subviews.forEach(look(in:))
        }
        if let content = window.contentView { look(in: content) }
        guard let field = widest else { return nil }
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
        return field.currentEditor() as? NSTextView
    }

    /// One of the `song…` steps: what's asked, of which song, and with which file.
    static func songAsked(_ step: String) -> (what: String, title: String, file: String?)? {
        guard step.hasPrefix("song"), step != "songs" else { return nil }
        let parts = step.dropFirst(4).split(separator: "=", maxSplits: 1).map(String.init)
        guard let what = parts.first, ["play", "next", "last", "end", "cover", "delete"].contains(what) else { return nil }
        let rest = (parts.count > 1 ? parts[1] : "").split(separator: "@", maxSplits: 1).map(String.init)
        return (what, rest.first ?? "", rest.count > 1 ? rest[1] : nil)
    }

    /// One letter typed into the page's search box, as a key pressed in it arrives.
    static func typeLetter(_ letter: String) -> Bool {
        guard let window = NSApp.windows.first(where: { $0.canBecomeMain }),
            let editor = searchEditor(in: window)
        else { return false }
        editor.insertText(letter, replacementRange: editor.selectedRange())
        return true
    }

    /// The steps that aren't a page: true if this was one.
    static func took(_ name: String) -> Bool {
        if tookTable(name) { return true }
        // A window in the Dock can't become the main one, so it's looked for first.
        let window = NSApp.windows.first { $0.isMiniaturized }
            ?? NSApp.windows.first { $0.canBecomeMain }
        if name.hasPrefix("first=") {
            // What macOS would be told if the app were behind another and this spot were
            // clicked: the very question it asks, of the very view it asks it of. The
            // press is sent the way a real one arrives and stopped before anything sees
            // it, because a table answers "what's under the mouse" by the press in hand.
            let spot = name.dropFirst(6).split(separator: "x").compactMap { Double($0) }
            guard spot.count == 2, let window, let frame = window.contentView?.superview,
                let press = mouse(.leftMouseDown, at: NSPoint(x: spot[0], y: window.frame.height - spot[1]), in: window)
            else { return true }
            var answer = "wasn't asked"
            let watch = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                guard event === press || event.timestamp == press.timestamp else { return event }
                let under = frame.hitTest(event.locationInWindow)
                answer =
                    (under?.acceptsFirstMouse(for: event) == true ? "takes the first click" : "leaves the first click")
                    + " (\(under.map { String(describing: type(of: $0)) } ?? "nothing there"))"
                return nil
            }
            NSApp.sendEvent(press)
            if let watch { NSEvent.removeMonitor(watch) }
            say("BENCH first: \(Int(spot[0]))x\(Int(spot[1])) \(answer)")
            return true
        }
        if name.hasPrefix("click=") {
            // A press and a let-go at this spot, sent the way real ones arrive, so macOS's
            // own rule for a click on an app that isn't in front is the one applied.
            let spot = name.dropFirst(6).split(separator: "x").compactMap { Double($0) }
            // With a sheet up, the spot is the sheet's own.
            guard spot.count == 2, let window = window?.attachedSheet ?? window else { return true }
            click(at: NSPoint(x: spot[0], y: window.frame.height - spot[1]), in: window)
            return true
        }
        if name.hasPrefix("answer=") {
            // macOS's own question ("Delete the playlist?") doesn't answer a made-up press, so its
            // button is told it was pressed, as VoiceOver does it.
            let wanted = String(name.dropFirst(7))
            guard let sheet = window?.attachedSheet else {
                say("BENCH answer: nothing is asked")
                return true
            }
            var buttons: [NSButton] = []
            func look(in view: NSView) {
                if let button = view as? NSButton, !button.isHiddenOrHasHiddenAncestor { buttons.append(button) }
                view.subviews.forEach(look(in:))
            }
            sheet.contentView.map(look(in:))
            let button = buttons.first { $0.title == wanted }
            say("BENCH answer: \(buttons.map(\.title)), \(button == nil ? "no \(wanted)" : "\(wanted) pressed")")
            button?.performClick(nil)
            return true
        }
        if name.hasPrefix("fill=") {
            let halves = name.dropFirst(5).split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard halves.count == 2, let place = Int(halves[0]), let sheet = window?.attachedSheet else {
                say("BENCH fill: no sheet is up")
                return true
            }
            var boxes: [NSTextField] = []
            func look(in view: NSView) {
                if let box = view as? NSTextField, box.isEditable, !box.isHiddenOrHasHiddenAncestor { boxes.append(box) }
                view.subviews.forEach(look(in:))
            }
            sheet.contentView.map(look(in:))
            let top = { (box: NSTextField) in box.convert(box.bounds, to: nil) }
            boxes.sort { (-top($0).minY, top($0).minX) < (-top($1).minY, top($1).minX) }
            guard boxes.indices.contains(place - 1), sheet.makeFirstResponder(boxes[place - 1]),
                let editor = boxes[place - 1].currentEditor() as? NSTextView
            else {
                say("BENCH fill: there's no box \(place), of \(boxes.count)")
                return true
            }
            editor.selectAll(nil)
            editor.insertText(String(halves[1]), replacementRange: editor.selectedRange())
            say("BENCH fill: box \(place) of \(boxes.count) has \(editor.string)")
            return true
        }
        if name == "letgo" {
            guard let (view, drop) = held else {
                say("BENCH letgo: nothing is held")
                return true
            }
            held = nil
            // What it carries is read a moment after it's let go of.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { drop.draggingPasteboard.releaseGlobally() }
            let taken = view.prepareForDragOperation(drop) && view.performDragOperation(drop)
            if !taken { view.draggingExited(drop) }
            // SwiftUI's own view has no answer to this one, whatever Swift thinks.
            if taken, view.responds(to: #selector(NSDraggingDestination.concludeDragOperation(_:))) {
                view.concludeDragOperation(drop)
            }
            say("BENCH letgo: \(taken ? "taken" : "refused")")
            return true
        }
        if name.hasPrefix("pull=") {
            // Whatever is at the first spot pulled by the mouse to the second and held there, until
            // `letgo` (`pull=700x255@80x100`): for the pages SwiftUI draws, whose drags no table gives.
            // The drag is begun as by hand, and caught where macOS would take the pointer with it.
            let spots = name.dropFirst(5).split(separator: "@")
                .map { $0.split(separator: "x").compactMap { Double($0) } }
            guard spots.count == 2, spots.allSatisfy({ $0.count == 2 }), let window else { return true }
            let from = NSPoint(x: spots[0][0], y: window.frame.height - spots[0][1])
            let to = NSPoint(x: spots[1][0], y: window.frame.height - spots[1][1])
            CaughtDrag.begin()
            for step in 0...8 {
                let part = CGFloat(step) / 8
                let at = NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 * Double(step)) {
                    MainActor.assumeIsolated {
                        mouse(step == 0 ? .leftMouseDown : .leftMouseDragged, at: at, in: window)
                            .map(window.sendEvent)
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                MainActor.assumeIsolated {
                    let caught = CaughtDrag.end()
                    mouse(.leftMouseUp, at: to, in: window).map(window.sendEvent)
                    guard let caught, let content = window.contentView else {
                        say("BENCH pull: nothing there can be dragged")
                        return
                    }
                    let board = NSPasteboard.withUniqueName()
                    board.writeObjects(caught)
                    say(
                        "BENCH pull: \(caught.count) carried, out of the app \(CaughtDrag.outside), as "
                            + (board.types ?? []).map(\.rawValue).joined(separator: ", "))
                    hold(MadeUpDrop(from: content, carrying: board, at: to), over: takers(at: to, in: window))
                }
            }
            return true
        }
        if name.hasPrefix("rightclick=") {
            // The right-click menu at this spot, read without ever being shown; with a title after
            // a bar, that item of it chosen, as a click on it does: `rightclick=300x420|Mark as Watched`.
            let halves = name.dropFirst(11).split(separator: "|", maxSplits: 1).map(String.init)
            let spot = (halves.first ?? "").split(separator: "x").compactMap { Double($0) }
            guard spot.count == 2, let window, let frame = window.contentView?.superview,
                let press = mouse(.rightMouseDown, at: NSPoint(x: spot[0], y: window.frame.height - spot[1]), in: window)
            else { return true }
            var under = frame.hitTest(press.locationInWindow)
            var menu: NSMenu?
            while let view = under, menu == nil { (menu, under) = (view.menu(for: press), view.superview) }
            guard let menu else {
                say("BENCH rightclick: none at \(Int(spot[0]))x\(Int(spot[1]))")
                return true
            }
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            say("BENCH rightclick: \(menu.items.filter { !$0.isSeparatorItem }.map { $0.title + ($0.isEnabled ? "" : " (off)") })")
            if halves.count == 2 {
                let place = menu.indexOfItem(withTitle: halves[1])
                if place >= 0 { menu.performActionForItem(at: place) }
                say("BENCH rightclick: \(halves[1]) \(place >= 0 ? "chosen" : "isn't there")")
            }
            return true
        }
        if name.hasPrefix("double=") {
            // A double click at this spot: a click, and a tenth of a second later (once the
            // first let-go has been answered) the second, as one by hand arrives.
            let spot = name.dropFirst(7).split(separator: "x").compactMap { Double($0) }
            guard spot.count == 2, let window else { return true }
            let place = NSPoint(x: spot[0], y: window.frame.height - spot[1])
            click(at: place, in: window)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                MainActor.assumeIsolated { click(at: place, in: window, count: 2) }
            }
            return true
        }
        if name.hasPrefix("down=") {
            // The page's own scrolling part (the widest that isn't a table's, which the
            // sidebar's and a song list's are; of two as wide, the one in front: a film's
            // page over its Finder) moved down by this many points.
            guard let points = Double(name.dropFirst(5)), let content = window?.contentView else { return true }
            var widest: NSScrollView?
            func look(in view: NSView) {
                if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor,
                    !(scroll.documentView is NSTableView), scroll.frame.width >= (widest?.frame.width ?? 0)
                {
                    widest = scroll
                }
                view.subviews.forEach(look(in:))
            }
            look(in: content)
            guard let scroll = widest, let page = scroll.documentView else {
                say("BENCH down: no page that scrolls is showing")
                return true
            }
            let clip = scroll.contentView
            let most = max(0, page.frame.height - clip.bounds.height)
            let to = min(most, max(0, clip.bounds.origin.y + (page.isFlipped ? points : -points)))
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: to))
            scroll.reflectScrolledClipView(clip)
            say("BENCH down: the page is \(Int(page.frame.height)) points long, and now at \(Int(to))")
            return true
        }
        if name.hasPrefix("size=") {
            // The window dragged to this size in twelve steps, as a hand on its corner
            // does it: each step is laid out and drawn before the next.
            let size = name.dropFirst(5).split(separator: "x").compactMap { Double($0) }
            guard size.count == 2, let window else { return true }
            let from = window.frame
            let began = Date()
            for step in 1...12 {
                let part = Double(step) / 12
                let width = from.width + (size[0] - from.width) * part
                let height = from.height + (size[1] - from.height) * part
                // The top left corner stays where it is.
                window.setFrame(
                    NSRect(x: from.minX, y: from.maxY - height, width: width, height: height), display: true)
                window.layoutIfNeeded()
                window.displayIfNeeded()
            }
            say(String(
                format: "BENCH size: to %.0f by %.0f in twelve steps, %.0f ms a step",
                window.frame.width, window.frame.height, Date().timeIntervalSince(began) * 1000 / 12))
            return true
        }
        if name.hasPrefix("settings=") {
            // A section of Settings chosen, as a click on its name does it.
            UserDefaults.standard.set(String(name.dropFirst(9)), forKey: SettingsView.tabKey)
            return true
        }
        if name.hasPrefix("flip=") {
            // A yes-or-no setting switched over, as its switch in Settings does it.
            let key = String(name.dropFirst(5))
            UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: key), forKey: key)
            return true
        }
        if name == "state" {
            let picked = songTable().map { Array($0.selectedRowIndexes).map(String.init).joined(separator: "+") }
            say(
                "BENCH state: page \(UserDefaults.standard.string(forKey: "lastSection") ?? "none"), "
                    + "song rows picked: \(picked.map { $0.isEmpty ? "none" : $0 } ?? "no song list showing"), "
                    + "app in front: \(NSApp.isActive), window key: \(window?.isKeyWindow == true)")
            return true
        }
        if name.hasPrefix("key=") {
            let keys: [String: (UInt16, String)] = [
                "space": (49, " "), "up": (126, "\u{F700}"), "down": (125, "\u{F701}"),
                "left": (123, "\u{F702}"), "right": (124, "\u{F703}"),
                "return": (36, "\r"), "esc": (53, "\u{1B}"),
                "f": (3, "f"), "m": (46, "m"), "s": (1, "s"),
            ]
            // "key=cmd+left": with ⌘ held.
            let command = name.hasPrefix("key=cmd+")
            guard let (code, letter) = keys[String(name.dropFirst(command ? 8 : 4))], let window,
                let press = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: command ? [.command] : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false,
                    keyCode: code)
            else { return true }
            NSApp.sendEvent(press)
            return true
        }
        if name == "enter" || name == "erase" {
            guard let window, let editor = searchEditor(in: window) else {
                say("BENCH \(name): no search box is showing")
                return true
            }
            if name == "enter" {
                editor.insertNewline(nil)
            } else {
                editor.selectAll(nil)
                editor.deleteBackward(nil)
            }
            return true
        }
        if name.hasPrefix("pick=") {
            // An item of one of the page's pop-up menus chosen, as a click on it does: the
            // menu's own action is sent, which is what tells SwiftUI. The first menu showing
            // that offers it is the one.
            let wanted = String(name.dropFirst(5))
            var found: NSPopUpButton?
            func look(in view: NSView) {
                if found == nil, let popup = view as? NSPopUpButton, !popup.isHiddenOrHasHiddenAncestor,
                    popup.itemArray.contains(where: { $0.title == wanted })
                {
                    found = popup
                }
                view.subviews.forEach(look(in:))
            }
            if let content = window?.contentView { look(in: content) }
            guard let popup = found, let index = popup.itemArray.firstIndex(where: { $0.title == wanted }) else {
                say("BENCH \(name): no menu showing offers “\(wanted)”")
                return true
            }
            popup.menu?.performActionForItem(at: index)
            return true
        }
        if name == "windows" {
            WindowWatch.start()
            return true
        }
        if name == "popups" {
            // Every pop-up menu in the window that isn't hidden, with what it offers and
            // what's chosen: a menu can't be opened in the unseen copy, but it can be read.
            func look(in view: NSView) {
                if let popup = view as? NSPopUpButton, !popup.isHiddenOrHasHiddenAncestor {
                    let items = popup.itemArray.map { $0.isSeparatorItem ? "—" : $0.title }
                    say("BENCH popups: [\(items.joined(separator: " | "))], chosen: \(popup.titleOfSelectedItem ?? "none")")
                }
                view.subviews.forEach(look(in:))
            }
            if let content = window?.contentView { look(in: content) }
            return true
        }
        if name == "shot" {
            // A picture of the window as it is on the screen, a film's picture included
            // (only a copy that's seen), saved in the folder MUSICORG_WINDOW_SHOTS names.
            if let window { WindowWatch.picture(window) }
            return true
        }
        if name.hasPrefix("mouse=") {
            // The pointer put at the top of the screen (where macOS brings the menu bar
            // down over a full screen), or back in its middle. Only a copy that's seen:
            // it's the owner's own pointer that moves.
            guard let screen = NSScreen.main?.frame else { return true }
            let top = name.dropFirst(6) == "top"
            let to = CGPoint(x: screen.width / 2, y: top ? 0 : screen.height / 2)
            CGWarpMouseCursorPosition(to)
            // A move the system hears of as well, where it's allowed to be sent.
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: to, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            WindowWatch.measure(for: 3)
            return true
        }
        switch name {
        case "fullscreen": window?.toggleFullScreen(nil)
        case "macsleeps":
            // As macOS says it to every app before the Mac sleeps (which it doesn't, here).
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
        case "hide": NSApp.hide(nil)
        case "show":
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
        case "shrink": window?.miniaturize(nil)
        case "grow": window?.deminiaturize(nil)
        case "boxes":
            // Every box that can be typed in, in every window, and whether macOS would change what's typed.
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            for window in NSApp.windows {
                for view in window.contentView.map(all) ?? [] {
                    if let field = view as? NSTextField, field.isEditable, window.makeFirstResponder(field) {
                        let changes = (field.currentEditor() as? NSTextView)?.isAutomaticSpellingCorrectionEnabled
                        let said = field is NSSecureTextField ? "hidden as it's typed" : changes == false ? "as typed" : "CORRECTED"
                        say("BENCH box: \(field.placeholderString ?? "a line"): \(said)")
                        window.makeFirstResponder(nil)
                    } else if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor {
                        say("BENCH box: a big one: " + (text.isAutomaticSpellingCorrectionEnabled ? "CORRECTED" : "as typed"))
                    }
                }
            }
        case "wait": break
        default: return false
        }
        return true
    }
}

/// Writes out every change to the app's own windows, for finding what macOS puts on the
/// screen around a change like full screen (the strip across the top of a film was a
/// window of macOS's own making, and only shows in the Warm Look).
@MainActor
private enum WindowWatch {
    private static var seen: [Int: String] = [:]
    private static var began = Date()
    private static var timer: Timer?
    private static var measuringUntil = Date.distantPast
    private static var lastMeasure = Date.distantPast

    static func start() {
        guard timer == nil else { return }
        began = Date()
        for (name, what) in [
            (NSWindow.willEnterFullScreenNotification, "full screen begins"),
            (NSWindow.didEnterFullScreenNotification, "full screen reached"),
            (NSWindow.willExitFullScreenNotification, "leaving full screen begins"),
            (NSWindow.didExitFullScreenNotification, "full screen left"),
        ] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated {
                    say(what)
                    measuringUntil = Date().addingTimeInterval(4)
                    look()
                }
            }
        }
        // In every mode of the run loop, so a change made while macOS animates is seen.
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in
            MainActor.assumeIsolated { look() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        look()
    }

    private static func say(_ what: String) {
        Bench.say(String(format: "WINDOWS %7.3f  %@", Date().timeIntervalSince(began), what))
    }

    /// A picture of one of the app's windows, saved where MUSICORG_WINDOW_SHOTS says.
    static func picture(_ window: NSWindow) {
        guard let folder = ProcessInfo.processInfo.environment["MUSICORG_WINDOW_SHOTS"] else { return }
        let size = window.frame.size
        keep(window, in: folder, as: "window", wide: 1200, high: Int(1200 * size.height / max(size.width, 1)))
    }

    /// Measure the strip for this long from now.
    static func measure(for seconds: Double) {
        measuringUntil = max(measuringUntil, Date().addingTimeInterval(seconds))
    }

    private static func isStrip(_ window: NSWindow) -> Bool {
        String(describing: type(of: window)).contains("ToolbarFullScreen")
    }

    private static func look() {
        var now: [Int: String] = [:]
        for window in NSApp.windows {
            let frame = window.frame
            now[window.windowNumber] = String(
                format: "%@ at %.0f,%.0f size %.0fx%.0f alpha %.2f %@%@",
                String(describing: type(of: window)), frame.minX, frame.minY, frame.width, frame.height,
                window.alphaValue, window.isVisible ? "shown" : "hidden",
                window.contentView?.isHidden == true ? ", what's in it hidden" : "")
        }
        for (number, line) in now.sorted(by: { $0.key < $1.key }) where seen[number] != line {
            say("#\(number) \(line)")
            // A window of macOS's own making, the first time it's seen: what's in it.
            if seen[number] == nil, line.contains("FullScreen"),
                let window = NSApp.windows.first(where: { $0.windowNumber == number })
            {
                inside(window)
            }
        }
        for number in seen.keys.sorted() where now[number] == nil { say("#\(number) gone") }
        seen = now
        if Date() < measuringUntil, Date().timeIntervalSince(lastMeasure) >= 0.05 {
            lastMeasure = Date()
            measureStrip()
            measureTransition()
        }
    }

    /// How much of a window pictured by itself is drawn, in a band of it: the share of
    /// its dots that aren't see-through, and how bright they are (0 black, 100 white).
    /// `band` is in parts of the window's height from its top (0...1).
    private static func drawn(_ window: NSWindow, band: ClosedRange<Double>) -> (solid: Int, bright: Int)? {
        var one: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: window.windowNumber)]
        let (wide, high) = (64, 180)
        guard let only = CFArrayCreate(nil, &one, 1, nil),
            let alone = (OwnWindows() as PicturesWindows).pictured(only),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let canvas = CGContext(
                data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        canvas.draw(alone, in: CGRect(x: 0, y: 0, width: wide, height: high))
        guard let dots = canvas.data else { return nil }
        // The picture's first row in memory is its top one.
        let rows = Int(band.lowerBound * Double(high))..<max(Int(band.upperBound * Double(high)), 1)
        var (solid, bright) = (0, 0)
        for row in rows {
            for column in 0..<wide {
                let at = (row * wide + column) * 4
                solid += Int(dots.load(fromByteOffset: at + 3, as: UInt8.self))
                bright += (0..<3).reduce(0) { $0 + Int(dots.load(fromByteOffset: at + $1, as: UInt8.self)) }
            }
        }
        let count = rows.count * wide
        return (solid * 100 / (count * 255), bright * 100 / (count * 255 * 3))
    }

    /// The picture macOS shows while the window grows into full screen (a window of its
    /// own over everything, `_NSFullScreenTransitionOverlayWindow`): what's across its
    /// top, where the strip would be, beside what's just under that. A strip in that
    /// picture is one no hiding of the real strip can reach.
    private static func measureTransition() {
        for window in NSApp.windows
        where window.isVisible && String(describing: type(of: window)).contains("TransitionOverlay") {
            let strip = 68 / max(window.frame.height, 1)
            guard let top = drawn(window, band: 0...strip),
                let under = drawn(window, band: (strip * 1.5)...(strip * 2.5))
            else { continue }
            say("the transition's picture: its top band \(top.solid)% drawn at brightness \(top.bright), "
                + "the band under it \(under.solid)% at \(under.bright)")
            if let folder = ProcessInfo.processInfo.environment["MUSICORG_WINDOW_SHOTS"] {
                keep(window, in: folder)
            }
        }
    }

    private static var kept = 0

    /// A small picture of a window by itself, saved for looking at.
    private static func keep(
        _ window: NSWindow, in folder: String, as what: String = "overlay", wide: Int = 640, high: Int = 360
    ) {
        var one: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: window.windowNumber)]
        guard kept < 16, let only = CFArrayCreate(nil, &one, 1, nil),
            let alone = (OwnWindows() as PicturesWindows).pictured(only),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let canvas = CGContext(
                data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        // On mid grey, so a see-through part is told from a black one.
        canvas.setFillColor(CGColor(gray: 0.5, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: wide, height: high))
        canvas.draw(alone, in: CGRect(x: 0, y: 0, width: wide, height: high))
        guard let small = canvas.makeImage(),
            let png = NSBitmapImageRep(cgImage: small).representation(using: .png, properties: [:])
        else { return }
        kept += 1
        let name = String(format: "%@-%02d-%.3f.png", what, kept, Date().timeIntervalSince(began))
        // Bench-only: a developer's picture in a folder they named. Not the library's.
        try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }

    /// What's in a window: its views, and which of them are hidden.
    private static func inside(_ window: NSWindow) {
        guard let top = window.contentView?.superview ?? window.contentView else { return }
        say("   opaque \(window.isOpaque), background \(window.backgroundColor.description), shadow \(window.hasShadow)")
        func tell(_ view: NSView, _ depth: Int) {
            guard depth < 4 else { return }
            say(
                String(repeating: "  ", count: depth + 2)
                    + "\(type(of: view)) \(Int(view.frame.width))x\(Int(view.frame.height))"
                    + (view.isHidden ? " hidden" : "") + (view === window.contentView ? " (content)" : ""))
            view.subviews.forEach { tell($0, depth + 1) }
        }
        tell(top, 0)
    }

    /// How much of the strip's window is drawn at all, as it is on the screen: the window
    /// pictured by itself (a picture of all the app's windows together puts the main one
    /// over it, and the app can't picture the screen), and its dots that aren't
    /// see-through counted. Nothing of any other app's is in the picture.
    private static func measureStrip() {
        for strip in NSApp.windows where strip.isVisible && isStrip(strip) {
            // The window's number itself, not boxed up: that's the list macOS wants.
            var one: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: strip.windowNumber)]
            let (wide, high) = (64, 8)
            guard let only = CFArrayCreate(nil, &one, 1, nil),
                let alone = (OwnWindows() as PicturesWindows).pictured(only),
                let space = CGColorSpace(name: CGColorSpace.sRGB),
                let canvas = CGContext(
                    data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { continue }
            canvas.draw(alone, in: CGRect(x: 0, y: 0, width: wide, height: high))
            guard let dots = canvas.data else { continue }
            var solid = 0
            for dot in 0..<(wide * high) { solid += Int(dots.load(fromByteOffset: dot * 4 + 3, as: UInt8.self)) }
            say(String(format: "the strip's window by itself: %d%% of it is drawn", solid * 100 / (wide * high * 255)))
            // The window a press on the ✕ in the picture's top left corner would land on.
            if let screen = NSScreen.main?.frame {
                let number = NSWindow.windowNumber(
                    at: NSPoint(x: 40, y: screen.maxY - 62), belowWindowWithWindowNumber: 0)
                let landed = NSApp.windows.first { $0.windowNumber == number }
                say("a press on the top left corner's ✕ would land on: "
                    + (landed.map { String(describing: type(of: $0)) } ?? "another app's window"))
            }
            if solid > 0, let folder = ProcessInfo.processInfo.environment["MUSICORG_WINDOW_SHOTS"] {
                keep(strip, in: folder, as: "strip", wide: 1280, high: 34)
            }
        }
    }
}

/// A picture of some of the app's own windows, as they are on the screen.
private protocol PicturesWindows {
    func pictured(_ windows: CFArray) -> CGImage?
}

/// macOS's old way of picturing windows, which it has marked as on its way out since
/// macOS 14 in favour of one that pictures the screen and asks the owner's leave for it.
/// For the app's own windows the old way needs no leave, which is the point of this
/// check, so it's still used here, and only here. It's reached through the protocol
/// above because marking this one function as old, the same way macOS marks its own,
/// is what keeps the build free of a warning about it.
private struct OwnWindows: PicturesWindows {
    @available(macOS, deprecated: 14.0)
    func pictured(_ windows: CFArray) -> CGImage? {
        CGImage(
            windowListFromArrayScreenBounds: .null, windowArray: windows,
            imageOption: [.nominalResolution, .boundsIgnoreFraming])
    }
}

/// Adds up the time the main thread kept a question waiting 10 ms or more.
private final class BusyMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0.0
    private var longest = 0.0

    func start() {
        Thread.detachNewThread { [self] in
            while true {
                let asked = DispatchTime.now().uptimeNanoseconds
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let waited = Double(DispatchTime.now().uptimeNanoseconds - asked) / 1e6
                if waited >= 10 {
                    lock.withLock {
                        total += waited
                        longest = max(longest, waited)
                    }
                }
                Thread.sleep(forTimeInterval: 0.004)
            }
        }
    }

    func take() -> (total: Double, longest: Double) {
        lock.withLock {
            defer { (total, longest) = (0, 0) }
            return (total, longest)
        }
    }
}
