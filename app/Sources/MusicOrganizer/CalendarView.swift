import MusicOrganizerKit
import SwiftUI

/// Videos → Calendar, as the owner drew it (2026-10-15): the year over the month's name,
/// the months either side to go to, the days of the week from Monday, and the month's
/// days, today ringed. On each day: the episodes of the owner's series that come out
/// then (a series that's hearted, on the Watchlist, or been watched), and the videos the
/// channels they follow put up (asked for 2026-10-12: "It takes information from ❤️
/// items, or followed, and shows when the next episode comes out, or ... your favourite
/// channel uploads"). A click opens an episode on its series' page, or plays a video.
struct CalendarView: View {
    @Environment(AppModel.self) private var model
    @State private var month = MonthGrid(containing: Date())
    /// When `month` was last carried on with the day (`MonthGrid.carriedOn`).
    @State private var monthAt = Date()
    /// Every episode of the owner's series, by day: laid out again when more are read.
    @State private var episodes: [String: [CalendarEntry]] = [:]
    /// "watchlisted" (the owner's series and channels, as before) or "general" (2026-11-05:
    /// everything coming out, from TMDB, with the computer's key).
    @AppStorage("calendarShows") private var shows = "watchlisted"
    /// TMDB's releases, by month ("2026-11"), and why a month's couldn't be had.
    @State private var releases: [String: [TMDBRelease]] = [:]
    @State private var releasesProblem: String?
    /// When each month's were read: asked again after a day (2026-12-23; they were kept for good).
    @State private var releasesAt: [String: Date] = [:]
    /// The Watchlist's films' first days in Australia, by id (2026-12-23), and the day they were
    /// asked on, with which films: asked once a day, and for a film put on the Watchlist since.
    @State private var filmDays: [String: ReleaseDays] = [:]
    @State private var filmDaysOn = ""
    @State private var filmDaysAsked: Set<String> = []
    /// A release clicked, whose page is being found; another clicked meanwhile takes its place. Until
    /// 2026-12-27 nothing showed it, and two clicked opened both.
    @State private var opening: Task<Void, Never>?

    private var general: Bool { shows == "general" && model.tmdbHasKey }
    private var monthKey: String { String(format: "%04d-%02d", month.year, month.month) }

