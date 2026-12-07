import MusicOrganizerKit
import SwiftUI

/// Settings → Downloads → Song Quality (the owner, 2026-12-07): songs at 128 or 256 kbps,
/// the music service's Premium sign-in that 256 needs (read from a browser on this Mac
/// each time a song downloads; nothing of it is copied), and Swap Songs to 256 kbps, a
/// plan the engine makes and the queue carries out, over days, at the daily limit. The
/// words are `SongQuality`'s, in the Kit. Its layout is mine, made of Settings' own
/// pieces, until the owner draws it.
struct SongQualitySection: View {
    @Environment(AppModel.self) private var model
    /// The browser chosen to check, before one is signed in.
    @State private var browser = ""
    @State private var checking = false
    @State private var problem: String?
    @State private var planning = false
    /// A swap made and waiting for the owner's yes.
    @State private var plan: PlanAnswer?
    /// How far the newest swap has got.
    @State private var tally: QueueTally?

    var body: some View {
        let signIn = model.accounts?.youtube
        let quality = SongQuality.chosen(model.engineSettings)
        Section("Song Quality") {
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
            SideNote(SongQuality.note(quality: quality, signIn: signIn))
            if let signIn { premium(signIn) }
            swapRow(signedIn: signIn?.signedIn == true)
            if let problem {
                Text(problem)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            model.loadAccounts()
            pickBrowser(signIn)
        }
        .onChange(of: signIn) { pickBrowser(signIn) }
        .task {
            // While the section is in sight: a swap takes days.
            while !Task.isCancelled {
                await countSwapped()
                try? await Task.sleep(for: .seconds(10))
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
    }

    /// Who's signed in, or a browser to check.
    @ViewBuilder
    private func premium(_ signIn: AccountStatus.MusicService) -> some View {
        if signIn.signedIn {
            LabeledContent {
                HStack {
                    if checking { ProgressView().controlSize(.small) }
                    Button("Check Again") { check(signIn.browser ?? browser) }
                        .disabled(checking)
                    Button("Forget") { forget() }
                        .disabled(checking)
                }
            } label: {
                Text(SongQuality.state(signIn))
                if let line = SongQuality.checked(signIn, day: Self.day) { Text(line) }
            }
        } else {
            Picker("Browser signed in to Premium", selection: $browser) {
                ForEach(signIn.browsers) { choice in
                    Text(choice.name).tag(choice.id)
                }
            }
            HStack {
                Button("Use This Browser") { check(browser) }
                    .disabled(checking || browser.isEmpty)
                if checking {
                    ProgressView().controlSize(.small)
                    Text("Asking the music service…").foregroundStyle(.secondary)
                }
            }
        }
        SideNote(
            "Sign in to the music service with your Premium account in a browser on this Mac "
                + "first. Bear Media reads that browser's sign-in each time a song downloads and "
                + "keeps only which browser it is: nothing of the sign-in is copied, kept or "
                + "shared. Brave, Chrome and the like ask once for your Mac's password to read "
                + "it (their Safe Storage, in the Keychain): choose Always Allow, so a swap "
                + "isn't held up by the question. Safari needs Full Disk Access for Bear Media "
                + "(System Settings → Privacy & Security). If the sign-in stops working, "
                + "downloads pause and say so.")
    }

    private func swapRow(signedIn: Bool) -> some View {
        LabeledContent {
            HStack {
                if planning { ProgressView().controlSize(.small) }
                Button("Swap Songs to 256 kbps…") { planSwap() }
                    .disabled(!signedIn || planning || model.engineConnection == nil)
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

    private static func day(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    /// The browser to offer: the one signed in, else the first.
    private func pickBrowser(_ signIn: AccountStatus.MusicService?) {
        guard let signIn else { return }
        if let chosen = signIn.browser {
            browser = chosen
        } else if browser.isEmpty || !signIn.browsers.contains(where: { $0.id == browser }) {
            browser = signIn.browsers.first?.id ?? ""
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

    /// The engine looks at one of the library's songs with the browser's sign-in (it
    /// downloads nothing), and keeps the browser if Premium is there.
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
            }
        }
    }

    private func forget() {
        guard let connection = model.engineConnection else { return }
        problem = nil
        Task {
            if let found = try? await connection.call(
                "account.sign_out", ["service": "youtube"], as: AccountStatus.self)
            {
                model.accountsChanged(found)
            }
        }
    }

    /// The engine makes the plan (nothing changes yet), and the owner is told what it
    /// will do before anything starts.
    private func planSwap() {
        guard let connection = model.engineConnection, !planning else { return }
        (planning, problem) = (true, nil)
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
