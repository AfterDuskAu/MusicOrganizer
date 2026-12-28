import MusicOrganizerKit
import SwiftUI

/// Settings → Downloads → Sign-In for Downloads (the owner, 2026-12-26: "Build the sign-in"):
/// the owner's own account with the music service, read from a browser on this Mac when the
/// service asks who's downloading, and always for 256 kbps songs (with Premium) and their own
/// playlists; nothing of it is copied. The words are `DownloadSignIn`'s, in the Kit. Its layout
/// is mine, made of Settings' own pieces, until the owner draws it.
struct DownloadSignInSection: View {
    @Environment(AppModel.self) private var model
    /// The browser chosen to check, before one is signed in.
    @State private var browser = ""
    @State private var checking = false
    @State private var problem: String?
    /// Forget asked while a swap is waiting: said what that means first.
    @State private var forgetting = false

    var body: some View {
        let signIn = model.accounts?.youtube
        Section("Sign-In for Downloads") {
            // What the section does as it's shown, and its question, are the first row's: given
            // to the Section, SwiftUI gives them to every row in it.
            row(signIn)
                .onAppear {
                    model.loadAccounts()
                    pickBrowser(signIn)
                }
                .onChange(of: signIn) { pickBrowser(signIn) }
                .confirmationDialog(
                    "Forget the sign-in?", isPresented: $forgetting, titleVisibility: .visible
                ) {
                    Button("Forget", role: .destructive) { forget() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(
                        "A swap to 256 kbps is still going. Its songs wait, as they are, until "
                            + "Premium is signed in again, and new songs come at 128 kbps.")
                }
            if signIn?.signedIn == false {
                HStack {
                    Button("Use This Browser") { check(browser) }
                        .disabled(checking || browser.isEmpty)
                    if checking {
                        ProgressView().controlSize(.small)
                        Text("Asking the music service…").foregroundStyle(.secondary)
                    }
                }
            }
            // What a check just said, or else what downloads that are resting found of it.
            if let problem = problem ?? (signIn?.signedIn == true ? model.queueStatus?.signInNote : nil) {
                Text(problem)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            SideNote(DownloadSignIn.note)
            SideNote(DownloadSignIn.howItsRead)
        }
    }

    /// Who's signed in, or a browser to check.
    @ViewBuilder
    private func row(_ signIn: AccountStatus.MusicService?) -> some View {
        if let signIn, signIn.signedIn {
            LabeledContent {
                HStack {
                    if checking { ProgressView().controlSize(.small) }
                    Button("Check Again") { check(signIn.browser ?? browser) }
                        .disabled(checking)
                    Button("Forget") { askToForget() }
                        .disabled(checking)
                }
            } label: {
                Text(DownloadSignIn.state(signIn))
                if let line = DownloadSignIn.checked(signIn, day: Self.day) { Text(line) }
            }
        } else {
            Picker("Browser signed in to the music service", selection: $browser) {
                Text(DownloadSignIn.noneChosen).tag("")
                ForEach(signIn?.browsers ?? []) { choice in
                    Text(choice.name).tag(choice.id)
                }
            }
            .disabled(signIn == nil)
        }
    }

    private static func day(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    /// The browser the menu stands at: the one signed in, else the owner's pick, else none.
    private func pickBrowser(_ signIn: AccountStatus.MusicService?) {
        guard let signIn else { return }
        browser = DownloadSignIn.shown(signIn, picked: browser)
    }

    /// The engine looks at a song or two with the browser's sign-in (it downloads nothing),
    /// and keeps which browser it is if songs are offered to it. Downloads that were waiting
    /// for a sign-in go on.
    private func check(_ browser: String) {
        guard let connection = model.engineConnection, !checking, !browser.isEmpty else { return }
        (checking, problem) = (true, nil)
        Task {
            defer { checking = false }
            do {
                model.accountsChanged(
                    try await connection.call(
                        "account.connect", ["service": "youtube", "browser": browser],
                        as: AccountStatus.self))
            } catch {
                problem = Wording.plain(error.localizedDescription)
                model.loadAccounts()  // a check that found it no longer works is kept
            }
            await model.refreshQueueStatus()
        }
    }

    /// Asked first when a swap would be left waiting for it.
    private func askToForget() {
        guard let connection = model.engineConnection else { return }
        Task {
            let swap = try? await connection.call("queue.tally", ["kind": "swap"], as: QueueTally.self)
            if SongQuality.isSwapping(swap) { forgetting = true } else { forget() }
        }
    }

    private func forget() {
        guard let connection = model.engineConnection else { return }
        problem = nil
        Task {
            do {
                let found = try await connection.call(
                    "account.sign_out", ["service": "youtube"], as: AccountStatus.self)
                browser = ""  // or the menu would go on naming the one just forgotten
                model.accountsChanged(found)
            } catch {
                problem = Wording.plain(error.localizedDescription)
            }
        }
    }
}

/// Settings → Downloads → Song Quality (the owner, 2026-12-07): songs at 128 or 256 kbps (with
/// an account that has Premium signed in, above), and Swap Songs to 256 kbps, a plan the engine
/// makes and the queue carries out, over days, at the daily limit. The words are
/// `SongQuality`'s, in the Kit. Its layout is mine, made of Settings' own pieces, until the
/// owner draws it.
struct SongQualitySection: View {
    @Environment(AppModel.self) private var model
    @State private var problem: String?
    @State private var planning = false
    /// A swap made and waiting for the owner's yes.
    @State private var plan: PlanAnswer?
    /// How far the newest swap has got.
    @State private var tally: QueueTally?
    @State private var undoing = false
    /// What Stop or Undo came to.
    @State private var said: String?

    var body: some View {
        let signIn = model.accounts?.youtube
        let quality = SongQuality.chosen(model.engineSettings)
        Section("Song Quality") {
            // What the section does as it's shown, and its questions, are the first row's:
            // given to the Section, SwiftUI gives them to every row in it.
            Picker(
                "Songs you download",
                selection: Binding(get: { quality }, set: { setQuality($0) })
            ) {
                ForEach(SongQuality.choices, id: \.value) { choice in
                    Text(choice.name).tag(choice.value)
                }
            }
            .pickerStyle(.radioGroup)
            .disabled(model.engineSettings?.songQuality == nil)
            // A check above may have found Premium: a swap waiting for it carries on.
            .onChange(of: signIn) { Task { await countSwapped() } }
            .task {
                // A swap takes days: how far it's got, often while it's going, else now
                // and then (a swap started elsewhere, or by an older plan).
                // Only while Settings is the page showing (2026-12-23): a page out of sight keeps
                // its work going, and this asked every two minutes for as long as the app ran.
                while !Task.isCancelled {
                    guard model.pageShowing == .settings, !model.inMenuBar else {
                        try? await Task.sleep(for: .seconds(10), tolerance: .seconds(5))
                        continue
                    }
                    await countSwapped()
                    try? await Task.sleep(for: .seconds(SongQuality.isSwapping(tally) ? 20 : 120))
                }
            }
            .alert(
                "Swap Songs to 256 kbps?",
                isPresented: Binding(get: { plan != nil }, set: { if !$0 { plan = nil } }),
                presenting: plan
            ) { plan in
                Button("Start the Swap") { start(plan) }
                Button("Cancel", role: .cancel) {}
            } message: { plan in
                Text(SongQuality.swapWords(plan.summary))
            }
            SideNote(SongQuality.note(quality: quality, signIn: signIn))
            swapRow(signedIn: signIn?.signedIn == true && signIn?.premium != false)
            if let held = tally?.held, SongQuality.isSwapping(tally) {
                Text(Wording.plain(held))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let problem {
                Text(problem)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let said { SideNote(said) }
        }
    }

    private func swapRow(signedIn: Bool) -> some View {
        LabeledContent {
            HStack {
                if planning || model.isUndoing { ProgressView().controlSize(.small) }
                if tally?.canStop == true {
                    Button("Stop") { stop() }
                        .help("The songs it hasn't come to stay as they are. It can be started again.")
                }
                if tally?.canUndo == true {
                    Button("Undo…") { undoing = true }
                        .disabled(model.isUndoing)
                        .confirmationDialog(
                            "Undo the swap to 256 kbps?", isPresented: $undoing, titleVisibility: .visible
                        ) {
                            Button("Undo the Swap") { undo() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(tally.map(SongQuality.undoWords) ?? "")
                        }
                }
                Button("Swap Songs to 256 kbps…") { planSwap() }
                    .disabled(
                        !signedIn || planning || SongQuality.isSwapping(tally)
                            || model.engineConnection == nil)
            }
        } label: {
            Text("Songs you already have")
            Text(
                SongQuality.progress(tally)
                    ?? "Downloads each song again at 256 kbps and puts it in its place, and "
                    + "keeps your own files of real high quality as they are. You'll see how "
                    + "many first.")
        }
    }

    private func setQuality(_ quality: String) {
        guard let connection = model.engineConnection else { return }
        problem = nil
        Task {
            do {
                model.settingsChanged(
                    try await connection.call(
                        "settings.set", ["song_quality": quality], as: EngineSettings.self))
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    /// The engine makes the plan (nothing changes yet), and the owner is told what it
    /// will do before anything starts.
    private func planSwap() {
        guard let connection = model.engineConnection, !planning else { return }
        (planning, problem, said) = (true, nil, nil)
        Task {
            defer { planning = false }
            do {
                let made = try await connection.call(
                    "plan.create", ["kind": "swap", "options": [String: Any]()],
                    as: PlanAnswer.self)
                if made.summary.operations > 0 {
                    plan = made
                } else {
                    problem = SongQuality.nothingToSwap(made.summary)
                }
            } catch {
                problem = Wording.plain(error.localizedDescription)
            }
        }
    }

    private func countSwapped() async {
        guard let connection = model.engineConnection,
            let found = try? await connection.call(
                "queue.tally", ["kind": "swap"], as: QueueTally.self),
            found != tally
        else { return }
        tally = found
    }

    /// The songs it hasn't come to stay as they are (2026-12-28).
    private func stop() {
        guard let connection = model.engineConnection else { return }
        (problem, said) = (nil, nil)
        Task {
            do {
                _ = try await connection.call("queue.dismiss", ["swap": true], as: DownloadsAnswer.self)
                await countSwapped()
            } catch {
                problem = Wording.plain(error.localizedDescription)
            }
        }
    }

    private func undo() {
        guard let batch = tally?.batchId else { return }
        (problem, said) = (nil, nil)
        model.undoSwap(batch) { went in
            said = went.map { Wording.plain(SongQuality.undone($0)) }
            Task { await countSwapped() }
        }
    }

    private func start(_ plan: PlanAnswer) {
        guard let connection = model.engineConnection else { return }
        Task {
            do {
                _ = try await connection.call(
                    "plan.apply", ["plan_id": plan.planId], as: BatchAnswer.self)
                await countSwapped()
            } catch {
                problem = Wording.plain(error.localizedDescription)
            }
        }
    }
}
