import Foundation

/// Runs cleanup through the user's own `claude` CLI, so it bills their Claude plan. A
/// process is spawned ahead of time in stream-json mode with every tool, MCP server,
/// plugin and memory file switched off; each request takes that warm process, sends one
/// message, reads one result, and a new spare is spawned behind it.
public final class ClaudeCodeProvider: LLMProvider, @unchecked Sendable {
    public let id = ProviderID.claudeCode
    public static let defaultModel = "haiku"

    private let lock = NSLock()
    private var spare: (process: JSONLineProcess, key: String)?

    public init() {}

    var executable: String? { ShellEnvironment.shared.which("claude") }

    static var environment: [String: String] {
        ShellEnvironment.shared.childEnvironment(extra: [
            "CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1",
            "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1",
            "CLAUDE_CODE_DISABLE_BUNDLED_SKILLS": "1",
            "CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS": "1",
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            "DISABLE_AUTOUPDATER": "1",
            "ENABLE_CLAUDEAI_MCP_SERVERS": "false",
            "CLAUDE_CODE_AUTO_CONNECT_IDE": "0",
            "CLAUDE_CODE_IDE_SKIP_AUTO_INSTALL": "1",
        ])
    }

    public func detect() async -> ProviderStatus {
        guard let exe = executable else { return ProviderStatus(id: id, state: .notInstalled) }
        let version = await ProcessRunner.run(exe, ["--version"], environment: Self.environment, timeout: 10).stdout.trimmed
        let status = await ProcessRunner.run(exe, ["auth", "status"], environment: Self.environment, timeout: 15)
        let model = Self.defaultModel
        if let json = JSONText.firstObject(in: status.stdout) {
            if (json["loggedIn"] as? Bool) == true {
                let method = json["authMethod"] as? String ?? ""
                let plan = (json["subscriptionType"] as? String).map { " (\($0.capitalized))" } ?? ""
                let detail = method.lowercased().contains("api") ? "Signed in with an API key" : "Signed in with Claude\(plan)"
                return ProviderStatus(id: id, state: .ready(detail: detail), model: model, executable: exe, version: version)
            }
            return ProviderStatus(id: id, state: .needsSignIn(hint: "Sign in once with `claude auth login` to use your Claude plan"), model: model, executable: exe, version: version)
        }
        return ProviderStatus(id: id, state: .unavailable(reason: status.stderr.trimmed.isEmpty ? "Could not read `claude auth status`" : status.stderr.trimmed), model: model, executable: exe, version: version)
    }

    public func warmUp(model: String?) async {
        let key = spareKey(model: model, system: PromptBuilder.cleanupSystemPrompt)
        let hasSpare = lock.withLock { spare.map { $0.key == key && $0.process.isRunning } ?? false }
        if hasSpare { return }
        if let process = try? spawn(model: model, system: PromptBuilder.cleanupSystemPrompt) {
            lock.withLock {
                spare?.process.terminate()
                spare = (process, key)
            }
        }
    }

    public func complete(_ request: CompletionRequest, model: String?) async throws -> String {
        let key = spareKey(model: model, system: request.system)
        let process: JSONLineProcess? = lock.withLock {
            guard let s = spare, s.key == key, s.process.isRunning else { return nil }
            spare = nil
            return s.process
        }
        let worker = try process ?? spawn(model: model, system: request.system)
        defer {
            worker.terminate()
            if request.system == PromptBuilder.cleanupSystemPrompt { Task { await self.warmUp(model: model) } }
        }

        try worker.send([
            "type": "user",
            "message": ["role": "user", "content": [["type": "text", "text": request.user]]],
        ])
        let result = try await worker.next(timeout: request.timeout) { ($0["type"] as? String) == "result" }
        if (result["is_error"] as? Bool) == true {
            throw ProviderError.failed(result["result"] as? String ?? "Claude Code returned an error")
        }
        guard let text = result["result"] as? String, !text.trimmed.isEmpty else { throw ProviderError.emptyResponse }
        return text
    }

    public func shutdown() {
        lock.lock()
        spare?.process.terminate()
        spare = nil
        lock.unlock()
    }

    private func spareKey(model: String?, system: String) -> String { "\(model ?? Self.defaultModel)|\(system.hashValue)" }

    private func spawn(model: String?, system: String) throws -> JSONLineProcess {
        guard let exe = executable else { throw ProviderError.notReady("Claude Code CLI not found") }
        var args = [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--model", model ?? Self.defaultModel,
            "--safe-mode",
            "--tools", "",
            "--setting-sources", "",
            "--settings", #"{"disableAllHooks":true}"#,
            "--disable-slash-commands",
            "--no-session-persistence",
            "--permission-mode", "dontAsk",
            "--system-prompt", system,
        ]
        // Claude refuses --strict-mcp-config when an administrator manages MCP servers.
        if !FileManager.default.fileExists(atPath: "/Library/Application Support/ClaudeCode/managed-mcp.json") {
            args += ["--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#]
        }
        return try JSONLineProcess(executable: exe, arguments: args, environment: Self.environment, cwd: Paths.workdir)
    }
}
