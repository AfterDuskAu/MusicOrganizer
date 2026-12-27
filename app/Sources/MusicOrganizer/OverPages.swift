import AppKit
import MusicOrganizerKit
import SwiftUI

/// A page opened over a page of the sidebar (`AppModel.trail`): a film's or a series' page,
/// a channel's, or a series in the Movies folder that no plugin knows (its files).
enum OverPage: Identifiable, Hashable {
    /// `apart`: from the Finder kept apart. `fromShelf`: from Videos → Movies/Series, where a
    /// series opens at the first season with an episode on this Mac.
    case title(MediaItem, apart: Bool = false, fromShelf: Bool = false)
    case channel(ChannelRef)
    /// A card of Videos → Movies/Series, by its key.
    case keptFolder(String)
    /// A genre clicked on a title's page, in the Finder of that kind ("movie", "series", "anime").
    case genre(String, kind: String)

    var id: String {
        switch self {
        case .title(let item, _, _): "title:\(item.id)"
        case .channel(let channel): "channel:\(channel.channelId)"
        case .keptFolder(let key): "folder:\(key)"
        case .genre(let genre, let kind): "genre:\(kind):\(genre)"
        }
    }
}

/// A page of the sidebar with what's been opened over it, the last opened showing (the
/// owner, 2026-11-11: "Watchlist>Movie>(back)> Watchlist, in the same spot it was at. Or
/// calendar> Series > (back) > Calendar"). Everything under the top stays as it was left,
/// out of sight and out of reach, so Back finds it scrolled to the same place, with the
/// same season, episode and cast member open. Until then a title opened from the
/// Watchlist, the Calendar or Home was opened in its Finder, and a Finder's or a channel's
/// list was made afresh when its page was shut.
struct OverPages<Base: View>: View {
    let entry: SidebarItem
    /// Whether this page of the sidebar is the one showing.
    let active: Bool
    @ViewBuilder let base: () -> Base
    @Environment(AppModel.self) private var model

    /// One page of the trail, told apart by where it is as well as what it is: the page at
    /// a place in the trail is a view of its own for each title (opened over another, a
    /// film's page kept the last one's trailer and episode: 2026-10-15).
    private struct Layer: Hashable {
        let at: Int
        let page: OverPage
    }

    var body: some View {
        let pages = model.trail.pages(on: entry)
        let layers = pages.enumerated().map { Layer(at: $0.offset, page: $0.element) }
        ZStack {
            base()
                .covered(!pages.isEmpty)
            ForEach(layers, id: \.self) { layer in
                let top = layer.at == pages.count - 1
                OverPageView(
                    page: layer.page, active: active && top,
                    backTo: layer.at == 0 ? entry.title : pages[layer.at - 1].name(in: model)
                ) {
                    model.goBack(on: entry)
                }
                .covered(!top)
            }
        }
        // Let go of a search box under it, so its ring isn't drawn and typing goes nowhere.
        .onChange(of: pages.count) { before, now in
            if now > before { NSApp.keyWindow?.makeFirstResponder(nil) }
        }
    }
}

extension OverPage {
    /// What it's called, for the tooltip of the Back of a page over it.
    @MainActor
    func name(in model: AppModel) -> String {
        switch self {
        case .title(let item, _, _): item.name
        case .channel(let channel): channel.name
        case .keptFolder(let key): model.keptShelf.all.first { $0.key == key }?.name ?? "the series"
        case .genre(let genre, _): genre
        }
    }
}

extension View {
    /// Under another page: out of sight, out of reach and out of macOS's accessibility, but
    /// still there, scrolled where it was.
    fileprivate func covered(_ yes: Bool) -> some View {
        opacity(yes ? 0 : 1)
            .allowsHitTesting(!yes)
            .accessibilityHidden(yes)
    }
}

/// A page that can be left open for days (2026-12-28), while it's the one on top: `cameBack` when the app comes
/// forward, the page is shown again or a film over it is shut, `refresh` at ⌘R.
private struct LeftOpen: ViewModifier {
    let active: Bool
    let cameBack: () -> Void
    let refresh: () -> Void
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if active { cameBack() }
            }
            .onChange(of: active) { if active { cameBack() } }
            // (Not one shut because the window is put away: nobody has come to it.)
            .onChange(of: model.film.isOpen) { if active, !model.film.isOpen, !model.inMenuBar { cameBack() } }
            .onChange(of: model.refreshAsked) { if active { refresh() } }
    }
}

/// A series' page asked for one of its episodes (`AppModel.episodeToChoose`): shown when it's asked for, and
/// `true` once the page has been read. By a change, not from the reading itself, which knows the page as it was
/// when it began: whether it's still the one on top.
struct AsksForEpisode: ViewModifier {
    let asked: AppModel.EpisodeAsk?
    let readings: Int
    let show: (Bool) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: readings) { show(true) }
            .onChange(of: asked) { show(false) }
    }
}

extension View {
    func leftOpen(active: Bool, cameBack: @escaping () -> Void = {}, refresh: @escaping () -> Void) -> some View {
        modifier(LeftOpen(active: active, cameBack: cameBack, refresh: refresh))
    }
}

/// One page of a trail.
private struct OverPageView: View {
    let page: OverPage
    /// The page on top, on the page of the sidebar that's showing.
    let active: Bool
    /// What Back goes to, for its tooltip.
    let backTo: String
    let back: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        switch page {
        case .title(let item, let apart, let fromShelf):
            MovieView(
                film: item, apart: apart, startsAtDownloaded: fromShelf, active: active,
                backHelp: "Back to \(backTo)", back: back
            )
            .environment(\.picturesOnDisk, !apart)
        case .channel(let channel):
            ChannelView(channel: channel, active: active, backHelp: "Back to \(backTo)", back: back)
        case .genre(let genre, let kind):
            GenrePage(kind: kind, genre: genre, active: active, backHelp: "Back to \(backTo)", back: back)
        case .keptFolder(let key):
            if let card = model.keptShelf.all.first(where: { $0.key == key }) {
                KeptFolderView(card: card, backHelp: "Back to \(backTo)", back: back)
            } else {
                // Its files moved or binned since: nothing of it to show.
                VStack(alignment: .leading, spacing: 10) {
                    BackButton(help: "Back to \(backTo)", action: back)
                    Text("Its files aren't in your Movies folder any more.").foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
