import AppKit
import MusicOrganizerKit
import Security
import ServiceManagement
import os

/// Bear Media started by macOS when the Mac starts, in the menu bar alone (the owner,
/// 2026-11-30: "bear media the whole app shouldnt start on startup, but the menu bar, should so
/// that it syncs no matter what"). While Settings → Sync's two switches are on and the library
/// is shared, an agent inside the app (`Contents/Library/LaunchAgents`, made by
/// `scripts/build_app.sh`) is in macOS's login items. At login macOS runs it, which starts the
/// app with `MenuBarSync.loginArgument`: the app starts as ever, engine and all, but its window
/// is made unseen and put away at once (`AppModel.startInMenuBar`), so there's only the bear,
/// and devices sync through the Mac from then on, as they do with the window closed to the menu
/// bar. Opening Bear Media brings the window, as it does from the menu bar.
///
/// The agent runs the app's own program rather than asking macOS to open the app, so it's
/// always this copy that starts, never another with the same id. macOS still knows it as the
/// app, so opening Bear Media from the Finder finds it rather than starting another (tried
/// 2026-11-30 with a copy under another id).
///
/// macOS lets the agent start only the build that added it to the login items (the app is
/// signed by the owner's own certificate, with no team behind it, so macOS holds the agent to
/// that build's fingerprint): after a rebuild the agent's copy was killed at login (2026-12-04,
/// "Launch Constraint Violation"). So the build that added it is noted (`MenuBarSync.addedByKey`),
/// and a rebuilt app, opened by the owner, takes the login item out and adds it again
/// (`MenuBarSync.loginItemStep`).
@MainActor
enum LoginStart {
    nonisolated private static let log = Logger(subsystem: "org.musicorganizer.app", category: "login")
    /// Every question for macOS's login items is asked here, never on the main thread: each is
    /// a message to macOS's own service, waited for (2026-12-07: with the disk busy, Bear Media
    /// hung waiting on it as it started, and each time it came to the front).
    nonisolated private static let queue = DispatchQueue(label: "org.musicorganizer.app.login-items")

    /// This start is macOS's, at login, not the owner's.
    static let atLogin = CommandLine.arguments.contains(MenuBarSync.loginArgument)
    /// The window is to be put away as soon as it's made (`MainWindowHook`).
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

    /// The agent, in the built app only: never the unseen copy (`unseen`) or a `swift run`,
    /// which have none and mustn't touch the owner's login items.
    nonisolated private static func service(unseen: Bool) -> SMAppService? {
        let agent = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LaunchAgents/\(MenuBarSync.agentPlist)")
        guard !unseen, Bundle.main.bundleURL.pathExtension == "app",
            FileManager.default.fileExists(atPath: agent.path)
        else { return nil }
        return SMAppService.agent(plistName: MenuBarSync.agentPlist)
    }

    /// macOS has the agent switched off (System Settings → General → Login Items → Allow in
    /// the Background): it can only be switched on there, by the owner. Asked away from the
    /// main thread (`queue`).
    static func offInSystemSettings() async -> Bool {
        let unseen = Snapshot.isOn
        return await withCheckedContinuation { answer in
            queue.async { answer.resume(returning: service(unseen: unseen)?.status == .requiresApproval) }
        }
    }

    static func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    private static var kept: Bool?
    private static var watching: NSObjectProtocol?

    /// macOS's login items kept in step with the switches: now, as the app starts, and from
    /// then on whenever they change.
    static func startKeeping() {
        keep()
        guard watching == nil else { return }
        watching = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { if wanted != kept { keep() } }
        }
    }

    /// The switches read here; the login items themselves changed away from the main thread.
    private static func keep() {
        let wanted = wanted
        kept = wanted
        let (unseen, atLogin) = (Snapshot.isOn, atLogin)
        queue.async { keep(wanted: wanted, atLogin: atLogin, unseen: unseen) }
    }

    nonisolated private static func keep(wanted: Bool, atLogin: Bool, unseen: Bool) {
        guard let service = service(unseen: unseen) else { return }
        let defaults = UserDefaults.standard
        let step = MenuBarSync.loginItemStep(
            wanted: wanted, status: status(service), atLogin: atLogin,
            addedBy: defaults.string(forKey: MenuBarSync.addedByKey), thisBuild: thisBuild)
        switch step {
        case .leave:
            return  // as it should be, or the owner's to change in System Settings
        case .add:
            add(service)
        case .addAgain:
            // Added by another build, which macOS would hold the agent to: out, and in again.
            log.notice("The login item was added by another build of Bear Media: adding it again.")
            forget(service)
            add(service)
        case .takeOut:
            // (Never by the agent's own copy: `loginItemStep`. Started by it, this copy is what
            // it runs, and macOS would stop it too. The next start the owner makes takes it
            // out, and one at login before then stops at once: `decide`.)
            forget(service)
        }
    }

    nonisolated private static func add(_ service: SMAppService) {
        do {
            // macOS runs the agent once as it's added: that copy finds this one and stops.
            try service.register()
            UserDefaults.standard.set(thisBuild, forKey: MenuBarSync.addedByKey)
            log.notice("Bear Media will start in the menu bar at login.")
        } catch {
            log.error("Couldn't add Bear Media to the login items: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Out of the login items (the uninstaller's `MenuBarSync.forgetArgument`, as the app
    /// starts and before anything of it is made, so it's asked there and then).
    private static func forget() {
        guard let service = service(unseen: Snapshot.isOn) else { return }
        forget(service)
    }

    nonisolated private static func forget(_ service: SMAppService) {
        guard [.enabled, .requiresApproval].contains(service.status) else { return }
        do {
            try service.unregister()
            UserDefaults.standard.removeObject(forKey: MenuBarSync.addedByKey)
            log.notice("Bear Media won't start at login any more.")
        } catch {
            log.error("Couldn't take Bear Media out of the login items: \(error.localizedDescription, privacy: .public)")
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

    /// This build's own fingerprint: the cdhash of the code running, which is what macOS holds
    /// the agent to. Nil if it can't be read (then the login item is left as it is).
    nonisolated static let thisBuild: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var onDisk: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &onDisk) == errSecSuccess, let onDisk else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(onDisk, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
            == errSecSuccess,
            let signing = info as? [String: Any], let unique = signing[kSecCodeInfoUnique as String] as? Data
        else { return nil }
        return unique.map { String(format: "%02x", $0) }.joined()
    }()
}
