import Foundation

/// Something looked at again and again, a moment apart, until it's stopped (a save's progress, say).
/// What each round finds is shown only while it hasn't been stopped: a round already under way
/// when it's stopped (waiting out its moment, or waiting on a question it asked) shows nothing.
///
/// 2026-12-24, the unseen look at the joined app: the browser window's Stop said "Stopped.", and the
/// round of its progress that was asking the engine just then put "Saving: 18%" back over it, for
/// good. `while !Task.isCancelled` only looks before a round starts, and `try? await Task.sleep`
/// ends early when it's stopped without saying so.
public enum Rounds {
    @MainActor
    public static func start<Found>(
        every interval: Duration = .seconds(1),
        find: @escaping @MainActor () async -> Found?,
        show: @escaping @MainActor (Found) -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            while true {
                do { try await Task.sleep(for: interval) } catch { return }
                let found = await find()
                if Task.isCancelled { return }
                if let found { show(found) }
            }
        }
    }
}
