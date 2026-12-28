import Foundation

/// One person's corner of the app on this computer: a name, and a library folder of
/// their own. Nothing online: a profile isn't an account anywhere, and has no password.
/// Each has its own music, downloads, playlists, favourites, sign-ins and settings.
public struct Profile: Codable, Identifiable, Equatable, Sendable {
    /// The first profile's id. The engine uses it too when nobody says which profile
    /// (the command line), so what was there before profiles belongs to the first one.
    public static let firstId = "default"

    public let id: String
    public var name: String
    /// The profile's library folder; nil until one has been chosen.
    public var libraryRoot: String?
    /// The last folder that opened as its library (2026-12-24): offered again when one chosen since
    /// won't open (`ProfileList.folderThatOpened`). Nil until one has opened.
    public var openedRoot: String?
    /// A library that hasn't been made yet: the engine makes it when it's first opened.
    public var isNew: Bool
    /// A child's profile (owner, 2026-10-03). Since 2026-10-07 it looks up only clean
    /// songs: of a clean and an explicit version only the clean one is shown, and a song
    /// with no clean version is left out and named.
    public var isChild: Bool
    /// In a child's profile: a song with no clean version may be shown as it is.
    public var allowsExplicit: Bool
    /// In a child's profile: Video Finder, Explore and channels are there, though no video in them
    /// carries a rating (2026-12-24, the owner's yes to "a child's age ratings also hide films in
    /// your Movies folder, on Home and in Video Finder"). Off as standard, for one made before it too.
    public var allowsVideos = false
    /// In a child's profile (2026-11-05): the Australian ratings its films and series may
    /// have (`AustralianRating`), or nil for any. Kept to these, a title with no rating known
    /// (Australia's, else the UK's, else the US's: the engine's) isn't shown. Finding ratings needs the computer's TMDB key; without it
    /// none is known, so nothing is shown (2026-12-24; until then nothing was kept out).
    public var allowedRatings: [String]?
    /// When its child mark or its ratings were last changed on this Mac (the owner's yes, 2026-12-23:
    /// "A child's age ratings set on the Mac also apply on the iPad, tablet and TVs"): given to the
    /// engine with the profiles, so a paired device takes the change. Noted at each change from then
    /// on; nil for a profile not changed since.
    public var ratingsChanged: Date?

    public init(
        id: String, name: String, libraryRoot: String? = nil, isNew: Bool = false,
        isChild: Bool = false, allowsExplicit: Bool = false
    ) {
        self.id = id
        self.name = name
        self.libraryRoot = libraryRoot
        self.isNew = isNew
        self.isChild = isChild
        self.allowsExplicit = allowsExplicit
        self.allowedRatings = nil
    }

    /// The ratings a child's profile is kept to, or nil when it isn't kept to any.
    public var ratingsKept: Set<String>? {
        guard isChild, let allowedRatings else { return nil }
        return Set(allowedRatings)
    }

    /// Whether Video Finder, Explore and channels are in this profile.
    public var showsVideos: Bool { !isChild || allowsVideos }

    private enum Keys: String, CodingKey {
        case id, name, libraryRoot, openedRoot, isNew, isChild, allowsExplicit, allowsVideos, allowedRatings, ratingsChanged
    }

