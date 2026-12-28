import MusicOrganizerKit
import SwiftUI

/// The top of Discover → Downloads: what's on its way, and what didn't arrive. A
/// download shows here from the moment it's asked for until it's a song in the list
/// below; one that failed stays, with Try Again and a way to take it off the list.
///
/// Hundreds at once (Discover's Download Automatically) are listed shortly: the one
/// downloading, the next few in line, and a count of the rest with Cancel Waiting.
struct PendingDownloads: View {
    @Environment(AppModel.self) private var model
    @State private var cancelling = false

    var body: some View {
        let pending = model.pending
        if !pending.isEmpty || model.queueStatus?.isPaused == true {
            let shown = DownloadsShown(pending)
            let waiting = pending.filter { $0.isActive && !$0.isRunning }.count
            // Everything here that didn't arrive, whatever the engine calls it (2026-12-28: those it had
            // ended for a reason of the song's own weren't counted, or asked for by Try All Again).
            let failed = pending.filter { !$0.isActive }.count
            VStack(spacing: 0) {
                let old = Self.oldDownloader(model.downloadsHoldUp, pending)
                if waiting > 1 || failed > 1 || model.downloadsHoldUp != nil || old != nil {
                    summary(waiting: waiting, of: pending.filter(\.isActive).count, failed: failed, old: old)
                    Divider()
                }
                ForEach(shown.rows) { download in
                    row(download)
                    Divider()
                }
                if shown.moreWaiting > 0 || shown.moreEnded > 0 {
                    Text(Self.rest(waiting: shown.moreWaiting, ended: shown.moreEnded))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                    Divider()
                }
            }
            .background(Theme.current.panel)
            .confirmationDialog(
                "Cancel the \(waiting) downloads still waiting?", isPresented: $cancelling
            ) {
                Button("Cancel \(waiting) Downloads", role: .destructive) {
                    model.cancelWaitingDownloads()
                }
                Button("Keep Downloading", role: .cancel) {}
            } message: {
                Text("The one downloading right now carries on. Songs that have arrived stay.")
            }
        }
    }

