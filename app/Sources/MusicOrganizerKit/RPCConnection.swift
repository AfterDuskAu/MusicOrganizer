import Foundation

/// An error the engine answered with. `message` is plain English, written to be shown.
public struct RPCError: Error, LocalizedError, Equatable {
    public let code: Int
    public let message: String
    /// When it will be worth asking again, if the engine said (a refusal by the service).
    public let resumeAt: Date?
    /// The plugins were asked, and answered that they have none (`addon.details`): not that they couldn't be.
    public let hasNone: Bool

    /// A parameter the engine doesn't take (one from before it did).
    public static let invalidParams = -32602
    public static let locked = -32001
    /// The service is turning us away for now, and nothing is asked of it meanwhile.
    public static let paused = -32004
    public static let notFound = -32006
    public static let busy = -32007
    /// Not from the engine: the connection closed before an answer came.
    public static let closed = -1
    /// Not from the engine: it answered, and the app couldn't read what it said (`UnreadAnswer`).
    public static let unread = -2
    /// Not from the engine: it closed with what was asked for begun, which it finishes by itself the
    /// next time the library is open (2026-12-28: it was said not to have worked, and then was done).
    public static let leftForLater = -3

    public init(code: Int, message: String, resumeAt: Date? = nil, hasNone: Bool = false) {
        self.code = code
        self.message = message
        self.resumeAt = resumeAt
        self.hasNone = hasNone
    }

    public var errorDescription: String? { message }

    /// An error met while waiting for something the engine had taken on.
    public static func whileWaiting(_ error: Error) -> Error {
        guard let error = error as? RPCError, error.code == closed else { return error }
        return RPCError(
            code: leftForLater,
            message: "Bear Media's engine stopped before it was finished. The rest is done by itself once "
                + "your library is open again.")
    }
}

/// JSON-RPC 2.0, one JSON object per line (docs/ENGINE_API.md section 2), over a pair of
/// file handles: the engine's stdin and stdout in the app, plain pipes in tests.
public final class RPCConnection: @unchecked Sendable {
    public typealias Notification = @Sendable (_ method: String, _ params: [String: Any]) -> Void

    private let input: FileHandle  // we write requests here
    private let output: FileHandle  // and read answers here
    /// Who is waiting for which answer. Held only for a moment, never while writing.
    private let lock = NSLock()
    /// One request written at a time, so two never mix on the line. Never the lock above
    /// (2026-11-10): a request is written while the engine may be busy writing an answer,
    /// and the engine reads the next request only once that answer has been read. Writing
    /// a long request (a profile's watching) under the lock the reader needs to hand an
    /// answer over kept both sides waiting for each other for good, the app on its loading
    /// screen (the owner: "doesn't open past loading screen").
    private let writing = NSLock()
    private var nextID = 0
    private var waiting: [Int: CheckedContinuation<Data, Error>] = [:]
    private var closed = false
    /// `close()` was asked (held under `lock`), and our end really is closed (held under
    /// `writing`). Apart, so a request already on its way when the engine is stopped is never
    /// written to a closed handle: Foundation answers that with an Objective-C exception, which
    /// no `try` catches, and the app stopped (2026-12-24, switching profiles quickly: a request
    /// asked of the engine just before it was stopped went on to be written just after).
    private var closeAsked = false
    private var inputClosed = false
    private var onNotification: Notification?
    private var onClose: (@Sendable () -> Void)?

    public init(writeTo input: FileHandle, readFrom output: FileHandle) {
        self.input = input
        self.output = output
    }

    /// Start reading. `onNotification` and `onClose` are called on a background thread.
    public func start(onNotification: Notification? = nil, onClose: (@Sendable () -> Void)? = nil) {
        self.onNotification = onNotification
        self.onClose = onClose
        let thread = Thread { [weak self] in self?.readLoop() }
        thread.name = "engine-reader"
        thread.start()
    }

