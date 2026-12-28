import MusicOrganizerKit
import Observation
import SwiftUI

/// What TMDB said of the titles the pages list (original language, Australian rating),
/// asked of the engine as they're shown (`tmdb.facts`), and kept while the app is open. A page
/// decides by `TitleRules` what of it to show.
///
/// Asked steadily since 2026-11-09 (as the tablet app since 2026-11-07): `together` questions
/// out at once, a title each, each taken up as soon as another is answered (`FactsQueue`), and
/// what's answered shown a few times a second. Before, the titles went in tens (fifty before
/// 2026-11-07), each ten waiting for its slowest, and a question that failed hid its title as
/// "not rated" until the app was opened again: a profile being changed restarts the engine, and
/// a child's lists were nearly empty after it (the owner: "it may record them, but they dont
/// show up"). Now a question that fails is asked again. A page asks its plugin for more while
/// few are still waiting (`FactsQueue.asksForMore`). The engine asks TMDB eight at a time
/// over connections kept open, and keeps what it said in its cache folder (CLAUDE.md, `tmdb`).
@MainActor
@Observable
final class TitleFilter {
    private(set) var facts: [String: TitleFacts] = [:]
    /// Why the last answers didn't come, for the pages.
    private(set) var trouble: String?
    /// The titles given up on for now, each with why: not known, which isn't "not rated".
    private(set) var unknown = FactsUnknown()
    /// Which of a title's facts have been asked for: a fact not asked isn't known. Watched
    /// like the facts, so a page waiting on an answer is drawn again when it comes.
    private var asked: [String: Set<String>] = [:]

    @ObservationIgnored private var line = FactsQueue()
    @ObservationIgnored private var askers = 0
    /// Answers come, to be shown together (`show`): each one shown alone redrew a page of
    /// cards thirty times a second.
    @ObservationIgnored private var heard: [(said: TitleFacts?, ask: FactsQueue.Ask, why: String?)] = []
    @ObservationIgnored private var showing = false
    /// How many titles have been answered about, or given up on, since the app opened.
    @ObservationIgnored private(set) var answers = 0
    /// Goes up when titles given up on may be asked about again: the pages showing look again.
    private(set) var again = 0
    @ObservationIgnored private var waitingAgain = false
    /// More were given up on while the first were waited for: they've ten minutes of their own.
    @ObservationIgnored private var moreGivenUp = false
    @ObservationIgnored private weak var model: AppModel?

    /// Questions out at once: the engine asks TMDB `TOGETHER` (eight) at a time.
    static let together = 8

    /// What's known of a title for these rules, or nil while it hasn't been asked.
    private func known(_ id: String, _ wanted: [String]) -> TitleFacts? {
        guard !wanted.isEmpty else { return facts[id] }  // no key: only what was said before
        guard (asked[id] ?? []).isSuperset(of: wanted) else { return nil }
        return facts[id] ?? TitleFacts(id: id, language: nil, rating: nil)
    }

    func decide(_ item: MediaItem, _ rules: TitleRules, languageToo: Bool) -> TitleRules.Decision {
        rules.decide(known(item.id, rules.wanted(languageToo: languageToo)), languageToo: languageToo)
    }

    func shows(_ item: MediaItem, _ rules: TitleRules, languageToo: Bool) -> Bool {
        decide(item, rules, languageToo: languageToo) == .show
    }

    func isWaiting(_ items: [MediaItem], _ rules: TitleRules, languageToo: Bool) -> Bool {
        items.contains { decide($0, rules, languageToo: languageToo) == .waiting }
    }

    /// Why TMDB hasn't said what some of these are: it isn't answering, or gave no answer about one
    /// (2026-12-28: pages said nothing in them was rated, or "Loading…" for as long as it was away).
    func trouble(of items: [MediaItem], _ rules: TitleRules, languageToo: Bool) -> String? {
        if isWaiting(items, rules, languageToo: languageToo) { return trouble }
        return unknown.why(items.lazy.map(\.id), wanted: Set(rules.wanted(languageToo: languageToo)))
    }

    /// TMDB is failing, and has been given up on for some of these.
    func isSilent(_ items: [MediaItem], _ rules: TitleRules, languageToo: Bool) -> Bool {
        trouble != nil
            && unknown.why(items.lazy.map(\.id), wanted: Set(rules.wanted(languageToo: languageToo))) != nil
    }

    /// How many of these are still waiting for TMDB's word.
    func waitingCount(_ items: [MediaItem], _ rules: TitleRules, languageToo: Bool) -> Int {
        items.reduce(0) { $0 + (decide($1, rules, languageToo: languageToo) == .waiting ? 1 : 0) }
    }

