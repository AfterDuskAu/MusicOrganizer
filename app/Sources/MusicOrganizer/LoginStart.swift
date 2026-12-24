import AppKit
import MusicOrganizerKit
import ServiceManagement
import os

/// Bear Media started by macOS when the Mac starts, in the menu bar alone (the owner,
/// 2026-11-30: "bear media the whole app shouldnt start on startup, but the menu bar, should so
/// that it syncs no matter what"). While Settings → Sync's two switches are on and the library
/// is shared, the app keeps a login file of its own in the owner's `~/Library/LaunchAgents`
/// (`MenuBarSync.loginFile`), naming this copy's program. At login macOS runs it, which starts
/// the app with `MenuBarSync.loginArgument`: the app starts as ever, engine and all, but its
/// window is made unseen and put away at once (`AppModel.startInMenuBar`), so there's only the
/// bear, and devices sync through the Mac from then on, as they do with the window closed to
/// the menu bar. Opening Bear Media brings the window, as it does from the menu bar.
///
/// The file runs the app's own program rather than asking macOS to open the app, so it's
/// always this copy that starts, never another with the same id. macOS still knows it as the
/// app, so opening Bear Media from the Finder finds it rather than starting another (tried
/// 2026-11-30 with a copy under another id).
///
/// Until 2026-12-07 it was an agent inside the app, added to macOS's login items through
/// `SMAppService`. The app is signed by the owner's own certificate, with no team behind it, so
/// macOS held that agent to the fingerprint of the build that first added it and killed every
/// later build's copy at login ("Launch Constraint Violation", 2026-12-04); taking it out and
/// adding it again freed it only from the next login, with a crash report at every rebuild
/// (tried on the owner's Mac, 7 and 8 December). A plain file is held
/// to nothing but the path it names: tried the same day, the same build ran from one. The old
/// agent is taken out of the login items by the owner's next start (`takeOutOldAgent`).
@MainActor
enum LoginStart {
    nonisolated private static let log = Logger(subsystem: "org.musicorganizer.app", category: "login")
    /// Every question for macOS's login items is asked here, never on the main thread: each is
    /// a message to macOS's own service, waited for (2026-12-07: with the disk busy, Bear Media
    /// hung waiting on it as it started, and each time it came to the front).
    nonisolated private static let queue = DispatchQueue(label: "org.musicorganizer.app.login-items")

    /// This start is macOS's, at login, not the owner's.
    nonisolated static let atLogin = CommandLine.arguments.contains(MenuBarSync.loginArgument)
    /// The app is in the menu bar from its first moment (`AppModel.inMenuBar`), and its window is put
    /// away as soon as it's made (`MainWindowHook`), unless it's asked for before that.
    private(set) static var intoMenuBar = false

    /// First thing as the app starts, before anything of it is made: a start at login with
    /// nothing to do quits at once, and one that's wanted goes into the menu bar.
    static func decide() {
        if CommandLine.arguments.contains(MenuBarSync.forgetArgument) {
            forget()
            exit(0)
        }
        switch MenuBarSync.launch(atLogin: atLogin, startsAtLogin: wanted, anotherRunning: anotherRunning) {
        case .window: break
        case .menuBar: intoMenuBar = true
        case .quit:
            log.notice("Started at login with nothing to do (open already, or switched off): stopping.")
            exit(0)
        }
    }

    /// Settings → Sync's two switches, and the library shared.
    static var wanted: Bool {
        let defaults = UserDefaults.standard
        return MenuBarSync.startsAtLogin(
            switchOn: defaults.object(forKey: MenuBarSync.key) as? Bool ?? true,
            atLoginOn: defaults.object(forKey: MenuBarSync.atLoginKey) as? Bool ?? true,
            sharing: defaults.bool(forKey: AppModel.sharingKey))
    }

