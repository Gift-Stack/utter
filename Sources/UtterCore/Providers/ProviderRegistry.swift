import Foundation

public final class ProviderRegistry: @unchecked Sendable {
    public static let shared = ProviderRegistry()

    public let providers: [ProviderID: any LLMProvider]
    private let lock = NSLock()
    private var statuses: [ProviderID: ProviderStatus] = [:]
    public private(set) var lastDetection: Date?

    public init() {
        let list: [any LLMProvider] = [
            ClaudeCodeProvider(), CodexProvider(), AntigravityProvider(), GeminiCLIProvider(), AnthropicAPIProvider(),
            OpenAICompatibleProvider.openAI(), OpenAICompatibleProvider.groq(), GeminiAPIProvider(), OpenAICompatibleProvider.openRouter(),
            OllamaProvider(), OpenAICompatibleProvider.lmStudio(), AppleIntelligenceProvider(),
        ]
        providers = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }

    public var cachedStatuses: [ProviderStatus] {
        lock.lock(); defer { lock.unlock() }
        return ProviderID.autoOrder.compactMap { statuses[$0] }
    }

    public func status(_ id: ProviderID) -> ProviderStatus? {
        lock.lock(); defer { lock.unlock() }
        return statuses[id]
    }

    @discardableResult
    public func detectAll() async -> [ProviderStatus] {
        let found = await withTaskGroup(of: ProviderStatus.self) { group in
            for provider in providers.values { group.addTask { await provider.detect() } }
            var out: [ProviderStatus] = []
            for await status in group { out.append(status) }
            return out
        }
        lock.withLock {
            for status in found { statuses[status.id] = status }
            lastDetection = Date()
        }
        return cachedStatuses
    }

    @discardableResult
    public func detect(_ id: ProviderID) async -> ProviderStatus? {
        guard let provider = providers[id] else { return nil }
        let status = await provider.detect()
        lock.withLock { statuses[id] = status }
        return status
    }

    /// Providers to try for a request, best first.
    public func chain(for settings: Settings) -> [ProviderID] {
        let ready = ProviderID.autoOrder.filter { status($0)?.state.isReady == true }
        if settings.provider != "auto", let chosen = ProviderID(rawValue: settings.provider) {
            let rest = ready.filter { $0 != chosen && $0 != .appleIntelligence }
            return [chosen] + rest.prefix(1) + (ready.contains(.appleIntelligence) && chosen != .appleIntelligence ? [.appleIntelligence] : [])
        }
        return ready
    }

    public func preferredProvider(for settings: Settings) -> ProviderID? { chain(for: settings).first }

    public func model(for id: ProviderID, settings: Settings) -> String? {
        if let custom = settings.providerModels[id.rawValue], !custom.isEmpty { return custom }
        return status(id)?.model
    }

    public func warmUp(settings: Settings) {
        guard let first = preferredProvider(for: settings), let provider = providers[first] else { return }
        let model = model(for: first, settings: settings)
        Task.detached(priority: .utility) { await provider.warmUp(model: model) }
    }

    public struct Completion: Sendable {
        public var text: String
        public var provider: ProviderID
        public var milliseconds: Int
        public var failures: [String]
    }

    /// Tries each provider in the chain until one answers inside the overall budget.
    public func complete(_ request: CompletionRequest, settings: Settings, only: ProviderID? = nil) async throws -> Completion {
        let order = only.map { [$0] } ?? chain(for: settings)
        guard !order.isEmpty else { throw ProviderError.notReady("No AI provider is ready") }
        let start = Date()
        var failures: [String] = []
        for id in order {
            guard let provider = providers[id] else { continue }
            let remaining = request.timeout - Date().timeIntervalSince(start)
            if remaining < 0.8 { break }
            var attempt = request
            attempt.timeout = remaining
            do {
                let text = try await provider.complete(attempt, model: model(for: id, settings: settings))
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                Log.info("ai \(id.rawValue) ok \(ms)ms")
                return Completion(text: text, provider: id, milliseconds: ms, failures: failures)
            } catch {
                failures.append("\(id.displayName): \(error.localizedDescription)")
                Log.info("ai \(id.rawValue) failed: \(error.localizedDescription)")
            }
        }
        throw ProviderError.failed(failures.joined(separator: "; "))
    }

    public func shutdown() {
        providers.values.forEach { $0.shutdown() }
    }
}

public enum UtterVersion {
    public static let string = "0.1.0"
}
