import MusicOrganizerKit
import SwiftUI

/// Time lyrics by ear: the song plays, and a tap (or the space bar) as each line starts
/// records when it's sung. Nothing is saved here; the timed text goes back to the Edit
/// Details sheet, where Save keeps it.
struct TapSyncSheet: View {
    let track: Track
    let words: [String]
    let done: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var tapped = TapTimes()
    @State private var started = false
    /// What was in the player before Start: the song tapped to only borrows it.
    @State private var lent: Player.Lent?

    private var times: [Double] { tapped.times }
    private var finished: Bool { times.count >= words.count }
    /// The song came to its end (or was paused) with lines still to tap.
    private var hasStopped: Bool {
        started && !finished && !model.player.isPlaying && !model.player.isFetching
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sync by Tapping").font(.headline)
            Text(
                hasStopped ? "The song has stopped. −5 s takes it back to tap the lines that are left."
                    : started ? "Tap (or press the space bar) at the moment each line starts."
                    : "The song will play from the start. Tap as each line begins to be sung.")
                .foregroundStyle(.secondary)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(words.enumerated()), id: \.offset) { index, line in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(index < times.count ? clockTime(times[index]) : "")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, alignment: .trailing)
                                Text(line)
                                    .fontWeight(index == times.count ? .semibold : .regular)
                                    .opacity(index < times.count ? 0.45 : 1)
                            }
                            .id(index)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .frame(height: 300)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                .onChange(of: times.count) {
                    withAnimation { proxy.scrollTo(min(times.count, words.count - 1), anchor: .center) }
                }
            }
            HStack {
                Button(started ? "Start Again" : "Start", action: start)
                Button("Back One Line") { tapped.backOne() }
                    .disabled(times.isEmpty)
                Button("−5 s") { skip(-5) }
                    .disabled(!started)
                    .help("Take the song back 5 seconds. Lines tapped after that point are cleared, to tap again.")
                Button("+5 s") { skip(5) }
                    .disabled(!started || hasStopped)
                    .help("Move the song on 5 seconds")
                Spacer()
                Text("\(times.count) of \(words.count)").foregroundStyle(.secondary).monospacedDigit()
                Button(action: tap) {
                    Text("Tap").frame(width: 90)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .disabled(!started || finished || hasStopped)
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                Button("Use These Times") {
                    done(LRC.text(of: zip(times, words).map { (time: $0, text: $1) }))
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!finished)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { model.spaceBar = { tap() } }
        .onDisappear {
            model.spaceBar = nil
            if model.player.isLent { model.player.takeBack(lent) }  // gone some other way than by its buttons
        }
    }

    private func start() {
        tapped = TapTimes()
        if !started { lent = model.player.lend() }
        started = true
        model.player.play([track])
    }

    /// Move the song back or forward. Going back clears the lines tapped after the new
    /// position, so they can be tapped again as the song reaches them; from its end it plays on.
    private func skip(_ seconds: Double) {
        let player = model.player
        player.seek(to: tapped.move(by: seconds, from: player.exactTime, length: player.clock.duration))
        if !player.isPlaying { player.toggle() }
    }

    private func tap() {
        guard started, !finished, model.player.isPlaying else { return }
        tapped.tap(at: model.player.exactTime)
    }

    private func close() {
        // What was playing is there again, paused where it was, with its Up Next (2026-12-28: the song
        // tapped to was left in its place, and the rest of the queue was gone).
        if started { model.player.takeBack(lent) }
        dismiss()
    }
}
