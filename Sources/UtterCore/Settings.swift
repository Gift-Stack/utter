import Foundation

public enum TriggerKey: String, Codable, CaseIterable, Sendable, Identifiable {
    case fn
    case rightOption
    case rightCommand
    case rightControl

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fn: "fn (Globe)"
        case .rightOption: "Right ⌥ Option"
        case .rightCommand: "Right ⌘ Command"
        case .rightControl: "Right ⌃ Control"
        }
    }

    public var symbol: String {
        switch self {
        case .fn: "fn"
        case .rightOption: "⌥"
        case .rightCommand: "⌘"
        case .rightControl: "⌃"
        }
    }

    /// Short name for a key cap, e.g. "fn" or "right ⌥".
    public var capLabel: String { self == .fn ? "fn" : "right \(symbol)" }

    /// Virtual key code macOS reports in flagsChanged events for this key.
    public var keyCode: UInt16 {
        switch self {
        case .fn: 63
        case .rightOption: 61
        case .rightCommand: 54
        case .rightControl: 62
        }
    }
}

public enum TranscriptionEngine: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Apple's large on-device model: the most accurate, ignores custom vocabulary.
    case speech
    /// Apple's dictation model: weaker punctuation, but biased toward dictionary words.
    case dictation

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .speech: "Apple Speech (most accurate)"
        case .dictation: "Apple Dictation (uses your dictionary)"
        }
    }
}

public enum HistoryRetention: String, Codable, CaseIterable, Sendable, Identifiable {
    case forever
    case month
    case week
    case never

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .forever: "Keep forever"
        case .month: "30 days"
        case .week: "7 days"
        case .never: "Don't save"
        }
    }

    var maxAge: TimeInterval? {
        switch self {
        case .forever, .never: nil
        case .month: 30 * 86_400
        case .week: 7 * 86_400
        }
    }
}

public struct Settings: Codable, Equatable, Sendable {
    public var trigger: TriggerKey = .fn
    /// `auto` walks the detected providers in priority order; otherwise a ProviderID raw value.
    public var provider: String = "auto"
    public var providerModels: [String: String] = [:]
    public var cleanup: CleanupLevel = .light
    public var engine: TranscriptionEngine = .speech
    public var localeIdentifier: String = Locale.current.identifier
    public var microphoneUID: String? = nil
    public var styles: [AppCategory: Tone] = [.personal: .formal, .work: .formal, .email: .formal, .other: .formal]
    public var pressEnterCommand: Bool = false
    public var commandMode: Bool = true
    public var transformShortcuts: Bool = true
    public var fileTagging: Bool = true
    public var playSounds: Bool = true
    public var muteAudioWhileDictating: Bool = false
    public var showBarWhenIdle: Bool = true
    public var learnFromEdits: Bool = true
    public var useScreenContext: Bool = true
    public var keepAudio: Bool = true
    public var historyRetention: HistoryRetention = .forever
    public var aiTimeoutSeconds: Double = 8
    public var onboarded: Bool = false

    public init() {}

    public func tone(for category: AppCategory) -> Tone { styles[category] ?? .formal }

    public init(from decoder: Decoder) throws {
        let defaults = Settings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trigger = (try? c.decode(TriggerKey.self, forKey: .trigger)) ?? defaults.trigger
        provider = (try? c.decode(String.self, forKey: .provider)) ?? defaults.provider
        providerModels = (try? c.decode([String: String].self, forKey: .providerModels)) ?? defaults.providerModels
        cleanup = (try? c.decode(CleanupLevel.self, forKey: .cleanup)) ?? defaults.cleanup
        pressEnterCommand = (try? c.decode(Bool.self, forKey: .pressEnterCommand)) ?? defaults.pressEnterCommand
        commandMode = (try? c.decode(Bool.self, forKey: .commandMode)) ?? defaults.commandMode
        transformShortcuts = (try? c.decode(Bool.self, forKey: .transformShortcuts)) ?? defaults.transformShortcuts
        fileTagging = (try? c.decode(Bool.self, forKey: .fileTagging)) ?? defaults.fileTagging
        engine = (try? c.decode(TranscriptionEngine.self, forKey: .engine)) ?? defaults.engine
        localeIdentifier = (try? c.decode(String.self, forKey: .localeIdentifier)) ?? defaults.localeIdentifier
        microphoneUID = try? c.decodeIfPresent(String.self, forKey: .microphoneUID)
        styles = (try? c.decode([AppCategory: Tone].self, forKey: .styles)) ?? defaults.styles
        playSounds = (try? c.decode(Bool.self, forKey: .playSounds)) ?? defaults.playSounds
        muteAudioWhileDictating = (try? c.decode(Bool.self, forKey: .muteAudioWhileDictating)) ?? defaults.muteAudioWhileDictating
        showBarWhenIdle = (try? c.decode(Bool.self, forKey: .showBarWhenIdle)) ?? defaults.showBarWhenIdle
        learnFromEdits = (try? c.decode(Bool.self, forKey: .learnFromEdits)) ?? defaults.learnFromEdits
        useScreenContext = (try? c.decode(Bool.self, forKey: .useScreenContext)) ?? defaults.useScreenContext
        keepAudio = (try? c.decode(Bool.self, forKey: .keepAudio)) ?? defaults.keepAudio
        historyRetention = (try? c.decode(HistoryRetention.self, forKey: .historyRetention)) ?? defaults.historyRetention
        aiTimeoutSeconds = (try? c.decode(Double.self, forKey: .aiTimeoutSeconds)) ?? defaults.aiTimeoutSeconds
        onboarded = (try? c.decode(Bool.self, forKey: .onboarded)) ?? defaults.onboarded
    }
}
