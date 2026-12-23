import Foundation
import MusicOrganizerKit

/// The profile's records written off the main thread, a moment after they change (2026-11-14,
/// as the iPad has it since 2026-11-13). Every Mark as Watched wrote the whole of what's been
/// watched out as JSON where it stood — for the owner's six thousand that is ten to twenty
/// milliseconds of the main thread for one click, and a series' card wrote the progress of
/// every series out again on top of it. Now the record is kept here and written a quarter of a
/// second later, on another thread, each kind of record only once however many times it changed
/// meanwhile.
///
/// **Nothing is ever lost by the wait.** What's waiting is written at once:
///
/// - before the app quits (`AppModel.start` watches macOS's own notice);
/// - before a profile is left, so what it has watched goes into its own settings and never
///   into the next profile's (`AppModel.switchProfile`);
/// - before anything reads the settings themselves rather than the records in memory: a
///   profile's export (`SettingsCarrier.pack`), an import putting one back;
/// - before a paired video app is given this profile's watching (`AppModel.giveWatching`).
///
/// Reading is unchanged: the records in memory are the app's own, and the settings are only how
/// they come back next time.
///
/// A record that's a small file of its own (where the film playing has got to) goes apart
/// (2026-12-24): the start-up disk may take a second over one, and nothing on the screen waits.
@MainActor
final class Records {
    /// What's waiting to be written, by its key: the newest value only.
    private var waiting: [String: RecordWriter.Write] = [:]
    private var waitingFiles: [String: RecordWriter.Write] = [:]
    private var soon: Task<Void, Never>?
    /// The other threads' writing: the settings', and the files'.
    private let settings = RecordWriter(priority: .userInitiated)
    private let files = RecordWriter(priority: .utility)
    /// How long a change waits for others to join it.
    static let after: Duration = .milliseconds(250)

    /// Write this record soon. `key` is the record's own key, so a second change to the same
    /// record before it's written takes the place of the first. `toFile` for one that's a file.
    func save(_ key: String, toFile: Bool = false, _ write: @escaping RecordWriter.Write) {
        if toFile { waitingFiles[key] = write } else { waiting[key] = write }
        guard soon == nil else { return }
        soon = Task { [weak self] in
            try? await Task.sleep(for: Self.after)
            guard let self, !Task.isCancelled else { return }
            self.soon = nil
            // Off the main thread: UserDefaults may be written from any thread, and making the
            // JSON of what's been watched (thousands of ids) is most of the work.
            self.settings.add(self.waiting)
            self.waiting = [:]
            self.writeFiles()
        }
    }

    /// Everything waiting, written now, here and not on another thread: a flush is the app
    /// about to quit, leave a profile or read the settings themselves, and work handed to
    /// another thread might not be done by then. What another thread was handed before is taken
    /// back, and the one record it's in the middle of waited for (2026-12-24, a reader: it could
    /// land after a profile was left, under the next one's keys). Safe to call at any time, and
    /// nothing at all when nothing waits. The files are only waited for when the app is `quitting`.
    func flush(quitting: Bool = false) {
        soon?.cancel()
        soon = nil
        let writes = settings.takeBack(with: waiting)
        waiting = [:]
        for write in writes { write() }
        guard quitting else { return writeFiles() }
        let left = files.takeBack(with: waitingFiles, most: 2)
        waitingFiles = [:]
        for write in left { write() }
    }

    private func writeFiles() {
        files.add(waitingFiles)
        waitingFiles = [:]
    }
}