    /// How many are on their way, why they aren't moving if they aren't, and a way to
    /// call off the ones that haven't started.
    private func summary(waiting: Int, of active: Int, failed: Int, old: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if active > 0 || failed > 0 {
                    Text(
                        active > 0
                            ? (model.queueStatus ?? QueueStatus()).onTheWay(active)
                            : "\(failed) \(failed == 1 ? "download" : "downloads") didn't arrive"
                    )
                    .fontWeight(.medium)
                }
                if let holdUp = model.downloadsHoldUp {
                    Text(holdUp).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            UpdateDownloaderButton(beside: old)
            // The service wants to know who's asking (2026-12-26): where that's answered.
            if model.downloadsHoldUp != nil, model.queueStatus?.signInNote != nil {
                Button("Sign-In Settings…") { model.openSettings(at: "downloads") }
                .help("Choose the browser whose sign-in downloads may use, or check it again")
            }
            if model.downloadsHoldUp != nil, model.queueStatus?.canTryNow == true {
                Button("Try Now") { model.tryDownloadNow() }
                    .help(
                        "Ask for the next one now. If it comes, the rest follow; if it's turned away, "
                            + "they rest until the same time as before.")
            }
            if model.downloadsHoldUp != nil, model.queueStatus?.canResume == true {
                Button("Resume") { model.resumeDownloads() }
                    .help("Let the downloads go on now")
            }
            if failed > 1 {
                Button("Try All Again") { model.retryAllDownloads() }
                    .help("Ask for all \(failed) that didn't arrive again")
            }
            if waiting > 1, model.queueStatus?.canPause == true {
                Button("Pause Downloads") { model.pauseDownloads() }
                    .help(
                        "Songs and videos: the one downloading now finishes, and the rest wait until "
                            + "you click Resume. What's coming from a torrent carries on.")
            }
            if waiting > 1 {
                Button("Cancel Waiting…") { cancelling = true }
                    .help("Call off the \(waiting) downloads that haven't started")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// The sentence, if there's one here, that says the downloader may be why: one button for all
    /// the songs that say so (2026-12-24).
    static func oldDownloader(_ holdUp: String?, _ pending: [PendingDownload]) -> String? {
        ([holdUp] + pending.map(\.problem)).compactMap { $0 }.first(where: Downloader.isPerhapsWhy)
    }

    static func rest(waiting: Int, ended: Int) -> String {
        var parts: [String] = []
        if waiting > 0 { parts.append("\(waiting) more waiting their turn") }
        if ended > 0 { parts.append("\(ended) more that didn't arrive") }
        return "and " + parts.joined(separator: ", and ")
    }

    private func row(_ download: PendingDownload) -> some View {
        HStack(spacing: 12) {
            Image(systemName: download.video ? "film" : "music.note")
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(download.name).fontWeight(.medium).lineLimit(1)
                Text(detail(download)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(minWidth: 160, maxWidth: 320, alignment: .leading)
            if let problem = download.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .help(problem)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Try Again") { model.retry(download) }
                    .help("Ask the service for it again")
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    // A bar that fills while the engine can say how far along it is; a
                    // moving one while it waits its turn or works on what has arrived.
                    if let progress = download.progress, download.isRunning, progress < 1 {
                        ProgressView(value: progress).levelTint().progressViewStyle(.linear)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(download.progressNote)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .help(download.tryingAgain ?? "")
                }
                .frame(maxWidth: .infinity)
            }
            Button {
                model.dismiss(download)
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            // Never by the click that only brought the app forward: it can't be taken back.
            .takesFirstClick(false)
            .disabled(download.isRunning)
            .help(
                download.isRunning
                    ? "It's downloading right now"
                    : download.isActive ? "Cancel this download" : "Take this off the list")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func detail(_ download: PendingDownload) -> String {
        let what = download.kind
        return download.artists.isEmpty ? what : "\(download.artistName) · \(what)"
    }
}

/// Above them on Downloads: the movies being kept from torrents (2026-10-08) or, since
/// 2026-10-17, downloaded from a plugin's web address, each with how far along it is and
/// a way to stop it; and the ones just kept, until they're taken off the list. The same
/// rows as a song on its way. Until now a keep showed only on its movie's own page.
///
/// With `adult`, the ones from the Finder for adults instead: at the top of Videos → 18+,
/// and nowhere else.
struct FilmKeeps: View {
    var adult = false
    @Environment(AppModel.self) private var model

    var body: some View {
        let keeps = adult ? model.adultKeeps : model.listedKeeps
        // Those waiting for another film of the same torrent (Download Season, 2026-11-06; one
        // from its own page since 2026-12-24). The Finder for adults' only on its own page.
        let waiting = model.seasonWaiting.filter { $0.isApart == adult }
        // What's being saved from a browser window (2026-10-18), above the rest.
        BrowserSavesList(adult: adult)
        if !keeps.isEmpty || !waiting.isEmpty {
            VStack(spacing: 0) {
                ForEach(keeps, id: \.slot) { keep in
                    row(keep, model.filmKeeps[keep.slot])
                    Divider()
                }
                ForEach(waiting, id: \.slot) { keep in
                    waitingRow(keep)
                    Divider()
                }
            }
            .background(Theme.current.panel)
        }
    }

    /// One waiting its turn: its torrent is keeping another film or episode first.
    private func waitingRow(_ keep: PendingKeeps.Keep) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "popcorn").foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(keep.name).fontWeight(.medium).lineLimit(1)
                Text(adult ? "To the 18+ folder in Movies" : "\(keep.kindName) · to \(keep.placeName)")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(minWidth: 160, maxWidth: 320, alignment: .leading)
            Text(keep.waitingLine)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                model.dropWaiting(keep)
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .takesFirstClick(false)
            .help(keep.show == nil ? "Don't download it" : "Don't download this episode")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func row(_ keep: PendingKeeps.Keep, _ status: TorrentStatus?) -> some View {
        let keeping = status?.isKeeping ?? true  // not heard from yet: it's being asked for
        let failed = status?.keepError != nil
        return HStack(spacing: 12) {
            Image(systemName: "popcorn").foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(keep.name).fontWeight(.medium).lineLimit(1)
                Text(adult ? "To the 18+ folder in Movies" : "\(keep.kindName) · to \(keep.placeName)")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(minWidth: 160, maxWidth: 320, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                if keeping {
                    if let progress = status?.keepProgress {
                        ProgressView(value: progress).levelTint().progressViewStyle(.linear)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                Text(status?.keepLine ?? "Finding it…")
                    .font(keeping ? .caption : .callout)
                    .monospacedDigit()
                    .foregroundStyle(failed ? .red : .secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // One that failed can be tried again from here, as a song can (2026-12-23), or another
            // way chosen on its page.
            if failed {
                if let film = keep.film {
                    Button("Open Its Page") { model.open(film) }
                        .help("Choose another way to download it")
                }
                Button("Try Again") { model.tryKeepAgain(keep) }
                    .help("Ask for the same one again")
            }
            Button {
                if keeping { model.stopKeepingFilm(keep) } else { model.dismissKeep(keep) }
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .takesFirstClick(false)
            .help(keeping ? "Stop downloading it" : "Take this off the list")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
