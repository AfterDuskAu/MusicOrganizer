import AppKit
import MusicOrganizerKit
import SwiftUI
import os

/// The bear in the menu bar (the owner, 2026-11-30: "an icon in the top right corner of the
/// mac, that even with the bear media mac closed, it will still sync last watched, watched time
/// from other devices"). While Settings → Sync's switch is on and the library is shared,
/// closing Bear Media (its red button, ⌘W, ⌘Q, a picture's red button in full screen) puts its
/// window away instead of quitting (`AppModel.closeToMenuBar`): the Dock's icon and the menus go,
/// what's playing stops, and the app keeps running, so the engine keeps sharing and the app keeps
/// taking in what paired devices send (`takeWatching`) and giving it to the others. The bear's
/// menu brings the window back as it was left, or quits altogether; so does opening the app
/// again from the Finder, and Bear Media → Quit Bear Media Completely (⌥⌘Q). macOS's own quit
/// (shutting down, logging out) quits as ever. The bear and its menu are mine, until the owner
/// draws them.
enum MenuBar {
    /// The bear's head from the app's icon (`scripts/BearDrawing.swift`: a 256 square, y down),
    /// as one shape, as menu bar icons are: the head and ears; the inner ears, eyes and muzzle
    /// cut out; the nose put back. macOS colours it for a light or a dark menu bar.
    static let bear: NSImage = {
        let box = CGRect(x: 63, y: 41, width: 130, height: 113)  // the head's own, in the icon
        let height: CGFloat = 16
        let scale = height / box.height
        let size = NSSize(width: (box.width * scale).rounded(.up), height: height)
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: (size.width - box.width * scale) / 2, y: 0)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.minX, y: -box.minY)
            func oval(_ x: CGFloat, _ y: CGFloat, _ across: CGFloat, _ down: CGFloat) -> CGRect {
                CGRect(x: x - across, y: y - down, width: across * 2, height: down * 2)
            }
            context.setFillColor(NSColor.black.cgColor)
            context.fillEllipse(in: oval(84, 62, 21, 21))
            context.fillEllipse(in: oval(172, 62, 21, 21))
            context.fillEllipse(in: oval(128, 100, 63, 54))
            context.setBlendMode(.clear)
            context.fillEllipse(in: oval(80, 59, 9.5, 9.5))
            context.fillEllipse(in: oval(176, 59, 9.5, 9.5))
            context.fillEllipse(in: oval(105, 94, 7.6, 8.4))
            context.fillEllipse(in: oval(151, 94, 7.6, 8.4))
            context.fillEllipse(in: oval(128, 127, 28, 19.5))
            context.setBlendMode(.normal)
            context.fillEllipse(in: oval(128, 118, 11.5, 7.6))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Bear Media"
        return image
    }()
}

/// The bear's menu: whether devices can sync and when each last did, then Open Bear Media,
/// Sync Settings and Quit.
struct MenuBarMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = MainWindowNet.keep(openWindow)
        Text(MenuBarSync.heading(model.sharing, stopped: model.syncingStopped, failed: model.syncingFailed))
        ForEach(MenuBarSync.devices(model.sharing), id: \.self) { line in
            Text(line)
        }
        if model.sharing?.on != true, let off = MenuBarSync.offHere(othersOn: model.otherProfilesSharing) {
            Text(off)
        }
        // The engine stopped, or the library didn't open (it's tried again by itself too).
        if model.syncingStopped {
            Button("Try Again") { model.retry() }
        }
        Divider()
        Button("Open Bear Media") { open() }
        Button("Sync Settings…") {
            model.openSettings(at: "sharing")
            open()
        }
        Divider()
        Button("Quit Bear Media") { model.quit() }
    }

    private func open() {
        // The window put away comes back as it was; one SwiftUI closed after all, or never made (at a
        // start at login), is made anew, and looked for a second later.
        guard !model.showWindow() else { return }
        openWindow(id: MusicOrganizerApp.mainWindowID)
        AppDelegate.lookForMainWindow(in: 1, openWindowTried: true)
    }
}

