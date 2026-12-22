import Foundation

/// Runs cleanup through the user's own Codex CLI (ChatGPT plan or API key). Codex is
/// driven through `codex app-server`, kept running, with one spare thread created ahead
/// of time: a fresh thread spends about 3 s starting the user's MCP servers and skills on
/// its first turn, so the spare absorbs that while the user is still talking.
public final class CodexProvider: LLMProvider, @unchecked Sendable {
    public let id = ProviderID.codex

    private let lock = NSLock()
    private var server: JSONLineProcess?
    private var serverModel: String?
    private var starting: Task<JSONLineProcess, Error>?
    private var startingModel: String?
    private var spareThread: Task<String, Error>?
    private var nextID = 0
    public private(set) var lastModel: String?
    private let baseInstructions = PromptBuilder.cleanupSystemPrompt

    public init() {}

    var executable: String? { ShellEnvironment.shared.which("codex") }

    public func detect() async -> ProviderStatus {
        guard let exe = executable else { return ProviderStatus(id: id, state: .notInstalled) }
        let version = await ProcessRunner.run(exe, ["--version"], timeout: 8).stdout.trimmed
        let status = await ProcessRunner.run(exe, ["login", "status"], timeout: 10)
        let text = (status.stdout + "\n" + status.stderr).lowercased()
        let model = Self.pickFastModel()
        if text.contains("logged in using chatgpt") {
            return ProviderStatus(id: id, state: .ready(detail: "Signed in with ChatGPT"), model: model, executable: exe, version: version)
        }
        if text.contains("logged in using an api key") || text.contains("api key") && text.contains("logged in") {
            return ProviderStatus(id: id, state: .ready(detail: "Signed in with an API key"), model: model, executable: exe, version: version)
        }
        return ProviderStatus(id: id, state: .needsSignIn(hint: "Sign in once with `codex login` to use your ChatGPT plan"), model: model, executable: exe, version: version)
    }

    /// Picks the quickest model the user's plan lists, from Codex's own model catalog.
    static func pickFastModel() -> String? {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? (NSHomeDirectory() + "/.codex")
        let files = ["models_cache.json", "models_cache.codex_work_desktop.json"].map { home + "/" + $0 }
        for file in files {
            guard let data = FileManager.default.contents(atPath: file),
                  let root = try? JSONSerialization.jsonObject(with: data),
                  let models = ((root as? [String: Any])?["models"] as? [[String: Any]]) ?? (root as? [[String: Any]])
            else { continue }
            let listed = models.filter { ($0["visibility"] as? String) == "list" }.compactMap { $0["slug"] as? String }.filter { !isUnavailable($0) }
            let fastHints = ["luna", "mini", "spark", "nano", "flash", "lite"]
            if let fast = listed.first(where: { slug in fastHints.contains { slug.lowercased().contains($0) } }) { return fast }
            if let first = listed.first { return first }
        }
        return nil
    }

    // The catalog lists models a ChatGPT plan cannot always use, and the only way to find
    // out is a rejected turn. Rejected models are remembered so the next pick skips them.
    private static let unavailableLock = NSLock()
    private static var unavailableFile: URL { Paths.root.appendingPathComponent("codex-unavailable-models.json") }
    private static var unavailable: Set<String> = {
        guard let data = try? Data(contentsOf: unavailableFile), let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(list)
    }()

    static func isUnavailable(_ model: String) -> Bool { unavailableLock.withLock { unavailable.contains(model) } }

    static func markUnavailable(_ model: String) {
        let list: [String] = unavailableLock.withLock {
            unavailable.insert(model)
            return unavailable.sorted()
        }
        Paths.ensure()
        try? JSONEncoder().encode(list).write(to: unavailableFile)
    }

    static func usableModel(_ requested: String?) -> String? {
        if let requested, !isUnavailable(requested) { return requested }
        return pickFastModel()
    }

    static func isModelRejection(_ message: String) -> Bool {
        let m = message.lowercased()
        return m.contains("model_not_found") || m.contains("model_not_in_accessible_catalog") || (m.contains("model") && m.contains("not supported"))
    }

    private static var cachedLeanFlags: [String]?

