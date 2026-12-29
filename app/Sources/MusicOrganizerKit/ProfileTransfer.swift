import Foundation

/// A profile's export and import (2026-10-12, the owner's yes: Settings → Profile →
/// Export and Import). The engine copies the library and writes the export (`transfer`
/// there); here are the answers it gives, in the app's shapes, and what the app hands
/// over of its own settings to go with it.
public enum ProfileTransfer {
    /// What can be ticked, in the order the page lists it.
    public static let parts = ["music", "videos", "movies", "records", "settings"]

    public static func title(_ part: String) -> String {
        switch part {
        case "music": "Music"
        case "videos": "Videos"
        case "movies": "Movies and series"
        case "records": "Playlists, favourites and listening"
        default: "Settings and plugins"
        }
    }
}

/// What a profile has to export (the engine's `profile.contents`).
public struct ProfileContents: Decodable, Sendable {
    public struct Part: Decodable, Sendable {
        public let files: Int?
        public let bytes: Int?
        public let favourites: Int?
        public let playlists: Int?
        public let addons: Int?
        public let addonsLeftOut: [String]?
    }

    public let parts: [String: Part]

    /// What a part amounts to, beside its tick-box: "1,013 files · 4.2 GB". The Settings part
    /// carries the profile's Watchlist and what's watched too (`SettingsCarrier.records`), so it
    /// says how many when it's told (2026-12-23, the second audit: it said only "your choices in
    /// Settings, and 6 plugins").
    public func about(_ part: String, watchlist: Int? = nil, watched: Int? = nil) -> String {
        guard let found = parts[part] else { return "" }
        if let files = found.files {
            guard files > 0 else { return "nothing yet" }
            let size = ByteCountFormatter.string(fromByteCount: Int64(found.bytes ?? 0), countStyle: .file)
            return "\(files.formatted()) file\(files == 1 ? "" : "s") · \(size)"
        }
        if part == "records" {
            let hearts = found.favourites ?? 0
            let lists = found.playlists ?? 0
            return "\(lists.formatted()) playlist\(lists == 1 ? "" : "s"), "
                + "\(hearts.formatted()) favourite\(hearts == 1 ? "" : "s"), and what's been played"
        }
        let plugins = found.addons ?? 0
        var said = ["your choices in Settings", "\(plugins) plugin\(plugins == 1 ? "" : "s")"]
        if let watchlist, watchlist > 0 { said.append("\(watchlist.formatted()) on the Watchlist") }
        if let watched, watched > 0 { said.append("\(watched.formatted()) watched") }
        guard said.count > 2 else { return "your choices in Settings, and \(said[1])" }
        return said.joined(separator: ", ")
    }
}

/// An export or an import under way, and how the last one ended (`profile.transfer`).
public struct TransferStatus: Decodable, Sendable {
    public struct Working: Decodable, Sendable {
        public let kind: String
        public let done: Int
        public let total: Int
        public let name: String
    }

    public struct Last: Decodable, Sendable {
        public let kind: String
        public let ok: Bool
        public let message: String?
        public let summary: TransferSummary?
    }

    public let working: Working?
    public let last: Last?

    /// An export or import being followed was cut off: it can't be asked about any more (`said` nil: the
    /// engine doing it has stopped), or the engine that answers knows of none (a new one, started since).
    /// Until 2026-12-24 the page then said "Exporting… 120 of 1,013" until the app was quit, with its
    /// buttons off, in every profile.
    public static func wasCutOff(_ said: TransferStatus?) -> Bool {
        guard let said else { return true }
        return said.working == nil && said.last == nil
    }

    /// Said of one that was cut off, by its kind.
    public static func cutOff(_ kind: String) -> String {
        kind == "import"
            ? "The import was interrupted before it was done, so only part of it may have come in. Import it again: "
                + "what's here already is left out."
            : "The export was interrupted before it was done, so the folder it was making isn't a whole "
                + "export. Delete that folder, and export again."
    }
}

/// What an export made, or what an import brought (or would bring).
public struct TransferSummary: Decodable, Sendable {
    public struct Songs: Decodable, Sendable {
        public let brought: Int
        public let already: Int
        public let beside: Int
    }

    public struct Films: Decodable, Sendable {
        public let brought: Int
        public let already: Int
    }