    /// Ask TMDB, through the engine, what these rules need of these titles and isn't known:
    /// put in line, in the list's order, and asked steadily.
    func look(_ items: [MediaItem], _ rules: TitleRules, languageToo: Bool, model: AppModel) {
        let wanted = Set(rules.wanted(languageToo: languageToo))
        guard !wanted.isEmpty else { return }
        self.model = model
        for item in items where !(asked[item.id] ?? []).isSuperset(of: wanted) || line.mayAskAgain(item.id) {
            // What was asked of it before too, so an answer is whole.
            line.add(item.id, type: item.type, fields: wanted.union(asked[item.id] ?? []))
        }
        while askers < Self.together, line.hasWaiting {
            askers += 1
            Task { await ask() }
        }
    }

    /// One of the questions out at once: the next title in line, until there's none.
    private func ask() async {
        defer { askers -= 1 }
        while let one = line.next() {
            guard let model else {
                _ = line.failed(one, counts: false)
                return
            }
            do {
                let answer = try await model.ask(
                    "tmdb.facts",
                    ["titles": [["id": one.id, "type": one.type]], "want": Array(one.fields)],
                    as: FactsAnswer.self)
                let (said, counts) = answer.said(of: one.id)
                let words = counts ? nil : FactsAnswer.away
                if trouble != words { trouble = words }
                if let said {
                    line.answered(one)
                    hear(said, one)
                } else {
                    // TMDB couldn't be asked about it just now: again in a while.
                    if !line.failed(one, counts: counts) { giveUp(one, FactsAnswer.silent) }
                    try? await Task.sleep(for: .seconds(counts ? 3 : 5))
                }
            } catch {
                let words = error.localizedDescription
                if trouble != words { trouble = words }
                // The engine stopped or isn't there yet (a profile being changed): its turn
                // again once it's back, counted against nothing. An error the engine gave
                // (the key turned away) counts.
                let away = (error as? RPCError)?.code == RPCError.closed
                if !line.failed(one, counts: !away) { giveUp(one, words) }
                try? await Task.sleep(for: .seconds(away ? 2 : 5))
            }
        }
    }

    /// Not known for now, so not shown; asked about again after ten minutes, by a page showing it.
    private func giveUp(_ one: FactsQueue.Ask, _ why: String) {
        hear(nil, one, why)
        guard !waitingAgain else {
            moreGivenUp = true
            return
        }
        waitingAgain = true
        Task {
            repeat {
                moreGivenUp = false
                try? await Task.sleep(for: .seconds(FactsQueue.againAfter + 1))
                again += 1
            } while moreGivenUp
            waitingAgain = false
        }
    }

    /// What a page's list is looked at again for: its rules, a key just added, titles given up on
    /// that may be asked about again.
    func asking(_ rules: TitleRules, languageToo: Bool) -> String {
        "\(rules.wanted(languageToo: languageToo))|\(again)"
    }

    /// An answer, or a title given up on (nil: not known, so not shown), shown with the others
    /// that come in the next moment.
    private func hear(_ said: TitleFacts?, _ ask: FactsQueue.Ask, _ why: String? = nil) {
        heard.append((said, ask, why))
        guard !showing else { return }
        showing = true
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            show()
        }
    }

    private func show() {
        var now = unknown
        for (said, ask, why) in heard {
            if let said {
                facts[ask.id] = FactsQueue.merged(facts[ask.id], said, fields: ask.fields)
                now.answered(ask.id)
            } else if let why {
                now.gaveUp(ask.id, fields: ask.fields, known: asked[ask.id] ?? [], why: why)
            }
            asked[ask.id, default: []].formUnion(ask.fields)
        }
        if now != unknown { unknown = now }
        answers += heard.count
        heard.removeAll()
        showing = false
    }
}

