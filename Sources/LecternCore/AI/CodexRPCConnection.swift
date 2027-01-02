import Darwin
import Foundation

/// One app-server per attempt: no shared model state or conversations can leak
/// between concurrent jobs. The single async consumer drives a bidirectional pipe.
final class CodexRPCConnection: @unchecked Sendable {
    private let process = Process()
    private let stdin = Pipe()
    private let stdout = Pipe()
    private let stderr = Pipe()
    private let lock = NSRecursiveLock()
    private let writeLock = NSLock()
    private let executable: URL
    private let directory: URL
    private let codexHome: URL
    private let timeout: TimeInterval
    private let trace: AIInteractionTrace?
    private static let capacity = 2_048
    private struct PendingLine {
        let data: Data
        let offeredAt: UInt64
    }

    // Keep the consumer independent of the pipe lock held across whole chunks.
    private let metricsLock = NSLock()
    private var metrics = QueueMetrics()
    var queueMetrics: QueueMetrics { metricsLock.withLock { metrics } }

    struct Timing {
        private(set) var count = 0
        private(set) var total: UInt64 = 0
        private(set) var peak: UInt64 = 0

        mutating func add(_ elapsed: UInt64) {
            count += 1
            total += elapsed
            peak = max(peak, elapsed)
        }

        var fields: [String: Any] { ["count": count, "totalNs": total, "peakNs": peak] }
    }

    struct QueueMetrics {
        var enqueued = 0
        var peakPendingAtEnqueue = 0
        var dropped = 0
        var processed = 0
        var compact = Timing()
        var queueWait = Timing()
        var decode = Timing()
        var traceWrite = Timing()
        var turnHandling = Timing()
        var pending: Int { enqueued - queueWait.count }

        var counts: [String: Int] {
            ["capacity": capacity, "enqueued": enqueued, "pending": pending,
             "peakPendingAtEnqueue": peakPendingAtEnqueue, "dropped": dropped, "processed": processed]
        }

        var fields: [String: Any] {
            var result: [String: Any] = counts
            result["wireCompaction"] = compact.fields
            result["offerToDequeue"] = queueWait.fields
            result["jsonDecode"] = decode.fields
            result["receivedTrace"] = traceWrite.fields
            result["turnHandling"] = turnHandling.fields
            return result
        }
    }

    func recordTurnHandling(since start: UInt64) {
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        metricsLock.withLock { metrics.turnHandling.add(elapsed) }
    }

    private let stream: AsyncThrowingStream<PendingLine, Error>
    private let continuation: AsyncThrowingStream<PendingLine, Error>.Continuation
    private var iterator: AsyncThrowingStream<PendingLine, Error>.Iterator
    private var backlog: [[String: Any]] = []
    private var buffer = Data()
    private var stderrTail = Data()
    private var receivedBytes = 0
    private var retainedBytes = 0
    private var nextID = 0
    private var started = false
    private var exited = false
    private var outputClosed = false
    private var stopping = false
    private var cancelled = false
    private var timeoutItem: DispatchWorkItem?
    private let byteLimit = 64 * 1_024 * 1_024
    private let lineLimit = 16 * 1_024 * 1_024
    // Codex echoes user images and dynamic-tool output in item/turn notifications.
    // Bound the wire separately, then apply response limits after removing echoes.
    private let wireLineLimit = 128 * 1_024 * 1_024
    private let wireByteLimit = 512 * 1_024 * 1_024