    public let folder: String?
    public let profile: String?
    public let made: String?
    public let leftOut: [String]?
    public let songs: Songs?
    public let films: Films?
    public let records: String?
    public let addons: Int?
    public let batchId: String?
    /// The export's files that couldn't be read, by name: the rest came in without them (2026-12-29).
    public let unread: [String]?

    /// Files that couldn't be read, named one by one.
    public static let mostNamed = 5

    /// What an import brings, or brought, in plain words, a line for each kind.
    public func lines(done: Bool) -> [String] {
        var said: [String] = []
        let verb = done ? "came in" : "would come in"
        if let songs {
            var line = "\(songs.brought.formatted()) song\(songs.brought == 1 ? "" : "s") and videos \(verb)"
            if songs.already > 0 { line += "; \(songs.already.formatted()) are in this library already" }
            said.append(line + ".")
        }
        if let films, films.brought + films.already > 0 {
            var line = "\(films.brought.formatted()) movie\(films.brought == 1 ? "" : "s") and kept videos \(verb)"
            if films.already > 0 { line += "; \(films.already.formatted()) are here already" }
            said.append(line + ".")
        }
        switch records {
        case "taken":
            said.append("Its playlists, favourites and listening \(done ? "came with it" : "would come with it").")
        case "here":
            said.append("Its playlists, favourites and listening are here already.")
        case "kept_own":
            said.append(
                "This profile has playlists, favourites or plays of its own, so the export's "
                    + "\(done ? "were" : "would be") left out: nothing of yours is written over. "
                    + "To have them, import into a new profile.")
        default: break
        }
        if let addons, addons > 0 {
            said.append("\(addons) plugin\(addons == 1 ? "" : "s") \(done ? "were added" : "would be added").")
        }
        if let unread, !unread.isEmpty {
            let named = unread.prefix(Self.mostNamed).joined(separator: ", ")
            let more = unread.count - Self.mostNamed
            said.append(
                "\(unread.count.formatted()) of the export's files couldn't be read, so "
                    + "\(unread.count == 1 ? "it was" : "they were") left out: \(named)"
                    + (more > 0 ? " and \(more.formatted()) more." : "."))
        }
        return said
    }
}

/// The app's own settings and records that go with an export, and come back with an
/// import: only the ones named here. **Nothing that would start something by itself on
/// another computer, and nothing that could hold a key:** not the switch that shares the
/// library with devices, not the list of profiles and their folders, not films being
/// downloaded, and a way a film was played (an address, which a plugin's own set-up may
/// have written a key into) is taken out of what's been watched.
public enum SettingsCarrier {
    /// Choices made in Settings and on the pages.
    public static let settings = [
        "appLook", "pageChangesLastMinutes", "playSongWhileVideoLoads", "alwaysBestVideo", "playOpensVisualizer",
        "visualizerLyrics", "fullScreenLyrics", "alwaysBestVideoDownload", "convertKeptFilms",
        "torrentUploadSpeed", NextEpisode.key, FilmStart.byItselfKey, MusicSearchSource.key, "musicFinderTab", "sidebarHidden",
        SidebarLayout.key,
        HomeLayout.key, "songColumnOrder", ColumnWidths.key, MostCount.key,
        // Left out until 2026-12-29, with nothing said of it. (`sidebarSeen` goes with `sidebarLibrary`:
        // without it a row taken out of the sidebar is taken for a new one, and put back.)
        FilmLanguage.key, SubtitleLook.sizeKey, SubtitleLook.boxKey, ClearerVoices.key, LyricsTiming.key,
        "keepDownloadsSeparate", OriginalLanguage.key, "songColumns", WatchedShown.key, "sidebarLibrary",
        "sidebarSeen",
    ]
    /// What the app remembers of what's been watched and liked.
    public static let records = [
        WatchHistory.key, MediaFavourites.key, Watchlist.key, FilmPositions.key, ChannelPictures.key,
        Finished.key, SeriesProgress.key, Watchlist.takenOffKey, Finished.unmarkedKey,
        MarkedTitles.key, ThumbsDown.key, ThumbsDown.takenOffKey, RowRemovals.key,
        // When each was put on and taken off, and first seen here (2026-12-20: taking off travels).
        Watchlist.addedKey, Watchlist.takenOffAtKey, Watchlist.firstSeenKey, Finished.unmarkedAtKey,
        ThumbsDown.addedKey, ThumbsDown.takenOffAtKey,
        // When each heart was given and taken off (2026-12-23: hearts travel).
        MediaFavourites.addedKey, MediaFavourites.takenOffAtKey,
        NotSuggested.key,
    ]

