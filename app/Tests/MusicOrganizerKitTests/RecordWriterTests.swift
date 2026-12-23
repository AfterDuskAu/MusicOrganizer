import XCTest

@testable import MusicOrganizerKit

/// The records written on another thread (2026-12-24): handing one over never waits, and an old
/// value never lands on top of a newer one.
final class RecordWriterTests: XCTestCase {
    /// What was written, in order.
    private final class Paper: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func write(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    /// A writer in the middle of a slow write of `a`, let go by `letGo`.
    private func busy(_ paper: Paper) -> (writer: RecordWriter, letGo: DispatchSemaphore) {
        let (begun, letGo) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let writer = RecordWriter(priority: .userInitiated)
        writer.add(["a": {
            begun.signal()
            letGo.wait()
            paper.write("a1")
        }])
        XCTAssertEqual(begun.wait(timeout: .now() + 20), .success)
        return (writer, letGo)
    }

    func testHandingOneOverNeverWaitsAndTheNewestComesLast() {
        let paper = Paper()
        let (writer, letGo) = busy(paper)
        // The slow one is still being written, and nobody lets it go until these are handed over.
        writer.add(["a": { paper.write("a2") }])
        writer.add(["a": { paper.write("a3") }])
        XCTAssertEqual(paper.all, [])
        letGo.signal()
        let end = Date().addingTimeInterval(20)
        while paper.all.count < 2, Date() < end { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(paper.all, ["a1", "a3"])
        // And it begins again for what comes after it has stopped.
        Thread.sleep(forTimeInterval: 0.05)
        writer.add(["b": { paper.write("b") }])
        while paper.all.count < 3, Date() < end { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(paper.all, ["a1", "a3", "b"])
    }

    func testWhatsTakenBackIsTheNewestAndComesAfterTheOneBeingWritten() {
        let paper = Paper()
        let (writer, letGo) = busy(paper)
        writer.add(["a": { paper.write("a2") }, "b": { paper.write("b1") }])
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { letGo.signal() }
        for write in writer.takeBack(with: ["a": { paper.write("a3") }], most: 20) { write() }
        XCTAssertEqual(paper.all.first, "a1")
        XCTAssertEqual(Set(paper.all.dropFirst()), ["a3", "b1"])
        XCTAssertEqual(paper.all.count, 3)
        XCTAssertTrue(writer.takeBack().isEmpty)
    }

    func testAWriteThatNeverEndsIsWaitedForOnlySoLong() {
        let paper = Paper()
        let (writer, letGo) = busy(paper)
        let start = Date()
        XCTAssertEqual(writer.takeBack(with: ["c": {}], most: 0.1).count, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        letGo.signal()
    }
}
