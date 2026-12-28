import MusicOrganizerKit
import SwiftUI

/// A genre clicked on a film's or a series' page, as its Finder lists it (2026-12-25), opened over
/// that page for Back to come back to it. The Finder itself is left at the list and the genre
/// chosen there. Never from the Finder kept apart (its pages have no such button).
struct GenrePage: View {
    /// "movie", "series" or "anime": which Finder's lists.
    let kind: String
    let genre: String
    /// The page on top, on the page of the sidebar that's showing.
    let active: Bool
    let backHelp: String
    let back: () -> Void
    @Environment(AppModel.self) private var model
    @AppStorage(OriginalLanguage.key) private var originalLanguage = OriginalLanguage.all
    @State private var list = MediaList()

    var body: some View {
        let lists = model.media.catalogs(of: kind)
        let found = GenreChoice.opening(genre, among: lists.map(\.catalog.genres), first: chosen(in: lists))
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                BackButton(help: backHelp, action: back)
                Text(kind == "series" ? "Series Finder" : kind == "anime" ? "Anime Finder" : "Movie Finder")
                    .font(.title2.weight(.semibold)).heading()
                if let found {
                    Text("\(MovieFinderView.name(lists[found.list])) · \(found.genre)")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .lineLimit(1)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            if let found {
                grid(lists[found.list], genre: found.genre)
            } else {
                PluginsNote(kind: kind)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .task(id: model.phase) { await model.media.load(model) }
        .leftOpen(active: active) { list.askAgain() }
    }

    /// The list chosen in the Finder, by its place.
    private func chosen(in lists: [(addon: Addon, catalog: Addon.Catalog)]) -> Int? {
        let key = UserDefaults.standard.string(forKey: MovieFinderView.listKey(of: kind))
        return lists.firstIndex { MovieFinderView.key($0) == key }
    }

    /// The list's cards, leaving out what the Finder's own lists leave out: another original
    /// language than the one chosen, what a child's profile isn't allowed, and with the Watched
    /// switch off what's been watched.
    private func grid(_ from: (addon: Addon, catalog: Addon.Catalog), genre: String) -> some View {
        let anime = kind == "anime"
        let rules = model.titleRules(language: originalLanguage)
        let language = anime ? OriginalLanguage.all : rules.language
        let filtering = rules.leavesOut(languageToo: !anime)
        let titles = model.titles
        let showingWatched = model.showsWatched
        let keep: (MediaItem) -> Bool = { item in
            WatchedShown.shows(while: showingWatched) { model.isWatched(item.id) }
                && (!filtering || titles.shows(item, rules, languageToo: !anime))
        }
        let load = { (adding: Bool) in
            await list.load(
                model, addon: from.addon, catalog: from.catalog, genre: genre, language: language, adding: adding)
        }
        return MediaGrid(
            list: list, width: 140, keep: keep,
            waiting: filtering && titles.isWaiting(list.items, rules, languageToo: !anime),
            mayAskMore: MovieFinderView.mayAskMore(
                of: list, rules: rules, titles: titles, languageToo: !anime, filtering: filtering),
            noneKept: {
                MovieFinderView.noneKept(
                    showingWatched: showingWatched, rules: rules,
                    trouble: filtering ? titles.trouble(of: list.items, rules, languageToo: !anime) : nil)
            },
            trouble: titles.trouble, menu: true, anime: anime,
            open: { model.open(anime ? $0.asAnime : $0) }
        ) {
            Task { await load(true) }
        }
        .task(id: "\(MovieFinderView.key(from))|\(genre)|\(language)|\(list.askingsAgain)") { await load(false) }
        .task(id: "\(list.items.count)|\(titles.asking(rules, languageToo: !anime))") {
            if filtering { titles.look(list.items, rules, languageToo: !anime, model: model) }
        }
    }
}
