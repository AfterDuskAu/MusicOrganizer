import MusicOrganizerKit
import SwiftUI

/// Update the Downloader, and Go Back to the One Before (the owner, 2026-12-24, "All ten"; the
/// rules and the words are `Downloader`'s, in the Kit). The new one is fetched beside the one in
/// use while the engine goes on, and only then is the engine stopped and started again. Its row
/// in Settings and its button beside a sentence are mine, until the owner draws them.
@MainActor
@Observable
final class DownloaderUpdate {
    /// Not for an engine packed inside the app: the row and the button aren't there.
    let offered = Downloader.canUpdate(engine: EngineProcess.locate())
    /// The one the engine that's running uses, and the one Go Back goes to (`engine.hello`).
    private(set) var version: String?
    private(set) var before: String?

    enum Stage {
        case fetching
        /// What the engine is at comes first: it would be cut off.
        case waiting(EngineWork)
        case starting

        var words: String {
            switch self {
            case .fetching: "Fetching…"
            case .waiting(let work): work.waiting
            case .starting: "Starting the engine again…"
            }
        }
    }

    fileprivate(set) var stage: Stage?
    /// The question that's showing.
    var asking: Downloader.Change?

    /// Where the Settings page is, while it's the page showing.
    @ObservationIgnored var settingsAt: SettingsSpot?
    /// Where it was as the engine was stopped, for the page that's made anew after.
    @ObservationIgnored fileprivate var settingsWas: SettingsSpot?

    /// Where a Settings page being made goes back to, once.
    func comeBack() -> SettingsSpot? {
        defer { settingsWas = nil }
        return settingsWas
    }

    func heard(version: String?, before: String?) {
        (self.version, self.before) = (version, before)
    }
}

extension AppModel {
    /// Asked from another alert's button: a moment on, since that one has to be gone or this one doesn't
    /// show (as `tellNews` waits).
    func askToUpdateDownloader() {
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            downloader.asking = .update
        }
    }

    /// After the owner's yes. Whatever happens, there's a downloader that works: the one in use
    /// isn't touched by a new one arriving, and an engine that won't start on the new one is
    /// started on the one before.
    func changeDownloader(_ change: Downloader.Change) {
        guard downloader.stage == nil, let program = EngineProcess.locate() else { return }
        downloader.stage = change == .update ? .fetching : .starting
        Task {
            defer { downloader.stage = nil }
            do {
                let changed = try await Downloader.run(change, engine: program, environment: engineEnvironment)
                if changed.isNew, await !startsAgain(on: changed.to) {
                    guard change == .update else { return }  // the page says the engine didn't start
                    _ = try await Downloader.run(.goBack, engine: program, environment: engineEnvironment)
                    if await startsAgain(on: changed.from) { say(Downloader.wentBack(changed)) }
                    return
                }
                say(Downloader.ended(change, changed))
                if changed.isNew { await downloadsGoOn() }
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func say(_ words: (title: String, text: String)) {
        info = Info(title: words.title, text: words.text)
    }

    /// The engine stopped and started again on this downloader, once nothing would be cut off by it:
    /// whether it answered. Another profile chosen meanwhile starts an engine of its own, on it too: that
    /// one is waited for, and its answer is the one that counts (`Downloader.start`).
    private func startsAgain(on version: String?) async -> Bool {
        while phase == .starting || engineWork != nil {
            downloader.stage = engineWork.map { .waiting($0) } ?? .starting
            try? await Task.sleep(for: .seconds(1))
        }
        if Downloader.isInUse(version, heard: downloader.version) { return true }
        downloader.stage = .starting
        downloader.heard(version: nil, before: nil)
        downloader.settingsWas = downloader.settingsAt
        await startAfresh()
        while true {
            switch Downloader.start(heard: downloader.version, starting: phase == .starting) {
            case .answered: return true
            case .didNotAnswer: return false
            case .starting: try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Downloads held because the downloader may have been why go on at once, with the new one; and
    /// the ones that ended saying so are asked for again (2026-12-28: they still said to update it).
    private func downloadsGoOn() async {
        guard phase == .ready else { return }
        await refreshQueueStatus()
        if queueStatus?.canResume == true, Downloader.isPerhapsWhy(queueStatus?.reason) { resumeDownloads() }
        await refreshDownloads()
        retryDownloads(pending.filter { Downloader.isPerhapsWhy($0.problem) })
    }
}

/// The button beside a sentence that says the downloader may be why (`Downloader.mayBeWhy`), and
/// nothing beside any other.
struct UpdateDownloaderButton: View {
    let beside: String?
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.downloader.offered, Downloader.isPerhapsWhy(beside) {
            if let stage = model.downloader.stage {
                Text(stage.words).font(.callout).foregroundStyle(.secondary)
            } else {
                Button("Update the Downloader…") { model.downloader.asking = .update }
                    .help("Fetch a newer one from the internet. You're asked first.")
            }
        }
    }
}

/// Settings → Plugins, in the Downloads part: the version in use, and the two buttons.
struct DownloaderSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let downloader = model.downloader
        if downloader.offered {
            Section {
                LabeledContent("Downloader") {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(downloader.version.map(Downloader.named) ?? "Not known yet")
                            .textSelection(.enabled)
                        if let stage = downloader.stage {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(stage.words).foregroundStyle(.secondary)
                            }
                        } else {
                            HStack {
                                if downloader.before != nil {
                                    Button("Go Back to the One Before…") { downloader.asking = .goBack }
                                }
                                Button("Update the Downloader…") { downloader.asking = .update }
                            }
                        }
                    }
                }
                SideNote(
                    "What songs and videos are fetched with (yt-dlp). When the service changes, songs can "
                        + "stop working until there's a newer one. It's only ever updated when you click "
                        + "here, and the app never looks for a newer one by itself.")
            }
        }
    }
}

/// The question before either is done.
struct DownloaderQuestion: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let downloader = model.downloader
        let asking = downloader.asking
        content.alert(
            asking == .goBack ? Downloader.backQuestion : Downloader.question,
            isPresented: Binding(get: { downloader.asking != nil }, set: { if !$0 { downloader.asking = nil } }),
            presenting: asking
        ) { change in
            Button(change == .goBack ? "Go Back" : "Update") { model.changeDownloader(change) }
            Button("Cancel", role: .cancel) {}
        } message: { change in
            Text(change == .goBack ? Downloader.backWords(downloader.before ?? "") : Downloader.questionWords)
        }
    }
}
