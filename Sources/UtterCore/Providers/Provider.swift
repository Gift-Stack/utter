import Foundation

public enum ProviderID: String, CaseIterable, Codable, Sendable, Identifiable {
    case claudeCode
    case codex
    case antigravity
    case geminiCLI
    case anthropicAPI
    case openAIAPI
    case groqAPI
    case geminiAPI
    case openRouterAPI
    case ollama
    case lmStudio
    case appleIntelligence

    public var id: String { rawValue }

    /// Arguments that start the official CLI's own sign-in, for a person to finish in
    /// Terminal and the browser. Utter never sees or stores the resulting credentials.
    public var signInArguments: [String]? {
        switch self {
        case .claudeCode: ["auth", "login"]
        case .codex: ["login"]
        case .antigravity: ["login"]
        default: nil
        }
    }

    public var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity (Gemini)"
        case .geminiCLI: "Gemini CLI"
        case .anthropicAPI: "Anthropic API"
        case .openAIAPI: "OpenAI API"
        case .groqAPI: "Groq API"
        case .geminiAPI: "Gemini API"
        case .openRouterAPI: "OpenRouter"
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .appleIntelligence: "Apple Intelligence"
        }
    }

    /// Where the provider is billed, as the user would put it.
    public var billing: String {
        switch self {
        case .claudeCode: "Your Claude subscription"
        case .codex: "Your ChatGPT subscription"
        case .antigravity: "Your Google AI plan"
        case .geminiCLI: "Your Google account"
        case .anthropicAPI, .openAIAPI, .groqAPI, .geminiAPI, .openRouterAPI: "Your API key"
        case .ollama, .lmStudio: "Local model, free"
        case .appleIntelligence: "On this Mac, free"
        }
    }

    public var kind: Kind {
        switch self {
        case .claudeCode, .codex, .antigravity, .geminiCLI: .subscriptionCLI
        case .anthropicAPI, .openAIAPI, .groqAPI, .geminiAPI, .openRouterAPI: .apiKey
        case .ollama, .lmStudio, .appleIntelligence: .local
        }
    }

    public enum Kind: String, Sendable { case subscriptionCLI, apiKey, local }

    /// Bundle identifiers of the vendor's own Mac app, used to show its real icon.
    public var iconBundleIDs: [String] {
        switch self {
        case .claudeCode, .anthropicAPI: ["com.anthropic.claudefordesktop"]
        case .codex, .openAIAPI: ["com.openai.codex", "com.openai.chat"]
        case .geminiCLI, .geminiAPI: ["com.google.GeminiMacOS", "com.google.gemini"]
        case .antigravity: ["com.google.antigravity"]
        case .ollama: ["com.electron.ollama", "ai.ollama.ollama"]
        case .lmStudio: ["ai.elementlabs.lmstudio"]
        case .groqAPI, .openRouterAPI: []
        case .appleIntelligence: ["com.apple.Siri"]
        }
    }

    /// Default order for "Auto": the user's subscriptions first, then their keys, then local.
    public static let autoOrder: [ProviderID] = [
        .claudeCode, .codex, .antigravity, .groqAPI, .anthropicAPI, .openAIAPI, .geminiAPI, .openRouterAPI, .geminiCLI, .ollama, .lmStudio,
        .appleIntelligence,
    ]
}

public enum ProviderState: Sendable, Equatable {
    case ready(detail: String)
    case needsSignIn(hint: String)
    case unavailable(reason: String)
    case notInstalled

    public var isReady: Bool { if case .ready = self { true } else { false } }

    public var label: String {
        switch self {
        case .ready: "Ready"
        case .needsSignIn: "Sign in needed"
        case .unavailable: "Unavailable"
        case .notInstalled: "Not found"
        }
    }

    public var detail: String {
        switch self {
        case .ready(let d): d
        case .needsSignIn(let h): h
        case .unavailable(let r): r
        case .notInstalled: ""
        }
    }
}

public struct ProviderStatus: Sendable, Identifiable {
    public var id: ProviderID
    public var state: ProviderState
    public var model: String?
    public var executable: String?
    public var version: String?

    public init(id: ProviderID, state: ProviderState, model: String? = nil, executable: String? = nil, version: String? = nil) {
        self.id = id
        self.state = state
        self.model = model
        self.executable = executable
        self.version = version
    }
}

public struct CompletionRequest: Sendable {
    public var system: String
    public var user: String
    public var maxTokens: Int
    public var timeout: TimeInterval

    public init(system: String, user: String, maxTokens: Int = 1024, timeout: TimeInterval = 8) {
        self.system = system
        self.user = user
        self.maxTokens = maxTokens
        self.timeout = timeout
    }
}

public enum ProviderError: Error, LocalizedError, Sendable {
    case notReady(String)
    case timedOut
    case failed(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .notReady(let s): s
        case .timedOut: "timed out"
        case .failed(let s): s
        case .emptyResponse: "empty response"
        }
    }
}

public protocol LLMProvider: AnyObject, Sendable {
    var id: ProviderID { get }
    func detect() async -> ProviderStatus
    func complete(_ request: CompletionRequest, model: String?) async throws -> String
    /// Starts any background process ahead of the next request. Cheap to call repeatedly.
    func warmUp(model: String?) async
    func shutdown()
}

extension LLMProvider {
    public func warmUp(model: String?) async {}
    public func shutdown() {}
}

enum JSONText {
    /// Pulls the first complete JSON object out of output that may carry banners or logs.
    static func firstObject(in text: String) -> [String: Any]? {
        var depth = 0, start: String.Index?, inString = false, escaped = false
        for index in text.indices {
            let ch = text[index]
            if inString {
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
                continue
            }
            switch ch {
            case "\"": inString = true
            case "{":
                if depth == 0 { start = index }
                depth += 1
            case "}":
                depth -= 1
                if depth == 0, let s = start {
                    let slice = String(text[s...index])
                    if let obj = try? JSONSerialization.jsonObject(with: Data(slice.utf8)) as? [String: Any] { return obj }
                    start = nil
                }
            default: break
            }
        }
        return nil
    }
}
