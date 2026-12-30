import MusicOrganizerKit
import SwiftUI
import UniformTypeIdentifiers

/// A picture from the web, cut to fill its frame, with a plain tile until it arrives.
///
/// Kept ready to show (2026-11-07, the owner: smoother, as on the iPad): each picture is decoded
/// once, off the main thread, at the size it's drawn, and kept in memory while there's room
/// (`Pictures`), so a card scrolled back into a list shows its picture at once. Until then it was
/// AsyncImage, which fetched and decoded a picture again, at its full size, every time its card
/// came back into view. Never `AsyncImage` in a list.
struct WebPicture: View {
    let address: String?
    /// On the tile until it arrives. Nil for a page's background: it was in the middle of the page, behind
    /// the words (2026-12-28).
    var symbol: String? = "play.rectangle"
    /// The frame it's drawn in, in points (at its largest, where that changes with the window),
    /// so it's decoded no bigger. Nil for a page's background: no bigger than the screen.
    var size: CGSize?
    /// Told when the picture can't be had: its address has gone, or there was none.
    var failed: (() -> Void)?

    /// What was loaded, and for which address and size (a page's picture can change address: a
    /// film's background arrives after its poster).
    @State private var loaded: (key: String, image: NSImage)?
    /// There was no answer for it, and how often it has been asked for again since (`PictureTurns`).
    @State private var missed = false
    @State private var again = 0
    @Environment(\.picturesOnDisk) private var onDisk

    var body: some View {
        if let address, let url = URL(string: address) {
            let key = Pictures.key(address, size: size)
            let image = loaded?.key == key ? loaded?.image : Pictures.ready(address, size: size)
            ZStack {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    placeholder
                }
            }
            .picturesAskedAgain(if: missed, $again)
            .task(id: "\(again)|\(key)") {
                // Held by the card too (a picture that was ready at once included), so one the
                // store lets go of while it's in sight stays.
                let answer = await Pictures.load(url, address: address, size: size, onDisk: onDisk)
                guard !Task.isCancelled else { return }
                if missed != answer.isMissed { missed.toggle() }
                guard case .ready(let image) = answer else {
                    failed?()
                    return
                }
                if loaded?.key != key || loaded?.image !== image { loaded = (key, image) }
            }
        } else {
            placeholder.onAppear { failed?() }
        }
    }

    private var placeholder: some View {
        ZStack {
            Rectangle().fill(.quaternary.opacity(0.5))
            if let symbol { Image(systemName: symbol).font(.title).foregroundStyle(.tertiary) }
        }
    }
}

/// A film's or a series' card's right-click items (2026-11-11, as the video apps' long press
/// has them): the Watchlist, favourites, a thumbs down (2026-11-17), and watched or not; for a
/// series, every episode of it
/// that's out (`AppModel.markSeriesWatched`). Never in the Finder kept apart, where nothing is
/// remembered. The model is handed over: a menu doesn't always have the window's environment.
struct TitleMenuItems: View {
    let item: MediaItem
    let model: AppModel

    var body: some View {
        let _ = Bench.body("menu")
        if model.watchlist.contains(item) {
            Button("Remove From Watchlist") { model.toggleWatchlist(item) }
        } else {
            Button("Add to Watchlist") { model.toggleWatchlist(item) }
        }
        Button(model.mediaFavourites.contains(item) ? "Remove From Favourites" : "Add to Favourites") {
            model.toggleFavourite(item)
        }
        // A thumbs down (2026-11-17): never recommended, and a series never says it has new episodes.
        Button(model.thumbsDown.contains(item) ? "Take the Thumbs Down Off" : "Thumbs Down") {
            model.toggleThumbsDown(item)
        }
        let seen = model.isWatched(item.id)
        Button(seen ? "Mark as Not Watched" : "Mark as Watched") {
            if item.type == "series" {
                model.markSeriesWatched(item, !seen)
            } else {
                model.markWatched([item.id], !seen, of: item)
            }
        }
        .disabled(model.markingSeries.contains(item.id))
    }
}

extension View {
    /// A film's or a series' card with its right-click menu (`TitleMenuItems`); anything else
    /// (a channel) as it is.
    @ViewBuilder
    func titleMenu(_ item: MediaItem, model: AppModel, shown: Bool = true) -> some View {
        if shown, item.type == "movie" || item.type == "series" {
            contextMenu { TitleMenuItems(item: item, model: model) }
        } else {
            self
        }
    }
}

/// What a card shows over its poster: the green check on what's been watched, and (where the
/// list puts one there) the "+2" of a series with episodes to watch, or the Watchlist's NEW
/// EPISODE. Worked out by the list the card is in, once for all its cards (`AppModel.marks`),
/// and handed to the card as plain values (2026-11-14, as the iPad has it since 2026-11-13): a
/// card that reads the model itself is drawn again whenever anything in it changes, so one
/// Mark as Watched redrew every card on the page.
struct CardMarks: Equatable {
    var watched = false
    /// Episodes out that haven't been watched ("+2"); 0 for none, and for a film.
    var fresh = 0
    /// A series the owner had caught up with that has a new episode since.
    var newEpisode = false
}

/// One film or channel in a grid: its picture, and its name under it.
///
/// A film's or a series' card reads nothing of the app's state itself (`marks`): with every
/// value it's drawn from equal to last time, SwiftUI leaves it as it is. A channel's still
/// asks for its picture afresh, which is its own feature.
struct MediaCard: View {
    let name: String
    let poster: String?
    let square: Bool
    /// A channel's id: its picture is found afresh when the address given has gone
    /// (`ChannelPictures` in the Kit).
    let channelId: String?
    /// What's shown over the picture, worked out by the list the card is in (`CardMarks`).
    let marks: CardMarks
    @Environment(AppModel.self) private var model: AppModel?
    @State private var hovering = false

    init(item: MediaItem, marks: CardMarks = CardMarks()) {
        (name, poster, square) = (item.name, item.poster, item.posterShape == "square")
        channelId = item.type == "channel" ? ChannelRef(item: item)?.channelId : nil
        self.marks = marks
    }

    init(channel: ChannelRef) {
        (name, poster, square) = (channel.name, channel.thumbnail, true)
        channelId = channel.channelId
        marks = CardMarks()
    }

    /// The picture found afresh for a channel, when there is one; the one given otherwise.
    private var picture: String? {
        channelId.flatMap { model?.channelPictures.address(for: $0) } ?? poster
    }

    var body: some View {
        let _ = Bench.body("card")
        VStack(spacing: 8) {
            Color.clear
                .aspectRatio(square ? 1 : 2.0 / 3.0, contentMode: .fit)
                .overlay {
                    WebPicture(
                        address: WebPictures.sized(picture, points: 200),
                        symbol: square ? "play.tv" : "film",
                        // At its widest: a card is about 110 to 200 points wide, by the page and the window.
                        size: CGSize(width: 200, height: square ? 200 : 300),
                        failed: channelId.map { id in { model?.wantPicture(of: id) } })
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary))
                )
                // Watched: a green check in the picture's top left corner (the owner,
                // 2026-10-13). A movie played to nine tenths, a series whose latest
                // episode has been (2026-10-15: `AppModel.isWatched`, by way of the list's
                // `marks` since 2026-11-14). Nothing from the Finder kept apart is ever
                // remembered as watched, so nothing there has one.
                .overlay(alignment: .topLeading) {
                    if marks.watched {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .green)
                            .shadow(color: .black.opacity(0.6), radius: 2)
                            .padding(6)
                            .help("You've watched this")
                            .accessibilityLabel("Watched")
                    }
                }
            Text(name)
                .font(.callout.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .top)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// A grid of films or channels, with the list's own messages. More of the list is asked for
/// by itself (the owner, 2026-11-07, as in the iPad's and the TV's Finders: "Instead of having to
/// press show more, it automatically loads to fill the page. if the person is scrolling and hits
/// the bottom, it automatically loads another set"): whenever its last cards are in sight or
/// nearly, so a page that isn't full fills, and scrolling to the end brings the next set. No Show
/// More; a set that couldn't be had says so, with Try Again, and nothing with both of two genres
/// for a while says so, with Look Further (2026-11-11). With `keep`, only what it keeps is
/// shown (TMDB's original language, a child's ratings: 2026-11-05), and more of the list is asked
/// for until enough is kept to fill the page.
struct MediaGrid: View {
    let list: MediaList
    let width: CGFloat
    var keep: ((MediaItem) -> Bool)?
    /// TMDB hasn't answered for some of the list yet: `keep` can't say.
    var waiting = false
    /// The list may ask its plugin for more meanwhile: few of its titles are still waiting for
    /// TMDB (`FactsQueue.asksForMore`), so asking runs on across pages.
    var mayAskMore = true
    /// Said when nothing of the list is kept.
    /// (Worked out only when it's said: it goes through the whole list.)
    var noneKept: () -> String = { "" }
    /// Why TMDB's answers aren't coming, said while they're waited for.
    var trouble: String?
    /// A film's or a series' card has its right-click menu (`TitleMenuItems`): not in the
    /// Finder kept apart.
    var menu = false
    /// A list of anime: what's put on the Watchlist, hearted or marked from a card's menu is marked
    /// as anime, as what's opened from it is (2026-12-24: from the menu it went under Series).
    var anime = false
    let open: (MediaItem) -> Void
    let showMore: () -> Void
    @Environment(AppModel.self) private var model

    /// The cards in sight (a lazy grid makes a card as it comes near the window, and lets it go
    /// once it's well away), to know when the end is. Not what the view is drawn from
    /// (2026-12-23): it was, so every card scrolled past had the whole list filtered and the
    /// marks of every card in it worked out again. Only `nearEnd` is.
    @MainActor
    private final class Sight {
        var cards: Set<String> = []
    }
    @State private var sight = Sight()
    /// The end is in sight, or nearly: the next set is asked for.
    @State private var nearEnd = false
    /// How far ahead of the end the next set is asked for, in cards.
    private static let ahead = 12

    private func endIsNear(_ items: [MediaItem]) -> Bool {
        items.suffix(Self.ahead).contains { sight.cards.contains($0.id) }
    }

    /// Whether the end of `items` is in sight now, noted only when that has changed.
    private func look(_ items: [MediaItem]) {
        let near = endIsNear(items)
        if near != nearEnd { nearEnd = near }
    }

    /// A list's problem, with the button under it while there's more to ask: Look Further after
    /// nothing with both genres for a while (`MediaList.further`), Try Again after a set that
    /// couldn't be had.
    private func problemNote(_ problem: String) -> some View {
        VStack(spacing: 8) {
            Text(problem).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if list.more {
                Button(list.further ? "Look Further" : "Try Again", action: showMore)
            } else if list.failed {
                Button("Try Again") { list.askAgain() }
            }
        }
    }

    var body: some View {
        let items = keep.map { list.items.filter($0) } ?? list.items
        if let problem = list.problem, list.items.isEmpty, !list.working {
            problemNote(problem)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if list.items.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if items.isEmpty {
            if waiting || list.working || (mayAskMore && list.more && list.problem == nil) {
                VStack(spacing: 10) {
                    ProgressView()
                    Text((waiting ? trouble : nil) ?? "Looking through the list…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Nothing kept of what's come: the next page, once TMDB has answered, and
                // again each time a set has come.
                .task(id: "\(list.items.count)|\(mayAskMore)|\(list.working)|\(list.problem ?? "")") {
                    if mayAskMore, list.more, !list.working, list.problem == nil { showMore() }
                }
            } else if let problem = list.problem {
                // A set that couldn't be had, or nothing with both genres for a while: said, with
                // its button (until 2026-11-11 this was "Looking through the list…" for ever).
                problemNote(problem)
                    .padding(40)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(noneKept())
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(40)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            // What the cards show over their pictures, worked out here once for all of them
            // (2026-11-14): a card that asked for its own was drawn again whenever anything
            // the model holds changed.
            let marks = Dictionary(items.map { ($0.id, model.marks(of: $0)) }, uniquingKeysWith: { was, _ in was })
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 22)], spacing: 22) {
                    ForEach(items) { item in
                        Button { open(item) } label: {
                            MediaCard(item: item, marks: marks[item.id] ?? CardMarks())
                        }
                            .buttonStyle(.plain)
                            .titleMenu(anime ? item.asAnime : item, model: model, shown: menu)
                            .onAppear {
                                sight.cards.insert(item.id)
                                look(items)
                            }
                            .onDisappear {
                                sight.cards.remove(item.id)
                                look(items)
                            }
                    }
                }
                .padding(20)
                // A problem shows while TMDB is still sorting what's here (2026-11-11: it was
                // hidden behind the spinner, with nothing asking for more).
                if list.working {
                    ProgressView().padding(.bottom, 20)
                } else if let problem = list.problem, list.more {
                    problemNote(problem).padding(.bottom, 20)
                } else if waiting {
                    ProgressView().padding(.bottom, 20)
                }
            }
            .keepsItsPlace()
            // Over the cards, not at their top: ⌘R may be pressed far down the page.
            .overlay(alignment: .top) {
                if let said = list.notRefreshed {
                    Text(said).font(.callout)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                }
            }
            // Asked again whenever a set arrives (even one whose titles are all left out) while
            // the end is still in sight.
            .task(id: "\(nearEnd)|\(items.count)|\(list.items.count)|\(list.working)|\(mayAskMore)|\(list.problem ?? "")") {
                look(items)
                if endIsNear(items), list.more, !list.working, mayAskMore, list.problem == nil { showMore() }
            }
        }
    }
}

/// Video Finder → Explore: channels to watch, by section (Channels, Gaming, News,
/// Sports, and the rest the list offers). A click opens a channel and its videos.
struct VideoExploreView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("videoExploreSection") private var sectionName = "Channels"

    var body: some View {
        let media = model.media
        let source = media.catalogs(of: "channel").first
        let sections = VideoExplore.sections(for: source?.catalog.genres ?? [])
        let section = sections.first { $0.name == sectionName } ?? sections[0]
        // A channel opens over the page (`OverPages`), which stays scrolled where it was.
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Explore").font(.title2.weight(.semibold)).heading()
                Picker("Section", selection: $sectionName) {
                    ForEach(sections) { Text($0.name).tag($0.name) }
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            if let words = section.search {
                // A section the list has no genre for: channels found by a search.
                ChannelSearchGrid(words: words) { model.open($0) }
            } else if let source {
                MediaGrid(list: media.channels, width: 150, open: { if let channel = ChannelRef(item: $0) { model.open(channel) } }) {
                    Task {
                        await media.channels.load(
                            model, addon: source.addon, catalog: source.catalog,
                            genre: section.genre, adding: true)
                    }
                }
                .task(id: "\(section.id)|\(media.channels.askingsAgain)") {
                    await media.channels.load(
                        model, addon: source.addon, catalog: source.catalog, genre: section.genre)
                }
            } else {
                PluginsNote(kind: "channel", of: "channels")
            }
        }
        .task(id: model.phase) { await media.load(model) }
    }
}

/// A page with no list to show yet: the plugins' lists are being read, or couldn't be, with Try
/// Again (2026-12-23: with no internet as the app opened, there was nothing to press). When the
/// internet is back they're read by themselves (`AppModel.internetBack`).
struct PluginsNote: View {
    /// What the page would list: said once the plugins are read and none of them has it
    /// (2026-12-26: with the channels' plugin taken out, Explore said "Loading…" for good).
    let kind: String
    var of: String?
    @Environment(AppModel.self) private var model