    /// A list saved before there was a child's mark reads as nobody's being a child's.
    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: Keys.self)
        id = try saved.decode(String.self, forKey: .id)
        name = try saved.decode(String.self, forKey: .name)
        libraryRoot = try saved.decodeIfPresent(String.self, forKey: .libraryRoot)
        openedRoot = try? saved.decodeIfPresent(String.self, forKey: .openedRoot)
        isNew = try saved.decodeIfPresent(Bool.self, forKey: .isNew) ?? false
        isChild = try saved.decodeIfPresent(Bool.self, forKey: .isChild) ?? false
        allowsExplicit = try saved.decodeIfPresent(Bool.self, forKey: .allowsExplicit) ?? false
        allowsVideos = try saved.decodeIfPresent(Bool.self, forKey: .allowsVideos) ?? false
        allowedRatings = try saved.decodeIfPresent([String].self, forKey: .allowedRatings)
        ratingsChanged = try? saved.decodeIfPresent(Date.self, forKey: .ratingsChanged)
    }

    public func encode(to encoder: Encoder) throws {
        var saved = encoder.container(keyedBy: Keys.self)
        try saved.encode(id, forKey: .id)
        try saved.encode(name, forKey: .name)
        try saved.encodeIfPresent(libraryRoot, forKey: .libraryRoot)
        try saved.encodeIfPresent(openedRoot, forKey: .openedRoot)
        try saved.encode(isNew, forKey: .isNew)
        try saved.encode(isChild, forKey: .isChild)
        try saved.encode(allowsExplicit, forKey: .allowsExplicit)
        try saved.encode(allowsVideos, forKey: .allowsVideos)
        try saved.encodeIfPresent(allowedRatings, forKey: .allowedRatings)
        try saved.encodeIfPresent(ratingsChanged, forKey: .ratingsChanged)
    }
}

/// The profiles on this computer, and which one is in use.
public struct ProfileList: Codable, Equatable, Sendable {
    public private(set) var profiles: [Profile]
    public private(set) var currentId: String

    public static let longestName = 40

    public enum Problem: Error, Equatable, LocalizedError {
        case noName, tooLong, taken(String), sameFolder(String), lastOne, inUse

        public var errorDescription: String? {
            switch self {
            case .noName: "A profile needs a name."
            case .tooLong: "That name is too long (the limit is \(ProfileList.longestName) characters)."
            case .taken(let name): "There's already a profile called \(name)."
            case .sameFolder(let name):
                "That folder is \(name)'s library. Each profile needs a folder of its own, "
                    + "or the music would be mixed."
            case .lastOne: "There has to be at least one profile."
            case .inUse: "Switch to another profile first, then remove this one."
            }
        }
    }

    /// The list before there were profiles: one, with the library that was in use.
    public init(firstNamed name: String, libraryRoot: String?) {
        let shown = name.trimmingCharacters(in: .whitespacesAndNewlines)
        profiles = [
            Profile(id: Profile.firstId, name: shown.isEmpty ? "Me" : shown, libraryRoot: libraryRoot)
        ]
        currentId = Profile.firstId
    }

    public var current: Profile {
        profiles.first { $0.id == currentId } ?? profiles[0]
    }

    public func profile(_ id: String) -> Profile? { profiles.first { $0.id == id } }

    /// A name as it's kept: trimmed, single spaces. Throws if it can't be one, or is
    /// another profile's already (whatever its capitals).
    public func checked(name: String, for id: String? = nil) throws -> String {
        let shown = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !shown.isEmpty else { throw Problem.noName }
        guard shown.count <= Self.longestName else { throw Problem.tooLong }
        if let other = profiles.first(where: {
            $0.id != id && $0.name.compare(shown, options: .caseInsensitive) == .orderedSame
        }) {
            throw Problem.taken(other.name)
        }
        return shown
    }

    /// Add a profile with a library folder of its own (made by the engine when it's
    /// first opened). `newId` makes the id; it's given in tests.
    @discardableResult
    public mutating func add(
        name: String, libraryRoot: String, isChild: Bool = false, ratings: Set<String> = [],
        newId: () -> String = ProfileList.newId, now: Date = Date()
    ) throws -> Profile {
        let shown = try checked(name: name)
        if let owner = owner(of: libraryRoot) { throw Problem.sameFolder(owner.name) }
        var id = newId()
        while profiles.contains(where: { $0.id == id }) { id = Self.newId() }
        var made = Profile(
            id: id, name: shown, libraryRoot: libraryRoot, isNew: true, isChild: isChild)
        if isChild {
            made.ratingsChanged = now  // made a child's: that's a change for the devices
            let ticked = AustralianRating.offered.filter(ratings.contains)
            made.allowedRatings = ticked.isEmpty ? nil : ticked
        }
        profiles.append(made)
        return made
    }