/// A title's cast from TMDB, a photo each, in a row that slides sideways (the owner,
/// 2026-11-05): a click opens that person's page.
struct CastRow: View {
    let cast: [TMDBCast]
    let open: (TMDBCast) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CAST").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(cast) { person in
                        Button { open(person) } label: {
                            VStack(spacing: 6) {
                                WebPicture(
                                    address: person.photo, symbol: "person.fill", size: CGSize(width: 84, height: 84))
                                    .frame(width: 84, height: 84)
                                    .clipShape(Circle())
                                    .overlay(Circle().strokeBorder(.white.opacity(0.25)))
                                Text(person.name).font(.callout.weight(.medium)).lineLimit(2)
                                if let character = person.character {
                                    Text(character).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            .multilineTextAlignment(.center)
                            .frame(width: 100)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("\(person.name): every film and series they're in")
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

/// Someone from a title's cast (the owner, 2026-11-05): their photo and biography, and every
/// film and series they're in, from TMDB. A click on one opens its page (by its IMDb id). In
/// a child's profile kept to some ratings, only those rated so are shown.
struct PersonView: View {
    let cast: TMDBCast
    let back: () -> Void
    @Environment(AppModel.self) private var model
    @State private var person: TMDBPerson?
    @State private var problem: String?
    /// Goes up with each Try Again.
    @State private var tries = 0
    @State private var opening: String?

    var body: some View {
        let rules = model.titleRules(language: OriginalLanguage.all)
        let titles = model.titles
        let credits = (person?.credits ?? []).map(\.item)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BackButton(help: "Back to the film", action: back)
                HStack(alignment: .top, spacing: 26) {
                    WebPicture(
                        address: person?.photo ?? cast.photo, symbol: "person.fill",
                        size: CGSize(width: 180, height: 270))
                        .frame(width: 180, height: 270)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 10) {
                        Text(person?.name ?? cast.name).font(.system(size: 34, weight: .bold)).heading()
                        if let character = cast.character { Text("As \(character)").foregroundStyle(.secondary) }
                        if let biography = person?.biography {
                            Text(biography).frame(maxWidth: 700, alignment: .leading).textSelection(.enabled)
                        }
                    }
                }
                if let problem { TryAgainNote(problem: problem, alignment: .leading) { tries += 1 } }
                if let person {
                    let shown = person.credits.filter { titles.shows($0.item, rules, languageToo: false) }
                    Text("Films and Series").font(.title3.weight(.semibold)).heading()
                    let trouble = titles.trouble(of: credits, rules, languageToo: false)
                    if titles.isWaiting(credits, rules, languageToo: false) {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            if let trouble { Text(trouble).foregroundStyle(.secondary) }
                        }
                    } else if shown.isEmpty {
                        Text(
                            person.credits.isEmpty
                                ? "TMDB lists nothing they're in."
                                : rules.needsKey ?? trouble.map(TitleRules.unknown)
                                    ?? "Nothing they're in is rated for this profile.")
                            .foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 20)], spacing: 20) {
                        ForEach(shown) { credit in
                            Button { open(credit) } label: {
                                VStack(spacing: 2) {
                                    MediaCard(item: credit.item, marks: model.marks(of: credit.item))
                                        .overlay { if opening == credit.id { ProgressView() } }
                                    Text([credit.year, credit.character].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .keepsItsPlace()
        // Over the film's own page, which is drawn on black.
        .background { Color.black }
        // Asked as the person comes, again when TMDB can be asked again, and when a child's rating is
        // ticked while the page waits out of sight.
        .task(id: model.askingRatings(credits)) { model.lookAtRatings(of: credits) }
        .task(id: "\(cast.personId)|\(tries)") {
            problem = nil
            do {
                person = try await model.ask("tmdb.person", ["person_id": cast.personId], as: TMDBPerson.self)
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func open(_ credit: TMDBCredit) {
        guard opening == nil else { return }
        opening = credit.id
        Task {
            await model.openFromTMDB(credit.item)
            opening = nil
        }
    }
}

/// Settings → Plugins → TMDB (2026-11-05): the owner's own key, and the Finders' original
/// language. The key is the computer's; once saved it's never shown again.
struct TMDBSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(OriginalLanguage.key) private var originalLanguage = OriginalLanguage.all
    @State private var typed = ""
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section("Your TMDB Key") {
                if model.tmdbHasKey {
                    HStack {
                        Label("A key is saved on this Mac", systemImage: "checkmark.seal.fill")
                        Spacer()
                        Button("Remove the Key", role: .destructive) {
                            Task { await model.forgetTMDB() }
                        }
                    }
                } else {
                    HStack {
                        SecureField("Key", text: $typed, prompt: Text("API Read Access Token or API Key"))
                            .labelsHidden()
                            .onSubmit { save() }
                        if working {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Save") { save() }
                                .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
                if let problem {
                    Text(problem).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                }
                SideNote(
                    "With your own key from themoviedb.org (Settings → API), TMDB is the first plugin: Movie Finder "
                        + "and Series Finder offer its Popular, Top Rated, Upcoming and Trending first, by its genres "
                        + "(two at once in one question), a title's page is TMDB's (the plugins fill in what it "
                        + "hasn't, and a series' episodes and every way to play are theirs), a search shows what TMDB "
                        + "finds first, a film's page shows its cast with their photos and its budget and revenue, "
                        + "the calendar has a General view of what's coming out, and a child's profile can be kept "
                        + "to some Australian ratings. The key is kept on this Mac for every profile, and only a "
                        + "title's or a person's id, a list's genres and language, or a search's words are sent "
                        + "with it. " + TMDB.attribution)
            }
            Section("Original Language") {
                Picker("Show", selection: $originalLanguage) {
                    ForEach(OriginalLanguage.offered, id: \.self) { code in
                        Text(code == OriginalLanguage.all ? "All" : "Only \(OriginalLanguage.name(code))").tag(code)
                    }
                }
                .disabled(!model.tmdbHasKey)
                SideNote(
                    "Movie Finder's and Series Finder's lists and searches by the language a title was first made "
                        + "in, as TMDB has it: with English, a Chinese film dubbed in English is left out and an "
                        + "English film with some Spanish in it stays. A title TMDB doesn't know is left out too. "
                        + "All leaves everything in. Needs your TMDB key.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(Theme.current.listBackground)
    }

    private func save() {
        let key = typed
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !working else { return }
        (working, problem) = (true, nil)
        Task {
            problem = await model.connectTMDB(key)
            if problem == nil { typed = "" }
            working = false
        }
    }
}
