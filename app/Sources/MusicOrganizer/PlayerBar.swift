import MusicOrganizerKit
import SwiftUI

struct PlayerBar: View {
    /// The lyrics switch for the page that's showing: beside the library, or (on the
    /// Local Visualizer and the big now-playing page) beside the cover or video.
    @Binding var showLyrics: Bool
    /// The switch is the player page's own: its tip says so.
    var lyricsForPlayerPage = false
    @Binding var showNowPlaying: Bool
    @Environment(AppModel.self) private var model
    @State private var showQueue = false

    var body: some View {
        let player = model.player
        VStack(spacing: 0) {
            Divider()
            if let problem = player.problem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(.top, 6)
            } else if let note = player.stillLooking {
                // Slow, not failed: in the colour of the bar's own quieter words.
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
            HStack(spacing: 16) {
                nowPlaying(player)
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(spacing: 2) {
                    buttons(player)
                    Scrubber(player: player)
                }
                .frame(minWidth: 320, idealWidth: 460, maxWidth: 520)
                extras(player)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(Theme.current.bar)
    }

    private func nowPlaying(_ player: Player) -> some View {
        HStack(spacing: 10) {
            Button {
                showNowPlaying.toggle()
            } label: {
                HStack(spacing: 10) {
                    CoverView(track: player.current, size: .small, corner: 5)
                        .frame(width: 44, height: 44)
                    if let track = player.current {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).fontWeight(.medium).lineLimit(1)
                            Text(track.artistName)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        Text("Nothing playing").foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(player.current == nil && !showNowPlaying)
            .help(showNowPlaying ? "Back to the library" : "Show the song full size, with its lyrics")
            if let track = player.current {
                FavouriteButton(track: track)
            }
        }
    }

    private func buttons(_ player: Player) -> some View {
        HStack(spacing: 18) {
            Button {
                player.setShuffle(!player.queue.shuffle)
            } label: {
                Image(systemName: "shuffle")
                    .foregroundStyle(player.queue.shuffle ? Color.accentColor : .secondary)
            }
            .help("Shuffle")
            Button { player.previous() } label: { Image(systemName: "backward.fill") }
                .help("Previous")
            Button { player.toggle() } label: {
                if player.isFetching || player.isBuffering {
                    ProgressView().controlSize(.small).frame(width: 26)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 26)
                }
            }
            .help(player.isPlaying ? "Pause (Space)" : "Play (Space)")
            Button { player.next() } label: { Image(systemName: "forward.fill") }
                .help("Next")
            Button {
                player.cycleRepeat()
            } label: {
                Image(systemName: player.queue.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(player.queue.repeatMode == .off ? .secondary : Color.accentColor)
            }
            .help("Repeat: \(player.queue.repeatMode.label)")
        }
        .buttonStyle(.plain)
        .font(.title3)
        .disabled(player.current == nil)
    }

    private var lyricsHelp: String {
        if lyricsForPlayerPage {
            let state = showLyrics ? "on" : "off"
            if model.pageChanges[Player.visualizerLyricsKey] != nil {
                let minutes =
                    UserDefaults.standard.object(forKey: PageChanges.key) as? Int
                    ?? PageChanges.standard
                return "Lyrics are \(state) for now. The page goes back to your setting "
                    + "\(PageChanges.goesBack(minutes)); click to go back now. The setting "
                    + "itself is in Settings → Player."
            }
            return "Lyrics are \(state) on this page, as set in Settings → Player. Click "
                + "to switch them \(showLyrics ? "off" : "on") for now."
        }
        return showLyrics
            ? "Lyrics are on: they appear beside the library whenever the song playing has them"
            : "Lyrics are off"
    }

    private func extras(_ player: Player) -> some View {
        @Bindable var player = player
        return HStack(spacing: 12) {
            AirPlayButton(player: player.screen) { model.visualizerSound.choosingADevice($0) }
                .frame(width: 22, height: 22)
                .help(
                    "AirPlay: send what's playing to an Apple TV or speaker from the app itself. "
                        + "Play and Pause then act at once there. Leave the Mac's own sound "
                        + "output on its speakers when you use this.")
            Image(systemName: "speaker.fill").foregroundStyle(.secondary)
            Slider(value: $player.volume, in: 0...1).levelTint()
                .controlSize(.small)
                .frame(width: 90)
            Button { showLyrics.toggle() } label: {
                Image(systemName: "quote.bubble")
                    .foregroundStyle(showLyrics ? Color.accentColor : .primary)
            }
            .help(lyricsHelp)
            Button { showQueue.toggle() } label: { Image(systemName: "list.bullet") }
                .help("Up next")
                .popover(isPresented: $showQueue, arrowEdge: .top) { UpNext().environment(model) }
        }
        .buttonStyle(.plain)
        .font(.title3)
    }
}

/// The position slider. It watches the clock by itself, so the rest of the bar stays put.
struct Scrubber: View {
    let player: Player
    @State private var dragging: Double?

    var body: some View {
        let clock = player.clock
        HStack(spacing: 8) {
            Text(clockTime(player.current == nil ? nil : dragging ?? clock.time))
                .frame(width: 40, alignment: .trailing)
            Slider(
                value: Binding(get: { dragging ?? clock.time }, set: { dragging = $0 }),
                in: 0...max(clock.duration, 1)
            ) { editing in
                if !editing, let dragging {
                    player.seek(to: dragging)
                    self.dragging = nil
                }
            }
            .levelTint()
            .controlSize(.mini)
            .disabled(player.current == nil)
            Text(clockTime(player.current == nil ? nil : clock.duration))
                .frame(width: 40, alignment: .leading)
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }
}

private struct UpNext: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let upNext = Array(model.player.queue.upNext.prefix(100))
        VStack(alignment: .leading, spacing: 0) {
            Text("Up Next").font(.headline).padding(12)
            Divider()
            if upNext.isEmpty {
                Text("Nothing after this song.")
                    .foregroundStyle(.secondary)
                    .padding(20)
                    .frame(maxWidth: .infinity)
            } else {
                List(Array(upNext.enumerated()), id: \.offset) { offset, track in
                    Button {
                        model.player.jump(toUpNext: offset)
                    } label: {
                        HStack(spacing: 8) {
                            CoverView(track: track, size: .small, corner: 4)
                                .frame(width: 30, height: 30)
                            VStack(alignment: .leading) {
                                Text(track.title).lineLimit(1)
                                Text(track.artistName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
        }
        .frame(width: 320, height: 420)
    }
}
