import MusicOrganizerKit
import SwiftUI

/// Settings → Sharing (2026-10-04): sharing this profile's library with a phone player
/// on the home network. The switch is off until the owner turns it on. The engine does
/// the sharing and only ever lets a device read; this page switches it, shows where this
/// Mac is, and pairs and removes devices.
struct SharingSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AppModel.sharingKey) private var wanted = false
    @AppStorage(AppModel.sharingFilmsKey) private var films = false
    @AppStorage(AppModel.sharingAwakeKey) private var keepAwake = true
    @AppStorage(MenuBarSync.key) private var menuBar = true
    @AppStorage(MenuBarSync.atLoginKey) private var atLogin = true
    /// macOS's own switch for the login start is off (System Settings): read as the page
    /// shows, and again when the app comes back to the front.
    @State private var loginItemOff = false
    @State private var removing: SharingStatus.Device?

    var body: some View {
        let status = model.sharing
        Form {
            Section {
                Toggle("Share this library with your devices", isOn: $wanted)
                    .onChange(of: wanted) { model.setSharing(wanted) }
                // Off here while other profiles have it on (2026-12-23): nobody's devices sync
                // while this one is open.
                if !wanted, let off = MenuBarSync.offHere(othersOn: model.otherProfilesSharing) {
                    Label(off, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                }
                if wanted {
                    LabeledContent("This Mac's address") { address(status) }
                    Toggle("Share your movies and downloaded videos too", isOn: $films)
                        .onChange(of: films) { model.setSharing(wanted) }
                    Toggle("Keep this Mac awake while a device is syncing", isOn: $keepAwake)
                        .onChange(of: keepAwake) { model.setSharing(wanted) }
                    Toggle("Keep syncing from the menu bar when Bear Media is closed", isOn: $menuBar)
                    if menuBar {
                        Toggle("Start syncing from the menu bar when the Mac starts", isOn: $atLogin)
                        if atLogin, loginItemOff {
                            HStack {
                                Text("macOS has Bear Media switched off in its Login Items.")
                                    .foregroundStyle(.orange)
                                Spacer()
                                Button("Open Login Items") { LoginStart.openLoginItems() }
                            }
                        }
                    }
                }
                if let note = model.sharingNote {
                    Text(note)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                SideNote(
                    "On: a phone player on the same Wi-Fi can copy this profile's songs, videos, "
                        + "covers, lyrics and playlists, and play its own copies. It can't "
                        + "change a music file. What's done on it comes back when it syncs: "
                        + "a playlist made, changed or deleted, a heart, a play counted, "
                        + "and time spent listening. A video app on a phone or tablet syncs what's "
                        + "been watched both ways: the Watchlist, every episode and movie watched, "
                        + "where you got to, and the movies and series you've given a heart or a thumbs "
                        + "down. What you take off your Watchlist, mark as not watched, or take a heart "
                        + "or a thumbs down off goes with it too. Off: nothing is listening.")
                if wanted {
                    SideNote(
                        "The menu bar: on, closing Bear Media (its red button, ⌘W or ⌘Q) leaves a bear "
                            + "in the menu bar, and your devices keep syncing through this Mac as they do "
                            + "with it open: what's watched, where you got to, the Watchlist. What's "
                            + "playing stops. The bear's menu opens Bear Media again or quits it; so does "
                            + "Quit Bear Media Completely (⌥⌘Q). Off: closing quits, as before. "
                            + "When the Mac starts: the bear is put in the menu bar as you log in, and "
                            + "syncs from then on, without opening Bear Media's window.")
                    SideNote(
                        "Movies and videos: the MP4, M4V and MOV files in your Movies "
                            + "folder and your Videos folder, whoever put them there. "
                            + "Other kinds (MKV, AVI) are left out, because a phone can't "
                            + "play them: Settings → Plugins → Downloads converts a movie as it's downloaded. "
                            + "A video app lists your movies, and brings over the ones you pick; the "
                            + "movies downloaded on it are copied into your Movies folder, never over a "
                            + "file that's there.")
                }
                SideNote(
                    "This Mac shares only on the home network, only with devices paired below, "
                        + "and only while Bear Media is running. Nothing goes to the internet. "
                        + "Kept awake, the Mac may sleep again two minutes after a device "
                        + "has finished; its screen may still turn off. "
                        + "If macOS asks whether to accept incoming connections, choose Allow.")
            }
            Section("Paired Devices") {
                if let devices = status?.devices, !devices.isEmpty {
                    ForEach(devices) { device in row(device) }
                } else {
                    Text("No device is paired yet.").foregroundStyle(.secondary)
                }
                if let kind = model.justPaired {
                    Label("\(kind) is paired, and can sync now.", systemImage: "checkmark.circle")
                }
                if model.justSetUp {
                    Label(
                        "The device has every profile, and is pairing an account for each.",
                        systemImage: "checkmark.circle")
                }
                HStack {
                    Button("Add a Device…", systemImage: "plus.rectangle.on.rectangle") { model.addDevice() }
                    Button("Pair a Device…", systemImage: "plus") { model.pairDevice() }
                }
                .disabled(status?.on != true)
                SideNote(
                    "Add a Device sets up a new video app with every profile at once: one code, and "
                        + "each profile becomes an account there, paired with its own. It's told each "
                        + "profile's name, whether it's a child's and the ratings a child's may see, and "
                        + "copies your plugins (not one for adults only), with the set-up an address holds.")
                SideNote(
                    "Pair a Device pairs one account, or a phone player, with the profile that's open: "
                        + "pair someone's tablet with their profile open. A video app then syncs their "
                        + "watching whichever profile is open here, as long as the profile that's open has "
                        + "syncing switched on. Removing a device stops it syncing; what's already on it "
                        + "stays there.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(Theme.current.listBackground)
        .onAppear { model.loadSharing() }
        // Whether macOS has the login start switched off: as the page shows, after a switch
        // here changes (`LoginStart` keeps the login items in step first), and back from
        // System Settings.
        .task(id: [wanted, menuBar, atLogin]) {
            try? await Task.sleep(for: .milliseconds(300))
            await lookAtLoginItem()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await lookAtLoginItem() }
        }
        .sheet(
            isPresented: Binding(
                get: { model.pairingCode != nil }, set: { if !$0 { model.stopPairing() } })
        ) {
            PairDeviceSheet().environment(model).dressed()
        }
        .sheet(
            isPresented: Binding(
                get: { model.setupCode != nil }, set: { if !$0 { model.stopPairing() } })
        ) {
            AddDeviceSheet().environment(model).dressed()
        }
        .confirmationDialog(
            "Remove this \(removing?.device ?? "device")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { device in
            Button("Remove", role: .destructive) { model.forgetDevice(device.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(
                "It can't sync again until it's paired again. The music already on it stays "
                    + "there, and nothing on this Mac changes.")
        }
    }

    /// Whether macOS has the login start switched off, asked only when the line saying so could
    /// show, and never on the main thread (`LoginStart.offInSystemSettings`): this page is kept
    /// while it's out of sight, and it asked each time the app came to the front, waiting on
    /// macOS's login items service as it did (2026-12-07: the app hung on it).
    private func lookAtLoginItem() async {
        guard wanted, menuBar, atLogin else {
            loginItemOff = false
            return
        }
        loginItemOff = await LoginStart.offInSystemSettings()
    }

    /// Where a device finds this Mac, for typing in by hand when it isn't found by itself.
    @ViewBuilder
    private func address(_ status: SharingStatus?) -> some View {
        if let place = status?.whereToFind {
            VStack(alignment: .trailing, spacing: 2) {
                Text(place).monospacedDigit().textSelection(.enabled)
                Text("A device usually finds this Mac by itself. If not, type this into it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else if status?.on == true {
            Text("This Mac isn't on a home network").foregroundStyle(.secondary)
        } else if model.sharingNote == nil {
            ProgressView().controlSize(.small)
        }
    }

    private func row(_ device: SharingStatus.Device) -> some View {
        LabeledContent {
            Button("Remove…") { removing = device }
        } label: {
            Label(device.device, systemImage: device.symbol)
            Text(device.about())
        }
    }
}

/// The six-digit code a new video app types to be set up with every profile (2026-11-06).
/// Closing this takes the code away.
private struct AddDeviceSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            Text("Add a Device").font(.title3.weight(.semibold)).heading()
            Text(
                "On the new tablet or TV, open the video app's Settings → Sync, choose Set Up From "
                    + "Your Mac, and choose this Mac. Then type this code:"
            )
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            TimelineView(.periodic(from: .now, by: 1)) { moment in
                let left = Int(
                    (model.setupUntil ?? .distantPast).timeIntervalSince(moment.date).rounded(.up))
                VStack(spacing: 6) {
                    if let code = model.setupCode, left > 0 {
                        Text(code.spaced)
                            .font(.system(size: 46, weight: .semibold))
                            .monospacedDigit()
                            .textSelection(.enabled)
                        Text("It works once, for the next \(PairingCode.clock(left)).")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("That code has run out.").foregroundStyle(.secondary)
                    }
                }
            }
            Text(
                "Every profile here becomes an account on it, each paired with its own, and your "
                    + "plugins are copied to it."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("New Code") { model.addDevice() }
                Spacer()
                Button("Done") { model.stopPairing() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 6)
        }
        .padding(24)
        .frame(width: 400)
    }
}

/// The six-digit code a device types to be paired. Closing this takes the code away.
private struct PairDeviceSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            Text("Pair a Device").font(.title3.weight(.semibold)).heading()
            Text(
                "On the device, open the player's Sync page and choose this Mac. Then type "
                    + "this code:"
            )
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            TimelineView(.periodic(from: .now, by: 1)) { moment in
                let left = Int(
                    (model.pairingUntil ?? .distantPast).timeIntervalSince(moment.date)
                        .rounded(.up))
                if let code = model.pairingCode, left > 0 {
                    Text(code.spaced)
                        .font(.system(size: 46, weight: .semibold))
                        .monospacedDigit()
                        .textSelection(.enabled)
                    Text("It works once, for the next \(PairingCode.clock(left)).")
                        .foregroundStyle(.secondary)
                } else {
                    Text("That code has run out.").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("New Code") { model.pairDevice() }
                Spacer()
                Button("Done") { model.stopPairing() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 6)
        }
        .padding(24)
        .frame(width: 380)
    }
}