    /// Overrides that strip the user's skills, plugins, hooks and docs out of the prompt
    /// (about 30k characters down to 3.5k). Feature names change between Codex versions
    /// and an unknown one aborts startup, so only names this version lists are passed.
    static func leanFlags(executable: String) async -> [String] {
        if let cachedLeanFlags { return cachedLeanFlags }
        let listed = await ProcessRunner.run(executable, ["features", "list"], timeout: 10).stdout
        let known = Set(listed.split(separator: "\n").compactMap { $0.split(separator: " ").first.map(String.init) })
        var flags: [String] = []
        for feature in ["hooks", "codex_hooks", "plugins", "apps", "connectors", "remote_plugin", "skill_search", "multi_agent", "memories",
                        "shell_tool", "unified_exec", "image_generation", "browser_use", "computer_use"] where known.contains(feature) {
            flags += ["--disable", feature]
        }
        for override in ["project_doc_max_bytes=0", "include_permissions_instructions=false", "include_apps_instructions=false",
                         "include_collaboration_mode_instructions=false", "include_environment_context=false",
                         "skills.include_instructions=false", "skills.bundled.enabled=false", #"web_search="disabled""#,
                         #"history.persistence="none""#, "thread_unload_delay_secs=0"] {
            flags += ["-c", override]
        }
        cachedLeanFlags = flags
        return flags
    }

    public func warmUp(model: String?) async {
        let model = Self.usableModel(model)
        _ = try? await ensureServer(model: model)
        prepareSpareThread(model: model)
        _ = try? await lock.withLock({ spareThread })?.value
    }

    public func complete(_ request: CompletionRequest, model: String?) async throws -> String {
        let chosen = Self.usableModel(model)
        do {
            return try await run(request, model: chosen)
        } catch ProviderError.failed(let message) where Self.isModelRejection(message) {
            guard let chosen else { throw ProviderError.failed(message) }
            Self.markUnavailable(chosen)
            guard let next = Self.pickFastModel(), next != chosen else {
                throw ProviderError.failed("None of the models Codex lists accepted the request on this plan")
            }
            Log.info("Codex rejected \(chosen); retrying with \(next)")
            return try await run(request, model: next)
        }
    }

