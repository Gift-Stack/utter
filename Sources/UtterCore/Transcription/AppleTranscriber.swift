import AVFoundation
import Foundation
import Speech

/// On-device transcription with Apple's SpeechAnalyzer. Audio is streamed in while the
/// user talks, so most of the transcript exists by the time the key is released. With more
/// than one language, each language's model hears the same audio and the best one is kept.
public final class LiveTranscription: @unchecked Sendable {
    final class Lane: @unchecked Sendable {
        let localeIdentifier: String
        let analyzer: SpeechAnalyzer
        let format: AVAudioFormat
        let input: AsyncStream<AnalyzerInput>.Continuation
        let collector: Task<TranscriptCandidate, Error>
        private var converter: AVAudioConverter?
        private var converterSource: AVAudioFormat?

        init(localeIdentifier: String, analyzer: SpeechAnalyzer, module: any SpeechModule, format: AVAudioFormat) async throws {
            self.localeIdentifier = localeIdentifier
            self.analyzer = analyzer
            self.format = format
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            input = continuation
            collector = AppleTranscriber.collect(module, localeIdentifier: localeIdentifier)
            try await analyzer.start(inputSequence: stream)
        }

        func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            if buffer.format == format { return buffer }
            if converter == nil || converterSource != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: format)
                converter?.primeMethod = .none
                converterSource = buffer.format
            }
            guard let converter else { return nil }
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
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

    private let lanes: [Lane]
    private let lock = NSLock()
    private var boost: QuietSpeechBoost?
    private var audioFile: AVAudioFile?
    public private(set) var savedAudioURL: URL?
    /// The language that was picked, once `finish()` returns.
    public private(set) var detectedLocale: String?
    /// What each language heard, main language first, once `finish()` returns.
    public private(set) var candidates: [TranscriptCandidate] = []
    private var finished = false

    init(lanes: [Lane], boostQuietSpeech: Bool, saveTo url: URL?) {
        self.lanes = lanes
        boost = boostQuietSpeech ? QuietSpeechBoost() : nil
        if let url, let format = lanes.first?.format {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channelCount,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            ]
            audioFile = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            savedAudioURL = audioFile == nil ? nil : url
        }
    }

    /// Feeds one microphone buffer. Safe to call from the audio thread.
    public func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        var source = buffer
        if boost != nil, let copy = Self.copy(buffer) {
            boost?.process(copy)
            source = copy
        }
        for (index, lane) in lanes.enumerated() {
            guard let converted = lane.convert(source) else { continue }
            if index == 0 { try? audioFile?.write(from: converted) }
            lane.input.yield(AnalyzerInput(buffer: converted))
        }
    }

    public func finish() async throws -> String {
        lock.withLock {
            finished = true
            audioFile = nil
        }
        for lane in lanes { lane.input.finish() }
        let finishing = lanes.map { lane in
            Task {
                try await lane.analyzer.finalizeAndFinishThroughEndOfInput()
                return try await lane.collector.value
            }
        }
        var heard: [TranscriptCandidate] = []
        var firstError: Error?
        for (index, task) in finishing.enumerated() {
            do {
                heard.append(try await task.value)
            } catch {
                if index == 0 { firstError = error }
            }
        }
        candidates = heard
        if heard.isEmpty, let firstError { throw firstError }
        let picked = LanguagePick.best(candidates)
        detectedLocale = picked?.localeIdentifier
        return AppleTranscriber.tidy(picked?.text ?? "")
    }

    public func cancel() {
        lock.withLock {
            finished = true
            audioFile = nil
        }
        for lane in lanes {
            lane.input.finish()
            lane.collector.cancel()
            Task { await lane.analyzer.cancelAndFinishNow() }
        }
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard !buffer.format.isInterleaved, let from = buffer.floatChannelData,
              let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
              let to = out.floatChannelData else { return nil }
        out.frameLength = buffer.frameLength
        for channel in 0..<Int(buffer.format.channelCount) {
            to[channel].update(from: from[channel], count: Int(buffer.frameLength))
        }
        return out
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

    func makeModule(engine: TranscriptionEngine, locale: Locale, confidence: Bool = false) -> any SpeechModule {
        switch engine {
        case .speech:
            return SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                     attributeOptions: confidence ? [.transcriptionConfidence] : [])
        case .dictation:
            var preset = DictationTranscriber.Preset.longDictation
            if confidence { preset.attributeOptions.insert(.transcriptionConfidence) }
            return DictationTranscriber(locale: locale, preset: preset)
        }
    }

    static func collect(_ module: any SpeechModule, localeIdentifier: String) -> Task<TranscriptCandidate, Error> {
        Task {
            var tally = Tally()
            if let speech = module as? SpeechTranscriber {
                for try await r in speech.results { tally.add(r.text) }
            } else if let dictation = module as? DictationTranscriber {
                for try await r in dictation.results { tally.add(r.text) }
            }
            return TranscriptCandidate(localeIdentifier: localeIdentifier, text: tally.text, confidence: tally.confidence)
        }
    }

    struct Tally {
        var text = ""
        private var weighted = 0.0
        private var characters = 0

        mutating func add(_ result: AttributedString) {
            text += String(result.characters)
            for run in result.runs {
                guard let c = run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self] else { continue }
                let length = result[run.range].characters.count
                weighted += c * Double(length)
                characters += length
            }
        }

        var confidence: Double? { characters > 0 ? weighted / Double(characters) : nil }
    }

    static func tidy(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func readiness(engine: TranscriptionEngine, localeIdentifier: String) async -> Readiness {
        guard SpeechTranscriber.isAvailable else { return .unsupported("On-device speech recognition is not available on this Mac") }
        guard let locale = await Self.resolveLocale(localeIdentifier) else { return .unsupported("\(localeIdentifier) is not supported") }
        let installed = switch engine {
        case .speech: await SpeechTranscriber.installedLocales
        case .dictation: await DictationTranscriber.installedLocales
        }
        if installed.contains(where: { $0.identifier == locale.identifier }) { return .ready }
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

    /// The main language, then each other language whose model is installed, without repeats.
    func locales(engine: TranscriptionEngine, languages: [String]) async throws -> [Locale] {
        var result: [Locale] = []
        for (index, identifier) in languages.enumerated() {
            if index > 0, await readiness(engine: engine, localeIdentifier: identifier) != .ready { continue }
            guard let locale = await Self.resolveLocale(identifier) else { continue }
            if !result.contains(where: { $0.identifier == locale.identifier }) { result.append(locale) }
        }
        if result.isEmpty, let fallback = await Self.resolveLocale("en-US") { result = [fallback] }
        guard !result.isEmpty else { throw TranscriptionError.unsupportedLanguage }
        return result
    }

    private func analyzer(for module: any SpeechModule, vocabulary: [String], priority: TaskPriority) async -> SpeechAnalyzer {
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: priority, modelRetention: .processLifetime))
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings = [.general: Array(vocabulary.prefix(100))]
            try? await analyzer.setContext(context)
        }
        return analyzer
    }

    /// `languages` starts with the main language; Utter picks among it and the others.
    public func start(engine: TranscriptionEngine, languages: [String], vocabulary: [String], saveTo url: URL?,
                      boostQuietSpeech: Bool = false) async throws -> LiveTranscription {
        let locales = try await locales(engine: engine, languages: languages)
        let detecting = locales.count > 1
        var lanes: [LiveTranscription.Lane] = []
        for locale in locales {
            do {
                let module = makeModule(engine: engine, locale: locale, confidence: detecting)
                let analyzer = await analyzer(for: module, vocabulary: vocabulary, priority: .userInitiated)
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { throw TranscriptionError.noFormat }
                try await analyzer.prepareToAnalyze(in: format)
                lanes.append(try await .init(localeIdentifier: locale.identifier, analyzer: analyzer, module: module, format: format))
            } catch {
                if lanes.isEmpty { throw error }
            }
        }
        return LiveTranscription(lanes: lanes, boostQuietSpeech: boostQuietSpeech, saveTo: url)
    }

    /// Transcribes a recorded file, used by the CLI and by Retry.
    public func transcribe(file url: URL, engine: TranscriptionEngine, languages: [String], vocabulary: [String] = []) async throws -> String {
        try await transcribeDetecting(file: url, engine: engine, languages: languages, vocabulary: vocabulary).text
    }

    public func transcribeDetecting(file url: URL, engine: TranscriptionEngine, languages: [String],
                                    vocabulary: [String] = []) async throws -> TranscriptCandidate {
        let locales = try await locales(engine: engine, languages: languages)
        let detecting = locales.count > 1
        var candidates: [TranscriptCandidate] = []
        for (index, locale) in locales.enumerated() {
            do {
                let module = makeModule(engine: engine, locale: locale, confidence: detecting)
                let analyzer = await analyzer(for: module, vocabulary: vocabulary, priority: .userInitiated)
                let collector = Self.collect(module, localeIdentifier: locale.identifier)
                let file = try AVAudioFile(forReading: url)
                _ = try await analyzer.analyzeSequence(from: file)
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                candidates.append(try await collector.value)
            } catch {
                if index == 0 { throw error }
            }
        }
        guard var picked = LanguagePick.best(candidates) else { throw TranscriptionError.unsupportedLanguage }
        picked.text = Self.tidy(picked.text)
        return picked
    }

    /// Loads each language's model into memory so the first dictation does not pay for it.
    public func preload(engine: TranscriptionEngine, languages: [String]) async {
        guard let locales = try? await locales(engine: engine, languages: languages) else { return }
        for locale in locales {
            let module = makeModule(engine: engine, locale: locale, confidence: locales.count > 1)
            let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .utility, modelRetention: .processLifetime))
            if let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) {
                try? await analyzer.prepareToAnalyze(in: format)
            }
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