    public mutating func rename(_ id: String, to name: String) throws {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].name = try checked(name: name, for: id)
    }

    /// Take a profile off the list. Its library folder and everything in it stay where
    /// they are: nothing is deleted. The one in use can't be removed, nor the last one.
    public mutating func remove(_ id: String) throws {
        guard profiles.count > 1 else { throw Problem.lastOne }
        guard id != currentId else { throw Problem.inUse }
        profiles.removeAll { $0.id == id }
    }

    /// Mark a profile as a child's, or take the mark off. A change is noted with its time
    /// (`ratingsChanged`), for the paired devices.
    public mutating func setChild(_ id: String, _ isChild: Bool, now: Date = Date()) {
        guard let index = profiles.firstIndex(where: { $0.id == id }), profiles[index].isChild != isChild else { return }
        profiles[index].isChild = isChild
        profiles[index].ratingsChanged = now
    }

    /// In a child's profile, let a song with no clean version be shown as it is, or not.
    public mutating func setAllowsExplicit(_ id: String, _ allows: Bool) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].allowsExplicit = allows
    }

    /// In a child's profile, let Video Finder, Explore and channels in, or not.
    public mutating func setAllowsVideos(_ id: String, _ allows: Bool) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].allowsVideos = allows
    }

    /// A rating ticked for a child's profile, or unticked (2026-11-05). The first one ticked
    /// keeps the profile to it; unticking the last leaves it kept to none, so any rating.
    public mutating func setRating(_ id: String, _ rating: String, allowed: Bool, now: Date = Date()) {
        guard let index = profiles.firstIndex(where: { $0.id == id }), AustralianRating.offered.contains(rating)
        else { return }
        var kept = Set(profiles[index].allowedRatings ?? [])
        if allowed { kept.insert(rating) } else { kept.remove(rating) }
        let allowedNow = kept.isEmpty ? nil : AustralianRating.offered.filter(kept.contains)
        guard allowedNow != profiles[index].allowedRatings else { return }
        profiles[index].allowedRatings = allowedNow
        profiles[index].ratingsChanged = now
    }

    /// A child's profile shown any rating again.
    public mutating func allowAnyRating(_ id: String, now: Date = Date()) {
        guard let index = profiles.firstIndex(where: { $0.id == id }), profiles[index].allowedRatings != nil else { return }
        profiles[index].allowedRatings = nil
        profiles[index].ratingsChanged = now
    }

    public mutating func switchTo(_ id: String) {
        if profiles.contains(where: { $0.id == id }) { currentId = id }
    }

    /// The profile in use got a library folder (chosen by hand), or its new library
    /// has now been made.
    public mutating func setCurrentLibrary(_ root: String?, isNew: Bool = false) {
        guard let index = profiles.firstIndex(where: { $0.id == currentId }) else { return }
        profiles[index].libraryRoot = root
        profiles[index].isNew = isNew
    }

    /// The engine has made this profile's new library (which may not be the profile in use any
    /// more: another can be chosen meanwhile).
    public mutating func libraryMade(for id: String) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].isNew = false
    }

    /// A library has been made at `root` for a profile, which may not be the one in use any more
    /// (2026-12-28: another opened while it was being made was given the new, empty folder for its own).
    /// Not when another folder was chosen for it meanwhile. Returns whether it has it.
    @discardableResult
    public mutating func libraryMade(at root: String, for id: String, insteadOf before: String?) -> Bool {
        guard let index = profiles.firstIndex(where: { $0.id == id }), profiles[index].libraryRoot == before
        else { return false }
        profiles[index].libraryRoot = root
        profiles[index].isNew = false
        return true
    }

    /// The profile's library at `root` has opened: remembered, for the day another folder is chosen and
    /// won't (`folderThatOpened`). Only the folder the profile has: not one the app was started with.
    /// Returns whether that's news.
    @discardableResult
    public mutating func libraryOpened(_ root: String, for id: String) -> Bool {
        guard let index = profiles.firstIndex(where: { $0.id == id }), let its = profiles[index].libraryRoot,
            Self.folderKey(its) == Self.folderKey(root), profiles[index].openedRoot != its
        else { return false }
        profiles[index].openedRoot = its
        return true
    }

    /// The folder to go back to when the one chosen for the profile in use won't open: the last that did,
    /// unless it's that very one, or another profile's by now.
    public var folderThatOpened: String? {
        guard let opened = current.openedRoot, let chosen = current.libraryRoot,
            Self.folderKey(opened) != Self.folderKey(chosen), owner(of: opened, besides: currentId) == nil
        else { return nil }
        return opened
    }

    /// The profiles that aren't in use: offered where the one that is can't be opened (2026-12-28: one
    /// profile's folder gone, on a drive that wasn't there, shut everybody out, since the way to another is
    /// in Settings, which a library has to be open for).
    public var others: [Profile] { profiles.filter { $0.id != currentId } }

    /// Whether the profile in use is still without a library that has opened: one can be made for it.
    public var hasNeverOpened: Bool { current.openedRoot == nil }

    /// Another folder chosen for a profile whose new library couldn't be made is where it's made instead
    /// (2026-12-28: it was only opened, so a second folder chosen was "not a library", for good).
    public var isStillToBeMade: Bool { current.isNew && hasNeverOpened }

    /// Where a new library for the profile in use may go, in the order they're tried: "Bear Media" in the
    /// Mac's Music folder for the only profile there is, else a folder of its own name. Never another
    /// profile's folder.
    public func newLibraryRoots(in musicFolder: String) -> [String] {
        let shown = current.name.filter { !"/:\\\0".contains($0) && !$0.isNewline }
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let name = others.isEmpty || shown.isEmpty ? "Bear Media" : "Music \(shown)"
        let parent = URL(fileURLWithPath: musicFolder).standardizedFileURL
        return (1...9).map { parent.appendingPathComponent($0 == 1 ? name : "\(name) \($0)").path }
            .filter { owner(of: $0, besides: currentId) == nil }
    }

    /// The profile whose library this folder is, however it's written.
    public func owner(of folder: String, besides id: String? = nil) -> Profile? {
        let folder = Self.folderKey(folder)
        return profiles.first { $0.id != id && $0.libraryRoot.map(Self.folderKey) == folder }
    }

    public static func newId() -> String {
        "p_" + String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    }

    /// Two ways of writing the same folder are the same folder.
    static func folderKey(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path.lowercased()
    }

    /// Where a new profile's library goes: a folder of its own in the Mac's Music folder,
    /// named after the profile ("Music Kids"; owner, 2026-10-03). `musicFolder` is that
    /// Music folder; nil when the Mac has none to give. A folder that's there already, or
    /// is another profile's, is never suggested: the next free name is ("Music Kids 2"),
    /// so two people's music can't be mixed by a name. `exists` says whether a folder is
    /// on the disk.
    public func suggestedRoot(
        for name: String, in musicFolder: String?, exists: (String) -> Bool = { _ in false }
    ) -> String? {
        guard let musicFolder, !musicFolder.isEmpty else { return nil }
        let allowed = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .filter { !"/:\\\0".contains($0) && !$0.isNewline }
        let shown = allowed.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !shown.isEmpty else { return nil }
        let parent = URL(fileURLWithPath: musicFolder).standardizedFileURL
        let taken = Set(profiles.compactMap { $0.libraryRoot.map(Self.folderKey) })
        for number in 1...99 {
            let folder = number == 1 ? "Music \(shown)" : "Music \(shown) \(number)"
            let path = parent.appendingPathComponent(folder).path
            if !taken.contains(Self.folderKey(path)), !exists(path) { return path }
        }
        return nil
    }
}

