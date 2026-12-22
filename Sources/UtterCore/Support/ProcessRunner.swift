import Foundation

public struct ProcessResult: Sendable {
    public var status: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool
}

public enum ProcessRunner {
    public static func run(
        _ executable: String, _ arguments: [String], environment: [String: String]? = nil, cwd: URL? = nil,
        stdin: String? = nil, timeout: TimeInterval = 20
    ) async -> ProcessResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: runSync(executable, arguments, environment: environment, cwd: cwd, stdin: stdin, timeout: timeout))
            }
        }
    }

    public static func runSync(
        _ executable: String, _ arguments: [String], environment: [String: String]? = nil, cwd: URL? = nil,
        stdin: String? = nil, timeout: TimeInterval = 20
    ) -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment ?? ShellEnvironment.shared.childEnvironment()
        process.currentDirectoryURL = cwd ?? Paths.workdir
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let input = Pipe()
        process.standardInput = stdin == nil ? FileHandle.nullDevice : input
        do { try process.run() } catch {
            return ProcessResult(status: -1, stdout: "", stderr: error.localizedDescription, timedOut: false)
        }
        if let stdin {
            input.fileHandleForWriting.write(Data(stdin.utf8))
            try? input.fileHandleForWriting.close()
        }
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter(); group.enter()
        DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        var timedOut = false
        if group.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            _ = group.wait(timeout: .now() + 2)
        }
        process.waitUntilExit()
        return ProcessResult(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self),
            timedOut: timedOut
        )
    }
}

/// A child process spoken to over newline-delimited JSON on stdin/stdout. Used to keep a
/// provider CLI warm so a dictation pays for the model call, not for the CLI booting.
public final class JSONLineProcess: @unchecked Sendable {
    public let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var waiters: [(id: UUID, predicate: ([String: Any]) -> Bool, continuation: CheckedContinuation<[String: Any], Error>)] = []
    private var backlog: [[String: Any]] = []
    private var abandoned: Set<UUID> = []
    private var exited = false
    public var onMessage: (([String: Any]) -> Void)?
    public private(set) var stderrTail = ""

    public struct Exited: Error, LocalizedError {
        public var stderr: String
        public var errorDescription: String? { stderr.isEmpty ? "process exited" : stderr }
    }

    public init(executable: String, arguments: [String], environment: [String: String], cwd: URL) throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = cwd
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            self?.ingest(chunk)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            guard let self else { return }
            self.lock.lock()
            self.stderrTail = String((self.stderrTail + String(decoding: chunk, as: UTF8.self)).suffix(4000))
            self.lock.unlock()
        }
        process.terminationHandler = { [weak self] _ in self?.didExit() }
        try process.run()
    }

    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return !exited && process.isRunning
    }

    public func send(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        var line = data
        line.append(0x0A)
        try stdinPipe.fileHandleForWriting.write(contentsOf: line)
    }

    /// Waits for the first message (including ones already received and not yet claimed)
    /// that matches `predicate`.
    public func next(timeout: TimeInterval, where predicate: @escaping ([String: Any]) -> Bool) async throws -> [String: Any] {
        let id = UUID()
        let timer = DispatchWorkItem { [weak self] in self?.fail(id, with: ProviderError.timedOut) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let index = backlog.firstIndex(where: predicate) {
                    let message = backlog.remove(at: index)
                    lock.unlock()
                    continuation.resume(returning: message)
                    return
                }
                if exited {
                    let tail = stderrTail
                    lock.unlock()
                    continuation.resume(throwing: Exited(stderr: tail))
                    return
                }
                if Task.isCancelled || abandoned.contains(id) {
                    abandoned.remove(id)
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.append((id, predicate, continuation))
                lock.unlock()
            }
        } onCancel: { [weak self] in
            self?.fail(id, with: CancellationError())
        }
    }

    private func fail(_ id: UUID, with error: Error) {
        lock.lock()
        guard let index = waiters.firstIndex(where: { $0.id == id }) else {
            abandoned.insert(id)
            lock.unlock()
            return
        }
        let waiter = waiters.remove(at: index)
        lock.unlock()
        waiter.continuation.resume(throwing: error)
    }

    public func terminate() {
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    deinit { terminate() }

    private func ingest(_ chunk: Data) {
        lock.lock()
        buffer.append(chunk)
        var messages: [[String: Any]] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty, let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            messages.append(object)
        }
        var resumes: [(CheckedContinuation<[String: Any], Error>, [String: Any])] = []
        for message in messages {
            if let index = waiters.firstIndex(where: { $0.predicate(message) }) {
                resumes.append((waiters.remove(at: index).continuation, message))
            } else {
                backlog.append(message)
                if backlog.count > 200 { backlog.removeFirst(backlog.count - 200) }
            }
        }
        lock.unlock()
        for message in messages { onMessage?(message) }
        for (continuation, message) in resumes { continuation.resume(returning: message) }
    }

    private func didExit() {
        lock.lock()
        exited = true
        let pending = waiters
        waiters.removeAll()
        let tail = stderrTail
        lock.unlock()
        for waiter in pending { waiter.continuation.resume(throwing: Exited(stderr: tail)) }
    }
}
