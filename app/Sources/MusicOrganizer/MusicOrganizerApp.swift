import AppKit
import MusicOrganizerKit
import SwiftUI

@main
struct MusicOrganizerApp: App {
    @State private var model: AppModel
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    /// Settings → Sync's switch for the bear in the menu bar (2026-11-30), and whether the
    /// library is shared: closing leaves the bear there only with both (`MenuBarSync`).
    @AppStorage(MenuBarSync.key) private var keepSyncing = true
    @AppStorage(AppModel.sharingKey) private var sharing = false
    /// The main window's scene: its id, and its title, which is its item in the Window menu.
    static let mainWindowID = "main"
    static let mainWindowTitle = "Bear Media"

    init() {
        // Started by macOS at login (2026-11-30): with nothing to do this copy stops here,
        // before anything of it is made; else it starts in the menu bar alone.
        LoginStart.decide()
        let model = AppModel()
        _model = State(initialValue: model)
        // The app's start isn't left to its window (`AppDelegate.begin`).
        AppDelegate.model = model
        Theme.current.putOn()
        // Started as a plain program (`swift run`) the app would have no Dock icon or
        // menu bar; in the built app this changes nothing. At login, no Dock icon either.
        NSApplication.shared.setActivationPolicy(Snapshot.isOn || LoginStart.intoMenuBar ? .accessory : .regular)
        StallWatch.shared.startIfAsked()
        Snapshot.startIfAsked()
        Bench.startIfAsked()
    }

    private var staysInMenuBar: Bool { MenuBarSync.staysWhenClosed(switchOn: keepSyncing, sharing: sharing) }

    private func bearTakenOut() {
        let what = MenuBarSync.bearTakenOut(
            stays: staysInMenuBar, unseen: Snapshot.isOn, inMenuBar: model.inMenuBar)
        if what != .nothing { keepSyncing = false }
        guard what == .switchedOffAndQuits else { return }
        DispatchQueue.main.async {
            // Not Now: the bear is put back, or there'd be nothing left to see of it.
            guard model.goesAhead("Quit Bear Media now?", doing: "Quitting", button: "Quit Anyway") else {
                keepSyncing = true
                return
            }
            NSApp.terminate(nil)
        }
    }

    var body: some Scene {
        // The main window comes first: the first scene is the one opened at launch.
        Window(Self.mainWindowTitle, id: Self.mainWindowID) {
            RootView()
                .environment(model)
                .typedAsTyped()
                .frame(minWidth: 880, minHeight: 540)
                .dressed()
                .background(WindowLook())
                .background(MainWindowHook(model: model))
                .task {
                    // Not at a start at login, unless it has been asked for since.
                    if !Snapshot.isOn, !model.inMenuBar { NSApplication.shared.activate(ignoringOtherApps: true) }
                    await model.start()  // begun before this by `AppDelegate.begin`; once only
                }
        }
        .defaultSize(width: 1180, height: 760)
        .leftUnmadeForBench()
        .commands {
            CommandGroup(after: .newItem) {
                Button("Choose Library Folder…") { model.chooseLibrary() }
                    .keyboardShortcut("o")
                Button("New Playlist…") { model.newPlaylist() }
                    .keyboardShortcut("n")
                    .disabled(model.phase != .ready)
                Button("Refresh") { model.refresh() }
                    .keyboardShortcut("r")
                    .disabled(model.phase != .ready)
            }
            // ⌘W and ⌘Q close through the app (2026-11-30): with the bear in the menu bar,
            // the window is put away and the app keeps syncing (`AppModel.closeWindow`).
            CommandGroup(replacing: .saveItem) {
                Button("Close") { model.closeKeyWindow() }
                    .keyboardShortcut("w")
            }
            CommandGroup(replacing: .appTermination) {
                if staysInMenuBar {
                    Button("Close to the Menu Bar") { model.closeWindow(quitting: true) }
                        .keyboardShortcut("q")
                    Button("Quit Bear Media Completely") { model.quit() }
                        .keyboardShortcut("q", modifiers: [.command, .option])
                } else {
                    Button("Quit Bear Media") { model.quit() }
                        .keyboardShortcut("q")
                }
            }
            // Settings is a page of the app, not a window of its own (owner, 2026-10-07).
            CommandGroup(replacing: .appSettings) {
                SettingsCommand(model: model)
            }
            // View → Columns: what's shown beside each song, for every list at once.
            CommandGroup(after: .sidebar) {
                ColumnsMenu()
            }
            CommandMenu("Controls") {
                // The film's while one is open, and the music's otherwise (`AppModel.press`).
                let film = model.film.isOpen
                Button((film ? !model.film.paused : model.player.isGoing) ? "Pause" : "Play") {
                    model.press(.toggle)
                }
                .keyboardShortcut("p")
                .disabled(!film && model.player.current == nil)
                Button(film ? "Next Episode" : "Next Song") { model.press(.next) }
                    .keyboardShortcut(.rightArrow)
                    .disabled(film ? model.nextEpisode == nil : !model.player.canGoNext)
                Button(film ? "Previous Episode" : "Previous Song") { model.press(.previous) }
                    .keyboardShortcut(.leftArrow)
                    .disabled(film ? model.previousEpisode == nil : model.player.current == nil)
                Divider()
                Toggle("Shuffle", isOn: Binding(
                    get: { model.player.queue.shuffle }, set: { model.player.setShuffle($0) }))
                Button("Repeat: \(model.player.queue.repeatMode.label)") {
                    model.player.cycleRepeat()
                }
                // The film that's open (2026-12-23): how fast it plays, and its subtitles.
                Divider()
                Picker("Film Speed", selection: Binding(
                    get: { model.film.speed }, set: { model.film.play(atSpeed: $0) })
                ) {
                    ForEach(FilmSpeed.all, id: \.self) { Text(FilmSpeed.name($0)).tag($0) }
                }
                .disabled(!model.film.isOpen)
                Menu("Film Subtitles") { SubtitleItems(film: model.film) }
                    .disabled(!model.film.isOpen)
            }
        }
        // The bear (2026-11-30): never from the unseen copy, which mustn't show in the owner's
        // menu bar. Taken out of the menu bar by hand (⌘-drag), it's the switch turned off.
        MenuBarExtra(
            isInserted: Binding(
                get: { staysInMenuBar && !Snapshot.isOn },
                set: { if !$0 { bearTakenOut() } })
        ) {
            MenuBarMenu().environment(model)
        } label: {
            Image(nsImage: MenuBar.bear)
        }
    }
}

extension Scene {
    /// Not made as the app starts, for `MUSICORG_BENCH_NO_WINDOW`; else as SwiftUI does by itself.
    func leftUnmadeForBench() -> some Scene {
        if #available(macOS 15.0, *) {
            return defaultLaunchBehavior(Bench.opensAfter == nil ? .automatic : .suppressed)
        }
        return self
    }
}