    public static var carried: Set<String> { Set(settings + records) }

    /// What's handed to the engine for an export: each carried setting that's been set,
    /// in a shape that can be written as JSON (a block of data as base64).
    public static func pack(from defaults: UserDefaults = .standard) -> [String: Any] {
        var values: [String: Any] = [:]
        for key in carried.sorted() {
            guard let value = defaults.object(forKey: key) else { continue }
            if let data = value as? Data {
                values[key] = ["data": cleaned(key, data).base64EncodedString()]
            } else if JSONSerialization.isValidJSONObject([value]) {
                values[key] = ["value": value]
            }
        }
        return ["format": 1, "values": values]
    }

    /// Put back what an export held. Only the carried settings are ever taken, whatever
    /// the export says. The settings are set; **the records are added to the profile's own,
    /// never set in their place** (`join`). Returns how many were taken.
    @discardableResult
    public static func unpack(
        _ packed: [String: Any], into defaults: UserDefaults = .standard, now: Date = Date()
    ) -> Int {
        guard let values = packed["values"] as? [String: Any] else { return 0 }
        // The export's records, read on their own first, then joined with the profile's.
        let name = "org.musicorganizer.import-\(UUID().uuidString)"
        guard let export = UserDefaults(suiteName: name) else { return 0 }
        defer { export.removePersistentDomain(forName: name) }
        let kept = Set(records)
        var set = 0
        for (key, held) in values where carried.contains(key) {
            guard let held = held as? [String: Any] else { continue }
            let into = kept.contains(key) ? export : defaults
            if let text = held["data"] as? String, let data = Data(base64Encoded: text) {
                into.set(cleaned(key, data), forKey: key)
                set += 1
            } else if let value = held["value"] {
                into.set(value, forKey: key)
                set += 1
            }
        }
        join(export, into: defaults, now: now)
        return set
    }

