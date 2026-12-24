import Foundation

/// A developer's unseen copy of the app (`MUSICORG_SNAPSHOT` or `MUSICORG_BENCH`): never the
/// copy the owner uses. Its engine shares on this computer only, never the home network, and it
/// never announces itself with Bonjour (2026-12-24: a scratch profile with syncing on answered on
/// the real port, where the owner's devices sync, and a device told "not paired" there marks its
/// pairing lost).
public enum UnseenCopy {
    /// The engine's setting for a share on this computer only (127.0.0.1), at that port.
    public static let loopbackKey = "MUSICORG_SHARE_LOOPBACK"
    /// The port an unseen copy's share has when the shell gave none (or one that isn't a port).
    public static let standardPort = 47840
    /// The port the owner's own share has, which devices know: never an unseen copy's (on this
    /// computer, a share at 127.0.0.1 there would answer what's asked of the owner's).
    public static let devicesPort = 38521

    /// Whether this is an unseen copy, by the environment the app was started with.
    public static func isOn(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        ["MUSICORG_SNAPSHOT", "MUSICORG_BENCH"].contains { !(environment[$0] ?? "").isEmpty }
    }

    /// What's added to the engine's environment: in an unseen copy, the share on this computer
    /// only, at the shell's own port if it gave a good one (not `devicesPort`), else
    /// `standardPort`, whatever else it said; nothing in the owner's copy.
    public static func engineEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment)
        -> [String: String]
    {
        guard isOn(environment) else { return [:] }
        let given = environment[loopbackKey].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let port = given.flatMap { (1...65535).contains($0) && $0 != devicesPort ? $0 : nil } ?? standardPort
        return [loopbackKey: String(port)]
    }

    /// Whether a folder is a scratch one: outside the home of the account running the app, by
    /// the system's own record whatever `HOME` says. The bench's steps that change files or
    /// switch libraries act only on one, never on the owner's library or Movies folder (2026-12-24,
    /// a second reader: `convert=` would have kept a copy in the real Movies folder if the engine's
    /// own hadn't been named yet). None isn't one.
    public static func isScratch(_ path: String?, realHome: String = realHome) -> Bool {
        guard let path, !path.isEmpty, !realHome.isEmpty else { return false }
        let folder = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let home = URL(fileURLWithPath: realHome).resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        return folder != home && !folder.hasPrefix(home.hasSuffix("/") ? home : home + "/")
    }

    /// The home of the account running the app, as the system records it (never `HOME`).
    public static var realHome: String {
        guard let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir else { return "" }
        return String(cString: dir)
    }
}
