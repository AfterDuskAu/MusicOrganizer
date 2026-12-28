import MusicOrganizerKit
import SwiftUI

/// Settings → General → Paste a List (the owner, 2026-11-13, of the iPad: "copy/paste titles
/// directly into a 'card'. On this card it would read the movies/series listed on it, and mark
/// them as already watched. And another Card under it, for watchlisted shows. paste 50 shows you
/// have in notes, and it detects and adds them to the correct list"). Two cards, one under the
/// other: **Mark as Watched** and **Add to Watchlist**.
///
/// A line is tidied into a name (`PastedList.lines`: bullets, numbers, ticks, a season, a year, a
/// heading), looked for with TMDB first and then every plugin, as a Finder's search is, and what's
/// found is shown **before** anything is added: the poster, the name, the year and whether it's a
/// film or a series. A line that could be more than one ("Law & Order") shows its options, and a
/// click ticks or unticks each; several may be ticked for one line (the owner: "you can select
/// several or just 1, 1 tap and it deselects or selects"). Only what's ticked is added, it only
/// ever adds, and what it adds goes to the paired devices with the rest of the profile's watching.
///
/// A child's profile is shown only what its Australian ratings allow, as its pages are, and
/// nothing from a plugin for adults only is ever searched (`addon.search` never asks those).
///
/// **It's the last thing in Settings, and one closed row until it's wanted** (the owner,
/// 2026-12-24: "the big boxes of shows already watched, and watchlisted and those that are in
/// settings should be at the bottom, and not taking up so much space right at the top"). What's
/// pasted and found is kept while it's closed, and the row says what's under way.
struct PasteListSettings: View {
    /// Brings the row to the top of the window as it's opened: it's at the very bottom of the
    /// page, and the cards would open out of sight.
    let toTop: () -> Void
    @Environment(AppModel.self) private var model
    @State private var open = false