    var body: some View {
        let uploads = general ? [:] : CalendarEntry.byDay(CalendarEntry.uploads(model.calendarUploads))
        let today = model.dayNow  // moved on when the day changes (2026-12-23)
        let films = general ? [:] : watchlistFilmDays
        let shown = general ? generalDays : episodes
        let titles = ratedTitles
        VStack(spacing: 0) {
            if model.tmdbHasKey {
                Picker("Show", selection: $shows) {
                    Text("Watchlisted").tag("watchlisted")
                    Text("General").tag("general")
                }
                .pickerStyle(.segmented).goldSegments()
                .labelsHidden()
                .fixedSize()
                .padding(.top, 12)
                .help("Watchlisted: your series and channels, and the days your Watchlist's films are in Australian cinemas and at home. General: every film coming out in Australia, and new series, from TMDB.")
            }
            header
            if general, let releasesProblem {
                Text(releasesProblem).foregroundStyle(.secondary).padding(.bottom, 10)
            } else if general, shown.isEmpty, let found = releases[monthKey] {
                Text(noRelease(of: found.map(\.item))).foregroundStyle(.secondary).padding(.bottom, 10)
            } else if !general, model.calendarSeries.isEmpty, model.followedChannels.isEmpty, films.isEmpty {
                Text(
                    "Give a series a heart, put one on your Watchlist, or follow a channel, and its new "
                        + "episodes and videos show here on the day they come out.")
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 10)
            } else if !general, let unread = CalendarEntry.unread(
                series: model.seriesUnasked && !model.readingSeries,
                videos: model.uploadsUnasked && !model.readingUploads)
            {
                Text(unread).foregroundStyle(.secondary).padding(.bottom, 10)
            }
            HStack(spacing: 1) {
                ForEach(MonthGrid.weekdays, id: \.self) { name in
                    Text(name)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 14)
                }
            }
            .padding(.bottom, 10)
            VStack(spacing: 1) {
                ForEach(Array(month.weeks.enumerated()), id: \.offset) { _, week in
                    HStack(spacing: 1) {
                        ForEach(0..<7, id: \.self) { column in
                            let number = week[column]
                            let day = number.map(month.day)
                            DayCell(
                                number: number, isToday: day == today,
                                entries: day.map { (shown[$0] ?? []) + (films[$0] ?? []) + (uploads[$0] ?? []) } ?? [],
                                open: open)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        // Laid out again when episodes are read, and when a series is given a thumbs down or has it
        // taken off (2026-11-17): it isn't on the calendar while it has one.
        .task(id: "\(model.seriesRead)|\(model.thumbsDown.ids.count)") { await layOut() }
        .task(id: "\(monthKey)|\(general)|\(model.dayNow)") { if general { await readReleases() } }
        .task(id: model.askingRatings(titles)) { model.lookAtRatings(of: titles) }
        .task(id: "\(general)|\(model.dayNow)|\(model.tmdbHasKey)|\(model.watchlist.items.count)") {
            if !general, model.tmdbHasKey { await readFilmDays() }
        }
        // The day has changed (or the page is shown again after one has): the month that was today's
        // goes with it.
        .onChange(of: model.dayNow) { carryOn() }
        .onAppear { carryOn() }
        // ⌘R, and the internet back after a month couldn't be had: asked again.
        .onChange(of: model.calendarRefresh) { if general { Task { await readReleases(again: true) } } }
        .onChange(of: model.internetBack) {
            if general, releasesProblem != nil { Task { await readReleases(again: true) } }
            // The days of the Watchlist's films that couldn't be had: only those are asked for.
            if !general, model.tmdbHasKey { Task { await readFilmDays() } }
            // The series and channels that couldn't be asked: the app reads only what's due by itself then.
            Task {
                try? await Task.sleep(for: .seconds(1))  // that reading has begun by now, and is waited for
                await readEpisodes()
                await model.readUploads()
            }
        }
        .task { await readEpisodes() }
        .task(id: model.followedChannels.map(\.channelId)) { await model.readUploads() }
    }

    /// The episodes of every series here not read since the app opened.
    private func readEpisodes() async {
        // Not while Home's reading of them is under way: it isn't joined, and those it leaves
        // out would be missing here for hours (2026-12-24).
        while model.readingSeries, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(500)) }
        guard !Task.isCancelled else { return }
        await model.readSeries(model.ownSeries, episodes: true)
    }

    /// The year over the month's name, with the months either side, as drawn.
    private var header: some View {
        HStack {
            Button {
                month = month.moved(by: -1)
            } label: {
                Label(month.moved(by: -1).shortName, systemImage: "chevron.left")
            }
            .help("The month before")
            Spacer()
            VStack(spacing: 2) {
                Text(String(month.year)).font(.title3).foregroundStyle(.secondary)
                Text(month.name).font(.system(size: 30, weight: .medium)).heading()
                    .foregroundStyle(.primary)
            }
            .onTapGesture(count: 2) { month = MonthGrid(containing: Date()) }
            .help("Double-click for this month")
            Spacer()
            if opening != nil || model.readingSeries || model.readingUploads
                || (general && releases[monthKey] == nil && releasesProblem == nil)
            {
                ProgressView().controlSize(.small)
                    .help(opening != nil ? "Finding its page" : "Looking at your series and channels")
            }
            Button {
                month = month.moved(by: 1)
            } label: {
                HStack(spacing: 6) {
                    Text(month.moved(by: 1).shortName)
                    Image(systemName: "chevron.right")
                }
            }
            .help("The month after")
        }
        .buttonStyle(.plain)
        .font(.title3)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 18)
    }

    /// Every episode put on its day, away from the screen's own work: with hundreds of
    /// series it was over a second the window couldn't answer (2026-10-17).
    private func layOut() async {
        let wanted = model.calendarSeries.map { ($0, model.seriesEpisodes[$0.id] ?? []) }
        let laid = await Task.detached(priority: .userInitiated) {
            CalendarEntry.byDay(wanted.flatMap { CalendarEntry.episodes(of: $0.0, $0.1) })
        }.value
        guard !Task.isCancelled else { return }
        episodes = laid
    }

