import Foundation
import FoundationModels

/// Apple's on-device model. Free, private, works offline, and the floor of the auto
/// chain. It is noticeably weaker at self-corrections than the hosted models.
public final class AppleIntelligenceProvider: LLMProvider, @unchecked Sendable {
    public let id = ProviderID.appleIntelligence

    public init() {}

    public func detect() async -> ProviderStatus {
        switch SystemLanguageModel.default.availability {
        case .available:
            return ProviderStatus(id: id, state: .ready(detail: "On-device model"), model: "On-device")
        case .unavailable(let reason):
            let text: String
            switch reason {
            case .appleIntelligenceNotEnabled: text = "Turn on Apple Intelligence in System Settings"
            case .deviceNotEligible: text = "This Mac does not support Apple Intelligence"
            case .modelNotReady: text = "The on-device model is still downloading"
            @unknown default: text = "Unavailable"
            }
            return ProviderStatus(id: id, state: .unavailable(reason: text))
        }
    }

    public func warmUp(model: String?) async {
        guard case .available = SystemLanguageModel.default.availability else { return }
        LanguageModelSession(instructions: PromptBuilder.cleanupSystemPrompt).prewarm()
    }

    public func complete(_ request: CompletionRequest, model: String?) async throws -> String {
        guard case .available = SystemLanguageModel.default.availability else { throw ProviderError.notReady("Apple Intelligence is off") }
        let session = LanguageModelSession(instructions: request.system)
        let response = try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await session.respond(to: request.user, options: GenerationOptions(temperature: 0.2)).content
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(request.timeout * 1_000_000_000))
                throw ProviderError.timedOut
            }
            defer { group.cancelAll() }
            return try await group.next() ?? ""
        }
        guard !response.trimmed.isEmpty else { throw ProviderError.emptyResponse }
        return response
    }
}

/// Gemini CLI. Google switched off Google-account sign-in for it on 18 June 2026, so it
/// only works here with an API key or a Workspace/Vertex login.
public final class GeminiCLIProvider: LLMProvider, @unchecked Sendable {
    public let id = ProviderID.geminiCLI

    public init() {}

    var executable: String? { ShellEnvironment.shared.which("gemini") }

    var authType: String? {
        let file = NSHomeDirectory() + "/.gemini/settings.json"
        guard let data = FileManager.default.contents(atPath: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return ((json["security"] as? [String: Any])?["auth"] as? [String: Any])?["selectedType"] as? String
            ?? json["selectedAuthType"] as? String
    }

    public func detect() async -> ProviderStatus {
        guard let exe = executable else { return ProviderStatus(id: id, state: .notInstalled) }
        let auth = authType
        if auth == "oauth-personal" || auth == nil {
            if KeyStore.resolve("GEMINI_API_KEY") != nil {
                return ProviderStatus(id: id, state: .ready(detail: "Using your Gemini API key"), model: GeminiAPIProvider.fallback, executable: exe)
            }
            return ProviderStatus(id: id, state: .unavailable(reason: "Google stopped Gemini CLI for personal accounts. Use a Gemini API key or Antigravity instead."), executable: exe)
        }
        return ProviderStatus(id: id, state: .ready(detail: "Signed in (\(auth ?? "account"))"), model: GeminiAPIProvider.fallback, executable: exe)
    }

    public func complete(_ request: CompletionRequest, model: String?) async throws -> String {
        guard let exe = executable else { throw ProviderError.notReady("Gemini CLI not found") }
        let promptFile = Paths.workdir.appendingPathComponent("gemini-system.md")
        try request.system.write(to: promptFile, atomically: true, encoding: .utf8)
        var extra = ["GEMINI_SYSTEM_MD": promptFile.path, "GEMINI_CLI_TRUST_WORKSPACE": "true"]
        if let key = KeyStore.resolve("GEMINI_API_KEY") { extra["GEMINI_API_KEY"] = key }
        let result = await ProcessRunner.run(
            exe, ["-p", "", "-m", model ?? GeminiAPIProvider.fallback, "-o", "json", "--approval-mode", "plan", "-e", "none",
                  "--allowed-mcp-server-names", "__none__", "--skip-trust"],
            environment: ShellEnvironment.shared.childEnvironment(extra: extra), stdin: request.user, timeout: request.timeout)
        if result.timedOut { throw ProviderError.timedOut }
        guard let json = JSONText.firstObject(in: result.stdout), let text = json["response"] as? String, !text.trimmed.isEmpty else {
            let err = result.stderr.split(separator: "\n").first { $0.lowercased().contains("error") }.map(String.init)
            throw ProviderError.failed(err ?? "Gemini CLI failed")
        }
        return text
    }
}

/// Google's Antigravity CLI, the supported route for Google AI plans since June 2026.
public final class AntigravityProvider: LLMProvider, @unchecked Sendable {
    public let id = ProviderID.antigravity

    public init() {}

    var executable: String? { ShellEnvironment.shared.which("agy") ?? ShellEnvironment.shared.which("antigravity") }

    public func detect() async -> ProviderStatus {
        guard let exe = executable else { return ProviderStatus(id: id, state: .notInstalled) }
        let status = await ProcessRunner.run(exe, ["login", "--status"], timeout: 10)
        if status.status == 0 { return ProviderStatus(id: id, state: .ready(detail: "Signed in with Google"), executable: exe) }
        return ProviderStatus(id: id, state: .needsSignIn(hint: "Sign in once with `agy login` to use your Google AI plan"), executable: exe)
    }

    public func complete(_ request: CompletionRequest, model: String?) async throws -> String {
        guard let exe = executable else { throw ProviderError.notReady("Antigravity CLI not found") }
        let prompt = "<instructions>\n\(request.system)\n</instructions>\n\n\(request.user)"
        var args = ["--output-format", "json", "--effort", "low", "--disable-slash-commands", "--sandbox"]
        if let model { args += ["--model", model] }
        // agy reads the prompt only from the flag's own value; a separate argument or stdin is ignored.
        args.append("--print=\(prompt)")
        let result = await ProcessRunner.run(exe, args, cwd: Paths.workdir, timeout: request.timeout)
        if result.timedOut { throw ProviderError.timedOut }
        let json = JSONText.firstObject(in: result.stdout)
        guard let text = (json?["result"] as? String) ?? (json?["response"] as? String), !text.trimmed.isEmpty else {
            throw ProviderError.failed(result.stderr.trimmed.isEmpty ? "Antigravity failed" : String(result.stderr.trimmed.prefix(200)))
        }
        return text
    }
}
