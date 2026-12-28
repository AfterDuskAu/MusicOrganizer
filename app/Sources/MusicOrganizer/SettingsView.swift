import MusicOrganizerKit
import SwiftUI

/// Settings, as a page of the app (the cog wheel, or ⌘,). **One page that scrolls**, in
/// the five groups the owner chose on 2026-10-12, in their order: Profile, Player,
/// Plugins, Sync (with Lyrics in it) and General (`SettingsGroup`, in the Kit). The groups
/// are named down the left, and a click on a name goes to that part of the page; the name of
/// the part in sight is the one marked. From 2026-10-07 until then it was seven sections, the one chosen shown on
/// the right; before that, a window of its own with tabs. A row marked "Coming" is
/// planned but not built.
struct SettingsView: View {
    /// Settings is the page showing: what its parts show is asked for again then.
    var isActive = true
    @Environment(AppModel.self) private var model
    /// The part to go to: set by a page that sends the owner here for one thing (Import
    /// Playlists → Spotify opens Profile, with Spotify open), and by a click on a name.
    @AppStorage(SettingsView.tabKey) private var tab = "profile"
    @State private var place = SettingsPlace()

    static let tabKey = "settingsTab"
    /// Which account under Settings → Profile is open (its arrow turned down).
    static let openAccountKey = "settingsOpenAccount"

    var body: some View {
        ScrollViewReader { page in
            HStack(spacing: 0) {
                names { key in
                    tab = key
                    go(to: key, on: page)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(SettingsGroup.all) { group in
                            Text(group.title)
                                .font(.largeTitle)
                                .heading()
                                .padding(.horizontal, 20)
                                .padding(.top, 24)
                                .id(group.id)
                                .background { SettingsSpan(id: group.id) }
                            ForEach(group.parts) { part in
                                if let title = part.title {
                                    Text(title)
                                        .font(.title2.weight(.semibold))
                                        .heading()
                                        .padding(.horizontal, 20)
                                        .padding(.top, 18)
                                }
                                // A form of its own, as tall as what's in it: the page
                                // does the scrolling.
                                SettingsPart(key: part.id) { go(to: part.id, on: page) }
                                    .scrollDisabled(true)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .id(part.id)
                                    // Known by a name of its own too: the part's leads to its heading.
                                    .background { SettingsSpan(id: part.id).id(SettingsPlace.itself(part.id)) }
                            }
                        }
                        footer.background { SettingsSpan(id: SettingsPlace.end) }
                    }
                    .frame(maxWidth: 720, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .lookText()
                }
                .coordinateSpace(name: "settings")
                // How tall the room for the page is, for knowing when it's at its end.
                .background {
                    GeometryReader { room in
                        Color.clear
                            .onAppear { place.height = room.size.height }
                            .onChange(of: room.size.height) { _, now in place.height = now }
                    }
                }
                .onPreferenceChange(SettingsSpans.self) { spans in
                    place.spot = SettingsSpot(spans: spans, room: place.height)
                    if isActive, model.phase == .ready { model.downloader.settingsAt = place.spot }
                    // The group whose heading or part lies across a line a little way
                    // down the page (or, between two, the next one down). Only what's
                    // near the part in sight is known: the rest of the page isn't made
                    // until it's scrolled to.
                    let line: CGFloat = 120
                    // At the very end of the page the last group is the one marked: it's
                    // short, and its heading can't come up as far as the line.
                    if let end = spans[SettingsPlace.end], place.height > 0, end.upperBound <= place.height + 2,
                        let last = SettingsGroup.all.last
                    {
                        if place.group != last.id { place.group = last.id }
                        return
                    }
                    let known = spans.filter { $0.key != SettingsPlace.end }
                    let across = known.first { $0.value.lowerBound <= line && line < $0.value.upperBound }?.key
                    let next = known.filter { $0.value.lowerBound > line }
                        .min { $0.value.lowerBound < $1.value.lowerBound }?.key
                    guard let at = across ?? next, let now = SettingsGroup.of(at) else { return }
                    if place.group != now { place.group = now }
                }
            }
            .onChange(of: tab, initial: true) {
                // Made anew by Update the Downloader: where it was, and not the top of its part. (The
                // page before it is made once more as it's taken down, before the app is ready.)
                if model.phase == .ready, let spot = model.downloader.comeBack() {
                    goBack(to: spot, on: page)
                } else {
                    go(to: SettingsGroup.anchor(for: tab), on: page)
                }
            }
            // The part it was sent to last, asked for again (2026-12-26): `tab` hasn't changed then.
            .onChange(of: model.settingsAsked) {
                go(to: SettingsGroup.anchor(for: tab), on: page)
            }
        }
        // Come back to, the page asks again what its parts ask when they first appear.
        .onChange(of: isActive) { _, now in
            model.downloader.settingsAt = now ? place.spot : nil
            guard now else { return }
            model.loadSharing()
            model.loadSettings()
            model.loadRemoved()
            model.askWarnings()
        }
    }

    /// Go to a group or a part of the page. Twice: the page makes its parts only as
    /// they're scrolled to, so the first go lands by a guess at how tall the parts in
    /// between are, and the second, once they're there, lands exactly.
    private func go(to key: String, on page: ScrollViewProxy) {
        page.scrollTo(key, anchor: .top)
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            page.scrollTo(key, anchor: .top)
        }
    }

    /// Back to where a page before this one was: again until it's there and stays, since a page
    /// that's just been made is given its room, and its parts their heights, over its first second.
    private func goBack(to spot: SettingsSpot, on page: ScrollViewProxy) {
        Task {
            var there = 0
            for _ in 0..<15 where there < 3 {
                if place.spot?.isNear(spot) == true {
                    there += 1
                } else {
                    there = 0
                    // Its heading first: a part is only there to go to once it's been in sight.
                    if place.spot?.part == spot.part {
                        page.scrollTo(SettingsPlace.itself(spot.part), anchor: UnitPoint(x: 0.5, y: spot.share))
                    } else {
                        page.scrollTo(spot.part, anchor: .top)
                    }
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    /// The groups' names, down the left.
    private func names(go: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(SettingsGroup.all) { group in
                let isChosen = group.id == place.group
                Button {
                    go(group.id)
                } label: {
                    Text(group.title)
                        .font(.title3.weight(isChosen ? .semibold : .regular))
                        .foregroundStyle(isChosen ? .primary : .secondary)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isChosen && Theme.current.mono == nil
                                ? AnyShapeStyle(.quaternary.opacity(0.7)) : AnyShapeStyle(.clear),
                            in: Capsule()
                        )
                        // In the black-and-white look, the gold bar.
                        .chosenRow(isChosen)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 20)
        .frame(width: 220)
    }

    /// The versions, under everything.
    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let app = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                Text("App Version: \(app)")
            }
            if let engine = model.engineVersion { Text("Engine Version: \(engine)") }
        }
        .font(.callout)
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
    }
}

/// The group of Settings that's in sight. Apart from the page itself, so that only the
/// names down the left are drawn again when it changes.
@MainActor
@Observable
private final class SettingsPlace {
    var group = "profile"
    /// How tall the room the page scrolls in is.
    @ObservationIgnored var height: CGFloat = 0
    /// How far down the page it is, for coming back to it (`DownloaderUpdate.comeBack`).
    @ObservationIgnored var spot: SettingsSpot?
    /// What the versions under everything are known by, among the page's parts.
    static let end = "end"
    static func itself(_ part: String) -> String { "\(part) itself" }
}

/// Where on the page each heading and part that's been made is, top to bottom.
private struct SettingsSpans: PreferenceKey {
    static let defaultValue: [String: ClosedRange<CGFloat>] = [:]

    static func reduce(
        value: inout [String: ClosedRange<CGFloat>], nextValue: () -> [String: ClosedRange<CGFloat>]
    ) {
        value.merge(nextValue()) { $1 }
    }
}

/// Says where the heading or part it's laid behind is, for marking the group in sight.
private struct SettingsSpan: View {
    let id: String

    var body: some View {
        GeometryReader { room in
            let frame = room.frame(in: .named("settings"))
            Color.clear.preference(key: SettingsSpans.self, value: [id: frame.minY...max(frame.maxY, frame.minY)])
        }
    }
}

/// One part of Settings, by its name.
private struct SettingsPart: View {
    let key: String
    /// Brings this part to the top of the window.
    let toTop: () -> Void

