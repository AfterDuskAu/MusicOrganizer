import AppKit
import MusicOrganizerKit
import SwiftUI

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
        Text(MenuBarSync.heading(model.sharing, stopped: model.syncingStopped))
        ForEach(MenuBarSync.devices(model.sharing), id: \.self) { line in
            Text(line)
        }
        // The engine stopped, or the library didn't open (it's tried again by itself too).
        if model.syncingStopped {
            Button("Try Again") { model.retry() }
        }
        Divider()
        Button("Open Bear Media") { open() }
        Button("Sync Settings…") {
            UserDefaults.standard.set("sharing", forKey: SettingsView.tabKey)
            model.goTo = .settings
            open()
        }
        Divider()
        Button("Quit Bear Media") { NSApp.terminate(nil) }
    }

    private func open() {
        // The window put away comes back as it was; one SwiftUI closed after all is made anew.
        if !model.showWindow() { openWindow(id: "main") }
    }
}

/// Beside SwiftUI's own delegate: opening the app again (the Finder, the Dock, Spotlight)
/// while it's in the menu bar brings its window back, and closing another of its windows
/// then (the browser's) doesn't quit it.
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainActor.assumeIsolated {
            guard let model, model.inMenuBar else { return true }
            return !model.showWindow()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !(model?.inMenuBar ?? false) }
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
            model.window = window
            model.takeCloseButton()
            // Started by macOS at login: the window is unseen from its first moment, and put
            // away once it's on the screen (`LoginStart`).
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