    /// Another Bear Media of this id is running already.
    private static var anotherRunning: Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .contains { $0.processIdentifier != me && !$0.isTerminated }
    }

    /// The built app only: never the unseen copy (`unseen`) or a `swift run`, which mustn't
    /// touch the owner's login items.
    nonisolated private static func builtApp(unseen: Bool) -> Bool {
        !unseen && Bundle.main.bundleURL.pathExtension == "app"
    }

    nonisolated private static let appId = Bundle.main.bundleIdentifier ?? "org.musicorganizer.app"

    /// The login file, in the owner's own LaunchAgents folder.
    nonisolated private static var loginFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent(MenuBarSync.loginFile)
    }

    /// macOS has the login file switched off (System Settings → General → Login Items → Allow
    /// in the Background): it can only be switched on there, by the owner. Asked away from the
    /// main thread (`queue`).
    static func offInSystemSettings() async -> Bool {
        let unseen = Snapshot.isOn
        return await withCheckedContinuation { answer in
            queue.async {
                answer.resume(
                    returning: builtApp(unseen: unseen)
                        && SMAppService.statusForLegacyPlist(at: loginFileURL) == .requiresApproval)
            }
        }
    }

    static func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    private static var kept: Bool?
    private static var toldNotToReopen = false
    private static var watching: NSObjectProtocol?

    /// macOS's login items kept in step with the switches: now, as the app starts, and from
    /// then on whenever they change.
    static func startKeeping() {
        guard watching == nil else { return }
        keep()
        watching = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { _ in
            // Handed on, not waited for: named the main queue, whoever changed a setting on another
            // thread waited there until the main one was free (`Records.flush` waits for that one).
            Task { @MainActor in if wanted != kept { keep() } }
        }
    }

    /// The switches read here; the login items themselves changed away from the main thread.
    private static func keep() {
        let wanted = wanted
        kept = wanted
        let (unseen, atLogin) = (Snapshot.isOn, atLogin)
        // macOS isn't to open the app again by itself at login, window and all, beside the bear's own
        // start (2026-12-24).
        if let not = MenuBarSync.tellsNotToReopen(
            wanted: wanted, builtApp: builtApp(unseen: unseen), isTold: toldNotToReopen)
        {
            toldNotToReopen = not
            if not { NSApp.disableRelaunchOnLogin() } else { NSApp.enableRelaunchOnLogin() }
        }
        queue.async { keep(wanted: wanted, atLogin: atLogin, unseen: unseen) }
    }

    nonisolated private static func keep(wanted: Bool, atLogin: Bool, unseen: Bool) {
        guard builtApp(unseen: unseen) else { return }
        if !atLogin { takeOutOldAgent() }
        let file = loginFileURL
        let program = MenuBarSync.lastingProgram(Bundle.main.executableURL?.resolvingSymlinksInPath().path)
        let step = MenuBarSync.loginFileStep(
            wanted: wanted, atLogin: atLogin, existing: try? Data(contentsOf: file), program: program,
            appId: appId)
        switch step {
        case .leave:
            return  // as it should be, or the owner's to change in System Settings
        case .write:
            guard let program, let data = MenuBarSync.loginAgentData(program: program, appId: appId) else { return }
            do {
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
                log.notice("Bear Media will start in the menu bar at login.")
            } catch {
                log.error("Couldn't write Bear Media's login file: \(error.localizedDescription, privacy: .public)")
            }
        case .remove:
            removeLoginFile()
        }
    }

    /// The login file deleted. Only the file: what macOS started from it at this login is left
    /// running (asking launchd to let go of it would stop this very app, when it's the copy
    /// started at login), and it's started from nothing at the next.
    nonisolated private static func removeLoginFile() {
        let file = loginFileURL
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            try FileManager.default.removeItem(at: file)
            log.notice("Bear Media won't start at login any more.")
        } catch {
            log.error("Couldn't delete Bear Media's login file: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Out of what macOS starts at login (the uninstaller's `MenuBarSync.forgetArgument`, as the
    /// app starts and before anything of it is made, so it's done there and then).
    private static func forget() {
        guard builtApp(unseen: Snapshot.isOn) else { return }
        takeOutOldAgent()
        removeLoginFile()
    }

    /// The agent of 2026-11-30 to 12-07 out of macOS's login items, where it's still there: at
    /// every login macOS tried to start it and stopped it. By the owner's own start only (never
    /// the copy started at login: `MenuBarSync.oldAgentGoes`); the app no longer adds it.
    nonisolated private static func takeOutOldAgent() {
        let agent = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LaunchAgents/\(MenuBarSync.agentPlist)")
        guard FileManager.default.fileExists(atPath: agent.path) else { return }
        let service = SMAppService.agent(plistName: MenuBarSync.agentPlist)
        guard MenuBarSync.oldAgentGoes(status: status(service), atLogin: atLogin) else {
            UserDefaults.standard.removeObject(forKey: MenuBarSync.addedByKey)
            return
        }
        do {
            try service.unregister()
            UserDefaults.standard.removeObject(forKey: MenuBarSync.addedByKey)
            log.notice("The old login agent is out of the login items.")
        } catch {
            log.error("Couldn't take the old login agent out of the login items: \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated private static func status(_ service: SMAppService) -> MenuBarSync.LoginItemStatus {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        default: .notFound
        }
    }
}
