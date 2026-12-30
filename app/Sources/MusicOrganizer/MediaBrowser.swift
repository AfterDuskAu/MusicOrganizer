import Foundation
import MusicOrganizerKit
import Observation

/// One list from an add-on, as a page shows it: Explore's channels, or Movie Finder's
/// films. It holds what was asked for, what came back, and how the asking is going.
@MainActor
@Observable
final class MediaList {
    private(set) var items: [MediaItem] = [] {
        didSet { filled += 1 }
    }
    /// Goes up whenever what's in the list changes: a page asks about its titles again then (2026-12-28: it
    /// went by how many there were, so what was new in a list read again with as many was never asked
    /// about, and stayed left out).
    @ObservationIgnored private(set) var filled = 0
    private(set) var more = false
    private(set) var working = false
    private(set) var problem: String?
    /// The problem is only that nothing with both genres turned up for a while
    /// (`TwoGenresNote`, 2026-11-11): the list waits there, and its button looks further
    /// down (Look Further) rather than trying again.
    private(set) var further = false
    /// The list couldn't be had (no internet, a plugin that didn't answer), rather than having
    /// nothing in it: Try Again is under what's said (2026-12-23: a first page that failed had
    /// nothing to press, and stayed so until another list was chosen).
    private(set) var failed = false
    /// Asked for again by hand (⌘R), and it couldn't be had: what's on show is from before, and
    /// this says so (2026-12-27: it looked as though it had been read again). Nothing is said when
    /// the app read it again by itself.
    private(set) var notRefreshed: String?
    /// Counts the times it's been asked for again by hand (`askAgain`), or because the internet is
    /// back: the page showing it watches this and asks.
    private(set) var askingsAgain = 0
    /// Asked for again though what's on show answers it already (⌘R).
    @ObservationIgnored private var wantsFresh = false
    /// What the items on show were asked with, so the same thing isn't asked twice.
    private(set) var shownFor: String?
    /// Where the next page begins, as the engine said.
    private var cursor = 0
    /// With two genres: which genre's list the engine is reading, for the next page
    /// (`GenreReading`, 2026-11-11). Asked afresh, the list starts with none.
    private var reading: GenreReading?
    /// The newest asking, and what it's for: an answer that comes after a later asking
    /// began is left unshown (`Askings`).
    @ObservationIgnored private var askings = Askings()
    /// When the first page of what's on show came: not when more was added, nor when it couldn't be had.
    @ObservationIgnored private var shownAt = Date.distantPast
    /// A row of Home's reads its list again once it's this old (2026-12-23: the app runs for days
    /// now, closed to the menu bar, and until then a row stayed as it was when the app was opened).
    static let oldAfter: TimeInterval = 6 * 3600

    /// Back to nothing: another profile is in use now.
    func reset() {
        (items, more, working, problem, shownFor, cursor) = ([], false, false, nil, nil, 0)
        (further, reading, shownAt) = (false, nil, .distantPast)
        (failed, wantsFresh, notRefreshed) = (false, false, nil)
        askings = Askings()
    }

    /// Ask for the list again, from its first page: what's on show stays until the new one has come.
    func askAgain() {
        wantsFresh = true
        askingsAgain += 1
    }

    /// The internet is back: a list with nothing to show, because it couldn't be had, is asked for
    /// again by itself, and so is one that says it couldn't be read again (`notRefreshed`). Any
    /// other with something on show waits for its own Try Again.
    func internetIsBack() {
        if notRefreshed != nil || (failed && items.isEmpty) { askAgain() }
    }

    /// A new asking for `wanted`, or nil when there's no need: the same is on its way,
    /// or on show already. Show More (`adding`) waits for whatever is being asked. With
    /// `whenOld` (Home's rows), what's on show is asked for again once it's `oldAfter` old.
    private func begin(_ wanted: String, adding: Bool = false, whenOld: Bool = false) -> Int? {
        if adding {
            guard !working else { return nil }
        } else if askings.asking == wanted
            || (!askings.isAsking
                && ListOnShow.answers(
                    same: wanted == shownFor, problem: problem != nil, failed: failed, wantsFresh: wantsFresh,
                    homeRow: whenOld, old: isOld))
        {
            return nil
        }
        working = true
        problem = nil
        (further, failed) = (false, false)
        if !adding { (wantsFresh, notRefreshed) = (false, nil) }
        return askings.begin(wanted)
    }