/// Beside SwiftUI's own delegate: the app's start; opening the app again (the Finder, the Dock,
/// Spotlight) while it's in the menu bar brings its window back; and closing another of its
/// windows then (the browser's) doesn't quit it.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The app's model, handed over as the app is made (`MusicOrganizerApp.init`), before any window.
    @MainActor static var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            if let film = Bench.openedWith { Self.open([film]) }
            Self.begin()
            Self.lookForMainWindow(in: MenuBarSync.mainWindowCheckDelay)
            Self.started = true
            if let model = Self.model { Bench.openLater(model) }
        }
    }

    /// The engine and all that syncs started, and macOS's login items kept in step with Settings →
    /// Sync, whatever becomes of the window (2026-12-24). Until then all of it waited for the window's
    /// own first moment: on 8 December SwiftUI made none, and at a start at login, where none is
    /// looked for, nothing would have synced and nothing would have said so.
    @MainActor private static func begin() {
        LoginStart.startKeeping()
        Task { await model?.start() }
    }

    @MainActor static func lookForMainWindow(in seconds: TimeInterval, openWindowTried: Bool = false) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated { makeMainWindowIfMissing(again: openWindowTried) }
        }
    }

    /// The main window made, if SwiftUI didn't make it as the app started, or as it was asked for
    /// (`MenuBarSync.mainWindowMissing`, 2026-12-08: only the bear showed, and nothing started
    /// until the app was opened again): `MainWindowNet.make`.
    @MainActor
    private static func makeMainWindowIfMissing(again: Bool) {
        guard MenuBarSync.mainWindowMissing(
            unseen: Snapshot.isOn, windowShowing: MainWindowNet.mainWindow?.isVisible == true,
            inMenuBar: model?.inMenuBar ?? LoginStart.intoMenuBar, hidden: NSApp.isHidden)
        else { return }
        guard let how = MainWindowNet.make(withoutOpenWindow: again) else { return }
        NSApp.activate(ignoringOtherApps: true)
        if Bench.isOn { Bench.say("BENCH launch: the main window wasn't made: made it (\(how))") }
        // SwiftUI's `openWindow` is looked at again a second later: if still no window shows,
        // the net's other ways are tried (the reopen message brought it back on 8 December).
        guard how == "openWindow", !again else { return }
        lookForMainWindow(in: 1, openWindowTried: true)
    }

    @MainActor private static var started = false

    /// Open With → Bear Media, and a film dropped on its icon (2026-12-25; what it opens is in
    /// scripts/build_app.sh). The window first, put away in the menu bar, in the Dock or behind
    /// another; when this is what started the app, macOS says it before the app has begun, and the
    /// window is on its way. The film waits for it, and for the library (`AppModel.openFiles`).
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { Self.open(urls) }
    }

    @MainActor static func open(_ urls: [URL]) {
        guard let model else { return }
        if started, !model.showWindow() {
            MainWindowNet.make()
            lookForMainWindow(in: 1, openWindowTried: true)
        }
        model.openFiles(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainActor.assumeIsolated {
            guard let model = Self.model, model.inMenuBar else { return true }
            guard !model.showWindow() else { return false }
            // No window to bring back: SwiftUI makes one now, and it's looked for a second later.
            Self.lookForMainWindow(in: 1)
            return true
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // (`MUSICORG_BENCH`'s `windownet` closes the window for good, to make it again.)
        MainActor.assumeIsolated { !(Self.model?.inMenuBar ?? false) && !Bench.holdsOpen }
    }
}

/// The main window made by hand, when SwiftUI didn't make it as the app started (2026-12-08;
/// `AppDelegate.makeMainWindowIfMissing`). Why SwiftUI sometimes doesn't isn't known: test apps
/// made like Bear Media made their window after every kind of quit and start tried (9 and 20
/// December), the start at login and the quit with the window put away included.
///
/// **SwiftUI's own `openWindow` comes first** (2026-12-20). It's kept as the app starts, by the
/// Settings… menu item (`SettingsCommand`) and the bear's menu (`MenuBarMenu`), whose views
/// SwiftUI reads then to build the menus. Tried on a test app whose window SwiftUI was told not
/// to make at launch: `openWindow` made it, but the Window menu had no item for a window that
/// was never made, and asking the app to reopen (macOS's message, or LaunchServices) made
/// nothing. Until then the net began with that item, then the reopen message, so on a start
/// like 8 December's it would likely have made no window either.
@MainActor
enum MainWindowNet {
    private static var openWindow: OpenWindowAction?

    /// SwiftUI's way of opening a window, kept from a view of the menus as SwiftUI reads it.
    static func keep(_ action: OpenWindowAction) {
        if openWindow == nil { openWindow = action }
    }

    static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == MusicOrganizerApp.mainWindowID }
    }

    /// Makes the main window, or shows it if it's made but not showing; says how, in the
    /// system log (`launch`) and back. Nil: there was no way to. SwiftUI's `openWindow` first,
    /// for either, unless it was tried a moment ago and no window came (`withoutOpenWindow`);
    /// the rest only if it wasn't kept or didn't work.
    @discardableResult
    static func make(withoutOpenWindow: Bool = false) -> String? {
        let made = mainWindow != nil
        if withoutOpenWindow {
            log.notice("SwiftUI's openWindow made no window a second ago: trying the other ways.")
        } else if let openWindow {
            // (A window that's made but not showing, SwiftUI brings forward.)
            log.notice("The main window wasn't showing as Bear Media started (made already: \(made)): opening it.")
            openWindow(id: MusicOrganizerApp.mainWindowID)
            return "openWindow"
        }
        if let main = mainWindow {
            log.notice("The main window wasn't showing as Bear Media started: showing it.")
            main.makeKeyAndOrderFront(nil)
            return "shown"
        }
        let menu = NSApp.windowsMenu
        if let menu, let item = menu.items.firstIndex(where: { $0.title == MusicOrganizerApp.mainWindowTitle }) {
            log.notice("The main window wasn't made as Bear Media started: making it from the Window menu.")
            menu.performActionForItem(at: item)
            return "Window menu"
        }
        // What brought it back on 8 December: macOS's own message to an app opened again.
        let items = menu?.items.map(\.title).joined(separator: ", ") ?? "no Window menu"
        log.notice("The main window wasn't made as Bear Media started, and isn't in the Window menu (\(items, privacy: .public)): opening the app again.")
        let me = NSAppleEventDescriptor(processIdentifier: ProcessInfo.processInfo.processIdentifier)
        let reopen = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: me, returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        do {
            _ = try reopen.sendEvent(options: [.noReply], timeout: 2)
        } catch {
            log.error("Couldn't open Bear Media's main window: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        return "reopen"
    }

    private static let log = Logger(subsystem: "org.musicorganizer.app", category: "launch")
}

/// The app menu's Settings… (a page of the app, not a window of its own: the owner, 2026-10-07).
/// A view of its own so it can keep SwiftUI's `openWindow` for `MainWindowNet` as the menus are
/// built, before any window is.
struct SettingsCommand: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = MainWindowNet.keep(openWindow)
        Button("Settings…") { model.goTo = .settings }
            .keyboardShortcut(",")
            // It opened under the film, unseen, and shutting the film came back to it (2026-12-29).
            .disabled(model.film.isOpen || model.pictureFullScreen)
    }
}

/// Tells the model which window is the app's own, and gives its red button to
/// `AppModel.closeWindow` (macOS would close it for good, and with it the app).
struct MainWindowHook: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> NSView { Hook(model: model) }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Hook: NSView {
        let model: AppModel

        init(model: AppModel) {
            self.model = model
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not from a nib") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            // The unseen copy's window, see-through from its first moment (`Snapshot` hides it
            // a moment later too): a window made again by the net is never seen.
            if Snapshot.isOn { (window.alphaValue, window.ignoresMouseEvents) = (0, true) }
            model.window = window
            model.takeCloseButton()
            // Started by macOS at login: the window is unseen from its first moment, and put
            // away once it's on the screen (`LoginStart`), unless it was asked for already.
            if LoginStart.intoMenuBar { model.startInMenuBar() }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// A button's target for a closure: AppKit calls a method of an object.
final class ButtonTarget: NSObject {
    var pressed: () -> Void = {}

    @objc func press(_ sender: Any?) { pressed() }
}
