import Foundation

/// Writes handed to another thread, each by its record's key, one after another. Handing one over
/// never waits, whatever is being written: a newer write of a record takes the place of one that
/// hasn't begun, and otherwise comes after it, so an old value never lands on top of a newer one
/// (2026-12-24). They can be taken back (`takeBack`) by whoever needs them written now.
public final class RecordWriter: @unchecked Sendable {
    public typealias Write = @Sendable () -> Void

    private let lock = NSCondition()
    private let priority: TaskPriority
    private var left: [String: Write] = [:]
    /// The thread is there, going through `left`.
    private var isRunning = false
    /// It's in the middle of one.
    private var isWriting = false

    public init(priority: TaskPriority) { self.priority = priority }

    public func add(_ writes: [String: Write]) {
        guard !writes.isEmpty else { return }
        let starts = lock.withLock {
            left.merge(writes) { _, newer in newer }
            defer { isRunning = true }
            return !isRunning
        }
        if starts { Task.detached(priority: priority) { self.run() } }
    }

    /// What hasn't begun, with `newer` put over it, for the caller to write; and the one being
    /// written is waited for first, `most` seconds at the longest.
    public func takeBack(with newer: [String: Write] = [:], most: TimeInterval = 10) -> [Write] {
        lock.withLock {
            let taken = left.merging(newer) { _, newer in newer }
            left = [:]
            let end = Date().addingTimeInterval(most)
            while isWriting, lock.wait(until: end) {}
            return Array(taken.values)
        }
    }

    private func run() {
        while let write = next() {
            write()
            lock.withLock {
                isWriting = false
                lock.broadcast()
            }
        }
    }

    private func next() -> Write? {
        lock.withLock {
            guard let key = left.keys.first else {
                isRunning = false
                return nil
            }
            isWriting = true
            return left.removeValue(forKey: key)
        }
    }
}