    private static let fromBefore = "This couldn't be read again just now. It's as it was before."

    private var isOld: Bool { Date().timeIntervalSince(shownAt) > Self.oldAfter }

    /// What's on show stays while it's read again (`begin`'s `whenOld`), and stays as it is when
    /// the list couldn't be had this time.
    private func readsAgain(_ wanted: String) -> Bool { wanted == shownFor && !items.isEmpty }

    /// The asking with this ticket has its answer: true if it's still the one wanted
    /// (the page is then marked as showing it), false if a later one has taken over.
    private func end(_ ticket: Int, showing wanted: String) -> Bool {
        guard askings.isNewest(ticket) else { return false }
        askings.end(ticket)
        shownFor = wanted
        working = false
        return true
    }

    /// Ask for the first page, or with `adding` for the next one. `language`: the original
    /// language chosen for Movie Finder and Series Finder ("" for all), which TMDB's lists are
    /// asked in (2026-11-11); a plugin's are sifted by it as they show.
    func load(
        _ model: AppModel, addon: Addon, catalog: Addon.Catalog, genre: String? = nil,
        search: String = "", also: String = "", language: String = "", adding: Bool = false,
        whenOld: Bool = false
    ) async {
        let tmdb = TMDB.isTMDB(addon)
        let wanted =
            "\(addon.id)|\(catalog.type)|\(catalog.id)|\(genre ?? "")|\(search)|\(also)|\(tmdb ? language : "")"
        let again = (whenOld || wantsFresh) && !adding && readsAgain(wanted)
        let byHand = wantsFresh
        guard let ticket = begin(wanted, adding: adding, whenOld: whenOld) else { return }
        if !adding, !again { (items, cursor, more, reading) = ([], 0, false, nil) }
        let skip = again ? 0 : cursor
        var asked: [String: Any] = ["addon_id": addon.id, "type": catalog.type, "id": catalog.id]
        if let genre { asked["genre"] = genre }
        if !search.isEmpty { asked["search"] = search }
        if adding { asked["skip"] = skip }
        // A second genre: only what's tagged with both (the engine does the sifting), and on
        // from the genre's list it's reading.
        let both = genre != nil && !also.isEmpty
        // A plugin's list by two genres is sifted by the engine, a stretch at a time; TMDB's is
        // one list, asked in one question.
        let sifted = both && !tmdb
        if both { asked["also"] = [also] }
        if both, adding, let reading { asked["reading"] = reading.asked }
        let answer: Result<CatalogAnswer, Error>
        do {
            if tmdb {
                // One of TMDB's lists (2026-11-05), a page at a time: by TMDB's own genres, both
                // of two in one question, and in the original language chosen (2026-11-11, TMDB
                // the standard plugin).
                var page: [String: Any] = ["type": catalog.type, "list": catalog.id, "skip": adding ? cursor : 0]
                let genres = [genre, both ? also : nil].compactMap { $0 }
                if !genres.isEmpty { page["genres"] = genres }
                if !language.isEmpty { page["language"] = language }
                answer = .success(try await model.ask("tmdb.catalog", page, as: CatalogAnswer.self))
            } else {
                answer = .success(try await model.ask("addon.catalog", asked, as: CatalogAnswer.self))
            }
        } catch {
            answer = .failure(error)
        }
        guard end(ticket, showing: wanted) else { return }
        if again {
            // Read again: the new list takes its place whole, or the old one stays.
            guard case .success(let found) = answer, !found.items.isEmpty else {
                // (Two genres sifted: an answer with nothing in it only means nothing has both so
                // near the start, and what's here came from further down.)
                if case .success = answer, sifted { return }
                if byHand { notRefreshed = Self.fromBefore }
                return
            }
            (items, cursor, more, reading) = ([], 0, false, nil)
        }
        switch answer {
        case .success(let found):
            let known = Set(items.map(\.id))
            let fresh = found.items.filter { !known.contains($0.id) }
            if !adding { shownAt = Date() }
            items += fresh
            cursor = found.nextSkip ?? items.count
            reading = found.reading
            // A page with nothing new on it means the list has run out, whatever it says.
            // (Not with two genres sifted: a stretch of the list can have nothing with both.)
            more = found.more && (sifted || !fresh.isEmpty) && catalog.takes("skip")
            if both, let genre, found.items.isEmpty {
                // Nothing with both in this stretch (the engine read up to 8 pages of each
                // genre's list): said, and the list waits for Look Further, instead of reading
                // on and on by itself (2026-11-11).
                let note = TwoGenresNote.after(
                    type: catalog.type, genre: genre, also: also, more: more, listEmpty: items.isEmpty,
                    skip: skip, nextSkip: cursor)
                (problem, further) = (note?.problem, note?.further ?? false)
            } else if items.isEmpty {
                problem = "Nothing was found."
            }
        case .failure(let error):
            (problem, failed) = (error.localizedDescription, true)
        }
    }