    /// An export's records added to the profile's own (2026-12-23, the second audit: an import
    /// set them in place of the profile's, so an export from October imported in December, for
    /// some songs, brought back October's watching, with no word and no Undo). As a paired
    /// device's watching is added (`WatchSync`): a record the profile has nothing of is taken as
    /// it came; one it has is joined. The Watchlist, what's watched and thumbs downs by the newer
    /// word, take-offs included (`TakenOff`); what's been watched by the later of the two; removals
    /// from Home's rows by the later; hearts by the newer word too (2026-12-23); marked titles,
    /// channels' pictures and songs not to be suggested added; each film's place the newer. A heart and a thumbs down for one
    /// title are settled as the sync settles them (`Likes`): the later word wins, and with no time
    /// on either, the heart stays. Which episode each series is at is read again from
    /// its plugin, so the export's is taken only into a profile with none.
    static func join(_ export: UserDefaults, into defaults: UserDefaults, now: Date = Date()) {
        func holds(_ keys: [String]) -> Bool { keys.contains { export.object(forKey: $0) != nil } }
        func copy(_ keys: [String]) {
            for key in keys {
                if let value = export.object(forKey: key) { defaults.set(value, forKey: key) }
            }
        }
        func moment(_ time: Date) -> Date { min(time, now) }
        let before = SyncedRecords(savedIn: defaults)

        let listKeys = [
            Watchlist.key, Watchlist.takenOffKey, Watchlist.addedKey, Watchlist.takenOffAtKey,
            Watchlist.firstSeenKey,
        ]
        if holds(listKeys) {
            var list = Watchlist.saved(in: defaults)
            if list == Watchlist() {
                copy(listKeys)
            } else {
                let theirs = Watchlist.saved(in: export)
                list.take(
                    theirs.items.map { ($0, theirs.added[$0.id].map(moment)) },
                    takenOff: theirs.takenOffAt.mapValues(moment))
                // When this Mac first saw each title with no time, as the export has it for one
                // that came from it.
                let seen = theirs.firstSeen.merging(list.firstSeen) { _, here in here }
                list = Watchlist(
                    list.items, takenOff: list.takenOff, added: list.added, takenOffAt: list.takenOffAt,
                    firstSeen: seen.filter { list.added[$0.key] == nil })
                list.save(in: defaults)
            }
        }

        let finishedKeys = [Finished.key, Finished.unmarkedKey, Finished.unmarkedAtKey]
        if holds(finishedKeys) {
            if var done = Finished.saved(in: defaults), done != Finished() {
                let theirs = Finished.saved(in: export) ?? Finished()
                for (id, at) in theirs.unmarkedAt { done.take(unmarked: id, at: moment(at)) }
                for (id, at) in theirs.days { done.take(watched: id, at: moment(at)) }
                done.trim()
                done.trimUnmarked()
                done.save(in: defaults)
            } else {
                copy(finishedKeys)
            }
        }

        if holds([WatchHistory.key]) {
            var history = WatchHistory.saved(in: defaults)
            if history.entries.isEmpty {
                copy([WatchHistory.key])
            } else {
                history.merge(WatchHistory.saved(in: export).entries)
                history.save(in: defaults)
            }
        }

        // Hearts and thumbs downs, each by the newer word, take-offs too; then a title with both is
        // settled as the sync settles it (`Likes`, 2026-12-23): the later word wins, and with no
        // time on either, the heart.
        let heartKeys = [MediaFavourites.key, MediaFavourites.addedKey, MediaFavourites.takenOffAtKey]
        let downKeys = [ThumbsDown.key, ThumbsDown.takenOffKey, ThumbsDown.addedKey, ThumbsDown.takenOffAtKey]
        if holds(heartKeys) || holds(downKeys) {
            var hearts = MediaFavourites.saved(in: defaults)
            var down = ThumbsDown.saved(in: defaults)
            if holds(heartKeys) {
                let theirs = MediaFavourites.saved(in: export)
                hearts.take(
                    theirs.items.map { ($0, theirs.added[$0.id].map(moment)) },
                    takenOff: theirs.takenOffAt.mapValues(moment))
            }
            if holds(downKeys) {
                let theirs = ThumbsDown.saved(in: export)
                if down == ThumbsDown() {
                    down = theirs  // none here: theirs as it came
                } else {
                    down.take(
                        theirs.items.map { ($0, theirs.added[$0.id].map(moment)) },
                        takenOff: theirs.takenOffAt.mapValues(moment))
                }
            }
            Likes.settle(hearts: &hearts, thumbsDown: &down)
            hearts.save(in: defaults)
            down.save(in: defaults)
        }

        if holds([RowRemovals.key]) {
            var removals = RowRemovals.saved(in: defaults)
            if removals.add(RowRemovals.saved(in: export).all) { removals.save(in: defaults) }
        }

        // The names kept for marks alone: the export's added (`takeNames`), then, as after a sync
        // (2026-12-24), a watched title an export took off the Watchlist keeps its name, and one whose
        // mark it took off lets it go.
        var joined = SyncedRecords(savedIn: defaults)
        let names = joined.marked
        if holds([MarkedTitles.key]) {
            joined.takeNames(MarkedTitles.saved(in: export).items, marks: Finished.saved(in: export) ?? Finished())
        }
        joined.followNames(from: before, came: SyncedRecords(savedIn: export).titles)
        if joined.marked != names { joined.marked.save(in: defaults) }

        if holds([FilmPositions.key]) {
            var places = FilmPositions.saved(in: defaults).places
            for (key, place) in FilmPositions.saved(in: export).places
            where places[key].map({ $0.at < place.at }) ?? true {
                places[key] = place
            }
            let newest = places.sorted { $0.value.at > $1.value.at }.prefix(FilmPositions.most)
            FilmPositions(Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })).save(in: defaults)
        }

        if holds([ChannelPictures.key]) {
            var pictures = ChannelPictures.saved(in: defaults)
            for (id, found) in ChannelPictures.saved(in: export).found where pictures.address(for: id) == nil {
                pictures.remember(found.address, for: id, at: Date(timeIntervalSince1970: found.at))
            }
            pictures.save(in: defaults)
        }

        // Songs not to be suggested: this profile's own are the newest, so the last to be forgotten.
        if holds([NotSuggested.key]) {
            var kept = NotSuggested.saved(in: export)
            kept.add(NotSuggested.saved(in: defaults).ids)
            kept.save(in: defaults)
        }

        // Read again from the plugins here: only a profile with none takes the export's. In a profile's
        // own, the series that watching brought to its latest episode are caught up, and those put on the
        // Watchlist are due to be read again, as after a sync (`SyncedRecords.take`, 2026-12-24): which of
        // their episodes are new goes by their being there, and it waited hours, or a week for one that
        // has ended.
        if defaults.object(forKey: SeriesProgress.key) == nil {
            copy([SeriesProgress.key])
        } else {
            var progress = SeriesProgress.saved(in: defaults)
            let was = progress
            progress.notice(joined.finished)
            progress.readAgain(Set(joined.watchlist.items.map(\.id)).subtracting(before.watchlist.items.map(\.id)))
            if progress != was { progress.save(in: defaults) }
        }
    }

    /// A record without what mustn't travel: what's been watched without the ways it
    /// was played (an address, which a plugin's own set-up may have written a key into), and
    /// where films were left without the ones known by a web address. Which episode a series
    /// is at, the plugin it was played from and the quality stay (2026-12-23, the second audit:
    /// they went with the address, and after an import Continue Watching couldn't go on to the
    /// next episode of anything until each series had been played once by hand).
    static func cleaned(_ key: String, _ data: Data) -> Data {
        guard records.contains(key) else { return data }
        return withoutKeyedPictures(withoutAddresses(key, data))
    }

    /// The pictures' addresses that may hold a key left out of a record (2026-12-29: a plugin may give its
    /// posters from an address with the owner's own set-up in it, and they went as they came). The title
    /// goes all the same, without its picture. With none, the record is as it was, to the byte.
    static func withoutKeyedPictures(_ data: Data) -> Data {
        guard data.range(of: Data("http".utf8)) != nil,
            let all = try? JSONSerialization.jsonObject(with: data)
        else { return data }
        var found = false
        func clean(_ value: Any) -> Any {
            if let list = value as? [Any] { return list.map(clean) }
            guard var table = value as? [String: Any] else { return value }
            for (name, one) in table {
                if name == "poster" || name == "picture", let address = one as? String, mayHoldAKey(address) {
                    table[name] = nil
                    found = true
                } else {
                    table[name] = clean(one)
                }
            }
            return table
        }
        let kept = clean(all)
        return found ? (try? JSONSerialization.data(withJSONObject: kept)) ?? data : data
    }

    /// Whether an address may have a key or a set-up written into it: a name and a password, a question's
    /// answer that's a code or is called a key, or a folder that's a code. A code is twelve letters and
    /// digits or more in one piece, both kinds in it. (A picture's own name is often one, and is only that.)
    static func mayHoldAKey(_ address: String) -> Bool {
        guard let parts = URLComponents(string: address) else { return true }
        if parts.user != nil || parts.password != nil { return true }
        func isCode(_ text: Substring) -> Bool {
            text.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.contains {
                $0.count >= 12 && $0.contains(where: \.isLetter) && $0.contains(where: \.isNumber)
            }
        }
        let asked = parts.queryItems ?? []
        if asked.contains(where: { one in
            let name = one.name.lowercased()
            return ["key", "token", "auth", "secret", "pass"].contains(where: name.contains) || isCode((one.value ?? "")[...])
        }) { return true }
        return parts.path.split(separator: "/").dropLast().contains(where: isCode)
    }

    private static func withoutAddresses(_ key: String, _ data: Data) -> Data {
        if key == WatchHistory.key {
            // Read entry by entry (2026-12-23, a second reader: read whole, one entry a newer build
            // wrote failed the lot and it went as it was, addresses and all). One this build can't
            // read is left out; a history that can't be read at all goes as none.
            var entries = KeptRecords.list(WatchHistory.Entry.self, from: data) ?? []
            for index in entries.indices {
                // How it was played (the plugin and the quality), with no address.
                if entries[index].lastPlayed == nil { entries[index].lastPlayed = entries[index].played }
                (entries[index].stream, entries[index].playName) = (nil, nil)
            }
            return (try? JSONEncoder().encode(entries)) ?? Data("[]".utf8)
        }
        if key == FilmPositions.key {
            // Not a table it can read: none goes, rather than addresses as they were.
            guard let places = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Data("{}".utf8) }
            let kept = places.filter { !$0.key.lowercased().hasPrefix("http") }
            return (try? JSONSerialization.data(withJSONObject: kept)) ?? Data("{}".utf8)
        }
        return data
    }
}