    var body: some View {
        let unread = model.media.unread.contains(kind)
        VStack(spacing: 8) {
            Text(
                PluginLists.said(
                    loaded: model.media.loaded && !model.media.reading,
                    trouble: model.media.reading ? nil : model.media.problem, unread: unread, of: of))
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            if model.media.problem != nil || unread {
                Button("Try Again") { Task { await model.media.load(model, again: true) } }.disabled(model.media.reading)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Why a page couldn't be read, with Try Again under it, and asked again by itself when the
/// internet is back (2026-12-24: a series opened as the Mac woke said only why, and there was
/// nothing to press but Back). It's there only while there's something to say.
struct TryAgainNote: View {
    let problem: String
    var alignment = HorizontalAlignment.center
    let again: () -> Void

    var body: some View {
        VStack(alignment: alignment, spacing: 8) {
            Text(problem).foregroundStyle(.secondary)
            Button("Try Again", action: again)
        }
        .againWithTheInternet(again)
    }
}

/// A look-up that failed, asked again by itself when the internet is back (2026-12-30: Music Finder's
/// pages waited for their Try Again, where the film pages came back by themselves).
private struct WithTheInternet: ViewModifier {
    let again: () -> Void
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View { content.onChange(of: model.internetBack) { again() } }
}

extension View {
    /// Asked again when the internet is back, while this (what it says it couldn't have) is on the page.
    func againWithTheInternet(_ again: @escaping () -> Void) -> some View { modifier(WithTheInternet(again: again)) }
}

/// Channels found by a search, in a grid: Explore's Learning and Podcasts. Asked once
/// for each set of words while the app is open.
struct ChannelSearchGrid: View {
    let words: String
    let open: (ChannelRef) -> Void
    @Environment(AppModel.self) private var model
    @State private var problem: String?
    /// Goes up with each Try Again.
    @State private var tries = 0

    var body: some View {
        let channels = model.channelSearches[words]
        Group {
            if let channels, !channels.isEmpty {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 22)], spacing: 22) {
                        ForEach(channels) { channel in
                            Button { open(channel) } label: { MediaCard(channel: channel) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(20)
                }
                .keepsItsPlace()
            } else if let problem {
                TryAgainNote(problem: problem) { tries += 1 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if channels != nil {
                Text("Nothing was found.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: "\(words)|\(tries)") {
            problem = nil
            guard model.channelSearches[words] == nil else { return }
            do {
                model.channelSearches[words] = try await model.ask(
                    "channel.search", ["query": words, "limit": 40], as: ChannelsAnswer.self
                ).channels
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// One video in a list: its picture, its name, whose it is, and how long, how watched
/// and how new it is. Double-click plays it; a click on the channel's name opens the channel.
struct VideoRow: View {
    let video: VideoHit
    /// How far through it was watched, 0 to 1 (nil: never played), worked out by the list
    /// (`AppModel.videoProgress`): the bar Home's cards have, and past nine tenths the green check
    /// films and series have (2026-12-23).
    var progress: Double?
    var openChannel: ((ChannelRef) -> Void)?
    let play: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 14) {
            Color.clear
                .frame(width: 128, height: 72)
                .overlay { WebPicture(address: video.thumbnail, size: CGSize(width: 128, height: 72)) }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .bottom) {
                    if let progress, progress < Finished.mark, progress > 0 {
                        ProgressView(value: progress).levelTint().tint(.accentColor).padding(.horizontal, 5)
                            .padding(.bottom, 2)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let progress, progress >= Finished.mark {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .green)
                            .padding(4)
                            .help("You've watched this video")
                            .accessibilityLabel("Watched")
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !video.length.isEmpty {
                        Text(video.length)
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                            .padding(4)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(video.title).font(.body.weight(.medium)).lineLimit(2)
                HStack(spacing: 8) {
                    if let name = video.channel {
                        if let openChannel, let id = video.channelId {
                            Button(name) { openChannel(ChannelRef(channelId: id, name: name)) }
                                .buttonStyle(.link)
                                .help("Open this channel")
                        } else {
                            Text(name)
                        }
                    }
                    Text([video.viewsLabel, video.age()].filter { !$0.isEmpty }.joined(separator: " · "))
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: play)
        .takesFirstClick()
        .contextMenu {
            Button("Play", action: play)
            Button("Download") { model.keepVideo(video.result) }
                .disabled(model.downloadState(of: video.videoId, kept: true) == .working)
        }
    }
}

/// One channel: who they are, and the videos they've put up most lately, newest first,
/// read afresh each time. Follow keeps the channel under Videos → Channel.
struct ChannelView: View {
    let channel: ChannelRef
    /// The page on top, on the page of the sidebar that's showing.
    let active: Bool
    /// Where Back goes ("Back to Home"), for its tooltip.
    var backHelp = "Back"
    let back: () -> Void
    @Environment(AppModel.self) private var model
    @State private var page: ChannelPage?
    /// When its videos came: an hour old, they're read again when the page is come back to (2026-12-28).
    @State private var readAt: Date?
    @State private var problem: String?
    /// Goes up with each Try Again.
    @State private var tries = 0
    /// ⌘R asked for this reading: what goes wrong with it is said.
    @State private var asked = false

    var body: some View {
        let followed = model.followedChannels.contains { $0.channelId == channel.channelId }
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                BackButton(help: backHelp, action: back)
                WebPicture(
                    address: WebPictures.sized(page?.thumbnail ?? channel.thumbnail, points: 56),
                    symbol: "play.tv", size: CGSize(width: 56, height: 56)
                )
                    .frame(width: 56, height: 56)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(page?.name ?? channel.name).font(.title2.weight(.semibold)).heading()
                    if let followers = page?.followers {
                        Text("\(VideoHit.round(followers)) followers").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(followed ? "Following" : "Follow", systemImage: followed ? "checkmark" : "plus") {
                    model.follow(
                        ChannelRef(
                            channelId: channel.channelId, name: page?.name ?? channel.name,
                            thumbnail: page?.thumbnail ?? channel.thumbnail),
                        on: !followed)
                }
                .help(
                    followed
                        ? "Stop following: it leaves Videos → Channel"
                        : "Keep this channel under Videos → Channel")
                if let videos = page?.videos, !videos.isEmpty {
                    Button("Play", systemImage: "play.fill") { play(videos, from: videos[0]) }
                        .mainButton()
                        .help("Play this channel's videos, newest first")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            if let page {
                if page.videos.isEmpty {
                    Text("This channel has no videos to list.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let progress = model.videoProgress
                    List(page.videos) { video in
                        VideoRow(video: video, progress: progress[video.videoId]) { play(page.videos, from: video) }
                    }
                    .scrollContentBackground(Theme.current.listBackground)
                }
            } else {
                Group {
                    if let problem {
                        TryAgainNote(problem: problem) { tries += 1 }
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: "\(channel.channelId)|\(tries)") {
            problem = nil  // what it showed stays until the new list has come
            defer { asked = false }
            do {
                page = try await model.ask(
                    "channel.videos", ["channel_id": channel.channelId], as: ChannelPage.self)
                readAt = Date()
                // Its picture as it is today, for its card wherever that's shown.
                model.rememberPicture(page?.thumbnail, of: channel.channelId)
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
                if page != nil, asked { model.notice = error.localizedDescription }
            }
        }
        .leftOpen(active: active, cameBack: freshen) { (asked, tries) = (true, tries + 1) }
    }

    /// Come back to: its videos are read again once they're an hour old, those showing staying meanwhile.
    private func freshen() {
        guard page != nil, MediaDetails.isOld(readAt, after: Bench.good(for: 3600)) else { return }
        tries += 1
    }

    /// Play the channel's videos from one of them, carrying on down the list.
    private func play(_ videos: [VideoHit], from first: VideoHit) {
        guard let start = videos.firstIndex(of: first) else { return }
        model.playVideos(videos.map(\.result), startAt: start, channels: VideoHit.channels(of: videos))
    }
}

/// Video Finder: a search of every kind of video. Double-click plays one; a click on a
/// channel's name opens the channel.
struct VideoFinderView: View {
    @Environment(AppModel.self) private var model
    @State private var typed = ""
    /// The words the search under way is for, and which search is the newest: only its answer is
    /// shown (2026-12-24: a second search during a slow one was dropped without a word).
    @State private var asked = ""
    @State private var newest = NewestAsked()
    @State private var videos: [VideoHit] = []
    @State private var working = false
    @State private var problem: String?
    @State private var sort = VideoSort.bestMatch

    var body: some View {
        let shown = sort.arranged(videos)
        // A channel opens over the page (`OverPages`), which stays as it was.
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Video Finder").font(.title2.weight(.semibold)).heading()
                TextField("Search for a video", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { search() }
                Picker("Sort", selection: $sort) {
                    ForEach(VideoSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(videos.isEmpty)
                .help("How the videos found are arranged")
                if working {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Search") { search() }
                        .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if !videos.isEmpty || problem != nil {
                    Button("Back to Explore", systemImage: "xmark") { typed = "" }
                        .help("Put the search away")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            // The search box emptied: the search is put away, and Explore is back.
            .onChange(of: typed) { _, now in
                if now.isEmpty { putAway() }
            }
            Divider()
            if let problem {
                Text(problem)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if videos.isEmpty, working {
                Text("Searching…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if videos.isEmpty {
                // Nothing searched for: the page is Explore (channels by section),
                // which was a row of its own under Video Finder until 2026-10-08.
                VideoExploreView()
            } else {
                let progress = model.videoProgress
                List(shown) { video in
                    VideoRow(video: video, progress: progress[video.videoId], openChannel: { model.open($0) }) {
                        if let start = shown.firstIndex(of: video) {
                            model.playVideos(
                                shown.map(\.result), startAt: start,
                                channels: VideoHit.channels(of: shown))
                        }
                    }
                }
                .scrollContentBackground(Theme.current.listBackground)
            }
        }
        // A click on Video Finder's row in the sidebar: the search put away, and Explore
        // back, as the other Finders' lists are (2026-10-17). A channel open over it goes
        // too (`AppModel.clickedInSidebar`).
        .onChange(of: model.clicks(on: .videoFinder).count) {
            typed = ""
            putAway()
        }
    }

    /// The search put away: Explore is back, and an answer still on its way isn't wanted.
    private func putAway() {
        newest.putAway()
        (videos, problem, asked, working) = ([], nil, "", false)
    }

    private func search() {
        let words = typed.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty, !(working && asked == words) else { return }
        let asking = newest.next()
        (working, problem, asked) = (true, nil, words)
        Task {
            var found: [VideoHit] = []
            var trouble: String?
            do {
                found = try await model.ask(
                    "video.search", ["query": words, "limit": 30], as: VideosAnswer.self
                ).videos
            } catch {
                trouble = error.localizedDescription
            }
            // Put away while it was asked for (the box emptied, the row clicked in the
            // sidebar): its answer isn't wanted, and Explore stays (2026-10-17). Nor is it once
            // something else has been searched for.
            guard newest.isNewest(asking) else { return }
            working = false
            videos = found
            problem = trouble ?? (found.isEmpty ? "Nothing found for “\(words)”." : nil)
        }
    }
}

/// Videos → Channel: the channels the owner follows. A click opens one, with its
/// newest videos.
struct ChannelsView: View {
    /// False while another page is showing (`PageHost`): the folder isn't looked at then.
    var isActive = true
    @Environment(AppModel.self) private var model
    /// The videos downloaded from channels and Video Finder: the Videos folder
    /// (`AppModel.videosFolder`).
    @State private var kept: [VideoFiles.File] = []
    @State private var looked = false
    /// Its folder is on a disk that isn't connected.
    @State private var away = false
    /// Goes up when the app comes back to the front: the Finder may have changed the folder.
    @State private var backInFront = 0

    var body: some View {
        let channels = model.followedChannels
        // A channel opens over the page (`OverPages`), which stays scrolled where it was.
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Channels").font(.title2.weight(.semibold)).heading()
                Text(channels.count == 1 ? "1 channel" : "\(channels.count) channels")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            // The channels followed: one row, which slides sideways when there are
            // more than fit (the owner, 2026-10-08).
            if channels.isEmpty {
                Text(
                    "Channels you follow show up here. Find one under Video Finder, or its "
                        + "Explore, open it, and click Follow.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .padding(.horizontal, 20)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(channels) { channel in
                            Button { model.open(channel) } label: {
                                MediaCard(channel: channel).frame(width: 120)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Stop Following") { model.follow(channel, on: false) }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                }
                .frame(height: 196)
            }
            Divider()
            // Under them: only the videos that have been downloaded.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Downloaded Videos").font(.headline)
                Text(kept.count == 1 ? "1 video" : "\(kept.count) videos")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            if kept.isEmpty {
                Text(
                    !looked ? "Looking…"
                        : away ? KeptShelf.away(model.videosFolder, named: "Videos")
                            : "Videos you download show up here. Right-click a video and choose Download.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(kept) { VideoFileRow(file: $0) }
                    .scrollContentBackground(Theme.current.listBackground)
            }
        }
        // Looked at again whenever a video has just arrived or been binned, each time
        // the page is shown, and when the app comes back to the front (as Videos → Movies
        // is, 2026-10-17: a video deleted in the Finder stayed listed).
        .task(id: "\(model.keptArrived) \(model.videosFolder?.path ?? "") \(isActive) \(backInFront)") {
            guard isActive else { return }
            let (folder, movies) = (model.videosFolder, model.moviesFolder)
            (kept, away) = await Task.detached {
                (folder.map { VideoFiles.ofVideos($0, movies: movies) } ?? [], folder.map { KeptShelf.onDiskAway($0) } ?? false)
            }.value
            looked = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if isActive { backInFront += 1 }
        }
    }
}

/// One video file in a list (a series not found on Videos → Movies/Series, Videos → 18+, and the downloaded videos under Videos →
/// Channel): double-click plays it in the film player.
struct VideoFileRow: View {
    let file: VideoFiles.File
    /// False on Videos → 18+: nothing of a film played there is kept, not even where it
    /// was got to (2026-10-17).
    var remembering = true
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "film").foregroundStyle(.secondary)
            Text(file.name).lineLimit(1)
            Spacer()
            if let note = model.conversionNotes[file.url.path] {
                Text(note).foregroundStyle(.secondary).lineLimit(1).help(note)
            }
            Text(file.kind).foregroundStyle(.secondary)
            Text(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 90, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.playFilm(file.url, title: file.name, remembering: remembering) }
        .takesFirstClick()
        .contextMenu {
            // On its way to another folder: nothing else is asked of it until it's there (2026-12-29).
            let moving = model.movingFiles.contains(file.url.path)
            Button("Play") { model.playFilm(file.url, title: file.name, remembering: remembering) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            Divider()
            if FilmConversion.isUnderWay(model.conversionNotes[file.url.path]) {
                Button("Stop Converting") { model.stopConverting(file.url) }
            } else {
                Button("Convert for Phones and Tablets") { model.convertFilm(file.url) }.disabled(moving)
            }
            // Into another of the folders kept films are in, should one have gone in the
            // wrong one (the owner, 2026-10-17). 18+ isn't offered in a child's profile.
            Menu("Move To") {
                let now = KeptPlace.of(file.url, movies: model.moviesFolder, videos: model.videosFolder)
                ForEach(KeptPlace.offered(isChild: model.profiles.current.isChild)) { place in
                    Button(place.name) { model.moveMedia(file, to: place) }
                        .disabled(place == now)
                }
            }
            .disabled(moving)
            Divider()
            // The file itself, to the Trash, once the owner says yes (2026-10-17).
            Button("Move to Trash…", role: .destructive) { model.trashingFile = file }.disabled(moving)
        }
    }
}

/// A Finder's search box. What's typed is the box's own until Return is pressed (or the
/// box is emptied), so a letter redraws the box and nothing else. With the words kept by
/// the page, every letter made the page work itself out again, its grid of cards with
/// it, and the letters lagged behind the typing (the owner, 2026-10-17). The search
/// itself was never sent before Return, and still isn't.
struct FinderSearchField: View {
    let prompt: String
    /// What's searched for: set on Return, and "" when the box is emptied.
    @Binding var search: String
    /// Goes up when the page puts its search away (its row clicked in the sidebar,
    /// another list chosen): the box is emptied.
    let clears: Int
    @State private var typed = ""

    var body: some View {
        TextField(prompt, text: $typed)
            .textFieldStyle(.roundedBorder)
            .onSubmit { search = typed.trimmingCharacters(in: .whitespaces) }
            .onChange(of: typed) { _, now in if now.isEmpty, !search.isEmpty { search = "" } }
            .onChange(of: clears) { typed = "" }
    }
}

/// Movie Finder: films to browse, list by list, with a search where the list has one.
/// A click opens a film: what it is, and where it can be played from.
struct MovieFinderView: View {
    @Environment(AppModel.self) private var model
    /// Movies or series: "movie" or "series", as add-ons call them. Each has a Finder
    /// of its own in the sidebar, and its own list, genre and second genre.
    let kind: String
    @AppStorage private var listKey: String
    @AppStorage private var genre: String
    /// A second genre: only films tagged with both are listed.
    @AppStorage private var also: String
    /// Settings → Plugins → TMDB's original language: "" for all.
    @AppStorage(OriginalLanguage.key) private var originalLanguage = OriginalLanguage.all

    init(kind: String) {
        self.kind = kind
        let name = Self.settingsName(of: kind)
        _listKey = AppStorage(wrappedValue: "", Self.listKey(of: kind))
        _genre = AppStorage(wrappedValue: "", "\(name)Genre")
        _also = AppStorage(wrappedValue: "", "\(name)Also")
    }

    private static func settingsName(of kind: String) -> String {
        ["series": "seriesFinder", "anime": "animeFinder", "adult": "adultFinder"][kind] ?? "movieFinder"
    }

    /// Where a Finder's chosen list is saved.
    static func listKey(of kind: String) -> String { "\(settingsName(of: kind))List" }

    private var isSeries: Bool { kind == "series" }
    /// Anime: the lists add-ons give under that name (2026-10-08). What's in them are
    /// series and films like any other, opened the same way.
    private var isAnime: Bool { kind == "anime" }
    /// The add-ons for adults only (the owner, 2026-10-08): every list of theirs, here
    /// and nowhere else. Nothing opened here is remembered for Home.
    private var isAdult: Bool { kind == "adult" }
    /// A page whose rows can't be put on Home.
    private var apart: Bool { isAnime || isAdult }
    /// This Finder's row in the sidebar.
    private var page: SidebarItem {
        isSeries ? .seriesFinder : isAnime ? .animeFinder : isAdult ? .adultFinder : .movieFinder
    }
    /// What's searched for: set when Return is pressed in the box (`FinderSearchField`,
    /// which keeps what's typed to itself).
    @State private var search = ""
    /// Goes up to empty the search box.
    @State private var clears = 0

    // MARK: the top of the page

    /// The Finder's name and the list chosen.
    @ViewBuilder
    private func titleAndList(
        _ lists: [(addon: Addon, catalog: Addon.Catalog)], _ chosen: (addon: Addon, catalog: Addon.Catalog)?
    ) -> some View {
        Text(
            isSeries ? "Series Finder" : isAnime ? "Anime Finder"
                : isAdult ? "Porn Finder" : "Movie Finder")
            .font(.title2.weight(.semibold)).heading()
            .lineLimit(1)
            .fixedSize()
        if let chosen {
            Picker(
                "List",
                selection: Binding(
                    get: { ownList ?? Self.key(chosen) },
                    set: { pick($0, over: ownList ?? Self.key(chosen)) })
            ) {
                ForEach(lists, id: \.catalog) { Text(Self.name($0)).tag(Self.key($0)) }
                // What's been watched, as a list of its own (the owner,
                // 2026-10-13). Not where nothing is remembered as watched.
                if hasWatchedList {
                    Divider()
                    Text("Watchlist").tag(Self.watchlistKey)
                    Text("Watched").tag(Self.watchedKey)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    /// One genre, or two, of the list chosen (and the second's row on Home).
    @ViewBuilder
    private func genreChoices(_ chosen: (addon: Addon, catalog: Addon.Catalog)?) -> some View {
        if let chosen {
            if !chosen.catalog.genres.isEmpty, ownList == nil {
                Picker(
                    "Genre",
                    selection: Binding(
                        get: { chosen.catalog.genre(chosen: genre) ?? "" },
                        set: { choose(genre: $0) })
                ) {
                    if chosen.catalog.offersEveryGenre { Text("Every Genre").tag("") }
                    ForEach(chosen.catalog.genres, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                if let first = chosen.catalog.genre(chosen: genre), chosen.catalog.id != "year" {
                    Picker(
                        "Second Genre",
                        selection: Binding(
                            get: { also },
                            set: {
                                also = $0
                                putSearchAway()
                            })
                    ) {
                        Text("One Genre").tag("")
                        ForEach(chosen.catalog.genres.filter { $0 != first }, id: \.self) {
                            Text("and \($0)").tag($0)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("Only movies tagged with both genres")
                    // Two genres chosen: the search can be a row on Home.
                    if !apart, !also.isEmpty, also != first,
                        chosen.catalog.genres.contains(also)
                    {
                        let row = HomeSection.custom(isSeries ? .series : .movies, first, also)
                        let there = model.homeLayout.shows(row.id)
                        Button("Home", systemImage: there ? "checkmark" : "plus") {
                            model.homeLayout.set(row.id, shown: !there)
                        }
                        .fixedSize()
                        .help(
                            there
                                ? "“\(row.title)” is a row on Home. Click to take it off."
                                : "Add this search to Home, as “\(row.title)”")
                    }
                }
            }
        }
    }

    /// The genres, and the Watched switch beside them.
    @ViewBuilder
    private func choices(_ chosen: (addon: Addon, catalog: Addon.Catalog)?) -> some View {
        genreChoices(chosen)
        watchedSwitch
    }

    /// The Watched switch (the owner, 2026-11-13): on, everything shows; one click and what's
    /// been watched is left out of every list, genre list and search, until it's clicked again.
    /// Not in the Finder kept apart, where nothing is remembered as watched, and not on the
    /// owner's own lists (Watchlist, Watched), where it would have nothing to do.
    @ViewBuilder
    private var watchedSwitch: some View {
        if !isAdult, ownList == nil {
            Button {
                model.showsWatched.toggle()
            } label: {
                Label {
                    Text(WatchedShown.title).strikethrough(!model.showsWatched)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(model.showsWatched ? AnyShapeStyle(Color.green) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
                }
            }
            .fixedSize()
            .foregroundStyle(model.showsWatched ? AnyShapeStyle(HierarchicalShapeStyle.primary) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
            .help(
                model.showsWatched
                    ? "Everything shows, watched or not. Click to leave out what you've watched."
                    : "What you've watched is left out of the lists and searches. Click to show it again.")
        }
    }

    /// The search box, where the list chosen (or every plugin) can be searched.
    @ViewBuilder
    private func searchBox(_ chosen: (addon: Addon, catalog: Addon.Catalog)?) -> some View {
        if let chosen {
            // A search looks through everything every plugin has of this
            // kind, whichever list is showing (the owner, 2026-10-13); so
            // the box is always there, and as wide as there's room for. The
            // Finder kept apart searches the one list, as before.
            if searchesEverything || chosen.catalog.takes("search") {
                FinderSearchField(
                    prompt: searchesEverything ? "Search all \(Self.plural(kind))" : "Search this list",
                    search: $search, clears: clears
                )
                .frame(minWidth: 220, idealWidth: 340, maxWidth: 440)
            }
        }
    }

    var body: some View {
        let media = model.media
        let lists = isAdult ? media.adultCatalogs() : media.catalogs(of: kind)
        let chosen = lists.first { Self.key($0) == listKey } ?? lists.first
        // A film's page opens over the list (`OverPages`), which stays as it was left,
        // scrolled to the same place.
        VStack(spacing: 0) {
            // The top of the page in one row when it fits, else the search on a row
            // of its own, else the genres too: a plugin's long list and genre names
            // (the Porn Finder's) made one row wider than the window, and with it
            // the page and a film's page opened over it, which slid under the
            // sidebar (the owner, 2026-10-18).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    titleAndList(lists, chosen)
                    choices(chosen)
                    Spacer()
                    searchBox(chosen)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        titleAndList(lists, chosen)
                        choices(chosen)
                    }
                    searchBox(chosen)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) { titleAndList(lists, chosen) }
                    HStack(spacing: 12) { choices(chosen) }
                    searchBox(chosen)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) { titleAndList(lists, chosen) }
                    choices(chosen)
                    searchBox(chosen)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            if let chosen {
                let wanted = chosen.catalog.genre(chosen: genre)
                // A second genre counts only with a first, and not the same one, on a
                // list by genre (a list by year's "genres" are its years).
                let second =
                    wanted != nil && also != wanted && chosen.catalog.id != "year"
                        && chosen.catalog.genres.contains(also) ? also : ""
                let list =
                    isSeries ? media.series : isAnime ? media.anime
                    : isAdult ? media.adult : media.films
                let everywhere = searchesEverything && !search.isEmpty
                if let ownList, !everywhere {
                    grid(
                        of: ownList == Self.watchedKey
                            ? model.watchedItems(isSeries ? "series" : "movie")
                            : model.listed(isSeries ? "series" : "movie"),
                        empty: ownList == Self.watchedKey
                            ? (isSeries
                                ? "Nothing watched yet. A series whose latest episode you've watched shows "
                                : "Nothing watched yet. A movie you've watched nine tenths of shows ")
                                + "up here, and has a green check on its picture in every list."
                            : "Nothing on your Watchlist yet. Open \(isSeries ? "a series" : "a movie") "
                                + "and click Add to Watchlist.")
                } else {
                    // TMDB's lists are asked in the original language chosen (2026-11-11).
                    let language = listLanguage
                    filmGrid(list, chosen, genre: wanted, also: second)
                    .task(
                        id: "\(Self.key(chosen))|\(wanted ?? "")|\(search)|\(second)|\(everywhere)|\(language)|\(list.askingsAgain)"
                    ) {
                        if everywhere {
                            await list.search(model, type: chosen.catalog.type, words: search)
                        } else {
                            await list.load(
                                model, addon: chosen.addon, catalog: chosen.catalog, genre: wanted,
                                search: search, also: second, language: language)
                        }
                    }
                    // A plugin added or taken out while a search is showing: what it finds is part of
                    // the search (2026-12-30: it stayed as it was until the words were changed).
                    .onChange(of: media.addons.map(\.id).sorted()) { if everywhere { list.askAgain() } }
                }
            } else if apart, media.loaded, isAdult || !media.unread.contains(kind) {
                Message(
                    symbol: isAdult ? "eye.slash" : "sparkles.tv",
                    title: isAdult ? "No plugin for adults yet" : "No list of anime yet",
                    text: isAdult
                        ? "The app doesn't come with one. Add one by its address in Settings → "
                            + "Plugins: if it doesn't say itself that it's for adults only, "
                            + "mark it there. Its lists show up here and nowhere else: not on "
                            + "Home, not in the other Finders, and never in a child's profile."
                        : "None of your plugins lists anime. Add one that does in Settings → "
                            + "Plugins, and its lists show up here."
                ) {
                    OpenSettings(at: "addons") { Text("Open Settings…") }
                }
            } else {
                PluginsNote(kind: kind, of: Self.plural(kind))
            }
        }
        // Never wider than the room it's given, whatever is in it: what doesn't fit is
        // cut off at the right, and the page (and a film's page over it) stays the
        // window's width.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        // A click on this Finder's row in the sidebar, whether it was showing or not:
        // its lists again, at the genres chosen before, with no search and no film open
        // over them (the owner, 2026-10-17: "clicking Series Finder after a search should
        // move it back to series finder"; the film goes in `AppModel.clickedInSidebar`).
        .onChange(of: model.clicks(on: page).count) { clearSearch() }
        .task(id: model.phase) { await media.load(model) }
    }

    /// The list's cards. What's opened from a list of anime is marked as anime, so that
    /// what's kept of it goes in the Movies folder's Anime folder. With a TMDB key, Movie
    /// Finder and Series Finder show only what was first made in the language chosen in
    /// Settings (2026-11-05), and a child's profile only what's rated as it's allowed; what
    /// TMDB hasn't said is asked for as the list shows it.
    private func filmGrid(
        _ list: MediaList, _ chosen: (addon: Addon, catalog: Addon.Catalog), genre: String?, also: String
    ) -> some View {
        let rules = model.titleRules(language: originalLanguage)
        let languageToo = !apart
        let filtering = !isAdult && rules.leavesOut(languageToo: languageToo)
        let titles = model.titles
        // The Watched switch off: what's been watched is left out of this list, its genre lists
        // and its searches (2026-11-13). Never in the Finder kept apart, which remembers none.
        let showingWatched = isAdult || model.showsWatched
        let keep: ((MediaItem) -> Bool)? =
            filtering || !showingWatched
            ? { item in
                WatchedShown.shows(while: showingWatched) { model.isWatched(item.id) }
                    && (!filtering || titles.shows(item, rules, languageToo: languageToo))
            } : nil
        let waiting = filtering && titles.isWaiting(list.items, rules, languageToo: languageToo)
        let ahead = Self.mayAskMore(of: list, rules: rules, titles: titles, languageToo: languageToo, filtering: filtering)
        let none = {
            Self.noneKept(
                of: list.items, model, showingWatched: showingWatched, rules: rules, languageToo: languageToo,
                filtering: filtering)
        }
        return MediaGrid(
            list: list, width: 140, keep: keep, waiting: waiting, mayAskMore: ahead, noneKept: none,
            trouble: titles.trouble, menu: !isAdult, anime: isAnime,
            open: { open(isAnime ? $0.asAnime : $0) }
        ) {
            Task {
                await list.load(
                    model, addon: chosen.addon, catalog: chosen.catalog, genre: genre, search: search, also: also,
                    language: listLanguage, adding: true)
            }
        }
        .task(id: "\(list.filled)|\(titles.asking(rules, languageToo: languageToo))") {
            if filtering { titles.look(list.items, rules, languageToo: languageToo, model: model) }
        }
    }

    /// Whether more of a list is asked for while TMDB sorts what's come (`MediaGrid.mayAskMore`). With
    /// no key to find a child's ratings by, more of it would be left out too.
    static func mayAskMore(
        of list: MediaList, rules: TitleRules, titles: TitleFilter, languageToo: Bool, filtering: Bool
    ) -> Bool {
        guard filtering else { return true }
        return rules.needsKey == nil
            && FactsQueue.asksForMore(
                waiting: titles.waitingCount(list.items, rules, languageToo: languageToo),
                silent: titles.isSilent(list.items, rules, languageToo: languageToo))
    }

    /// Why a list with titles in it shows none of them. That they've all been watched is said only when
    /// they have, else it goes by those that haven't (2026-12-28: with the Watched switch off it was said
    /// of films in another language, and of ones a child's profile may not see).
    static func noneKept(
        of items: [MediaItem], _ model: AppModel, showingWatched: Bool, rules: TitleRules, languageToo: Bool,
        filtering: Bool
    ) -> String {
        let left = showingWatched ? items : items.filter { !model.isWatched($0.id) }
        return rules.noneKept(
            allWatched: left.isEmpty, someWatched: left.count < items.count, languageToo: languageToo,
            trouble: filtering ? model.titles.trouble(of: left, rules, languageToo: languageToo) : nil)
    }

    /// A film's or a series' page, opened over this Finder. Nothing opened from the Finder
    /// kept apart is remembered for Home.
    private func open(_ item: MediaItem) {
        model.openOver(.title(item, apart: isAdult), on: page)
    }

    /// A list chosen in the list menu, `shown` being the one showing: the search is put
    /// away, and the genres too unless it's the same list again (`GenreChoice`).
    private func pick(_ key: String, over shown: String) {
        var choice = GenreChoice(genre: genre, also: also)
        choice.choose(list: key, over: shown)
        listKey = key
        (genre, also) = (choice.genre, choice.also)
        clearSearch()
    }

    /// A genre chosen in the first menu: the second is empty again (`GenreChoice`).
    private func choose(genre wanted: String) {
        var choice = GenreChoice(genre: genre, also: also)
        choice.choose(genre: wanted)
        (genre, also) = (choice.genre, choice.also)
        putSearchAway()
    }

    /// A genre chosen while a search of everything is showing is a wish to see that
    /// genre's list, so the search is put away (2026-10-17). In the Finder kept apart a
    /// search is of the one list, at its genre, and stays. A search never changes the
    /// genres chosen: they're there again when it's put away.
    private func putSearchAway() {
        if searchesEverything, !search.isEmpty { clearSearch() }
    }

    private func clearSearch() {
        search = ""
        clears += 1
    }

    /// The list menu's "Watched" and "Watchlist", by the names they're saved under.
    private static let watchedKey = "watched"
    private static let watchlistKey = "watchlist"
    /// Movies and series have a Watched list and a Watchlist. (What's opened from a list
    /// of anime is remembered as a series or a film, and is in theirs.)
    private var hasWatchedList: Bool { !apart }
    /// The list of the owner's own that's chosen in the menu, if one is.
    private var ownList: String? {
        hasWatchedList && [Self.watchedKey, Self.watchlistKey].contains(listKey) ? listKey : nil
    }
    /// Every plugin is searched at once, except in the Finder kept apart.
    private var searchesEverything: Bool { !isAdult }

    /// The original language TMDB's lists are asked in (2026-11-11, TMDB the standard plugin):
    /// the one chosen in Settings → Plugins → TMDB, with a key, in Movie Finder and Series
    /// Finder; "" for all.
    private var listLanguage: String {
        apart ? OriginalLanguage.all : model.titleRules(language: originalLanguage).language
    }

    private static func plural(_ kind: String) -> String {
        switch kind {
        case "series": "series"
        case "anime": "anime"
        default: "movies"
        }
    }

    /// A list of the owner's own (what's been watched; the Watchlist), as cards.
    @ViewBuilder
    private func grid(of items: [MediaItem], empty: String) -> some View {
        if items.isEmpty {
            Text(empty)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // What the cards show, worked out once for all of them (2026-11-14).
            let marks = Dictionary(items.map { ($0.id, model.marks(of: $0)) }, uniquingKeysWith: { was, _ in was })
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 22)], spacing: 22) {
                    ForEach(items) { item in
                        Button { open(item) } label: {
                            MediaCard(item: item, marks: marks[item.id] ?? CardMarks())
                        }
                            .buttonStyle(.plain)
                    }
                }
                .padding(20)
            }
            .keepsItsPlace()
        }
    }

    static func key(_ list: (addon: Addon, catalog: Addon.Catalog)) -> String {
        "\(list.addon.id)|\(list.catalog.id)"
    }

    /// A list's name: its own, or else what it's called in its add-on ("top").
    static func name(_ list: (addon: Addon, catalog: Addon.Catalog)) -> String {
        if let name = list.catalog.name, !name.isEmpty { return name }
        switch list.catalog.id {
        case "top": return "Popular"
        case "year": return "New"
        case "imdbRating": return "Best Rated"
        default: return list.addon.name
        }
    }
}

/// One film, over its own picture: length, year, rating, genres, cast, directors and
/// summary, and under them every place it can be played from, add-on by add-on.
struct MovieView: View {
    let film: MediaItem
    /// Opened from the Finder for adults: it has no heart, and playing it isn't
    /// remembered, so nothing of it reaches Home.
    var apart = false
    /// Opened from Videos → Movies/Series: a series opens at the first season with an
    /// episode on this Mac.
    var startsAtDownloaded = false
    /// The page showing, on top of the page of the sidebar that's showing: only it takes
    /// an episode asked for (`AppModel.episodeToChoose`), not one of the same series
    /// further down a trail or on a page out of sight.
    var active = true
    /// Where Back goes ("Back to Watchlist"), for its tooltip.
    var backHelp = "Back"
    let back: () -> Void
    @Environment(AppModel.self) private var model
    @State private var details: MediaDetails?
    @State private var streams: StreamsAnswer?
    /// The plugins are being asked where it can be played from; or they couldn't be asked at all.
    /// Both are said where the ways to play go (2026-12-23: the page said nothing while it waited,
    /// and a question that failed read as "None of your plugins has it").
    @State private var askingWays = false
    /// Try Again pressed beside the ways to play, and the plugins not all heard yet.
    @State private var askingAgain = false
    @State private var waysFailed = false
    /// The whole answer, in the owner's order of plugins; nil while some are still being asked
    /// (2026-12-24, `WaysComing`: `streams` fills as they answer, a late one at the end).
    @State private var allWays: StreamsAnswer?
    /// The ways shown of each quality's three, by their places in the list: only ever added to.
    @State private var shortlisted: [Int] = []
    /// The list was shown before every plugin had answered: nothing over it comes or goes.
    @State private var waysGrew = false
    /// The asking the page is waiting for: what an earlier one still says isn't shown.
    @State private var waysAsked = UUID()
    /// When the whole of the ways to play came, and the series' own episodes (nil: they haven't): old ones
    /// are asked for again (`freshen`).
    @State private var waysAt: Date?
    @State private var episodesAt: Date?
    @State private var freshening = false
    /// An episode asked for that isn't among those on this Mac, all this page can list: gone to once it's listed,
    /// unless another season or episode has been chosen, or one played, meanwhile.
    @State private var waitedFor: (ask: AppModel.EpisodeAsk, season: Int?, episode: String?)?
    /// How many times this page has been read.
    @State private var readings = 0
    /// Every way to play is shown, not only the three of each quality (Show All).
    @State private var showsAllWays = false
    /// The torrents whose trackers have been asked who has them, for the page's one Play (`UsualWay`).
    @State private var askedWho: [String] = []
    @State private var problem: String?
    /// Goes up with each Try Again: the page is read again.
    @State private var tries = 0
    /// A series: the season showing, and the episode whose ways to play are showing.
    @State private var season: Int?
    @State private var episode: MediaDetails.Video?
    /// From TMDB, with the computer's key (2026-11-05): the cast's photos, a film's money; and
    /// since 2026-11-11 (TMDB the standard plugin) the page as TMDB has it, shown first.
    @State private var extras: TMDBDetails?
    /// Someone from the cast whose page is open over this one.
    @State private var person: TMDBCast?
    /// Download Season (2026-11-06): its first episode's ways being asked for, and then the
    /// owner's choice of quality for the season.
    @State private var askingSeason = false
    /// Play All: the first episode's ways being asked, before the quality is chosen.
    @State private var askingPlayAll = false
    @State private var seasonAsk: SeasonAsk?
    /// The plugins couldn't be reached, and the page shows what was kept of it on this Mac.
    @State private var offline = false
    /// The episodes shown are TMDB's, standing in for a plugin's that couldn't be asked. It numbers some
    /// series otherwise, so the page's menus mark none of them: the wrong ones would be, on every device.
    @State private var standIn = false
    /// The page's own details and ways to play have come: only then is its Recommended row
    /// asked for (2026-11-26), so it never holds them up.
    @State private var pageCame = false

    private var isSeries: Bool { film.type == "series" }
    /// What's of it on this Mac (Videos → Movies/Series, 2026-11-05): a film's file, or the
    /// episodes of a series that are here. Nothing of the Finder kept apart.
    private var here: KeptShelf.Card? { apart ? nil : model.keptShelf.card(for: film) }
    /// The film's file, or the chosen episode's, when it's on this Mac.
    private var hereNow: KeptFile? {
        guard let here else { return nil }
        if isSeries { return episode.flatMap { here.file(season: $0.season, episode: $0.episode) } }
        return here.files.first
    }
    /// What's played or kept: the film, or the episode chosen ("East of Eden S01E02").
    private var playName: String { episode?.name(in: film.name) ?? film.name }
    /// What Home remembers of it once it's played: the film, or the series with the
    /// episode it has got to.
    private var watched: WatchHistory.Entry { .watching(film, episode: episode) }

    var body: some View {
        // The page is the size of the room it's given. The film's picture is laid over a
        // plain black behind it and cut to fit, so a big picture never makes the page (and
        // with it every other page) bigger than the window.
        ZStack(alignment: .topLeading) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    BackButton(help: backHelp, action: back)
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(film.name).font(.system(size: 40, weight: .bold)).heading()
                        let loved = model.mediaFavourites.contains(film)
                        if !apart {
                            Button(
                                loved ? "Remove From Favourites" : "Add to Favourites",
                                systemImage: loved ? "heart.fill" : "heart"
                            ) {
                                model.toggleFavourite(film)
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .font(.title)
                            .help(loved ? "Take it out of your favourites" : "A favourite: it shows on Home")
                            // A thumbs down beside the heart (the owner, 2026-11-17): never
                            // recommended, and a series never says it has new episodes. The
                            // layout is mine, made of the heart's own look, until the owner draws it.
                            let down = model.thumbsDown.contains(film)
                            Button(
                                down ? "Take the Thumbs Down Off" : "Thumbs Down",
                                systemImage: down ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                            ) {
                                model.toggleThumbsDown(film)
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .font(.title)
                            .help(
                                down
                                    ? "You gave it a thumbs down. Click to take it off"
                                    : isSeries
                                        ? "Thumbs down: it's never recommended to you, and it never says it has new episodes"
                                        : "Thumbs down: it's never recommended to you")
                        }
                    }
                    // The Watchlist (the owner, 2026-10-14): on every movie's and
                    // series' page. Not in the Finder kept apart, where nothing is
                    // remembered.
                    if !apart {
                        let listed = model.watchlist.contains(film)
                        Button {
                            model.toggleWatchlist(film)
                        } label: {
                            Label(
                                listed ? "On Your Watchlist" : "Add to Watchlist",
                                systemImage: listed ? "checkmark" : "plus"
                            )
                                .font(.body.weight(.semibold))
                                .padding(.horizontal, 14)
                                .frame(height: 32)
                                .background(.white.opacity(listed ? 0.28 : 0.14), in: Capsule())
                                .overlay { Capsule().strokeBorder(.white.opacity(0.4)) }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(
                            listed
                                ? "It's on your Watchlist, in the sidebar. Click to take it off."
                                : "Put it on your Watchlist, to find it again and watch it later")
                    }
                    if let here { downloadedBadge(here) }
                    HStack(spacing: 28) {
                        // Begun and not watched: how far it got (2026-11-09, as on the tablet).
                        if film.type != "series", !apart, let part = model.howFar(film.id) {
                            PartTick(progress: part)
                        }
                        if let minutes = details?.runtimeMin { Text("\(minutes) min") }
                        if let year = details?.year ?? film.year { Text(year) }
                        if let rating = details?.rating ?? film.rating {
                            Label(String(format: "%.1f", rating), systemImage: "star.fill")
                        }
                    }
                    .font(.title3.weight(.semibold))
                    money
                    chips("Genres", details?.genres ?? film.genres, open: genreOpener)
                    if let cast = extras?.cast, !cast.isEmpty {
                        CastRow(cast: cast) { person = $0 }
                    } else {
                        chips("Cast", details?.cast ?? [])
                    }
                    chips("Directors", details?.directors ?? [])
                    if let summary = details?.description {
                        part("Summary") { Text(summary).frame(maxWidth: 760, alignment: .leading) }
                    }
                    if let trailer = details?.trailerVideoId {
                        Button("Trailer", systemImage: "movieclapper") {
                            model.playVideos(
                                [SearchResult(videoId: trailer, title: "\(film.name) (Trailer)", artists: [])],
                                startAt: 0, remember: false, apart: apart, asTrailer: true)
                        }
                        .help("Play the trailer. The songs lined up come back after it.")
                    }
                    if let problem { TryAgainNote(problem: problem, alignment: .leading) { tries += 1 } }
                    if isSeries { episodes }
                    onThisMac
                    sources
                    // Films like this one, or series like this one (2026-11-26), at the very
                    // bottom. Never on a page from the Finder kept apart.
                    if !apart {
                        PageRecommendedRow(film: film, genres: details?.genres ?? film.genres, ready: pageCame)
                    }
                }
                .padding(32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .opacity(person == nil ? 1 : 0)
            .allowsHitTesting(person == nil)
            if let person {
                PersonView(cast: person) { self.person = nil }
                    .id(person.personId)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Color.black
                .overlay {
                    WebPicture(address: details?.background ?? film.poster, symbol: nil)
                        .opacity(0.35)
                }
                .clipped()
        }
        .clipped()
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .leftOpen(active: active, cameBack: comeBack, refresh: readAll)
        // Read since elsewhere (the reading every six hours, the calendar's): shown here too.
        .onChange(of: apart ? nil : model.seriesEpisodes[film.id]) { _, read in take(read) }
        .onChange(of: model.readAgainRound) { freshen(ways: false) }
        // Only those on this Mac show, and one has come or gone: read again.
        .onChange(of: here?.files.count) { if offline { tries += 1 } }
        .modifier(AsksForEpisode(asked: model.episodeToChoose, readings: readings, show: showAskedEpisode))
        .task(id: "\(film.id)|\(model.tmdbHasKey)|\(tries)") {
            // Read afresh (a TMDB key saved or removed while the page is open): nothing of the
            // last reading's trouble stays.
            let (wasOffline, stoodIn) = (offline, standIn)
            (problem, offline, standIn, pageCame) = (nil, false, false, false)
            // What's of it on this Mac, for its Downloaded marks.
            // Looked at again behind it once it has been: a file put there or deleted in the Finder since.
            if !apart, !model.keptShelfLooked { await model.lookAtKeptFilms() } else if !apart {
                Task { await model.lookAtKeptFilms() }
            }
            await model.forgetGoneKeeps()  // a file deleted since: it can be downloaded again
            let asked = model.detailsOf(film, apart: apart)
            // The standard plugin TMDB (the owner, 2026-11-11: "Anything it cant get will come
            // from other plugins"), with a key, asked at once with the plugins: its details
            // first and theirs for the rest (`MediaDetails.tmdbFirst`), and from the same answer
            // the cast's photos and a film's money (2026-11-05). A plugin for adults is never
            // asked about, and nor is TMDB for its titles.
            let asksTMDB = model.tmdbHasKey && !apart
            async let fromTMDB: TMDBDetails? = asksTMDB
                ? (try? await model.ask("tmdb.details", ["type": film.type, "id": film.id], as: TMDBDetails.self))
                : nil
            // A film's ways to play, asked at once with its details (2026-12-23: after them until
            // then): the wait is the longer of the two, not both.
            async let ways: Void = isSeries ? () : askFilmsWays()
            let read: Result<MediaDetails, Error>
            do {
                read = .success(try await model.ask("addon.details", asked, as: MediaDetails.self))
            } catch {
                read = .failure(error)
            }
            extras = await fromTMDB
            let tmdbPage = extras?.page(id: film.id, type: film.type)
            var unanswered = false  // a plugin that may have it couldn't be asked
            switch read {
            case .success(let theirs):
                unanswered = theirs.episodesUnasked == true
                let shown = MediaDetails.tmdbFirst(tmdbPage, theirs)
                details = shown
                // A little of it kept on this Mac, for when its plugins can't be reached.
                if let here, let shown { model.keepDetails(shown, of: here) }
            case .failure(let error):
                // Out of reach: a series that's here shows the episodes that are, with
                // what was kept of it (as Bear Media II's Downloaded page does offline).
                unanswered = (error as? RPCError)?.hasNone != true
                if unanswered, let here, let kept = here.offline(model.keptTitle(here)) {
                    details = MediaDetails.tmdbFirst(tmdbPage, kept)
                    offline = true
                    problem = "Your plugins can't be reached just now, so only the episodes on this Mac are shown."
                } else if let tmdbPage {
                    // No plugin had it, or none could be asked: TMDB's page.
                    details = tmdbPage
                } else {
                    // What an earlier reading put here for want of better isn't what the series has.
                    if wasOffline { details = nil }
                    standIn = stoodIn && unanswered
                    problem = error.localizedDescription
                }
            }
            // A series no plugin has episodes of: TMDB's (2026-11-11), each by its IMDb id,
            // season and number, as the plugins give theirs, so its ways to play are asked of
            // them as any episode's are. A series a plugin has episodes of keeps the plugin's:
            // TMDB's numbering differs for some series.
            if isSeries, !offline, let shown = details, shown.videos.isEmpty {
                if unanswered, let before = model.seriesEpisodes[film.id] {
                    details = shown.withEpisodes(before)  // the plugin's own, as they were last read
                } else if asksTMDB,
                    let found = try? await model.ask(
                        "tmdb.episodes", ["type": film.type, "id": film.id], as: TMDBEpisodes.self)
                {
                    details = shown.withEpisodes(found.videos)
                    if unanswered, !found.videos.isEmpty {
                        standIn = true
                        problem = "This series' plugin can't be reached just now, so its episodes are shown as TMDB has them."
                    }
                }
            }
            // Listed by no plugin that answered, nor by TMDB: the episodes that are here.
            if isSeries, !offline, details?.videos.isEmpty != false,
                let here, let kept = here.offline(model.keptTitle(here))
            {
                details = details?.withEpisodes(kept.videos) ?? kept
                offline = true
                problem =
                    unanswered
                    ? "This series' plugin can't be reached just now, so only the episodes on this Mac are shown."
                    : "None of your plugins has this series' episodes, so only the ones on this Mac are shown."
            }
            // None to show: the page said nothing (2026-12-28).
            if isSeries, problem == nil, details?.videos.isEmpty != false {
                problem =
                    unanswered
                    ? "This series' plugin can't be reached just now, so its episodes can't be shown."
                    : "None of your plugins lists any episodes of this series yet."
            }
            if isSeries {
                // A series is played an episode at a time: the season with the episode to
                // carry on with shows (2026-11-11; the first for one never played; from
                // Movies/Series, the first with an episode here), and an episode's ways to
                // play are asked for when it's clicked.
                let downloaded = startsAtDownloaded ? here?.firstSeason : nil
                let reached = apart ? nil : details.flatMap { model.seasonReached(film.id, in: $0.videos) }
                // Read again, the season showing and the episode chosen stay (2026-12-28).
                if let details { (season, episode) = details.keeping(season: season, episode: episode, first: downloaded ?? reached) }
                readings += 1  // an episode asked for is shown (`AsksForEpisode`)
                // Its latest episode, for whether it's been watched. Never from only those on this Mac,
                // nor from TMDB's in place of a plugin's that couldn't be asked (2026-12-28: the latest
                // on this Mac was taken for the series' latest, and watched, gave it the green check).
                episodesAt = offline || unanswered ? nil : Date()
                if !apart, !offline, !unanswered, let details { model.learn(film, episodes: details.videos) }
            }
            await ways
            pageCame = true
        }
    }

    /// The series with all its episodes, as far as is known here: while only those on this Mac show, the ones
    /// last read; nil when only those here are known.
    private var whole: MediaDetails? {
        guard offline, let details else { return details }
        return model.seriesEpisodes[film.id].map(details.replacing)
    }

    /// What the player goes on by, to the next episode or the one before: the series' own, not the next that
    /// happens to be on this Mac, wherever it's known (2026-12-28). Where only those here are, the player asks
    /// for itself, and goes by them if it must (`AppModel.episodesHere`).
    private var goesOnBy: [MediaDetails.Video]? { whole?.videos }

    /// The page is come back to: an episode asked for, the files there now, and what's old by then.
    private func comeBack() {
        showAskedEpisode(read: false)
        if !apart { Task { await model.lookAtKeptFilms() } }
        freshen()
    }

    /// ⌘R: this page read again, not only the list under it.
    private func readAll() {
        guard pageCame else { return }
        tries += 1
        guard isSeries else { return }  // a film's ways are asked for with it
        if waysFailed { askForWays(again: true) } else { askRestAgain() }
    }

    /// A page left open, or come back to (2026-12-28, as on the iPad): the app runs for days, closed to the menu
    /// bar, and the page kept what it opened with. A new episode wasn't on it with "+1" on the series' card,
    /// Next Episode knew of none after, and the ways to play had gone stale. `ways` false: nobody has come to
    /// it, it's only the hour's reading, so no plugin or tracker is asked about them. Nothing is asked while a
    /// film plays over the page: it's come back to when that's shut.
    private func freshen(ways: Bool = true) {
        guard active, pageCame, !model.film.isOpen else { return }
        if ways, allWays != nil, MediaDetails.isOld(waysAt, after: Bench.good(for: MediaDetails.waysFor)) {
            askRestAgain(again: false)
        }
        guard isSeries, !apart, !freshening,
            MediaDetails.isOld(episodesAt, after: Bench.good(for: MediaDetails.episodesFor))
        else { return }
        freshening = true
        Task {
            await model.readAgain(film)
            if !offline, !standIn, model.seriesEpisodes[film.id] == details?.videos { episodesAt = Date() }
            freshening = false
        }
    }

    /// The series' episodes as they've just been read, in place of those showing; the season showing and the
    /// episode chosen stay. A page that couldn't have them is read again, whole.
    private func take(_ read: [MediaDetails.Video]?) {
        guard pageCame, let read, !read.isEmpty, let shown = details, read != shown.videos else { return }
        guard !offline, !standIn, !shown.videos.isEmpty else { return tries += 1 }
        let now = shown.replacing(read)
        (season, episode) = now.keeping(season: season, episode: episode, first: nil)
        (details, episodesAt) = (now, Date())
        if let here { model.keepDetails(now, of: here) }
    }

    /// Marks episodes from the page's own menus; never by TMDB's numbering in place of the plugin's (`standIn`).
    private func mark(_ ids: [String], _ watched: Bool) {
        guard !standIn else {
            model.notice = "\(film.name)'s own list of episodes couldn't be reached just now, so nothing was marked. Try again in a moment."
            return
        }
        model.markWatched(ids, watched, of: film)
    }

    /// A film's budget and revenue from TMDB, in US dollars, where it knows them.
    @ViewBuilder
    private var money: some View {
        if extras?.budget != nil || extras?.revenue != nil {
            HStack(spacing: 28) {
                if let budget = extras?.budget { Text("Budget \(Money.dollars(budget))") }
                if let revenue = extras?.revenue { Text("Revenue \(Money.dollars(revenue))") }
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
            .help("From TMDB, in US dollars")
        }
    }

    /// A series' seasons, and the episodes of the one showing.
    @ViewBuilder
    private var episodes: some View {
        if let details, !details.seasons.isEmpty {
            let showing = season ?? details.seasons[0]
            part("Episodes") {
                let counts = here?.perSeason ?? [:]
                HStack(spacing: 14) {
                    Picker("Season", selection: Binding(get: { showing }, set: { season = $0 })) {
                        ForEach(details.seasons, id: \.self) { number in
                            // How many of its episodes are on this Mac, for a series with many seasons.
                            Text(MediaDetails.seasonName(number) + (counts[number].map { " · \($0) downloaded" } ?? ""))
                                .tag(number)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    // Not in the Finder kept apart, and not while only what's on this Mac shows.
                    if !apart, !offline {
                        // By the moment each comes out (2026-12-23); looked through once for the two.
                        let today = MediaDetails.Video.now()
                        let out = details.episodes(in: showing).filter { $0.isOut(by: today) }
                        playAllButton(out, season: showing)
                        seasonDownload(out, season: showing, today: today)
                    }
                }
                .confirmationDialog(
                    seasonAsk.map { ask in
                        ask.play
                            ? "Play All from \(ask.episodes.first?.name(in: film.name) ?? MediaDetails.seasonName(ask.season))"
                            : "Download \(ask.episodes.count == 1 ? "1 episode" : "\(ask.episodes.count) episodes") of "
                                + MediaDetails.seasonName(ask.season)
                    } ?? "",
                    isPresented: Binding(get: { seasonAsk != nil }, set: { if !$0 { seasonAsk = nil } }),
                    titleVisibility: .visible, presenting: seasonAsk
                ) { ask in
                    ForEach(ask.choices) { way in
                        Button("\(way.stream.qualityLabel) · \(way.addon)") {
                            if ask.play {
                                if let first = ask.episodes.first {
                                    model.playAll(film, from: first, by: way, episodes: goesOnBy)
                                }
                            } else {
                                model.downloadSeason(
                                    ask.episodes, of: film, season: ask.season,
                                    like: NextEpisode.Played(addonId: way.addonId, quality: way.stream.quality),
                                    first: (ask.first, ask.ways), year: details.year ?? film.year)
                            }
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { ask in
                    Text(
                        ask.play
                            ? "Each episode plays after the one before, on into the next season, in that quality "
                                + "from that plugin; if it hasn't one, from the next plugin in your list that has. "
                                + "Near the end of each, Next Episode plays the next one sooner. After three episodes "
                                + "in a row it asks whether you're still watching. It goes on until you close the player."
                            : "Each episode is downloaded in that quality from that plugin; if it hasn't one, from "
                                + "the next plugin in your list that has; if none has, that episode is left and "
                                + "you're told which. They go in your Movies folder's Series or Anime folder, and "
                                + "carry on if Bear Media is closed and opened again.")
                }
                // Only the episodes on screen are made. A series that has gone on for
                // years lists a thousand or more in one season, and made all at once
                // they held the app for three seconds as the page opened, and a second
                // at every episode clicked (2026-10-10). The gap between them is the
                // part's own.
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(details.episodes(in: showing)) { one in
                        let seen = !apart && model.finished.contains(one.id)
                        // On this Mac: marked so it can't be missed (Bear Media II's
                        // Downloaded capsule, 2026-11-04: "very noticeable").
                        let downloaded = here?.file(season: one.season, episode: one.episode) != nil
                        Button { choose(one) } label: {
                            HStack(alignment: .top, spacing: 14) {
                                // A check before each episode that's been watched (the
                                // owner, 2026-10-15), to nine tenths of it or marked so.
                                Image(systemName: "checkmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .green)
                                    .opacity(seen ? 1 : 0)
                                    .frame(width: 18)
                                    .help(seen ? "You've watched this episode" : "")
                                    .accessibilityLabel(seen ? "Watched" : "")
                                    .padding(.trailing, -6)
                                Text(one.episode.map(String.init) ?? "")
                                    .monospacedDigit()
                                    .frame(width: 28, alignment: .trailing)
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 8) {
                                        Text(one.title.isEmpty ? "Episode \(one.episode ?? 0)" : one.title)
                                            .fontWeight(.medium)
                                        // Begun and not watched: how far it got (2026-11-09,
                                        // as on the tablet).
                                        if !seen, !apart, let part = model.howFar(one.id, series: film.id) {
                                            PartTick(progress: part)
                                        }
                                    }
                                    if episode == one, let overview = one.overview {
                                        Text(overview)
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer()
                                if downloaded { DownloadedCapsule() }
                                Text(one.day).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 10)
                            .background(
                                episode == one
                                    ? AnyShapeStyle(.white.opacity(0.14))
                                    : downloaded ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.clear),
                                in: RoundedRectangle(cornerRadius: 8))
                            .overlay {
                                if downloaded {
                                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 1.5)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !apart {
                                Button(seen ? "Mark as Not Watched" : "Mark as Watched") {
                                    mark([one.id], !seen)
                                }
                                // By all of its episodes: with only those on this Mac known, "every" isn't so.
                                let earlier = whole.map { Self.before(one, in: $0.videos) } ?? []
                                if !earlier.isEmpty {
                                    Button("Mark Every Episode Before This as Watched") {
                                        mark(earlier.map(\.id), true)
                                    }
                                }
                                if let whole { SeasonMark(details: whole, season: one.season ?? 0, model: model, mark: mark) }
                            }
                            // On this Mac: its file, to the Trash after a yes (2026-12-23). Not in a
                            // child's profile kept to some ratings, as on Movies/Series (2026-12-24).
                            if let file = here?.file(season: one.season, episode: one.episode),
                                model.profiles.current.ratingsKept == nil
                            {
                                Divider()
                                Button("Move to Trash…", role: .destructive) { model.trashingFile = file.file }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
        }
    }

    // MARK: Download Season

    /// Download Season (2026-11-06, as the tablet app has it): every episode of the season
    /// showing that's out and isn't on this Mac or on its way, each by the next-episode
    /// rule, in the quality chosen once.
    @ViewBuilder
    private func seasonDownload(_ out: [MediaDetails.Video], season: Int, today: String) -> some View {
        let wanted = SeasonDownload.wanted(out, of: film, here: here, coming: model.keepsComing, today: today)
        if let finding = model.seasonFinding[AppModel.seasonKey(film, season)] {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Finding \(min(finding.done + 1, finding.of)) of \(finding.of)…")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } else if askingSeason {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Asking your plugins…").font(.callout).foregroundStyle(.secondary)
            }
        } else if !wanted.isEmpty {
            Button {
                askSeason(wanted, season: season)
            } label: {
                Label("Download Season", systemImage: "arrow.down.circle")
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(.white.opacity(0.14), in: Capsule())
                    .overlay { Capsule().strokeBorder(.white.opacity(0.4)) }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(
                "Download every episode of \(MediaDetails.seasonName(season)) that's out and not on this Mac "
                    + "(\(wanted.count == 1 ? "1 episode" : "\(wanted.count) episodes")), in a quality you choose")
        } else if !out.isEmpty {
            Label("All of it is on this Mac or on its way", systemImage: "checkmark.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    /// Play All (2026-11-09, as the tablet has it since 2026-11-07; the owner there: "next to
    /// download all, add a play all, which would play the whole series starting from 1+. And you
    /// can select the quality you want, just like download all"): from the first episode out of
    /// the season showing, on through the series, in a quality chosen once (`AppModel.playAll`).
    @ViewBuilder
    private func playAllButton(_ out: [MediaDetails.Video], season: Int) -> some View {
        if askingPlayAll {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Asking your plugins…").font(.callout).foregroundStyle(.secondary)
            }
        } else if !out.isEmpty {
            Button {
                askSeason(out, season: season, play: true)
            } label: {
                Label("Play All", systemImage: "play.fill")
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(.white.opacity(0.14), in: Capsule())
                    .overlay { Capsule().strokeBorder(.white.opacity(0.4)) }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(
                "Play \(MediaDetails.seasonName(season)) from its first episode, each after the one before "
                    + "and on into the next season, in a quality you choose")
        }
    }

    /// The season's first episode to download (or, for Play All, to play) is asked where it can
    /// be played from, and the owner chooses the quality (and with it the plugin) from its ways.
    private func askSeason(_ wanted: [MediaDetails.Video], season: Int, play: Bool = false) {
        guard let first = wanted.first else { return }
        let isHere = play && !apart && model.fileHere(of: first, in: film) != nil
        func playFromHere() { model.playAll(film, from: first, by: nil, episodes: goesOnBy) }
        // Every one of them is on this Mac: there's no quality to choose, and nobody to ask.
        if isHere,
            SeasonDownload.allHere(
                from: first, in: goesOnBy ?? details?.videos ?? [], here: here, today: MediaDetails.Video.now())
        {
            return playFromHere()
        }
        if play { askingPlayAll = true } else { askingSeason = true }
        let clicked = model.standing
        Task {
            defer { if play { askingPlayAll = false } else { askingSeason = false } }
            // The page's own answer, unless there's nothing to choose in it and asking again may bring more.
            var answer = episode == first ? allWays : nil
            if let had = answer, had.someUnasked, SeasonDownload.choices(in: had, playing: play).isEmpty { answer = nil }
            if answer == nil {
                answer = try? await model.ask(
                    "addon.streams", ["type": film.type, "id": first.id, "adult": false, "again": true],
                    as: StreamsAnswer.self)
            }
            guard model.standing.profile == clicked.profile else { return }  // another profile's now
            // Nothing starts by itself once the owner has gone on to something else.
            if isHere, model.standing != clicked { return }
            // Nor is anything asked over a film started meanwhile, or another page (2026-12-30): once this one is
            // in sight again.
            guard await model.mayAsk(from: clicked) else { return }
            guard let answer else {
                if isHere { return playFromHere() }
                model.notice = SeasonDownload.noWay(for: first.name(in: film.name), playing: play, in: nil)
                return
            }
            let choices = SeasonDownload.choices(in: answer, playing: play)
            guard !choices.isEmpty else {
                if isHere { return playFromHere() }
                model.notice = SeasonDownload.noWay(for: first.name(in: film.name), playing: play, in: answer)
                return
            }
            seasonAsk = SeasonAsk(
                season: season, episodes: wanted, first: first.id, ways: answer, choices: choices, play: play)
        }
    }

    /// The episodes before this one, by season and number (specials aren't before anything).
    private static func before(_ one: MediaDetails.Video, in videos: [MediaDetails.Video]) -> [MediaDetails.Video] {
        guard let season = one.season, season > 0, let number = one.episode else { return [] }
        return videos.filter { video in
            guard let itsSeason = video.season, itsSeason > 0, let itsNumber = video.episode else { return false }
            return (itsSeason, itsNumber) < (season, number)
        }
    }

    /// The next episode couldn't be played by itself the way the last one was: its ways
    /// to play are shown here, for the owner to choose (`AppModel.playEpisode(after:)`).
    /// With only the episodes on this Mac listed, and that not one of them, it's said (2026-12-28: the page opened
    /// and said nothing of it), once the page has been read again when it had been already: the plugins may
    /// answer by now. `read`: it has just been.
    private func showAskedEpisode(read: Bool) {
        guard active else { return }
        func listed(_ id: String) -> MediaDetails.Video? { details?.videos.first { $0.id == id } }
        func show(_ one: MediaDetails.Video) {
            season = one.season ?? season
            choose(one)
        }
        if let asked = model.episodeToChoose, asked.series == film.id {
            if let one = listed(asked.episode) {
                model.episodeToChoose = nil
                return show(one)
            }
            guard offline else { return }  // not read yet, or it isn't the series' any more
            (model.episodeToChoose, waitedFor) = (nil, (asked, season, episode?.id))
            if pageCame, !read {
                pageCame = false
                return tries += 1
            }
        }
        guard let wait = waitedFor, wait.season == nil || wait.season == season, wait.episode == episode?.id
        else { return waitedFor = nil }
        if let one = listed(wait.ask.episode) {
            show(one)
        } else if read || pageCame, offline, wait.ask.says {  // (read again while another page was showing)
            waitedFor?.ask.says = false
            let number = model.seriesEpisodes[film.id]?.first { $0.id == wait.ask.episode }?.number
            model.notice = "\(number ?? "That episode") isn't on this Mac. \(problem ?? "")"
        }
    }

    /// Show where an episode can be played from.
    private func choose(_ one: MediaDetails.Video) {
        waitedFor = nil  // this one instead
        guard episode != one else {
            // The one that's chosen, clicked again after no way was found and not everybody
            // answered: asked again (2026-12-28, as on the iPad; it did nothing).
            if waysFailed || (allWays != nil && streams?.couldNotAll == true) { askForWays(again: true) }
            return
        }
        (episode, showsAllWays) = (one, false)
        askForWays()
    }

    /// The ways to play what's chosen, asked for by a click: an episode's, or Try Again.
    /// One of the app's own plugins that may have this film to play couldn't be read yet (2026-12-28).
    /// (Of those, only films': a series never had one.)
    private var oneIsUnread: Bool { !apart && !isSeries && model.media.unread.contains("movie") }

    private func askForWays() { askForWays(again: false) }

    private func askForWays(again: Bool) {
        let one = episode
        forgetWays()
        Task { await askWays(one, again: again) }
    }

    /// A film's, as its page is read; read again, those here stay until the new ones have come.
    private func askFilmsWays() async {
        if let allWays, !allWays.ways.isEmpty { askRestAgain() } else { await askWays(nil, again: tries > 0) }
    }

    private func forgetWays() {
        (streams, allWays, shortlisted) = (nil, nil, [])
        (waysFailed, askingWays, waysGrew, askingAgain) = (false, true, false, false)
    }

    /// Try Again beside a plugin that couldn't answer while others did (2026-12-28, as on the iPad:
    /// only a page with nothing to play had one): the ways here stay as they are until the whole
    /// new answer is, and a plugin that still can't be asked keeps what it gave.
    private func askRestAgain(again: Bool = true) {
        guard !askingAgain, allWays != nil else { return }
        let (asking, one) = (waysAsked, episode)
        askingAgain = true
        Task {
            var whole: StreamsAnswer?
            try? await model.waysAsTheyCome(
                type: film.type, id: one?.id ?? film.id, adult: apart, again: again
            ) { told in
                if let all = told.whole { whole = all }
            }
            guard waysAsked == asking, episode?.id == one?.id else { return }
            askingAgain = false
            guard let whole, let streams else { return }
            let now = WaysComing.again(
                whole, was: .init(shown: streams, whole: allWays), shown: shortlisted, all: showsAllWays,
                order: model.media.addons.map(\.id)
            ) { way in
                // The film's download by it: its line says so, and has Stop Downloading.
                PendingKeeps.Keep(way, apart: apart, of: film, part: one).map(model.keepShown).map { $0.isComing || $0.isKept } == true
            }
            (self.streams, allWays, shortlisted, waysAt) = (now.told.shown, now.told.whole, now.shown, Date())
            model.askWhoHas(now.told.shown.ways.map(\.stream))  // and who has each torrent by now
        }
    }

    /// Ask the plugins where the film, or this episode, can be played from, and show what they have
    /// as they answer (2026-12-24: nothing until the slowest had). What comes once another episode
    /// has been chosen, or they're asked again, is left unshown. By its id: the one chosen may be listed
    /// afresh meanwhile (Try Again over its episodes).
    private func askWays(_ one: MediaDetails.Video?, again: Bool = false) async {
        let asking = UUID()
        waysAsked = asking
        forgetWays()
        if again, oneIsUnread {
            await model.media.load(model, again: true)
            guard waysAsked == asking else { return }
        }
        do {
            try await model.waysAsTheyCome(
                type: film.type, id: one?.id ?? film.id, adult: apart, again: again
            ) { told in
                guard waysAsked == asking, episode?.id == one?.id else { return }
                // "Nobody has it" is only said once everybody has answered.
                guard told.whole != nil || !told.shown.ways.isEmpty else { return }
                shortlisted = told.shown.shortlist(after: shortlisted).map(\.id)
                (streams, allWays, askingWays) = (told.shown, told.whole, false)
                if told.whole == nil { waysGrew = true } else { waysAt = Date() }
            }
        } catch {
            guard !Task.isCancelled, waysAsked == asking, episode?.id == one?.id else { return }
            askingWays = false
            // What some had said already stays.
            if let streams { allWays = streams } else { waysFailed = true }
        }
    }

    /// Under the Watchlist button: that it's on this Mac, and for a series how much of it.
    private func downloadedBadge(_ here: KeptShelf.Card) -> some View {
        Label(
            here.isShow ? "\(here.line) on this Mac" : "Downloaded to this Mac",
            systemImage: "arrow.down.circle.fill"
        )
        .font(.body.weight(.semibold))
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(Color.accentColor, in: Capsule())
        .help(
            here.isShow
                ? "These episodes are in your Movies folder (Videos → Movies/Series): they're marked Downloaded below"
                : "It's in your Movies folder (Videos → Movies/Series): On This Mac plays it from there")
    }

    /// The film's file, or the chosen episode's, when it's on this Mac: a bar of its own
    /// above the plugins' ways, which plays it from the Movies folder.
    @ViewBuilder
    private var onThisMac: some View {
        if let file = hereNow, let here {
            part(episode.flatMap(\.number).map { "\($0) on This Mac" } ?? "On This Mac") {
                HStack(spacing: WayToPlayColumns.gap) {
                    Text("Your Movies folder")
                        .lineLimit(1)
                        .frame(width: WayToPlayColumns.source, alignment: .leading)
                    Text(file.file.kind).fontWeight(.semibold)
                        .frame(width: WayToPlayColumns.quality, alignment: .leading)
                    Text(ByteCountFormatter.string(fromByteCount: file.file.bytes, countStyle: .file))
                        .monospacedDigit()
                        .frame(width: WayToPlayColumns.size, alignment: .leading)
                    Spacer(minLength: 0)
                    Button("Play", systemImage: "play.fill") {
                        waitedFor = nil  // this one instead
                        model.playKept(file, of: here, episode: episode, episodes: goesOnBy)
                    }
                    .help("Play it from this Mac: nothing is fetched")
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([file.file.url])
                    }
                    .labelStyle(.iconOnly)
                    .help("Show “\(file.file.url.lastPathComponent)” in the Finder")
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 1.5) }
            }
            .frame(maxWidth: 760, alignment: .leading)
        }
    }

    @ViewBuilder
    private var sources: some View {
        let heading = episode.flatMap(\.number).map { "Where to Play \($0)" } ?? "Where to Play It"
        if askingWays {
            part(heading) {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Asking your plugins where to play it…").foregroundStyle(.secondary)
                }
            }
        } else if waysFailed {
            part(heading) {
                Text("Your plugins couldn't be asked just now.").foregroundStyle(.secondary)
                Button("Try Again") { askForWays(again: true) }
            }
        } else if let streams {
            part(heading) {
                if streams.couldNotAll {
                    // Nothing to play it from, but not everybody answered: who didn't is under it.
                    Text("No way to play it was found, and some of your plugins couldn't be asked just now.")
                        .foregroundStyle(.secondary)
                    Button("Try Again") { askForWays(again: true) }
                } else if streams.ways.isEmpty, oneIsUnread {
                    Text(PluginLists.unreadWays).foregroundStyle(.secondary)
                    Button("Try Again") { askForWays(again: true) }
                } else if streams.ways.isEmpty {
                    Text(
                        isSeries
                            ? "None of your plugins has this episode to play. The ones the app "
                                + "starts with have details of series, but only movies to play."
                            : "None of your plugins has this film to play.")
                        .foregroundStyle(.secondary)
                }
                playAsUsual(streams)
                // One bar a way to play, as the owner drew it (2026-10-11): where it's from,
                // its quality, its size, who has it, then Play and Keep. Only a torrent has
                // seeders, so the heading is there only when one is listed.
                // At most three of a quality, by the owner's order of add-ons, until Show
                // All is pressed (the owner, 2026-10-11: the same film in 1080p from
                // twenty-five add-ons shouldn't be twenty-five lines).
                let all = streams.ways
                let few = all.filter { shortlisted.contains($0.id) }
                let ways = showsAllWays ? all : few
                let anyTorrent = ways.contains { $0.stream.kind == "torrent" }
                // In a list still filling its place is kept, so a late torrent moves nothing.
                if anyTorrent || waysGrew {
                    Text("Seeders")
                        .opacity(anyTorrent ? 1 : 0)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, WayToPlayColumns.swarmStart)
                        .padding(.bottom, -6)
                }
                ForEach(ways) { way in
                    let stream = way.stream
                    // Its own download: this film or episode of the torrent, never another's
                    // (2026-12-24, `KeepTurns`).
                    let own = PendingKeeps.Keep(stream, apart: apart, of: film, part: episode)
                    let shown = own.map(model.keepShown)
                    Group {
                        HStack(spacing: WayToPlayColumns.gap) {
                            Text(way.addon)
                                .lineLimit(1)
                                .frame(width: WayToPlayColumns.source, alignment: .leading)
                            Text(stream.qualityLabel).fontWeight(.semibold)
                                .frame(width: WayToPlayColumns.quality, alignment: .leading)
                            Text(stream.sizeLabel ?? "–")
                                .monospacedDigit()
                                .frame(width: WayToPlayColumns.size, alignment: .leading)
                            swarm(of: stream)
                                .frame(width: WayToPlayColumns.swarm, alignment: .leading)
                            Spacer(minLength: 0)
                            Button("Play", systemImage: "play.fill") {
                                if !apart { model.chose(way) }  // the usual from now on (`UsualWay`)
                                play(way)
                            }
                            .disabled(!stream.canPlay)
                            .help(stream.canPlay ? "Play it now" : "This one can't be played in the app yet")
                            // A torrent, or (2026-10-17, the owner: "add a way to download
                            // from the porn finder. it only offers play") a plain web
                            // address: the same button, followed the same way.
                            if let own {
                                if shown?.isComing == true {
                                    Button("Stop Downloading", systemImage: "xmark.circle") {
                                        model.stopDownloading(own)
                                    }
                                    .takesFirstClick(false)
                                    .help(
                                        "Stop fetching it. Nothing has been put in your Movies folder yet"
                                            + (stream.kind == "url"
                                                ? "; what has arrived is kept for two days, so Download carries on" : ""))
                                } else {
                                    Button("Download", systemImage: "arrow.down.circle") {
                                        model.keepFilm(
                                            way, of: film, episode: episode, year: details?.year ?? film.year, apart: apart)
                                    }
                                    // One that failed can be asked for again.
                                    .disabled(shown?.isKept == true)
                                    .help(
                                        "Fetch the whole film and save it in your Movies folder"
                                            + (apart ? "'s 18+ folder" : "")
                                            + (stream.sizeLabel.map { " (\($0))" } ?? ""))
                                }
                            }
                        }
                        .padding(.vertical, 6)
                        // What the add-on itself says of it, and how it would be played.
                        .help(
                            ([stream.name, stream.title].compactMap { $0 } + [stream.kindLabel])
                                .joined(separator: " · "))
                        if let line = shown?.line {
                            Text(line).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                if all.count > few.count {
                    Button(showsAllWays ? "Show Fewer" : "Show All \(all.count)") {
                        showsAllWays.toggle()
                    }
                    .buttonStyle(.link)
                    .help(
                        showsAllWays
                            ? "Back to three of each quality, from the plugins highest in your list"
                            : "Three of each quality are shown, from the plugins highest in your "
                                + "list (Settings → Plugins). This shows every one")
                }
                if allWays == nil {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Asking the rest of your plugins…").foregroundStyle(.secondary)
                    }
                }
                ForEach(streams.problems, id: \.self) { problem in
                    Text("\(problem.addon): \(problem.message)").foregroundStyle(.secondary)
                }
                // Once every plugin has answered or failed; with nothing to play at all, Try Again is above.
                if allWays != nil, streams.someUnasked, !streams.couldNotAll {
                    HStack(spacing: 10) {
                        Button("Try Again") { askRestAgain() }.disabled(askingAgain)
                        if askingAgain { ProgressView().controlSize(.small) }
                    }
                }
                if streams.sources.contains(where: { $0.streams.contains { $0.kind == "torrent" } }) {
                    Text(
                        "A torrent shares the parts it has fetched with others while it's "
                            + "arriving, and after that as much as Settings → Plugins → Downloads allows. "
                            + "What's fetched is kept for a day after you last played it, then deleted."
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            // Who has each torrent, asked of its trackers as soon as the ways are shown (the
            // owner, 2026-11-12: "automatic when opening anything"): nothing is joined.
            .task(id: Self.torrents(streams)) {
                model.askWhoHas(streams.ways.map(\.stream))
                askedWho = Self.torrents(streams)
            }
        }
    }

    /// A click on a genre: it, in this title's Finder, over this page (2026-12-25). Nil for one no
    /// list there has, and always on a page from the Finder kept apart: it isn't a button then.
    private func genreOpener(_ genre: String) -> (() -> Void)? {
        let kind = film.anime == true ? "anime" : film.type
        guard !apart, ["movie", "series", "anime"].contains(kind),
            GenreChoice.opening(genre, among: model.media.catalogs(of: kind).map(\.catalog.genres), first: nil) != nil
        else { return nil }
        return { model.openOver(.genre(genre, kind: kind)) }
    }

    private static func torrents(_ streams: StreamsAnswer) -> [String] {
        streams.ways.compactMap { $0.stream.kind == "torrent" ? $0.stream.infoHash : nil }
    }

    private func play(_ way: StreamsAnswer.Way) {
        waitedFor = nil  // this one instead
        // An episode says which it is and how it was chosen, so the next one can follow it
        // (Settings → Player).
        let now = episode.map {
            AppModel.EpisodeNow(
                series: film, episodeId: $0.id,
                played: NextEpisode.Played(addonId: way.addonId, quality: way.stream.quality),
                apart: apart, episodes: goesOnBy)
        }
        model.play(
            way.stream, title: playName, watching: apart ? nil : watched, episode: now, apart: apart, item: film)
    }

    /// One Play at the head of the ways to play, in the quality last chosen by hand (2026-12-24,
    /// `UsualWay`): there once a way that fits is found and its trackers haven't said that nobody has
    /// it. Not with its file here (On This Mac is above), nor in the Finder kept apart. Its place is
    /// kept while it isn't there, so its coming moves no row under the pointer. The button is Play
    /// All's, until the owner draws it.
    @ViewBuilder
    private func playAsUsual(_ streams: StreamsAnswer) -> some View {
        if !apart, hereNow == nil, let usual = model.usualWay, !streams.ways.isEmpty {
            ZStack(alignment: .leading) {
                Color.clear.frame(width: 1, height: 32)
                playButton(
                    UsualWay.choose(
                        in: allWays ?? streams, like: usual, allAnswered: allWays != nil,
                        who: { stream in
                            let known = stream.kind != "torrent" || askedWho.contains(stream.infoHash ?? "")
                            return known ? model.whoHas(stream) : .asking
                        }))
            }
        }
    }

    @ViewBuilder
    private func playButton(_ choice: UsualWay.Choice) -> some View {
        if case .play(let way) = choice {
            Button { play(way) } label: {
                Label(UsualWay.label(way), systemImage: "play.fill")
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(.white.opacity(0.14), in: Capsule())
                    .overlay { Capsule().strokeBorder(.white.opacity(0.4)) }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(
                "Play it now from \(way.addon), in the quality you last chose"
                    + (way.stream.sizeLabel.map { " (\($0))" } ?? ""))
        }
    }

    @ViewBuilder
    private func chips(
        _ title: String, _ names: [String], open: @escaping (String) -> (() -> Void)? = { _ in nil }
    ) -> some View {
        if !names.isEmpty {
            part(title) {
                HStack(spacing: 10) {
                    ForEach(names.prefix(6), id: \.self) { name in
                        let chip = Text(name)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.12), in: Capsule())
                        if let open = open(name) {
                            Button(action: open) { chip.contentShape(Capsule()) }
                                .buttonStyle(.plain)
                                .help("\(name) in \(film.anime == true ? "Anime" : isSeries ? "Series" : "Movie") Finder")
                        } else {
                            chip
                        }
                    }
                }
            }
        }
    }

    /// Who has a way to play: for a torrent, a person and its seeders, as its trackers said
    /// when the page was shown (the owner, 2026-11-12, after Stremio's: "Replace a manual
    /// count, to an automatic person detector"); while its film plays or is being
    /// downloaded, the larger of that and who the engine knows of, and under it how many
    /// really answered ("none answered" in orange: those listed have gone, or can't be
    /// reached). A spinner while the trackers are asked; a dash when none answered, and for
    /// anything that isn't a torrent.
    @ViewBuilder
    private func swarm(of stream: MediaStream) -> some View {
        if stream.kind != "torrent" {
            Text("–").foregroundStyle(.secondary)
        } else if let seeds = model.seeds(of: stream) {
            VStack(alignment: .leading, spacing: 1) {
                Label {
                    Text("\(seeds)").monospacedDigit()
                } icon: {
                    Image(systemName: "person.fill")
                }
                .labelStyle(.titleAndIcon)
                if let answered = model.answered(of: stream) {
                    Text(Sharers.answered(answered)).font(.caption).monospacedDigit().lineLimit(1)
                        .foregroundStyle(answered == 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                }
            }
            .help(
                "Seeders: people who have the whole film, as its trackers say (the servers "
                    + "that keep lists of who has a torrent), asked when this page was shown. "
                    + "Nothing is fetched to ask. Many listed have gone, or can't be reached: "
                    + "while it plays, Answered says how many really answered this Mac.")
        } else if model.isAskingWhoHas(stream) {
            ProgressView().controlSize(.small)
        } else {
            Text("–").foregroundStyle(.secondary)
                .help("None of its trackers said who has it")
        }
    }

    private func part(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }
}

/// An episode on this Mac, on its series' page: "Downloaded" in the accent colour.
struct DownloadedCapsule: View {
    var body: some View {
        Label("Downloaded", systemImage: "arrow.down.circle.fill")
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.accentColor, in: Capsule())
            .help("It's in your Movies folder: choose it, then Play under On This Mac")
            .accessibilityLabel("Downloaded")
    }
}

/// The tick with how far a film or an episode begun got, "✓ 56%" (2026-11-09, as the tablet
/// has it since 2026-11-07; the owner there: "Green check is done, orange check if partially
/// watched"), black on orange in every look, as the watched check is always green: on a
/// series' list of episodes and a movie's page only, never on a card (`AppModel.howFar`).
struct PartTick: View {
    let progress: Double

    var body: some View {
        let percent = min(max(Int(progress * 100), 1), 99)
        HStack(spacing: 2) {
            Image(systemName: "checkmark").font(.caption.weight(.heavy))
            Text("\(percent)%").font(.caption.weight(.bold)).monospacedDigit()
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.orange, in: Capsule())
        .help("Watched \(percent)% of it")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Watched \(percent)%")
    }
}

/// Videos → 18+ (2026-10-17): the video files in the Movies folder's 18+ folder, what's
/// downloaded from the Finder for adults and the URL page, which Videos → Movies/Series
/// leaves out; with those downloads still under way at its top (they're not listed in
/// Downloads). Double-click plays one in the film player, with nothing remembered of what's
/// played there. Nothing here is changed. Until 2026-11-05 this page was Videos → Movies
/// too, every video file in the Movies folder; that's Videos → Movies/Series
/// (`MoviesSeriesView`) since, and its half of this page went on 2026-11-16.
struct MoviesView: View {
    /// False while another page is showing (`PageHost`): the folder isn't looked at then.
    var isActive = true
    @Environment(AppModel.self) private var model
    @State private var files: [VideoFiles.File] = []
    @State private var looked = false
    /// Its folder is on a disk that isn't connected.
    @State private var away = false
    /// Goes up when the app comes back to the front: the Finder may have changed the folder.
    @State private var backInFront = 0

    var body: some View {
        let count = files.count
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("18+").font(.title2.weight(.semibold)).heading()
                        Text(count == 1 ? "1 file" : "\(count.formatted()) files")
                            .foregroundStyle(.secondary)
                    }
                    Text(
                        "What's in the 18+ folder in your Movies folder: downloads from the Porn Finder "
                            + "and the URL page. Double-click one to play it: nothing of it is remembered.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            FilmKeeps(adult: true)
            if count == 0 {
                Text(
                    !looked ? "Looking…"
                        : away ? KeptShelf.away(model.moviesFolder, named: "Movies")
                            : "Nothing has been downloaded to the 18+ folder yet.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(40)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(files) { VideoFileRow(file: $0, remembering: false) }
                    .scrollContentBackground(Theme.current.listBackground)
            }
        }
        // Looked at again whenever a film or a video has just been kept or binned, each
        // time the page is shown, and when the app comes back to the front (the owner,
        // 2026-10-17: "I went into Finder to delete a movie but it still shows in movies").
        .task(id: "\(model.keptArrived) \(model.moviesFolder?.path ?? "") \(isActive) \(backInFront)") {
            if isActive { await look() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if isActive { backInFront += 1 }
        }
    }

    /// Off the main thread: a big folder takes a moment to walk.
    private func look() async {
        let movies = model.moviesFolder
        (files, away) = await Task.detached {
            guard let movies else { return ([], false) }
            return (VideoFiles.inside(VideoFiles.adultFolder(in: movies)), KeptShelf.onDiskAway(movies))
        }.value
        looked = true
    }
}

/// Videos → Movies/Series (the owner, 2026-11-05: "add the changes that were made to Bear
/// Media II last night, involving sorting movies/series in downloaded"): what's in the
/// Movies folder as Bear Media II's Downloaded page shows a tablet's (2026-11-04: "Movies
/// first, then Series"): a poster card a film, which plays it; then a card a series,
/// which opens its page, the Finder's own, where the episodes on this Mac are marked
/// Downloaded; then Anime the same way. Which title each card is comes from its page when
/// it was downloaded, or is found once by its name (`KeptTitles`); a series not found is
/// opened as a list of its files. The videos folder and the 18+ folder have pages of
/// their own. Nothing here is changed but by a right-click: Move To, Move to Trash….
struct MoviesSeriesView: View {
    /// False while another page is showing (`PageHost`): the folder isn't looked at then.
    var isActive = true
    @Environment(AppModel.self) private var model
    /// Goes up when the app comes back to the front: the Finder may have changed the folder.
    @State private var backInFront = 0

    var body: some View {
        // In a child's profile kept to some ratings, only what they allow (2026-12-24); nothing here is
        // moved or deleted by it, and the next profile sees everything.
        let every = model.keptShelf
        let decide = model.ratingDecision
        let (shelf, shelfLeft, shelfWaiting) = decide.map(every.sifted) ?? (every, 0, false)
        let (devices, devicesLeft, devicesWaiting) =
            decide.map { DeviceFilms.sifted(model.deviceFilms.waiting, $0) } ?? (model.deviceFilms.waiting, 0, false)
        let titles = decide == nil ? [] : every.all.map(\.item) + model.deviceFilms.waiting.flatMap { $0.films.map(\.film.card) }
        // A series' page opens over the shelf (`OverPages`), which stays scrolled where it
        // was; an episode's ✕ comes back to the series' page there.
        shelfPage(
            shelf, devices: devices, left: shelfLeft + devicesLeft, waiting: shelfWaiting || devicesWaiting,
            trouble: model.ratingsTrouble(of: titles.compactMap { $0 }))
        .task(id: model.askingRatings(titles)) { model.lookAtRatings(of: titles) }
        // Looked at again whenever a film has just been kept, moved or binned, each time
        // the page is shown, and when the app comes back to the front (a film deleted in
        // the Finder mustn't stay listed: the owner, 2026-10-17).
        .task(id: "\(model.keptArrived) \(model.moviesFolder?.path ?? "") \(isActive) \(backInFront)") {
            if isActive {
                await model.lookAtKeptFilms()
                await model.lookAtDeviceFilms()
            }
        }
        // One that stops arriving says nothing: looked at again each minute while any is (2026-12-29).
        .task(id: isActive && model.deviceFilms.isAwaited) {
            while isActive, model.deviceFilms.isAwaited, (try? await Task.sleep(for: .seconds(60))) != nil {
                await model.lookAtDeviceFilms()
            }
        }
        // While it shows, a device's sync has its films looked at again (Get It's progress).
        .onChange(of: isActive, initial: true) { model.deviceFilmsShown = isActive }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if isActive { backInFront += 1 }
        }
        .task {
            // For checking the player without a click: MUSICORG_FILM=<file> plays it once,
            // silently; MUSICORG_FILM=torrent:<info-hash>:<file number> plays that torrent.
            if let what = ProcessInfo.processInfo.environment["MUSICORG_FILM"], !model.film.isOpen {
                model.film.volume = 0
                let parts = what.split(separator: ":").map(String.init)
                if parts.count == 3, parts[0] == "torrent" {
                    let said = #"{"kind":"torrent","info_hash":"\#(parts[1])","file_index":\#(parts[2]),"trackers":[]}"#
                    let decoder = JSONDecoder()
                    decoder.keyDecodingStrategy = .convertFromSnakeCase
                    if let stream = try? decoder.decode(MediaStream.self, from: Data(said.utf8)) {
                        model.play(stream, title: "Check")
                    }
                } else {
                    let url = URL(fileURLWithPath: what)
                    model.playFilm(url, title: url.deletingPathExtension().lastPathComponent)
                }
            }
        }
    }

    @ViewBuilder
    private func shelfPage(
        _ shelf: KeptShelf, devices: [(kind: String, films: [DeviceFilms.Waiting])], left: Int, waiting: Bool,
        trouble: String?
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Movies/Series").font(.title2.weight(.semibold)).heading()
                        Text(Self.counted(shelf, free: model.moviesFree)).foregroundStyle(.secondary)
                    }
                    Text(
                        "What's in your Movies folder. A movie plays when it's clicked; a series opens "
                            + "its page, where the episodes on this Mac are marked Downloaded.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                // Any file at all, so not in a profile kept to some ratings (2026-12-24).
                if model.profiles.current.ratingsKept == nil {
                    Button("Open File…", systemImage: "folder") { openFile() }
                        .help("Play a video file from anywhere on this Mac")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            if shelf.isEmpty && devices.isEmpty {
                // Why there's nothing though there is some: a child's ratings (2026-12-24).
                let why = Sifted<KeptShelf.Card>(shown: [], left: left, waiting: waiting)
                    .emptyNote(needsKey: model.titleRules(language: OriginalLanguage.all).needsKey, trouble: trouble)
                Text(
                    !model.keptShelfLooked ? "Looking…"
                        : why
                            ?? (model.moviesOnDiskAway
                                ? KeptShelf.away(model.moviesFolder, named: "Movies")
                                : "There are no movies or series in your Movies folder yet. Download one from "
                                    + "its page in Movie Finder or Series Finder, and it shows up here.")
                )
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    // Lazy: a grid further down isn't made until it's scrolled to.
                    LazyVStack(alignment: .leading, spacing: 8) {
                        cards("Movies", shelf.movies)
                        cards("Series", shelf.series)
                        cards("Anime", shelf.anime)
                        onDevices(devices)
                        if waiting {
                            ProgressView().controlSize(.small).padding(.horizontal, 20)
                        } else if let more = ChildsProfile.leftOut(left) {
                            Text(more).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 20)
                        }
                    }
                    .padding(.vertical, 14)
                }
                .keepsItsPlace()
            }
        }
    }

    /// The films downloaded on paired devices that aren't on this Mac (the owner, 2026-11-10:
    /// "when a movie is downloaded on any of the devices. On bear media mac. it offers the
    /// ability to download from that device"), by the kind of device. The layout is mine,
    /// made of the page's own pieces, until the owner draws it.
    @ViewBuilder
    private func onDevices(_ groups: [(kind: String, films: [DeviceFilms.Waiting])]) -> some View {
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("On Your Devices").font(.title3.weight(.semibold)).heading()
                Text(
                    "Downloaded on a device and not on this Mac yet. Choose Get It, and the device "
                        + "sends it here the next time the app is open on it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            ForEach(groups, id: \.kind) { group in
                Text("On your \(group.kind)")
                    .font(.headline)
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                // Lined up by their pictures: what's under one is one line or three.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 22, alignment: .top)], spacing: 22) {
                    ForEach(group.films) { DeviceFilmCard(waiting: $0) }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
            }
        }
    }

    /// "12 movies · 2 series · 212 GB, 340 GB free" (the room: 2026-12-23).
    private static func counted(_ shelf: KeptShelf, free: Int64?) -> String {
        func many(_ count: Int, _ one: String, _ more: String) -> String? {
            count == 0 ? nil : "\(count) \(count == 1 ? one : more)"
        }
        let parts = [
            many(shelf.movies.count, "movie", "movies"), many(shelf.series.count, "series", "series"),
            many(shelf.anime.count, "anime", "anime"),
        ]
        var room: String?
        if !shelf.all.isEmpty {
            let used = ByteCountFormatter.string(fromByteCount: shelf.bytes, countStyle: .file)
            room = free.map { "\(used), \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) free" } ?? used
        }
        return (parts + [room]).compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private func cards(_ title: String, _ cards: [KeptShelf.Card]) -> some View {
        if !cards.isEmpty {
            Text(title).font(.title3.weight(.semibold)).heading().padding(.horizontal, 20)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 22)], spacing: 22) {
                ForEach(cards) { card in
                    Button { open(card) } label: { KeptCard(card: card) }
                        .buttonStyle(.plain)
                        .help(card.isShow ? "Open its page" : "Play it")
                        .contextMenu { menu(card) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
        }
    }

    private func open(_ card: KeptShelf.Card) {
        if card.isShow {
            openPage(card)
        } else if let file = card.files.first {
            model.playKept(file, of: card)
        }
    }

    /// A series' page over the shelf: its plugin's, or a list of its files when no plugin
    /// knows it.
    private func openPage(_ card: KeptShelf.Card) {
        if let item = card.item {
            model.openOver(.title(item, fromShelf: true), on: .movies)
        } else {
            model.openOver(.keptFolder(card.key), on: .movies)
        }
    }

    @ViewBuilder
    private func menu(_ card: KeptShelf.Card) -> some View {
        // A child's profile kept to some ratings neither moves nor deletes what's here (2026-12-24).
        let rated = model.profiles.current.ratingsKept != nil
        let moving = !card.isShow && card.files.contains { model.movingFiles.contains($0.file.url.path) }
        if card.isShow {
            Button("Open") { openPage(card) }
        } else if let file = card.files.first {
            Button("Play") { model.playKept(file, of: card) }
            if let item = card.item {
                Button("Open Its Page") { model.open(item) }
            }
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(card.files.map(\.file.url)) }
        if !card.isShow, let file = card.files.first {
            Divider()
            if FilmConversion.isUnderWay(model.conversionNotes[file.file.url.path]) {
                Button("Stop Converting") { model.stopConverting(file.file.url) }
            } else {
                Button("Convert for Phones and Tablets") { model.convertFilm(file.file.url) }.disabled(moving)
            }
            // Into another of the folders kept films are in, should one have gone in the
            // wrong one (the owner, 2026-10-17). 18+ isn't offered in a child's profile.
            if !rated {
                Menu("Move To") {
                    let now = Set(card.files.map {
                        KeptPlace.of($0.file.url, movies: model.moviesFolder, videos: model.videosFolder)
                    })
                    ForEach(KeptPlace.offered(isChild: model.profiles.current.isChild)) { place in
                        Button(place.name) { model.moveMedia(card.files.map(\.file), to: place) }
                            .disabled(now == [place])  // all of them there already
                    }
                }
                .disabled(moving)
            }
        }
        if !rated {
            Divider()
            // Its files themselves, to the Trash, once the owner says yes.
            Button("Move to Trash…", role: .destructive) { model.trashingCard = card }.disabled(moving)
            if card.isShow {
                // Only the ones watched (2026-12-23): worked out on the click.
                Button("Move Watched Episodes to Trash…", role: .destructive) { model.askTrashWatched(card) }
            }
        }
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie, .video, .audiovisualContent]
        panel.allowsOtherFileTypes = true
        if panel.runModal() == .OK, let url = panel.url { model.playFile(url) }
    }
}

/// One card of Videos → Movies/Series: its poster (the plugin's, when its title is known),
/// its name, and under it a film's size or how many episodes of a series are here.
struct KeptCard: View {
    let card: KeptShelf.Card
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 2) {
            let item =
                card.item
                ?? MediaItem(
                    id: "", type: card.type, name: card.name, poster: nil, posterShape: "poster",
                    year: card.year, rating: nil, genres: [])
            MediaCard(item: item, marks: model.marks(of: item))
            let note = card.files.first.flatMap { model.conversionNotes[$0.file.url.path] }
            // (Why it couldn't be converted is a sentence: it was cut off after its first words.)
            Text(note ?? card.line)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(note == nil ? 1 : 3)
                .monospacedDigit()
                .help(note ?? "")
        }
    }
}

/// A film downloaded on a paired device that isn't on this Mac (2026-11-10): Get It has the
/// device send it at its next sync, while the app is open on it; then how much has arrived.
struct DeviceFilmCard: View {
    let waiting: DeviceFilms.Waiting
    @Environment(AppModel.self) private var model
    @State private var asking = false

    var body: some View {
        let film = waiting.film
        VStack(spacing: 4) {
            MediaCard(item: film.card, marks: model.marks(of: film.card))
            Text(ByteCountFormatter.string(fromByteCount: film.size, countStyle: .file))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            switch film.standing {
            case .arriving(let part):
                ProgressView(value: part).levelTint()
                    .frame(width: 120)
                Text("Arriving \(DeviceFilms.Film.percent(part))")
                    .font(.caption)
                    .monospacedDigit()
            case .waiting(let part):
                Text((part.map { "\(DeviceFilms.Film.percent($0)) here. " } ?? "") + "Waiting for your \(waiting.kind)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .help(
                        "\(part == nil ? "It" : "The rest of it") comes over the next time the app is open on your "
                            + "\(waiting.kind), on the same network as this Mac."
                            + (film.wanted ? " Right-click to stop waiting for it." : ""))
                    .contextMenu {
                        if film.wanted {
                            Button("Don't Get It") { Task { await model.getFromDevice(waiting, wanted: false) } }
                        }
                    }
            case .offered:
                Button("Get It") {
                    asking = true
                    Task {
                        await model.getFromDevice(waiting)
                        asking = false
                    }
                }
                .controlSize(.small)
                .disabled(asking)
                .help("Have your \(waiting.kind) send it to this Mac's Movies folder")
            }
        }
    }
}

/// A series in the Movies folder whose plugin title isn't known (none of the plugins has
/// one of its name): its files, as a list, to play.
struct KeptFolderView: View {
    let card: KeptShelf.Card
    var backHelp = "Back to Movies/Series"
    let back: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                BackButton(help: backHelp, action: back)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(card.name).font(.title2.weight(.semibold)).heading()
                    Text(card.line).foregroundStyle(.secondary)
                }
                let (why, asksAgain) = model.whyFilesOnly(card)
                HStack(spacing: 12) {
                    Text((card.item == nil ? why : "Its page has been found.") + " Here are its files: double-click one to play it.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if let item = card.item {
                        Button("Open Its Page") {
                            back()
                            model.openOver(.title(item, apart: false, fromShelf: true))
                        }
                    } else if asksAgain {
                        Button("Try Again") { model.lookForKeptAgain() }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            List(card.files.map(\.file)) { VideoFileRow(file: $0) }
                .scrollContentBackground(Theme.current.listBackground)
        }
    }
}

/// Videos → Watchlist (the owner, 2026-10-14): To Watch, the movies and series put on the
/// Watchlist from their pages that haven't been watched yet, with a series caught up with
/// that has a new episode; and Watched (both by the owner's rule of 2026-10-15). A click
/// opens one's page over this one (Back comes back here, scrolled where it was: 2026-11-11);
/// a right-click takes it off the list, or marks a movie.
struct WatchlistView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("watchlistShows") private var shows = "towatch"
    /// The search box and the genre menu (`WatchlistFilter`, 2026-12-23): kept while the page is,
    /// never saved.
    @State private var filter = WatchlistFilter()

    var body: some View {
        let _ = Bench.body("row")
        let watched = shows == "watched"
        // To Watch: what's on the Watchlist and not watched yet, and a series caught up
        // with that has a new episode. Watched: a movie played to nine tenths, a series
        // whose latest episode has been (the owner, 2026-10-15). Never a title with a thumbs
        // down (2026-11-17): it's still on the list, but not shown here.
        let allMovies = model.watchlistPage("movie", watched: watched)
        let everySeries = model.watchlistPage("series", watched: watched)
        // Narrowed by the box and the genre, once for the page (never in a card).
        let genres = WatchlistFilter.genres(of: allMovies + everySeries)
        let movies = filter.kept(allMovies, offered: genres)
        let allSeries = filter.kept(everySeries, offered: genres)
        let (anime, series) = (allSeries.filter { $0.anime == true }, allSeries.filter { $0.anime != true })
        let narrowed = movies.isEmpty && allSeries.isEmpty && !(allMovies.isEmpty && everySeries.isEmpty)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Watchlist").font(.title2.weight(.semibold)).heading()
                Picker("Show", selection: $shows) {
                    Text("To Watch").tag("towatch")
                    Text("Watched").tag("watched")
                }
                .pickerStyle(.segmented).goldSegments()
                .labelsHidden()
                .fixedSize()
                Spacer()
                if model.readingSeries {
                    ProgressView().controlSize(.small)
                        .help("Looking for new episodes of your series")
                }
                if !genres.isEmpty {
                    Picker(
                        "Genre",
                        selection: Binding(
                            get: { filter.genreChosen(among: genres) }, set: { filter.genre = $0 })
                    ) {
                        Text("Every Genre").tag("")
                        ForEach(genres, id: \.word) { Text($0.name).tag($0.word) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                WatchlistSearchField(words: $filter.words)
                    .frame(minWidth: 160, idealWidth: 240, maxWidth: 300)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            if narrowed {
                Text("Nothing here matches. Empty the search box, or choose Every Genre.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(40)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if movies.isEmpty, allSeries.isEmpty {
                Text(
                    watched
                        ? "Nothing watched yet. A movie you've watched nine tenths of, or a series whose "
                            + "latest episode you've watched, shows up here, and has a green check on its "
                            + "picture in every list."
                        : "Nothing to watch on your Watchlist. Open a movie or a series (Movie Finder, "
                            + "Series Finder) and click Add to Watchlist on its page. A series you've "
                            + "caught up with comes back here when a new episode is out.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(40)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    // Lazy: a grid further down isn't made until it's scrolled to.
                    LazyVStack(alignment: .leading, spacing: 8) {
                        cards("Movies", movies)
                        cards("Series", series)
                        cards("Anime", anime)
                    }
                    .padding(.vertical, 14)
                }
                .keepsItsPlace()
            }
        }
        // Whether a series has a new episode, or its latest has been watched, goes by its
        // episodes: read again when they're six hours old.
        .task { await model.readSeries(model.ownSeries) }
    }

    @ViewBuilder
    private func cards(_ title: String, _ items: [MediaItem]) -> some View {
        if !items.isEmpty {
            Text(title).font(.title3.weight(.semibold)).heading().padding(.horizontal, 20)
            // What the cards show over their pictures, worked out here once for all of them
            // (2026-11-14): the green check and NEW EPISODE asked for by each card made every
            // card on the page wait on everything the model holds.
            let marks = Dictionary(items.map { ($0.id, model.marks(of: $0)) }, uniquingKeysWith: { was, _ in was })
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 22)], spacing: 22) {
                ForEach(items) { item in
                    let mark = marks[item.id] ?? CardMarks()
                    Button { model.openFromWatchlist(item) } label: {
                        MediaCard(item: item, marks: mark)
                            .overlay(alignment: .top) {
                                if mark.newEpisode {
                                    Text("NEW EPISODE")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.accentColor, in: Capsule())
                                        .padding(.top, 8)
                                        .help("A new episode is out since you caught up")
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { WatchlistMenuItems(item: item, model: model) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
        }
    }
}

/// The Watchlist's search box (2026-12-23): it narrows the page by name as it's typed. What's typed
/// is the box's own, and goes to the page a moment after the last letter (at once when it's emptied),
/// so a quick typist's letters never wait behind the page's cards.
private struct WatchlistSearchField: View {
    @Binding var words: String
    @State private var typed = ""

    var body: some View {
        TextField("Search your Watchlist", text: $typed)
            .textFieldStyle(.roundedBorder)
            .onAppear { typed = words }
            .task(id: typed) {
                if !typed.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
                guard !Task.isCancelled, words != typed else { return }
                words = typed
            }
    }
}

/// The Watchlist's own right-click menu for a title, as it opens: a view of its own, so its
/// words are worked out when the menu is opened and not with every card on the page
/// (2026-11-14, as the iPad's `CardMenuItems` since 2026-11-13). The model is handed over: a
/// menu doesn't always have the window's environment.
private struct WatchlistMenuItems: View {
    let item: MediaItem
    let model: AppModel

    var body: some View {
        let _ = Bench.body("menu")
        Button("Open Its Page") { model.open(item) }
        if model.watchlist.contains(item) {
            Button("Remove From Watchlist") { model.toggleWatchlist(item) }
        } else {
            Button("Add to Watchlist") { model.toggleWatchlist(item) }
        }
        // A thumbs down (2026-11-17): it stays on the Watchlist, and a series never says it has a
        // new episode.
        Button(model.thumbsDown.contains(item) ? "Take the Thumbs Down Off" : "Thumbs Down") {
            model.toggleThumbsDown(item)
        }
        // A movie by the owner's word; a series, every episode of it that's out (2026-11-11;
        // each one can still be marked on its page).
        let seen = model.isWatched(item.id)
        Button(seen ? "Mark as Not Watched" : "Mark as Watched") {
            if item.type == "series" {
                model.markSeriesWatched(item, !seen)
            } else {
                model.markWatched([item.id], !seen, of: item)
            }
        }
        .disabled(model.markingSeries.contains(item.id))
    }
}

/// Mark Season 2 as Watched, or as Not Watched, in an episode's menu (2026-12-25): every episode of
/// its season that's out (`MediaDetails.marking`). A view of its own, so which those are is worked out when the menu opens, not with every row.
private struct SeasonMark: View {
    let details: MediaDetails
    let season: Int
    let model: AppModel
    let mark: ([String], Bool) -> Void

    var body: some View {
        if let marking = details.marking(season: season, finished: model.finished) {
            Button(marking.words) { mark(marking.ids, marking.watched) }
        }
    }
}

/// Download Season's question (2026-11-06): the season, its episodes still to download, the
/// ways to play the first of them, and the qualities to choose from.
private struct SeasonAsk {
    let season: Int
    let episodes: [MediaDetails.Video]
    let first: String
    let ways: StreamsAnswer
    let choices: [StreamsAnswer.Way]
    /// Play All's question, not Download Season's.
    var play = false
}