    /// One list a Recommended row asks: a plugin's list by a genre.
    struct RecommendAsk {
        let addon: Addon
        let catalog: Addon.Catalog
        let genre: String
    }

    /// Home's Recommended (the owner, 2026-10-15): the popular list of each of the owner's
    /// leading genres, put together closest to their taste first, without what they've
    /// seen or listed (`Recommending`). What's in a list of anime is marked as anime.
    func recommend(
        _ model: AppModel, addon: Addon, catalog: Addon.Catalog, genres: [String], taste: [MediaItem],
        anime: Bool = false
    ) async {
        await recommend(
            model, asking: genres.map { RecommendAsk(addon: addon, catalog: catalog, genre: $0) }, taste: taste,
            anime: anime)
    }

    /// The lists asked, all at once (one after another until 2026-12-23), put together closest to the taste first (`Recommending.rank`),
    /// without anything the owner has seen, listed or hearted, or given a thumbs down
    /// (`AppModel.isLeftOutOfRecommended`, 2026-11-17). Recommended From Your Favourites asks the
    /// films' list and the series' list both.
    func recommend(_ model: AppModel, asking: [RecommendAsk], taste: [MediaItem], anime: Bool = false) async {
        let wanted = "recommend|" + asking.map { "\($0.addon.id)|\($0.catalog.type)|\($0.catalog.id)|\($0.genre)" }
            .joined(separator: ";")
        let again = readsAgain(wanted)
        let byHand = wantsFresh
        guard let ticket = begin(wanted, whenOld: true) else { return }
        // Each list keeps its place, whichever comes first: the taste's leading genre leads.
        let lists = asking.map { ask in
            Task { @MainActor in
                try? await model.ask(
                    "addon.catalog",
                    [
                        "addon_id": ask.addon.id, "type": ask.catalog.type, "id": ask.catalog.id,
                        "genre": ask.genre,
                    ], as: CatalogAnswer.self
                ).items
            }
        }
        var found: [[MediaItem]] = []
        for list in lists { if let items = await list.value { found.append(items) } }
        guard end(ticket, showing: wanted) else { return }
        let ranked = Recommending.rank(found, taste: taste, leavingOut: model.isLeftOutOfRecommended)
        let missed = ListAsked.of(shown: ranked.count, answered: found.count, asked: lists.count) == .failed
        // The plugins, or some of them, couldn't be reached: what's here stays, while any of it would show.
        if again, missed, items.contains(where: { !model.isLeftOutOfRecommended($0.id) }) {
            if byHand { notRefreshed = Self.fromBefore }
            return
        }
        if !found.isEmpty { shownAt = Date() }
        items = anime ? ranked.map(\.asAnime) : ranked
        (more, cursor, reading) = (false, items.count, nil)
        if items.isEmpty {
            failed = missed
            problem = !missed ? "Nothing new to suggest just now."
                : found.isEmpty ? "The plugins couldn't be reached just now."
                : "Some of the lists this is made from couldn't be read just now."
        }
    }

