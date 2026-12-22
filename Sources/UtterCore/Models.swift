import Foundation

public enum AppCategory: String, Codable, CaseIterable, Sendable, Identifiable {
    case personal
    case work
    case email
    case other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .personal: "Personal messages"
        case .work: "Work messages"
        case .email: "Email"
        case .other: "Everything else"
        }
    }

    /// The style choices offered for this category; personal chats get "very casual" instead of "Excited!".
    public var tones: [Tone] {
        self == .personal ? [.formal, .casual, .veryCasual] : [.formal, .casual, .excited]
    }

    public var examples: String {
        switch self {
        case .personal: "Messages, WhatsApp, Telegram, Signal"
        case .work: "Slack, Teams, Discord, Linear"
        case .email: "Mail, Gmail, Outlook, Superhuman"
        case .other: "Notes, docs, browsers, AI chats, editors"
        }
    }
}

public enum Tone: String, Codable, CaseIterable, Sendable, Identifiable {
    case formal
    case casual
    case veryCasual
    case excited

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .formal: "Formal."
        case .casual: "Casual"
        case .veryCasual: "very casual"
        case .excited: "Excited!"
        }
    }

    public var summary: String {
        switch self {
        case .formal: "Caps and full punctuation"
        case .casual: "Caps, lighter punctuation"
        case .veryCasual: "lowercase, no final period"
        case .excited: "More energy, exclamation points!"
        }
    }

    public var sample: String {
        switch self {
        case .formal: "Hey, are you free for lunch tomorrow? Let's do 12 if that works for you."
        case .casual: "Hey are you free for lunch tomorrow? Let's do 12 if that works for you"
        case .veryCasual: "hey are you free for lunch tomorrow? let's do 12 if that works for you"
        case .excited: "Hey, are you free for lunch tomorrow? Let's do 12 if that works for you!"
        }
    }

    var instruction: String {
        switch self {
        case .formal:
            "Use standard capitalization and complete punctuation, including a final period."
        case .casual:
            "Use standard capitalization but light punctuation: drop the final period of the last sentence and avoid unnecessary commas."
        case .veryCasual:
            "Write in all lowercase (keep proper nouns lowercase too, except 'I' may stay lowercase as well). Use minimal punctuation and no period at the end. Keep question marks."
        case .excited:
            "Use standard capitalization and punctuation, but end sentences with exclamation points where the speaker sounds enthusiastic, and keep their energy."
        }
    }
}

public enum CleanupLevel: String, Codable, CaseIterable, Sendable, Identifiable {
    case none
    case light
    case medium

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .none: "None"
        case .light: "Light"
        case .medium: "Medium"
        }
    }

    public var summary: String {
        switch self {
        case .none: "Your exact words, fillers and all"
        case .light: "Removes fillers, fixes grammar and self-corrections"
        case .medium: "Also tightens wording for clarity and brevity"
        }
    }
}

public struct DictionaryEntry: Codable, Hashable, Sendable, Identifiable {
    public enum Source: String, Codable, Sendable { case manual, learned }

    public var id: UUID
    public var phrase: String
    /// When set, any dictation that contains `phrase` has it swapped for this text verbatim.
    public var replacement: String?
    public var source: Source
    public var addedAt: Date

    public init(id: UUID = UUID(), phrase: String, replacement: String? = nil, source: Source = .manual, addedAt: Date = Date()) {
        self.id = id
        self.phrase = phrase
        self.replacement = replacement
        self.source = source
        self.addedAt = addedAt
    }
}

public struct Snippet: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var trigger: String
    public var expansion: String
    public var addedAt: Date

    public init(id: UUID = UUID(), trigger: String, expansion: String, addedAt: Date = Date()) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
        self.addedAt = addedAt
    }
}

public enum DictationMode: String, Codable, Sendable {
    case dictation
    case command
}

public struct HistoryEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var mode: DictationMode
    public var rawText: String
    public var finalText: String
    public var appName: String?
    public var bundleID: String?
    public var category: AppCategory
    public var provider: String
    public var durationSeconds: Double
    public var processingMs: Int
    public var wordCount: Int
    public var audioFile: String?
    public var instruction: String?

    public init(
        id: UUID = UUID(), date: Date = Date(), mode: DictationMode = .dictation, rawText: String, finalText: String,
        appName: String?, bundleID: String?, category: AppCategory, provider: String, durationSeconds: Double,
        processingMs: Int, audioFile: String? = nil, instruction: String? = nil
    ) {
        self.id = id
        self.date = date
        self.mode = mode
        self.rawText = rawText
        self.finalText = finalText
        self.appName = appName
        self.bundleID = bundleID
        self.category = category
        self.provider = provider
        self.durationSeconds = durationSeconds
        self.processingMs = processingMs
        self.wordCount = finalText.wordCount
        self.audioFile = audioFile
        self.instruction = instruction
    }
}

/// What the dictation was aimed at, captured when the hotkey went down.
public struct DictationContext: Sendable, Hashable {
    public var appName: String?
    public var bundleID: String?
    public var windowTitle: String?
    public var url: String?
    public var textBeforeCursor: String?
    public var textAfterCursor: String?
    public var selectedText: String?
    public var fieldRole: String?
    public var screenNames: [String]

    public init(
        appName: String? = nil, bundleID: String? = nil, windowTitle: String? = nil, url: String? = nil,
        textBeforeCursor: String? = nil, textAfterCursor: String? = nil, selectedText: String? = nil,
        fieldRole: String? = nil, screenNames: [String] = []
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.url = url
        self.textBeforeCursor = textBeforeCursor
        self.textAfterCursor = textAfterCursor
        self.selectedText = selectedText
        self.fieldRole = fieldRole
        self.screenNames = screenNames
    }

    public var category: AppCategory { AppClassifier.category(bundleID: bundleID, appName: appName, windowTitle: windowTitle, url: url) }
    public var isCodeEditor: Bool { AppClassifier.isCodeEditor(bundleID: bundleID) }
    public var isTerminal: Bool { AppClassifier.isTerminal(bundleID: bundleID) }
}

extension String {
    public var wordCount: Int {
        var count = 0
        enumerateSubstrings(in: startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in count += 1 }
        return count
    }

    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