/// A playlist one profile sent to another (Copy to Profile): its songs are copied into the
/// other profile's library the next time that profile is opened, by its own engine.
public struct PendingShare: Codable, Equatable, Sendable {
    /// The sending profile's library, and its songs' paths in it ("Music/…").
    public let sourceRoot: String
    public let paths: [String]
    public let playlistName: String
    /// Who sent it, to say so.
    public let fromName: String
    /// The playlist made for it here, once there is one: a later try fills that one, and doesn't
    /// make another beside it.
    public var playlistId: String?
    /// Its songs have been asked for: some may be on their way into it still, whatever it has now.
    public var isAsked: Bool?
    /// How many times it couldn't be copied.
    public private(set) var failures: Int?

    /// How many times it's tried before it's let go of.
    public static let mostTries = 3

    /// How it waits after it couldn't be copied, or nil once it has been tried enough (2026-12-28:
    /// it was let go of before it was copied, so one the engine stopped in the middle of, or whose
    /// drive wasn't there that day, was lost). A try the engine wasn't there for doesn't count.
    public func afterFailing(engineStopped: Bool) -> PendingShare? {
        guard !engineStopped else { return self }
        var next = self
        next.failures = (failures ?? 0) + 1
        return next.failures! < Self.mostTries ? next : nil
    }

