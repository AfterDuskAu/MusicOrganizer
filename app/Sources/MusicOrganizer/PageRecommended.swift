import MusicOrganizerKit
import SwiftUI

/// What a film's or a series' page found for its Recommended row (the owner, 2026-11-26: "a row
/// of recommended movies, that go by the genre and also the movie that was watched, not just the
/// genre but also closest related to the movie or series being watched"): TMDB's own
/// recommendations and similar titles, and the popular lists of the title's genres when TMDB gave
/// too few (`Recommending.forTitle` puts them in order, as the page is drawn, so what's watched
/// or listed since is left out at once).
struct PageRecommended {
    var fromTMDB: [MediaItem] = []
    var popular: [Recommending.ByGenre] = []
}

extension AppModel {
    /// The Recommended row's titles for a film's or a series' page, of `genres` (the page's):
    /// kept for the title while the app runs (`pageRecommendedKept`). TMDB's first, with a key and
    /// not for anime (TMDB doesn't know Kitsu's titles); then, when fewer than twelve of those
    /// would show (`leavingOut`), the popular lists of up to three of its genres, the plugins'
    /// lists as Home's Recommended rows ask them. A question that failed isn't kept, so the next
    /// opening asks again.
    func pageRecommended(
        for film: MediaItem, genres: [String], leavingOut: (MediaItem) -> Bool
    ) async -> PageRecommended {
        let anime = film.anime == true
        let key = "\(anime ? "anime" : film.type)|\(film.id)|\(tmdbHasKey)"
        if let kept = pageRecommendedKept[key] { return kept }
        var found = PageRecommended()
        var failed = false
        if tmdbHasKey, !anime, ["movie", "series"].contains(film.type) {
            do {
                found.fromTMDB = try await ask(
                    "tmdb.recommendations", ["type": film.type, "id": film.id], as: TMDBFound.self
                ).items
            } catch {
                failed = true
            }
        }
        if Recommending.wantsFill(found.fromTMDB, id: film.id, type: film.type, genres: genres, leavingOut: leavingOut) {
            await media.load(self)
            if let source = popularList(for: film) {
                for genre in Recommending.asks(for: genres, offered: source.catalog.genres) {
                    let asked: [String: Any] = [
                        "addon_id": source.addon.id, "type": source.catalog.type, "id": source.catalog.id,
                        "genre": genre,
                    ]
                    do {
                        let answer = try await ask("addon.catalog", asked, as: CatalogAnswer.self)
                        found.popular.append(
                            .init(genre: genre, items: anime ? answer.items.map(\.asAnime) : answer.items))
                    } catch {
                        failed = true
                    }
                }
            } else if !media.loaded {
                failed = true  // the plugins couldn't be read just now
            }
        }
        if !failed { pageRecommendedKept[key] = found }
        if Bench.isOn {
            Bench.say(
                "BENCH recommended \(film.id): tmdb \(found.fromTMDB.map(\.id)), popular "
                    + "\(found.popular.map { "\($0.genre) \($0.items.count)" }), failed \(failed)")
        }
        return found
    }

    /// The plugins' popular list the row is filled from, as Home's Recommended rows ask: for a
    /// film or a series, the plugins' Popular ("top") of its kind, never TMDB's own; for anime,
    /// the first list of anime called popular that can be asked by genre, else the first that can.
    private func popularList(for film: MediaItem) -> (addon: Addon, catalog: Addon.Catalog)? {
        if film.anime == true {
            let lists = media.catalogs(of: "anime").filter { !$0.catalog.genres.isEmpty }
            return lists.first { $0.catalog.id.contains("popular") } ?? lists.first
        }
        let lists = media.catalogs(of: film.type).filter { !TMDB.isTMDB($0.addon) && !$0.catalog.genres.isEmpty }
        return lists.first { $0.catalog.id == "top" } ?? lists.first
    }
}

/// The Recommended row at the very bottom of a film's or a series' page (2026-11-26): films for a
/// film, series for a series, anime films or series for anime (`Recommending.forTitle`'s `type`), made of Home's own row and cards. Asked only once
/// the page's own details and ways to play have come (`ready`), so it never holds them up. Left
/// out: what Home's Recommended rows leave out (`AppModel.isLeftOutOfRecommended`), and what the
/// Finders' lists leave out (the original language chosen, and for a child the ratings allowed;
/// an unknown is never taken as safe). With nothing left, there's no row at all. Never on a page
/// from the Finder kept apart (the page doesn't make one). Its place and look are mine, until the
/// owner draws it.
struct PageRecommendedRow: View {
    let film: MediaItem
    /// The page's genres: TMDB's first, else the plugins'.
    let genres: [String]
    let ready: Bool
    @Environment(AppModel.self) private var model
    @AppStorage(OriginalLanguage.key) private var originalLanguage = OriginalLanguage.all
    @State private var found: PageRecommended?

    private var isAnime: Bool { film.anime == true }

    var body: some View {
        let rules = model.titleRules(language: originalLanguage)
        // As in the Finders: the language chosen for films and series, not for anime.
        let languageToo = !isAnime
        let filtering = rules.leavesOut(languageToo: languageToo)
        let titles = model.titles
        let leavingOut: (MediaItem) -> Bool = { item in
            model.isLeftOutOfRecommended(item.id) || (filtering && !titles.shows(item, rules, languageToo: languageToo))
        }
        let row =
            found.map {
                Recommending.forTitle(
                    id: film.id, type: film.type, genres: genres, fromTMDB: $0.fromTMDB, popular: $0.popular,
                    leavingOut: leavingOut)
            } ?? []
        // Every title found, for TMDB's word on its language and rating where the page needs it.
        let candidates = (found?.fromTMDB ?? []) + (found?.popular.flatMap(\.items) ?? [])
        VStack(alignment: .leading, spacing: 10) {
            if !row.isEmpty {
                Text("Recommended".uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                // What the cards show over their posters, worked out once for the row (CardMarks).
                let marks = Dictionary(row.map { ($0.id, model.marks(of: $0)) }, uniquingKeysWith: { was, _ in was })
                PagedCards(items: row, width: 122, height: 250, open: { open($0) }) { item in
                    Button { open(item) } label: {
                        MediaCard(item: item, marks: marks[item.id] ?? CardMarks())
                    }
                    .buttonStyle(.plain)
                    .titleMenu(item, model: model)
                }
            }
        }
        .task(id: "\(film.id)|\(ready)|\(model.tmdbHasKey)|\(genres.joined(separator: ","))") {
            guard ready, !genres.isEmpty else { return }
            found = await model.pageRecommended(for: film, genres: genres, leavingOut: leavingOut)
        }
        .task(id: "\(candidates.count)|\(titles.asking(rules, languageToo: languageToo))") {
            if filtering { titles.look(candidates, rules, languageToo: languageToo, model: model) }
        }
        .onChange(of: row.map(\.id)) { _, shown in
            if Bench.isOn {
                Bench.say("BENCH recommended row \(film.id): \(shown.count) \(row.map { "\($0.id) \($0.name)" })")
            }
        }
    }

    /// Its page, over this one: Back comes back here, scrolled where it was.
    private func open(_ item: MediaItem) {
        model.open(isAnime ? item.asAnime : item)
    }
}