    /// The month's releases from TMDB, each on its day; in a child's profile kept to some
    /// ratings, only those rated so.
    private var generalDays: [String: [CalendarEntry]] {
        let rules = model.titleRules(language: OriginalLanguage.all)
        let found = (releases[monthKey] ?? []).filter { model.titles.shows($0.item, rules, languageToo: false) }
        return CalendarEntry.byDay(CalendarEntry.releases(found))
    }

    /// Why a month that has been read shows nothing on General.
    private func noRelease(of found: [MediaItem]) -> String {
        let rules = model.titleRules(language: OriginalLanguage.all)
        return rules.noRelease(
            any: !found.isEmpty, waiting: model.titles.isWaiting(found, rules, languageToo: false),
            trouble: model.titles.trouble(of: found, rules, languageToo: false))
    }

    /// The Watchlist's films on their first days in Australian cinemas and at home (2026-12-23),
    /// with a TMDB key only; none with a thumbs down; in a child's profile kept to some ratings,
    /// only those rated so, as on General.
    private var watchlistFilmDays: [String: [CalendarEntry]] {
        guard model.tmdbHasKey, !filmDays.isEmpty else { return [:] }
        let rules = model.titleRules(language: OriginalLanguage.all)
        let films = model.watchlist.items.filter {
            $0.type == "movie" && filmDays[$0.id] != nil && !model.thumbsDown.ids.contains($0.id)
                && model.titles.shows($0, rules, languageToo: false)
        }
        return CalendarEntry.byDay(CalendarEntry.filmDays(films, days: filmDays))
    }

    /// The titles shown by their ratings, in a child's profile kept to some: a month's releases, or the
    /// Watchlist's films with a day. Looked up as either changes, a rating ticked later or a key added
    /// too: until 2026-12-25 only once the page had read something, so allowed films were left out.
    private var ratedTitles: [MediaItem] {
        general ? (releases[monthKey] ?? []).map(\.item) : model.watchlist.items.filter { filmDays[$0.id] != nil }
    }

    /// Asks TMDB, through the engine, for the days of the Watchlist's films of this year and next
    /// (and those with no year) that haven't been asked about today. An engine from before says
    /// nothing of days, and nothing is shown; a question that fails is asked again the next time the
    /// page is shown or the Watchlist changes.
    private func readFilmDays() async {
        let today = model.dayNow
        if filmDaysOn != today { (filmDaysOn, filmDaysAsked) = (today, []) }
        let wanted = ReleaseDays.wanted(model.watchlist.items).filter { !filmDaysAsked.contains($0.id) }
        guard !wanted.isEmpty else { return }
        for part in stride(from: 0, to: wanted.count, by: 200).map({ Array(wanted[$0..<min($0 + 200, wanted.count)]) }) {
            guard
                let said = try? await model.ask(
                    "tmdb.facts", ["titles": part.map { ["id": $0.id, "type": $0.type] }, "want": ["days"]],
                    as: ReleaseDays.Answer.self)
            else { return }
            guard !Task.isCancelled, filmDaysOn == today else { return }
            // A film TMDB couldn't be asked about just now comes back with no `days` (one with none
            // for Australia has `{}`): it's asked again next time.
            for one in said.facts {
                guard let days = one.days else { continue }
                filmDays[one.id] = days
                filmDaysAsked.insert(one.id)
            }
        }
    }

    /// A month's releases, kept for the day they were read on (asked again once the day changes);
    /// `again` (⌘R, the internet back) asks now. What's on show stays until the new ones have come.
    private func readReleases(again: Bool = false) async {
        let key = monthKey
        // Another month's trouble isn't this one's.
        releasesProblem = nil
        if !again, releases[key] != nil, let at = releasesAt[key], CalendarEntry.day(of: at) == model.dayNow { return }
        do {
            let found = try await model.ask(
                "tmdb.calendar", ["year": month.year, "month": month.month], as: TMDBReleases.self
            ).releases
            releases[key] = found
            releasesAt[key] = Date()
            // Said, or no longer said, only of the month on show (2026-12-24: a slow month's answer
            // was put on the next).
            if key == monthKey { releasesProblem = nil }
        } catch {
            if key == monthKey { releasesProblem = error.localizedDescription }
        }
    }