    var body: some View {
        switch key {
        case "play": PlaySettings()
        case "downloads": DownloadSettings()
        case "lyrics": LyricsSettings()
        case "sharing": SharingSettings()
        case "addons": AddonSettings()
        case "tmdb": TMDBSettings()
        case "deleted": DeletedItemsSettings()
        case "paste": PasteListSettings(toTop: toTop)
        case "moving": MovingSettings()
        case "anotherDay": AnotherDaySettings()
        case "look":
            Form { LayoutSettings() }
                .formStyle(.grouped)
                .scrollContentBackground(Theme.current.listBackground)
        case "legal": LegalButtons()
        default: ProfileSettingsTab()
        }
    }
}

/// A list in Settings with nothing in it: whether it's still being asked for, couldn't be read (with a
/// button to ask again), or is really empty (`ListAsked`, 2026-12-28).
struct NothingListed: View {
    let asked: ListAsked
    let none: String
    let again: () -> Void

    var body: some View {
        HStack {
            Text(asked.said(none: none)).foregroundStyle(.secondary)
            if asked == .failed {
                Spacer()
                Button("Try Again", action: again)
            }
        }
    }
}

/// Settings → Profile → What Was Watched, on Another Day (the owner's yes, 2026-12-23, to "A daily
/// copy of the Watchlist and what's watched"): the days the engine keeps a copy of this profile's
/// records for (the newest seven), each with how many were on the Watchlist and watched; one
/// chosen is **added** to the records as they are now, by the sync's rules, after a yes
/// (`AppModel.addRecords`). Putting a day back exactly as it was isn't offered now. The layout is
/// mine, made of Settings' own pieces, until the owner draws it.
private struct AnotherDaySettings: View {
    @Environment(AppModel.self) private var model
    @State private var days: [RecordsCopy.Copies.Day]?
    @State private var asked = ListAsked.asking
    /// What each day held, read when the part is shown. (Its copy itself is read again to be added.)
    @State private var held: [String: RecordsCopy.Summary] = [:]
    /// Days whose copy couldn't be read: their button is greyed out, and it's said why.
    @State private var unread: Set<String> = []
    @State private var asking: String?
    @State private var adding = false
    @State private var said: String?