    /// Every plugin asked for some words (the owner, 2026-10-13: a search "searches the
    /// whole database", whichever list is chosen), and what they found put together. With a
    /// key, TMDB too, the standard plugin (2026-11-11): asked at once, its finds first, then the
    /// plugins', each title once. TMDB's are shown as soon as they've come (2026-12-30: nothing was
    /// until the slowest plugin had answered), with the spinner under them, and the plugins' go
    /// after them, so nothing on the page moves. Asked again, what's on show stays until the answer.
    func search(_ model: AppModel, type: String, words: String) async {
        let wanted = "search|\(type)|\(words)"
        let byHand = wantsFresh
        let again = readsAgain(wanted)
        guard let ticket = begin(wanted) else { return }
        if !again {
            (items, cursor, more, reading) = ([], 0, false, nil)
            shownFor = nil  // (what was on show has gone; the finds that come first aren't all of it)
        }
        // Try Again, or the internet is back: one of the app's own plugins that couldn't be read, and may
        // have it, is read first. The search alone would only have said so again.
        if byHand, model.media.unread.contains(type) { await model.media.load(model, again: true) }
        let asksTMDB = model.tmdbHasKey && ["movie", "series"].contains(type)
        // Nil: TMDB couldn't be asked, which isn't that it has none.
        async let fromTMDB: [MediaItem]? = asksTMDB
            ? (try? await model.ask("tmdb.search", ["type": type, "query": words], as: TMDBFound.self))?.items
            : []
        async let fromPlugins = pluginsFind(model, type: type, words: words)
        let theirs = await fromTMDB
        let first = theirs ?? []
        if !again, !first.isEmpty, askings.isNewest(ticket) { items = first }
        let answer = await fromPlugins
        guard end(ticket, showing: wanted) else { return }
        let known = Set(first.map(\.id))
        var all = first
        let none: (problem: String, failed: Bool)
        switch answer {
        case .success(let found):
            all += found.items.filter { !known.contains($0.id) }
            none = NothingFound.said(
                words: words, problems: found.problems, tmdbAnswered: theirs != nil,
                unread: model.media.unread.contains(type))
        case .failure(let error):
            // The plugins couldn't be asked: what TMDB found, if anything.
            none = (error.localizedDescription, true)
        }
        if again, all.isEmpty, none.failed {
            // Nobody could be asked this time: what's here stays.
            if byHand { notRefreshed = Self.fromBefore }
            return
        }
        items = all
        if all.isEmpty { (problem, failed) = none }
    }

    /// What every plugin finds for some words, or why they couldn't be asked.
    private func pluginsFind(_ model: AppModel, type: String, words: String) async -> Result<MediaSearchAnswer, Error> {
        do {
            return .success(
                try await model.ask("addon.search", ["type": type, "query": words], as: MediaSearchAnswer.self))
        } catch {
            return .failure(error)
        }
    }
}

/// The add-ons, and what's open from them. One for the whole app, so a page is as it
/// was left.
@MainActor
@Observable
final class MediaBrowser {
    private(set) var addons: [Addon] = []
    private(set) var problem: String?
    private(set) var loaded = false
    let channels = MediaList()
    let films = MediaList()
    let series = MediaList()
    let anime = MediaList()
    /// The lists of add-ons for adults only: one Finder's, and nothing else's.
    let adult = MediaList()
    /// The computer has a TMDB key: its lists are offered with the plugins' (2026-11-05), first
    /// (2026-11-11, TMDB the standard plugin).
    var tmdb = false
    /// TMDB's genres for its lists' menus, by "movie" and "series" (`tmdb.genres`), once they've
    /// come; asked again until they have.
    private(set) var tmdbGenres: [String: [String]] = [:]
    @ObservationIgnored private var askingGenres = false
    /// The plugins' list is being read, for the first time or by Try Again.
    private(set) var reading = false
    /// What the app's own plugins that couldn't be read yet have lists of ("anime"), so a page of
    /// those doesn't say there are none (2026-12-28).
    private(set) var unread: Set<String> = []
    /// The reading under way: whoever asks meanwhile waits for that one.
    @ObservationIgnored private var underWay: Task<Void, Never>?
    /// Goes up as another profile is taken into use: an answer to the last one's isn't wanted.
    @ObservationIgnored private var profile = 0
    /// Goes up with each change to the list: one read meanwhile may be from before it.
    @ObservationIgnored private var changes = 0

    /// Another profile is in use now: its add-ons are read afresh (a child's profile
    /// isn't given the ones for adults only), and nothing the last one had open stays.
    func forget() {
        profile += 1
        (underWay, reading) = (nil, false)
        (addons, problem, loaded, unread) = ([], nil, false, [])
        for list in lists { list.reset() }
    }

    /// The Finders' and Explore's lists.
    var lists: [MediaList] { [channels, films, series, anime, adult] }

    /// `again`: by Try Again, or with the internet back: one of the app's own plugins that couldn't be
    /// read is asked for once more.
    func load(_ model: AppModel, again: Bool = false) async {
        if let underWay {
            await underWay.value
        } else if !loaded || (again && !unread.isEmpty) {
            let reading = Task { await read(model, again: again, for: profile) }
            (underWay, self.reading) = (reading, true)
            await reading.value
        }
        await readTMDBGenres(model)
        readAgainIfDue(model)
    }

