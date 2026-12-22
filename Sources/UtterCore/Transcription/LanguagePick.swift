import Foundation
import NaturalLanguage

/// What one language's speech model heard.
public struct TranscriptCandidate: Sendable, Equatable {
    public var localeIdentifier: String
    public var text: String
    /// The model's own confidence across the transcript, 0...1.
    public var confidence: Double?

    public init(localeIdentifier: String, text: String, confidence: Double?) {
        self.localeIdentifier = localeIdentifier
        self.text = text
        self.confidence = confidence
    }
}

/// Picks which of the user's languages they were speaking. Every language's model hears the
/// same audio; the one that heard it most confidently, in text that reads as its own
/// language, wins. The first candidate is the main language and wins close calls.
public enum LanguagePick {
    static let mainLanguageMargin = 0.04

    public static func best(_ candidates: [TranscriptCandidate]) -> TranscriptCandidate? {
        let heard = candidates.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let first = heard.first else { return candidates.first }
        guard heard.count > 1 else { return first }
        let codes = heard.compactMap { language(of: $0.localeIdentifier) }
        let scored = heard.enumerated().map { index, candidate in
            (candidate, score(candidate, among: codes) + (index == 0 && candidate == candidates.first ? mainLanguageMargin : 0))
        }
        return scored.max { $0.1 < $1.1 }?.0
    }

    static func score(_ candidate: TranscriptCandidate, among codes: [NLLanguage]) -> Double {
        let confidence = candidate.confidence ?? 0.5
        guard let code = language(of: candidate.localeIdentifier) else { return confidence * 0.75 }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = Array(Set(codes))
        recognizer.processString(candidate.text)
        let reads = recognizer.languageHypotheses(withMaximum: codes.count)[code] ?? 0
        return confidence * 0.75 + reads * 0.25
    }

    static func language(of identifier: String) -> NLLanguage? {
        Locale(identifier: identifier).language.languageCode.map { NLLanguage(rawValue: $0.identifier) }
    }
}