    /// The month that was today's goes on with the day (`MonthGrid.carriedOn`).
    private func carryOn() {
        let now = Date()
        let carried = month.carriedOn(from: monthAt, to: now)
        if carried != month { month = carried }
        monthAt = now
    }

    private func open(_ entry: CalendarEntry) {
        opening?.cancel()
        opening = nil
        if let release = entry.release {
            opening = Task {
                await model.openFromTMDB(release.item)
                if !Task.isCancelled { opening = nil }
            }
        } else if let film = entry.film {
            model.open(film)
        } else if let series = entry.series, let episode = entry.episodeId {
            model.openEpisode(episode, of: series)
        } else if let video = entry.video {
            model.playVideos([video.result], startAt: 0, channels: VideoHit.channels(of: [video]))
        }
    }
}

/// One day of the calendar: its number in the top left (in a ring of the accent colour
/// when it's today), and what's on that day, as many as there's room for, then "+2 more".
/// A day of the month before or after is left empty, a shade darker, as drawn.
private struct DayCell: View {
    let number: Int?
    let isToday: Bool
    let entries: [CalendarEntry]
    let open: (CalendarEntry) -> Void
    @State private var showsAll = false

    private static let rowHeight: CGFloat = 36
    /// The "+n more" line under the rows: smaller than a row.
    private static let moreHeight: CGFloat = 18

    var body: some View {
        Rectangle()
            .fill(number == nil ? AnyShapeStyle(.clear) : AnyShapeStyle(.primary.opacity(0.06)))
            .overlay(alignment: .topLeading) {
                if let number {
                    GeometryReader { room in
                        let fits = max(Int((room.size.height - 44) / Self.rowHeight), 0)
                        // With more than fit, as many as leave room for the "+n more" line.
                        let fitsWithMore = max(Int((room.size.height - 44 - Self.moreHeight) / Self.rowHeight), 0)
                        let shown = entries.count > fits ? fitsWithMore : entries.count
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(number)")
                                .font(.title3)
                                .monospacedDigit()
                                .foregroundStyle(isToday ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                                .frame(minWidth: 34, minHeight: 34)
                                .background {
                                    if isToday { Circle().fill(Color.accentColor) }
                                }
                                .padding(.leading, 4)
                                .help(isToday ? "Today" : "")
                            ForEach(entries.prefix(shown)) { entry in
                                EntryRow(entry: entry) { open(entry) }
                            }
                            if shown < entries.count {
                                Button("+\(entries.count - shown) more") { showsAll = true }
                                    .buttonStyle(.plain)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 6)
                                    .popover(isPresented: $showsAll, arrowEdge: .trailing) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            ForEach(entries) { entry in
                                                EntryRow(entry: entry) {
                                                    showsAll = false
                                                    open(entry)
                                                }
                                            }
                                        }
                                        .padding(10)
                                        .frame(width: 280)
                                    }
                            }
                        }
                        .padding(6)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
    }
}

/// An episode or a video on a day: its picture, its name and, under it, which episode or
/// whose channel.
private struct EntryRow: View {
    let entry: CalendarEntry
    let open: () -> Void

    var body: some View {
        let isVideo = entry.video != nil
        Button(action: open) {
            HStack(spacing: 7) {
                WebPicture(
                    address: WebPictures.sized(entry.picture, points: 60), symbol: isVideo ? "play.tv" : "film",
                    size: CGSize(width: isVideo ? 42 : 21, height: 28))
                    .frame(width: isVideo ? 42 : 21, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.title).font(.caption.weight(.semibold)).lineLimit(1)
                    Text(entry.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(3)
            .frame(height: 34)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(
            "\(entry.title) · \(entry.detail)"
                + (isVideo
                    ? ". Click to play it."
                    : entry.release != nil ? ". Click to open its page." : ". Click to open it on the series' page."))
    }
}