    var body: some View {
        Form {
            Section {
                if let days {
                    if days.isEmpty {
                        NothingListed(asked: asked, none: "No day has a copy yet.", again: lookAgain)
                    }
                    ForEach(days) { day in
                        LabeledContent {
                            Button("Add What It Held…") { asking = day.day }
                                .disabled(held[day.day] == nil || adding)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Self.shown(day.day, today: model.dayNow))
                                if let summary = held[day.day] {
                                    Text("\(summary.watchlist) on the Watchlist · \(summary.watched) watched")
                                        .font(.callout).foregroundStyle(.secondary)
                                } else if unread.contains(day.day) {
                                    Text("Its copy couldn't be read just now.")
                                        .font(.callout).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if !days.isEmpty, asked == .failed {
                        NothingListed(asked: asked, none: "", again: lookAgain)
                    } else if !unread.isEmpty {
                        Button("Try Again", action: lookAgain).disabled(asked == .asking)
                    }
                } else {
                    NothingListed(asked: asked, none: "", again: lookAgain)
                }
                if let said { Text(said).foregroundStyle(.secondary) }
                SideNote(
                    "Each day Bear Media is open, a copy of this profile's Watchlist, what's watched, its "
                        + "hearts and thumbs downs is kept on this Mac, the newest seven. What a day held is "
                        + "added to what's here now, as a paired device's watching is: nothing here is taken "
                        + "away, and what you've changed since stays as you left it.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(Theme.current.listBackground)
        // Again when the day changes, and once its copy is kept (2026-12-24: the page stays as it was
        // left for days, and so did the list).
        .task(id: "\(model.dayNow)|\(model.recordsCopied)") { await look() }
        .confirmationDialog(
            asking.map { "Add what was here \(Self.when($0, today: model.dayNow))?" } ?? "",
            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
            presenting: asking
        ) { day in
            Button("Add") { Task { await add(day) } }
            Button("Cancel", role: .cancel) {}
        } message: { day in
            if let summary = held[day] {
                Text(
                    "\(summary.watchlist) on the Watchlist and \(summary.watched) watched are added to what's "
                        + "here now. Nothing here is taken away.")
            }
        }
    }

    /// The days, then what each held, worked out from its copy away from the window.
    private func look() async {
        asked = .asking
        guard let found = await model.recordsCopies() else {
            if !Task.isCancelled { asked = .failed }
            return
        }
        (days, asked) = (found, .answered)
        unread.formIntersection(found.map(\.day))
        for day in found where held[day.day] == nil {
            guard let texts = try? await model.recordsCopy(of: day.day) else {
                unread.insert(day.day)
                continue
            }
            unread.remove(day.day)
            let summary = await Task.detached(priority: .userInitiated) { RecordsCopy.summary(of: texts) }.value
            held[day.day] = summary
        }
    }

    private func lookAgain() { Task { await look() } }

    private func add(_ day: String) async {
        adding = true
        defer { adding = false }
        guard let texts = try? await model.recordsCopy(of: day) else {
            said = "What was here \(Self.when(day, today: model.dayNow)) couldn't be read just now. Try again in a moment."
            return
        }
        await model.addRecords(from: texts)
        said = "What was here \(Self.when(day, today: model.dayNow)) was added."
    }

    /// The same within a sentence: "on Monday 21 December", or "earlier today".
    static func when(_ day: String, today: String) -> String {
        day == today ? "earlier today" : "on \(shown(day, today: today))"
    }

    /// "Monday 21 December", or "Today".
    static func shown(_ day: String, today: String) -> String {
        if day == today { return "Today" }
        let reading = DateFormatter()
        (reading.dateFormat, reading.locale) = ("yyyy-MM-dd", Locale(identifier: "en_US_POSIX"))
        guard let date = reading.date(from: day) else { return day }
        let showing = DateFormatter()
        showing.setLocalizedDateFormatFromTemplate("EEEE d MMMM")
        return showing.string(from: date)
    }
}

/// Settings → Profile → Export and Import (the owner's yes, 2026-10-12): a copy of this
/// profile in a new folder on a drive they choose, with tick-boxes for what goes; and an
/// export brought into the profile in use. The engine does both (`transfer`); no sign-in
/// is ever in an export.
private struct MovingSettings: View {
    @Environment(AppModel.self) private var model
    @State private var ticked = Set(ProfileTransfer.parts)

    private var parts: [String] { ProfileTransfer.parts.filter(ticked.contains) }

    var body: some View {
        let working = model.transfer?.working
        let last = model.transfer?.last
        let busy = working != nil || model.transferStarting
        Form {
            Section("What to Take") {
                ForEach(ProfileTransfer.parts, id: \.self) { part in
                    Toggle(isOn: Binding(
                        get: { ticked.contains(part) },
                        set: { on in
                            if on { ticked.insert(part) } else { ticked.remove(part) }
                            model.previewImport(parts: parts)
                        })
                    ) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ProfileTransfer.title(part))
                            if let about = model.profileContents?.about(
                                part, watchlist: model.watchlist.items.count, watched: model.finished.days.count),
                                !about.isEmpty
                            {
                                Text(about).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(busy)
                }
            }
            Section("Export") {
                LabeledContent("A copy of this profile, on a drive or in a folder you choose") {
                    Button("Export…") { model.exportProfile(parts: parts) }
                        .disabled(parts.isEmpty || busy)
                }
                if let left = model.profileContents?.parts["settings"]?.addonsLeftOut, !left.isEmpty {
                    SideNote(
                        "Left out: \(left.joined(separator: ", ")). A plugin set up your own way "
                            + "has that set-up in its address, which can hold a key, so it's added "
                            + "again by hand on the other computer.")
                }
                SideNote(
                    "A new folder is made where you choose, with what's ticked above in it. Your "
                        + "library isn't changed. Sign-ins are never in an export, nor your "
                        + "paired devices: you sign in and pair again on the other computer.")
            }
            Section("Import") {
                LabeledContent(
                    model.importFolder.map { "From \($0.lastPathComponent)" }
                        ?? "Bring an export into the profile in use"
                ) {
                    HStack {
                        if model.importFolder != nil {
                            Button("Not This One") { model.forgetImport() }.disabled(busy)
                        }
                        Button(model.importFolder == nil ? "Choose an Export…" : "Choose Another…") {
                            model.chooseExportToImport(parts: parts)
                        }
                        .disabled(busy)
                    }
                }
                if let preview = model.importPreview {
                    VStack(alignment: .leading, spacing: 4) {
                        if let profile = preview.profile, !profile.isEmpty {
                            Text("The profile “\(profile)”, exported \(String((preview.made ?? "").prefix(10))).")
                        }
                        ForEach(preview.lines(done: false), id: \.self) { Text($0) }
                        if let left = preview.leftOut, !left.isEmpty {
                            Text("Not in it: \(left.joined(separator: "; ")).").foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Import Into “\(model.profiles.current.name)”") { model.importProfile(parts: parts) }
                        .disabled(parts.isEmpty || busy)
                }
                SideNote(
                    "An import adds to the profile in use: songs it has already are left out, "
                        + "nothing is written over, and its own playlists and favourites are "
                        + "kept. Its Watchlist and what it has watched are joined with the export's, "
                        + "as a paired device's are: what was taken off since stays off. To have a profile exactly as it was exported (on a new Mac, "
                        + "say), make a new profile first, switch to it, and import there. The "
                        + "export itself is only read.")
            }
            StremioImportSection()
            if working != nil || last != nil || model.transferProblem != nil {
                Section {
                    if let working {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(working.kind == "export" ? "Exporting…" : "Importing…")
                            ProgressView(value: Double(working.done), total: Double(max(working.total, 1))).levelTint()
                            Text(
                                working.total > 0
                                    ? "\(working.done.formatted()) of \(working.total.formatted()): \(working.name)"
                                    : "Getting ready…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else if let problem = model.transferProblem {
                        Text(problem).foregroundStyle(.orange)
                    } else if let last {
                        ended(last)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(Theme.current.listBackground)
        .task(id: model.phase) {
            model.loadProfileContents()
            // An export chosen in another profile, or for another library: what it would bring here
            // (2026-12-24: what it would have brought there stood under this profile's name).
            if model.phase == .ready, model.importFolder != nil, model.importPreview == nil {
                model.previewImport(parts: parts)
            }
        }
    }

    /// How the last export or import ended.
    @ViewBuilder
    private func ended(_ last: TransferStatus.Last) -> some View {
        if !last.ok {
            VStack(alignment: .leading, spacing: 4) {
                Text(last.message ?? "It didn't work.").foregroundStyle(.orange)
                // What an import had brought when it stopped (2026-12-29).
                ForEach(last.summary?.lines(done: true) ?? [], id: \.self) { Text($0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if last.kind == "export", let folder = last.summary?.folder {
            LabeledContent("Exported to \((folder as NSString).lastPathComponent)") {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)])
                }
            }
        } else if let summary = last.summary {
            VStack(alignment: .leading, spacing: 4) {
                Text("Imported.").fontWeight(.semibold)
                ForEach(summary.lines(done: true), id: \.self) { Text($0) }
                Text("Settings that came with it show once Bear Media has been reopened.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Settings → General → Terms and Privacy: a button for each, which opens its words in a
/// small window to read (the owner, 2026-10-13: they "shouldn't be displayed like that";
/// until then both were written out in full on the page).
private struct LegalButtons: View {
    private struct Paper: Identifiable {
        let title: String
        let parts: [Legal.Part]
        var id: String { title }
    }

    @State private var reading: Paper?

    var body: some View {
        Form {
            Section {
                LabeledContent("What you agree to by using the app") {
                    Button("Terms of Use") { reading = Paper(title: "Terms of Use", parts: Legal.terms) }
                }
                LabeledContent("What the app does with what it knows") {
                    Button("Privacy Policy") {
                        reading = Paper(title: "Privacy Policy", parts: Legal.privacy)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(Theme.current.listBackground)
        .sheet(item: $reading) { paper in
            LegalSheet(title: paper.title, parts: paper.parts).dressed()
        }
    }
}

/// The terms, or the privacy policy, in a small window: each part under its heading.
private struct LegalSheet: View {
    let title: String
    let parts: [Legal.Part]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title2.weight(.semibold)).heading().padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(parts, id: \.heading) { part in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(part.heading).font(.headline)
                            Text(part.text)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                    Text("Last changed \(Legal.dated).").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 520, height: 540)
    }
}

/// What a click on "Open Settings…" or the cog wheel does: the Settings page, in the app; at
/// `part` of it when one is named (`AppModel.openSettings`), with that account's box open.
struct OpenSettings<Label: View>: View {
    var part: String?
    var account: String?
    @Environment(AppModel.self) private var model
    @ViewBuilder let label: () -> Label

    init(at part: String? = nil, account: String? = nil, @ViewBuilder label: @escaping () -> Label) {
        (self.part, self.account, self.label) = (part, account, label)
    }

    var body: some View {
        Button {
            if let account { UserDefaults.standard.set(account, forKey: SettingsView.openAccountKey) }
            if let part { model.openSettings(at: part) } else { model.goTo = .settings }
        } label: {
            label()
        }
    }
}


/// A small grey explanation under a setting.
struct SideNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Settings → General → App Layout (under Profile from 2026-10-07 until the owner's
/// regrouping of 2026-10-12): the look the app is dressed in (owner, 2026-10-03). The
/// look is put on when the app opens (`Theme`), so a new choice shows once it's been
/// reopened. These are sections for a form.
private struct LayoutSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AppLook.key) private var saved = AppLook.native.rawValue

    var body: some View {
        let chosen = AppLook(saved: saved)
        Group {
            Section("App Layout") {
                Picker(
                    "Look",
                    selection: Binding(
                        get: { chosen },
                        set: { look in
                            saved = look.rawValue
                            Theme.saveHighlight(for: look)
                        })
                ) {
                    ForEach(AppLook.allCases, id: \.self) { look in
                        Text(look.title).tag(look)
                    }
                }
                .pickerStyle(.radioGroup)
                ForEach(AppLook.allCases, id: \.self) { look in
                    SideNote("\(look.title): \(look.about)")
                }
                SideNote(
                    "The pages and everything on them are the same in every look. The look is "
                        + "for everyone who uses Bear Media on this Mac, not one profile.")
            }
            if chosen != Theme.current.look {
                Section {
                    HStack(alignment: .firstTextBaseline) {
                        Text(
                            "Bear Media will be in the \(chosen.title) the next time "
                                + "it's opened.")
                        Spacer()
                        if Theme.canReopen {
                            Button("Reopen Now") {
                                if model.goesAhead(
                                    "Reopen Bear Media now?", doing: "Reopening", button: "Reopen Anyway")
                                {
                                    Theme.reopen()
                                }
                            }
                        }
                    }
                    SideNote(
                        Theme.canReopen
                            ? "Reopening takes a few seconds, and stops the music that's playing."
                            : "Quit Bear Media and open it again.")
                }
            }
        }
    }
}

/// Settings → Play Options: how songs and videos play, as the owner laid it out
/// (2026-10-03), the big player's options last.
private struct PlaySettings: View {
    @AppStorage(Player.playWhileVideoLoadsKey) private var playWhileLoading = true
    @AppStorage(Player.opensBigPlayerKey) private var opensBigPlayer = false
    @AppStorage(Player.alwaysBestVideoKey) private var alwaysBestVideo = false
    @AppStorage(Player.bigPlayerLyricsKey) private var bigPlayerLyrics = true
    @AppStorage(Player.fullScreenLyricsKey) private var fullScreenLyrics = false
    @AppStorage(PageChanges.key) private var changesLast = PageChanges.standard
    @AppStorage(NextEpisode.key) private var playsNextEpisode = false
    @AppStorage(FilmStart.byItselfKey) private var triesAnotherWay = true
    @AppStorage(FilmLanguage.key) private var filmLanguage = FilmLanguage.standard
    @AppStorage(MostCount.key) private var most = MostCount.standard
    @AppStorage(SubtitleLook.sizeKey) private var subtitleSize = SubtitleLook.standard
    @AppStorage(SubtitleLook.boxKey) private var subtitleBox = false
    @AppStorage(ClearerVoices.key) private var clearerVoices = false
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Songs") {
                Picker("Most Played and Most Listened show", selection: $most) {
                    ForEach(MostCount.choices, id: \.self) { Text("\($0) songs").tag($0) }
                }
                SideNote("Both lists move as you listen: a song goes up as soon as it has earned it.")
            }
            Section("Language") {
                Picker("Standard language", selection: $filmLanguage) {
                    ForEach(FilmLanguage.listed, id: \.self) { code in
                        Text(FilmLanguage.name(code)).tag(code)
                    }
                    Divider()
                    Text(FilmLanguage.name(FilmLanguage.filmsOwn)).tag(FilmLanguage.filmsOwn)
                }
                SideNote(
                    "Every movie, episode and video plays its sound in this language when it "
                        + "has it, and its subtitles are only ever in this language: none in "
                        + "another. A film without sound in it plays its own. The sound and "
                        + "subtitles menus beside the volume still change either, for that film. "
                        + "Each film's own: the sound the film marks as its own, with its first "
                        + "subtitles.")
            }
            Section("Subtitles") {
                Picker("Size", selection: $subtitleSize) {
                    ForEach(SubtitleLook.sizes, id: \.id) { Text($0.name).tag($0.id) }
                }
                Toggle("In a black box", isOn: $subtitleBox)
                SideNote(
                    "For every movie and episode, from the next one opened. Subtitles that come too "
                        + "early or too late are moved in the player's subtitles menu, for that film; "
                        + "a subtitle file of your own is added there too, or from Controls → Film "
                        + "Subtitles in the menu bar, where Film Speed is as well.")
            }
            Section("Sound") {
                Toggle("Clearer voices", isOn: $clearerVoices)
                SideNote(
                    "Turns the voices up against the rest, in films with surround sound. The player's "
                        + "Sound menu switches it for one film.")
            }
            Section("Series") {
                Toggle("Play the next episode when one ends", isOn: $playsNextEpisode)
                SideNote(
                    "From 95% of an episode, Next Episode is offered in the top right corner. "
                        + "On: when an episode ends, the next one starts by itself, in the same "
                        + "quality from the same plugin. If that plugin doesn't have it in that "
                        + "quality, it's played from the next plugin in your list that does; "
                        + "and if none does, the episode's page opens for you to choose. "
                        + "For an episode from a torrent, the next episode's torrent is joined "
                        + "without a click from you: switching this on is your say-so for that. "
                        + "Off: when an episode ends the player shuts, and its series' page is "
                        + "back at that episode.")
                Toggle("If a movie or an episode won't start, try the next way by itself", isOn: $triesAnotherWay)
                SideNote(
                    "On: when the way you chose can't play, the next is tried without asking, as "
                        + "Try Another Way would: the same quality first, then the next. Up to five "
                        + "in a row, and the player says which it's trying. If the next way is a "
                        + "torrent, it's joined without a click from you: leaving this on is your "
                        + "say-so for that. Never when this Mac's own internet or files are the "
                        + "trouble, and never in the Finder kept apart. Off: Try Another Way waits "
                        + "for your click.")
            }
            Section {
                Picker("A change made on a page lasts", selection: $changesLast) {
                    ForEach(PageChanges.options, id: \.self) { minutes in
                        Text(PageChanges.label(minutes)).tag(minutes)
                    }
                }
                SideNote(
                    "What's chosen here is how the app always starts and stays. Switching "
                        + "something on a page (lyrics off with the button beside the volume "
                        + "slider, say) doesn't change these settings: it lasts this long, then "
                        + "the page goes back to what's chosen here.")
            }
            Section("Big Player") {
                Toggle("Open the big player when something is played", isOn: $opensBigPlayer)
                SideNote(
                    "The big player is the song's cover or video with its lyrics, over the whole "
                        + "window: click the cover in the bar at the bottom to open it. On: it "
                        + "opens straight away when you play a song, a video or a channel's "
                        + "video. A song that follows on by itself doesn't bring it back once "
                        + "you've closed it.")
                Toggle("Videos: always the highest quality available", isOn: $alwaysBestVideo)
                SideNote(
                    "Videos then always play at their sharpest (up to 1080p), and the big "
                        + "player has no picture-size menu. This is about playing only: what "
                        + "a download saves is set under Downloads.")
                yesNo("Always show lyrics", $bigPlayerLyrics)
                    // The setting is the standing choice: a page switched for now follows it again.
                    .onChange(of: bigPlayerLyrics) {
                        model.forgetPageChange(Player.bigPlayerLyricsKey)
                    }
                SideNote(
                    "Yes: the lyrics are beside the cover or video whenever the song has any; a "
                        + "song with none gives the whole page to the cover or video. No: the "
                        + "cover or video always has the whole page. The lyrics button beside "
                        + "the volume slider switches them in the big player for now, "
                        + "without changing this.")
                yesNo("Show lyrics in full screen", $fullScreenLyrics)
                    .onChange(of: fullScreenLyrics) {
                        model.forgetPageChange(Player.fullScreenLyricsKey)
                    }
                SideNote(
                    "Yes: with a video on the whole screen, the song's lyrics "
                        + "take a column on the right and the picture the rest. No: the picture "
                        + "has the whole screen. The lyrics button in full screen switches them "
                        + "for now.")
                yesNo(
                    "When Video is chosen, play the song while its video loads?", $playWhileLoading)
                SideNote(
                    "Videos play only while the big player is open. "
                        + "Yes: the song starts at once, and its video takes over when it's ready "
                        + "(one that's a different cut of the song waits for you instead, once the "
                        + "song is under way). No: "
                        + "nothing plays until the video is ready, then the video starts from its "
                        + "beginning. A song with no video plays as soon as that's known.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(Theme.current.listBackground)
    }

    private func yesNo(_ question: String, _ answer: Binding<Bool>) -> some View {
        Picker(question, selection: answer) {
            Text("Yes").tag(true)
            Text("No").tag(false)
        }
        .pickerStyle(.radioGroup)
        .horizontalRadioGroupLayout()
    }
}

/// Settings → Downloads: where downloads show, the library folder, the quality, and
/// how many a day.
private struct DownloadSettings: View {
    @Environment(AppModel.self) private var model
    /// Nil until it's been set here: then it's what the playing setting says, which
    /// used to cover downloading too (`Player.alwaysBestDownload`).
    @AppStorage(Player.alwaysBestDownloadKey) private var alwaysBestDownload: Bool?
    @AppStorage(Player.alwaysBestVideoKey) private var alwaysBestVideo = false
    @AppStorage(TorrentStatus.convertKey) private var convertFilms = true
    /// The upload speed last chosen, kept while "0 once complete" is switched on.
    @AppStorage(EngineSettings.torrentUploadSpeedKey) private var uploadSpeed: String?
    /// The limit moves in steps of this many.
    private static let step = 50

    /// One of the two folders outside the library, with Select… and, once it's been
    /// changed, a way back to the usual one.
    private func mediaFolder(
        _ title: String, _ path: String?, usual: String?, setting: String, named name: String
    ) -> some View {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: 4) {
                Text(path ?? "Not known yet")
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                HStack {
                    if let path, let usual, path != usual {
                        Button("Use the Usual Folder") { model.setMediaFolder(setting, "") }
                    }
                    Button("Select…") { model.chooseMediaFolder(setting, named: name) }
                }
            }
        }
    }

    var body: some View {
        @Bindable var model = model
        let settings = model.engineSettings
        Form {
            // First: it's where the Downloads page sends the owner (2026-12-26).
            DownloadSignInSection()
            Section {
                Picker("Songs and videos you download go to", selection: $model.keepDownloadsSeparate) {
                    Text("The Downloads page").tag(true)
                    Text("All Library").tag(false)
                }
                .pickerStyle(.radioGroup)
                SideNote(
                    "The Downloads page keeps what you download apart from your main library, so "
                        + "you can sort it later. All Library also shows the "
                        + "songs in Songs, Artists, Recently Added and the rest, and the videos in "
                        + "Music Videos. You can switch at any time; no file is moved either way.")
            }
            Section("Movies and Videos") {
                Toggle(
                    "When downloading movies and videos, convert them to be used with Sync",
                    isOn: $convertFilms)
                SideNote(
                    "On: what you download plays on this Mac, an iPhone or iPad, and Android "
                        + "and Google phones and tablets. It's saved as an MP4 (H.264 or "
                        + "H.265 picture, AAC sound). Most movies need only repacking: a "
                        + "minute or two, and the picture is untouched. An old kind of "
                        + "picture (an AVI, say) has to be made again, which can take as long "
                        + "as the movie and loses a little quality.")
                SideNote(
                    "Off: a movie is downloaded as the original, exactly as it arrived. It "
                        + "plays on this Mac, but may not on a phone or tablet, and Sync "
                        + "leaves it out. Videos always arrive as MP4, so they play "
                        + "everywhere either way.")
                // How much is given back once a movie has all arrived, and under it the
                // owner's switch for giving nothing back (2026-10-12). The engine has one
                // setting for the two: its "none" is the switch on.
                let sending = settings?.torrentUpload
                let stops = sending == EngineSettings.torrentUploadNone
                Picker(
                    "Upload speed for torrents",
                    selection: Binding(
                        get: {
                            EngineSettings.torrentUploadSpeed(engine: sending, remembered: uploadSpeed)
                        },
                        set: {
                            uploadSpeed = $0
                            if !stops { model.setTorrentUpload($0) }
                        })
                ) {
                    ForEach(EngineSettings.torrentUploadSpeeds, id: \.value) { choice in
                        Text(choice.name).tag(choice.value)
                    }
                }
                .pickerStyle(.segmented).goldSegments()
                .disabled(settings == nil || stops)
                Toggle(
                    "Once a download is complete, move upload speed to 0 MB/s",
                    isOn: Binding(
                        get: { stops },
                        set: { on in
                            if on {
                                // The speed in use is kept, to go back to.
                                uploadSpeed = EngineSettings.torrentUploadSpeed(
                                    engine: sending, remembered: uploadSpeed)
                                model.setTorrentUpload(EngineSettings.torrentUploadNone)
                            } else {
                                model.setTorrentUpload(
                                    EngineSettings.torrentUploadSpeed(engine: nil, remembered: uploadSpeed))
                            }
                        })
                )
                .disabled(settings == nil)
                SideNote(
                    "While a movie from a torrent is still arriving, the parts it has "
                        + "fetched are sent on to others freely: that's what makes it arrive "
                        + "fastest. Upload speed is the most it may send once all of it is "
                        + "here, for as long as it stays open. With the switch on, nothing "
                        + "more is sent once it's all here. A change applies at once.")
            }
            Section {
                LabeledContent("Library folder") {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(model.root?.path ?? "Not chosen")
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Button("Select…") { model.chooseLibrary() }
                    }
                }
                // What could lose its files: iCloud, no backup disk, little room left.
                ForEach(model.libraryWarnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                SideNote(
                    "This profile's library. Songs are kept in its Music folder by artist and "
                        + "album, and music videos in Music/Videos.")
                if let room = model.setAsideRoom?.words {
                    LabeledContent("Songs set aside", value: room)
                    SideNote(
                        "Old copies a better one replaced, and downloads you deleted but kept, are in "
                            + "the library's _Replaced folder. Bear Media never clears it.")
                }
                if let rebuilding = model.rebuilding {
                    IndexRebuildLine(rebuilding: rebuilding)
                } else {
                    LabeledContent("Library index") {
                        HStack(spacing: 10) {
                            if let rebuilt = model.rebuilt { Text(rebuilt).foregroundStyle(.secondary) }
                            Button("Rebuild") { model.rebuildIndex() }
                        }
                    }
                }
                SideNote(
                    "The list Bear Media makes from your songs. Rebuild it if songs are missing or wrong "
                        + "in the app though their files are there. Songs keep playing, and downloads "
                        + "wait till it's done. It takes some minutes, and changes no music file.")
                mediaFolder(
                    "Videos folder", settings?.videosFolder, usual: settings?.videosFolderDefault,
                    setting: "videos_folder", named: "videos")
                SideNote(
                    "Videos you download that aren't music (from a channel or Video Finder) "
                        + "go here. Videos → Channel lists them.")
                mediaFolder(
                    "Movies folder", settings?.moviesFolder, usual: settings?.moviesFolderDefault,
                    setting: "movies_folder", named: "movies")
                SideNote(
                    "Movies you download go here. Videos → Movies/Series lists them. Choosing another "
                        + "folder moves nothing: what's already there stays where it is.")
            }
            Section {
                Toggle(
                    "Always download the highest quality available",
                    isOn: Binding(
                        get: { alwaysBestDownload ?? alwaysBestVideo },
                        set: { alwaysBestDownload = $0 })
                )
                SideNote(
                    "On: Download Video always saves the video at its sharpest (up to 1080p), "
                        + "whatever size is playing. Off: it saves the size that's showing. "
                        + "Songs come at the quality chosen under Song Quality. How videos play "
                        + "is set under Player.")
            }
            SongQualitySection()
            Section {
                if let settings {
                    let cap = model.dailyCapAsked ?? settings.dailyCap
                    Stepper(
                        value: Binding(
                            get: { cap },
                            // A limit typed in an older version (say 275) moves to the
                            // nearest step in the direction of the click.
                            set: { new in
                                let step = Self.step
                                let snapped =
                                    new > cap
                                    ? (cap / step + 1) * step
                                    : ((cap - 1) / step) * step
                                model.setDailyCap(min(max(snapped, step), settings.dailyCapMax))
                            }),
                        in: Self.step...settings.dailyCapMax, step: Self.step
                    ) {
                        LabeledContent("Downloads per day") {
                            Text("\(cap)").monospacedDigit().fontWeight(.medium)
                        }
                    }
                    SideNote(
                        "Songs and videos count alike. The standard is \(settings.dailyCapDefault) "
                            + "in 24 hours, kept low on purpose to avoid trouble with the service. It "
                            + "can be changed in steps of \(Self.step), up to \(settings.dailyCapMax).")
                    if cap > settings.dailyCapDefault {
                        Label {
                            Text(
                                "Above \(settings.dailyCapDefault) there is a high risk that the service "
                                    + "refuses this Mac for some hours. While it does, nothing can "
                                    + "be downloaded, and songs and videos may not play from "
                                    + "the service either. Downloads wait and carry on by themselves "
                                    + "afterwards; how long the wait is, is up to the service.")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                        }
                        .font(.callout)
                        .foregroundStyle(.orange)
                    }
                } else {
                    LabeledContent("Downloads per day") { ProgressView().controlSize(.small) }
                }
            }
            DownloaderSection()
        }
        .formStyle(.grouped)
        .scrollContentBackground(Theme.current.listBackground)
        .onAppear {
            model.loadSettings()
            model.askWarnings()
        }
    }
}

/// Settings → Profile: the people who use the app on this Mac. A profile is a name
/// and a library folder of its own; it isn't an account anywhere, and has no password.
private struct ProfileSettingsTab: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    @State private var renaming: Profile?
    @State private var newName = ""
    @State private var removing: Profile?
    /// Asked about first: something would be stopped part way.
    @State private var switching: Profile?
    @State private var problem: String?

    var body: some View {
        let list = model.profiles
        Form {
            Section("Profiles on this Mac") {
                ForEach(list.profiles) { profile in
                    row(profile, inUse: profile.id == list.currentId)
                }
            }
            Section {
                Button("Add New Profile…", systemImage: "plus") { adding = true }
                if let problem {
                    Text(problem)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                SideNote(
                    "Each profile has its own music, downloads, playlists, favourites, sign-ins "
                        + "and most settings, in a library folder of its own, so nobody's music is "
                        + "mixed with anyone else's. Switching deletes nothing: a profile is "
                        + "exactly as it was left when you switch back, and downloads it was "
                        + "still waiting for carry on then. The daily download limit is shared, "
                        + "because the service counts the computer, not the person. The plugins, the "
                        + "song quality, the upload speed and where movies and videos are kept are "
                        + "the same for every profile too.")
            }
            AccountSettings()
        }
        .formStyle(.grouped)
        .scrollContentBackground(Theme.current.listBackground)
        .sheet(isPresented: $adding) { NewProfileSheet().environment(model).dressed() }
        .alert("Rename Profile", isPresented: renamingShown, presenting: renaming) { profile in
            TextField("Name", text: $newName)
            Button("Rename") { attempt { try model.renameProfile(profile.id, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Remove \(removing?.name ?? "this profile") from the list?",
            isPresented: removingShown, presenting: removing
        ) { profile in
            Button("Remove from the List", role: .destructive) {
                attempt { try model.removeProfile(profile.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { profile in
            Text(Self.removing(profile))
        }
        .confirmationDialog(
            "Switch to \(switching?.name ?? "this profile") now?",
            isPresented: switchingShown, presenting: switching
        ) { profile in
            Button("Switch", role: .destructive) { model.switchProfile(to: profile.id) }
            Button("Cancel", role: .cancel) {}
        } message: { profile in
            Text(model.stoppedBySwitching(to: profile.name) ?? "Nothing is stopped by it.")
        }
    }

    /// What goes and what stays, before a profile is removed: what's only in the app's settings
    /// does go (2026-12-23: it said nothing did).
    private static func removing(_ profile: Profile) -> String {
        let place = profile.libraryRoot.map { ", in \($0)" } ?? ""
        return "Its music stays where it is\(place), with its playlists, and the profile can be made again "
            + "from that folder. What only Bear Media keeps goes for good: its Watchlist, what it has "
            + "watched, its hearts for movies and series, and its settings. Its devices are unpaired, and "
            + "will have to be paired again. To keep those, switch to it and export them first "
            + "(Settings → Profile)."
    }

    private func row(_ profile: Profile, inUse: Bool) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                if inUse {
                    Text("In use")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.25), in: Capsule())
                } else {
                    Button("Switch") {
                        problem = nil
                        if model.stoppedBySwitching(to: profile.name) != nil {
                            switching = profile
                        } else {
                            model.switchProfile(to: profile.id)
                        }
                    }
                    .help("Open the app for \(profile.name): their music, playlists and settings")
                }
                Menu {
                    Button("Rename…") {
                        newName = profile.name
                        renaming = profile
                    }
                    Toggle(
                        "A Child's Profile",
                        isOn: Binding(
                            get: { profile.isChild }, set: { model.setChild(profile.id, $0) }))
                    if profile.isChild {
                        Toggle(
                            "Allow Explicit Songs When No Clean Version Is Found",
                            isOn: Binding(
                                get: { profile.allowsExplicit },
                                set: { model.setAllowsExplicit(profile.id, $0) }))
                        // Off as standard: no video in Video Finder, Explore or a channel carries
                        // a rating (2026-12-24).
                        Toggle(
                            "Video Finder in This Profile",
                            isOn: Binding(
                                get: { profile.allowsVideos },
                                set: { model.setAllowsVideos(profile.id, $0) }))
                        // Films and series kept to some Australian ratings (2026-11-05).
                        Menu("Films and Series Rated") {
                            Toggle(
                                "Any Rating",
                                isOn: Binding(
                                    get: { profile.allowedRatings == nil },
                                    set: { if $0 { model.allowAnyRating(profile.id) } }))
                            Divider()
                            ForEach(AustralianRating.offered, id: \.self) { rating in
                                Toggle(
                                    "\(rating) · \(AustralianRating.about(rating))",
                                    isOn: Binding(
                                        get: { profile.allowedRatings?.contains(rating) == true },
                                        set: { model.setRating(profile.id, rating, allowed: $0) }))
                            }
                            Divider()
                            Text(
                                model.tmdbHasKey
                                    ? "Australia's rating; where it has none, the UK's, then the US's. A title with none of the three isn't shown."
                                    : "Needs a TMDB key (Settings → Plugins → TMDB): without one no title's rating is known, and none is shown.")
                        }
                    }
                    Button("Remove from the List…") { removing = profile }
                        .disabled(inUse || model.profiles.profiles.count < 2)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        } label: {
            HStack(spacing: 6) {
                Text(profile.name).fontWeight(inUse ? .semibold : .regular)
                if profile.isChild {
                    Text(profile.allowedRatings.map { "Child · \(AustralianRating.shown(Set($0)))" } ?? "Child")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }
            Text(profile.libraryRoot ?? "No library folder chosen yet")
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func attempt(_ change: () throws -> Void) {
        do {
            try change()
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private var renamingShown: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var removingShown: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private var switchingShown: Binding<Bool> {
        Binding(get: { switching != nil }, set: { if !$0 { switching = nil } })
    }
}

/// A new profile: its name, and where its music will be kept.
private struct NewProfileSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    /// A folder chosen by hand; without one, the suggested folder is used.
    @State private var chosen: String?
    @State private var problem: String?
    @FocusState private var typing: Bool

    @State private var isChild = false
    /// Ticked for a child's profile as it's made (2026-12-24: it was made with any rating, and the
    /// ratings were found later or not at all).
    @State private var ratings = Set(ChildsProfile.standardRatings)

    /// In the Mac's Music folder, named after the profile ("Music Kids"), unless a
    /// folder was chosen by hand.
    private var folder: String? {
        chosen
            ?? model.profiles.suggestedRoot(for: name, in: AppModel.musicFolder) {
                FileManager.default.fileExists(atPath: $0)
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Profile").font(.title3.weight(.semibold)).heading()
            TextField("Name", text: $name, prompt: Text("A name: a person's, or Kids"))
                .textFieldStyle(.roundedBorder)
                .focused($typing)
                .onSubmit(create)
            VStack(alignment: .leading, spacing: 4) {
                Text("Its music will be kept in:").foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(folder ?? "Choose a folder for it")
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Choose…", action: choose)
                }
            }
            Text(
                "A new, empty library is made there. The profile in use now is put away exactly "
                    + "as it is, and comes back when you switch to it again."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("This is a child's profile", isOn: $isChild)
            Text(
                "A child's profile looks up only clean songs. When a song has a clean and an "
                    + "explicit version, only the clean one is shown; a song with no clean version "
                    + "is left out, and the search says so. You can allow those from the profile's "
                    + "⋯ menu, and Video Finder, which isn't there otherwise."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            if isChild {
                Text("Films and Series Rated")
                HStack(spacing: 14) {
                    ForEach(AustralianRating.offered, id: \.self) { rating in
                        Toggle(
                            rating,
                            isOn: Binding(
                                get: { ratings.contains(rating) },
                                set: { if $0 { ratings.insert(rating) } else { ratings.remove(rating) } }))
                            .help(AustralianRating.about(rating))
                    }
                }
                Text(
                    ChildsProfile.aboutRatings
                        + (model.tmdbHasKey ? "" : " Finding ratings needs a TMDB key: Settings → Plugins → TMDB.")
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            if let problem {
                Text(problem)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create and Switch", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || folder == nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { typing = true }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose an empty folder for this profile's music, or make a new one."
        panel.prompt = "Use This Folder"
        if panel.runModal() == .OK, let url = panel.url { chosen = url.path }
    }

    private func create() {
        guard let folder else { return }
        if let stopped = model.stoppedBySwitching(to: "the new profile") {
            problem = stopped + " Make it once that's done."
            return
        }
        do {
            try model.addProfile(named: name, libraryRoot: folder, isChild: isChild, ratings: ratings)
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// The accounts of the profile in use, each a row with an arrow: turned down, it shows
/// how to sign in, or who's signed in. Sign-ins only ever read: they bring music lists
/// across, and are kept on this Mac only.
private struct AccountSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsView.openAccountKey) private var open = ""
    @State private var clientId = ""
    /// The address Spotify wants has just been copied.
    @State private var copied = false
    @State private var lastfmUser = ""
    @State private var lastfmKey = ""

    private static let dashboard = URL(string: "https://developer.spotify.com/dashboard")!
    private static let lastfmKeyPage = URL(string: "https://www.last.fm/api/account/create")!

    var body: some View {
        Section("Accounts for \(model.profiles.current.name)") {
            account(
                "Music Service", symbol: "play.rectangle",
                state: DownloadSignIn.state(model.accounts?.youtube)
            ) {
                SideNote(
                    "For downloads when the service asks who's asking, your own playlists and "
                        + "Liked Music, and with Premium, songs at 256 kbps: sign in under "
                        + "Plugins → Downloads → Sign-In for Downloads. Age-restricted songs aren't built "
                        + "yet.")
            }
            account("Spotify", symbol: "music.note.list", state: spotifyState) { spotify }
            account("Deezer", symbol: "link", state: "No sign-in needed") {
                SideNote(
                    "A public Deezer playlist or album is read from its link, with nothing to "
                        + "sign in to: Import Playlists → Deezer.")
            }
            account("Amazon Music", symbol: "doc", state: "From a file") {
                SideNote(
                    "Amazon Music can't be read directly and has no export of its own. Save a "
                        + "playlist as a CSV or text file with a service such as TuneMyMusic or "
                        + "Soundiiz, then choose the file under Import Playlists → A File.")
            }
            account("Last.fm", symbol: "waveform", state: lastfmState) { lastfm }
        }
        .onAppear {
            model.loadAccounts()
            fillIn()
        }
        .onChange(of: model.accounts) { fillIn() }
    }

    /// What's saved goes into the boxes that are still empty.
    private func fillIn() {
        if clientId.isEmpty { clientId = model.accounts?.spotify.clientId ?? "" }
        if lastfmUser.isEmpty { lastfmUser = model.accounts?.lastfm?.user ?? "" }
    }

    private var lastfmState: String {
        guard let status = model.accounts?.lastfm else { return "" }
        if status.connected { return "Set up" + (status.user.map { " for \($0)" } ?? "") }
        return model.connectingLastfm ? "Checking…" : "Not set up"
    }

    /// Last.fm has no sign-in: a username, and an API key the owner makes themselves.
    @ViewBuilder
    private var lastfm: some View {
        let status = model.accounts?.lastfm
        if status?.connected == true {
            LabeledContent {
                Button("Forget") {
                    model.forgetLastfm()
                    (lastfmUser, lastfmKey) = ("", "")
                }
            } label: {
                Text("Set up" + (status?.user.map { " for \($0)" } ?? ""))
                Text(
                    "Your most played there is a starting point under Music Finder → Find, "
                        + "and your lists are under Import Playlists → Last.fm.")
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Last.fm keeps a record of what you listen to, on Spotify and elsewhere. There's no password to type here, but Last.fm gives its answers only to an app with a key, and you make that yourself. It's free, and takes a minute, once:")
                    .frame(maxWidth: .infinity, alignment: .leading)
                step(1, "Your Last.fm username (the name in your profile's address, last.fm/user/…):")
                TextField("Username", text: $lastfmUser, prompt: Text("Your Last.fm username"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .padding(.leading, 22)
                step(2, "Open Last.fm's page for a new API account and log in. Any name will do for the application; leave the other boxes empty, and submit.")
                Link("Open last.fm/api/account/create", destination: Self.lastfmKeyPage)
                    .padding(.leading, 22)
                step(3, "Copy the one called API key (not the Shared secret) and paste it here:")
                TextField("API key", text: $lastfmKey, prompt: Text("32 letters and digits"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .padding(.leading, 22)
                HStack(spacing: 10) {
                    Button("Set Up Last.fm") {
                        model.connectLastfm(user: lastfmUser, apiKey: lastfmKey)
                    }
                    .disabled(
                        model.connectingLastfm
                            || lastfmUser.trimmingCharacters(in: .whitespaces).isEmpty
                            // A key saved before is kept: only a new one has to look right.
                            || !(Imports.looksLikeLastfmKey(lastfmKey)
                                || (lastfmKey.isEmpty && status?.hasKey == true)))
                    if model.connectingLastfm {
                        ProgressView().controlSize(.small)
                        Text("Asking Last.fm…").foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 22)
                if let note = model.lastfmNote {
                    Text(note)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            SideNote(
                "The key and your username are kept on this Mac only, for this profile. Bear "
                    + "Media only reads from Last.fm: it never sends what you play here, and "
                    + "your profile there has to be public to be read.")
        }
    }

    private var spotifyState: String {
        guard let status = model.accounts?.spotify else { return "" }
        if status.signedIn { return "Signed in" + (status.name.map { " as \($0)" } ?? "") }
        return model.signingIn ? "Signing in…" : "Not signed in"
    }

    /// One account: its name and state, and what's under its arrow.
    private func account(
        _ name: String, symbol: String, state: String, @ViewBuilder inside: () -> some View
    ) -> some View {
        let content = inside()
        return DisclosureGroup(
            isExpanded: Binding(get: { open == name }, set: { open = $0 ? name : "" })
        ) {
            content.padding(.vertical, 4)
        } label: {
            LabeledContent {
                Text(state).foregroundStyle(.secondary)
            } label: {
                Label(name, systemImage: symbol)
            }
        }
    }

    @ViewBuilder
    private var spotify: some View {
        let status = model.accounts?.spotify
        if status?.signedIn == true {
            LabeledContent {
                Button("Sign Out") { model.signOutOfSpotify() }
            } label: {
                Text("Signed in" + (status?.name.map { " as \($0)" } ?? ""))
                Text("Your playlists are under Import Playlists → Spotify.")
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Spotify makes everyone bring an app of their own. It's free, and takes a few minutes, once:")
                    .frame(maxWidth: .infinity, alignment: .leading)
                step(1, "Open Spotify's developer page and log in with your Spotify account. It has to have Premium.")
                Link("Open developer.spotify.com/dashboard", destination: Self.dashboard)
                    .padding(.leading, 22)
                step(2, "Create app. Any name and description. For Redirect URI, paste exactly this, tick Web API, and save:")
                HStack(spacing: 8) {
                    Text(status?.redirectUri ?? "")
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(status?.redirectUri ?? "", forType: .string)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copied = false
                        }
                    }
                    .controlSize(.small)
                    .disabled((status?.redirectUri ?? "").isEmpty)
                }
                .padding(.leading, 22)
                step(3, "On the app's page, copy its Client ID (not the Client secret) and paste it here:")
                TextField("Client ID", text: $clientId, prompt: Text("32 letters and digits"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .padding(.leading, 22)
                HStack(spacing: 10) {
                    Button("Sign In with Spotify…") { model.signInToSpotify(clientId: clientId) }
                        .disabled(model.signingIn || !Imports.looksLikeSpotifyClientId(clientId))
                    if model.signingIn {
                        ProgressView().controlSize(.small)
                        Text("Finish in your browser…").foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 22)
                if let note = model.accountNote {
                    Text(note)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            SideNote(
                "Your password is typed on Spotify's own page in your browser, never here. Bear "
                    + "Media is only allowed to read your playlists and Liked Songs: it can't "
                    + "change anything, and Spotify's audio is never used.")
        }
    }

    private func step(_ number: Int, _ words: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number).").monospacedDigit().frame(width: 16, alignment: .trailing)
            Text(words).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

}

private struct LyricsSettings: View {
    @AppStorage(LyricsTiming.key) private var timesByItself = true
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Toggle("Time lyrics by themselves", isOn: $timesByItself)
            SideNote(
                "When a song or a video is playing and its lyrics aren't in time with it, Bear "
                    + "Media works the timing out by itself, once the lyrics have been on the "
                    + "screen for ten seconds. It takes up to a minute or so the first time, and "
                    + "is remembered. Lining lyrics up can use one or two of the day's downloads; "
                    + "it always leaves a fifth of them for songs you want. Off: only the Karaoke "
                    + "button does it.")
            LabeledContent("Songs without timed lyrics") {
                looking(model.lyricsSearch, "Find Missing Lyrics", find: model.findMissingLyrics)
            }
            found(model.lyricsSearch, undo: model.undoLyrics)
            SideNote(
                "Goes through every song that has no lyrics, or only plain ones, and saves what "
                    + "it finds: timed lyrics where somebody has published them, or timed by "
                    + "what's heard in the song where that can be done surely, and plain ones "
                    + "otherwise. A song timed by what's heard uses one of the day's downloads. "
                    + "It takes about fifteen seconds a song, you can keep using the app while "
                    + "it runs, and Undo, beside what it found, puts everything back as it was, "
                    + "for as long as it's shown there.")
            LabeledContent("Songs without a cover") {
                looking(model.coverSearch, "Find Missing Covers", find: model.findMissingCovers)
            }
            found(model.coverSearch, undo: model.undoCovers)
            SideNote(
                "Goes through every song with no cover, or only a picture out of a video, and gives "
                    + "it its album's own, where the music service knows the album. A cover you "
                    + "chose yourself stays. Undo, beside what it found, puts everything back.")
        }
        .formStyle(.grouped)
        .scrollContentBackground(Theme.current.listBackground)
    }

    /// The button that starts a run, or how far along it is.
    @ViewBuilder
    private func looking(_ search: AppModel.LyricsSearch?, _ name: String, find: @escaping () -> Void) -> some View {
        if case .working(let done, let total) = search {
            VStack(alignment: .trailing, spacing: 4) {
                if total > 0 {
                    ProgressView(value: Double(done), total: Double(total)).levelTint().frame(width: 200)
                    Text("\(done.formatted()) of \(total.formatted())")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        } else {
            Button(name, action: find).disabled(model.isUndoing)
        }
    }

    /// What a run ended with, and its Undo.
    @ViewBuilder
    private func found(_ search: AppModel.LyricsSearch?, undo: @escaping (LyricsRun) -> Void) -> some View {
        switch search {
        case .finished(let run):
            HStack(spacing: 12) {
                Text(run.words).fixedSize(horizontal: false, vertical: true)
                if run.batch != nil {
                    Spacer(minLength: 0)
                    Button("Undo") { undo(run) }
                        .help("Put every song's \(run.covers ? "cover" : "lyrics") back as before this run")
                }
            }
        case .undoing(let run):
            HStack(spacing: 12) {
                Text(run.words).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                ProgressView().controlSize(.small)
            }
        case .working, nil:
            EmptyView()
        }
    }
}

/// Settings → Add-ons (2026-10-08): where Movie Finder and Explore get their lists
/// from. Each is an address that answers with lists, details and where something can
/// be played; the engine keeps the owner's list of them and does all the asking.
/// Settings → Deleted Items (the owner, 2026-10-10): the downloads deleted from the
/// library but not from this Mac, kept as a log, each with a button to undo it. And,
/// since 2026-10-11 (the owner's choice), the playlists deleted here or on a paired
/// phone, which the engine keeps so that each can be put back.
private struct DeletedItemsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let log = model.removedLog
        let known = model.listening.deletedPlaylists
        let playlists = known ?? []
        Form {
            Section("Deleted from Your Library, Still on This Mac") {
                if log.isEmpty {
                    NothingListed(asked: model.removedLook, none: "Nothing has been deleted this way yet.") {
                        model.loadRemoved()
                    }
                }
                ForEach(log) { entry in
                    row(entry)
                }
                SideNote(
                    "A download you delete from your library, but not from this Mac, is listed "
                        + "here, and stays listed. Its file is kept in the library folder's "
                        + "“_Replaced” folder. Undo puts the song back in your library, with its "
                        + "heart, its plays and listening time, and its places in your playlists. "
                        + "(One deleted before Bear Media kept those comes back without them.) A "
                        + "song deleted from the computer went to the Trash, and isn't listed.")
            }
            Section("Deleted Playlists") {
                if playlists.isEmpty {
                    NothingListed(
                        asked: known == nil ? .failed : .answered, none: "No playlist has been deleted yet."
                    ) {
                        model.readListeningAgain()
                    }
                }
                ForEach(playlists) { playlist in
                    row(playlist)
                }
                SideNote(
                    "A playlist you delete, here or on a paired phone, is listed here with "
                        + "its songs in their order: the newest fifty. Undo puts it back among "
                        + "your playlists, and a paired phone has it again when it next syncs. "
                        + "A playlist only ever lists songs: deleting one never deleted a song.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(Theme.current.listBackground)
        .task(id: model.phase) { model.loadRemoved() }
    }

    private func row(_ entry: RemovedSong) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).fontWeight(.medium).lineLimit(1)
                Text(entry.detail(day: Self.day))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let outcome = entry.outcome(day: Self.day) {
                Text(outcome).font(.callout).foregroundStyle(.secondary)
            } else if model.puttingBack.contains(entry.batchId) {
                ProgressView().controlSize(.small)
            } else {
                Button(entry.together > 1 ? "Undo (\(entry.together) songs)" : "Undo") {
                    model.putBack(entry)
                }
                .help(
                    entry.together > 1
                        ? "Put this song back in your library, with the \(entry.together - 1) "
                            + "deleted in the same go"
                        : "Put this song back in your library")
            }
        }
    }

    private func row(_ playlist: DeletedPlaylist) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name).fontWeight(.medium).lineLimit(1)
                Text(playlist.detail(day: Self.day))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Undo") { model.restore(playlist) }
                .help("Put this playlist back, with its songs in their order")
        }
    }

    /// One of the engine's times, as a day.
    private static func day(_ time: String) -> String {
        engineDate(time)?.formatted(date: .abbreviated, time: .omitted) ?? ""
    }
}

private struct AddonSettings: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var working = false
    @State private var problem: String?
    /// What Put Back came to.
    @State private var said: String?
    /// What Add came to, when nothing on the page shows it.
    @State private var added: String?
    @State private var removing: Addon?

    var body: some View {
        let addons = model.media.addons
        Form {
            Section("Your Plugins") {
                tmdbRow
                if addons.isEmpty {
                    Text(model.media.problem ?? (model.media.loaded ? PluginLists.none : "Looking…"))
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(addons.enumerated()), id: \.element.id) { index, addon in
                    row(addon, at: index, of: addons)
                }
                SideNote(
                    "With a key, a film's details come from TMDB first, and what TMDB hasn't from the "
                        + "plugin nearest the top that has it; its ways to play only ever come from the "
                        + "plugins, in this order.")
            }
            Section("Add a Plugin") {
                HStack {
                    TextField("Address", text: $address, prompt: Text("https://…/manifest.json"))
                        .labelsHidden()
                        .onSubmit { add() }
                    if working {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Add") { add() }
                            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if let problem {
                    Text(problem)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if let added {
                    Text(added).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                SideNote(
                    "Paste the address a plugin gives for itself. It ends in /manifest.json. "
                        + "A plugin is made by someone else: what it lists and where it "
                        + "sends you are its maker's doing, so add only ones you trust. "
                        + "One plugin set up two ways has two addresses: add both, and each "
                        + "is kept, the second with (2) after its name.")
                HStack {
                    Button("Put Back the App's Own Plugins") { putBack(having: Set(addons.map(\.id))) }
                        .disabled(working)
                        .help("Adds back any of the plugins the app started with that you've removed")
                    if let said { Text(said).foregroundStyle(.secondary) }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(Theme.current.listBackground)
        .task(id: model.phase) { await model.media.load(model) }
        .confirmationDialog(
            "Remove “\(removing?.shownName ?? "")”?", isPresented: removingShown, presenting: removing
        ) { addon in
            Button("Remove", role: .destructive) { change("addon.remove", ["addon_id": addon.id]) }
        } message: { _ in
            Text(
                "Its lists go from Movie Finder and Explore, in every profile on this Mac. It can be added "
                    + "again by its address.")
        }
    }

    private var removingShown: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    /// The standard plugin TMDB (the owner, 2026-11-11: "It wont work if not Connected to API,
    /// it will be number 1 on list"): always first, never moved or removed; its key, typed in
    /// Settings → Plugins → TMDB, is what switches it on.
    private var tmdbRow: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("TMDB").fontWeight(.medium)
                Text("Movies, Series: lists by genre, each title's page and search, first")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if !model.tmdbHasKey {
                    Text("Needs a TMDB key: Settings → Plugins → TMDB, below.")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
        }
    }

    private func row(_ addon: Addon, at index: Int, of addons: [Addon]) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(addon.shownName).fontWeight(.medium)
                    if let version = addon.version {
                        Text(version).font(.callout).foregroundStyle(.secondary)
                    }
                    if addon.isAdult {
                        Text("Adults only").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    }
                }
                if !addon.offers.isEmpty {
                    Text(addon.offers).font(.callout).foregroundStyle(.secondary)
                }
                if !addon.isAdult, let since = model.pluginAnswers.quietSince(addon.id) {
                    Text(PluginAnswers.line(since: since))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Text(addon.address)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer()
            Button("Move Up", systemImage: "chevron.up") { move(addons, index, -1) }
                .disabled(index == 0 || working)
            Button("Move Down", systemImage: "chevron.down") { move(addons, index, 1) }
                .disabled(index == addons.count - 1 || working)
            Button("Remove", systemImage: "trash") { removing = addon }
                .disabled(working)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        // For one that doesn't say so itself. Not in a child's profile (the engine
        // refuses it there, and gives that profile no adults-only add-on to see).
        .contextMenu {
            if !model.profiles.current.isChild {
                Button(addon.isAdult ? "Not Adults Only" : "Mark as Adults Only") {
                    change("addon.mark", ["addon_id": addon.id, "adult": !addon.isAdult])
                }
            }
        }
    }

    private func add() {
        let typed = address.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, !working else { return }
        let (knew, had) = (model.media.loaded, Set(model.media.addons.map(\.id)))
        change("addon.add", ["address": typed]) {
            address = ""
            // One that's there already is read afresh, and nothing on the page showed it (2026-12-28).
            if knew, model.media.addons.allSatisfy({ had.contains($0.id) }) {
                added = "It's in your list already, and has been read again."
            }
        }
    }

    /// With none of them removed it did nothing, and said nothing (2026-12-28).
    private func putBack(having had: Set<String>) {
        let knew = model.media.loaded
        change("addon.restore") {
            guard knew else {  // the list wasn't read until now, so which came back isn't known
                said = "They're all in your list."
                return
            }
            let back = model.media.addons.filter { !had.contains($0.id) }.map(\.shownName)
            said = back.isEmpty
                ? "None was missing: they're all in your list."
                : "Put back: \(back.joined(separator: ", "))."
        }
    }

    private func move(_ addons: [Addon], _ index: Int, _ step: Int) {
        guard let ids = Addon.order(addons, moving: index, by: step) else { return }
        change("addon.order", ["addon_ids": ids])
    }

    private func change(_ method: String, _ asked: [String: Any] = [:], then done: @escaping () -> Void = {}) {
        working = true
        (problem, said, added) = (nil, nil, nil)
        Task {
            problem = await model.media.change(model, method, asked)
            if problem == nil { done() }
            working = false
        }
    }
}
