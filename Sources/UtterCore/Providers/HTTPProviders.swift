import Foundation

/// API keys the user pasted into Utter, kept in the login keychain.
public enum KeyStore {
    static let service = "dev.utter.api-keys"

    public static func get(_ name: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func set(_ name: String, _ value: String?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.trimmed.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.trimmed.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    /// Keychain first, then the user's shell profile.
    public static func resolve(_ name: String) -> String? {
        if let stored = get(name), !stored.isEmpty { return stored }
        return ShellEnvironment.shared.shellVariables[name]
    }
}

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    static func json(_ url: URL, method: String = "GET", headers: [String: String] = [:], body: [String: Any]? = nil, timeout: TimeInterval) async throws -> [String: Any] {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "content-type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(code) else {
            let message = ((object["error"] as? [String: Any])?["message"] as? String) ?? (object["error"] as? String) ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw ProviderError.failed("HTTP \(code): \(message)")
        }
        return object
    }
}

/// Chooses a model from a live list by preference keywords, falling back to a default.
func pickModel(from ids: [String], preferring hints: [String], fallback: String?) -> String? {
    let lowered = ids.map { ($0, $0.lowercased()) }
    for hint in hints {
        let matches = lowered.filter { $0.1.contains(hint) }.map(\.0)
        if let best = matches.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }).first { return best }
    }
    return fallback ?? ids.first
}

public final class OpenAICompatibleProvider: LLMProvider, @unchecked Sendable {
    public let id: ProviderID
    let baseURL: URL
    let keyName: String?
    let modelHints: [String]
    let fallbackModel: String?
    private var cachedModel: String?

    public init(id: ProviderID, baseURL: URL, keyName: String?, modelHints: [String], fallbackModel: String?) {
        self.id = id
        self.baseURL = baseURL
        self.keyName = keyName
        self.modelHints = modelHints
        self.fallbackModel = fallbackModel
    }

    public static func openAI() -> OpenAICompatibleProvider {
        .init(id: .openAIAPI, baseURL: URL(string: "https://api.openai.com/v1")!, keyName: "OPENAI_API_KEY",
              modelHints: ["gpt-6-luna", "luna", "gpt-5-mini", "gpt-4.1-mini", "mini"], fallbackModel: "gpt-5-mini")
    }

    public static func groq() -> OpenAICompatibleProvider {
        .init(id: .groqAPI, baseURL: URL(string: "https://api.groq.com/openai/v1")!, keyName: "GROQ_API_KEY",
              modelHints: ["gpt-oss-120b", "llama-3.3-70b", "gpt-oss-20b", "llama-3.1-8b"], fallbackModel: "openai/gpt-oss-120b")
    }

    public static func openRouter() -> OpenAICompatibleProvider {
        .init(id: .openRouterAPI, baseURL: URL(string: "https://openrouter.ai/api/v1")!, keyName: "OPENROUTER_API_KEY",
              modelHints: ["anthropic/claude-haiku", "google/gemini-flash-lite", "openai/gpt-5-mini"], fallbackModel: "anthropic/claude-haiku-4.5")
    }

    public static func lmStudio() -> OpenAICompatibleProvider {
        .init(id: .lmStudio, baseURL: URL(string: "http://127.0.0.1:1234/v1")!, keyName: nil, modelHints: ["qwen", "llama", "gemma", "mistral"], fallbackModel: nil)
    }

    var key: String? { keyName.flatMap(KeyStore.resolve) }

    var headers: [String: String] { key.map { ["authorization": "Bearer \($0)"] } ?? [:] }

