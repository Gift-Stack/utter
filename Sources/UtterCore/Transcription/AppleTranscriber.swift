import AVFoundation
import Foundation
import Speech

/// On-device transcription with Apple's SpeechAnalyzer. Audio is streamed in while the
/// user talks, so most of the transcript exists by the time the key is released.
public final class LiveTranscription: @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let module: any SpeechModule
    private let analyzerFormat: AVAudioFormat
    private let inputBuilder: AsyncStream<AnalyzerInput>.Continuation
    private let collector: Task<String, Error>
    private var converter: AVAudioConverter?
    private var converterSource: AVAudioFormat?
    private let lock = NSLock()
    private var audioFile: AVAudioFile?
    public private(set) var savedAudioURL: URL?
    private var finished = false

    init(analyzer: SpeechAnalyzer, module: any SpeechModule, format: AVAudioFormat, saveTo url: URL?) async throws {
        self.analyzer = analyzer
        self.module = module
        self.analyzerFormat = format
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        self.inputBuilder = continuation
        if let speech = module as? SpeechTranscriber {
            collector = Task { var text = ""; for try await r in speech.results { text += String(r.text.characters) }; return text }
        } else if let dictation = module as? DictationTranscriber {
            collector = Task { var text = ""; for try await r in dictation.results { text += String(r.text.characters) }; return text }
        } else {
            collector = Task { "" }
        }
        if let url {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channelCount,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            ]
            audioFile = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            savedAudioURL = audioFile == nil ? nil : url
        }
        try await analyzer.start(inputSequence: stream)
    }

    /// Feeds one microphone buffer. Safe to call from the audio thread.
    public func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished, let converted = convert(buffer) else { return }
        try? audioFile?.write(from: converted)
        inputBuilder.yield(AnalyzerInput(buffer: converted))
    }

    public func finish() async throws -> String {
        lock.withLock {
            finished = true
            audioFile = nil
        }
        inputBuilder.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        let text = try await collector.value
        return text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func cancel() {
        lock.withLock {
            finished = true
            audioFile = nil
        }
        inputBuilder.finish()
        collector.cancel()
        Task { await analyzer.cancelAndFinishNow() }
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == analyzerFormat { return buffer }
        if converter == nil || converterSource != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: analyzerFormat)
            converter?.primeMethod = .none
            converterSource = buffer.format
        }
        guard let converter else { return nil }
        let ratio = analyzerFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }
}

public final class AppleTranscriber: @unchecked Sendable {
    public static let shared = AppleTranscriber()

    public enum Readiness: Sendable, Equatable {
        case ready
        case needsDownload
        case unsupported(String)
    }

    public init() {}

    public static func resolveLocale(_ identifier: String) async -> Locale? {
        let wanted = Locale(identifier: identifier)
        if let match = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) { return match }
        if let lang = wanted.language.languageCode?.identifier {
            return await SpeechTranscriber.supportedLocales.first { $0.language.languageCode?.identifier == lang }
        }
        return nil
    }

    public static func supportedLanguages() async -> [Locale] {
        await SpeechTranscriber.supportedLocales.sorted { $0.identifier < $1.identifier }
    }

    func makeModule(engine: TranscriptionEngine, locale: Locale) -> any SpeechModule {
        switch engine {
        case .speech: SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        case .dictation: DictationTranscriber(locale: locale, preset: .longDictation)
        }
    }

    public func readiness(engine: TranscriptionEngine, localeIdentifier: String) async -> Readiness {
        guard SpeechTranscriber.isAvailable else { return .unsupported("On-device speech recognition is not available on this Mac") }
        guard let locale = await Self.resolveLocale(localeIdentifier) else { return .unsupported("\(localeIdentifier) is not supported") }
        if await SpeechTranscriber.installedLocales.contains(where: { $0.identifier == locale.identifier }) { return .ready }
        let status = await AssetInventory.status(forModules: [makeModule(engine: engine, locale: locale)])
        return status == .installed ? .ready : .needsDownload
    }

    /// Downloads the speech model for the language if macOS does not have it yet.
    public func installAssets(engine: TranscriptionEngine, localeIdentifier: String, progress: ((Double) -> Void)? = nil) async throws {
        guard let locale = await Self.resolveLocale(localeIdentifier) else { return }
        let module = makeModule(engine: engine, locale: locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            let observer = request.progress.observe(\.fractionCompleted) { p, _ in progress?(p.fractionCompleted) }
            defer { observer.invalidate() }
            try await request.downloadAndInstall()
        }
    }

    public func start(engine: TranscriptionEngine, localeIdentifier: String, vocabulary: [String], saveTo url: URL?) async throws -> LiveTranscription {
        let preferred = await Self.resolveLocale(localeIdentifier)
        let fallback = preferred == nil ? await Self.resolveLocale("en-US") : nil
        guard let locale = preferred ?? fallback else {
            throw TranscriptionError.unsupportedLanguage
        }
        let module = makeModule(engine: engine, locale: locale)
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings = [.general: Array(vocabulary.prefix(100))]
            try? await analyzer.setContext(context)
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw TranscriptionError.noFormat
        }
        try await analyzer.prepareToAnalyze(in: format)
        return try await LiveTranscription(analyzer: analyzer, module: module, format: format, saveTo: url)
    }

    /// Transcribes a recorded file, used by the CLI and by Retry.
    public func transcribe(file url: URL, engine: TranscriptionEngine, localeIdentifier: String, vocabulary: [String] = []) async throws -> String {
        let preferred = await Self.resolveLocale(localeIdentifier)
        let fallback = preferred == nil ? await Self.resolveLocale("en-US") : nil
        guard let locale = preferred ?? fallback else {
            throw TranscriptionError.unsupportedLanguage
        }
        let module = makeModule(engine: engine, locale: locale)
        let analyzer = SpeechAnalyzer(modules: [module])
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings = [.general: Array(vocabulary.prefix(100))]
            try? await analyzer.setContext(context)
        }
        let collector: Task<String, Error>
        if let speech = module as? SpeechTranscriber {
            collector = Task { var t = ""; for try await r in speech.results { t += String(r.text.characters) }; return t }
        } else if let dictation = module as? DictationTranscriber {
            collector = Task { var t = ""; for try await r in dictation.results { t += String(r.text.characters) }; return t }
        } else {
            collector = Task { "" }
        }
        let file = try AVAudioFile(forReading: url)
        _ = try await analyzer.analyzeSequence(from: file)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await collector.value.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Loads the model into memory so the first dictation does not pay for it.
    public func preload(engine: TranscriptionEngine, localeIdentifier: String) async {
        guard let locale = await Self.resolveLocale(localeIdentifier) else { return }
        let module = makeModule(engine: engine, locale: locale)
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .utility, modelRetention: .processLifetime))
        if let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) {
            try? await analyzer.prepareToAnalyze(in: format)
        }
    }

    public enum TranscriptionError: Error, LocalizedError {
        case unsupportedLanguage, noFormat
        public var errorDescription: String? {
            switch self {
            case .unsupportedLanguage: "That language is not supported for on-device transcription"
            case .noFormat: "No audio format is available for the speech model"
            }
        }
    }
}
