import Foundation

public struct PipelineResult: Sendable {
    public var text: String
    public var raw: String
    public var provider: String
    public var milliseconds: Int
    public var pressEnter: Bool
    public var dictionaryFixes: Int
    public var notes: [String]
    public var answer: String?
}

/// Turns a raw transcript into the text that gets typed. Every stage can fail softly: if
/// no AI provider answers within the budget, the rules-only cleanup is used instead.
public final class DictationPipeline: @unchecked Sendable {
    public let registry: ProviderRegistry
    public let store: Store

    public init(registry: ProviderRegistry = .shared, store: Store = .shared) {
        self.registry = registry
        self.store = store
    }

    public func clean(_ transcript: String, context: DictationContext, settings: Settings, provider only: ProviderID? = nil) async -> PipelineResult {
        let start = Date()
        var notes: [String] = []
        let dictionary = store.loadDictionary()
        let snippets = store.loadSnippets()
        let tone = settings.tone(for: context.category)

        var working = transcript.trimmed
        var pressEnter = false
        if settings.pressEnterCommand { (working, pressEnter) = TextRules.stripPressEnter(working) }
        let (replaced, fixes) = TextRules.applyReplacements(working, entries: dictionary)
        let snippetMatch = TextRules.tokenizeSnippets(replaced, snippets: snippets)
        working = snippetMatch.text

        let fallback = TextRules.applyTone(TextRules.basicCleanup(working, level: settings.cleanup), tone: tone)
        var output = fallback
        var providerName = "Rules"

        let onlySnippets = !snippetMatch.tokens.isEmpty && working.replacingOccurrences(of: "⟦S\\d+⟧", with: "", options: .regularExpression).trimmed.isEmpty
        if !onlySnippets, !working.isEmpty {
            let words = dictionary.filter { $0.replacement == nil }.map(\.phrase) + dictionary.compactMap(\.replacement)
            let message = PromptBuilder.cleanupUserMessage(.init(
                transcript: working, context: context, tone: tone, level: settings.cleanup,
                dictionary: Array(NSOrderedSet(array: words).array as? [String] ?? words), fileTagging: settings.fileTagging))
            let request = CompletionRequest(system: PromptBuilder.cleanupSystemPrompt, user: message,
                                            maxTokens: max(256, working.count), timeout: settings.aiTimeoutSeconds)
            do {
                let completion = try await registry.complete(request, settings: settings, only: only)
                let cleaned = TextRules.sanitize(completion.text, transcript: working)
                if TextRules.looksLikeDrift(cleaned, transcript: working, level: settings.cleanup) {
                    notes.append("\(completion.provider.displayName) answered instead of editing, so the basic cleanup was used")
                } else if !TextRules.hasAllTokens(cleaned, tokens: snippetMatch.tokens) {
                    notes.append("\(completion.provider.displayName) dropped a snippet, so the basic cleanup was used")
                } else {
                    output = cleaned
                    providerName = completion.provider.displayName
                }
                notes += completion.failures
            } catch {
                notes.append(error.localizedDescription)
            }
        }

        output = TextRules.expandSnippets(output, tokens: snippetMatch.tokens)
        output = TextRules.fit(output, before: context.textBeforeCursor, after: context.textAfterCursor)
        return PipelineResult(
            text: output, raw: transcript, provider: providerName, milliseconds: Int(Date().timeIntervalSince(start) * 1000),
            pressEnter: pressEnter, dictionaryFixes: fixes, notes: notes, answer: nil)
    }

    /// Command Mode: a spoken instruction applied to the selection, or to the cursor.
    public func command(_ instruction: String, selection: String?, context: DictationContext, settings: Settings) async throws -> PipelineResult {
        let start = Date()
        let request = CompletionRequest(
            system: PromptBuilder.commandSystemPrompt,
            user: PromptBuilder.commandUserMessage(instruction: instruction, selection: selection, context: context),
            maxTokens: 2048, timeout: max(settings.aiTimeoutSeconds, 20))
        let completion = try await registry.complete(request, settings: settings)
        let reply = completion.text.trimmed
        var text = "", answer: String?
        if let insert = Self.extract("insert", from: reply) {
            text = insert
        } else if let a = Self.extract("answer", from: reply) {
            answer = a
        } else {
            text = TextRules.sanitize(reply, transcript: instruction)
        }
        return PipelineResult(
            text: text, raw: instruction, provider: completion.provider.displayName, milliseconds: Int(Date().timeIntervalSince(start) * 1000),
            pressEnter: false, dictionaryFixes: 0, notes: completion.failures, answer: answer)
    }

    public func transform(_ transform: Transform, text: String, settings: Settings) async throws -> PipelineResult {
        let start = Date()
        let request = CompletionRequest(system: PromptBuilder.transformSystemPrompt(transform), user: text, maxTokens: 4096,
                                        timeout: max(settings.aiTimeoutSeconds, 25))
        let completion = try await registry.complete(request, settings: settings)
        return PipelineResult(
            text: TextRules.sanitize(completion.text, transcript: text), raw: text, provider: completion.provider.displayName,
            milliseconds: Int(Date().timeIntervalSince(start) * 1000), pressEnter: false, dictionaryFixes: 0, notes: completion.failures, answer: nil)
    }

    static func extract(_ tag: String, from text: String) -> String? {
        guard let open = text.range(of: "<\(tag)>") else { return nil }
        let rest = text[open.upperBound...]
        let body = rest.range(of: "</\(tag)>").map { rest[..<$0.lowerBound] } ?? rest
        return String(body).trimmed
    }
}