    var body: some View {
        Form {
            Section { row }
            if open {
                PasteListCard(adds: .watched, job: model.pasting.watched)
                PasteListCard(adds: .watchlist, job: model.pasting.watchlist)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(Theme.current.listBackground)
    }

    private var row: some View {
        Button {
            open.toggle()
            if open { toTop() }
        } label: {
            HStack(spacing: 8) {
                Label("Paste a List", systemImage: "list.clipboard")
                Spacer(minLength: 8)
                if let underWay = model.pasting.underWay {
                    ProgressView().controlSize(.small)
                    Text(underWay).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text("Mark as watched, or add to the Watchlist").foregroundStyle(.secondary)
                }
                Image(systemName: open ? "chevron.down" : "chevron.right")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(open ? "Open" : "Closed")
    }
}

/// One of the two cards.
private struct PasteListCard: View {
    enum Adds {
        case watched, watchlist

        var title: String { self == .watched ? "Mark as Watched" : "Add to Watchlist" }
        var prompt: String {
            self == .watched
                ? "Paste what you've already watched, one on each line"
                : "Paste what you mean to watch, one on each line"
        }
        func button(_ count: Int) -> String {
            self == .watched ? "Mark \(count) as Watched" : "Add \(count) to the Watchlist"
        }
    }

    let adds: Adds
    @Bindable var job: PasteJob
    @Environment(AppModel.self) private var model

    var body: some View {
        Section(adds.title) {
            box
            if let underWay = job.progress.said {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(underWay).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if !job.adding { Button("Stop") { job.stop() } }
                }
            } else {
                HStack {
                    Button("Find These") { job.find(with: model, kind: adds) }
                        .disabled(job.typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Spacer(minLength: 8)
                    if !job.readings.isEmpty { Button("Clear") { job.clear() } }
                }
            }
            if let problem = job.problem {
                Text(problem).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if !job.past.isEmpty {
                Text(PastedList.onlyTheFirst).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if !job.readings.isEmpty {
                // What was found, and the button to add it, above the lines: with fifty pasted
                // the owner shouldn't have to scroll past every one of them to add them.
                Text(PastedList.said(job.readings, choosing: "click"))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                let picked = PastedList.picked(job.readings).count
                Button(adds.button(picked)) { job.add(with: model, kind: adds) }
                    .buttonStyle(.borderedProminent)
                    // Not while it's still looking: the lines not reached yet would be left out.
                    .disabled(picked == 0 || job.adding || job.working)
                ForEach(job.shown) { reading in
                    PastedLineRow(reading: reading) { job.tap($0, in: reading) }
                }
            }
            SideNote(footer)
        }
    }

    /// The box pasted into. A prompt is laid over it: macOS's TextEditor has none of its own.
    private var box: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $job.typed)
                // Tall enough to see what was pasted, never so tall that it fills the page.
                .frame(minHeight: 108, maxHeight: 240)
                .font(.body)
                .scrollContentBackground(.hidden)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            if job.typed.isEmpty {
                Text(adds.prompt)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 8)
                    .padding(.leading, 6)
                    .allowsHitTesting(false)
            }
        }
    }

    private var footer: String {
        (adds == .watched
            ? "Each line is looked up (TMDB first when you have a key, then every plugin) and shown with its poster "
                + "before anything is marked. A film is marked watched; a series has every episode of it that's out "
                + "marked, as its card's Mark as Watched does. "
            : "Each line is looked up (TMDB first when you have a key, then every plugin) and shown with its poster "
                + "before anything is added. ")
            + "Bullets, numbers, ticks, a year and a season (“S2”, “Season 1-3”) are ignored, and a heading like "
            + "“TV Shows:” says what's under it. Where more than one could be meant, click the right one — or several. "
            + "Nothing is ever taken off a list, and what's added goes to your paired devices at their next sync."
    }
}

/// One pasted line: what was typed, and under it the titles found for it, each a poster to click.
private struct PastedLineRow: View {
    let reading: PastedList.Reading
    let tap: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: mark.symbol).foregroundStyle(mark.colour)
                Text(reading.line.text).fontWeight(.medium).lineLimit(1)
                Spacer(minLength: 8)
                if !reading.picked.isEmpty, !reading.needsALook {
                    Text(reading.picked.count == 1 ? "1 picked" : "\(reading.picked.count) picked")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let note = reading.note {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !reading.options.isEmpty {
                // The options, with an arrow at each end for the ones off the edge (the owner,
                // 2026-11-14: "cant move the option further to the right to see more than the
                // options available"). A row that only scrolls sideways can't be moved by a
                // mouse in the middle of the Settings page: the wheel scrolls the page under
                // it, and the row has no scroll bar to take hold of. The arrows stand beside
                // the posters, never over one, as Home's rows have them, and the room for them
                // is kept whether they're there or not, so every line's posters start together.
                // How many fit is Home's own reckoning (`HomePaging.fitting`, tested in the Kit),
                // not a second copy of it: it guards a width that isn't a real number, and
                // `Int()` of one of those stops the app rather than giving a wrong answer.
                let fits = HomePaging.fitting(room, card: PastedOption.whole, gap: Self.gap)
                let more = reading.options.count > fits
                ScrollViewReader { rowView in
                    HStack(spacing: 6) {
                        arrow("chevron.left", "Back", shown: more) { step(-fits, rowView) }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: Self.gap) {
                                ForEach(reading.options, id: \.id) { item in
                                    PastedOption(item: item, ticked: reading.chosen.contains(item.id)) {
                                        tap(item.id)
                                    }
                                    .id(item.id)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .background {
                            GeometryReader { room in
                                Color.clear
                                    .onAppear { self.room = room.size.width }
                                    .onChange(of: room.size.width) { self.room = room.size.width }
                            }
                        }
                        arrow("chevron.right", "More", shown: more) { step(fits, rowView) }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// How wide the row is, so it knows how many options fit in it and how far an arrow goes.
    @State private var room: CGFloat = 0
    /// The first option showing, moved by the arrows.
    @State private var at = 0
    private static let gap: CGFloat = 10

    /// A page of options further on (or back), with the first of them brought to the left edge.
    private func step(_ by: Int, _ rowView: ScrollViewProxy) {
        let wanted = min(max(at + by, 0), max(reading.options.count - 1, 0))
        at = wanted
        guard reading.options.indices.contains(wanted) else { return }
        withAnimation { rowView.scrollTo(reading.options[wanted].id, anchor: .leading) }
    }

    /// One end's arrow: the same as Home's rows have, smaller for these posters. Hidden where
    /// everything fits, but its room is kept.
    private func arrow(_ symbol: String, _ title: String, shown: Bool, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 48)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .opacity(shown ? 1 : 0)
        .disabled(!shown)
        .accessibilityHidden(!shown)
    }

    private var mark: (symbol: String, colour: Color) {
        if reading.options.isEmpty { return ("questionmark.circle", .secondary) }
        if reading.picked.isEmpty { return ("circle", .secondary) }
        return reading.needsALook ? ("checkmark.circle.fill", Color.accentColor) : ("checkmark.circle.fill", .green)
    }
}

/// One title offered for a line: its poster, name and year, ticked or not. A click ticks it,
/// another unticks it.
private struct PastedOption: View {
    let item: MediaItem
    let ticked: Bool
    let tap: () -> Void

    private static let wide: CGFloat = 78
    /// The whole option's width, poster and name: what a row of them is measured in.
    fileprivate static let whole: CGFloat = 92

    var body: some View {
        Button(action: tap) {
            VStack(spacing: 5) {
                Color.clear
                    .frame(width: Self.wide, height: Self.wide * 3 / 2)
                    .overlay {
                        WebPicture(
                            address: item.poster, size: CGSize(width: Self.wide, height: Self.wide * 3 / 2))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(
                                ticked ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary),
                                lineWidth: ticked ? 3 : 1)
                    }
                    .overlay(alignment: .topTrailing) {
                        if ticked {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .padding(4)
                        }
                    }
                Text(item.name)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(ticked ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                Text([item.year, item.type == "series" ? "Series" : "Film"].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(width: Self.whole)
        }
        .buttonStyle(.plain)
        .help(ticked ? "Click to leave “\(item.name)” out" : "Click to include “\(item.name)”")
        .accessibilityLabel("\(item.name), \(item.year ?? "")")
        .accessibilityAddTraits(ticked ? [.isSelected, .isButton] : .isButton)
    }
}

/// The two cards' work, kept by the app (`AppModel.pasting`) so it's all there while they're closed.
@MainActor
final class PasteJobs {
    let watched = PasteJob()
    let watchlist = PasteJob()

    /// What the closed row says: "Adding… 12 of 40".
    var underWay: String? { PasteProgress.said([watched.progress, watchlist.progress]) }

    /// Another profile was chosen: what was found went by the last one's ratings, and anything
    /// still being added was for it (`AppModel.markWatched(pasted:)` stops by itself).
    func reset() {
        watched.clear()
        watchlist.clear()
    }
}

/// One card's work: the pasted text, the looking (a few lines at a time, so fifty never hold the
/// app up), what was found, and the adding.
@MainActor
@Observable
final class PasteJob {
    var typed = ""
    private(set) var readings: [PastedList.Reading] = []
    private(set) var working = false
    private(set) var adding = false
    private(set) var done = 0
    private(set) var ofLines = 0
    private(set) var problem: String?
    /// The lines Find These was clicked for: those never looked for stay in the box.
    @ObservationIgnored private var asked: [PastedList.Line] = []
    /// The box as it was then: what's typed in it after that stays too (`PastedList.typedSince`).
    @ObservationIgnored private var askedText = ""
    /// What came after the lines read at most from one paste: it stays in the box too.
    private(set) var past = ""
    @ObservationIgnored private var task: Task<Void, Never>?

    var progress: PasteProgress { PasteProgress(looking: working, adding: adding, done: done, of: ofLines) }

    /// How many lines are looked for at once.
    static let together = 4

    /// The lines as the card shows them: those wanting a look first, each in the order pasted.
    var shown: [PastedList.Reading] {
        readings.filter(\.needsALook) + readings.filter { !$0.needsALook }
    }

    fileprivate func find(with model: AppModel, kind: PasteListCard.Adds) {
        let lines = PastedList.lines(typed)
        guard !lines.isEmpty else {
            problem = "Paste a list of titles first, one on each line."
            return
        }
        // Every title would be left out, as if none had been found.
        if let needs = model.titleRules(language: OriginalLanguage.all).needsKey {
            problem = needs
            return
        }
        task?.cancel()
        (problem, readings, done, ofLines, working, asked) = (nil, [], 0, lines.count, true, lines)
        (past, askedText) = (PastedList.past(typed), typed)
        task = Task {
            var made: [PastedList.Reading] = []
            var waiting = lines[...]
            while !waiting.isEmpty, !Task.isCancelled {
                let batch = Array(waiting.prefix(Self.together))
                waiting = waiting.dropFirst(batch.count)
                let found = await withTaskGroup(of: (Int, PastedList.Reading).self) { group in
                    for line in batch {
                        group.addTask { @MainActor in (line.id, await Self.look(line, with: model)) }
                    }
                    var some: [(Int, PastedList.Reading)] = []
                    for await one in group { some.append(one) }
                    return some.sorted { $0.0 < $1.0 }.map(\.1)
                }
                // Stopped: another look may be under way by now, and `working` is that one's
                // (2026-12-24: its spinner and Stop went when this one's answers came).
                guard !Task.isCancelled else { return }
                // The internet away, or no plugin there: said once, and the rest aren't asked.
                if found.allSatisfy(\.unanswered) {
                    problem = "Your plugins couldn't be asked just now, so the looking stopped. "
                        + "The list is still in the box: find these again in a while."
                    break
                }
                made += found
                (readings, done) = (PastedList.keepingTaps(made, over: readings), made.count)
            }
            // Stopped: Stop has said so already, and another look may have begun since.
            guard !Task.isCancelled else { return }
            working = false
            if readings.isEmpty, problem == nil {
                problem = "Nothing was found. Check the names, and that the plugins can be reached."
            }
        }
    }

    func stop() {
        task?.cancel()
        working = false
    }

    func clear() {
        task?.cancel()
        (typed, readings, problem, working, adding, done, ofLines) = ("", [], nil, false, false, 0, 0)
        (asked, past, askedText) = ([], "", "")
    }

    /// A click on one of a line's options (the owner: "1 tap and it deselects or selects").
    func tap(_ id: String, in reading: PastedList.Reading) {
        guard let at = readings.firstIndex(where: { $0.id == reading.id }) else { return }
        readings[at] = PastedList.tapped(id, in: readings[at])
    }

    /// Everything ticked, marked watched or put on the Watchlist.
    fileprivate func add(with model: AppModel, kind: PasteListCard.Adds) {
        let items = PastedList.picked(readings)
        guard !items.isEmpty, !adding else { return }
        task?.cancel()
        (adding, done, ofLines) = (true, 0, items.count)
        task = Task {
            var missed = PastedList.NotMarked()
            var said: String
            switch kind {
            case .watchlist:
                let added = model.addToWatchlist(pasted: items)
                done = items.count
                said = added == items.count
                    ? "\(added) added. Edit → Undo takes them off again."
                    : "\(added) added; \(items.count - added) were on it already."
            case .watched:
                missed = await model.markWatched(pasted: items) { [weak self] through in self?.done = through }
                guard !Task.isCancelled else { return }  // another profile was chosen meanwhile
                said = "\(items.count - missed.all.count) marked. Edit → Undo puts them back as they were."
                if missed.all.count == items.count { said = "None was marked." }
            }
            // Only the lines that weren't added stay in the box, each saying why (2026-12-24).
            let left = PastedList.notAdded(readings, notMarked: missed)
            let rest = PastedList.notLookedFor(asked, readings: readings)
            let text = [said, PastedList.leftSaid(left, notLookedFor: rest.count)].compactMap { $0 }.joined(separator: " ")
            if missed.all.count == items.count {
                model.notice = text
            } else {
                model.info = AppModel.Info(
                    title: kind == .watched ? "Marked as Watched" : "Added to Your Watchlist", text: text)
            }
            // And whatever was typed since they were looked for (2026-12-28: it went with them).
            let (over, was) = (past, askedText)
            let leftOver = PastedList.leftOverText(left, notLookedFor: rest)
            let box = [leftOver, over, PastedList.typedSince(typed, was: was)].filter { !$0.isEmpty }.joined(separator: "\n")
            clear()
            // (Those two were never looked for, so they aren't in `askedText`: the next Add leaves them here too.)
            (typed, readings, asked, askedText, adding) = (box, left, rest, leftOver, false)
        }
    }

    // MARK: looking one line up

    /// One line looked for: TMDB first (when the computer has a key), then every plugin, as a
    /// Finder's search is, of the kind the line says or of both. In a child's profile only what
    /// its ratings allow is offered, as everywhere else.
    private static func look(_ line: PastedList.Line, with model: AppModel) async -> PastedList.Reading {
        let (first, answered) = await search(line.name, line: line, model: model)
        // Nobody answered (no internet), or not the one that knows the most: said so, never "nothing was
        // found by this name".
        guard answered || !first.isEmpty else { return PastedList.unanswered(line) }
        var found = first
        // Nothing of that name: the line's number may be part of it ("Wonder Woman 1984").
        if let whole = line.whole, PastedList.match(line, among: found).sureness != .sure {
            found = PastedList.together(
                tmdb: found, plugins: (await search(whole, line: line, model: model)).found.map(\.item),
                hasId: { $0.hasPrefix("tt") })
        }
        if model.titleRules(language: OriginalLanguage.all).ratings != nil {
            let could = found
            found = await allowed(found, model: model)
            // Left out because TMDB couldn't say what they're rated, or hasn't yet: not that there's none
            // (2026-12-28).
            let items = could.map(\.item)
            let rules = model.titleRules(language: OriginalLanguage.all)
            if found.isEmpty,
                model.ratingsTrouble(of: items) != nil || model.titles.isWaiting(items, rules, languageToo: false)
            {
                return PastedList.unanswered(line)
            }
        }
        return PastedList.reading(line, among: found)
    }

    /// Some words asked of TMDB and of every plugin, for the kinds the line may be. `answered`:
    /// TMDB did or, without a key, a plugin; a search that failed isn't one that found nothing.
    private static func search(
        _ words: String, line: PastedList.Line, model: AppModel
    ) async -> (found: [PastedList.Found], answered: Bool) {
        let kinds = line.kind.map { [$0] } ?? ["movie", "series"]
        var all: [PastedList.Found] = []
        var answered = false
        var missed = false
        for kind in kinds {
            let asksTMDB = model.tmdbHasKey
            async let fromTMDB: TMDBFound? = asksTMDB
                ? try? await model.ask("tmdb.search", ["type": kind, "query": words], as: TMDBFound.self)
                : nil
            let said = try? await model.ask("addon.search", ["type": kind, "query": words], as: MediaSearchAnswer.self)
            let theirs = said?.items ?? []
            let mine = await fromTMDB
            if mine != nil || said.map({ $0.problems.isEmpty || !$0.items.isEmpty }) == true { answered = true }
            // TMDB was asked and said nothing (2026-12-28), or the app's own plugin of these isn't read yet.
            if asksTMDB ? mine == nil : model.media.unread.contains(kind) { missed = true }
            let talked = mine?.popularity ?? [:]
            let tmdb = (mine?.items ?? []).enumerated().map {
                PastedList.Found($1, popularity: talked[$1.id], place: $0)
            }
            all += PastedList.together(tmdb: tmdb, plugins: theirs, hasId: { $0.hasPrefix("tt") })
        }
        var seen = Set<String>()
        return (all.filter { seen.insert($0.item.id).inserted }, answered && !missed)
    }

    /// A child's profile: only what its Australian ratings allow, asked of TMDB through the
    /// engine as a page's list does (`TitleFilter`). A title TMDB says nothing of is left out.
    private static func allowed(_ found: [PastedList.Found], model: AppModel) async -> [PastedList.Found] {
        let rules = model.titleRules(language: OriginalLanguage.all)
        let items = found.map(\.item)
        model.titles.look(items, rules, languageToo: false, model: model)
        // As long as answers keep coming, and six seconds after the last (2026-12-24: six in all,
        // and titles still in line behind the other lines' were left out).
        var patience = StillComing(most: 40)
        while model.titles.isWaiting(items, rules, languageToo: false), !Task.isCancelled,
            patience.goesOn(model.titles.answers)
        {
            try? await Task.sleep(for: .milliseconds(150))
        }
        return found.filter { model.titles.shows($0.item, rules, languageToo: false) }
    }
}