    public init(sourceRoot: String, paths: [String], playlistName: String, fromName: String) {
        self.sourceRoot = sourceRoot
        self.paths = paths
        self.playlistName = playlistName
        self.fromName = fromName
    }

    /// The playlist's name in the receiving library: its own name, unless a playlist of
    /// that name is there already, then "Road Trip (from C)", then "(from C 2)" and on.
    public func nameHere(among names: [String]) -> String {
        let taken = Set(names.map { $0.lowercased() })
        if !taken.contains(playlistName.lowercased()) { return playlistName }
        var name = "\(playlistName) (from \(fromName))"
        var number = 2
        while taken.contains(name.lowercased()) {
            name = "\(playlistName) (from \(fromName) \(number))"
            number += 1
        }
        return name
    }
}

/// Which of the app's saved settings belong to a profile, so they can be put away when
/// another profile is switched to and brought back afterwards.
public enum ProfileSettings {
    /// The app's own keys for the profiles themselves, the look the app is dressed in
    /// (the computer's: it's put on when the app opens), and what macOS keeps for the
    /// app (window places, its own switches): those stay as they are.
    /// Profiles removed whose devices the engine hasn't yet been told to forget (2026-12-23): the
    /// computer's, kept until it has.
    public static let profilesToForgetKey = "profilesToForget"

    public static func belongsToProfile(_ key: String) -> Bool {
        if key == "profiles" || key.hasPrefix("profiles.unreadable") || key == "libraryRoot" || key == "pendingShares"
            || key == profilesToForgetKey || key == PluginAnswers.key
            || key == AppLook.key || key == MenuBarSync.addedByKey || key.hasPrefix("profileSettings.")
        {
            return false
        }
        return !["NS", "Apple", "com.apple.", "WebKit"].contains { key.hasPrefix($0) }
    }

    /// What to put away for the profile being left: its own settings out of everything saved.
    public static func toKeep(_ all: [String: Any]) -> [String: Any] {
        all.filter { belongsToProfile($0.key) }
    }

    /// The changes that turn what's saved now into the profile being switched to:
    /// keys to set, and keys to take away (so they're back at the app's own defaults).
    public static func changes(
        from now: [String: Any], to wanted: [String: Any]
    ) -> (set: [String: Any], remove: [String]) {
        let kept = toKeep(wanted)
        let gone = now.keys.filter { belongsToProfile($0) && kept[$0] == nil }
        return (kept, gone.sorted())
    }
}

extension ProfileList {
    /// The list as it was kept, read profile by profile (2026-12-23, the second audit): one this
    /// build can't read (a newer build's) is left out, the rest kept. Nil when it isn't a list at
    /// all, none of it can be read, or the profile that was open can't be (its records are the ones
    /// in use: taken for another profile's, they'd be put away over that one's): then the app puts it
    /// aside before making a new one (`KeptRecords.putAside`), so the profiles kept before are never
    /// saved over.
    public static func read(_ data: Data) -> ProfileList? {
        struct Kept: Decodable {
            let profiles: Lenient<Profile>
            let currentId: String
        }
        guard let kept = try? JSONDecoder().decode(Kept.self, from: data), let first = kept.profiles.items.first
        else { return nil }
        guard kept.profiles.items.contains(where: { $0.id == kept.currentId }) else { return nil }
        var list = ProfileList(firstNamed: first.name, libraryRoot: nil)
        list.profiles = kept.profiles.items
        list.currentId = kept.currentId
        return list
    }
}