    /// Send a request and wait for its result, as raw JSON.
    public func call(_ method: String, _ params: [String: Any] = [:]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if closed {
                lock.unlock()
                continuation.resume(throwing: Self.closedError)
                return
            }
            nextID += 1
            let id = nextID
            waiting[id] = continuation
            lock.unlock()
            let request: [String: Any] = [
                "jsonrpc": "2.0", "id": id, "method": method, "params": params,
            ]
            do {
                var line = try JSONSerialization.data(withJSONObject: request)
                line.append(0x0A)
                try write(line)
            } catch {
                if let waiter = take(id) { waiter.resume(throwing: Self.closedError) }
            }
        }
    }

    /// Send a request and decode its result. Keys like `duration_s` become `durationS`. An answer
    /// that can't be read is logged, and thrown in words a person can use (`UnreadAnswer`).
    public func call<T: Decodable>(
        _ method: String, _ params: [String: Any] = [:], as type: T.Type
    ) async throws -> T {
        let data = try await call(method, params)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw UnreadAnswer.error(method, error)
        }
    }

    /// Send a request without waiting for its answer: for the last thing said as the app
    /// closes, when nothing will be left to hear the answer. The engine deals with its
    /// requests in the order they were sent, so one sent before `close()` is done
    /// before the engine stops. False when it couldn't be sent: the engine has gone already.
    @discardableResult
    public func tell(_ method: String, _ params: [String: Any] = [:]) -> Bool {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return false
        }
        nextID += 1
        let id = nextID
        lock.unlock()
        let request: [String: Any] = [
            "jsonrpc": "2.0", "id": id, "method": method, "params": params,
        ]
        guard var line = try? JSONSerialization.data(withJSONObject: request) else { return false }
        line.append(0x0A)
        do { try write(line) } catch { return false }
        return true
    }

    /// Close our end. The engine takes its stdin closing as "shut down cleanly". A request being
    /// written meanwhile is finished first, and its writer closes it then: this never waits for
    /// it (a long one to an engine that has stopped reading could keep the window waiting).
    public func close() {
        lock.lock()
        closeAsked = true
        lock.unlock()
        guard writing.try() else { return }
        closeIfAsked()
        writing.unlock()
    }

    /// One line written, never once our end has been closed or asked to be: `closedError` then.
    private func write(_ line: Data) throws {
        // Asked to close already: said at once, not after waiting for a long write to finish.
        lock.lock()
        let early = closeAsked
        lock.unlock()
        if early { throw Self.closedError }
        writing.lock()
        defer { doneWriting() }
        lock.lock()
        let asked = closeAsked
        lock.unlock()
        if asked { throw Self.closedError }
        try input.write(contentsOf: line)
    }

    /// `writing` let go of, our end closed first if that's been asked. A close asked after that
    /// look, while this writer still held `writing`, found it held and left the closing to it: so
    /// it looks again once it has let go, and closes then if nobody else holds it (whoever does
    /// looks again too, after letting go). Without this the engine was never told to stop
    /// (2026-12-24, read by the main chat: the old engine went on after a profile switch).
    private func doneWriting() {
        closeIfAsked()
        betweenLookAndLetGo?()
        writing.unlock()
        lock.lock()
        let asked = closeAsked
        lock.unlock()
        if asked, writing.try() {
            closeIfAsked()
            writing.unlock()
        }
    }

    /// Tests only: run between a writer's look for a close and its letting go of `writing`, the
    /// moment a close can come and find `writing` held.
    var betweenLookAndLetGo: (() -> Void)?

    /// Our end closed, if that's been asked and it isn't yet. Only under `writing`.
    private func closeIfAsked() {
        lock.lock()
        let asked = closeAsked
        lock.unlock()
        guard asked, !inputClosed else { return }
        inputClosed = true
        try? input.close()
    }

    private static let closedError = RPCError(
        code: RPCError.closed, message: "The engine stopped before it answered.")

    private func take(_ id: Int) -> CheckedContinuation<Data, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return waiting.removeValue(forKey: id)
    }

    private func readLoop() {
        var lines = LineBuffer()
        // Each piece in a pool of its own (2026-12-23): a thread's own pool is emptied only when
        // the thread ends, and this one ends with the app, so everything Foundation made of every
        // answer ever read (its bytes, its dictionaries, its words) stayed in memory. After a day
        // and a half the app held 4.4 GB, 3.8 of it that.
        while autoreleasepool(invoking: { () -> Bool in
            let chunk = output.availableData
            if chunk.isEmpty { return false }  // end of file: the engine has gone
            for line in lines.add(chunk) { handle(line) }
            return true
        }) {}
        lock.lock()
        closed = true
        let left = waiting
        waiting = [:]
        lock.unlock()
        for waiter in left.values { waiter.resume(throwing: Self.closedError) }
        onClose?()
    }

    private static let theName = Data("YouTube".utf8)
    /// "Add-on", however it's written: the app's word is plugin.
    private static let addOn = Data("dd-on".utf8)

    /// An answer cut out of its line as the engine writes it, `{"jsonrpc": "2.0", "id": 7,
    /// "result": …}`, with nothing read of it (2026-12-23): it was read whole, written out again
    /// and read a third time by whoever asked, which for the list of every song is a megabyte
    /// each time. Nil for anything else (a problem, something said unasked), read as before.
    static func cut(_ line: Data) -> (id: Int, result: Data)? {
        guard line.starts(with: answerStart), line.last == UInt8(ascii: "}") else { return nil }
        var at = line.startIndex + answerStart.count
        var id = 0
        let firstDigit = at
        while at < line.endIndex, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(line[at]), at - firstDigit < 15 {
            id = id * 10 + Int(line[at] - UInt8(ascii: "0"))
            at += 1
        }
        guard at > firstDigit, line[at...].starts(with: answerMiddle) else { return nil }
        at += answerMiddle.count
        guard at < line.endIndex - 1 else { return nil }
        return (id, Data(line[at..<(line.endIndex - 1)]))
    }

    private static let answerStart = Data(#"{"jsonrpc": "2.0", "id": "#.utf8)
    private static let answerMiddle = Data(#", "result": "#.utf8)

    private func handle(_ line: Data) {
        // Nearly every answer has nothing to reword: those aren't walked through at all.
        let named = line.range(of: Self.theName) != nil || line.range(of: Self.addOn) != nil
        if !named, let (id, result) = Self.cut(line) {
            take(id)?.resume(returning: result)
            return
        }
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
        else { return }
        guard let id = message["id"] as? Int else {
            if let method = message["method"] as? String {
                let given = message["params"] ?? [:]
                let params = (named ? Wording.plain(answer: given) : given) as? [String: Any]
                onNotification?(method, params ?? [:])
            }
            return
        }
        guard let waiter = take(id) else { return }
        if let error = message["error"] as? [String: Any] {
            let more = error["data"] as? [String: Any]
            waiter.resume(throwing: RPCError(
                code: error["code"] as? Int ?? 0,
                message: Wording.plain(
                    error["message"] as? String ?? "The engine reported a problem."),
                resumeAt: engineDate(more?["resume_at"] as? String), hasNone: more?["has_none"] as? Bool == true))
            return
        }
        // The engine's sentences are put into the app's words on the way in.
        let given = message["result"] ?? NSNull()
        let result = named ? Wording.plain(answer: given) : given
        do {
            waiter.resume(returning: try JSONSerialization.data(
                withJSONObject: result, options: [.fragmentsAllowed]))
        } catch {
            waiter.resume(throwing: error)
        }
    }
}

/// What has arrived from the engine, cut into its lines (one answer is one line).
///
/// Only the piece that has just arrived is looked through for a line's end. Looking
/// through everything waiting each time, as was done until 2026-10-09, made one long
/// answer slow to read in a way that grew with its length squared: the list of every
/// song is a megabyte and arrives in dozens of pieces, and reading it took the app
/// about a second at every opening.
struct LineBuffer {
    private var waiting = Data()

    /// Add what has just arrived; the whole lines there now are given back, in order,
    /// without their line ends (an empty line is left out).
    mutating func add(_ chunk: Data) -> [Data] {
        var lines: [Data] = []
        // Nothing before this point holds a line's end: it was looked through already.
        var from = waiting.count
        waiting.append(chunk)
        while let end = waiting[from...].firstIndex(of: 0x0A) {
            let line = waiting.subdata(in: 0..<end)
            waiting.removeSubrange(0...end)
            from = 0
            if !line.isEmpty { lines.append(line) }
        }
        return lines
    }
}