    /// When the plugins were last read again, or tried to be, while the app runs.
    @ObservationIgnored private var triedAgain: Date?

    /// Each plugin read afresh once a week (`PluginsAgain`), beside whatever else is going on: nothing waits for
    /// it, and a page showing one of its lists changes only if that list has.
    func readAgainIfDue(_ model: AppModel) {
        let last = UserDefaults.standard.object(forKey: PluginsAgain.key) as? Date
        guard loaded, !addons.isEmpty, PluginsAgain.isDue(last: last, tried: triedAgain) else { return }
        triedAgain = Date()
        let (mine, before) = (profile, changes)
        Task {
            guard let answer = try? await model.ask("addon.read_again", [:], as: AddonsAnswer.self),
                answer.answered ?? 0 > 0
            else { return }
            UserDefaults.standard.set(Date(), forKey: PluginsAgain.key)
            // Changed in Settings meanwhile, or another profile's now: the engine has them, and the next
            // reading of the list brings them.
            guard profile == mine, changes == before, answer.addons != addons else { return }
            addons = answer.addons
        }
    }

    private func read(_ model: AppModel, again: Bool, for mine: Int) async {
        defer { if profile == mine { (underWay, reading) = (nil, false) } }
        do {
            var before = changes
            var answer = try await model.ask("addon.list", again ? ["again": true] : [:], as: AddonsAnswer.self)
            // Changed in Settings meanwhile: as it is now, never as it was before that.
            while before != changes {
                before = changes
                answer = try await model.ask("addon.list", [:], as: AddonsAnswer.self)
            }
            guard profile == mine else { return }
            (addons, unread) = (answer.addons, Set(answer.unread ?? []))
            // An empty list is one the owner emptied, unless some of the app's own couldn't be read
            // (2026-12-28: every page said the lists couldn't be reached, for good).
            loaded = !addons.isEmpty || answer.unread?.isEmpty == true
            problem = loaded ? nil : "The lists couldn't be reached. Check the internet connection."
        } catch {
            if profile == mine, !loaded { problem = error.localizedDescription }
        }
    }

    /// TMDB's genres, for its lists' genre menus (2026-11-11), asked of the engine (which asks
    /// TMDB once while it runs) whenever there's a key and they haven't come yet.
    func readTMDBGenres(_ model: AppModel) async {
        guard tmdb, tmdbGenres.isEmpty, !askingGenres else { return }
        askingGenres = true
        defer { askingGenres = false }
        if let found = try? await model.ask("tmdb.genres", [:], as: TMDBGenres.self) {
            tmdbGenres = found.genres
        }
    }

    /// Change the owner's list of add-ons (add one, take one away, put them in another
    /// order, put the app's own back): the engine answers with the list as it now is.
    /// Returns what went wrong, in the engine's words, or nil.
    func change(_ model: AppModel, _ method: String, _ asked: [String: Any] = [:]) async -> String? {
        let mine = profile
        do {
            let answer = try await model.ask(method, asked, as: AddonsAnswer.self)
            guard profile == mine else { return nil }
            changes += 1
            (addons, unread) = (answer.addons, answer.unread.map(Set.init) ?? unread)
            (loaded, problem) = (true, nil)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Every list of one kind ("movie", "channel") that can be opened without typing,
    /// with the add-on it's from.
    /// Never from an add-on for adults only: those lists are kept to their own Finder
    /// (`adultCatalogs`), out of Home and every other page.
    func catalogs(of type: String) -> [(addon: Addon, catalog: Addon.Catalog)] {
        let plugins = addons.filter { !$0.isAdult }.flatMap { addon in
            addon.catalogs.filter { $0.type == type && $0.canBeBrowsed }.map { (addon, $0) }
        }
        // The standard plugin TMDB's Popular, Top Rated, Upcoming and Trending, first (the
        // owner, 2026-11-11: "it will be number 1 on list"), once the plugins' list is read, and
        // only with a key.
        guard tmdb, loaded else { return plugins }
        let lists = TMDB.addon(genres: tmdbGenres)
        return lists.catalogs.filter { $0.type == type }.map { (lists, $0) } + plugins
    }

    /// Every list, of whatever kind, from the add-ons for adults only.
    func adultCatalogs() -> [(addon: Addon, catalog: Addon.Catalog)] {
        addons.filter(\.isAdult).flatMap { addon in
            addon.catalogs.filter(\.canBeBrowsed).map { (addon, $0) }
        }
    }
}