    static var defaultHome: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lectern/Codex", isDirectory: true)
    }

    init(executable: URL, directory: URL, timeout: TimeInterval, trace: AIInteractionTrace?, codexHome: URL? = nil) {
        self.executable = executable
        self.directory = directory
        self.timeout = timeout
        self.trace = trace
        self.codexHome = codexHome ?? Self.defaultHome
        let pair = AsyncThrowingStream<PendingLine, Error>.makeStream(bufferingPolicy: .bufferingOldest(Self.capacity))
        stream = pair.stream
        continuation = pair.continuation
        iterator = pair.stream.makeAsyncIterator()
    }

    func start(allowsWebSearch: Bool = false) throws {
        try Task.checkCancellation()
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw AIError.configuration("Codex was not found at \(executable.path). Install Codex or choose its executable in AI settings.")
        }
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        process.executableURL = executable
        process.currentDirectoryURL = directory
        let webSearchMode = allowsWebSearch ? "live" : "disabled"
        var overrides = ["model_provider=\"openai\"", "forced_login_method=\"chatgpt\"", "features.shell_tool=false",
                         "features.view_image=false", "features.apps=false", "features.multi_agent=false", "features.hooks=false",
                         "features.memories=false", "features.remote_plugin=false", "web_search=\"\(webSearchMode)\"",
                         "project_doc_max_bytes=0", "history.persistence=\"none\"", "notify=[]", "mcp_servers={}"]
        if CodexCLIProvider.standardService { overrides += ["service_tier=\"default\"", "features.fast_mode=false"] }
        process.arguments = ["app-server", "--listen", "stdio://"] + overrides.flatMap { ["-c", $0] }
        // The engine owns this isolated login profile. Never inherit API credentials,
        // provider overrides, personal Codex configuration, or an alternate CODEX_HOME.
        let inherited = ProcessInfo.processInfo.environment
        let allowed = ["HOME", "USER", "LOGNAME", "PATH", "TMPDIR", "LANG", "LC_ALL", "SHELL", "SSL_CERT_FILE", "SSL_CERT_DIR"]
        var environment = Dictionary(uniqueKeysWithValues: allowed.compactMap { key in inherited[key].map { (key, $0) } })
        environment["CODEX_HOME"] = codexHome.path
        process.environment = environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { self?.endOutput() } else { self?.receive(data) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.receiveStderr(data)
        }
        process.terminationHandler = { [weak self] process in
            AIChildProcesses.unregister(process.processIdentifier)
            self?.didExit()
        }
        trace?.writeJSON("codex-invocation.json", ["executable": executable.path,
            "resolvedExecutable": executable.resolvingSymlinksInPath().path,
            "arguments": process.arguments ?? [], "workingDirectory": directory.path,
            "codexHome": codexHome.path, "timeoutSeconds": timeout])
        do {
            try process.run()
            AIChildProcesses.register(process)
            lock.withLock { started = true }
            trace?.record("process_started", ["process": "codex", "pid": process.processIdentifier])
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            continuation.finish(throwing: AIError.configuration("Codex could not start: \(error.localizedDescription)"))
            throw AIError.configuration("Codex could not start: \(error.localizedDescription)")
        }
        let timer = DispatchWorkItem { [weak self] in
            self?.fail(AIError.limit("Codex exceeded the \(Int(self?.timeout ?? 0)) second time limit."), reason: "timeout")
        }
        lock.withLock { timeoutItem = timer }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timer)
        if Task.isCancelled || lock.withLock({ cancelled }) { cancel() }
    }

    func initialize() async throws {
        _ = try await call("initialize", ["clientInfo": ["name": "lectern", "title": "Lectern", "version": "1.0"],
                                          "capabilities": ["experimentalApi": true]])
        try send(["method": "initialized"])
    }

    func sendRequest(_ method: String, _ params: [String: Any]) throws -> Int {
        let id = lock.withLock { nextID += 1; return nextID }
        try send(["id": id, "method": method, "params": params])
        return id
    }

    func call(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        let id = try sendRequest(method, params)
        var early: [[String: Any]] = []
        defer { backlog.insert(contentsOf: early, at: 0) }
        while let message = try await next() {
            if message["id"] as? Int == id, message["method"] == nil {
                try Self.checkError(message)
                return message["result"] as? [String: Any] ?? [:]
            }
            // A startup approval or unsupported request must not stall indefinitely.
            if let incomingID = message["id"], message["method"] != nil {
                try send(["id": incomingID, "error": ["code": -32601, "message": "Unsupported operation in Lectern."]])
            } else {
                guard early.count < 256 else { throw AIError.limit("Codex sent too many messages before replying.") }
                early.append(message)
            }
        }
        throw AIError.transport("Codex closed before replying to \(method).")
    }

    static func checkError(_ message: [String: Any]) throws {
        if let error = message["error"] as? [String: Any] {
            throw CodexCLIProvider.codexError(error["message"] as? String ?? "Codex rejected the request.")
        }
    }

    func send(_ message: [String: Any]) throws {
        try Task.checkCancellation()
        let data = try JSONSerialization.data(withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes]) + Data([10])
        // Parse before logging: image data URLs and credential fields are stripped by
        // the shared trace's structured sanitizer, never dumped as raw stdin bytes.
        trace?.writeJSONLine("codex-rpc-sent.jsonl", message)
        try writeLock.withLock {
            guard lock.withLock({ started && !exited && !stopping }) else { throw AIError.transport("Codex is no longer connected.") }
            do { try stdin.fileHandleForWriting.write(contentsOf: data) }
            catch { throw AIError.transport("Could not send a request to Codex: \(error.localizedDescription)") }
        }
    }

    /// Only the interaction's single driver calls next/call; pipe callbacks only yield timestamped lines.
    func next() async throws -> [String: Any]? {
        try Task.checkCancellation()
        if !backlog.isEmpty { return backlog.removeFirst() }
        let pendingLine = try await iterator.next()
        // A cancelled iterator may return nil. Count delivered lines even if
        // cancellation prevents decoding, and never count startup replays twice.
        guard let pendingLine else { try Task.checkCancellation(); return nil }
        let dequeued = DispatchTime.now().uptimeNanoseconds
        metricsLock.withLock { metrics.queueWait.add(dequeued - pendingLine.offeredAt) }
        try Task.checkCancellation()
        let line = pendingLine.data
        let start = DispatchTime.now().uptimeNanoseconds
        let decoded = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
        let end = DispatchTime.now().uptimeNanoseconds
        guard let message = decoded else {
            metricsLock.withLock { metrics.decode.add(end - start) }
            trace?.writeText("codex-malformed-output.txt", String(decoding: line, as: UTF8.self))
            throw AIError.invalidResponse("Codex sent an invalid JSON-RPC message.")
        }
        trace?.writeJSONLine("codex-rpc-received.jsonl", message)
        let traced = DispatchTime.now().uptimeNanoseconds
        metricsLock.withLock {
            metrics.decode.add(end - start)
            if trace != nil { metrics.traceWrite.add(traced - end) }
            metrics.processed += 1
        }
        return message
    }

    func cancel() {
        lock.withLock { cancelled = true }
        fail(CancellationError(), reason: "cancelled")
    }

    func shutdown() async {
        lock.withLock { timeoutItem?.cancel(); timeoutItem = nil }
        stop()
        // Cleanup must also wait when the caller is cancelled. Sleeping in that
        // cancelled task would return immediately and close the trace before exit.
        await Task.detached { [self] in
            for _ in 0..<100 {
                if lock.withLock({ !started || (exited && outputClosed) }) { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            let pid = lock.withLock { started && !exited ? process.processIdentifier : 0 }
            if pid > 0 {
                _ = kill(pid, SIGKILL)
                for _ in 0..<50 {
                    if lock.withLock({ exited && outputClosed }) { break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }.value
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        trace?.flush("codex-stderr.txt")
        trace?.writeJSON("codex-exit.json", lock.withLock {
            ["pid": started ? process.processIdentifier : 0, "exited": exited, "outputClosed": outputClosed,
             "terminationStatus": exited ? process.terminationStatus : -1, "cancelled": cancelled,
             "receivedBytes": receivedBytes, "retainedBytes": retainedBytes, "queue": queueMetrics.fields] as [String: Any]
        })
        continuation.finish()
    }

    private func stop() {
        let pid: Int32 = lock.withLock {
            stopping = true
            return started && !exited ? process.processIdentifier : 0
        }
        if pid > 0 { _ = kill(pid, SIGTERM) }
        try? stdin.fileHandleForWriting.close()
    }

    private func fail(_ error: Error, reason: String) {
        trace?.record("codex_connection_stopped", ["reason": reason, "queue": queueMetrics.counts])
        continuation.finish(throwing: error)
        stop()
    }

    func receive(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        guard !stopping else { return }
        receivedBytes += data.count
        guard receivedBytes <= wireByteLimit else {
            fail(AIError.limit("Codex traffic exceeded the 512 MiB interaction limit."), reason: "wire_limit"); return
        }
        // Scan only new bytes. Rescanning an accumulating base64 line on every
        // pipe callback makes large lecture inputs quadratic to receive.
        var start = data.startIndex
        while start < data.endIndex {
            let newline = data[start...].firstIndex(of: 10)
            let end = newline ?? data.endIndex
            guard buffer.count + data.distance(from: start, to: end) <= wireLineLimit else {
                fail(AIError.limit("A Codex wire message exceeded 128 MiB."), reason: "wire_message_limit"); return
            }
            buffer.append(data[start..<end])
            guard let newline else { return }
            guard yieldMessage(buffer) else { buffer.removeAll(); return }
            buffer.removeAll(keepingCapacity: true)
            start = data.index(after: newline)
        }
    }

    /// Input/tool-result echoes are not model output. Preserve all requests,
    /// answers, usage, errors and completion status; remove only unused payloads.
    private func compactEchoes(_ line: Data) -> Data {
        guard var message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              message["id"] == nil,
              let method = message["method"] as? String,
              var params = message["params"] as? [String: Any] else { return line }
        switch method {
        case "item/started", "item/completed":
            guard var item = params["item"] as? [String: Any] else { return line }
            switch item["type"] as? String {
            case "userMessage": item["content"] = []
            case "dynamicToolCall": item.removeValue(forKey: "contentItems")
            default: return line
            }
            params["item"] = item
        case "turn/started", "turn/completed":
            guard var turn = params["turn"] as? [String: Any] else { return line }
            turn["items"] = []
            params["turn"] = turn
        default: return line
        }
        message["params"] = params
        guard let compacted = try? JSONSerialization.data(withJSONObject: message) else { return line }
        if line.count > lineLimit {
            trace?.record("codex_input_echo_compacted", ["method": method, "wireBytes": line.count,
                                                         "retainedBytes": compacted.count])
        }
        return compacted
    }

    private func yieldMessage(_ raw: Data) -> Bool {
        guard !raw.isEmpty else { return true }
        let start = DispatchTime.now().uptimeNanoseconds
        let line = compactEchoes(raw)
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        metricsLock.withLock { metrics.compact.add(elapsed) }
        guard line.count <= lineLimit else {
            fail(AIError.limit("A Codex response message exceeded 16 MiB."), reason: "message_limit"); return false
        }
        retainedBytes += line.count
        guard retainedBytes <= byteLimit else {
            fail(AIError.limit("Codex output exceeded the 64 MiB interaction limit."), reason: "output_limit"); return false
        }
        let result = metricsLock.withLock {
            let result = continuation.yield(PendingLine(data: line, offeredAt: DispatchTime.now().uptimeNanoseconds))
            switch result {
            case .enqueued(let remaining):
                metrics.enqueued += 1
                metrics.peakPendingAtEnqueue = max(metrics.peakPendingAtEnqueue, Self.capacity - remaining)
            case .dropped: metrics.dropped += 1
            case .terminated: break
            @unknown default: break
            }
            return result
        }
        if case .dropped = result {
            fail(AIError.limit("Codex output exceeded the pending message limit."), reason: "queue_limit"); return false
        }
        return true
    }

    private func endOutput() {
        lock.lock(); defer { lock.unlock() }
        outputClosed = true
        if !stopping { _ = yieldMessage(buffer) }
        buffer.removeAll()
        finishIfClosed()
    }

    private func receiveStderr(_ data: Data) {
        lock.withLock {
            trace?.appendBytes("codex-stderr.txt", data)
            stderrTail.append(data)
            if stderrTail.count > 16_384 { stderrTail.removeFirst(stderrTail.count - 16_384) }
        }
    }

    private func didExit() {
        lock.withLock {
            exited = true
            trace?.record("process_exited", ["process": "codex", "terminationStatus": process.terminationStatus])
            finishIfClosed()
        }
    }

    private func finishIfClosed() {
        guard exited, outputClosed else { return }
        if stopping { continuation.finish(); return }
        // A normal process exit is still not proof that a model turn completed.
        let detail = String(decoding: stderrTail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        continuation.finish(throwing: AIError.transport("Codex disconnected (exit \(process.terminationStatus))." + (detail.isEmpty ? "" : " \(detail)")))
    }
}