    private func run(_ request: CompletionRequest, model: String?) async throws -> String {
        let server = try await ensureServer(model: model)
        var threadID: String
        if request.system == baseInstructions, let spare = takeSpareThread() {
            threadID = try await spare.value
        } else {
            threadID = try await startThread(server: server, model: model, instructions: request.system)
        }
        defer { if request.system == baseInstructions { prepareSpareThread(model: model) } }

        func turn(_ thread: String) async throws {
            try await call(server, "turn/start", [
                "threadId": thread,
                "input": [["type": "text", "text": request.user, "text_elements": [Any]()]],
                "effort": "low",
            ], timeout: request.timeout)
        }
        do {
            try await turn(threadID)
        } catch ProviderError.failed(let message) where message.localizedCaseInsensitiveContains("thread not found") {
            Log.info("Codex lost thread \(threadID); starting a fresh one")
            threadID = try await startThread(server: server, model: model, instructions: request.system)
            try await turn(threadID)
        }
        var text = ""
        let deadline = Date().addingTimeInterval(request.timeout)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw ProviderError.timedOut }
            let message = try await server.next(timeout: remaining) { message in
                guard let method = message["method"] as? String,
                      let params = message["params"] as? [String: Any],
                      (params["threadId"] as? String) == threadID
                else { return false }
                return method == "item/completed" || method == "turn/completed" || method == "error"
            }
            let method = message["method"] as? String
            let params = message["params"] as? [String: Any] ?? [:]
            if method == "item/completed", let item = params["item"] as? [String: Any], (item["type"] as? String) == "agentMessage" {
                text = item["text"] as? String ?? text
            } else if method == "error" {
                let err = (params["error"] as? [String: Any])?["message"] as? String ?? "Codex error"
                if (params["willRetry"] as? Bool) != true { throw ProviderError.failed(err) }
            } else if method == "turn/completed" {
                let status = (params["turn"] as? [String: Any])?["status"] as? String
                if status == "failed", text.isEmpty { throw ProviderError.failed("Codex turn failed") }
                break
            }
        }
        guard !text.trimmed.isEmpty else { throw ProviderError.emptyResponse }
        lastModel = model
        return text
    }

    public func shutdown() {
        lock.lock()
        server?.terminate()
        server = nil
        starting?.cancel()
        starting = nil
        spareThread?.cancel()
        spareThread = nil
        lock.unlock()
    }

    // MARK: Internals

    /// Callers that arrive while a server is still starting wait for that same server. Two
    /// servers started side by side would each own threads the other has never heard of.
    private func ensureServer(model: String?) async throws -> JSONLineProcess {
        enum Next { case ready(JSONLineProcess), wait(Task<JSONLineProcess, Error>) }
        let next: Next = lock.withLock {
            if let server, server.isRunning, serverModel == model { return .ready(server) }
            if let starting, startingModel == model { return .wait(starting) }
            server?.terminate()
            server = nil
            spareThread = nil
            let task = Task { try await self.launchServer(model: model) }
            starting = task
            startingModel = model
            return .wait(task)
        }
        switch next {
        case .ready(let server):
            return server
        case .wait(let task):
            do {
                let process = try await task.value
                lock.withLock {
                    guard starting == task else { return }
                    starting = nil
                    server = process
                    serverModel = model
                }
                return process
            } catch {
                lock.withLock { if starting == task { starting = nil } }
                throw error
            }
        }
    }

    private func launchServer(model: String?) async throws -> JSONLineProcess {
        guard let exe = executable else { throw ProviderError.notReady("Codex CLI not found") }
        let args = ["app-server"] + (await Self.leanFlags(executable: exe))
        let process = try JSONLineProcess(executable: exe, arguments: args, environment: ShellEnvironment.shared.childEnvironment(), cwd: Paths.workdir)
        _ = try await call(process, "initialize", [
            "clientInfo": ["name": "utter", "title": "Utter", "version": UtterVersion.string],
            "capabilities": ["experimentalApi": true, "requestAttestation": false],
        ], timeout: 20)
        try process.send(["jsonrpc": "2.0", "method": "initialized"])
        return process
    }

    private func takeSpareThread() -> Task<String, Error>? {
        lock.lock(); defer { lock.unlock() }
        let spare = spareThread
        spareThread = nil
        return spare
    }

    private func prepareSpareThread(model: String?) {
        lock.lock()
        if spareThread != nil { lock.unlock(); return }
        let task = Task { [weak self] () throws -> String in
            guard let self else { throw CancellationError() }
            let server = try await self.ensureServer(model: model)
            let thread = try await self.startThread(server: server, model: model, instructions: self.baseInstructions)
            await self.waitForToolStartup(server: server, threadID: thread)
            return thread
        }
        spareThread = task
        lock.unlock()
    }

    /// A new thread starts the user's MCP servers in the background and its first turn
    /// waits for them. Waiting here, before anyone dictates, keeps that off the user's clock.
    private func waitForToolStartup(server: JSONLineProcess, threadID: String) async {
        var pending = Set<String>()
        var settled = Set<String>()
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            let quietWindow: TimeInterval = pending.isEmpty ? 1.5 : 6
            let wait = min(quietWindow, deadline.timeIntervalSinceNow)
            guard wait > 0, let message = try? await server.next(timeout: wait, where: { message in
                guard (message["method"] as? String) == "mcpServer/startupStatus/updated",
                      let params = message["params"] as? [String: Any] else { return false }
                let tid = params["threadId"] as? String
                return tid == nil || tid == threadID
            }) else { return }
            let params = message["params"] as? [String: Any] ?? [:]
            guard let name = params["name"] as? String else { continue }
            if (params["status"] as? String) == "starting" {
                if !settled.contains(name) { pending.insert(name) }
            } else {
                pending.remove(name)
                settled.insert(name)
            }
            if pending.isEmpty, !settled.isEmpty { return }
        }
    }

    private func startThread(server: JSONLineProcess, model: String?, instructions: String) async throws -> String {
        var params: [String: Any] = [
            "cwd": Paths.workdir.path,
            "approvalPolicy": "never",
            "sandbox": "read-only",
            "baseInstructions": instructions,
            "ephemeral": true,
        ]
        if let model = model ?? Self.pickFastModel() { params["model"] = model }
        let result = try await call(server, "thread/start", params, timeout: 20)
        guard let thread = result["thread"] as? [String: Any], let tid = thread["id"] as? String else {
            throw ProviderError.failed("Codex did not start a thread")
        }
        return tid
    }

    @discardableResult
    private func call(_ server: JSONLineProcess, _ method: String, _ params: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        let rid = lock.withLock { nextID += 1; return nextID }
        try server.send(["jsonrpc": "2.0", "id": rid, "method": method, "params": params])
        let reply = try await server.next(timeout: timeout) { message in
            (message["id"] as? Int) == rid && (message["result"] != nil || message["error"] != nil)
        }
        if let error = reply["error"] as? [String: Any] {
            throw ProviderError.failed(error["message"] as? String ?? "Codex request failed")
        }
        return reply["result"] as? [String: Any] ?? [:]
    }
}