    public func detect() async -> ProviderStatus {
        if keyName != nil, key == nil { return ProviderStatus(id: id, state: .notInstalled) }
        do {
            let list = try await HTTP.json(baseURL.appendingPathComponent("models"), headers: headers, timeout: id == .lmStudio ? 1.5 : 8)
            let ids = (list["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            if id == .lmStudio, ids.isEmpty { return ProviderStatus(id: id, state: .unavailable(reason: "LM Studio has no model loaded")) }
            let model = id == .openRouterAPI ? fallbackModel : pickModel(from: ids, preferring: modelHints, fallback: fallbackModel)
            cachedModel = model
            return ProviderStatus(id: id, state: .ready(detail: keyName == nil ? "Running on this Mac" : "Key found"), model: model)
        } catch {
            if id == .lmStudio { return ProviderStatus(id: id, state: .notInstalled) }
            return ProviderStatus(id: id, state: .unavailable(reason: error.localizedDescription), model: fallbackModel)
        }
    }

    public func complete(_ request: CompletionRequest, model: String?) async throws -> String {
        guard keyName == nil || key != nil else { throw ProviderError.notReady("No API key") }
        guard let model = model ?? cachedModel ?? fallbackModel else { throw ProviderError.notReady("No model") }
        var body: [String: Any] = [
            "model": model,
            "messages": [["role": "system", "content": request.system], ["role": "user", "content": request.user]],
        ]
        if id == .openAIAPI {
            body["max_completion_tokens"] = request.maxTokens
            if model.contains("gpt-5") || model.contains("gpt-6") || model.hasPrefix("o") { body["reasoning_effort"] = "minimal" }
        } else {
            body["max_tokens"] = request.maxTokens
            body["temperature"] = 0.2
        }
        let response = try await HTTP.json(baseURL.appendingPathComponent("chat/completions"), method: "POST", headers: headers, body: body, timeout: request.timeout)
        let message = ((response["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])
        guard let text = message?["content"] as? String, !text.trimmed.isEmpty else { throw ProviderError.emptyResponse }
        return text
    }
}

public final class AnthropicAPIProvider: LLMProvider, @unchecked Sendable {
    public let id = ProviderID.anthropicAPI
    private var cachedModel: String?
    static let fallback = "claude-haiku-5-5"

    public init() {}

    var key: String? { KeyStore.resolve("ANTHROPIC_API_KEY") }
    var headers: [String: String] { ["x-api-key": key ?? "", "anthropic-version": "2023-06-01"] }

    public func detect() async -> ProviderStatus {
        guard key != nil else { return ProviderStatus(id: id, state: .notInstalled) }
        do {
            let list = try await HTTP.json(URL(string: "https://api.anthropic.com/v1/models?limit=100")!, headers: headers, timeout: 8)
            let ids = (list["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            cachedModel = pickModel(from: ids, preferring: ["haiku"], fallback: Self.fallback)
            return ProviderStatus(id: id, state: .ready(detail: "Key found"), model: cachedModel)
        } catch {
            return ProviderStatus(id: id, state: .unavailable(reason: error.localizedDescription), model: Self.fallback)
        }
    }

    public func complete(_ request: CompletionRequest, model: String?) async throws -> String {
        guard key != nil else { throw ProviderError.notReady("No API key") }
        let body: [String: Any] = [
            "model": model ?? cachedModel ?? Self.fallback,
            "max_tokens": request.maxTokens,
            "system": request.system,
            "messages": [["role": "user", "content": request.user]],
        ]
        let response = try await HTTP.json(URL(string: "https://api.anthropic.com/v1/messages")!, method: "POST", headers: headers, body: body, timeout: request.timeout)
        let text = (response["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        guard !text.trimmed.isEmpty else { throw ProviderError.emptyResponse }
        return text
    }
}

public final class GeminiAPIProvider: LLMProvider, @unchecked Sendable {
    public let id = ProviderID.geminiAPI
    private var cachedModel: String?
    static let fallback = "gemini-3.5-flash-lite"

    public init() {}

    var key: String? { KeyStore.resolve("GEMINI_API_KEY") ?? KeyStore.resolve("GOOGLE_API_KEY") }

    public func detect() async -> ProviderStatus {
        guard let key else { return ProviderStatus(id: id, state: .notInstalled) }
        do {
            var url = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models")!
            url.queryItems = [URLQueryItem(name: "pageSize", value: "200")]
            let list = try await HTTP.json(url.url!, headers: ["x-goog-api-key": key], timeout: 8)
            let ids = (list["models"] as? [[String: Any]] ?? []).compactMap { ($0["name"] as? String)?.replacingOccurrences(of: "models/", with: "") }
                .filter { !$0.contains("tts") && !$0.contains("image") && !$0.contains("live") && !$0.contains("embedding") }
            cachedModel = pickModel(from: ids, preferring: ["3.5-flash-lite", "flash-lite", "flash"], fallback: Self.fallback)
            return ProviderStatus(id: id, state: .ready(detail: "Key found"), model: cachedModel)
        } catch {
            return ProviderStatus(id: id, state: .unavailable(reason: error.localizedDescription), model: Self.fallback)
        }
    }

    public func complete(_ request: CompletionRequest, model: String?) async throws -> String {
        guard let key else { throw ProviderError.notReady("No API key") }
        let name = model ?? cachedModel ?? Self.fallback
        let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent")!
        var config: [String: Any] = ["maxOutputTokens": request.maxTokens, "temperature": 0.2]
        if name.contains("2.5") { config["thinkingConfig"] = ["thinkingBudget": 0] }
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": request.system]]],
            "contents": [["role": "user", "parts": [["text": request.user]]]],
            "generationConfig": config,
        ]
        let response = try await HTTP.json(url, method: "POST", headers: ["x-goog-api-key": key], body: body, timeout: request.timeout)
        let parts = (((response["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
        let text = parts.compactMap { $0["text"] as? String }.joined()
        guard !text.trimmed.isEmpty else { throw ProviderError.emptyResponse }
        return text
    }
}

public final class OllamaProvider: LLMProvider, @unchecked Sendable {
    public let id = ProviderID.ollama
    private var cachedModel: String?
    let base = URL(string: "http://127.0.0.1:11434")!

    public init() {}

    public func detect() async -> ProviderStatus {
        do {
            let tags = try await HTTP.json(base.appendingPathComponent("api/tags"), timeout: 1.5)
            let names = (tags["models"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            guard !names.isEmpty else { return ProviderStatus(id: id, state: .unavailable(reason: "No models pulled. Try `ollama pull llama3.2`")) }
            cachedModel = pickModel(from: names, preferring: ["llama3.2", "qwen3", "gemma3", "llama3", "mistral"], fallback: nil)
            return ProviderStatus(id: id, state: .ready(detail: "Running on this Mac"), model: cachedModel)
        } catch {
            return ProviderStatus(id: id, state: .notInstalled)
        }
    }

    public func complete(_ request: CompletionRequest, model: String?) async throws -> String {
        guard let name = model ?? cachedModel else { throw ProviderError.notReady("No Ollama model") }
        let body: [String: Any] = [
            "model": name, "stream": false, "think": false,
            "messages": [["role": "system", "content": request.system], ["role": "user", "content": request.user]],
            "options": ["temperature": 0.2],
        ]
        let response = try await HTTP.json(base.appendingPathComponent("api/chat"), method: "POST", body: body, timeout: request.timeout)
        guard let text = (response["message"] as? [String: Any])?["content"] as? String, !text.trimmed.isEmpty else { throw ProviderError.emptyResponse }
        return text
    }
}
